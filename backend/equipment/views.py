from django.db import IntegrityError, transaction
from django.db.models import Exists, OuterRef
from django.shortcuts import get_object_or_404
from django.utils import timezone
from rest_framework import serializers, status, viewsets
from rest_framework.decorators import action
from rest_framework.filters import OrderingFilter, SearchFilter
from rest_framework.permissions import SAFE_METHODS, AllowAny, IsAuthenticated
from rest_framework.response import Response

from reservations.models import ReservationItem

from accounts.models import AuditLog
from notifications.models import Notification
from notifications.services import notify_staff
from accounts.permissions import (
    IsAccountApprovedOrReadOnly,
    IsGsoStaff,
    IsGsoStaffOrReadOnly,
)

from .models import (
    Equipment,
    EquipmentCategory,
    EquipmentImage,
    FacilityResource,
    MaintenanceRecord,
)
from .serializers import (
    MAX_IMAGES_PER_UPLOAD,
    EquipmentCategorySerializer,
    EquipmentDetailSerializer,
    EquipmentImageSerializer,
    PublicEquipmentSerializer,
    EquipmentSerializer,
    EquipmentStatsSerializer,
    FacilityResourceSerializer,
    FacilityResourceWriteSerializer,
    MaintenanceRecordSerializer,
    MaintenanceReportEditSerializer,
    validate_equipment_image,
)
from .services import (
    equipment_reservation_breakdown,
    equipment_stats,
    equipment_usage_history,
    reconcile_status,
)


class PublicEquipmentSearchFilter(SearchFilter):
    """Do not allow anonymous searches over staff-only inventory identifiers."""

    def get_search_fields(self, view, request):
        if not request.user.is_authenticated:
            return ("name", "description", "category__name")
        return super().get_search_fields(view, request)


class EquipmentCategoryViewSet(viewsets.ReadOnlyModelViewSet):
    """Public read-only listing of equipment categories.

    Used by the equipment create/edit form and the category filter on the
    equipment list page. Categories are reference data, so reads are open to
    any authenticated or anonymous caller — only writes (never exposed here)
    would require staff.
    """
    queryset = EquipmentCategory.objects.filter(is_active=True)
    serializer_class = EquipmentCategorySerializer
    pagination_class = None
    permission_classes = [AllowAny]


class EquipmentViewSet(viewsets.ModelViewSet):
    queryset = (
        Equipment.objects.select_related("category")
        .prefetch_related("maintenance_records", "equipment_images")
        .all()
    )
    serializer_class = EquipmentSerializer
    permission_classes = [IsGsoStaffOrReadOnly, IsAccountApprovedOrReadOnly]
    filter_backends = [PublicEquipmentSearchFilter, OrderingFilter]
    pagination_class = None
    search_fields = (
        "name",
        "description",
        "storage_location",
        "asset_code",
        "category__name",
    )

    def get_queryset(self):
        qs = super().get_queryset().annotate(
            _has_reservation_history=Exists(
                ReservationItem.objects.filter(equipment_id=OuterRef("pk"))
            ),
            _has_maintenance_history=Exists(
                MaintenanceRecord.objects.filter(equipment_id=OuterRef("pk"))
            ),
        )
        params = self.request.query_params

        # Archived equipment must not appear in reservation flows by default.
        # Only GSU staff may opt in to see archived lines (e.g. to restore
        # them), and only when they explicitly ask.
        if params.get("include_inactive") != "true" or not getattr(
            self.request.user, "is_gso_staff", False
        ):
            qs = qs.filter(is_active=True)

        if params.get("category"):
            qs = qs.filter(category_id=params["category"])
        if params.get("condition") and self.request.user.is_authenticated:
            qs = qs.filter(condition=params["condition"])
        if params.get("status"):
            qs = qs.filter(status=params["status"])
        return qs

    def get_object(self):
        """Resolve one item for staff writes, including archived rows.

        Reads keep the default ``is_active`` filter so requesters never see
        archived inventory, but deleting or restoring an archived item must
        address the row that exists: those detail write actions look the item
        up without the filter. Object permissions still apply, so this does not
        widen who may write.
        """
        if self.action in {"update", "partial_update", "destroy"} and getattr(
            self.request.user, "is_gso_staff", False
        ):
            equipment = get_object_or_404(
                Equipment.objects.all(), pk=self.kwargs.get(self.lookup_field)
            )
            self.check_object_permissions(self.request, equipment)
            return equipment
        return super().get_object()

    def get_serializer_class(self):
        if self.action in {"list", "retrieve", "metadata"} and not self.request.user.is_authenticated:
            return PublicEquipmentSerializer
        if self.action == "retrieve":
            return EquipmentDetailSerializer
        return EquipmentSerializer

    def get_permissions(self):
        # Only the public catalog reads are anonymous. Maintenance, history,
        # image management, and every write retain the original permissions.
        public_actions = {"list", "retrieve", "stats"}
        route_name = getattr(self.request.resolver_match, "url_name", "")
        public_options = {
            "equipment-list",
            "equipment-detail",
            "equipment-stats",
        }
        if (
            self.request.method in SAFE_METHODS
            and self.action in public_actions
        ) or (self.request.method == "OPTIONS" and route_name in public_options):
            return [AllowAny()]
        return super().get_permissions()

    def perform_create(self, serializer):
        equipment = serializer.save()
        AuditLog.record(
            self.request.user,
            AuditLog.Action.EQUIPMENT_CREATED,
            object_type="equipment",
            object_id=equipment.id,
            object_repr=equipment.name,
        )

    def perform_update(self, serializer):
        previous_image = serializer.instance.image.name if serializer.instance.image else None
        equipment = serializer.save()
        AuditLog.record(
            self.request.user,
            AuditLog.Action.EQUIPMENT_EDITED,
            object_type="equipment",
            object_id=equipment.id,
            object_repr=equipment.name,
        )
        new_image = equipment.image.name if equipment.image else None
        if previous_image != new_image:
            AuditLog.record(
                self.request.user,
                AuditLog.Action.EQUIPMENT_IMAGE,
                object_type="equipment",
                object_id=equipment.id,
                object_repr=equipment.name,
                detail=(
                    f"Image replaced ({previous_image or 'none'} → {new_image or 'none'})"
                ),
            )

    # ------------------------------------------------------------------
    # Image gallery
    # ------------------------------------------------------------------

    @staticmethod
    def _gallery(equipment):
        """The gallery as it is stored right now.

        Deliberately a fresh query rather than ``equipment.equipment_images``:
        the equipment queryset is prefetched, so the related manager would
        return rows cached before this request's mutations (deleted images
        included) and every gallery response would be one step behind.
        """
        return EquipmentImage.objects.filter(equipment=equipment)

    def _gallery_response(self, equipment, images=None, status_code=status.HTTP_200_OK):
        """Serialize a gallery (or a subset of it) as ``{"images": [...]}``."""
        payload = self._gallery(equipment) if images is None else images
        data = EquipmentImageSerializer(
            payload, many=True, context={"request": self.request}
        ).data
        return Response({"images": data}, status=status_code)

    def _ensure_primary(self, equipment):
        """Keep exactly one primary image whenever the gallery is non-empty."""
        gallery = self._gallery(equipment)
        if gallery.filter(is_primary=True).exists():
            return
        promoted = gallery.first()
        if promoted is not None:
            promoted.is_primary = True
            promoted.save(update_fields=["is_primary", "updated_at"])

    def _adopt_legacy_image(self, equipment):
        """Move a legacy single image into the gallery.

        Returns the new gallery entry, or None when there is nothing to adopt
        (no legacy image, or the gallery already has images). Keeping this in
        the gallery keeps the API response complete for records whose image was
        set through the legacy field after the backfill migration ran.
        """
        if self._gallery(equipment).exists() or not equipment.image:
            return None
        return EquipmentImage.objects.create(
            equipment=equipment,
            # Same stored file: a reference, never a copy.
            image=equipment.image.name,
            display_order=0,
            is_primary=True,
        )

    def _log_image_change(self, equipment, detail):
        AuditLog.record(
            self.request.user,
            AuditLog.Action.EQUIPMENT_IMAGE,
            object_type="equipment",
            object_id=equipment.id,
            object_repr=equipment.name,
            detail=detail,
        )

    @action(detail=True, methods=["get", "post"], url_path="images")
    def images(self, request, pk=None):
        """GET the image gallery; POST one or more new gallery images.

        Uploads are multipart/form-data and repeat the ``images`` key once per
        file — ``formData.append("images", file)`` for each File. Every file
        goes through the same validator as the legacy single-image field
        (JPG/PNG/WEBP, at most 5 MB, verified bytes).

        Writes require GSU staff; any authenticated user may read the gallery.
        """
        equipment = self.get_object()

        if request.method == "GET":
            return self._gallery_response(equipment)

        files = request.FILES.getlist("images")
        if not files:
            return Response(
                {
                    "images": [
                        "No files were uploaded. Send one or more images under the 'images' field."
                    ]
                },
                status=status.HTTP_400_BAD_REQUEST,
            )
        if len(files) > MAX_IMAGES_PER_UPLOAD:
            return Response(
                {"images": [f"Upload at most {MAX_IMAGES_PER_UPLOAD} images at a time."]},
                status=status.HTTP_400_BAD_REQUEST,
            )

        # Validate everything before storing anything: a bad file must not
        # leave a half-finished gallery behind.
        errors = []
        for index, file in enumerate(files, start=1):
            try:
                validate_equipment_image(file)
            except serializers.ValidationError as exc:
                label = f"Image {index}" if len(files) > 1 else "Image"
                messages = " ".join(str(item) for item in exc.detail)
                errors.append(f"{label}: {messages}")
        if errors:
            return Response({"images": errors}, status=status.HTTP_400_BAD_REQUEST)

        self._adopt_legacy_image(equipment)

        gallery = self._gallery(equipment)
        last_order = gallery.order_by("-display_order").values_list(
            "display_order", flat=True
        ).first()
        next_order = 0 if last_order is None else last_order + 1
        has_primary = gallery.filter(is_primary=True).exists()

        with transaction.atomic():
            created = [
                EquipmentImage.objects.create(
                    equipment=equipment,
                    image=file,
                    display_order=next_order + offset,
                    # The very first image of a gallery becomes its primary one.
                    is_primary=not has_primary and offset == 0,
                )
                for offset, file in enumerate(files)
            ]

        self._log_image_change(
            equipment,
            f"Added {len(created)} gallery image(s)",
        )
        return self._gallery_response(
            equipment, images=created, status_code=status.HTTP_201_CREATED
        )

    @action(detail=True, methods=["delete"], url_path=r"images/(?P<image_id>\d+)")
    def delete_image(self, request, pk=None, image_id=None):
        """Remove one gallery image (staff only) and clean up its stored file."""
        equipment = self.get_object()
        image = get_object_or_404(equipment.equipment_images, pk=image_id)
        stored_name = image.image.name
        storage = image.image.storage

        with transaction.atomic():
            image.delete()

            # The gallery owns the file now. Delete it only once nothing else
            # references the same stored name, and clear the legacy single
            # image field when it mirrored this picture — otherwise the
            # backward-compatibility fallback would resurrect a deleted image.
            gallery = self._gallery(equipment)
            if stored_name and not gallery.filter(image=stored_name).exists():
                if equipment.image and equipment.image.name == stored_name:
                    equipment.image = None
                    equipment.save(update_fields=["image", "updated_at"])
                storage.delete(stored_name)

            # Emptying the gallery is an explicit "this item has no images"
            # action, so a legacy image must not resurface through the
            # backward-compatibility fallback.
            if not gallery.exists() and equipment.image:
                legacy_name = equipment.image.name
                legacy_storage = equipment.image.storage
                equipment.image = None
                equipment.save(update_fields=["image", "updated_at"])
                if legacy_name and legacy_name != stored_name:
                    legacy_storage.delete(legacy_name)

            self._ensure_primary(equipment)

        self._log_image_change(equipment, "Removed a gallery image")
        return self._gallery_response(equipment)

    @action(
        detail=True,
        methods=["post"],
        url_path=r"images/(?P<image_id>\d+)/primary",
    )
    def set_primary_image(self, request, pk=None, image_id=None):
        """Make one gallery image the primary one (staff only)."""
        equipment = self.get_object()
        image = get_object_or_404(equipment.equipment_images, pk=image_id)

        with transaction.atomic():
            equipment.equipment_images.exclude(pk=image.pk).update(is_primary=False)
            image.is_primary = True
            image.save(update_fields=["is_primary", "updated_at"])

        self._log_image_change(equipment, "Changed the primary gallery image")
        return self._gallery_response(equipment)

    @action(detail=True, methods=["post"], url_path="images/order")
    def reorder_images(self, request, pk=None):
        """Reorder the gallery. Body: ``{"order": [image_id, ...]}`` (staff only).

        The list must contain every current gallery image id exactly once.
        Missing ids are rejected rather than silently reordered, so a stale
        client can never scramble the gallery.
        """
        equipment = self.get_object()
        raw_order = request.data.get("order")
        if not isinstance(raw_order, (list, tuple)):
            return Response(
                {"order": ["Send the gallery image ids as a list."]},
                status=status.HTTP_400_BAD_REQUEST,
            )
        try:
            order = [int(item) for item in raw_order]
        except (TypeError, ValueError):
            return Response(
                {"order": ["Image ids must be whole numbers."]},
                status=status.HTTP_400_BAD_REQUEST,
            )

        existing_ids = set(self._gallery(equipment).values_list("id", flat=True))
        if len(order) != len(set(order)) or set(order) != existing_ids:
            return Response(
                {"order": ["Send every gallery image id exactly once."]},
                status=status.HTTP_400_BAD_REQUEST,
            )

        with transaction.atomic():
            for position, image_id in enumerate(order):
                EquipmentImage.objects.filter(pk=image_id).update(display_order=position)

        self._log_image_change(equipment, "Reordered the gallery images")
        return self._gallery_response(equipment)

    def destroy(self, request, *args, **kwargs):
        """Safe deletion: archive equipment with history, hard-delete fresh items.

        Equipment that has ever been reserved (or has maintenance records)
        must never be hard-deleted — that would destroy historical reservation
        data. It is archived (``is_active = False``) instead, which removes it
        from new reservation flows while preserving all records.
        """
        equipment = self.get_object()
        has_history = (
            equipment.reservation_items.exists()
            or equipment.maintenance_records.exists()
        )
        if has_history:
            equipment.is_active = False
            equipment.save(update_fields=["is_active", "updated_at"])
            AuditLog.record(
                request.user,
                AuditLog.Action.EQUIPMENT_REMOVED,
                object_type="equipment",
                object_id=equipment.id,
                object_repr=equipment.name,
                detail="Archived (has reservation or maintenance history)",
            )
            return Response(
                {
                    "archived": True,
                    "id": equipment.id,
                    "detail": (
                        f"{equipment.name} was archived instead of deleted because "
                        "it has reservation or maintenance history. Existing "
                        "records remain intact."
                    ),
                },
                status=status.HTTP_200_OK,
            )
        AuditLog.record(
            request.user,
            AuditLog.Action.EQUIPMENT_REMOVED,
            object_type="equipment",
            object_id=equipment.id,
            object_repr=equipment.name,
            detail="Permanently deleted (no history)",
        )

        image_files = []
        seen_names = set()
        fields = [equipment.image, *(image.image for image in equipment.equipment_images.all())]
        for image in fields:
            if image and image.name not in seen_names:
                image_files.append((image.storage, image.name))
                seen_names.add(image.name)

        response = super().destroy(request, *args, **kwargs)

        def delete_unreferenced_images():
            for storage, name in image_files:
                still_referenced = (
                    Equipment.objects.filter(image=name).exists()
                    or EquipmentImage.objects.filter(image=name).exists()
                )
                if not still_referenced:
                    storage.delete(name)

        # Defer storage changes until the database deletion commits. Shared
        # paths remain intact while any legacy image or gallery row references
        # them.
        transaction.on_commit(delete_unreferenced_images)
        return response

    @action(detail=False, methods=["get"])
    def stats(self, request):
        stats = equipment_stats(request)
        if not request.user.is_authenticated:
            stats = {
                key: stats[key]
                for key in ("equipment_types", "total_units", "available_units")
            }
        return Response(stats)

    @action(detail=True, methods=["get"])
    def history(self, request, pk=None):
        """Reservation usage history for one piece of equipment."""
        equipment = self.get_object()
        return Response(equipment_usage_history(equipment.id))

    @action(detail=True, methods=["get"])
    def reservation_breakdown(self, request, pk=None):
        """Reservation breakdown for one piece of equipment.

        Returns the reservations contributing to the reserved quantity,
        including organization name, date/time, quantity, and status.
        Supports date filtering via query params.
        """
        equipment = self.get_object()
        date_str = request.query_params.get("date")
        start = request.query_params.get("start")
        end = request.query_params.get("end")
        breakdown = equipment_reservation_breakdown(
            equipment.id, date_str, start, end
        )
        return Response(breakdown)

    @action(detail=True, methods=["get", "post"])
    def maintenance(self, request, pk=None):
        """GET: maintenance records. POST: mark N units under maintenance.

        Creating a maintenance record is a staff operation (the viewset's
        ``IsGsoStaffOrReadOnly`` permission applies: safe methods are readable
        by any authenticated user, writes require staff). Each record takes a
        ``quantity`` of units out of service; when every unit is covered the
        item's status flips to MAINTENANCE automatically.
        """
        equipment = self.get_object()
        if request.method == "POST":
            data = request.data
            try:
                quantity = int(data.get("quantity", 1) or 1)
            except (TypeError, ValueError):
                return Response(
                    {"detail": "Quantity must be a whole number."},
                    status=status.HTTP_400_BAD_REQUEST,
                )
            if quantity < 1:
                return Response(
                    {"detail": "Quantity must be at least 1."},
                    status=status.HTTP_400_BAD_REQUEST,
                )
            if equipment.status in (
                Equipment.Status.UNAVAILABLE,
                Equipment.Status.RETIRED,
            ):
                return Response(
                    {
                        "detail": (
                            f"{equipment.name} is {equipment.get_status_display().lower()} "
                            "and cannot be placed under maintenance."
                        )
                    },
                    status=status.HTTP_400_BAD_REQUEST,
                )
            quantity = min(quantity, equipment.total_quantity)
            record = MaintenanceRecord.objects.create(
                equipment=equipment,
                quantity=quantity,
                issue_type=MaintenanceRecord.IssueType.MAINTENANCE,
                description=data.get("reason", ""),
                reported_by=request.user,
            )
            reconcile_status(equipment)
            return Response(
                MaintenanceRecordSerializer(record).data,
                status=status.HTTP_201_CREATED,
            )
        records = equipment.maintenance_records.all()
        return Response(MaintenanceRecordSerializer(records, many=True).data)

    @staticmethod
    def _duplicate_report_response(existing):
        """The one response for "you already have an open report here"."""
        return Response(
            {
                "detail": (
                    "You already have an open report for this equipment. "
                    "Edit that report instead of filing another one."
                ),
                "code": "duplicate_open_report",
                "report_id": existing.id,
            },
            status=status.HTTP_400_BAD_REQUEST,
        )

    @action(
        detail=True,
        methods=["post"],
        permission_classes=[IsAuthenticated, IsAccountApprovedOrReadOnly],
    )
    def report_issue(self, request, pk=None):
        """Report a problem with one piece of equipment.

        Any authenticated user may report an issue (requesters include the
        students and organizations who actually use the equipment); the record
        is always attributed to the caller through ``reported_by``. Creating a
        report is deliberately the ONLY maintenance write a requester may
        make — resolving records or marking units under maintenance stays
        staff-only (``MaintenanceRecordViewSet.resolve`` and the
        ``maintenance`` action).

        Duplicate prevention: a user may hold at most ONE open report per
        piece of equipment. While that report is OPEN a second submit is
        rejected (400) and the caller is pointed at the existing report, which
        they edit through ``PATCH /api/maintenance/{id}/edit/``. Once the
        report is resolved a fresh one may be filed again, so the rule is not
        an unconditional uniqueness constraint.

        Concurrency: the report is created inside a transaction that first
        takes a row lock on the equipment (``select_for_update``). Two nearly
        simultaneous submits therefore serialize on that row and the second
        one observes the first report instead of creating a twin — repeated
        clicks or racing requests cannot slip a duplicate through.
        """
        try:
            with transaction.atomic():
                equipment = (
                    Equipment.objects.select_for_update().filter(pk=pk).first()
                )
                # Match the previous ``get_object()`` visibility rule: archived
                # equipment is hidden from requesters but reportable by staff.
                if equipment is None or (
                    not equipment.is_active and not request.user.is_gso_staff
                ):
                    return Response(
                        {"detail": "Not found."},
                        status=status.HTTP_404_NOT_FOUND,
                    )

                existing = (
                    MaintenanceRecord.objects.filter(
                        equipment=equipment,
                        reported_by=request.user,
                        status=MaintenanceRecord.Status.OPEN,
                    )
                    .order_by("-created_at")
                    .first()
                )
                if existing is not None:
                    return self._duplicate_report_response(existing)

                data = request.data.copy()
                data["equipment"] = equipment.id
                serializer = MaintenanceRecordSerializer(
                    data=data, context={"request": request}
                )
                serializer.is_valid(raise_exception=True)
                record = serializer.save(reported_by=request.user)
                reconcile_status(equipment)
        except IntegrityError:
            # Two requests that truly overlap can both pass the check above
            # before either commits; the partial unique constraint rejects the
            # second INSERT. Translate that lost race into the same friendly 400
            # instead of letting it surface as a server error.
            existing = MaintenanceRecord.objects.filter(
                equipment_id=pk,
                reported_by=request.user,
                status=MaintenanceRecord.Status.OPEN,
            ).first()
            if existing is None:
                raise
            return self._duplicate_report_response(existing)

        notify_staff(
            Notification.Type.MAINTENANCE,
            "Equipment maintenance report requires attention",
            f"An equipment issue was reported for {record.equipment.name}.",
            f"/equipment/{record.equipment_id}",
            event_key=f"maintenance-report:{record.pk}:opened",
        )
        return Response(
            MaintenanceRecordSerializer(record).data,
            status=status.HTTP_201_CREATED,
        )


class FacilityResourceViewSet(viewsets.ModelViewSet):
    """Admin configuration of which resources belong to which facility.

    The write side of the facility <-> equipment relationship. The reservation
    form reads the very same rows through ``GET /api/facilities/{id}/resources/``
    (facility-scoped), while this endpoint lets administrators assign, edit, and
    remove resources for a facility without touching code or the database.

    Writes require GSU staff; reads require authentication. Deleting an
    assignment never touches reservation history, because reservations
    reference ``Equipment``, not the assignment row.
    """

    queryset = (
        FacilityResource.objects.select_related("equipment__category", "facility")
        .prefetch_related("equipment__equipment_images")
        .all()
    )
    permission_classes = [IsGsoStaffOrReadOnly, IsAccountApprovedOrReadOnly]
    pagination_class = None
    search_fields = ("equipment__name", "facility__name", "description")

    def get_serializer_class(self):
        if self.action in ("create", "update", "partial_update"):
            return FacilityResourceWriteSerializer
        return FacilityResourceSerializer

    def get_queryset(self):
        qs = super().get_queryset()
        # Archived equipment is not part of the active inventory: it is hidden
        # from the equipment list and the reservation form, so its assignments
        # must not surface here either. The assignment rows are kept so that
        # restoring the equipment restores its facility configuration, but they
        # are never exposed while the equipment is archived.
        qs = qs.filter(equipment__is_active=True)
        facility = self.request.query_params.get("facility")
        if facility:
            qs = qs.filter(facility_id=facility)
        # Active assignments are the norm; administrators can opt in to see
        # deactivated rows (e.g. to reactivate one) instead of losing them.
        if self.request.query_params.get("include_inactive") != "true":
            qs = qs.filter(is_active=True)
        return qs

    def _read(self, instance, status_code=status.HTTP_200_OK):
        """Answer mutations with the full read representation."""
        serializer = FacilityResourceSerializer(
            instance, context=self.get_serializer_context()
        )
        return Response(serializer.data, status=status_code)

    def _audit(self, resource, detail):
        AuditLog.record(
            self.request.user,
            AuditLog.Action.FACILITY_EDITED,
            object_type="facility",
            object_id=resource.facility_id,
            object_repr=resource.facility.name,
            detail=detail,
        )

    def create(self, request, *args, **kwargs):
        serializer = self.get_serializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        resource = serializer.save()
        self._audit(
            resource,
            f"Assigned {resource.equipment.name} to {resource.facility.name}",
        )
        return self._read(resource, status.HTTP_201_CREATED)

    def update(self, request, *args, **kwargs):
        partial = kwargs.pop("partial", False)
        resource = self.get_object()
        serializer = self.get_serializer(resource, data=request.data, partial=partial)
        serializer.is_valid(raise_exception=True)
        resource = serializer.save()
        self._audit(
            resource,
            (
                f"Updated resource configuration for {resource.equipment.name} "
                f"at {resource.facility.name}"
            ),
        )
        return self._read(resource)

    def destroy(self, request, *args, **kwargs):
        resource = self.get_object()
        # Captured before deletion: the FK rows are gone afterwards.
        detail = (
            f"Removed {resource.equipment.name} from {resource.facility.name}"
        )
        facility = resource.facility
        response = super().destroy(request, *args, **kwargs)
        AuditLog.record(
            request.user,
            AuditLog.Action.FACILITY_EDITED,
            object_type="facility",
            object_id=facility.id,
            object_repr=facility.name,
            detail=detail,
        )
        return response


class MaintenanceRecordViewSet(viewsets.ReadOnlyModelViewSet):
    queryset = MaintenanceRecord.objects.select_related("equipment", "reported_by").all()
    serializer_class = MaintenanceRecordSerializer
    search_fields = ("equipment__name", "description")

    @action(
        detail=True,
        methods=["post"],
        permission_classes=[IsGsoStaff, IsAccountApprovedOrReadOnly],
    )
    def resolve(self, request, pk=None):
        record = self.get_object()
        record.status = MaintenanceRecord.Status.RESOLVED
        record.resolved_at = timezone.now()
        record.save(update_fields=["status", "resolved_at"])
        reconcile_status(record.equipment)
        return Response(MaintenanceRecordSerializer(record).data)

    @action(
        detail=True,
        methods=["patch"],
        permission_classes=[IsAuthenticated, IsAccountApprovedOrReadOnly],
        url_path="edit",
    )
    def edit(self, request, pk=None):
        """Let a reporter revise their OWN open report in place.

        Ownership comes from the authenticated request, never from the payload
        or URL: a record belonging to another user is refused with 403, so a
        guessed report id cannot be used to modify someone else's report. Only
        the issue type, description, and photo are accepted (see
        ``MaintenanceReportEditSerializer``), the record keeps its id, creator,
        equipment, and creation timestamp, and no additional record is created.
        Resolved reports are no longer editable.
        """
        record = self.get_object()
        if record.reported_by_id != request.user.id:
            return Response(
                {"detail": "You can only edit your own maintenance report."},
                status=status.HTTP_403_FORBIDDEN,
            )
        if record.status != MaintenanceRecord.Status.OPEN:
            return Response(
                {
                    "detail": (
                        "This report has already been resolved and can no longer "
                        "be edited."
                    )
                },
                status=status.HTTP_400_BAD_REQUEST,
            )

        serializer = MaintenanceReportEditSerializer(
            record,
            data=request.data,
            partial=True,
            context={"request": request},
        )
        serializer.is_valid(raise_exception=True)
        serializer.save()
        return Response(MaintenanceRecordSerializer(record).data)


class EquipmentStatsView:
    """Used by the API root helper; stats are served through the viewset action."""
