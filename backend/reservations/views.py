import datetime
import json
import logging
import mimetypes
from pathlib import Path

from django.http import FileResponse
from django.db import IntegrityError, transaction
from django.db.models import Q
from django.utils import timezone
from rest_framework import status, viewsets
from rest_framework.decorators import action, api_view, authentication_classes, permission_classes, throttle_classes
from rest_framework.exceptions import ValidationError
from rest_framework.permissions import AllowAny, IsAuthenticated
from rest_framework.response import Response

from accounts.models import Organization
from accounts.organization_registry import link_reservation_organization
from accounts.permissions import (
    IsAccountApprovedOrReadOnly,
    IsGsoStaff,
)
from accounts.throttling import (
    BookerLookupThrottle,
    PublicReservationEditOTPThrottle,
    PublicReservationThrottle,
    ReservationEditOTPThrottle,
)
from config.client_ip import get_client_ip
from facilities.models import Facility
from equipment.services import unassigned_equipment_for_facility
from notifications.models import Notification
from notifications.services import notify, notify_staff
from .models import (
    Reservation,
    ReservationEditVerification,
    ReservationEvent,
    RescheduleRequest,
    RescheduleVerification,
)
from .serializers import (
    ReservationCreateSerializer,
    ReservationDetailSerializer,
    ReservationListSerializer,
    ReservationPaymentUpdateSerializer,
    ReservationResubmitSerializer,
    PublicTrackSerializer,
    PublicApprovalLetterUploadSerializer,
    RescheduleRequestInputSerializer,
)
from .services import confirmations, expiration, payments as payment_service, workflow
from .services import booker_lookup as booker_service
from .services import reschedule as reschedule_service
from .services.availability import check_availability, find_alternatives
from .services.package_availability import package_availability, operator_availability
from .services.pricing import quote_fees, quote_to_dict, rates_payload
from .services.public_tracking import reservation_for_tracking_token
from .services.recommendations import recommend_resources_with_pricing
from .services.edit_verification import (
    decrypt_payload,
    encrypt_payload,
    generate_otp,
    generate_session_token,
    hash_otp,
    hash_session_token,
    verify_otp,
)

logger = logging.getLogger(__name__)


def _record_rebook_lineage(request, reservation):
    """Record a rebook / new-schedule link on the ORIGINAL expired reservation.

    The original is never otherwise mutated: this only appends a timeline event
    naming the new reservation, so history stays accurate and traceable. Staff
    rebooks read as "Rebooked"; a requester's own request as "New Schedule
    Requested".
    """
    original = reservation.rebooked_from
    if original is None:
        return
    event_type = (
        ReservationEvent.EventType.REBOOKED
        if request.user.is_gso_staff
        else ReservationEvent.EventType.NEW_SCHEDULE_REQUESTED
    )
    workflow.record_event(
        original,
        event_type,
        actor=request.user,
        from_status=Reservation.Status.EXPIRED,
        to_status=Reservation.Status.EXPIRED,
        message=(
            f"Created new reservation {reservation.reservation_id} from "
            f"expired reservation {original.reservation_id}."
        ),
    )


def _trusted_requester_type(request, requested) -> str:
    """Decide the pricing context from trusted data, never a client flag.

    External-organization pricing applies to GSU staff (who create external
    reservations on an organization's behalf) and to members of an approved
    external organization booking for their own organization. Everyone else
    is treated as an internal campus requester, whose reservations are free.
    A forged ``requester_type=EXTERNAL`` from an ordinary requester therefore
    cannot switch on external fees.
    """
    user = getattr(request, "user", None)
    if user is None or not user.is_authenticated:
        return Reservation.RequesterType.CAMPUS
    if requested == Reservation.RequesterType.EXTERNAL and user.is_gso_staff:
        return Reservation.RequesterType.EXTERNAL
    # Everyone else is decided by the authenticated profile: only a member of
    # an external, approved, active organization is priced as external.
    # Internal managed organizations (CAS, CTED, …) always read as CAMPUS, so
    # they never receive external facility/resource fees.
    if user.trusted_requester_type == Reservation.RequesterType.EXTERNAL:
        return Reservation.RequesterType.EXTERNAL
    return Reservation.RequesterType.CAMPUS


def _pending_edit_payload(serializer):
    """Convert only validated editable fields into encrypted JSON-safe data."""
    values = dict(serializer.validated_data)
    values.pop("_availability_report", None)
    return json.loads(json.dumps(values, default=lambda value: value.isoformat()))


def _reservation_email(reservation):
    if reservation.requester and reservation.requester.email:
        return reservation.requester.email.strip()
    return (reservation.contact_email or "").strip()


def _masked_email(email):
    local, separator, domain = email.partition("@")
    if not separator:
        return ""
    return f"{local[:1]}{'*' * min(max(len(local) - 1, 2), 6)}@{domain}"


def _record_submission_metadata(request, reservation):
    """Link the organization and store supplementary submission metadata.

    Runs only after a reservation has been saved successfully, so an invalid
    or abandoned submission can never create an organization record. The IP is
    resolved from the trusted proxy chain and is not used for identity.
    """
    link_reservation_organization(reservation, create=True)
    ip = get_client_ip(request)
    if ip and reservation.submission_ip != ip:
        reservation.submission_ip = ip
        reservation.save(update_fields=["submission_ip"])


def _apply_booker_lookup(reservation, request):
    """Apply a verified returning-booker token after a successful save."""
    token = ""
    if hasattr(request, "data") and hasattr(request.data, "get"):
        token = str(request.data.get("booker_session") or "")
    if not token:
        return
    try:
        booker_service.apply_booker_updates(reservation, token)
    except Exception:  # noqa: BLE001 — metadata refresh must never fail a booking
        logger.exception("Returning-booker record refresh failed")


def _masked_phone(phone):
    digits = "".join(char for char in (phone or "") if char.isdigit())
    if len(digits) < 4:
        return ""
    return f"•••• {digits[-4:]}"


@api_view(["POST"])
@authentication_classes([])
@permission_classes([AllowAny])
@throttle_classes([PublicReservationThrottle])
def public_reservation_track(request):
    """Resolve a guest reservation from its public reference.

    Signed links remain valid for compatibility. Reference lookups are still
    restricted to guest reservations (never account-owned ones) and return the
    same minimal, non-sensitive response; the strict public throttle remains
    in force.
    """
    data = request.data if hasattr(request.data, "get") else {}
    token = data.get("token")
    if token:
        reservation = reservation_for_tracking_token(token)
    else:
        reference = str(data.get("reservation_id", "")).strip().upper()
        reservation = None
        if reference:
            reservation = Reservation.objects.select_related("facility").filter(
                reservation_id__iexact=reference,
                requester__isnull=True,
                created_by__isnull=True,
            ).first()
    if reservation is None:
        return Response(
            {"detail": "We could not find a reservation with that ID."},
            status=status.HTTP_404_NOT_FOUND,
        )
    return Response(PublicTrackSerializer(reservation).data)


def _public_edit_reservation(reference, *, lock=False):
    """Resolve only guest reservations eligible for reference-based editing."""
    reference = str(reference or "").strip().upper()
    if not reference:
        return None
    reservations = Reservation.objects.select_related("facility")
    if lock:
        reservations = reservations.select_for_update()
    reservation = reservations.filter(
        reservation_id__iexact=reference,
        requester__isnull=True,
        created_by__isnull=True,
    ).first()
    if (
        reservation is None
        or reservation.status != Reservation.Status.PENDING
        or not reservation.contact_email.strip()
    ):
        return None
    return reservation


@api_view(["POST"])
@authentication_classes([])
@permission_classes([AllowAny])
@throttle_classes([PublicReservationEditOTPThrottle])
def public_reservation_edit_details(request):
    """Return only editable form values, never contact email or admin data."""
    data = request.data if hasattr(request.data, "get") else {}
    reservation = _public_edit_reservation(data.get("reservation_id"))
    if reservation is None:
        return Response({"detail": "This reservation cannot be edited."}, status=404)
    return Response({
        "id": reservation.pk,
        "reservation_id": reservation.reservation_id,
        "requester_type": reservation.requester_type,
        "organization": reservation.organization,
        "facility_id": reservation.facility_id,
        "date": reservation.date,
        "start_time": reservation.start_time,
        "end_time": reservation.end_time,
        "event_name": reservation.event_name,
        "event_type": reservation.event_type,
        "purpose": reservation.purpose,
        "description": reservation.description,
        "expected_participants": reservation.expected_participants,
        "notes": reservation.notes,
        "contact_person": reservation.contact_person,
        "contact_phone": reservation.contact_phone,
        "items": [
            {
                "equipment_id": item.equipment_id,
                "quantity": item.quantity,
                "operator_requested": item.operator_requested,
            }
            for item in reservation.items.all()
        ],
    })


@api_view(["POST"])
@authentication_classes([])
@permission_classes([AllowAny])
@throttle_classes([PublicReservationEditOTPThrottle])
def public_reservation_request_edit_otp(request):
    data = request.data if hasattr(request.data, "get") else {}
    reference = str(data.get("reservation_id", "")).strip().upper()
    reservation = _public_edit_reservation(reference)
    if reservation is None:
        return Response({"detail": "This reservation cannot be edited."}, status=404)
    serializer = ReservationResubmitSerializer(
        reservation,
        data=data,
        context={"request": request, "public_submission": True},
    )
    try:
        serializer.is_valid(raise_exception=True)
    except ValidationError as exc:
        if exc.get_codes().get("availability"):
            return Response({
                "detail": "Resource conflict detected",
                "availability": getattr(serializer, "_availability_report", {}),
            }, status=status.HTTP_409_CONFLICT)
        raise

    now = timezone.now()
    otp = generate_otp()
    session_token = generate_session_token()
    with transaction.atomic():
        reservation = _public_edit_reservation(reference, lock=True)
        if reservation is None:
            return Response({"detail": "This reservation cannot be edited."}, status=404)
        ReservationEditVerification.objects.filter(
            reservation=reservation,
            requester__isnull=True,
            consumed_at__isnull=True,
        ).update(consumed_at=now)
        verification = ReservationEditVerification.objects.create(
            reservation=reservation,
            requester=None,
            encrypted_payload=encrypt_payload(_pending_edit_payload(serializer)),
            otp_hash=hash_otp(otp),
            session_token_hash=hash_session_token(session_token),
            expires_at=now + datetime.timedelta(minutes=5),
            resend_available_at=now + datetime.timedelta(seconds=60),
        )

    from notifications.email_service import send_reservation_edit_otp

    if not send_reservation_edit_otp(reservation, reservation.contact_email.strip(), otp):
        verification.delete()
        return Response({"detail": "The verification email could not be sent. Please try again."}, status=503)
    return Response({
        "verification_session": session_token,
        "expires_at": verification.expires_at,
        "resend_available_at": verification.resend_available_at,
        "email_hint": _masked_email(reservation.contact_email.strip()),
    }, status=202)


@api_view(["POST"])
@authentication_classes([])
@permission_classes([AllowAny])
@throttle_classes([PublicReservationEditOTPThrottle])
def public_reservation_resend_edit_otp(request):
    data = request.data if hasattr(request.data, "get") else {}
    reference = str(data.get("reservation_id", "")).strip().upper()
    session_token = str(data.get("verification_session", ""))
    token_hash = hash_session_token(session_token) if session_token else ""
    now = timezone.now()
    with transaction.atomic():
        reservation = _public_edit_reservation(reference, lock=True)
        verification = None if reservation is None else ReservationEditVerification.objects.select_for_update().filter(
            reservation=reservation,
            requester__isnull=True,
            session_token_hash=token_hash,
            consumed_at__isnull=True,
        ).first()
        if reservation is None or verification is None:
            return Response({"detail": "This verification session is no longer valid."}, status=400)
        if now >= verification.expires_at:
            verification.consumed_at = now
            verification.save(update_fields=["consumed_at", "updated_at"])
            return Response({"detail": "This verification code has expired. Start editing again."}, status=400)
        if now < verification.resend_available_at:
            return Response({"detail": "Please wait before requesting another code.", "resend_available_at": verification.resend_available_at}, status=429)
        otp = generate_otp()
        verification.otp_hash = hash_otp(otp)
        verification.attempts = 0
        verification.expires_at = now + datetime.timedelta(minutes=5)
        verification.resend_available_at = now + datetime.timedelta(seconds=60)
        verification.save(update_fields=["otp_hash", "attempts", "expires_at", "resend_available_at", "updated_at"])

    from notifications.email_service import send_reservation_edit_otp

    if not send_reservation_edit_otp(reservation, reservation.contact_email.strip(), otp):
        verification.consumed_at = timezone.now()
        verification.save(update_fields=["consumed_at", "updated_at"])
        return Response({"detail": "The verification email could not be sent. Restart the edit."}, status=503)
    return Response({"expires_at": verification.expires_at, "resend_available_at": verification.resend_available_at}, status=202)


@api_view(["POST"])
@authentication_classes([])
@permission_classes([AllowAny])
@throttle_classes([PublicReservationEditOTPThrottle])
def public_reservation_verify_edit_otp(request):
    data = request.data if hasattr(request.data, "get") else {}
    reference = str(data.get("reservation_id", "")).strip().upper()
    session_token = str(data.get("verification_session", ""))
    otp = str(data.get("otp", ""))
    if len(otp) != 6 or not otp.isdigit():
        return Response({"detail": "Enter the six-digit verification code."}, status=400)
    token_hash = hash_session_token(session_token) if session_token else ""
    now = timezone.now()
    with transaction.atomic():
        reservation = _public_edit_reservation(reference, lock=True)
        verification = None if reservation is None else ReservationEditVerification.objects.select_for_update().filter(
            reservation=reservation,
            requester__isnull=True,
            session_token_hash=token_hash,
            consumed_at__isnull=True,
        ).first()
        if reservation is None or verification is None:
            return Response({"detail": "This verification session is no longer valid."}, status=400)
        if now >= verification.expires_at:
            verification.consumed_at = now
            verification.save(update_fields=["consumed_at", "updated_at"])
            return Response({"detail": "This verification code has expired. Start editing again."}, status=400)
        if verification.attempts >= 5:
            return Response({"detail": "Too many incorrect codes. Start editing again."}, status=400)
        if not verify_otp(otp, verification.otp_hash):
            verification.attempts += 1
            verification.save(update_fields=["attempts", "updated_at"])
            return Response({"detail": f"Incorrect code. {max(0, 5 - verification.attempts)} attempts remaining."}, status=400)
        verification.consumed_at = now
        verification.save(update_fields=["consumed_at", "updated_at"])
        try:
            payload = decrypt_payload(verification.encrypted_payload)
            serializer = ReservationResubmitSerializer(
                reservation,
                data=payload,
                context={"request": request, "public_submission": True},
            )
            serializer.is_valid(raise_exception=True)
        except ValueError as exc:
            verification.delete()
            return Response({"detail": str(exc)}, status=400)
        except ValidationError as exc:
            verification.delete()
            if exc.get_codes().get("availability"):
                return Response({"detail": "Availability changed while you were verifying. Review the schedule and try again.", "availability": getattr(serializer, "_availability_report", {})}, status=409)
            return Response(exc.detail, status=400)
        reservation = serializer.save()
        workflow.resubmit_reservation(reservation, None)
        verification.delete()
        recipient_email = reservation.contact_email.strip()
        from notifications.email_service import send_reservation_modified
        if recipient_email:
            transaction.on_commit(
                lambda current=reservation, recipient=recipient_email: send_reservation_modified(current, recipient),
                robust=True,
            )
    return Response(PublicTrackSerializer(reservation).data)


def _public_reschedule_reservation(reference, *, lock=False):
    """Resolve only guest reservations eligible for a reschedule request.

    Account-owned reservations, unapproved reservations, and reservations whose
    event has already started are never reachable through the public API.
    """
    reference = str(reference or "").strip().upper()
    if not reference:
        return None
    reservations = Reservation.objects.select_related("facility")
    if lock:
        reservations = reservations.select_for_update()
    reservation = reservations.filter(
        reservation_id__iexact=reference,
        requester__isnull=True,
        created_by__isnull=True,
    ).first()
    if (
        reservation is None
        or reservation.status != Reservation.Status.APPROVED
        or not reservation.contact_email.strip()
        or reservation.has_started
    ):
        return None
    return reservation


@api_view(["POST"])
@authentication_classes([])
@permission_classes([AllowAny])
@throttle_classes([PublicReservationEditOTPThrottle])
def public_reschedule_request_otp(request):
    """Validate a proposed schedule and email an OTP to the contact on file.

    No reschedule request exists until the code is verified. The requested
    changes are encrypted in a short-lived verification row.
    """
    data = request.data if hasattr(request.data, "get") else {}
    reference = str(data.get("reservation_id", "")).strip().upper()
    reservation = _public_reschedule_reservation(reference)
    if reservation is None:
        return Response({"detail": "This reservation cannot be rescheduled."}, status=404)

    serializer = RescheduleRequestInputSerializer(data=data)
    serializer.is_valid(raise_exception=True)
    payload = dict(serializer.validated_data)
    if (
        payload["requested_date"] == reservation.date
        and payload["requested_start_time"] == reservation.start_time
        and payload["requested_end_time"] == reservation.end_time
    ):
        return Response(
            {"detail": "The requested schedule is the same as the current one."},
            status=400,
        )
    if RescheduleRequest.objects.filter(
        reservation=reservation, status=RescheduleRequest.Status.PENDING
    ).exists():
        return Response(
            {"detail": "A reschedule request for this reservation is already awaiting review."},
            status=409,
        )

    report = reschedule_service.availability_for(
        reservation,
        payload["requested_date"],
        payload["requested_start_time"],
        payload["requested_end_time"],
    )
    if not report["overall"]["ok"]:
        return Response(
            {
                "detail": "The requested schedule is unavailable.",
                "availability": report,
            },
            status=status.HTTP_409_CONFLICT,
        )

    now = timezone.now()
    with transaction.atomic():
        reservation = _public_reschedule_reservation(reference, lock=True)
        if reservation is None:
            return Response(
                {"detail": "This reservation cannot be rescheduled."}, status=404
            )
        active = RescheduleVerification.objects.select_for_update().filter(
            reservation=reservation, consumed_at__isnull=True
        )
        latest = active.order_by("-created_at").first()
        if latest is not None and now < latest.resend_available_at:
            return Response(
                {
                    "detail": "Please wait before requesting another code.",
                    "resend_available_at": latest.resend_available_at,
                },
                status=429,
            )
        # A new code invalidates every previously issued one.
        active.update(consumed_at=now)
        otp = generate_otp()
        session_token = generate_session_token()
        verification = RescheduleVerification.objects.create(
            reservation=reservation,
            encrypted_payload=encrypt_payload(
                {
                    "requested_date": payload["requested_date"].isoformat(),
                    "requested_start_time": payload["requested_start_time"].isoformat(),
                    "requested_end_time": payload["requested_end_time"].isoformat(),
                    "reason": payload["reason"],
                }
            ),
            otp_hash=hash_otp(otp),
            session_token_hash=hash_session_token(session_token),
            expires_at=now + datetime.timedelta(minutes=5),
            resend_available_at=now + datetime.timedelta(seconds=60),
        )

    from notifications.email_service import send_reschedule_otp

    if not send_reschedule_otp(reservation, reservation.contact_email.strip(), otp):
        verification.delete()
        return Response(
            {"detail": "The verification email could not be sent. Please try again."},
            status=503,
        )
    return Response(
        {
            "verification_session": session_token,
            "expires_at": verification.expires_at,
            "resend_available_at": verification.resend_available_at,
            "email_hint": _masked_email(reservation.contact_email.strip()),
        },
        status=202,
    )


@api_view(["POST"])
@authentication_classes([])
@permission_classes([AllowAny])
@throttle_classes([PublicReservationEditOTPThrottle])
def public_reschedule_verify_otp(request):
    """Verify the OTP and create the reschedule request for admin review."""
    data = request.data if hasattr(request.data, "get") else {}
    reference = str(data.get("reservation_id", "")).strip().upper()
    session_token = str(data.get("verification_session", ""))
    otp = str(data.get("otp", ""))
    if len(otp) != 6 or not otp.isdigit():
        return Response({"detail": "Enter the six-digit verification code."}, status=400)
    token_hash = hash_session_token(session_token) if session_token else ""
    now = timezone.now()
    with transaction.atomic():
        reservation = _public_reschedule_reservation(reference, lock=True)
        verification = None
        if reservation is not None:
            verification = RescheduleVerification.objects.select_for_update().filter(
                reservation=reservation,
                session_token_hash=token_hash,
                consumed_at__isnull=True,
            ).first()
        if reservation is None or verification is None:
            return Response(
                {"detail": "This verification session is no longer valid."}, status=400
            )
        if now >= verification.expires_at:
            verification.consumed_at = now
            verification.save(update_fields=["consumed_at", "updated_at"])
            return Response(
                {"detail": "This verification code has expired. Start the request again."},
                status=400,
            )
        if verification.attempts >= 5:
            return Response(
                {"detail": "Too many incorrect codes. Start the request again."},
                status=400,
            )
        if not verify_otp(otp, verification.otp_hash):
            verification.attempts += 1
            verification.save(update_fields=["attempts", "updated_at"])
            return Response(
                {
                    "detail": (
                        f"Incorrect code. {max(0, 5 - verification.attempts)} "
                        "attempts remaining."
                    )
                },
                status=400,
            )
        try:
            payload = decrypt_payload(verification.encrypted_payload)
        except ValueError as exc:
            verification.delete()
            return Response({"detail": str(exc)}, status=400)
        serializer = RescheduleRequestInputSerializer(data=payload)
        serializer.is_valid(raise_exception=True)
        if RescheduleRequest.objects.filter(
            reservation=reservation, status=RescheduleRequest.Status.PENDING
        ).exists():
            verification.consumed_at = now
            verification.save(update_fields=["consumed_at", "updated_at"])
            return Response(
                {"detail": "A reschedule request for this reservation is already awaiting review."},
                status=409,
            )
        request_row = RescheduleRequest.objects.create(
            reservation=reservation,
            requested_date=serializer.validated_data["requested_date"],
            requested_start_time=serializer.validated_data["requested_start_time"],
            requested_end_time=serializer.validated_data["requested_end_time"],
            reason=serializer.validated_data["reason"],
        )
        verification.consumed_at = now
        verification.save(update_fields=["consumed_at", "updated_at"])
        event = workflow.record_event(
            reservation,
            ReservationEvent.EventType.RESCHEDULE_REQUESTED,
            actor=None,
            from_status=reservation.status,
            to_status=reservation.status,
            message=(
                f"OTP-verified reschedule request for {request_row.requested_date} "
                f"{request_row.requested_start_time:%H:%M}–"
                f"{request_row.requested_end_time:%H:%M}. "
                f"Reason: {request_row.reason}"
            ),
        )
        notify_staff(
            Notification.Type.RESERVATION,
            "Reschedule request submitted",
            (
                f"{reservation.event_name} ({reservation.reservation_id}) has a "
                "reschedule request awaiting review."
            ),
            f"/reservations/{reservation.id}",
            event_key=f"reservation-event:{event.pk}:reschedule-requested",
        )
        recipient = reservation.contact_email.strip()
        from notifications.email_service import send_reschedule_submitted

        transaction.on_commit(
            lambda current=reservation, req=request_row, to=recipient: (
                send_reschedule_submitted(current, req, to)
            ),
            robust=True,
        )
    return Response(PublicTrackSerializer(reservation).data)


@api_view(["POST"])
@authentication_classes([])
@permission_classes([AllowAny])
@throttle_classes([PublicReservationThrottle])
def public_reservation_upload_approval_letter(request):
    """Allow a contact to provide a missing approval letter for an internal
    reservation that is still pending review.

    The lookup stays limited to guest reservations, so account-owned
    reservations can never be modified through this public endpoint.
    The document is optional; uploading one later does not bypass the existing
    GSU approval workflow.
    """
    data = request.data if hasattr(request.data, "get") else {}
    reference = str(data.get("reservation_id", "")).strip().upper()
    reservation = None
    if reference:
        reservation = Reservation.objects.filter(
            reservation_id__iexact=reference,
            requester__isnull=True,
            created_by__isnull=True,
        ).first()
    if reservation is None:
        return Response(
            {"detail": "We could not find a reservation with that ID."},
            status=status.HTTP_404_NOT_FOUND,
        )
    if reservation.status != Reservation.Status.PENDING:
        return Response({"detail": "Documents can only be added while a reservation is pending review."}, status=409)
    if not reservation.is_internal:
        return Response(
            {"detail": "External reservations do not use an event approval letter."},
            status=409,
        )

    upload = request.data.get("approval_letter_image")
    if upload in (None, "", [], {}):
        return Response(
            {"detail": "An approval letter image is required to attach the document."},
            status=400,
        )
    if reservation.has_approval_letter_document:
        return Response({"detail": "An event approval letter has already been submitted."}, status=409)

    serializer = PublicApprovalLetterUploadSerializer(data=data)
    serializer.is_valid(raise_exception=True)
    previous_name = reservation.approval_letter_image.name if reservation.approval_letter_image else ""
    reservation.approval_letter_image = serializer.validated_data["approval_letter_image"]
    reservation.save(update_fields=["approval_letter_image", "approval_letter_required", "approval_document_status", "updated_at"])
    if previous_name and previous_name != reservation.approval_letter_image.name:
        reservation.approval_letter_image.storage.delete(previous_name)
    notify_staff(
        Notification.Type.RESERVATION,
        "Event approval letter submitted",
        f"The approval letter for {reservation.reservation_id} is ready for review.",
        f"/reservations/{reservation.pk}",
        event_key=f"reservation:{reservation.pk}:approval-letter:{reservation.approval_letter_image.name}",
    )
    return Response(PublicTrackSerializer(reservation).data)


@api_view(["GET"])
@permission_classes([IsGsoStaff])
def reservation_approval_letter_image(request, pk):
    """Stream a requester-uploaded image only to authorized GSU staff."""
    reservation = Reservation.objects.filter(pk=pk).first()
    if reservation is None or not reservation.has_approval_letter_document:
        return Response({"detail": "Approval letter image not found."}, status=404)
    name = Path(reservation.approval_letter_image.name).name
    response = FileResponse(
        reservation.approval_letter_image.open("rb"),
        as_attachment=False,
        filename=name,
        content_type=mimetypes.guess_type(name)[0] or "application/octet-stream",
    )
    response["X-Content-Type-Options"] = "nosniff"
    response["Cache-Control"] = "private, no-store"
    return response


@api_view(["GET"])
@authentication_classes([])
@permission_classes([AllowAny])
def public_organization_search(request):
    """GET /api/public/reservations/organizations/ — search external orgs.

    Powers the public reservation form's searchable organization input: the
    requester can reuse a registry record or keep a new name and let the
    submission create it. Only the identity fields are exposed (never contact
    details or member data), and managed INTERNAL organizations are excluded
    because the internal flow has its own picker.
    """
    search = (
        request.query_params.get("search")
        or request.query_params.get("q")
        or ""
    ).strip()
    organizations = (
        Organization.objects.filter(is_active=True)
        .exclude(organization_type=Organization.OrganizationType.INTERNAL)
        .order_by("-last_reservation_date", "organization_name")
    )
    if search:
        organizations = organizations.filter(
            Q(organization_name__icontains=search)
            | Q(normalized_name__icontains=search.lower())
        )
    return Response(
        [
            {
                "id": organization.id,
                "organization_code": organization.organization_code,
                "organization_name": organization.organization_name,
                "organization_type": organization.organization_type,
                "organization_type_label": organization.get_organization_type_display(),
            }
            for organization in organizations[:20]
        ]
    )


@api_view(["GET"])
@authentication_classes([])
@permission_classes([AllowAny])
def public_reservation_catalog(request):
    """Minimal facility data needed to start a public reservation."""
    from facilities.serializers import FacilitySerializer

    facilities = Facility.objects.filter(is_active=True).prefetch_related(
        "operating_hours", "images"
    )
    rows = FacilitySerializer(facilities, many=True, context={"request": request}).data
    allowed = (
        "id", "name", "facility_type", "facility_type_label", "description",
        "capacity", "location", "image", "images", "rules", "seating_type",
        "seating_type_label", "built_in_seats", "built_ins", "built_in_amenities",
        "status", "status_label", "operating_hours", "availability", "is_active",
    )
    return Response([{key: row.get(key) for key in allowed} for row in rows])


@api_view(["GET"])
@authentication_classes([])
@permission_classes([AllowAny])
def public_facility_resources(request, facility_id):
    """Only reservation-selectable resources for one active facility."""
    from equipment.models import FacilityResource
    from equipment.serializers import FacilityResourceSerializer

    facility = Facility.objects.filter(pk=facility_id, is_active=True).first()
    if facility is None:
        return Response({"detail": "Facility not found."}, status=status.HTTP_404_NOT_FOUND)
    rows = FacilityResource.objects.filter(
        facility=facility, is_active=True, equipment__is_active=True
    ).select_related("equipment__category").prefetch_related("equipment__equipment_images")
    serialized = FacilityResourceSerializer(
        rows, many=True, context={"request": request}
    ).data
    allowed = (
        "id", "facility", "equipment_id", "name", "equipment_description",
        "category", "unit", "condition", "condition_label", "equipment_status",
        "allocation_type", "status", "status_label", "quantity", "total_quantity", "description",
        "additional_fee", "operator_available", "operator_required", "operator_fee",
        "display_order", "is_active", "availability", "image", "images",
    )
    return Response({"facility_id": facility.id, "resources": [
        {key: row.get(key) for key in allowed} for row in serialized
    ]})


@api_view(["POST"])
@authentication_classes([])
@permission_classes([AllowAny])
def public_availability_check(request):
    """Public conflict/pricing check; private reservation exclusion is unavailable."""
    data = request.data
    if data.get("exclude_id"):
        return Response({"detail": "Public availability checks cannot exclude reservations."}, status=400)
    try:
        requester_type = data.get("requester_type", Reservation.RequesterType.CAMPUS)
        if requester_type not in Reservation.RequesterType.values:
            raise ValueError("Invalid requester type.")
        facility_id = int(data["facility_id"])
        target_date = datetime.date.fromisoformat(data["date"])
        start = datetime.time.fromisoformat(data["start_time"])
        end = datetime.time.fromisoformat(data["end_time"])
        facility = Facility.objects.filter(pk=facility_id, is_active=True).first()
        if facility is None:
            return Response({"detail": "Facility not found."}, status=404)
        items = data.get("items", [])
        if not isinstance(items, list):
            raise ValueError("items must be a list.")
        seen_equipment_ids = set()
        for item in items:
            if not isinstance(item, dict) or int(item.get("quantity", 0)) < 1:
                raise ValueError("Each resource quantity must be a positive integer.")
            equipment_id = int(item.get("equipment_id", 0))
            if equipment_id in seen_equipment_ids:
                raise ValueError("Each equipment item can only be listed once.")
            seen_equipment_ids.add(equipment_id)
            from equipment.models import Equipment
            if not Equipment.objects.filter(pk=equipment_id, is_active=True).exists():
                raise ValueError("One of the requested resources is not available.")
        if unassigned_equipment_for_facility(facility_id, items):
            return Response({"detail": "A requested resource is not assigned to this facility."}, status=400)
        report = check_availability(facility_id, target_date, start, end, items)
    except (KeyError, TypeError, ValueError) as exc:
        return Response({"detail": f"Invalid request: {exc}"}, status=400)
    # The shared internal report includes event names and requester identity in
    # conflict rows. Public callers need only the availability result.
    report["facility"]["conflicts"] = []
    def quote(date_value, start_value, end_value):
        return quote_to_dict(quote_fees(
            requester_type, facility=facility, items=data.get("items", []),
            start_time=start_value, end_time=end_value, target_date=date_value,
        ))
    report["pricing"] = quote(target_date, start, end)
    report["alternatives"] = find_alternatives(
        facility_id, target_date, start, end, data.get("items", [])
    )
    for slot in report["alternatives"]:
        slot["pricing"] = quote(
            datetime.date.fromisoformat(slot["date"]),
            datetime.time.fromisoformat(slot["start_time"]),
            datetime.time.fromisoformat(slot["end_time"]),
        )
    return Response(report)


@api_view(["POST"])
@authentication_classes([])
@permission_classes([AllowAny])
def public_resource_recommendation(request):
    """Public recommendation endpoint without requester/private context."""
    data = request.data
    requester_type = data.get("requester_type", Reservation.RequesterType.CAMPUS)
    if requester_type not in Reservation.RequesterType.values:
        return Response({"detail": "Invalid requester type."}, status=400)
    if data.get("facility_id") and not Facility.objects.filter(
        pk=data["facility_id"], is_active=True
    ).exists():
        return Response({"detail": "Facility not found."}, status=404)
    try:
        result = recommend_resources_with_pricing(
            data.get("event_type", Reservation.EventType.OTHER),
            int(data.get("expected_participants", 0) or 0),
            facility_id=data.get("facility_id"), purpose=data.get("purpose", ""),
            event_name=data.get("event_name", ""),
            special_requirements=data.get("special_requirements", ""),
            target_date=datetime.date.fromisoformat(data["date"]) if data.get("date") else None,
            start_time=datetime.time.fromisoformat(data["start_time"]) if data.get("start_time") else None,
            end_time=datetime.time.fromisoformat(data["end_time"]) if data.get("end_time") else None,
            requester_type=requester_type,
        )
    except (TypeError, ValueError) as exc:
        return Response({"detail": f"Invalid request: {exc}"}, status=400)
    return Response(result)


@api_view(["GET"])
@authentication_classes([])
@permission_classes([AllowAny])
def public_pricing_rates(request):
    return Response({"currency": "PHP", "rates": rates_payload()})


@api_view(["POST"])
@authentication_classes([])
@permission_classes([AllowAny])
def public_reservation_submit(request):
    """Create a guest reservation through the existing validation/workflow."""
    incoming = {key: request.data.get(key) for key in request.data}
    if isinstance(incoming.get("items"), str):
        try:
            incoming["items"] = json.loads(incoming["items"])
        except (TypeError, ValueError):
            return Response({"items": ["Expected a valid list of reservation resources."]}, status=400)
    serializer = ReservationCreateSerializer(
        data=incoming,
        context={"request": request, "public_submission": True},
    )
    try:
        serializer.is_valid(raise_exception=True)
    except ValidationError as exc:
        if exc.get_codes().get("availability"):
            report = getattr(serializer, "_availability_report", {})
            if report.get("facility"):
                report["facility"]["conflicts"] = []
            return Response({
                "detail": "Resource conflict detected",
                "availability": report,
            }, status=status.HTTP_409_CONFLICT)
        raise
    reservation = serializer.save()
    # Only a successfully saved reservation reaches these: abandoned or
    # invalid submissions create neither an organization record nor IP
    # metadata. The returning-booker token is single-use and applied here, not
    # during validation.
    _record_submission_metadata(request, reservation)
    _apply_booker_lookup(reservation, request)
    workflow.record_event(
        reservation, ReservationEvent.EventType.CREATED, actor=None,
        message="Public reservation submitted for approval.",
    )
    notify_staff(
        Notification.Type.RESERVATION, "New reservation request",
        f"{reservation.event_name} on {reservation.date} ({reservation.start_time:%H:%M}–{reservation.end_time:%H:%M}) is awaiting approval.",
        f"/reservations/{reservation.id}",
        event_key=f"reservation:{reservation.pk}:submitted",
    )
    confirmations.schedule_booking_confirmation(reservation)
    return Response({
        "id": reservation.id,
        "reservation_id": reservation.reservation_id,
        "status": reservation.status,
        "event_name": reservation.event_name,
        "organization": reservation.organization,
        "facility": reservation.facility.name,
        "date": reservation.date,
        "start_time": reservation.start_time,
        "end_time": reservation.end_time,
        "requester": reservation.organization or reservation.contact_person,
        "requester_type": reservation.requester_type,
        "approval_document_status": reservation.approval_document_status,
        "approval_document_status_label": reservation.get_approval_document_status_display(),
    }, status=status.HTTP_201_CREATED)


@api_view(["POST"])
@authentication_classes([])
@permission_classes([AllowAny])
@throttle_classes([BookerLookupThrottle])
def public_booker_lookup(request):
    """POST /api/public/reservations/booker-lookup/ — start a phone lookup.

    The phone only identifies a previous successful reservation; saved details
    are withheld until the email on file confirms an OTP.
    """
    data = request.data if hasattr(request.data, "get") else {}
    phone = str(data.get("phone") or "").strip()
    requester_type = str(
        data.get("requester_type") or Reservation.RequesterType.EXTERNAL
    ).strip().upper()
    try:
        verification, otp, email, session_token = booker_service.start_lookup(
            phone, requester_type=requester_type
        )
    except booker_service.BookerLookupError as exc:
        return Response({"detail": exc.message}, status=exc.status_code)

    from notifications.email_service import send_booker_lookup_otp

    if not send_booker_lookup_otp(email, otp, _masked_phone(verification.phone)):
        verification.delete()
        return Response(
            {"detail": "The verification email could not be sent. Please try again."},
            status=status.HTTP_503_SERVICE_UNAVAILABLE,
        )
    return Response(
        {
            "verification_session": session_token,
            "expires_at": verification.expires_at,
            "resend_available_at": verification.resend_available_at,
            "email_hint": _masked_email(email),
            "phone_hint": _masked_phone(verification.phone),
        },
        status=status.HTTP_202_ACCEPTED,
    )


@api_view(["POST"])
@authentication_classes([])
@permission_classes([AllowAny])
@throttle_classes([BookerLookupThrottle])
def public_booker_resend(request):
    """POST /api/public/reservations/booker-resend/ — new lookup code."""
    data = request.data if hasattr(request.data, "get") else {}
    try:
        verification, otp = booker_service.resend_lookup_otp(
            str(data.get("verification_session") or "")
        )
    except booker_service.BookerLookupError as exc:
        return Response({"detail": exc.message}, status=exc.status_code)

    from notifications.email_service import send_booker_lookup_otp

    if not send_booker_lookup_otp(
        verification.contact_email, otp, _masked_phone(verification.phone)
    ):
        return Response(
            {"detail": "The verification email could not be sent. Please try again."},
            status=status.HTTP_503_SERVICE_UNAVAILABLE,
        )
    return Response(
        {
            "expires_at": verification.expires_at,
            "resend_available_at": verification.resend_available_at,
        },
        status=status.HTTP_202_ACCEPTED,
    )


@api_view(["POST"])
@authentication_classes([])
@permission_classes([AllowAny])
@throttle_classes([BookerLookupThrottle])
def public_booker_verify(request):
    """POST /api/public/reservations/booker-verify/ — verify and return details."""
    data = request.data if hasattr(request.data, "get") else {}
    try:
        verification, booker_token = booker_service.verify_lookup(
            str(data.get("verification_session") or ""),
            str(data.get("otp") or ""),
        )
    except booker_service.BookerLookupError as exc:
        return Response({"detail": exc.message}, status=exc.status_code)

    details = booker_service.details_for(verification)
    if details.get("organization_type") != "INTERNAL":
        details["organization_type"] = Reservation.ORGANIZATION_TYPE_FROM_ORGANIZATION.get(
            details.get("organization_type", ""),
            Reservation.OrganizationType.OTHER,
        )
    return Response(
        {
            "booker_session": booker_token,
            "expires_at": verification.expires_at,
            "details": details,
        }
    )


class ReservationViewSet(viewsets.ModelViewSet):
    """Administrative reservation management + requester self-service.

    A not-approved account may list and read reservations it is authorized to
    see, but every write — create, resubmit, cancel, check-in/out, approval —
    is a state change refused by ``IsAccountApprovedOrReadOnly`` (and, for the
    staff-only actions, by ``IsGsoStaff`` on top).
    """
    permission_classes = [IsAuthenticated, IsAccountApprovedOrReadOnly]

    search_fields = (
        "event_name",
        "organization",
        "contact_person",
        "contact_email",
        "requester__first_name",
        "requester__last_name",
        "reservation_id",
    )
    ordering_fields = ("date", "created_at", "start_time", "status")

    def get_queryset(self):
        # Synchronise expiration before anything is read, so a stale PENDING
        # never reaches the list, the detail view, or an action endpoint (the
        # approval and check-in paths re-check their own object as well).
        expiration.expire_overdue_reservations()
        qs = Reservation.objects.select_related(
            "facility",
            "requester",
            "created_by",
            "approved_by",
            "organization_ref",
        ).prefetch_related("items__equipment__category", "events", "reschedule_requests")
        user = self.request.user

        if not user.is_gso_staff:
            qs = qs.filter(requester=user)

        params = self.request.query_params
        status_filter = params.get("status")
        if status_filter:
            qs = qs.filter(status=status_filter)
        # Requester-type filter: campus vs external usage at a glance.
        requester_type = params.get("requester_type")
        if requester_type:
            qs = qs.filter(requester_type=requester_type)
        # Organization filter: a managed internal organization's acronym/code
        # (CAS, CTED, …), or "EXTERNAL" for any external requester.
        organization = (params.get("organization") or "").strip()
        if organization and organization.lower() not in ("undefined", "null", "all"):
            if organization.upper() == Reservation.RequesterType.EXTERNAL:
                qs = qs.filter(requester_type=Reservation.RequesterType.EXTERNAL)
            else:
                from django.db.models import Q

                qs = qs.filter(
                    Q(organization_ref__acronym__iexact=organization)
                    | Q(organization_ref__organization_code__iexact=organization)
                )
        if params.get("date"):
            qs = qs.filter(date=params["date"])
        if params.get("from"):
            qs = qs.filter(date__gte=params["from"])
        if params.get("to"):
            qs = qs.filter(date__lte=params["to"])
        facility = params.get("facility")
        if facility and facility not in ("undefined", "null", "all", ""):
            try:
                qs = qs.filter(facility_id=int(facility))
            except (TypeError, ValueError):
                pass
        if params.get("requester"):
            qs = qs.filter(requester_id=params["requester"])
        equipment = params.get("equipment")
        if equipment and equipment not in ("undefined", "null", "all", ""):
            try:
                qs = qs.filter(items__equipment_id=int(equipment))
            except (TypeError, ValueError):
                pass
        return qs

    def get_serializer_class(self):
        if self.action == "create":
            return ReservationCreateSerializer
        if self.action == "retrieve":
            return ReservationDetailSerializer
        return ReservationListSerializer

    def create(self, request, *args, **kwargs):
        incoming = {key: request.data.get(key) for key in request.data}
        if isinstance(incoming.get("items"), str):
            try:
                incoming["items"] = json.loads(incoming["items"])
            except (TypeError, ValueError):
                return Response({"items": ["Expected a valid list of reservation resources."]}, status=400)
        # The client (including the offline queue) sends a stable
        # per-submission key. A retried request (lost response, double click,
        # browser retry) returns the reservation created the first time: no
        # second reservation, no second approval email, and no duplicate
        # approval timeline entries.
        request_key = str(incoming.get("client_request_id") or "").strip()
        # An offline-queued submission was captured without a live availability
        # check, so it must never use the administrator auto-approval shortcut.
        offline_queued = str(incoming.get("offline_queued") or "").strip().lower() in (
            "1",
            "true",
            "yes",
            "on",
        )
        if request_key and request.user.is_authenticated:
            existing = Reservation.objects.filter(
                client_request_id=request_key, created_by=request.user
            ).first()
            if existing is not None:
                return Response(
                    ReservationDetailSerializer(
                        existing, context={"request": request}
                    ).data
                )
        serializer = self.get_serializer(data=incoming, context={"request": request})
        try:
            serializer.is_valid(raise_exception=True)
        except ValidationError as exc:
            if exc.get_codes().get("availability"):
                # Surface the structured availability report for conflict UI.
                report = getattr(serializer, "_availability_report", {})
                return Response(
                    {
                        "detail": "Resource conflict detected",
                        "availability": report,
                    },
                    status=status.HTTP_409_CONFLICT,
                )
            raise
        try:
            reservation = serializer.save()
        except IntegrityError:
            # A concurrent retry with the same key won the unique constraint.
            # Reuse that committed reservation instead of surfacing an error.
            if request_key:
                existing = Reservation.objects.filter(
                    client_request_id=request_key, created_by=request.user
                ).first()
                if existing is not None:
                    return Response(
                        ReservationDetailSerializer(
                            existing, context={"request": request}
                        ).data
                    )
            raise
        _record_submission_metadata(request, reservation)
        _apply_booker_lookup(reservation, request)
        is_rebook = reservation.rebooked_from_id is not None
        workflow.record_event(
            reservation,
            ReservationEvent.EventType.CREATED,
            actor=request.user,
            message=(
                "Reservation created by GSU administrator."
                if request.user.is_gso_staff
                else "Reservation submitted for approval."
            ),
        )

        if is_rebook:
            _record_rebook_lineage(request, reservation)

        # An administrator manually encoding an external organization's
        # reservation approves it as part of creation (the documented admin
        # workflow). ``auto_approve`` then schedules the existing external
        # approval-letter generation + email delivery after commit. The
        # approval itself is decided here, never by whether a letter or email
        # later succeeds, so a generation/delivery failure leaves the
        # reservation approved. Everything else — including internal requests
        # and rebooks — starts in the normal pending queue.
        auto_approved = (
            request.user.is_admin
            and not is_rebook
            and not offline_queued
            and reservation.requester_type == Reservation.RequesterType.EXTERNAL
        )
        if auto_approved:
            try:
                workflow.auto_approve(
                    reservation,
                    request.user,
                    message="Automatically approved — external reservation created by an administrator.",
                )
                reservation.refresh_from_db()
            except workflow.AvailabilityConflictError:
                # Keep the admin-created reservation in the normal pending
                # queue when another approval committed during this request.
                auto_approved = False
        if not auto_approved:
            notify_staff(
                Notification.Type.RESERVATION,
                "New reservation request",
                f"{reservation.event_name} on {reservation.date} ({reservation.start_time:%H:%M}–{reservation.end_time:%H:%M}) is awaiting approval.",
                f"/reservations/{reservation.id}",
                event_key=f"reservation:{reservation.pk}:submitted",
            )
            notify(
                reservation.requester,
                Notification.Type.RESERVATION,
                "Reservation submitted",
                "Your reservation request was submitted and is awaiting review.",
                f"/reservations/{reservation.id}",
                event_key=f"reservation:{reservation.pk}:submitted-requester",
            )
        # Booking confirmation email. Scheduled AFTER the creation has been
        # saved and the final status has been decided above, so the message
        # always describes the status that was actually persisted (pending or
        # auto-approved). It is dispatched by the backend via
        # transaction.on_commit, never by the React frontend, and delivery is
        # idempotent + best-effort: a failed send is logged and can never undo
        # or alter this reservation.
        confirmations.schedule_booking_confirmation(reservation)

        return Response(
            ReservationDetailSerializer(
                reservation, context={"request": request}
            ).data,
            status=status.HTTP_201_CREATED,
        )

    @action(detail=False, methods=["get"], permission_classes=[IsGsoStaff, IsAccountApprovedOrReadOnly])
    def users(self, request):
        """Campus-user directory for admin "reserve on behalf of" search.

        Staff-only. Supports ?search= over name/username/email and ?id= for a
        single fetch. Returns a compact profile list.
        """
        from django.contrib.auth import get_user_model

        User = get_user_model()
        qs = User.objects.all().order_by("first_name", "last_name", "username")

        search = (request.query_params.get("search") or "").strip()
        if search:
            qs = qs.filter(
                Q(first_name__icontains=search)
                | Q(last_name__icontains=search)
                | Q(username__icontains=search)
                | Q(email__icontains=search)
            )
        user_id = request.query_params.get("id")
        if user_id:
            qs = qs.filter(pk=user_id)

        qs = qs[:20]
        results = [
            {
                "id": u.id,
                "display_name": u.display_name,
                "username": u.username,
                "email": u.email,
                "organization": u.organization,
                "role": u.role,
            }
            for u in qs
        ]
        return Response({"results": results})

    @action(detail=False, methods=["get"])
    def counts(self, request):
        """Per-status reservation counts for tab badges."""
        expiration.expire_overdue_reservations()
        qs = Reservation.objects.all()
        if not request.user.is_gso_staff:
            qs = qs.filter(requester=request.user)
        statuses = dict(Reservation.Status.choices)
        result = {"ALL": qs.count()}
        for key, _ in statuses.items():
            result[key] = qs.filter(status=key).count()
        return Response(result)

    def update(self, request, *args, **kwargs):
        """Reservations are never edited through the generic write endpoint.

        PUT/PATCH here would run through the list serializer, which was never
        designed for writes — it would even accept a client-supplied status,
        letting the owner approve their own reservation. The only edit path
        is the validated ``resubmit`` action: owner/staff only, PENDING only,
        with the full availability revalidation.
        """
        return Response(
            {
                "detail": (
                    "Reservations cannot be edited with this endpoint. "
                    "Use POST /api/reservations/{id}/resubmit/ instead."
                )
            },
            status=status.HTTP_405_METHOD_NOT_ALLOWED,
        )

    def partial_update(self, request, *args, **kwargs):
        return self.update(request, *args, **kwargs)

    def destroy(self, request, *args, **kwargs):
        reservation = self.get_object()
        if reservation.status == Reservation.Status.EXPIRED:
            return Response(
                {
                    "detail": (
                        "This reservation has expired and must be kept for "
                        "history. It cannot be deleted."
                    )
                },
                status=status.HTTP_400_BAD_REQUEST,
            )
        return super().destroy(request, *args, **kwargs)

    @action(detail=True, methods=["post"], permission_classes=[IsGsoStaff, IsAccountApprovedOrReadOnly])
    def approve(self, request, pk=None):
        reservation = self.get_object()
        # Payment never blocks approval, but an outstanding balance must be
        # explicitly acknowledged. This makes the confirmation authoritative
        # even for non-UI clients instead of relying on the dialog alone.
        warning = payment_service.approval_warning(reservation)
        if warning and request.data.get("acknowledge_payment_warning") is not True:
            return Response(
                {
                    "detail": warning,
                    "code": "PAYMENT_WARNING",
                    "payment": self._payment_payload(reservation),
                },
                status=status.HTTP_409_CONFLICT,
            )
        try:
            workflow.approve_reservation(
                reservation, request.user, request.data.get("comment", "")
            )
        except workflow.AvailabilityConflictError as exc:
            return Response(
                {
                    "detail": str(exc),
                    "availability": exc.report,
                },
                status=status.HTTP_409_CONFLICT,
            )
        except ValueError as exc:
            return Response({"detail": str(exc)}, status=status.HTTP_400_BAD_REQUEST)
        return Response(
            ReservationDetailSerializer(
                reservation, context={"request": request}
            ).data
        )

    @action(
        detail=True,
        methods=["post"],
        url_path="approval-letter-image",
        permission_classes=[IsAuthenticated, IsAccountApprovedOrReadOnly],
    )
    def upload_approval_letter_image(self, request, pk=None):
        """Upload the optional requester image while a reservation is pending."""
        reservation = self.get_object()
        if not request.user.is_gso_staff and reservation.requester_id != request.user.id:
            return Response({"detail": "You cannot update this reservation."}, status=403)
        if reservation.status != Reservation.Status.PENDING:
            return Response({"detail": "Documents can only be added while a reservation is pending review."}, status=409)
        if not reservation.is_internal:
            return Response(
                {"detail": "External reservations do not use an event approval letter."},
                status=409,
            )
        if reservation.has_approval_letter_document:
            return Response({"detail": "An event approval letter has already been submitted."}, status=409)
        serializer = PublicApprovalLetterUploadSerializer(
            data={"approval_letter_image": request.data.get("approval_letter_image")}
        )
        serializer.is_valid(raise_exception=True)
        previous_name = reservation.approval_letter_image.name if reservation.approval_letter_image else ""
        reservation.approval_letter_image = serializer.validated_data["approval_letter_image"]
        reservation.save(update_fields=["approval_letter_image", "approval_letter_required", "approval_document_status", "updated_at"])
        if previous_name and previous_name != reservation.approval_letter_image.name:
            reservation.approval_letter_image.storage.delete(previous_name)
        notify_staff(
            Notification.Type.RESERVATION,
            "Event approval letter submitted",
            f"The approval letter for {reservation.reservation_id} is ready for review.",
            f"/reservations/{reservation.pk}",
            event_key=f"reservation:{reservation.pk}:approval-letter:{reservation.approval_letter_image.name}",
        )
        return Response(ReservationDetailSerializer(reservation, context={"request": request}).data)

    @action(detail=True, methods=["post"], permission_classes=[IsGsoStaff, IsAccountApprovedOrReadOnly])
    def retry_approval_email(self, request, pk=None):
        """Re-send the approval notification email for an approved reservation.

        Staff-only diagnostic/retry helper. Only ever sends when the
        reservation is APPROVED and the approval email was not already
        delivered successfully. SMTP details are never returned.
        """
        reservation = self.get_object()
        already_sent = (
            reservation.approval_email_status
            == Reservation.ApprovalEmailStatus.SENT
        )
        try:
            status_code = workflow.resend_approval_email(reservation, request.user)
        except ValueError as exc:
            return Response({"detail": str(exc)}, status=status.HTTP_400_BAD_REQUEST)
        if status_code == Reservation.ApprovalEmailStatus.SENT:
            detail = (
                "Approval email already sent."
                if already_sent
                else "Approval email sent."
            )
        else:
            detail = "Approval email not sent."
        return Response(
            {
                "detail": detail,
                "approval_email_status": status_code,
                "approval_email_status_label": reservation.get_approval_email_status_display(),
            }
        )

    @action(detail=True, methods=["post"], permission_classes=[IsGsoStaff, IsAccountApprovedOrReadOnly])
    def retry_confirmation_email(self, request, pk=None):
        """Retry the booking-confirmation email for a saved reservation.

        Staff-only. Idempotent: ``deliver_booking_confirmation`` claims the
        reservation atomically and never sends twice once the email was
        accepted, so a retry can only fill in a missing delivery. The helper
        never raises; a failed send leaves the reservation unchanged.
        """
        reservation = self.get_object()
        if reservation.confirmation_email_sent_at is not None:
            return Response(
                {
                    "detail": "Confirmation email already sent.",
                    "sent": True,
                    "confirmation_email_sent_at": reservation.confirmation_email_sent_at,
                }
            )
        sent = confirmations.deliver_booking_confirmation(reservation.pk)
        reservation.refresh_from_db()
        sent = sent or reservation.confirmation_email_sent_at is not None
        return Response(
            {
                "detail": (
                    "Confirmation email sent."
                    if sent
                    else "Confirmation email could not be sent."
                ),
                "sent": sent,
                "confirmation_email_sent_at": reservation.confirmation_email_sent_at,
            }
        )

    @action(detail=True, methods=["post"], permission_classes=[IsGsoStaff, IsAccountApprovedOrReadOnly])
    def retry_approval_document(self, request, pk=None):
        """Retry external letter generation without changing reservation status."""
        reservation = self.get_object()
        if reservation.requester_type != Reservation.RequesterType.EXTERNAL:
            return Response({"detail": "Approval letters are only generated for external reservations."}, status=400)
        if reservation.status != Reservation.Status.APPROVED:
            return Response({"detail": "Only approved reservations can have an approval letter generated."}, status=409)
        from reservations.services.approval_documents import generate_approval_documents
        try:
            generate_approval_documents(reservation, force=True)
        except Exception:
            reservation.refresh_from_db()
            return Response({
                "detail": "Approval document generation failed.",
                "generated_approval_status": reservation.generated_approval_status,
                "generated_approval_error": reservation.generated_approval_error,
            }, status=500)
        reservation.refresh_from_db()
        # Complete the original workflow if generation had failed before the
        # first email attempt. SENT remains idempotent unless staff explicitly
        # use the resend action below.
        if reservation.approval_email_status != Reservation.ApprovalEmailStatus.SENT:
            workflow.resend_approval_email(reservation, request.user)
            reservation.refresh_from_db()
        return Response(ReservationDetailSerializer(reservation, context={"request": request}).data)

    @action(detail=True, methods=["post"], permission_classes=[IsGsoStaff, IsAccountApprovedOrReadOnly])
    def resend_approval_email(self, request, pk=None):
        """Explicit staff resend; each intentional attempt is recorded."""
        reservation = self.get_object()
        if reservation.requester_type != Reservation.RequesterType.EXTERNAL:
            return Response({"detail": "This email resend action is for external reservations."}, status=400)
        if reservation.status != Reservation.Status.APPROVED:
            return Response({"detail": "Only approved reservations can receive this email."}, status=409)
        from notifications.email_service import resolve_requester_email

        attempt_event = workflow.record_event(
            reservation,
            ReservationEvent.EventType.COMMENT,
            actor=request.user,
            message="External approval email resend requested.",
            recipient_email=resolve_requester_email(reservation, request.user),
        )
        try:
            result = workflow.resend_approval_email(reservation, request.user, force=True)
        except ValueError as exc:
            attempt_event.message = f"External approval email resend could not run: {str(exc)[:160]}"
            attempt_event.save(update_fields=["message"])
            return Response({"detail": str(exc)}, status=409)
        reservation.refresh_from_db()
        attempt_event.message = f"External approval email resend completed; result: {result}."
        attempt_event.save(update_fields=["message"])
        return Response({
            "detail": "Approval email sent." if result == Reservation.ApprovalEmailStatus.SENT else "Approval email delivery failed.",
            "approval_email_status": result,
            "approval_email_status_label": reservation.get_approval_email_status_display(),
            "approval_email_sent_at": reservation.approval_email_sent_at,
            "approval_email_attempts": reservation.approval_email_attempts,
        })

    @action(
        detail=True,
        methods=["get"],
        url_path="approval-document",
        permission_classes=[IsAuthenticated, IsAccountApprovedOrReadOnly],
    )
    def approval_document(self, request, pk=None):
        """Secure PDF download/preview, scoped by reservation ownership or staff role."""
        reservation = self.get_object()
        if (
            reservation.requester_type != Reservation.RequesterType.EXTERNAL
            or reservation.status != Reservation.Status.APPROVED
            or reservation.generated_approval_status != Reservation.GeneratedApprovalStatus.GENERATED
            or not reservation.generated_approval_pdf
        ):
            return Response({"detail": "Approval document is unavailable."}, status=404)
        filename = f"GSU-RESERVE-APPROVAL-{reservation.reservation_id}.pdf"
        response = FileResponse(reservation.generated_approval_pdf.open("rb"), content_type="application/pdf")
        disposition = "inline" if request.query_params.get("preview") == "1" and request.user.is_gso_staff else "attachment"
        response["Content-Disposition"] = f'{disposition}; filename="{filename}"'
        response["X-Content-Type-Options"] = "nosniff"
        response["Cache-Control"] = "private, no-store"
        return response

    @action(
        detail=True,
        methods=["get"],
        url_path="approval-document-docx",
        permission_classes=[IsAuthenticated, IsAccountApprovedOrReadOnly],
    )
    def approval_document_docx(self, request, pk=None):
        reservation = self.get_object()
        if not request.user.is_gso_staff:
            return Response({"detail": "Only GSU staff can download the DOCX source."}, status=403)
        if (
            reservation.requester_type != Reservation.RequesterType.EXTERNAL
            or reservation.status != Reservation.Status.APPROVED
            or reservation.generated_approval_status != Reservation.GeneratedApprovalStatus.GENERATED
            or not reservation.generated_approval_docx
        ):
            return Response({"detail": "Approval document is unavailable."}, status=404)
        filename = f"GSU-RESERVE-APPROVAL-{reservation.reservation_id}.docx"
        response = FileResponse(
            reservation.generated_approval_docx.open("rb"),
            content_type="application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        )
        response["Content-Disposition"] = f'attachment; filename="{filename}"'
        response["X-Content-Type-Options"] = "nosniff"
        response["Cache-Control"] = "private, no-store"
        return response

    @action(
        detail=True,
        methods=["get"],
        url_path="routing-letter",
        permission_classes=[IsAuthenticated, IsAccountApprovedOrReadOnly],
    )
    def routing_letter(self, request, pk=None):
        """Preview/download of an equipment routing letter.

        ``?kind=gso`` returns GSU's request to use the sound system and
        ``?kind=cas`` returns the request to use the LED wall. GSU staff may
        open both: generation is automatic, and a missing or outdated copy is
        produced here from the current reservation and equipment data.

        The reservation's own requester may open only the CAS letter, and only
        the copy already generated and emailed at approval. The reservation
        queryset limits non-staff accounts to their own reservations, so one
        organization can never read another organization's letter. Reading or
        printing never changes the reservation status, creates duplicate
        documents, or sends CAS email again.
        """
        reservation = self.get_object()
        if (
            reservation.requester_type == Reservation.RequesterType.EXTERNAL
            or reservation.status != Reservation.Status.APPROVED
        ):
            return Response({"detail": "Routing letter is unavailable."}, status=404)
        from reservations.services.routing_letters import (
            CAS,
            GSU,
            LETTER_KINDS,
            RoutingLetterUnavailable,
            ensure_routing_letters,
        )

        kind = (request.query_params.get("kind") or GSU).strip().lower()
        if kind not in LETTER_KINDS:
            return Response(
                {"detail": "Routing letter kind must be 'gso' or 'cas'."},
                status=status.HTTP_400_BAD_REQUEST,
            )
        if request.user.is_gso_staff:
            try:
                ensure_routing_letters(reservation)
            except RoutingLetterUnavailable as exc:
                return Response({"detail": str(exc)}, status=404)
            except Exception:
                logger.exception(
                    "Routing letter could not be prepared for %s.",
                    reservation.reservation_id,
                )
                return Response(
                    {"detail": "Routing letter generation failed. Please try again."},
                    status=status.HTTP_503_SERVICE_UNAVAILABLE,
                )
        elif (
            kind != CAS
            or not reservation.generated_cas_routing_letter_pdf
            or not reservation.generated_cas_routing_letter_at
        ):
            # Requesters only see what was genuinely generated and emailed;
            # this path never creates a document or sends a message.
            return Response({"detail": "Routing letter is unavailable."}, status=404)
        field_name = (
            "generated_gso_routing_letter_pdf"
            if kind == GSU
            else "generated_cas_routing_letter_pdf"
        )
        pdf = getattr(reservation, field_name)
        if not pdf:
            return Response({"detail": "Routing letter is unavailable."}, status=404)
        filename = (
            "GSU-RESERVE-{}-ROUTING-{}.pdf".format(
                "GSU" if kind == GSU else kind.upper(), reservation.reservation_id
            )
        )
        response = FileResponse(pdf.open("rb"), content_type="application/pdf")
        disposition = "inline" if request.query_params.get("preview") == "1" else "attachment"
        response["Content-Disposition"] = f'{disposition}; filename="{filename}"'
        response["X-Content-Type-Options"] = "nosniff"
        response["Cache-Control"] = "private, no-store"
        return response

    @action(
        detail=True,
        methods=["get", "post", "patch"],
        url_path="payments",
        permission_classes=[IsGsoStaff, IsAccountApprovedOrReadOnly],
    )
    def payments(self, request, pk=None):
        """Administrative payment tracking for an external reservation.

        GET returns the derived payment position. POST/PATCH saves the payment
        type and amount received; the required amount is calculated by the
        backend from the reservation total. Internal/campus reservations are
        rejected outright: this feature never introduces a payment obligation
        for them.
        """
        reservation = self.get_object()
        if reservation.requester_type != Reservation.RequesterType.EXTERNAL:
            return Response(
                {
                    "detail": (
                        "Payment management applies only to external "
                        "organization reservations. Internal reservations "
                        "require no payment."
                    )
                },
                status=status.HTTP_400_BAD_REQUEST,
            )

        if request.method == "GET":
            return Response({"payment": self._payment_payload(reservation)})

        serializer = ReservationPaymentUpdateSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        try:
            payment_service.update_payment(
                reservation, request.user, **serializer.validated_data
            )
        except payment_service.PaymentError as exc:
            return Response(
                {"detail": str(exc)}, status=status.HTTP_400_BAD_REQUEST
            )

        reservation.refresh_from_db()
        return Response(
            {
                "detail": "Payment information saved.",
                "payment": self._payment_payload(reservation),
            }
        )

    def _payment_payload(self, reservation):
        summary = payment_service.payment_summary(reservation)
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
            "approval_warning": payment_service.approval_warning(reservation),
        }

    @action(detail=True, methods=["post"], permission_classes=[IsGsoStaff, IsAccountApprovedOrReadOnly])
    def reject(self, request, pk=None):
        reservation = self.get_object()
        try:
            workflow.reject_reservation(
                reservation, request.user, request.data.get("reason", "")
            )
        except ValueError as exc:
            return Response({"detail": str(exc)}, status=status.HTTP_400_BAD_REQUEST)
        return Response(
            ReservationDetailSerializer(
                reservation, context={"request": request}
            ).data
        )

    def _reschedule_request_for(self, reservation, request):
        request_id = request.data.get("request_id")
        if not request_id:
            return None
        return reservation.reschedule_requests.filter(pk=request_id).first()

    def _reschedule_response(self, reservation, request):
        reservation.refresh_from_db()
        return Response(
            ReservationDetailSerializer(
                reservation, context={"request": request}
            ).data
        )

    @action(
        detail=True,
        methods=["post"],
        url_path="approve-reschedule",
        permission_classes=[IsGsoStaff, IsAccountApprovedOrReadOnly],
    )
    def approve_reschedule(self, request, pk=None):
        """Approve a pending request and apply its schedule in place."""
        reservation = self.get_object()
        request_row = self._reschedule_request_for(reservation, request)
        if request_row is None:
            return Response(
                {"detail": "Reschedule request not found."}, status=404
            )
        try:
            reschedule_service.approve(
                request_row, request.user, request.data.get("comment", "")
            )
        except reschedule_service.RescheduleUnavailable as exc:
            return Response(
                {"detail": str(exc), "availability": exc.report},
                status=status.HTTP_409_CONFLICT,
            )
        except ValueError as exc:
            return Response({"detail": str(exc)}, status=400)
        return self._reschedule_response(reservation, request)

    @action(
        detail=True,
        methods=["post"],
        url_path="reject-reschedule",
        permission_classes=[IsGsoStaff, IsAccountApprovedOrReadOnly],
    )
    def reject_reschedule(self, request, pk=None):
        reservation = self.get_object()
        request_row = self._reschedule_request_for(reservation, request)
        if request_row is None:
            return Response(
                {"detail": "Reschedule request not found."}, status=404
            )
        try:
            reschedule_service.reject(
                request_row, request.user, request.data.get("reason", "")
            )
        except ValueError as exc:
            return Response({"detail": str(exc)}, status=400)
        return self._reschedule_response(reservation, request)

    @action(
        detail=True,
        methods=["post"],
        url_path="request-reschedule-info",
        permission_classes=[IsGsoStaff, IsAccountApprovedOrReadOnly],
    )
    def request_reschedule_info(self, request, pk=None):
        reservation = self.get_object()
        request_row = self._reschedule_request_for(reservation, request)
        if request_row is None:
            return Response(
                {"detail": "Reschedule request not found."}, status=404
            )
        try:
            reschedule_service.request_more_information(
                request_row, request.user, request.data.get("message", "")
            )
        except ValueError as exc:
            return Response({"detail": str(exc)}, status=400)
        return self._reschedule_response(reservation, request)

    @action(detail=True, methods=["post"], permission_classes=[IsGsoStaff, IsAccountApprovedOrReadOnly])
    def request_changes(self, request, pk=None):
        """Record a revision request and email it to the requester.

        The status is left to the existing workflow (never approved/rejected
        here). The response carries the updated reservation plus the email
        delivery result so the administrator gets immediate feedback; the
        request itself is recorded even when delivery fails.
        """
        reservation = self.get_object()
        message = (request.data.get("message") or "").strip()
        subject = (request.data.get("subject") or "").strip()
        if not message:
            return Response(
                {"detail": "A revision request message is required."},
                status=status.HTTP_400_BAD_REQUEST,
            )
        if len(message) > 5000:
            return Response(
                {"detail": "The revision request message is too long (5000 characters maximum)."},
                status=status.HTTP_400_BAD_REQUEST,
            )
        if len(subject) > 200:
            return Response(
                {"detail": "The email subject is too long (200 characters maximum)."},
                status=status.HTTP_400_BAD_REQUEST,
            )
        if "\n" in subject or "\r" in subject:
            return Response(
                {"detail": "The email subject cannot contain line breaks."},
                status=status.HTTP_400_BAD_REQUEST,
            )
        try:
            email_sent, email_error = workflow.request_changes(
                reservation, request.user, message, subject=subject
            )
        except ValueError as exc:
            return Response({"detail": str(exc)}, status=status.HTTP_400_BAD_REQUEST)

        data = ReservationDetailSerializer(
            reservation, context={"request": request}
        ).data
        recipient = data.get("requester_email", "")
        if email_sent:
            detail = f"Revision request email sent to {recipient}."
        elif email_error == "no_email":
            detail = (
                "Revision request recorded, but this reservation has no "
                "email address on file."
            )
        elif email_error == "configuration":
            detail = (
                "Revision request recorded, but email is not configured on the "
                "server. Please contact the GSU Office."
            )
        else:
            detail = (
                "Revision request recorded, but the email could not be sent. "
                "Please try again."
            )
        data["revision_email_sent"] = email_sent
        data["revision_email_detail"] = detail
        return Response(data)

    @action(
        detail=True,
        methods=["post"],
        url_path="request-edit-otp",
        throttle_classes=[ReservationEditOTPThrottle],
    )
    def request_edit_otp(self, request, pk=None):
        """Validate and hold an owner's proposed edit until email verification.

        Only PENDING reservations are editable. APPROVED/ACTIVE reservations
        remain locked so their approval cannot be silently invalidated; every
        terminal status is locked by the same policy.
        """
        reservation = self.get_object()
        if reservation.requester_id != request.user.id:
            return Response(
                {"detail": "You can only edit your own reservation."},
                status=status.HTTP_403_FORBIDDEN,
            )
        if reservation.status != Reservation.Status.PENDING:
            return Response(
                {"detail": "Only reservations awaiting review can be edited."},
                status=status.HTTP_400_BAD_REQUEST,
            )
        serializer = ReservationResubmitSerializer(
            reservation, data=request.data, context={"request": request}
        )
        try:
            serializer.is_valid(raise_exception=True)
        except ValidationError as exc:
            if exc.get_codes().get("availability"):
                return Response(
                    {
                        "detail": "Resource conflict detected",
                        "availability": getattr(serializer, "_availability_report", {}),
                    },
                    status=status.HTTP_409_CONFLICT,
                )
            raise

        now = timezone.now()
        otp = generate_otp()
        session_token = generate_session_token()
        with transaction.atomic():
            reservation = Reservation.objects.select_for_update(of=("self",)).select_related(
                "requester", "facility"
            ).get(pk=reservation.pk)
            if reservation.requester_id != request.user.id or reservation.status != Reservation.Status.PENDING:
                return Response(
                    {"detail": "Only your own reservation awaiting review can be edited."},
                    status=status.HTTP_400_BAD_REQUEST,
                )
            recipient_email = _reservation_email(reservation)
            if not recipient_email:
                return Response(
                    {"detail": "There is no email address associated with this reservation."},
                    status=status.HTTP_400_BAD_REQUEST,
                )
            ReservationEditVerification.objects.filter(
                reservation=reservation,
                requester=request.user,
                consumed_at__isnull=True,
            ).update(consumed_at=now)
            verification = ReservationEditVerification.objects.create(
                reservation=reservation,
                requester=request.user,
                encrypted_payload=encrypt_payload(_pending_edit_payload(serializer)),
                otp_hash=hash_otp(otp),
                session_token_hash=hash_session_token(session_token),
                expires_at=now + datetime.timedelta(minutes=5),
                resend_available_at=now + datetime.timedelta(seconds=60),
            )

        from notifications.email_service import send_reservation_edit_otp

        if not send_reservation_edit_otp(reservation, recipient_email, otp):
            verification.delete()
            return Response(
                {"detail": "The verification email could not be sent. Please try again."},
                status=status.HTTP_503_SERVICE_UNAVAILABLE,
            )
        return Response(
            {
                "verification_session": session_token,
                "expires_at": verification.expires_at,
                "resend_available_at": verification.resend_available_at,
                "email_hint": _masked_email(recipient_email),
            },
            status=status.HTTP_202_ACCEPTED,
        )

    @action(
        detail=True,
        methods=["post"],
        url_path="resend-edit-otp",
        throttle_classes=[ReservationEditOTPThrottle],
    )
    def resend_edit_otp(self, request, pk=None):
        reservation = self.get_object()
        session_token = str(request.data.get("verification_session", ""))
        token_hash = hash_session_token(session_token) if session_token else ""
        now = timezone.now()
        with transaction.atomic():
            verification = ReservationEditVerification.objects.select_for_update().filter(
                reservation=reservation,
                requester=request.user,
                session_token_hash=token_hash,
                consumed_at__isnull=True,
            ).first()
            if verification is None:
                return Response({"detail": "This verification session is no longer valid."}, status=400)
            if reservation.requester_id != request.user.id or reservation.status != Reservation.Status.PENDING:
                verification.consumed_at = now
                verification.save(update_fields=["consumed_at", "updated_at"])
                return Response({"detail": "This reservation can no longer be edited."}, status=400)
            if now < verification.resend_available_at:
                return Response(
                    {
                        "detail": "Please wait before requesting another code.",
                        "resend_available_at": verification.resend_available_at,
                    },
                    status=status.HTTP_429_TOO_MANY_REQUESTS,
                )

            recipient_email = _reservation_email(reservation)
            if not recipient_email:
                verification.consumed_at = now
                verification.save(update_fields=["consumed_at", "updated_at"])
                return Response({"detail": "There is no email address associated with this reservation."}, status=400)
            otp = generate_otp()
            verification.otp_hash = hash_otp(otp)
            verification.attempts = 0
            verification.expires_at = now + datetime.timedelta(minutes=5)
            verification.resend_available_at = now + datetime.timedelta(seconds=60)
            verification.save(
                update_fields=["otp_hash", "attempts", "expires_at", "resend_available_at", "updated_at"]
            )

        from notifications.email_service import send_reservation_edit_otp

        if not send_reservation_edit_otp(reservation, recipient_email, otp):
            verification.consumed_at = timezone.now()
            verification.save(update_fields=["consumed_at", "updated_at"])
            return Response(
                {"detail": "The verification email could not be sent. Please restart the edit."},
                status=status.HTTP_503_SERVICE_UNAVAILABLE,
            )
        return Response(
            {
                "expires_at": verification.expires_at,
                "resend_available_at": verification.resend_available_at,
            },
            status=status.HTTP_202_ACCEPTED,
        )

    @action(
        detail=True,
        methods=["post"],
        url_path="verify-edit-otp",
        throttle_classes=[ReservationEditOTPThrottle],
    )
    def verify_edit_otp(self, request, pk=None):
        reservation = self.get_object()
        session_token = str(request.data.get("verification_session", ""))
        otp = str(request.data.get("otp", ""))
        if len(otp) != 6 or not otp.isdigit():
            return Response({"detail": "Enter the six-digit verification code."}, status=400)
        token_hash = hash_session_token(session_token) if session_token else ""
        now = timezone.now()
        with transaction.atomic():
            reservation = Reservation.objects.select_for_update(of=("self",)).select_related(
                "requester", "facility"
            ).get(pk=reservation.pk)
            verification = ReservationEditVerification.objects.select_for_update().filter(
                reservation=reservation,
                requester=request.user,
                session_token_hash=token_hash,
                consumed_at__isnull=True,
            ).first()
            if verification is None:
                return Response({"detail": "This verification session is no longer valid."}, status=400)
            if reservation.requester_id != request.user.id or reservation.status != Reservation.Status.PENDING:
                verification.delete()
                return Response({"detail": "This reservation can no longer be edited."}, status=400)
            if now >= verification.expires_at:
                return Response({"detail": "This verification code has expired. Request a new code."}, status=400)
            if verification.attempts >= 5:
                return Response({"detail": "Too many incorrect codes. Request a new code."}, status=400)
            if not verify_otp(otp, verification.otp_hash):
                verification.attempts += 1
                attempts_left = max(0, 5 - verification.attempts)
                if attempts_left == 0:
                    verification.save(update_fields=["attempts", "updated_at"])
                    message = "Too many incorrect codes. Request a new code."
                else:
                    verification.save(update_fields=["attempts", "updated_at"])
                    message = f"Incorrect code. {attempts_left} attempts remaining."
                return Response({"detail": message}, status=400)

            verification.consumed_at = now
            verification.save(update_fields=["consumed_at", "updated_at"])
            try:
                payload = decrypt_payload(verification.encrypted_payload)
                serializer = ReservationResubmitSerializer(
                    reservation, data=payload, context={"request": request}
                )
                serializer.is_valid(raise_exception=True)
            except ValueError as exc:
                verification.delete()
                return Response({"detail": str(exc)}, status=400)
            except ValidationError as exc:
                verification.delete()
                if exc.get_codes().get("availability"):
                    return Response(
                        {
                            "detail": "Availability changed while you were verifying. Review the schedule and try again.",
                            "availability": getattr(serializer, "_availability_report", {}),
                        },
                        status=status.HTTP_409_CONFLICT,
                    )
                return Response(exc.detail, status=status.HTTP_400_BAD_REQUEST)

            reservation = serializer.save()
            workflow.resubmit_reservation(reservation, request.user)
            verification.delete()

            email = _reservation_email(reservation)
            from notifications.email_service import send_reservation_modified

            if email:
                transaction.on_commit(
                    lambda current=reservation, recipient=email: send_reservation_modified(
                        current, recipient
                    ),
                    robust=True,
                )
            if reservation.requester_id:
                notify(
                    reservation.requester,
                    Notification.Type.RESERVATION,
                    "Reservation updated",
                    f"{reservation.reservation_id} was updated and returned to the GSU review queue.",
                    f"/reservations/{reservation.pk}",
                    event_key=f"reservation:{reservation.pk}:verified-edit:{verification.pk}",
                )

        return Response(
            ReservationDetailSerializer(reservation, context={"request": request}).data
        )

    @action(detail=True, methods=["post"])
    def resubmit(self, request, pk=None):
        """Revise and resubmit a reservation that is awaiting review.

        Staff may use this internal action for a PENDING reservation. A
        requester must use the email-verified edit actions above. Status
        policy: only a PENDING reservation —
        the state an administrator's "request changes" leaves it in — can be
        resubmitted; approved, active, completed, cancelled, rejected, and
        expired reservations are refused. The payload is revalidated exactly
        like a fresh submission (HTTP 409 with the structured report on an
        availability conflict), and the resubmission itself never changes the
        status: it stays in the review queue with an UPDATED timeline entry.

        The status re-check, the write, and the timeline entry run in one
        transaction under a row lock, so an administrator approving (or
        rejecting) the reservation at the same instant cannot race the
        requester's revision: exactly one of the two wins.
        """
        with transaction.atomic():
            reservation = Reservation.objects.select_for_update().get(
                pk=self.get_object().pk
            )
            if not request.user.is_gso_staff:
                return Response(
                    {"detail": "Only authorized GSU staff can use direct reservation editing."},
                    status=status.HTTP_403_FORBIDDEN,
                )
            if reservation.status != Reservation.Status.PENDING:
                return Response(
                    {
                        "detail": (
                            "Only a reservation that is awaiting review can be "
                            "edited and resubmitted."
                        )
                    },
                    status=status.HTTP_400_BAD_REQUEST,
                )
            serializer = ReservationResubmitSerializer(
                reservation, data=request.data, context={"request": request}
            )
            try:
                serializer.is_valid(raise_exception=True)
            except ValidationError as exc:
                if exc.get_codes().get("availability"):
                    # Surface the structured availability report for conflict UI.
                    report = getattr(serializer, "_availability_report", {})
                    return Response(
                        {
                            "detail": "Resource conflict detected",
                            "availability": report,
                        },
                        status=status.HTTP_409_CONFLICT,
                    )
                raise
            reservation = serializer.save()
            try:
                workflow.resubmit_reservation(reservation, request.user)
            except ValueError as exc:
                return Response(
                    {"detail": str(exc)}, status=status.HTTP_400_BAD_REQUEST
                )
        return Response(
            ReservationDetailSerializer(
                reservation, context={"request": request}
            ).data
        )

    @action(detail=True, methods=["post"])
    def cancel(self, request, pk=None):
        reservation = self.get_object()
        is_owner = reservation.requester_id == request.user.id
        if not (is_owner or request.user.is_gso_staff):
            return Response(
                {"detail": "You do not have permission to cancel this reservation."},
                status=status.HTTP_403_FORBIDDEN,
            )
        try:
            workflow.cancel_reservation(
                reservation, request.user, request.data.get("reason", "")
            )
        except workflow.CancellationWindowError as exc:
            return Response(
                {"detail": str(exc), "code": "cancellation_window"},
                status=status.HTTP_403_FORBIDDEN,
            )
        except ValueError as exc:
            return Response({"detail": str(exc)}, status=status.HTTP_400_BAD_REQUEST)
        return Response(
            ReservationDetailSerializer(
                reservation, context={"request": request}
            ).data
        )

    @action(
        detail=True,
        methods=["post"],
        permission_classes=[IsAuthenticated, IsAccountApprovedOrReadOnly],
    )
    def check_in(self, request, pk=None):
        """Check a reservation in.

        Authorization: the reservation owner or GSU staff.

        Time policy: check-in opens 3 hours before the event start. Anyone
        may check in once the window is open. Before it opens, only an
        administrator who explicitly confirms the override (``override: true``
        in the request body) may check in — the backend verifies the role, so
        a regular user cannot bypass the window by sending the flag. The
        override is recorded on the reservation. Check-in is refused once the
        reservation's calendar date has passed (from the next day onward the
        reservation enters its reminder window), and for cancelled,
        rejected, completed, or expired reservations.
        """
        reservation = self.get_object()
        is_owner = reservation.requester_id == request.user.id
        if not (is_owner or request.user.is_gso_staff):
            return Response(
                {"detail": "You do not have permission to check in this reservation."},
                status=status.HTTP_403_FORBIDDEN,
            )
        override = bool(request.data.get("override"))
        try:
            workflow.check_in_reservation(reservation, request.user, override=override)
        except workflow.CheckInNotOpenError as exc:
            return Response(
                {
                    "detail": "Check-in is not available yet. It opens 3 hours before the event start.",
                    "code": "check_in_not_open",
                    "check_in_open_time": exc.check_in_open_time.isoformat(),
                    "requires_override": request.user.is_admin,
                },
                status=status.HTTP_403_FORBIDDEN,
            )
        except ValueError as exc:
            return Response({"detail": str(exc)}, status=status.HTTP_400_BAD_REQUEST)
        return Response(
            ReservationDetailSerializer(
                reservation, context={"request": request}
            ).data
        )

    @action(detail=True, methods=["post"], permission_classes=[IsGsoStaff, IsAccountApprovedOrReadOnly])
    def check_out(self, request, pk=None):
        reservation = self.get_object()
        try:
            workflow.check_out_reservation(reservation, request.user, request.data)
        except ValueError as exc:
            return Response({"detail": str(exc)}, status=status.HTTP_400_BAD_REQUEST)
        return Response(
            ReservationDetailSerializer(
                reservation, context={"request": request}
            ).data
        )


@api_view(["GET"])
@permission_classes([IsGsoStaff])
def reservation_by_checkin_code(request, code):
    """Staff scanning interface: resolve a reservation from its QR code."""
    expiration.expire_overdue_reservations()
    reservation = (
        Reservation.objects.select_related("facility", "requester")
        .prefetch_related("items__equipment__category", "events")
        .filter(checkin_code=code)
        .first()
    )
    if not reservation:
        return Response(
            {"detail": "No reservation found for this code."},
            status=status.HTTP_404_NOT_FOUND,
        )
    return Response(
        ReservationDetailSerializer(reservation, context={"request": request}).data
    )


@api_view(["POST"])
@permission_classes([IsAuthenticated])
def availability_check(request):
    """Conflict analysis + alternative schedules for a proposed window."""
    data = request.data
    # Optional: a reservation to exclude from the conflict analysis. Used when
    # the OWNER edits a reservation that is awaiting review — its own current
    # slot moves with the reservation, so it must not count against itself.
    # Honoured only for the owner or staff, and never trusted at submit time:
    # the resubmit endpoint re-checks availability excluding only itself.
    exclude_id = data.get("exclude_id")
    if exclude_id:
        try:
            exclude_id = int(exclude_id)
        except (TypeError, ValueError):
            return Response(
                {"detail": "Invalid exclude_id."},
                status=status.HTTP_400_BAD_REQUEST,
            )
        target = Reservation.objects.filter(pk=exclude_id).first()
        if target is None:
            return Response(
                {"detail": "The reservation to exclude was not found."},
                status=status.HTTP_404_NOT_FOUND,
            )
        if not (
            target.requester_id == request.user.id or request.user.is_gso_staff
        ):
            return Response(
                {
                    "detail": (
                        "You can only exclude your own reservation from the "
                        "availability check."
                    )
                },
                status=status.HTTP_403_FORBIDDEN,
            )
    try:
        report = check_availability(
            data["facility_id"],
            datetime.date.fromisoformat(data["date"]),
            datetime.time.fromisoformat(data["start_time"]),
            datetime.time.fromisoformat(data["end_time"]),
            data.get("items", []),
            exclude_id=exclude_id or None,
        )
    except (KeyError, ValueError) as exc:
        return Response(
            {"detail": f"Invalid request: {exc}"},
            status=status.HTTP_400_BAD_REQUEST,
        )
    except Facility.DoesNotExist:
        return Response(
            {"detail": "Facility not found."}, status=status.HTTP_404_NOT_FOUND
        )

    requester_type = _trusted_requester_type(request, data.get("requester_type"))
    facility = Facility.objects.filter(pk=data["facility_id"]).first()

    def _quote(target_date, start, end):
        quote = quote_fees(
            requester_type,
            facility=facility,
            items=data.get("items", []),
            start_time=start,
            end_time=end,
            target_date=target_date,
        )
        return quote_to_dict(quote)

    # Current estimate for the requested window...
    report["pricing"] = _quote(
        datetime.date.fromisoformat(data["date"]),
        datetime.time.fromisoformat(data["start_time"]),
        datetime.time.fromisoformat(data["end_time"]),
    )

    alternatives = find_alternatives(
        data["facility_id"],
        datetime.date.fromisoformat(data["date"]),
        datetime.time.fromisoformat(data["start_time"]),
        datetime.time.fromisoformat(data["end_time"]),
        data.get("items", []),
        exclude_id=exclude_id or None,
    )
    # ...and a fresh estimate for every proposed alternative, so a rescheduled
    # slot never displays a stale total.
    for slot in alternatives:
        slot["pricing"] = _quote(
            datetime.date.fromisoformat(slot["date"]),
            datetime.time.fromisoformat(slot["start_time"]),
            datetime.time.fromisoformat(slot["end_time"]),
        )
    report["alternatives"] = alternatives
    return Response(report)


@api_view(["POST"])
@permission_classes([IsAuthenticated])
def resources_recommendation(request):
    """Smart resource recommendations for an event profile.

    Consumes the event details (type, purpose, participants, facility) plus
    the proposed schedule so every suggestion is capped by what is actually
    available during the window.
    """
    data = request.data
    event_type = data.get("event_type", Reservation.EventType.OTHER)
    try:
        participants = int(data.get("expected_participants", 0) or 0)
        target_date = (
            datetime.date.fromisoformat(data["date"]) if data.get("date") else None
        )
        start_time = (
            datetime.time.fromisoformat(data["start_time"]) if data.get("start_time") else None
        )
        end_time = (
            datetime.time.fromisoformat(data["end_time"]) if data.get("end_time") else None
        )
    except (TypeError, ValueError) as exc:
        return Response(
            {"detail": f"Invalid request: {exc}"},
            status=status.HTTP_400_BAD_REQUEST,
        )

    # Resources are chosen from the event profile first; the applicable
    # external-organization cost is calculated afterwards from the trusted
    # requester context, never from price.
    result = recommend_resources_with_pricing(
        event_type,
        participants,
        facility_id=data.get("facility_id"),
        event_name=data.get("event_name", ""),
        purpose=data.get("purpose", ""),
        special_requirements=data.get("special_requirements", ""),
        target_date=target_date,
        start_time=start_time,
        end_time=end_time,
        requester_type=_trusted_requester_type(request, data.get("requester_type")),
    )
    return Response(result)


@api_view(["GET"])
@permission_classes([IsAuthenticated])
def pricing_rates(request):
    """Active external-organization rates.

    Served from the database so the frontend can display amounts (and label
    quantities) without hardcoding any price in React. Staff-only edits in
    Django admin flow straight through.
    """
    return Response({"currency": "PHP", "rates": rates_payload()})


@api_view(["GET"])
@permission_classes([IsAuthenticated])
def calendar_events(request):
    """Reservation events for calendar views within [start, end]."""
    expiration.expire_overdue_reservations()
    start = request.query_params.get("start")
    end = request.query_params.get("end")
    if not start or not end:
        return Response(
            {"detail": "start and end dates are required."},
            status=status.HTTP_400_BAD_REQUEST,
        )
    qs = Reservation.objects.filter(
        date__gte=start,
        date__lte=end,
    ).select_related("facility", "requester")
    if not request.user.is_gso_staff:
        qs = qs.filter(requester=request.user)
    facility = request.query_params.get("facility")
    if facility and facility not in ("undefined", "null", "all", ""):
        try:
            qs = qs.filter(facility_id=int(facility))
        except (TypeError, ValueError):
            return Response(
                {"detail": "Invalid facility filter."},
                status=status.HTTP_400_BAD_REQUEST,
            )
    if request.query_params.get("status"):
        qs = qs.filter(status=request.query_params["status"])
    equipment = request.query_params.get("equipment")
    if equipment and equipment not in ("undefined", "null", "all", ""):
        try:
            qs = qs.filter(items__equipment_id=int(equipment))
        except (TypeError, ValueError):
            return Response(
                {"detail": "Invalid equipment filter."},
                status=status.HTTP_400_BAD_REQUEST,
            )

    is_staff = request.user.is_gso_staff
    events = []
    for r in qs:
        event = {
            "id": r.id,
            "reservation_id": r.reservation_id,
            "title": r.event_name,
            "start": f"{r.date}T{r.start_time}",
            "end": f"{r.date}T{r.end_time}",
            "facility_id": r.facility_id,
            "facility": r.facility.name,
            "status": r.status,
            "requester": r.requester_display_name,
            "is_sas_staff": is_staff,
        }
        if is_staff and r.requester_type:
            event["requester_type"] = r.requester_type
            event["organization"] = r.organization or ""
            event["contact_person"] = r.contact_person or ""
            event["contact_email"] = r.contact_email or ""
        if is_staff and r.created_by:
            event["created_by"] = r.created_by.display_name
        events.append(event)
    return Response(events)


@api_view(["GET"])
@permission_classes([AllowAny])
@throttle_classes([PublicReservationThrottle])
def public_booked_dates(request):
    """Minimal facility schedule data used by the reservation date picker.

    Live reservations, including pending requests, are returned for Booked
    Dates visibility. Availability calculations separately filter to approved
    reservations. The response excludes requester identity, contact details,
    reservation references, notes, and all other private reservation data —
    only the event name, schedule, workflow status, and requested resource
    names are exposed, so other requesters can see a facility or resource has
    already been requested.
    """
    expiration.expire_overdue_reservations()
    params = request.query_params
    try:
        facility_id = int(params.get("facility_id", ""))
        start = datetime.date.fromisoformat(params.get("start", ""))
        end = datetime.date.fromisoformat(params.get("end", ""))
    except (TypeError, ValueError):
        return Response(
            {"detail": "A valid facility_id, start, and end are required."},
            status=status.HTTP_400_BAD_REQUEST,
        )
    if end < start or (end - start).days > 30:
        return Response(
            {"detail": "The date range must be within one calendar month."},
            status=status.HTTP_400_BAD_REQUEST,
        )
    if not Facility.objects.filter(pk=facility_id, is_active=True).exists():
        return Response({"detail": "Facility not found."}, status=status.HTTP_404_NOT_FOUND)

    exclude_id = params.get("exclude_id")
    if exclude_id:
        try:
            exclude_id = int(exclude_id)
        except (TypeError, ValueError):
            return Response({"detail": "Invalid exclude_id."}, status=status.HTTP_400_BAD_REQUEST)
        target = Reservation.objects.filter(pk=exclude_id).first()
        user = request.user
        if target is None:
            return Response({"detail": "Reservation not found."}, status=status.HTTP_404_NOT_FOUND)
        if not (user.is_authenticated and (target.requester_id == user.id or user.is_gso_staff)):
            return Response({"detail": "You cannot exclude this reservation."}, status=status.HTTP_403_FORBIDDEN)

    # The Booked Dates View intentionally includes pending reservations for
    # visibility. Availability consumers use AVAILABILITY_BLOCKING_STATUSES.
    reservations = Reservation.objects.filter(
        facility_id=facility_id,
        date__gte=start,
        date__lte=end,
        status__in=Reservation.ACTIVE_STATUSES,
    ).select_related("facility").prefetch_related("items__equipment").order_by("date", "start_time", "event_name")
    if exclude_id:
        reservations = reservations.exclude(pk=exclude_id)

    def requested_resources(reservation):
        """Deduplicated names of the resources this reservation requests."""
        return sorted({item.equipment.name for item in reservation.items.all()})

    return Response([
        {
            "event_name": reservation.event_name,
            "facility_name": reservation.facility.name,
            "date": reservation.date,
            "start_time": reservation.start_time,
            "end_time": reservation.end_time,
            "status": reservation.status,
            "status_label": reservation.get_status_display(),
            "resources": requested_resources(reservation),
        }
        for reservation in reservations
    ])



@api_view(["POST"])
@authentication_classes([])
@permission_classes([AllowAny])
@throttle_classes([PublicReservationThrottle])
def public_package_availability(request):
    """Check availability of equipment packages (e.g., Sound System Package).
    
    Returns detailed package composition and available quantity for the requested
    time window.
    """
    import datetime
    from equipment.models import EquipmentPackage
    
    data = request.data
    try:
        package_id = int(data.get("package_id", ""))
        facility_id = int(data.get("facility_id", ""))
        target_date = datetime.date.fromisoformat(data["date"]) if data.get("date") else None
        start = datetime.time.fromisoformat(data["start_time"]) if data.get("start_time") else None
        end = datetime.time.fromisoformat(data["end_time"]) if data.get("end_time") else None
    except (TypeError, ValueError, KeyError) as exc:
        return Response({"detail": f"Invalid request: {exc}"}, status=400)
    
    if not Facility.objects.filter(pk=facility_id, is_active=True).exists():
        return Response({"detail": "Facility not found."}, status=404)
    
    if not EquipmentPackage.objects.filter(pk=package_id, is_active=True).exists():
        return Response({"detail": "Package not found."}, status=404)
    
    try:
        availability = package_availability(
            package_id, facility_id, target_date, start, end
        )
    except Exception as exc:
        return Response({"detail": f"Error checking availability: {exc}"}, status=400)
    
    return Response(availability)


@api_view(["POST"])
@authentication_classes([])
@permission_classes([AllowAny])
@throttle_classes([PublicReservationThrottle])
def public_operator_availability(request):
    import datetime
    
    data = request.data
    try:
        facility_id = int(data.get("facility_id", ""))
        target_date = datetime.date.fromisoformat(data["date"]) if data.get("date") else None
        start = datetime.time.fromisoformat(data["start_time"]) if data.get("start_time") else None
        end = datetime.time.fromisoformat(data["end_time"]) if data.get("end_time") else None
    except (TypeError, ValueError, KeyError) as exc:
        return Response({"detail": f"Invalid request: {exc}"}, status=400)
    
    if not Facility.objects.filter(pk=facility_id, is_active=True).exists():
        return Response({"detail": "Facility not found."}, status=404)
    
    try:
        availability = operator_availability(
            facility_id, target_date, start, end
        )
    except Exception as exc:
        return Response({"detail": f"Error checking availability: {exc}"}, status=400)
    
    return Response(availability)
