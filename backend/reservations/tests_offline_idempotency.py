"""Offline-first synchronization safeguards.

The React offline queue submits a reservation with two extra fields:

* ``client_request_id`` — a unique idempotency key, so a retry after a lost
  response returns the reservation created the first time instead of a
  duplicate;
* ``offline_queued`` — the submission was captured without a live availability
  check, so it must be revalidated normally and must NEVER be auto-approved
  (the administrator external-reservation shortcut is disabled for it).

These tests pin both guarantees at the API boundary.
"""

from datetime import time, timedelta

from django.contrib.auth import get_user_model
from django.test import TestCase
from django.utils import timezone
from rest_framework.test import APIClient

from accounts.models import Organization
from facilities.models import Facility, OperatingHour
from reservations.models import Reservation

User = get_user_model()

RESERVATIONS_URL = "/api/reservations/"


class OfflineIdempotencyTests(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.requester = User.objects.create_user(
            username="offline-requester",
            password="pass12345",
            role=User.Role.REQUESTER,
            email="requester@example.com",
        )
        self.admin = User.objects.create_user(
            username="offline-admin",
            password="pass12345",
            role=User.Role.ADMIN,
            email="admin@example.com",
        )
        self.facility = Facility.objects.create(
            name="Offline Hall",
            facility_type=Facility.FacilityType.AVR,
            capacity=120,
        )
        for day in range(7):
            OperatingHour.objects.create(
                facility=self.facility,
                day_of_week=day,
                open_time=time(6, 0),
                close_time=time(21, 0),
            )
        self.day = timezone.localdate() + timedelta(days=1)
        self.external_organization = Organization.objects.create(
            organization_name="Offline Community Group",
            organization_type=Organization.OrganizationType.COMMUNITY_ORGANIZATION,
            contact_person="Mara Santos",
            contact_email="office@offline-group.example",
            verification_status=Organization.VerificationStatus.PENDING,
        )

    def _payload(self, **overrides):
        payload = {
            "facility_id": self.facility.id,
            "date": self.day.isoformat(),
            "start_time": "09:00",
            "end_time": "11:00",
            "event_name": "Offline Created Event",
            "event_type": "MEETING",
            "purpose": "Captured while the backend was unreachable",
            "expected_participants": 25,
            "items": [],
            "client_request_id": "offline-op-123",
            "offline_queued": True,
        }
        payload.update(overrides)
        return payload

    def test_requester_retry_returns_the_same_reservation(self):
        self.client.force_authenticate(self.requester)

        first = self.client.post(RESERVATIONS_URL, self._payload(), format="json")
        second = self.client.post(RESERVATIONS_URL, self._payload(), format="json")

        self.assertEqual(first.status_code, 201, first.content)
        self.assertEqual(second.status_code, 200, second.content)
        self.assertEqual(first.json()["id"], second.json()["id"])
        self.assertEqual(Reservation.objects.count(), 1)
        self.assertEqual(
            Reservation.objects.get().client_request_id, "offline-op-123"
        )
        # A requester's offline request enters the normal pending queue.
        self.assertEqual(Reservation.objects.get().status, Reservation.Status.PENDING)

    def test_offline_admin_external_request_is_not_auto_approved(self):
        self.client.force_authenticate(self.admin)
        response = self.client.post(
            RESERVATIONS_URL,
            self._payload(
                requester_type="EXTERNAL",
                organization=self.external_organization.organization_name,
                organization_type="COMMUNITY",
                organization_id=self.external_organization.id,
                contact_person="Mara Santos",
            ),
            format="json",
        )

        self.assertEqual(response.status_code, 201, response.content)
        self.assertEqual(response.json()["status"], Reservation.Status.PENDING)
        self.assertIsNone(Reservation.objects.get().approved_by_id)

    def test_online_admin_external_request_keeps_existing_auto_approval(self):
        self.client.force_authenticate(self.admin)
        response = self.client.post(
            RESERVATIONS_URL,
            self._payload(
                offline_queued=False,
                requester_type="EXTERNAL",
                organization=self.external_organization.organization_name,
                organization_type="COMMUNITY",
                organization_id=self.external_organization.id,
                contact_person="Mara Santos",
            ),
            format="json",
        )

        self.assertEqual(response.status_code, 201, response.content)
        self.assertEqual(response.json()["status"], Reservation.Status.APPROVED)
