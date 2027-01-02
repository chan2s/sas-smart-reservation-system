"""External-organization endpoints (affiliation, registration, verification).

Design rules (see the task's Security section):

* Google identifies the person; this module identifies what they represent.
  Nothing here participates in authentication — every endpoint requires an
  already-authenticated user.
* A client NEVER sends an organization id that is trusted. The organization a
  user may read or act on is always reached through
  ``request.user.organization_ref``.
* Approval is a staff action and is always recorded in the audit log.
"""

from django.db import transaction
from django.db.models import Count
from rest_framework import generics, permissions, status
from rest_framework.response import Response

from accounts.models import AuditLog, Organization, User
from accounts.organization_registry import duplicate_groups
from accounts.permissions import IsAccountApprovedOrReadOnly, IsGsoStaff
from accounts.serializers import (
    AffiliationUpdateSerializer,
    OrganizationAdminUpdateSerializer,
    OrganizationBriefSerializer,
    OrganizationListSerializer,
    OrganizationSerializer,
    OrganizationVerificationSerializer,
)

# External registration fields that may be edited by the organization's own
# members through the affiliation form.
_EDITABLE_ORGANIZATION_FIELDS = (
    "organization_name",
    "organization_type",
    "contact_person",
    "contact_email",
    "contact_number",
    "address",
    "purpose",
)


def _affiliation_payload(user) -> dict:
    """The affiliation block the frontend profile/onboarding pages render."""
    organization = user.organization_ref
    return {
        "affiliation": user.affiliation,
        "affiliation_label": user.get_affiliation_display() if user.affiliation else "",
        "has_affiliation": user.has_affiliation,
        "organization_text": user.organization,
        "organization": (
            OrganizationListSerializer(organization).data if organization else None
        ),
        "organization_verification_status": user.organization_verification_status,
        "can_create_reservations": user.can_create_reservations,
        "reservation_block_reason": user.reservation_block_reason,
    }


class MyAffiliationView(generics.GenericAPIView):
    """GET /api/auth/affiliation/ — the caller's own affiliation summary.

    Only ever returns the caller's own organization; there is no id to tamper
    with. POST sets the affiliation and, for external organizations, registers
    (or updates) the caller's organization.
    """

    permission_classes = [
        permissions.IsAuthenticated,
        IsAccountApprovedOrReadOnly,
    ]
    serializer_class = AffiliationUpdateSerializer

    def get(self, request):
        return Response(_affiliation_payload(request.user))

    def post(self, request):
        serializer = AffiliationUpdateSerializer(
            data=request.data, context={"request": request}
        )
        serializer.is_valid(raise_exception=True)
        data = serializer.validated_data

        user = request.user
        previous_affiliation = user.affiliation
        affiliation = data["affiliation"]

        # Once attached to an EXTERNAL organization, a user cannot
        # re-affiliate themselves out of the external restrictions (that would
        # be a way to bypass the Pending/Rejected/Suspended block). Only GSU
        # staff may move a user off an external organization. An internal
        # organization link is a normal managed selection and may be changed.
        if (
            user.organization_ref_id
            and user.organization_ref.organization_type
            != Organization.OrganizationType.INTERNAL
            and affiliation != User.Affiliation.EXTERNAL_ORGANIZATION
        ):
            return Response(
                {
                    "detail": (
                        "Your account is linked to an external organization. "
                        "Contact the GSU Office to change your affiliation."
                    )
                },
                status=status.HTTP_400_BAD_REQUEST,
            )

        with transaction.atomic():
            if affiliation == User.Affiliation.EXTERNAL_ORGANIZATION:
                organization = user.organization_ref
                if organization is not None and (
                    organization.verification_status
                    == Organization.VerificationStatus.SUSPENDED
                ):
                    return Response(
                        {
                            "detail": (
                                "Your organization is suspended. Contact the GSU "
                                "Office to reactivate it."
                            )
                        },
                        status=status.HTTP_400_BAD_REQUEST,
                    )

                registration_fields = {
                    field: data[field]
                    for field in _EDITABLE_ORGANIZATION_FIELDS
                    if field in data
                }

                if organization is None:
                    organization = Organization.objects.create(
                        created_by=user,
                        verification_status=Organization.VerificationStatus.PENDING,
                        **registration_fields,
                    )
                    AuditLog.record(
                        user,
                        AuditLog.Action.ORGANIZATION_REGISTERED,
                        object_type="organization",
                        object_id=organization.pk,
                        object_repr=str(organization),
                        detail="External organization registration submitted",
                        request=request,
                    )
                else:
                    # Same organization — update it in place (never a switch).
                    for field, value in registration_fields.items():
                        setattr(organization, field, value)
                    update_fields = list(registration_fields.keys())
                    # A rejected registration that is edited becomes a fresh
                    # submission and must be re-reviewed.
                    if (
                        organization.verification_status
                        == Organization.VerificationStatus.REJECTED
                    ):
                        organization.verification_status = (
                            Organization.VerificationStatus.PENDING
                        )
                        organization.review_notes = ""
                        organization.reviewed_by = None
                        organization.reviewed_at = None
                        update_fields += [
                            "verification_status",
                            "review_notes",
                            "reviewed_by",
                            "reviewed_at",
                        ]
                    if update_fields:
                        organization.save(update_fields=update_fields + ["updated_at"])
                        AuditLog.record(
                            user,
                            AuditLog.Action.ORGANIZATION_UPDATED,
                            object_type="organization",
                            object_id=organization.pk,
                            object_repr=str(organization),
                            detail="Organization details resubmitted",
                            request=request,
                        )

                user.affiliation = affiliation
                user.organization_ref = organization
                user.save(update_fields=["affiliation", "organization_ref"])
            else:
                # Internal NORSU affiliation: optionally link a managed
                # internal organization (validated as INTERNAL + active in the
                # serializer). The free-text unit is kept as a legacy
                # fallback for departments outside the managed list.
                user.affiliation = affiliation
                update_fields = ["affiliation"]
                if "organization" in data:
                    user.organization = data["organization"]
                    update_fields.append("organization")
                if "organization_id" in data:
                    user.organization_ref = data.get("_internal_organization")
                    update_fields.append("organization_ref")
                user.save(update_fields=update_fields)

        if previous_affiliation != affiliation:
            AuditLog.record(
                user,
                AuditLog.Action.AFFILIATION_CHANGED,
                object_type="user",
                object_id=user.pk,
                object_repr=user.display_name,
                detail=(
                    f"Affiliation set to {user.get_affiliation_display()}"
                    if affiliation
                    else "Affiliation cleared"
                ),
                request=request,
            )

        return Response(_affiliation_payload(user))


class InternalOrganizationListView(generics.ListAPIView):
    """GET /api/auth/internal-organizations/ — active managed internal orgs.

    Public: the sign-up form needs the list before the visitor has an account.
    Only the brief identity fields are exposed — never contact details,
    members, or external organizations.
    """

    permission_classes = [permissions.AllowAny]
    serializer_class = OrganizationBriefSerializer
    pagination_class = None

    def get_serializer_class(self):
        # Only authenticated GSU staff get the configured contact email (used
        # to pre-fill the recipient on an administrator-created reservation).
        # Public callers keep the identity-only brief.
        user = getattr(self.request, "user", None)
        if user is not None and user.is_authenticated and user.is_gso_staff:
            from .serializers import OrganizationStaffBriefSerializer

            return OrganizationStaffBriefSerializer
        return OrganizationBriefSerializer

    def get_queryset(self):
        return Organization.objects.filter(
            organization_type=Organization.OrganizationType.INTERNAL,
            is_active=True,
        ).order_by("organization_name")


class OrganizationListView(generics.ListAPIView):
    """GET /api/auth/organizations/ — staff verification queue.

    Filters: ``?status=`` (verification status), ``?type=`` (organization
    type), ``?search=`` (code / name / contact).
    """

    permission_classes = [permissions.IsAuthenticated, IsGsoStaff]
    serializer_class = OrganizationListSerializer

    def get_queryset(self):
        from django.db.models import Q

        qs = (
            Organization.objects.select_related("created_by", "reviewed_by")
            .annotate(
                stats_total_reservations=Count(
                    "organization_reservations", distinct=True
                )
            )
        )
        type_filter = self.request.query_params.get("type")
        if type_filter:
            qs = qs.filter(organization_type=type_filter)
        else:
            # Default view is the external-organization registry: managed
            # INTERNAL organizations are only listed when explicitly requested
            # with ?type=INTERNAL (or ?type=).
            qs = qs.exclude(
                organization_type=Organization.OrganizationType.INTERNAL
            )
        status_filter = self.request.query_params.get("status")
        if status_filter:
            qs = qs.filter(verification_status=status_filter)
        is_active = self.request.query_params.get("is_active")
        if is_active in ("true", "false"):
            qs = qs.filter(is_active=is_active == "true")
        search = (self.request.query_params.get("search") or "").strip()
        if search:
            qs = qs.filter(
                Q(organization_code__icontains=search)
                | Q(organization_name__icontains=search)
                | Q(normalized_name__icontains=search.lower())
                | Q(acronym__icontains=search)
                | Q(contact_person__icontains=search)
                | Q(contact_email__icontains=search)
                | Q(contact_number__icontains=search)
            )
        return qs.order_by("-last_reservation_date", "organization_name")


class OrganizationDetailView(generics.RetrieveAPIView):
    """GET /api/auth/organizations/<pk>/ — details + members (staff only).

    Members are only reachable from here: an external user can never list
    another organization's users.
    """

    permission_classes = [permissions.IsAuthenticated, IsGsoStaff]
    serializer_class = OrganizationSerializer
    queryset = Organization.objects.select_related(
        "created_by", "reviewed_by"
    ).prefetch_related("members")


class OrganizationUpdateView(generics.UpdateAPIView):
    """PATCH /api/auth/organizations/<pk>/ — edit registry details (staff only).

    Only the descriptive fields are editable; codes, verification status, and
    audit provenance stay under their dedicated workflows. The change is
    recorded in the audit log.
    """

    permission_classes = [
        permissions.IsAuthenticated,
        IsGsoStaff,
        IsAccountApprovedOrReadOnly,
    ]
    serializer_class = OrganizationAdminUpdateSerializer
    queryset = Organization.objects.all()

    def perform_update(self, serializer):
        organization = serializer.save()
        AuditLog.record(
            self.request.user,
            AuditLog.Action.ORGANIZATION_UPDATED,
            object_type="organization",
            object_id=organization.pk,
            object_repr=str(organization),
            detail="Organization details edited by GSU staff",
            request=self.request,
        )


class OrganizationReservationHistoryView(generics.ListAPIView):
    """GET /api/auth/organizations/<pk>/reservations/ — full history.

    Staff-only and paginated; each row is the same reservation summary the
    reservation list uses, so the history can link straight to the record.
    """

    permission_classes = [permissions.IsAuthenticated, IsGsoStaff]

    def get_serializer_class(self):
        from reservations.serializers import ReservationListSerializer

        return ReservationListSerializer

    def get_queryset(self):
        from reservations.models import Reservation

        return (
            Reservation.objects.filter(organization_ref_id=self.kwargs["pk"])
            .select_related("facility", "requester", "organization_ref")
            .prefetch_related("items__equipment__category", "events")
            .order_by("-date", "-id")
        )


class OrganizationDuplicateGroupsView(generics.GenericAPIView):
    """GET /api/auth/organizations/duplicates/ — same name, different types.

    Exact duplicates (same normalized name and type) cannot exist: the database
    constraint prevents them. This surfaces the remaining ambiguity for staff
    review instead of merging records automatically, because every merge would
    move historical reservations between organizations.
    """

    permission_classes = [permissions.IsAuthenticated, IsGsoStaff]

    def get(self, request):
        groups = []
        for group in duplicate_groups():
            organizations = Organization.objects.filter(
                normalized_name=group["normalized_name"]
            ).order_by("id")
            groups.append(
                {
                    "normalized_name": group["normalized_name"],
                    "organizations": OrganizationListSerializer(
                        organizations, many=True
                    ).data,
                }
            )
        return Response({"count": len(groups), "groups": groups})


class OrganizationVerifyView(generics.GenericAPIView):
    """POST /api/auth/organizations/<pk>/verify/ — staff decision.

    ``action`` is one of approve / reject / suspend / reactivate. Approving a
    suspended organization is treated as a reactivation and audited as such.
    """

    permission_classes = [
        permissions.IsAuthenticated,
        IsGsoStaff,
        IsAccountApprovedOrReadOnly,
    ]
    serializer_class = OrganizationVerificationSerializer

    def post(self, request, pk):
        try:
            organization = Organization.objects.get(pk=pk)
        except Organization.DoesNotExist:
            return Response(
                {"detail": "Organization not found."}, status=status.HTTP_404_NOT_FOUND
            )

        serializer = OrganizationVerificationSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        action = serializer.validated_data["action"]
        notes = serializer.validated_data.get("notes", "")

        # Managed internal organizations are never "verified" — they are
        # seeded APPROVED. For them, suspend/reject deactivate and
        # approve/reactivate reactivate, which hides them from selection and
        # blocks new reservations without touching historical records.
        if organization.organization_type == Organization.OrganizationType.INTERNAL:
            deactivating = action in (
                OrganizationVerificationSerializer.Action.SUSPEND,
                OrganizationVerificationSerializer.Action.REJECT,
            )
            organization.is_active = not deactivating
            organization.verification_status = Organization.VerificationStatus.APPROVED
            organization.review_notes = notes
            organization.reviewed_by = request.user
            from django.utils import timezone as _timezone

            organization.reviewed_at = _timezone.now()
            organization.save(
                update_fields=[
                    "is_active",
                    "verification_status",
                    "review_notes",
                    "reviewed_by",
                    "reviewed_at",
                    "updated_at",
                ]
            )
            AuditLog.record(
                request.user,
                AuditLog.Action.ORGANIZATION_SUSPENDED
                if deactivating
                else AuditLog.Action.ORGANIZATION_REACTIVATED,
                object_type="organization",
                object_id=organization.pk,
                object_repr=str(organization),
                detail=notes or ("Deactivated" if deactivating else "Activated"),
                request=request,
            )
            return Response(OrganizationSerializer(organization).data)

        new_status = OrganizationVerificationSerializer.STATUS_FOR_ACTION[action]
        was_suspended = (
            organization.verification_status == Organization.VerificationStatus.SUSPENDED
        )

        organization.verification_status = new_status
        organization.review_notes = notes
        organization.reviewed_by = request.user
        from django.utils import timezone

        organization.reviewed_at = timezone.now()
        organization.save(
            update_fields=[
                "verification_status",
                "review_notes",
                "reviewed_by",
                "reviewed_at",
                "updated_at",
            ]
        )

        if action == OrganizationVerificationSerializer.Action.REACTIVATE or (
            was_suspended and new_status == Organization.VerificationStatus.APPROVED
        ):
            audit_action = AuditLog.Action.ORGANIZATION_REACTIVATED
        else:
            audit_action = (
                OrganizationVerificationSerializer.AUDIT_ACTION_FOR_STATUS[new_status]
            )

        AuditLog.record(
            request.user,
            audit_action,
            object_type="organization",
            object_id=organization.pk,
            object_repr=str(organization),
            detail=notes or f"Status set to {organization.get_verification_status_display()}",
            request=request,
        )

        return Response(OrganizationSerializer(organization).data)
