import re
from decimal import Decimal
from pathlib import Path

from PIL import Image
from PIL import UnidentifiedImageError

from django.contrib.auth import get_user_model
from django.db import transaction
from django.utils import timezone
from rest_framework import serializers

from accounts.models import Organization
from accounts.organization_registry import (
    organization_type_from_reservation_type,
    resolve_organization,
)
from equipment.models import Equipment
from equipment.services import unassigned_equipment_for_facility
from facilities.models import Facility
from notifications.email_service import resolve_requester_email

from .models import (
    InspectionReport,
    Reservation,
    ReservationEvent,
    ReservationFee,
    ReservationItem,
    RescheduleRequest,
)
from .services.availability import EARLIEST_START_TIME, check_availability
from .services.pricing import snapshot_reservation_fees
from .services import payments as payment_service
from .services import workflow

User = get_user_model()


def validate_approval_letter_file(upload):
    if upload is None:
        return upload
    max_bytes = 5 * 1024 * 1024
    expected_formats = {
        ".jpg": "JPEG",
        ".jpeg": "JPEG",
        ".png": "PNG",
        ".webp": "WEBP",
    }
    if upload.size > max_bytes:
        raise serializers.ValidationError("The approval letter image must be 5 MB or smaller.")
    extension = Path(upload.name).suffix.lower()
    if extension not in expected_formats:
        raise serializers.ValidationError("Upload a JPG, JPEG, PNG, or WEBP image.")
    try:
        upload.seek(0)
        with Image.open(upload) as image:
            if image.format != expected_formats[extension]:
                raise serializers.ValidationError("Upload a valid JPG, PNG, or WEBP image.")
            if image.width * image.height > 40_000_000:
                raise serializers.ValidationError("The image dimensions are too large to upload safely.")
            image.verify()
    except (UnidentifiedImageError, Image.DecompressionBombError, OSError, ValueError):
        raise serializers.ValidationError("The uploaded file is not a valid image.")
    finally:
        upload.seek(0)
    return upload


def event_approval_document_status(reservation):
    if not reservation.is_internal:
        return Reservation.ApprovalDocumentStatus.NOT_REQUIRED
    return reservation.approval_document_status


def event_approval_document_status_label(reservation):
    status = event_approval_document_status(reservation)
    return dict(Reservation.ApprovalDocumentStatus.choices)[status]

# Public label map for organization types (also used by the public serializers
# module without importing account/user machinery).
ORGANIZATION_TYPE_LABELS = dict(Reservation.OrganizationType.choices)

REQUESTER_TYPE_LABELS = dict(Reservation.RequesterType.choices)

# Whole-number rule for expected_participants, shared by the create and
# resubmit serializers: every invalid value (decimals, negatives, non-numeric
# text) gets one clear, field-specific message instead of DRF's generic text.
# Declared on the concrete serializers because plain mixins never receive the
# SerializerMetaclass, so fields declared on them are silently ignored.
EXPECTED_PARTICIPANTS_ERROR_MESSAGES = {
    "invalid": "Expected participants must be a positive whole number.",
    "min_value": "Expected participants must be a positive whole number.",
}


def expected_participants_field():
    """Integer field mirroring the model column's own bounds (0..2147483647).

    Zero passes the min_value check and still reaches validate() for its
    "at least 1" message; negatives are rejected here. ``required=False``
    matches the model default, so an omitted value is likewise rejected by
    validate() instead of failing with a missing-field error.
    """
    return serializers.IntegerField(
        min_value=0,
        max_value=2147483647,
        required=False,
        error_messages=EXPECTED_PARTICIPANTS_ERROR_MESSAGES,
    )



class ReservationItemSerializer(serializers.ModelSerializer):
    equipment_id = serializers.IntegerField(source="equipment.id", read_only=True)
    equipment_name = serializers.CharField(source="equipment.name", read_only=True)
    category = serializers.CharField(source="equipment.category.name", read_only=True)
    condition = serializers.CharField(source="equipment.condition", read_only=True)

    class Meta:
        model = ReservationItem
        fields = (
            "id",
            "equipment",
            "equipment_id",
            "equipment_name",
            "category",
            "condition",
            "quantity",
            "operator_requested",
            "returned",
        )


class ReservationFeeSerializer(serializers.ModelSerializer):
    fee_type_label = serializers.CharField(source="get_fee_type_display", read_only=True)

    class Meta:
        model = ReservationFee
        fields = (
            "id",
            "fee_type",
            "fee_type_label",
            "description",
            "quantity",
            "unit",
            "unit_price",
            "subtotal",
            "created_at",
        )


class ReservationPaymentUpdateSerializer(serializers.Serializer):
    """Validated input for administrative payment tracking.

    Only the payment type and actual amount received are accepted. The
    required down payment/full payment is calculated by the backend from the
    reservation's snapshotted total and cannot be overridden by a client.
    """

    payment_type = serializers.ChoiceField(choices=Reservation.PaymentType.choices)
    amount_paid = serializers.DecimalField(
        max_digits=12,
        decimal_places=2,
        min_value=Decimal("0.00"),
        max_value=Decimal("9999999999.99"),
        default=Decimal("0.00"),
    )


class ReservationEventSerializer(serializers.ModelSerializer):
    event_type_label = serializers.CharField(source="get_event_type_display", read_only=True)
    actor_name = serializers.SerializerMethodField()

    class Meta:
        model = ReservationEvent
        fields = (
            "id",
            "event_type",
            "event_type_label",
            "actor",
            "actor_name",
            "from_status",
            "to_status",
            "message",
            "recipient_email",
            "created_at",
        )

    def get_actor_name(self, obj):
        # actor is nullable; external-submitted reservations have no account.
        return obj.actor.display_name if obj.actor else "Requester"


class InspectionReportSerializer(serializers.ModelSerializer):
    facility_condition_label = serializers.CharField(source="get_facility_condition_display", read_only=True)
    reported_by_name = serializers.CharField(source="reported_by.display_name", read_only=True, default="")

    class Meta:
        model = InspectionReport
        fields = (
            "id",
            "facility_condition",
            "facility_condition_label",
            "equipment_returned",
            "missing_items",
            "notes",
            "photo",
            "reported_by_name",
            "created_at",
        )


def _requester_fields(obj):
    """Requester identity resolved for campus and external reservations alike."""
    if (
        obj.organization_ref_id
        and obj.organization_ref.organization_type == Organization.OrganizationType.INTERNAL
        and not obj.requester_id
    ):
        return {
            "requester": obj.organization_ref.organization_name,
            "requester_type": obj.requester_type,
            "requester_type_label": "Internal Organization",
            "organization": obj.organization_ref.organization_name,
            "organization_type": Organization.OrganizationType.INTERNAL,
            "organization_type_label": obj.organization_ref.get_organization_type_display(),
            "contact_person": obj.contact_person,
            "contact_email": obj.contact_email,
        }
    if obj.requester_type == Reservation.RequesterType.EXTERNAL:
        return {
            "requester": obj.organization or obj.contact_person or "External Requester",
            "requester_type": obj.requester_type,
            "requester_type_label": obj.get_requester_type_display(),
            "organization": obj.organization,
            "organization_type": obj.organization_type,
            "organization_type_label": obj.get_organization_type_display(),
            "contact_person": obj.contact_person,
            "contact_email": obj.contact_email,
        }
    return {
        "requester": obj.requester.display_name if obj.requester else "—",
        "requester_type": obj.requester_type,
        "requester_type_label": obj.get_requester_type_display(),
        "organization": obj.organization,
        "organization_type": "",
        "organization_type_label": "",
        "contact_person": obj.contact_person,
        "contact_email": obj.requester.email if obj.requester else "",
    }


class ReservationListSerializer(serializers.ModelSerializer):
    facility = serializers.CharField(source="facility.name", read_only=True)
    facility_id = serializers.IntegerField(source="facility.id", read_only=True)
    facility_type = serializers.CharField(source="facility.facility_type", read_only=True)
    requester = serializers.CharField(source="requester_display_name", read_only=True)
    # Numeric id of the requester account — lets the frontend match it against
    # the authenticated user for ownership-aware actions (check-in, cancel).
    requester_id = serializers.IntegerField(read_only=True)
    requester_type = serializers.CharField(read_only=True)
    requester_type_label = serializers.CharField(read_only=True)
    affiliation = serializers.CharField(read_only=True)
    affiliation_label = serializers.CharField(read_only=True)
    # Resolved from the linked organization record (falling back to the
    # external snapshot) — the raw column is blank for campus reservations, so
    # reading it directly left the details page showing "—".
    organization_type = serializers.CharField(
        source="resolved_organization_type", read_only=True
    )
    organization_type_label = serializers.CharField(read_only=True)
    organization_code = serializers.CharField(read_only=True)
    contact_email = serializers.CharField(read_only=True)
    # The address every notification for this reservation actually goes to
    # (account email for campus requesters, contact email for external ones).
    # Shown read-only in the admin revision-request dialog.
    requester_email = serializers.SerializerMethodField()
    created_by_name = serializers.SerializerMethodField()
    status_label = serializers.CharField(source="get_status_display", read_only=True)
    # Human explanation of the current status — used for the expired notice.
    status_reason = serializers.SerializerMethodField()
    # Rebook / "request new schedule" traceability (see Reservation.rebooked_from).
    rebooked_from = serializers.PrimaryKeyRelatedField(read_only=True)
    # Administrative payment position (staff-only, external reservations only).
    # Payment status is derived here from the two amounts, never stored, so it
    # stays independent of the reservation status.
    payment = serializers.SerializerMethodField()
    rebooked_from_reference = serializers.SerializerMethodField()
    event_type_label = serializers.CharField(source="get_event_type_display", read_only=True)
    resources = serializers.SerializerMethodField()
    estimated_total = serializers.DecimalField(
        max_digits=12, decimal_places=2, read_only=True
    )
    fees = ReservationFeeSerializer(many=True, read_only=True)
    check_in_open_time = serializers.SerializerMethodField()
    check_in_window_open = serializers.SerializerMethodField()
    # Cancellation eligibility under the EXISTING policy, calculated here on
    # the backend (services.workflow.cancellation_eligibility — the same source
    # of truth the cancel endpoint enforces). The frontend only displays this
    # result; it never decides the policy and its value is never trusted.
    can_cancel = serializers.SerializerMethodField()
    cancellation_reason = serializers.SerializerMethodField()
    # Edit/resubmit eligibility, decided on the backend with the SAME rule the
    # ``resubmit`` endpoint enforces (owner or GSU staff, status PENDING). The
    # frontend only uses it to show or hide the edit affordance.
    can_edit = serializers.SerializerMethodField()
    # True when the reservation is awaiting review AND an administrator has
    # requested changes that have not been superseded by a decision — the
    # state in which the requester is expected to edit and resubmit.
    changes_requested = serializers.SerializerMethodField()
    confirmation_email_sent_at = serializers.DateTimeField(read_only=True)
    approval_email_status = serializers.CharField(read_only=True)
    approval_email_status_label = serializers.CharField(
        source="get_approval_email_status_display", read_only=True
    )
    generated_approval_status = serializers.CharField(read_only=True)
    generated_approval_status_label = serializers.CharField(
        source="get_generated_approval_status_display", read_only=True
    )
    generated_approval_error = serializers.SerializerMethodField()
    generated_approval_at = serializers.DateTimeField(read_only=True)
    gso_routing_letter_available = serializers.SerializerMethodField()
    gso_routing_letter_generated_at = serializers.SerializerMethodField()
    cas_routing_letter_available = serializers.SerializerMethodField()
    cas_routing_letter_generated_at = serializers.SerializerMethodField()
    approval_pdf_available = serializers.SerializerMethodField()
    approval_docx_available = serializers.SerializerMethodField()
    approval_email_sent_at = serializers.DateTimeField(read_only=True)
    approval_email_attempts = serializers.IntegerField(read_only=True)
    approval_email_last_error = serializers.CharField(read_only=True)
    approval_document_status = serializers.SerializerMethodField()
    approval_document_status_label = serializers.SerializerMethodField()

    class Meta:
        model = Reservation
        fields = (
            "id",
            "reservation_id",
            "event_name",
            "event_type",
            "event_type_label",
            "requester",
            "requester_id",
            "requester_type",
            "requester_type_label",
            "affiliation",
            "affiliation_label",
            "organization",
            "organization_code",
            "organization_type",
            "organization_type_label",
            "contact_person",
            "contact_email",
            "requester_email",
            "contact_phone",
            "created_by_name",
            "expected_participants",
            "special_requirements",
            "facility",
            "facility_id",
            "facility_type",
            "date",
            "start_time",
            "end_time",
            "status",
            "status_label",
            "status_reason",
            "rebooked_from",
            "rebooked_from_reference",
            "check_in_open_time",
            "check_in_window_open",
            "can_cancel",
            "cancellation_reason",
            "can_edit",
            "changes_requested",
            "checked_in_at",
            "checked_out_at",
            "resources",
            "estimated_total",
            "fees",
            "payment",
            "confirmation_email_sent_at",
            "approval_email_status",
            "approval_email_status_label",
            "generated_approval_status",
            "generated_approval_status_label",
            "generated_approval_error",
            "generated_approval_at",
            "gso_routing_letter_available",
            "gso_routing_letter_generated_at",
            "cas_routing_letter_available",
            "cas_routing_letter_generated_at",
            "approval_pdf_available",
            "approval_docx_available",
            "approval_email_sent_at",
            "approval_email_attempts",
            "approval_email_last_error",
            "approval_document_status",
            "approval_document_status_label",
            "created_at",
        )

    def get_status_reason(self, obj):
        # Currently only the expired status carries an explanation; other
        # statuses return an empty string so the UI has nothing to show.
        return obj.expiration_reason

    def get_rebooked_from_reference(self, obj):
        return obj.rebooked_from.reservation_id if obj.rebooked_from_id else ""

    def get_requester_email(self, obj):
        request = self.context.get("request")
        actor = request.user if request and request.user.is_authenticated else None
        return resolve_requester_email(obj, actor)

    def get_payment(self, obj):
        """Payment amounts and derived state — visible to GSU staff only.

        Internal/campus reservations never carry a payment obligation, so they
        always return ``None``; the feature cannot leak into them through the
        API. Public/requester responses drop this object entirely.
        """
        request = self.context.get("request")
        if not (
            request
            and request.user.is_authenticated
            and request.user.is_gso_staff
            and obj.requester_type == Reservation.RequesterType.EXTERNAL
        ):
            return None
        summary = payment_service.payment_summary(obj)
        return {
            "payment_type": summary["payment_type"],
            "payment_type_label": summary["payment_type_label"],
            "total_amount": f"{summary['total_amount']:.2f}",
            "down_payment_amount": f"{summary['down_payment_amount']:.2f}",
            "required_amount": f"{summary['required_amount']:.2f}",
            "amount_paid": f"{summary['amount_paid']:.2f}",
            "remaining_downpayment": f"{summary['remaining_downpayment']:.2f}",
            "remaining_balance": f"{summary['remaining_balance']:.2f}",
            "status": summary["status"],
            "status_label": summary["status_label"],
            "is_configured": summary["is_configured"],
            "is_outstanding": summary["is_outstanding"],
            "approval_warning": payment_service.approval_warning(obj),
        }

    def get_generated_approval_error(self, obj):
        request = self.context.get("request")
        return obj.generated_approval_error if request and request.user.is_gso_staff else ""

    def _routing_letter_staff(self):
        request = self.context.get("request")
        return bool(
            request
            and request.user.is_authenticated
            and request.user.is_gso_staff
        )

    def _routing_letter_owner(self, obj) -> bool:
        request = self.context.get("request")
        return bool(
            request
            and request.user.is_authenticated
            and not request.user.is_gso_staff
            and obj.requester_id == request.user.id
        )

    def _routing_letter_kind_available(self, obj, kind):
        """Whether staff can open one equipment routing letter right now.

        This describes document availability only; the reservation's own
        approval status remains the workflow source of truth. An available
        letter is generated on first access if the approval-time attempt could
        not produce it.
        """
        from reservations.services.routing_letters import (
            routing_letter_eligibility,
        )

        eligible, _reason = routing_letter_eligibility(obj, kind)
        return eligible

    def get_gso_routing_letter_available(self, obj):
        from reservations.services.routing_letters import GSU

        return (
            self._routing_letter_kind_available(obj, GSU)
            if self._routing_letter_staff()
            else False
        )

    def get_gso_routing_letter_generated_at(self, obj):
        return (
            obj.generated_gso_routing_letter_at
            if self._routing_letter_staff()
            else None
        )

    def get_cas_routing_letter_available(self, obj):
        """CAS letter availability for staff, or for the reservation's owner.

        The requesting account sees the document only after it was generated
        at approval (and emailed); it never triggers generation by viewing its
        tracking page. Staff keep the existing lazy-generation behaviour.
        """
        from reservations.services.routing_letters import CAS

        if self._routing_letter_staff():
            return self._routing_letter_kind_available(obj, CAS)
        if not self._routing_letter_owner(obj):
            return False
        return bool(
            obj.generated_cas_routing_letter_pdf
            and obj.generated_cas_routing_letter_at
            and self._routing_letter_kind_available(obj, CAS)
        )

    def get_cas_routing_letter_generated_at(self, obj):
        if self._routing_letter_staff() or (
            self._routing_letter_owner(obj)
            and obj.generated_cas_routing_letter_pdf
        ):
            return obj.generated_cas_routing_letter_at
        return None

    def get_approval_document_status(self, obj):
        return event_approval_document_status(obj)

    def get_approval_document_status_label(self, obj):
        return event_approval_document_status_label(obj)

    def get_approval_pdf_available(self, obj):
        return bool(
            obj.generated_approval_status == Reservation.GeneratedApprovalStatus.GENERATED
            and obj.generated_approval_pdf
            and obj.generated_approval_pdf.storage.exists(obj.generated_approval_pdf.name)
        )

    def get_approval_docx_available(self, obj):
        request = self.context.get("request")
        return bool(
            request and request.user.is_gso_staff
            and obj.generated_approval_status == Reservation.GeneratedApprovalStatus.GENERATED
            and obj.generated_approval_docx
            and obj.generated_approval_docx.storage.exists(obj.generated_approval_docx.name)
        )

    def get_created_by_name(self, obj):
        # "Who entered this?" is distinct from "who is it for?".
        if not obj.created_by:
            return ""
        if obj.created_by == obj.requester:
            return obj.created_by.display_name
        return f"{obj.created_by.display_name} (on behalf)"

    def get_resources(self, obj):
        return [f"{item.quantity}× {item.equipment.name}" for item in obj.items.all()]

    def get_check_in_open_time(self, obj):
        return obj.check_in_open_time.isoformat()

    def get_check_in_window_open(self, obj):
        from django.utils import timezone

        return timezone.now() >= obj.check_in_open_time

    def _cancellation_eligibility(self, obj):
        user = getattr(self.context.get("request"), "user", None)
        return workflow.cancellation_eligibility(obj, user)

    def get_can_cancel(self, obj):
        return self._cancellation_eligibility(obj)[0]

    def get_cancellation_reason(self, obj):
        # ``None`` when cancellable — lets the UI show a reason only when the
        # action is actually blocked.
        return self._cancellation_eligibility(obj)[2] or None

    def _edit_eligibility(self, obj):
        """Mirror of the ``resubmit`` endpoint's authorization + status policy.

        The endpoint remains the enforcement point; this only drives whether
        the UI offers the edit affordance, so the two can never disagree.
        """
        user = getattr(self.context.get("request"), "user", None)
        authenticated = bool(user is not None and user.is_authenticated)
        is_owner = authenticated and obj.requester_id == user.id
        is_staff = authenticated and user.is_gso_staff
        return (is_owner or is_staff) and obj.status == Reservation.Status.PENDING

    def get_can_edit(self, obj):
        return self._edit_eligibility(obj)

    def get_changes_requested(self, obj):
        # Only meaningful while the reservation is still awaiting review: an
        # approve/reject/cancel decision supersedes the outstanding request.
        # Events are prefetched by the viewsets, so this reads the cache.
        if obj.status != Reservation.Status.PENDING:
            return False
        return any(
            event.event_type == ReservationEvent.EventType.CHANGES_REQUESTED
            for event in obj.events.all()
        )

    def to_representation(self, instance):
        """Drop contact details for non-staff viewers of campus reservations.

        Staff need external contact details to coordinate events; requesters
        only ever see their own reservations, so their own fields are fine.
        Campus users listing reservations (their own) keep their data too.
        """
        data = super().to_representation(instance)
        request = self.context.get("request")
        is_staff = bool(request and request.user.is_authenticated and request.user.is_gso_staff)
        is_own = bool(
            request
            and request.user.is_authenticated
            and instance.requester_id == request.user.id
        )
        if not (is_staff or is_own):
            data["contact_email"] = ""
            data["contact_phone"] = ""
            # Fee breakdown is private to the requester and GSU staff.
            data["fees"] = []
            data["estimated_total"] = "0.00"
        # Approval-email delivery state is a staff diagnostic: never shown to
        # requesters or unauthenticated viewers.
        if not is_staff:
            # Payment amounts and balances are financial records: staff-only.
            data["payment"] = None
            data["approval_email_status"] = ""
            data["approval_email_status_label"] = ""
            data["approval_email_sent_at"] = None
            data["approval_email_attempts"] = 0
            data["approval_email_last_error"] = ""
            data["confirmation_email_sent_at"] = None
        return data


class ReservationDetailSerializer(ReservationListSerializer):
    description = serializers.CharField(read_only=True)
    purpose = serializers.CharField(read_only=True)
    notes = serializers.CharField(read_only=True)
    rejection_reason = serializers.CharField(read_only=True)
    checkin_code = serializers.UUIDField(read_only=True)
    early_check_in_override = serializers.BooleanField(read_only=True)
    approved_by_name = serializers.SerializerMethodField()
    approved_at = serializers.DateTimeField(read_only=True)
    items = ReservationItemSerializer(many=True, read_only=True)
    events = ReservationEventSerializer(many=True, read_only=True)
    inspection = InspectionReportSerializer(read_only=True)
    reminder_sent_at = serializers.DateTimeField(read_only=True)
    availability = serializers.SerializerMethodField()
    # Supplementary submission metadata. Staff-only: public and requester
    # payloads always receive an empty string.
    submission_ip = serializers.SerializerMethodField()
    # The reservation a rebook / new-schedule request created, if any. Lets an
    # expired reservation link forward to its replacement.
    rescheduled_to = serializers.SerializerMethodField()
    # Latest reschedule request (staff only). The public tracking endpoint has
    # its own deliberately limited reschedule payload.
    reschedule_request = serializers.SerializerMethodField()

    class Meta(ReservationListSerializer.Meta):
        fields = ReservationListSerializer.Meta.fields + (
            "description",
            "purpose",
            "organization_address",
            "representative_position",
            "notes",
            "rejection_reason",
            "checkin_code",
            "early_check_in_override",
            "approved_by_name",
            "approved_at",
            "reminder_sent_at",
            "items",
            "events",
            "inspection",
            "availability",
            "submission_ip",
            "rescheduled_to",
            "reschedule_request",
        )

    def get_submission_ip(self, obj):
        request = self.context.get("request")
        if not (
            request
            and request.user.is_authenticated
            and request.user.is_gso_staff
        ):
            return ""
        return str(obj.submission_ip or "")

    def get_approved_by_name(self, obj):
        return obj.approved_by.display_name if obj.approved_by else ""

    def get_reschedule_request(self, obj):
        request = self.context.get("request")
        if not (
            request
            and request.user.is_authenticated
            and request.user.is_gso_staff
        ):
            return None
        latest = obj.reschedule_requests.first()
        return RescheduleRequestSerializer(latest).data if latest else None

    def get_rescheduled_to(self, obj):
        latest = (
            obj.rebookings.order_by("created_at")
            .only("id", "reservation_id", "status")
            .first()
        )
        if latest is None:
            return None
        return {
            "id": latest.id,
            "reservation_id": latest.reservation_id,
            "status": latest.status,
            "status_label": latest.get_status_display(),
        }

    def get_availability(self, obj):
        """Availability snapshot around this reservation's own window."""
        report = check_availability(
            obj.facility_id,
            obj.date,
            obj.start_time,
            obj.end_time,
            [
                {"equipment_id": item.equipment_id, "quantity": item.quantity}
                for item in obj.items.all()
            ],
            exclude_id=obj.id,
        )
        return {
            "ok": report["overall"]["ok"],
            "facility": report["facility"],
            "items": report["items"],
            "problems": report["problems"],
        }


class _ReservationCreateMixin:
    """Shared validation for reservation creation and revision.

    Event details drive the resource recommendation step, so they are required
    before a reservation can be created. Availability is checked against the
    requested window and the structured report is stashed so the view can
    surface it for conflict UI (HTTP 409).
    """

    def validate(self, attrs):
        from django.utils import timezone

        facility_id = attrs["facility_id"]
        target_date = attrs["date"]
        start = attrs["start_time"]
        end = attrs["end_time"]

        if self.context.get("public_submission"):
            facility = Facility.objects.filter(pk=facility_id, is_active=True).first()
            if facility is None:
                raise serializers.ValidationError(
                    {"facility_id": "This facility is not available for reservations."}
                )
            participants = attrs.get("expected_participants") or 0
            if facility.capacity and participants > facility.capacity:
                raise serializers.ValidationError(
                    {"expected_participants": f"Participant count exceeds this facility's capacity ({facility.capacity})."}
                )

        if end <= start:
            raise serializers.ValidationError({"end_time": "End time must be after start time."})
        if start < EARLIEST_START_TIME:
            # System-wide policy: no reservation may start before 8:00 AM. The
            # frontend selector hides earlier slots, but the backend is the
            # source of truth so a crafted API request cannot bypass it.
            raise serializers.ValidationError(
                {"start_time": "Start time cannot be earlier than 8:00 AM."}
            )
        if target_date < timezone.localdate():
            raise serializers.ValidationError({"date": "Date cannot be in the past."})

        now = timezone.localtime()
        if target_date == now.date():
            from datetime import datetime as dt_cls

            if timezone.make_aware(dt_cls.combine(target_date, start)) <= now:
                raise serializers.ValidationError(
                    {"start_time": "Start time must be in the future for same-day reservations."}
                )

        if not attrs.get("event_name", "").strip():
            raise serializers.ValidationError({"event_name": "Event name is required."})
        if not attrs.get("event_type"):
            raise serializers.ValidationError({"event_type": "Event type is required."})
        if not attrs.get("purpose", "").strip():
            raise serializers.ValidationError({"purpose": "Event purpose is required."})
        if (attrs.get("expected_participants") or 0) < 1:
            raise serializers.ValidationError(
                {"expected_participants": "Expected participants must be at least 1."}
            )

        # Item quantities are never trusted from the client: they must be
        # positive integers referencing active equipment. The availability
        # check below additionally rejects requests beyond what the window
        # can actually supply (409), so a forged "quantity: 99999" cannot
        # slip through by manipulating the recommendation prefill.
        seen_equipment_ids = set()
        for item in attrs.get("items", []):
            try:
                quantity = int(item.get("quantity", 1))
            except (TypeError, ValueError):
                raise serializers.ValidationError(
                    {"items": "Quantities must be whole numbers."}
                )
            if quantity < 1:
                raise serializers.ValidationError(
                    {"items": "Quantities must be at least 1."}
                )
            equipment_id = item.get("equipment_id")
            if equipment_id is not None:
                try:
                    normalized_equipment_id = int(equipment_id)
                except (TypeError, ValueError):
                    normalized_equipment_id = equipment_id
                if normalized_equipment_id in seen_equipment_ids:
                    raise serializers.ValidationError(
                        {"items": "Each equipment item can only be listed once."}
                    )
                seen_equipment_ids.add(normalized_equipment_id)
            if not equipment_id or not Equipment.objects.filter(
                pk=equipment_id, is_active=True
            ).exists():
                raise serializers.ValidationError(
                    {"items": "One of the requested resources is not available for reservation."}
                )
            item["quantity"] = quantity
            # Operator/service opt-in. ``None`` (no flag) keeps the legacy
            # auto behavior; an explicit true/false is honored as sent. The
            # backend still owns the fee, so this only toggles the service.
            operator = item.get("operator", None)
            if operator is not None and not isinstance(operator, bool):
                raise serializers.ValidationError(
                    {"items": "The operator flag must be true or false."}
                )
            item["operator"] = operator

        # The selected resources must belong to the selected facility. This is
        # enforced whenever the facility has resource assignments configured —
        # a client can never smuggle in another facility's equipment.
        unassigned = unassigned_equipment_for_facility(
            facility_id, attrs.get("items", [])
        )
        if unassigned:
            names = ", ".join(name for _id, name in unassigned)
            raise serializers.ValidationError(
                {
                    "items": (
                        "The selected facility does not provide the following "
                        f"resource(s): {names}."
                    )
                }
            )

        report = check_availability(
            facility_id,
            target_date,
            start,
            end,
            attrs.get("items", []),
            # When updating (resubmit), the reservation holds its own slot, so
            # it must not count as a conflict against itself.
            exclude_id=self.instance.pk if self.instance is not None else None,
        )
        self._availability_report = report
        attrs["_availability_report"] = report
        if not report["overall"]["ok"]:
            raise serializers.ValidationError(
                {"availability": report}, code="conflict"
            )
        return attrs


def account_organization(user):
    """The organization/office an account is linked to, or "" when none.

    Prefers the structured organization bound to the profile (internal
    NORSU college/office or external organization) and falls back to the
    free-text NORSU unit. This is the authoritative value a reservation
    snapshots — the request body's own ``organization`` is only consulted for
    accounts that have never declared one, so a requester cannot swap in a
    different organization through the API.
    """
    if user is None:
        return ""
    if user.organization_ref_id:
        return user.organization_ref.display_name[:120]
    return (user.organization or "").strip()[:120]


def account_organization_ref(user):
    """The managed organization bound to an account when it is INTERNAL.

    External organizations have their own dedicated resolution path; only
    internal ones are linked here automatically so reservations carry the
    structured record. Returns ``None`` for unlinked/external accounts.
    """
    if user is None or not user.organization_ref_id:
        return None
    organization = user.organization_ref
    if organization.organization_type == "INTERNAL":
        return organization
    return None


class ReservationCreateSerializer(_ReservationCreateMixin, serializers.ModelSerializer):
    """Authenticated creation, with a narrow context for public submissions.

    The requester defaults to the signed-in user. Administrators may create on
    behalf of a legacy campus account or select a registered internal/external
    organization. A client-supplied status is never accepted — the
    view/workflow decides approval.
    """

    items = serializers.ListField(
        child=serializers.DictField(), write_only=True, required=False
    )
    facility_id = serializers.IntegerField(write_only=True)
    requester_id = serializers.IntegerField(
        write_only=True, required=False, allow_null=True
    )
    # Rebook / "request new schedule": the (expired) reservation this new one is
    # created from. Never a status/"reopen" flag — it only records lineage, so
    # the original keeps its EXPIRED status and the new one still enters the
    # normal pending-approval queue.
    rebooked_from_id = serializers.IntegerField(
        write_only=True, required=False, allow_null=True
    )
    # Idempotency key generated by the client (including the offline queue).
    # A retried request returns the reservation created the first time.
    client_request_id = serializers.CharField(
        required=False, allow_blank=True, max_length=64, write_only=True
    )
    # Set only by the offline queue: the submission was captured without a live
    # availability check, so the administrator auto-approval shortcut must not
    # apply. Ignored for public submissions (which never auto-approve).
    offline_queued = serializers.BooleanField(
        required=False, default=False, write_only=True
    )
    requester_type = serializers.ChoiceField(
        choices=Reservation.RequesterType.choices,
        required=False,
    )
    contact_email = serializers.EmailField(required=False, allow_blank=True)
    # Public internal and staff organization requests select a registered
    # record. The server resolves its name and type rather than trusting client
    # snapshots.
    organization_id = serializers.IntegerField(
        write_only=True, required=False, allow_null=True
    )
    organization_type = serializers.ChoiceField(
        choices=Reservation.OrganizationType.choices,
        required=False,
        allow_blank=True,
    )
    # Optional free-text event details. Declared explicitly so an omitted or
    # blank value is always accepted and stored as an empty string, regardless
    # of any future model change. These are deliberately NOT required.
    special_requirements = serializers.CharField(
        required=False, allow_blank=True, default=""
    )
    notes = serializers.CharField(required=False, allow_blank=True, default="")
    # Optional contact mobile number. Deliberately lenient (any value up to 20
    # characters): the requester UI enforces Philippine mobile format, and
    # legacy/GSU-staff-created reservations may legitimately omit it.
    contact_phone = serializers.CharField(
        required=False,
        allow_blank=True,
        allow_null=True,
        max_length=20,
        default=None,
    )
    approval_letter_image = serializers.ImageField(
        required=False, allow_null=True, write_only=True
    )

    # Whole numbers only — see expected_participants_field().
    expected_participants = expected_participants_field()

    class Meta:
        model = Reservation
        fields = (
            "facility_id",
            "date",
            "start_time",
            "end_time",
            "event_name",
            "event_type",
            "organization",
            "organization_id",
            "organization_type",
            "purpose",
            "description",
            "expected_participants",
            "contact_person",
            "contact_email",
            "contact_phone",
            "approval_letter_image",
            "special_requirements",
            "notes",
            "items",
            "requester_id",
            "requester_type",
            "rebooked_from_id",
            "client_request_id",
            "offline_queued",
        )

    def validate_approval_letter_image(self, upload):
        return validate_approval_letter_file(upload)

    def validate(self, attrs):
        if self.context.get("public_submission"):
            supplied = self.initial_data
            if "requester_id" in supplied or "rebooked_from_id" in supplied:
                raise serializers.ValidationError(
                    {"detail": "Public reservations cannot name an account or existing reservation."}
                )
        attrs = super().validate(attrs)

        request = self.context.get("request")
        user = getattr(request, "user", None) if request else None
        is_staff = bool(user and user.is_authenticated and user.is_gso_staff)

        # Public reservation intake is a deliberately narrower path than the
        # authenticated create endpoint. It accepts only a requester type and
        # contact snapshot, never account ids, rebook lineage, or status.
        if self.context.get("public_submission"):
            requester_type = attrs.get("requester_type", Reservation.RequesterType.CAMPUS)
            attrs["requester_type"] = requester_type
            organization_id = attrs.pop("organization_id", None)
            if requester_type == Reservation.RequesterType.CAMPUS:
                # Internal public submissions must resolve to a registered
                # internal organization. The display name and type are never
                # trusted from the submitted form.
                organization = Organization.objects.filter(
                    pk=organization_id,
                    organization_type=Organization.OrganizationType.INTERNAL,
                    is_active=True,
                ).first() if organization_id is not None else None
                if organization is None:
                    raise serializers.ValidationError(
                        {"organization_id": "Select a registered, active college, office, or unit for an internal reservation."}
                    )
                attrs["_organization_ref"] = organization
                attrs["organization"] = organization.organization_name
            elif organization_id is not None and not (attrs.get("organization") or "").strip():
                # A selected record is only a convenience: the typed name is
                # authoritative and resolved/created on save. When the client
                # sends only an id, copy the record's official name so a
                # legacy payload still works. Approval status is deliberately
                # not required — organizations created by earlier public
                # requests remain usable by their own requesters.
                organization = (
                    Organization.objects.filter(pk=organization_id, is_active=True)
                    .exclude(organization_type=Organization.OrganizationType.INTERNAL)
                    .first()
                )
                if organization is None:
                    raise serializers.ValidationError(
                        {"organization_id": "Select an active external organization."}
                    )
                attrs["organization"] = organization.organization_name
                if not attrs.get("organization_type"):
                    attrs["organization_type"] = (
                        Reservation.ORGANIZATION_TYPE_FROM_ORGANIZATION.get(
                            organization.organization_type,
                            Reservation.OrganizationType.OTHER,
                        )
                    )
            if not (attrs.get("organization") or "").strip():
                raise serializers.ValidationError({"organization": "Organization name is required."})
            if not (attrs.get("contact_person") or "").strip():
                raise serializers.ValidationError({"contact_person": "Contact person is required."})
            if not (attrs.get("contact_email") or "").strip():
                raise serializers.ValidationError({"contact_email": "Contact email is required."})
            phone = re.sub(r"[\s\-()]", "", str(attrs.get("contact_phone") or ""))
            if re.fullmatch(r"639\d{9}", phone):
                phone = f"+{phone}"
            if not (re.fullmatch(r"09\d{9}", phone) or re.fullmatch(r"\+639\d{9}", phone)):
                raise serializers.ValidationError({"contact_phone": "Enter a valid Philippine mobile number."})
            attrs["contact_phone"] = phone
            if requester_type == Reservation.RequesterType.EXTERNAL:
                if not attrs.get("organization_type"):
                    raise serializers.ValidationError({"organization_type": "Organization type is required."})
                # The event approval letter is not used for external
                # reservations: ignore any upload sent with the submission.
                attrs.pop("approval_letter_image", None)
            else:
                attrs["organization_type"] = ""
            return attrs

        # Admins may create directly for a registered organization. Resolve
        # its trusted name and type here; public requests have their own
        # narrower validation branch above.
        selected_organization_id = attrs.pop("organization_id", None)
        if selected_organization_id is not None:
            if not is_staff:
                raise serializers.ValidationError(
                    {"organization_id": "Only GSU staff can select an organization for a reservation."}
                )
            requester_type = attrs.get(
                "requester_type", Reservation.RequesterType.CAMPUS
            )
            organizations = Organization.objects.filter(
                pk=selected_organization_id,
                is_active=True,
            )
            if requester_type == Reservation.RequesterType.EXTERNAL:
                # Any active external record may be selected, including the
                # PENDING ones created automatically by public requests.
                # Approval still governs the normal verification workflow and
                # the organization's own members; it does not hide the record
                # from staff creating a reservation on its behalf.
                organizations = organizations.exclude(
                    organization_type=Organization.OrganizationType.INTERNAL
                )
            else:
                organizations = organizations.filter(
                    organization_type=Organization.OrganizationType.INTERNAL
                )
            organization = organizations.first()
            if organization is None:
                raise serializers.ValidationError(
                    {"organization_id": "Select an active organization of the chosen type."}
                )
            attrs["_organization_ref"] = organization
            attrs["organization"] = organization.organization_name
            if organization.organization_type == Organization.OrganizationType.INTERNAL:
                attrs["organization_type"] = ""
                # The organization's configured address is the default
                # recipient. An administrator-provided address overrides it
                # for this reservation only (the registry record is never
                # changed here). Without either address the reservation has
                # no way to deliver its confirmation/approval email.
                recipient = (attrs.get("contact_email") or "").strip()
                if not recipient:
                    recipient = (organization.contact_email or "").strip()
                if not recipient:
                    raise serializers.ValidationError(
                        {
                            "contact_email": (
                                "This organization does not have a configured email "
                                "address. Provide an email address to receive the "
                                "reservation confirmation and approval documents."
                            )
                        }
                    )
                attrs["contact_email"] = recipient
            else:
                attrs["organization_type"] = (
                    Reservation.ORGANIZATION_TYPE_FROM_ORGANIZATION.get(
                        organization.organization_type,
                        Reservation.OrganizationType.OTHER,
                    )
                )
                attrs["organization_address"] = organization.address
                attrs["contact_person"] = organization.contact_person
                attrs["contact_email"] = organization.contact_email

        # Rebook lineage: resolve and authorise the referenced expired
        # reservation. This runs BEFORE the requester is resolved so a staff
        # rebook keeps the original requester even when the client did not send
        # one. Nothing about the original is copied here — the client supplies
        # a complete, freshly validated reservation and the backend only links
        # the two records.
        rebooked_from_id = attrs.pop("rebooked_from_id", None)
        if rebooked_from_id:
            try:
                original = Reservation.objects.get(pk=rebooked_from_id)
            except Reservation.DoesNotExist:
                raise serializers.ValidationError(
                    {
                        "rebooked_from_id": (
                            "The reservation being rebooked was not found."
                        )
                    }
                )
            if original.status != Reservation.Status.EXPIRED:
                raise serializers.ValidationError(
                    {
                        "rebooked_from_id": (
                            "Only an expired reservation can be rebooked. "
                            "This reservation is not expired."
                        )
                    }
                )
            if not is_staff and original.requester_id != getattr(
                user, "id", None
            ):
                raise serializers.ValidationError(
                    {
                        "rebooked_from_id": (
                            "You can only request a new schedule for your own "
                            "reservation."
                        )
                    }
                )
            attrs["_rebooked_from"] = original
            # A rebook keeps the original requester unless the caller already
            # named one (an administrator may still book for someone else).
            if is_staff and not attrs.get("requester_id"):
                if original.requester_type == Reservation.RequesterType.EXTERNAL:
                    attrs.setdefault(
                        "requester_type", Reservation.RequesterType.EXTERNAL
                    )
                elif original.requester_id and not attrs.get("_organization_ref"):
                    attrs["requester_id"] = original.requester_id

        # An external-organization member ALWAYS creates an external
        # reservation: the requester type is derived from the authenticated
        # profile, never taken from the client flag.
        if (
            user is not None
            and user.is_authenticated
            and not is_staff
            and user.is_external_organization
        ):
            requester_type = Reservation.RequesterType.EXTERNAL
        else:
            requester_type = attrs.get(
                "requester_type", Reservation.RequesterType.CAMPUS
            )
        attrs["requester_type"] = requester_type

        if requester_type == Reservation.RequesterType.EXTERNAL:
            attrs.pop("requester_id", None)
            # The event approval letter is optional (it can be attached with
            # the submission or uploaded later). External reservations never
            # use it, so ignore any upload sent with the submission.
            attrs.pop("approval_letter_image", None)
            if is_staff:
                # Reservation on behalf of an organization without an account
                # — unchanged behavior for GSU staff. ``contact_email`` is no
                # longer required: the form does not collect it (email
                # notifications are removed from GSU RESERVE) and the model
                # field allows blank.
                if not (attrs.get("organization") or "").strip():
                    raise serializers.ValidationError(
                        {"organization": "Organization name is required for external reservations."}
                    )
                if not (attrs.get("contact_person") or "").strip():
                    raise serializers.ValidationError(
                        {"contact_person": "Contact person is required for external reservations."}
                    )
            elif user is not None and user.is_authenticated and user.is_external_organization:
                # The organization itself is resolved from the caller's own
                # profile. Nothing about the organization (id, name, type) is
                # ever read from the request body, so a member cannot book on
                # behalf of another organization.
                block_reason = user.reservation_block_reason
                if block_reason:
                    raise serializers.ValidationError({"requester_type": block_reason})
                organization = user.organization_ref
                attrs["_organization_ref"] = organization
                attrs["organization"] = organization.organization_name
                # Snapshot the verified profile address (never a client value)
                # so the shared reservation detail keeps the same information
                # the retired guest form used to collect.
                if not (attrs.get("organization_address") or "").strip():
                    attrs["organization_address"] = organization.address
                attrs["organization_type"] = (
                    Reservation.ORGANIZATION_TYPE_FROM_ORGANIZATION.get(
                        organization.organization_type,
                        Reservation.OrganizationType.OTHER,
                    )
                )
                if not (attrs.get("contact_person") or "").strip():
                    attrs["contact_person"] = user.display_name
                if not (attrs.get("contact_email") or "").strip():
                    attrs["contact_email"] = organization.contact_email or user.email
            else:
                raise serializers.ValidationError(
                    {
                        "requester_type": (
                            "Only GSU staff can create an external reservation on "
                            "another organization's behalf through the authenticated "
                            "endpoint. External requesters should use the public "
                            "reservation form."
                        )
                    }
                )
        else:
            # Campus requester: defaults to the current user; staff may pick
            # another campus user to reserve on their behalf.
            requester_id = attrs.pop("requester_id", None)
            organization_ref = attrs.get("_organization_ref")
            if requester_id and organization_ref:
                raise serializers.ValidationError(
                    {"requester_id": "Choose an organization or an individual requester, not both."}
                )
            if organization_ref and is_staff:
                # The selected organization is the requester; the admin is
                # recorded only as the creator.
                attrs.pop("requester_id", None)
            elif requester_id:
                if not (user and user.is_gso_staff):
                    raise serializers.ValidationError(
                        {"requester_id": "Only GSU staff can create reservations for other users."}
                    )
                try:
                    target = User.objects.get(pk=requester_id)
                except User.DoesNotExist:
                    raise serializers.ValidationError(
                        {"requester_id": "Requested campus user not found."}
                    )
                attrs["_on_behalf_of"] = target
                # A deactivated organization blocks its members too.
                block_reason = target.reservation_block_reason
                if block_reason:
                    raise serializers.ValidationError({"requester_type": block_reason})
                # Resolve the office from the requester being booked for, never
                # from the request body.
                requester_org = account_organization(target)
                if requester_org:
                    attrs["organization"] = requester_org
                internal_ref = account_organization_ref(target)
                if internal_ref is not None:
                    attrs["_organization_ref"] = internal_ref
            else:
                if user is None or not user.is_authenticated:
                    raise serializers.ValidationError(
                        {"requester_id": "Authentication is required for campus reservations."}
                    )
                # A deactivated managed organization blocks its members — the
                # same rule as a suspended external organization.
                block_reason = user.reservation_block_reason
                if block_reason:
                    raise serializers.ValidationError({"requester_type": block_reason})
                # A signed-in campus user's own office/affiliation takes
                # precedence over anything the client submitted.
                requester_org = account_organization(user)
                if requester_org:
                    attrs["organization"] = requester_org
                # Link the managed internal organization so the reservation
                # always shows the proper record (CAS — College of Arts and
                # Sciences), never a raw id or a client-typed value.
                internal_ref = account_organization_ref(user)
                if internal_ref is not None:
                    attrs["_organization_ref"] = internal_ref
        return attrs

    def create(self, validated_data):
        items = validated_data.pop("items", [])
        facility_id = validated_data.pop("facility_id")
        validated_data.pop("_availability_report", None)  # validation artifact
        on_behalf_of = validated_data.pop("_on_behalf_of", None)
        organization_ref = validated_data.pop("_organization_ref", None)
        rebooked_from = validated_data.pop("_rebooked_from", None)
        client_request_id = (validated_data.pop("client_request_id", "") or "").strip()
        # Consumed here so it is never passed to the model; the view applies it.
        validated_data.pop("offline_queued", None)
        requester_type = validated_data.pop(
            "requester_type", Reservation.RequesterType.CAMPUS
        )
        request = self.context.get("request")
        user = getattr(request, "user", None) if request else None
        authenticated = bool(user and user.is_authenticated)

        # Who the reservation is FOR: someone on whose behalf staff booked,
        # the external-organization member themselves, or the signed-in user.
        if self.context.get("public_submission"):
            # Public requests always stay guest-owned, even if someone happens
            # to have an authenticated staff/requester cookie in this browser.
            requester = None
        elif on_behalf_of is not None:
            requester = on_behalf_of
        elif organization_ref is not None and authenticated and not user.is_gso_staff:
            requester = user
        elif organization_ref is not None:
            # Admin-selected organizations have no individual account owner.
            requester = None
        elif authenticated and requester_type == Reservation.RequesterType.CAMPUS:
            requester = user
        else:
            requester = None

        # For a personal campus reservation, use the user's own email if the
        # client did not send one. An organization reservation must never
        # collapse its recipient onto the creating administrator's account;
        # its contact_email is the organization/recipient address resolved
        # above.
        contact_email = (validated_data.get("contact_email") or "").strip()
        if not contact_email and authenticated and requester is user:
            contact_email = user.email
        validated_data["contact_email"] = contact_email

        # An external reservation with only a typed organization name (public
        # intake or manual admin entry) resolves its registry record here, in
        # the same transaction as the reservation: the organization is saved
        # first, a failure in either operation rolls both back, and a
        # concurrent duplicate submission reuses the winner instead of
        # creating a second record.
        with transaction.atomic():
            if (
                organization_ref is None
                and requester_type == Reservation.RequesterType.EXTERNAL
            ):
                name = (validated_data.get("organization") or "").strip()
                if name:
                    organization_ref, _created = resolve_organization(
                        name,
                        organization_type_from_reservation_type(
                            validated_data.get("organization_type")
                        ),
                        create=True,
                        contact_person=(validated_data.get("contact_person") or "").strip(),
                        contact_email=(validated_data.get("contact_email") or "").strip(),
                        contact_number=(validated_data.get("contact_phone") or "") or "",
                        address=(validated_data.get("organization_address") or "").strip(),
                        verification_status=Organization.VerificationStatus.PENDING,
                    )
                    if organization_ref is not None:
                        # Reuse the official display name (and never approve or
                        # grant anything merely because a name was entered).
                        validated_data["organization"] = organization_ref.organization_name

            reservation = Reservation.objects.create(
                **validated_data,
                facility_id=facility_id,
                requester=requester,
                requester_type=requester_type,
                organization_ref=organization_ref,
                rebooked_from=rebooked_from,
                created_by=(user if authenticated and not self.context.get("public_submission") else None),
                # Any authenticated caller may make creation idempotent (the
                # offline queue depends on it); public submissions do not.
                client_request_id=(
                    client_request_id
                    if authenticated and not self.context.get("public_submission")
                    else ""
                ),
                # The event approval letter is optional for all reservations.
                # The historical requirement flag is no longer used to enforce
                # submission requirements; it only tracks legacy records.
                approval_letter_required=False,
            )
            for item in items:
                ReservationItem.objects.create(
                    reservation=reservation,
                    equipment_id=item["equipment_id"],
                    quantity=item.get("quantity", 1),
                    operator_requested=item.get("operator"),
                )
            # The backend computes and snapshots the amount from the
            # reservation's own fields. Any client-supplied total is ignored by
            # construction.
            snapshot_reservation_fees(reservation)
        return reservation


class ReservationResubmitSerializer(
    _ReservationCreateMixin, serializers.ModelSerializer
):
    """Requester-side revision of a reservation that is awaiting review.

    Drives the ``resubmit`` action: the owner (or GSU staff) edits the event
    details, schedule, and resources of a PENDING reservation — the state a
    reservation is in after an administrator requested changes — and it is
    revalidated exactly like a fresh submission (required fields, time rules,
    facility-resource assignments, and a full availability check that
    excludes the reservation's own current slot, 409 on conflict).

    Identity is never writable here: requester, organization, organization
    reference, requester type, and contact email are absent from the field
    list, so a resubmission can neither move the reservation to another
    person nor switch its pricing context. A client-supplied status is
    likewise ignored — the status transition (none) is decided by the view.
    """

    items = serializers.ListField(
        child=serializers.DictField(), write_only=True, required=False
    )
    facility_id = serializers.IntegerField(write_only=True)
    notes = serializers.CharField(required=False, allow_blank=True, default="")
    contact_phone = serializers.CharField(
        required=False,
        allow_blank=True,
        allow_null=True,
        max_length=20,
        default=None,
    )

    # Whole numbers only — see expected_participants_field().
    expected_participants = expected_participants_field()

    class Meta:
        model = Reservation
        fields = (
            "facility_id",
            "date",
            "start_time",
            "end_time",
            "event_name",
            "event_type",
            "purpose",
            "description",
            "expected_participants",
            "notes",
            "contact_person",
            "contact_phone",
            "items",
        )
        # ``special_requirements`` is deliberately NOT writable here: the form
        # no longer collects it separately (it merged into "notes"), and an
        # omitted default would silently wipe the value stored on legacy rows.
        # Leaving it out of the field list preserves it untouched on update.

    def update(self, instance, validated_data):
        items = validated_data.pop("items", None)
        facility_id = validated_data.pop("facility_id", None)
        validated_data.pop("_availability_report", None)  # validation artifact

        for field, value in validated_data.items():
            setattr(instance, field, value)
        if facility_id is not None:
            instance.facility_id = facility_id
        instance.save()

        # The payload always carries the complete resource list, so replacing
        # the rows preserves every untouched item byte-for-byte. Safe to
        # delete: a reservation awaiting review has never been checked out,
        # so no item carries return state.
        if items is not None:
            instance.items.all().delete()
            for item in items:
                ReservationItem.objects.create(
                    reservation=instance,
                    equipment_id=item["equipment_id"],
                    quantity=item.get("quantity", 1),
                    operator_requested=item.get("operator"),
                )
        # Fees are recomputed from the updated fields — never from the client.
        snapshot_reservation_fees(instance)
        return instance



# ---------------------------------------------------------------------------
# Public (unauthenticated) payloads — deliberately minimal, never leaking
# other reservations or internal data.
# ---------------------------------------------------------------------------


class RescheduleRequestInputSerializer(serializers.Serializer):
    """Validated public input for a reschedule request.

    Deliberately narrow: the requester may only propose a date, a time window,
    and a reason. Facility, resources, identity, status, and pricing are never
    writable — an administrator decides whether the change happens.
    """

    requested_date = serializers.DateField()
    requested_start_time = serializers.TimeField()
    requested_end_time = serializers.TimeField()
    reason = serializers.CharField(max_length=2000, trim_whitespace=True)

    def validate_requested_date(self, value):
        if value < timezone.localdate():
            raise serializers.ValidationError("Choose a date that is not in the past.")
        return value

    def validate(self, attrs):
        start = attrs["requested_start_time"]
        end = attrs["requested_end_time"]
        if start >= end:
            raise serializers.ValidationError(
                {"requested_end_time": "The end time must be after the start time."}
            )
        if start < EARLIEST_START_TIME:
            raise serializers.ValidationError(
                {"requested_start_time": "Reservations cannot start before 8:00 AM."}
            )
        if not attrs.get("reason", "").strip():
            raise serializers.ValidationError(
                {"reason": "Explain why you are requesting this schedule change."}
            )
        return attrs


class RescheduleRequestSerializer(serializers.ModelSerializer):
    """Administrative view of one reschedule request."""

    reservation = serializers.IntegerField(source="reservation_id", read_only=True)
    reservation_reference = serializers.CharField(
        source="reservation.reservation_id", read_only=True
    )
    current_date = serializers.DateField(source="reservation.date", read_only=True)
    current_start_time = serializers.TimeField(
        source="reservation.start_time", read_only=True
    )
    current_end_time = serializers.TimeField(
        source="reservation.end_time", read_only=True
    )
    status_label = serializers.CharField(source="get_status_display", read_only=True)
    reviewed_by_name = serializers.SerializerMethodField()

    class Meta:
        model = RescheduleRequest
        fields = (
            "id",
            "reservation",
            "reservation_reference",
            "current_date",
            "current_start_time",
            "current_end_time",
            "requested_date",
            "requested_start_time",
            "requested_end_time",
            "reason",
            "status",
            "status_label",
            "admin_message",
            "rejection_reason",
            "submitted_at",
            "reviewed_by_name",
            "reviewed_at",
        )

    def get_reviewed_by_name(self, obj):
        return obj.reviewed_by.display_name if obj.reviewed_by else ""


class PublicTrackSerializer(serializers.Serializer):
    """Limited reservation view returned by the public tracking endpoint.

    Contains only public tracking information. Contact details, administrative
    notes, approval history, fee records, and check-in codes are never exposed.
    """

    reservation_id = serializers.CharField(read_only=True)
    status = serializers.CharField(read_only=True)
    status_label = serializers.CharField(source="get_status_display", read_only=True)
    approval_document_status = serializers.SerializerMethodField()
    approval_document_status_label = serializers.SerializerMethodField()
    event_name = serializers.CharField(read_only=True)
    organization = serializers.CharField(read_only=True)
    facility = serializers.CharField(source="facility.name", read_only=True)
    date = serializers.DateField(read_only=True)
    start_time = serializers.TimeField(read_only=True)
    end_time = serializers.TimeField(read_only=True)
    created_at = serializers.DateTimeField(read_only=True)
    can_edit = serializers.SerializerMethodField()
    reschedule = serializers.SerializerMethodField()

    def get_approval_document_status(self, obj):
        return event_approval_document_status(obj)

    def get_approval_document_status_label(self, obj):
        return event_approval_document_status_label(obj)

    def get_can_edit(self, obj):
        return bool(
            obj.status == Reservation.Status.PENDING
            and obj.requester_id is None
            and obj.created_by_id is None
            and obj.contact_email
        )

    def get_reschedule(self, obj):
        """Public reschedule state: no email, notes, or internal metadata."""
        latest = obj.reschedule_requests.first()
        guest = obj.requester_id is None and obj.created_by_id is None
        can_request = bool(
            guest
            and obj.status == Reservation.Status.APPROVED
            and obj.contact_email.strip()
            and not obj.has_started
            and not (
                latest is not None
                and latest.status == RescheduleRequest.Status.PENDING
            )
        )
        request = None
        if latest is not None:
            request = {
                "status": latest.status,
                "status_label": latest.get_status_display(),
                "requested_date": latest.requested_date,
                "requested_start_time": latest.requested_start_time,
                "requested_end_time": latest.requested_end_time,
                "reason": latest.reason,
                "submitted_at": latest.submitted_at,
                "rejection_reason": latest.rejection_reason,
                "admin_message": latest.admin_message,
            }
        return {"can_request": can_request, "request": request}


class PublicApprovalLetterUploadSerializer(serializers.Serializer):
    reservation_id = serializers.CharField(max_length=20, required=False)
    approval_letter_image = serializers.ImageField()

    def validate_approval_letter_image(self, upload):
        return validate_approval_letter_file(upload)
