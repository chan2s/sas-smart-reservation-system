"""Email workflow for administrator-created INTERNAL organization reservations.

Covers:

* the organization's configured email is used as the recipient and stored on
  the reservation;
* an administrator-provided address overrides it for that reservation only
  (the organization record is never changed);
* an organization without a configured email requires an admin-provided
  address before the reservation can be saved;
* an invalid address is refused;
* a failed delivery keeps the saved reservation and can be retried without
  duplicating a successful email;
* external organization behavior is unchanged.
"""

from datetime import time, timedelta
from unittest import mock

from django.contrib.auth import get_user_model
from django.core import mail
from django.test import TestCase
from django.utils import timezone
from rest_framework.test import APIClient

from accounts.models import Organization
from facilities.models import Facility, OperatingHour
from reservations.models import Reservation

User = get_user_model()

RESERVATIONS_URL = "/api/reservations/"
CONFIRMATION_SUBJECT = "GSU RESERVE - Booking Confirmation"


class AdminInternalOrganizationEmailTests(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.admin = User.objects.create_user(
            username="internal-admin",
            password="pass12345",
            role=User.Role.ADMIN,
            email="admin@campus.edu",
        )
        self.facility = Facility.objects.create(
            name="GSU Auditorium",
            facility_type=Facility.FacilityType.AVR,
            capacity=200,
        )
        for day in range(7):
            OperatingHour.objects.create(
                facility=self.facility,
                day_of_week=day,
                open_time=time(6, 0),
                close_time=time(21, 0),
            )
        self.day = timezone.localdate() + timedelta(days=3)
        self.organization = Organization.objects.create(
            organization_name="Test Internal Office",
            organization_type=Organization.OrganizationType.INTERNAL,
            acronym="TESTIO",
            contact_person="Dean",
            contact_email="cas@campus.edu",
            verification_status=Organization.VerificationStatus.APPROVED,
        )

    def _payload(self, **overrides):
        payload = {
            "facility_id": self.facility.id,
            "date": self.day.isoformat(),
            "start_time": "09:00",
            "end_time": "11:00",
            "event_name": "CAS Orientation",
            "event_type": "ORIENTATION",
            "purpose": "Student orientation",
            "expected_participants": 50,
            "items": [],
            "requester_type": "CAMPUS",
            "organization_id": self.organization.id,
            "organization": "Forged name",
            "contact_person": "CAS Contact",
        }
        payload.update(overrides)
        return payload

    def _create(self, **overrides):
        self.client.force_authenticate(self.admin)
        with self.captureOnCommitCallbacks(execute=True):
            return self.client.post(
                RESERVATIONS_URL, self._payload(**overrides), format="json"
            )

    def _confirmations(self):
        return [
            message for message in mail.outbox if message.subject == CONFIRMATION_SUBJECT
        ]

    # 1. Internal organization with a configured email
    def test_configured_organization_email_receives_confirmation(self):
        response = self._create()

        self.assertEqual(response.status_code, 201, response.content)
        reservation = Reservation.objects.get(pk=response.json()["id"])
        self.assertEqual(reservation.status, Reservation.Status.PENDING)
        self.assertEqual(reservation.contact_email, "cas@campus.edu")
        self.assertIsNone(reservation.requester)

        sent = self._confirmations()
        self.assertEqual(len(sent), 1)
        self.assertEqual(sent[0].to, ["cas@campus.edu"])
        self.assertIsNotNone(reservation.confirmation_email_sent_at)
        self.assertEqual(response.json()["requester_email"], "cas@campus.edu")

    # 2. Internal organization without a configured email
    def test_organization_without_email_requires_recipient(self):
        self.organization.contact_email = ""
        self.organization.save(update_fields=["contact_email"])

        response = self._create()

        self.assertEqual(response.status_code, 400, response.content)
        self.assertIn("contact_email", response.json())
        self.assertEqual(Reservation.objects.count(), 0)
        self.assertEqual(mail.outbox, [])

    def test_organization_without_email_uses_admin_provided_address(self):
        self.organization.contact_email = ""
        self.organization.save(update_fields=["contact_email"])

        response = self._create(contact_email="override@campus.edu")

        self.assertEqual(response.status_code, 201, response.content)
        reservation = Reservation.objects.get(pk=response.json()["id"])
        self.assertEqual(reservation.contact_email, "override@campus.edu")
        sent = self._confirmations()
        self.assertEqual(len(sent), 1)
        self.assertEqual(sent[0].to, ["override@campus.edu"])

    # 3. Admin overrides an existing organization email
    def test_admin_email_override_does_not_change_organization_record(self):
        response = self._create(contact_email="organizer@campus.edu")

        self.assertEqual(response.status_code, 201, response.content)
        reservation = Reservation.objects.get(pk=response.json()["id"])
        self.assertEqual(reservation.contact_email, "organizer@campus.edu")

        sent = self._confirmations()
        self.assertEqual(len(sent), 1)
        self.assertEqual(sent[0].to, ["organizer@campus.edu"])

        self.organization.refresh_from_db()
        self.assertEqual(self.organization.contact_email, "cas@campus.edu")

    # 4. Invalid manually entered email
    def test_invalid_recipient_email_is_rejected(self):
        response = self._create(contact_email="not-an-email")

        self.assertEqual(response.status_code, 400, response.content)
        self.assertIn("contact_email", response.json())
        self.assertEqual(Reservation.objects.count(), 0)

    # 5. Successful creation sends exactly one email
    def test_creation_sends_no_duplicate_confirmations(self):
        response = self._create()
        self.assertEqual(response.status_code, 201, response.content)
        reservation = Reservation.objects.get(pk=response.json()["id"])

        # A second delivery attempt for the same reservation is a no-op.
        from reservations.services import confirmations

        self.assertFalse(confirmations.deliver_booking_confirmation(reservation.pk))
        self.assertEqual(len(self._confirmations()), 1)

    # 6. Email delivery failure after successful creation
    def test_delivery_failure_keeps_reservation_and_can_be_retried(self):
        self.client.force_authenticate(self.admin)
        with mock.patch(
            "reservations.services.confirmations.send_booking_confirmation",
            return_value=(False, "smtp"),
        ), self.captureOnCommitCallbacks(execute=True):
            response = self.client.post(RESERVATIONS_URL, self._payload(), format="json")

        self.assertEqual(response.status_code, 201, response.content)
        reservation = Reservation.objects.get(pk=response.json()["id"])
        self.assertIsNone(reservation.confirmation_email_sent_at)
        self.assertEqual(self._confirmations(), [])

        # Retry succeeds and records delivery exactly once.
        self.client.force_authenticate(self.admin)
        retry = self.client.post(
            f"/api/reservations/{reservation.pk}/retry_confirmation_email/",
            {},
            format="json",
        )
        self.assertEqual(retry.status_code, 200, retry.content)
        self.assertTrue(retry.json()["sent"])
        self.assertEqual(len(self._confirmations()), 1)

        # A second retry never duplicates the successful email.
        retry_again = self.client.post(
            f"/api/reservations/{reservation.pk}/retry_confirmation_email/",
            {},
            format="json",
        )
        self.assertEqual(retry_again.status_code, 200)
        self.assertEqual(len(self._confirmations()), 1)

    def test_retry_is_staff_only(self):
        self.organization.contact_email = "cas@campus.edu"
        response = self._create()
        reservation = Reservation.objects.get(pk=response.json()["id"])
        requester = User.objects.create_user(
            username="plain-requester", password="pass12345", role=User.Role.REQUESTER
        )
        self.client.force_authenticate(requester)
        retry = self.client.post(
            f"/api/reservations/{reservation.pk}/retry_confirmation_email/",
            {},
            format="json",
        )
        self.assertEqual(retry.status_code, 403)

    # 7. External organization behavior stays unchanged
    def test_external_admin_reservation_still_auto_approves(self):
        external = Organization.objects.create(
            organization_name="Community Club",
            organization_type=Organization.OrganizationType.COMMUNITY_ORGANIZATION,
            contact_person="Club Rep",
            contact_email="club@example.org",
            verification_status=Organization.VerificationStatus.PENDING,
        )
        with mock.patch(
            "reservations.services.approval_documents._convert_pdf",
            side_effect=self._fake_pdf,
        ), mock.patch(
            "reservations.services.confirmations.schedule_booking_confirmation"
        ):
            response = self._create(
                requester_type="EXTERNAL",
                organization_id=external.id,
                organization=external.organization_name,
                organization_type="COMMUNITY",
                contact_person="Club Rep",
                contact_email="",
            )

        self.assertEqual(response.status_code, 201, response.content)
        body = response.json()
        self.assertEqual(body["status"], "APPROVED")
        reservation = Reservation.objects.get(pk=body["id"])
        self.assertEqual(reservation.requester_type, Reservation.RequesterType.EXTERNAL)
        self.assertEqual(reservation.contact_email, "club@example.org")

    @staticmethod
    def _fake_pdf(docx_path, output_dir):
        from pathlib import Path

        path = Path(output_dir) / f"{Path(docx_path).stem}.pdf"
        path.write_bytes(b"%PDF-1.4\n" + b"Approval letter content " * 8 + b"\n%%EOF")
        return path


class InternalOrganizationPickerEmailTests(TestCase):
    """Staff see the configured email in the internal-organization picker."""

    def setUp(self):
        self.client = APIClient()
        self.organization = Organization.objects.create(
            organization_name="Test Education Office",
            organization_type=Organization.OrganizationType.INTERNAL,
            acronym="TESTED",
            contact_person="Dean",
            contact_email="coed@campus.edu",
            verification_status=Organization.VerificationStatus.APPROVED,
        )

    def test_public_list_never_exposes_contact_email(self):
        response = self.client.get("/api/auth/internal-organizations/")
        self.assertEqual(response.status_code, 200)
        row = next(r for r in response.json() if r["id"] == self.organization.id)
        self.assertNotIn("contact_email", row)

    def test_staff_list_includes_contact_email(self):
        staff = User.objects.create_user(
            username="picker-staff", password="pass12345", role=User.Role.STAFF
        )
        self.client.force_authenticate(staff)
        response = self.client.get("/api/auth/internal-organizations/")
        self.assertEqual(response.status_code, 200)
        row = next(r for r in response.json() if r["id"] == self.organization.id)
        self.assertEqual(row["contact_email"], "coed@campus.edu")
