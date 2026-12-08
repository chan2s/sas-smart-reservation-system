from decimal import Decimal

from rest_framework import serializers

from .models import (
    Equipment,
    EquipmentCategory,
    EquipmentImage,
    FacilityResource,
    MaintenanceRecord,
)
from .services import (
    committed_quantity,
    equipment_availability,
    equipment_stats,
    facility_resource_availability,
)

ALLOWED_IMAGE_TYPES = {
    "image/jpeg": ("JPEG", ".jpg"),
    "image/png": ("PNG", ".png"),
    "image/webp": ("WEBP", ".webp"),
}
MAX_IMAGE_SIZE = 5 * 1024 * 1024  # 5 MB

#: Most files a single gallery upload request may carry.
MAX_IMAGES_PER_UPLOAD = 20


def validate_equipment_image(value):
    """Validate one uploaded equipment image.

    The single shared validator for every image entry point (the legacy
    ``Equipment.image`` field and the gallery upload endpoint), so both paths
    accept exactly the same formats and reject with the same messages.

    Returns the file unchanged, or raises ``serializers.ValidationError``.
    Never trusts the client-provided content type on its own: the bytes are
    verified with Pillow so a renamed non-image file is rejected too.
    """
    if value is None:
        return None

    img_type = getattr(value, "content_type", None)
    if img_type not in ALLOWED_IMAGE_TYPES:
        raise serializers.ValidationError(
            f"Image must be JPG, PNG, or WEBP. The uploaded file uses ``{img_type or 'unknown'}``."
        )

    size = getattr(value, "size", 0)
    if size and size > MAX_IMAGE_SIZE:
        raise serializers.ValidationError(
            f"Image must be smaller than 5 MB. The uploaded file is {size / 1024 / 1024:.1f} MB."
        )

    try:
        import PIL.Image as _Image

        with _Image.open(value) as img:
            img.verify()
    except Exception as exc:
        raise serializers.ValidationError(
            "Image must be JPG, PNG, or WEBP. The uploaded file could not be read as an image."
        ) from exc

    return value


def _absolute_image_url(image, request):
    """Browser-usable URL for a stored image, or None when there is none."""
    if not image:
        return None
    url = image.url
    if request is not None:
        return request.build_absolute_uri(url)
    return url


class EquipmentCategorySerializer(serializers.ModelSerializer):
    class Meta:
        model = EquipmentCategory
        fields = ("id", "name", "icon", "description")


class EquipmentImageSerializer(serializers.ModelSerializer):
    """One gallery image, as the frontend consumes it."""

    url = serializers.SerializerMethodField()

    class Meta:
        model = EquipmentImage
        fields = ("id", "url", "caption", "display_order", "is_primary")

    def get_url(self, obj):
        return _absolute_image_url(obj.image, self.context.get("request"))


class EquipmentSerializer(serializers.ModelSerializer):
    category = EquipmentCategorySerializer(read_only=True)
    category_id = serializers.PrimaryKeyRelatedField(
        source="category", queryset=EquipmentCategory.objects.all(), write_only=True
    )
    image = serializers.FileField(required=False, allow_null=True)
    images = serializers.SerializerMethodField()
    condition_label = serializers.CharField(source="get_condition_display", read_only=True)
    status_label = serializers.CharField(source="get_status_display", read_only=True)
    pricing_method_label = serializers.CharField(
        source="get_pricing_method_display", read_only=True
    )
    availability = serializers.SerializerMethodField()
    reservation_breakdown = serializers.SerializerMethodField()
    has_history = serializers.SerializerMethodField()
    is_active = serializers.BooleanField(required=False)
    #: Rental pricing is configured only through the equipment endpoints, which
    #: are staff-only (``IsGsoStaffOrReadOnly``): requesters can read the
    #: configured rates but can never change them. ``0`` means "not configured",
    #: in which case ``pricing.quote_fees`` falls back to the legacy item price
    #: and then to the per-category ``PricingRule``.
    price = serializers.DecimalField(
        max_digits=10,
        decimal_places=2,
        min_value=Decimal("0.00"),
        required=False,
    )
    unit_price = serializers.DecimalField(
        max_digits=12,
        decimal_places=2,
        min_value=Decimal("0.00"),
        required=False,
    )
    half_day_price = serializers.DecimalField(
        max_digits=12,
        decimal_places=2,
        min_value=Decimal("0.00"),
        required=False,
    )
    whole_day_price = serializers.DecimalField(
        max_digits=12,
        decimal_places=2,
        min_value=Decimal("0.00"),
        required=False,
    )
    hourly_rate = serializers.DecimalField(
        max_digits=12,
        decimal_places=2,
        min_value=Decimal("0.00"),
        required=False,
    )
    package_price = serializers.DecimalField(
        max_digits=12,
        decimal_places=2,
        min_value=Decimal("0.00"),
        required=False,
    )
    operator_fee = serializers.DecimalField(
        max_digits=12,
        decimal_places=2,
        min_value=Decimal("0.00"),
        required=False,
    )

    class Meta:
        model = Equipment
        fields = (
            "id",
            "name",
            "category",
            "category_id",
            "description",
            "total_quantity",
            "unit",
            "pricing_method",
            "pricing_method_label",
            "price",
            "unit_price",
            "half_day_price",
            "whole_day_price",
            "hourly_rate",
            "package_price",
            "operator_fee",
            "condition",
            "condition_label",
            "status",
            "status_label",
            "storage_location",
            "asset_code",
            "image",
            "images",
            "notes",
            "is_active",
            "has_history",
            "availability",
            "reservation_breakdown",
            "created_at",
            "updated_at",
        )
        read_only_fields = ("availability", "has_history")

    def get_images(self, obj):
        """The gallery, ordered by the model's ordering.

        Backward compatibility: equipment whose only picture lives in the
        legacy single-image field is exposed as a one-entry gallery (with a
        null id, because there is no gallery row to act on) instead of
        returning an empty collection. The frontend never has to special-case
        old records, and an empty list always means "no images at all".
        """
        gallery = list(obj.equipment_images.all())
        if gallery:
            return EquipmentImageSerializer(
                gallery, many=True, context=self.context
            ).data

        legacy_url = _absolute_image_url(getattr(obj, "image", None), self.context.get("request"))
        if not legacy_url:
            return []
        return [
            {
                "id": None,
                "url": legacy_url,
                "caption": "",
                "display_order": 0,
                "is_primary": True,
            }
        ]

    def validate_image(self, value):
        """Validate the legacy single-image field.

        Accepts JPG, PNG, or WEBP up to 5 MB and verifies the bytes with
        Pillow, so a renamed non-image file gets a clear error instead of a
        generic Django failure.
        """
        return validate_equipment_image(value)

    def get_availability(self, obj):
        request = self.context.get("request")
        return equipment_availability(obj, request)

    def get_has_history(self, obj):
        """True when the item must be archived (not hard-deleted) on removal.

        Matches the destroy() decision: reservation or maintenance history
        both preserve the record.
        """
        return bool(
            getattr(obj, "_has_reservation_history", obj.reservation_items.exists())
            or getattr(obj, "_has_maintenance_history", obj.maintenance_records.exists())
        )

    def get_reservation_breakdown(self, obj):
        request = self.context.get("request")
        from .services import equipment_reservation_breakdown
        date_str = request.query_params.get("date") if request else None
        start = request.query_params.get("start") if request else None
        end = request.query_params.get("end") if request else None
        return equipment_reservation_breakdown(obj.id, date_str, start, end)

    def validate(self, attrs):
        """Keep form-parsed writes from accidentally deactivating equipment.

        DRF's HTML form parsers (multipart/form-data, x-www-form-urlencoded)
        coerce a *missing* boolean checkbox to ``False``. The equipment form
        sends FormData (to support image uploads) without an ``is_active``
        field, so without this guard every create/edit via the form would
        silently archive the item. Creates always start active; updates keep
        the current value unless the caller explicitly changes it (JSON
        callers keep full control).
        """
        request = self.context.get("request")
        content_type = (request.content_type or "") if request else ""
        if "form" in content_type:
            if self.instance is not None:
                attrs["is_active"] = self.instance.is_active
            else:
                attrs["is_active"] = True
        active = attrs.get("is_active", self.instance.is_active if self.instance else True)
        name = attrs.get("name", self.instance.name if self.instance else "").strip()
        if active and name.casefold() not in {"led wall", "sound system", "plastic chairs"}:
            raise serializers.ValidationError({"name": "Only LED Wall, Sound System, and Plastic Chairs are in the official rental catalog."})
        category = attrs.get("category", self.instance.category if self.instance else None)
        if active and category and (
            category.name.casefold() != name.casefold() or not category.is_active
        ):
            raise serializers.ValidationError({"category_id": "Use the matching active category from the official equipment catalog."})

        attrs = self._validate_pricing(attrs)
        return attrs

    def _validate_pricing(self, attrs):
        """Validate and reconcile the rental pricing configuration.

        ``price`` is the legacy per-item value, while ``unit_price`` is the
        configured per-unit rate the pricing service reads first. For per-unit
        equipment the two are kept in sync (whichever the caller sent wins), so
        an older client that only knows ``price`` keeps working and no second,
        divergent pricing source is created. Duration-based equipment must have
        a whole-day rate, because otherwise the item would silently fall back to
        a different pricing basis.
        """
        method = attrs.get(
            "pricing_method",
            self.instance.pricing_method
            if self.instance is not None
            else Equipment.PricingMethod.PER_UNIT,
        )

        def resolved(field):
            if field in attrs:
                return attrs[field]
            if self.instance is not None:
                return getattr(self.instance, field)
            return Decimal("0.00")

        if method == Equipment.PricingMethod.DURATION and resolved("whole_day_price") <= 0:
            raise serializers.ValidationError(
                {
                    "whole_day_price": (
                        "Set the whole-day rental price for duration-based pricing. "
                        "Use per-unit pricing for quantity-based equipment."
                    )
                }
            )

        if method == Equipment.PricingMethod.PER_UNIT:
            if "unit_price" in attrs:
                attrs["price"] = attrs["unit_price"]
            elif "price" in attrs:
                attrs["unit_price"] = attrs["price"]

        return attrs

    def create(self, validated_data):
        """Keep the legacy price column populated for new equipment."""
        if not validated_data.get("price") and validated_data.get("unit_price"):
            validated_data["price"] = validated_data["unit_price"]
        return super().create(validated_data)

    def validate_total_quantity(self, value):
        """Inventory must never drop below what is already committed.

        Units currently reserved by active reservations or under open
        maintenance cannot simply disappear, otherwise existing reservations
        would be impossible to fulfill.
        """
        instance = self.instance
        if instance is not None and value < instance.total_quantity:
            committed = committed_quantity(instance)
            if value < committed:
                raise serializers.ValidationError(
                    f"Cannot reduce inventory to {value}. {committed} units are "
                    f"currently committed to reservations or maintenance. "
                    f"The total quantity must be at least {committed}."
                )
        return value

    def update(self, instance, validated_data):
        """Update equipment and clean up replaced/removed images.

        The old image is deleted from storage only when the update succeeds
        and the stored value actually changed away from the previous image.
        When equipment is archived rather than deleted, the image is preserved
        because it remains part of the historical record.
        """
        previous_image = instance.image
        new_image = validated_data.get("image", previous_image)
        result = super().update(instance, validated_data)

        if previous_image is not None and previous_image != new_image:
            if previous_image.name and hasattr(previous_image, "storage"):
                try:
                    previous_image.storage.delete(previous_image.name)
                except Exception:
                    pass

        return result


class EquipmentDetailSerializer(EquipmentSerializer):
    open_maintenance = serializers.SerializerMethodField()
    my_open_report = serializers.SerializerMethodField()

    class Meta(EquipmentSerializer.Meta):
        fields = EquipmentSerializer.Meta.fields + ("open_maintenance", "my_open_report")

    def get_open_maintenance(self, obj):
        return obj.maintenance_records.filter(status=MaintenanceRecord.Status.OPEN).count()

    def get_my_open_report(self, obj):
        """The caller's own OPEN maintenance report for this item, or None.

        Drives the detail page's "Report an issue" → "Edit my report" switch.
        Only the requesting user's own record is ever exposed (matched by the
        authenticated ``reported_by``), so ownership is decided server-side and
        a requester is never handed another user's report through this field.
        Resolved reports are excluded, which is exactly what re-permits a new
        report once the previous one has been handled.
        """
        request = self.context.get("request")
        user = getattr(request, "user", None)
        if user is None or not user.is_authenticated:
            return None
        record = (
            obj.maintenance_records.filter(
                reported_by=user, status=MaintenanceRecord.Status.OPEN
            )
            .order_by("-created_at")
            .first()
        )
        if record is None:
            return None
        return MaintenanceRecordSerializer(record, context=self.context).data


class PublicEquipmentSerializer(EquipmentSerializer):
    """Equipment fields suitable for unauthenticated catalog browsing."""

    status = serializers.SerializerMethodField()
    status_label = serializers.SerializerMethodField()

    class Meta(EquipmentSerializer.Meta):
        fields = (
            "id",
            "name",
            "category",
            "description",
            "total_quantity",
            "unit",
            "pricing_method",
            "pricing_method_label",
            "price",
            "unit_price",
            "half_day_price",
            "whole_day_price",
            "hourly_rate",
            "package_price",
            "operator_fee",
            "status",
            "status_label",
            "image",
            "images",
            "is_active",
            "availability",
        )
        read_only_fields = fields

    def get_availability(self, obj):
        """Expose only counts and a public availability state."""
        availability = equipment_availability(obj, self.context.get("request"))
        if availability["available"] <= 0:
            status = "UNAVAILABLE"
        elif availability["available"] < availability["total"]:
            status = "PARTIALLY_AVAILABLE"
        else:
            status = "AVAILABLE"
        return {
            "total": availability["total"],
            "available": availability["available"],
            "status": status,
        }

    def get_status(self, obj):
        return (
            "AVAILABLE"
            if obj.status == Equipment.Status.AVAILABLE
            else "UNAVAILABLE"
        )

    def get_status_label(self, obj):
        return "Available" if obj.status == Equipment.Status.AVAILABLE else "Unavailable"


class FacilityResourceSerializer(serializers.ModelSerializer):
    """A facility's own resource, as the reservation form consumes it.

    Piictures come from the equipment gallery (legacy single image included as
    a fallback), so the existing image feature is preserved. ``availability``
    is window-aware via ``date``/``start``/``end`` query params and is capped
    by the facility's assigned quantity.
    """

    equipment_id = serializers.IntegerField(source="equipment.id", read_only=True)
    name = serializers.CharField(source="equipment.name", read_only=True)
    equipment_description = serializers.CharField(
        source="equipment.description", read_only=True
    )
    category = EquipmentCategorySerializer(source="equipment.category", read_only=True)
    unit = serializers.CharField(source="equipment.unit", read_only=True)
    condition = serializers.CharField(source="equipment.condition", read_only=True)
    condition_label = serializers.CharField(
        source="equipment.get_condition_display", read_only=True
    )
    equipment_status = serializers.CharField(source="equipment.status", read_only=True)
    status_label = serializers.CharField(source="get_status_display", read_only=True)
    quantity = serializers.IntegerField(source="effective_quantity", read_only=True)
    total_quantity = serializers.IntegerField(
        source="equipment.total_quantity", read_only=True
    )
    additional_fee = serializers.DecimalField(
        max_digits=12, decimal_places=2, read_only=True
    )
    operator_fee = serializers.DecimalField(
        max_digits=12, decimal_places=2, read_only=True
    )
    availability = serializers.SerializerMethodField()
    image = serializers.SerializerMethodField()
    images = serializers.SerializerMethodField()

    class Meta:
        model = FacilityResource
        fields = (
            "id",
            "facility",
            "equipment_id",
            "name",
            "equipment_description",
            "category",
            "unit",
            "condition",
            "condition_label",
            "equipment_status",
            "allocation_type",
            "status",
            "status_label",
            "quantity",
            "total_quantity",
            "description",
            "notes",
            "additional_fee",
            "operator_available",
            "operator_required",
            "operator_fee",
            "display_order",
            "is_active",
            "availability",
            "image",
            "images",
        )

    def _window(self):
        request = self.context.get("request")
        if request is None:
            return None, None, None
        params = request.query_params
        return params.get("date"), params.get("start"), params.get("end")

    def get_availability(self, obj):
        date_str, start, end = self._window()
        return facility_resource_availability(obj, date_str, start, end)

    def _gallery(self, equipment):
        gallery = list(equipment.equipment_images.all())
        if gallery:
            return EquipmentImageSerializer(
                gallery, many=True, context=self.context
            ).data
        legacy_url = _absolute_image_url(
            getattr(equipment, "image", None), self.context.get("request")
        )
        if not legacy_url:
            return []
        return [
            {
                "id": None,
                "url": legacy_url,
                "caption": "",
                "display_order": 0,
                "is_primary": True,
            }
        ]

    def get_images(self, obj):
        return self._gallery(obj.equipment)

    def get_image(self, obj):
        images = self._gallery(obj.equipment)
        if images:
            return images[0]["url"]
        return None


class FacilityResourceWriteSerializer(serializers.ModelSerializer):
    """Writable admin view of one facility <-> equipment assignment.

    The read serializer (:class:`FacilityResourceSerializer`) carries a lot of
    derived/display data for the reservation form; this one exposes only what
    an administrator configures. ``FacilityResourceViewSet`` still answers
    create/update with the read serializer, so the admin UI always receives
    the complete row.
    """

    class Meta:
        model = FacilityResource
        fields = (
            "id",
            "facility",
            "equipment",
            "allocation_type",
            "quantity",
            "status",
            "additional_fee",
            "operator_available",
            "operator_required",
            "operator_fee",
            "description",
            "notes",
            "display_order",
            "is_active",
        )
        # Suppress DRF's generic unique-together message; ``validate`` below
        # explains exactly which item is already assigned to which facility.
        validators = []
        read_only_fields = (
            "additional_fee",
            "operator_available",
            "operator_required",
            "operator_fee",
        )

    def validate(self, attrs):
        facility = attrs.get("facility") or getattr(self.instance, "facility", None)
        equipment = attrs.get("equipment") or getattr(self.instance, "equipment", None)
        if facility and equipment:
            clash = FacilityResource.objects.filter(
                facility=facility, equipment=equipment
            )
            if self.instance is not None:
                clash = clash.exclude(pk=self.instance.pk)
            if clash.exists():
                raise serializers.ValidationError(
                    {
                        "equipment": (
                            f"{equipment.name} is already assigned to "
                            f"{facility.name}. Edit that assignment instead."
                        )
                    }
                )

            allocation_type = attrs.get(
                "allocation_type",
                getattr(self.instance, "allocation_type", FacilityResource.AllocationType.RESERVABLE),
            )
            if allocation_type == FacilityResource.AllocationType.FIXED:
                fixed_elsewhere = FacilityResource.objects.filter(
                    equipment=equipment,
                    allocation_type=FacilityResource.AllocationType.FIXED,
                )
                if self.instance is not None:
                    fixed_elsewhere = fixed_elsewhere.exclude(pk=self.instance.pk)
                if fixed_elsewhere.exclude(facility=facility).exists():
                    raise serializers.ValidationError(
                        {
                            "allocation_type": (
                                "Fixed equipment can be permanently installed at only "
                                "one facility."
                            )
                        }
                    )

        # A required operator service must also be selectable, otherwise the
        # fee would be charged for a line the reservation form never shows.
        operator_required = attrs.get(
            "operator_required", getattr(self.instance, "operator_required", False)
        )
        if operator_required:
            attrs["operator_available"] = True
        return attrs


class MaintenanceRecordSerializer(serializers.ModelSerializer):
    equipment_name = serializers.CharField(source="equipment.name", read_only=True)
    issue_type_label = serializers.CharField(source="get_issue_type_display", read_only=True)
    status_label = serializers.CharField(source="get_status_display", read_only=True)
    reported_by_name = serializers.CharField(source="reported_by.display_name", read_only=True, default="")
    # Declared as a plain FileField (like Equipment.image) so ``validate_photo``
    # applies the shared rules below. Django's ImageField would accept ANY
    # decodable image (GIF included), which is not the app's upload policy.
    photo = serializers.FileField(required=False, allow_null=True)

    class Meta:
        model = MaintenanceRecord
        fields = (
            "id",
            "equipment",
            "equipment_name",
            "quantity",
            "issue_type",
            "issue_type_label",
            "description",
            "photo",
            "reported_by",
            "reported_by_name",
            "status",
            "status_label",
            "created_at",
            "resolved_at",
        )
        read_only_fields = ("reported_by", "status", "resolved_at")

    def validate_photo(self, value):
        """Apply the shared upload rules to maintenance photos.

        Issue reports accept an optional photo, so it must go through the same
        validator as every other upload (JPG/PNG/WEBP, at most 5 MB, real
        image bytes) instead of accepting any file Django's ImageField allows.
        """
        return validate_equipment_image(value)

    def update(self, instance, validated_data):
        """Clean up replaced/removed maintenance photos on update."""
        previous_photo = instance.photo
        new_photo = validated_data.get("photo", previous_photo)
        result = super().update(instance, validated_data)

        if previous_photo is not None and previous_photo != new_photo:
            if previous_photo.name and hasattr(previous_photo, "storage"):
                try:
                    previous_photo.storage.delete(previous_photo.name)
                except Exception:
                    pass

        return result


class MaintenanceReportEditSerializer(MaintenanceRecordSerializer):
    """Requester-facing edit of their own OPEN issue report.

    Deliberately narrower than the full serializer: only the fields a reporter
    actually owns are accepted — the issue type, the description, and an
    optional photo. Equipment, reporter, quantity, and status are read-only, so
    a report can neither be moved to a different item nor reassigned to another
    user through the API. ``validate_photo`` and the storage-cleanup ``update``
    are inherited from the base serializer, so edits follow the same upload
    rules as the report form.
    """

    class Meta(MaintenanceRecordSerializer.Meta):
        fields = (
            "id",
            "equipment",
            "equipment_name",
            "issue_type",
            "issue_type_label",
            "description",
            "photo",
            "reported_by",
            "reported_by_name",
            "status",
            "status_label",
            "created_at",
            "resolved_at",
        )
        read_only_fields = (
            "equipment",
            "reported_by",
            "status",
            "resolved_at",
        )


class EquipmentStatsSerializer(serializers.Serializer):
    equipment_types = serializers.IntegerField()
    total_units = serializers.IntegerField()
    available_units = serializers.IntegerField()
    reserved_units = serializers.IntegerField()
    under_maintenance_units = serializers.IntegerField()
    unavailable_units = serializers.IntegerField()
    damaged_records = serializers.IntegerField()


class EquipmentStatsViewMixin:
    """Shared stats computation for equipment endpoints."""

    def get_stats(self, request):
        return equipment_stats(request)
