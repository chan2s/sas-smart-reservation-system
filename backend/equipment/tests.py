from datetime import date, time, timedelta
from io import BytesIO

import threading
import struct
import zlib
from concurrent.futures import ThreadPoolExecutor

from django.contrib.auth import get_user_model
from django.core.files.base import ContentFile
from django.db import IntegrityError, close_old_connections, transaction
from django.test import TestCase, TransactionTestCasefrom django.utils import timezone
from PIL import Image as PilImage
from rest_framework.test import APIClient

from accounts.models import Organization
from facilities.models import Facility, OperatingHour
from reservations.models import Reservation, ReservationItem
from reservations.services.availability import check_availability
from reservations.services.recommendations import recommend_resources

from .models import (
    Equipment,
    EquipmentCategory,
    EquipmentImage,
    FacilityResource,
    MaintenanceRecord,
)
from .services import equipment_stats, equipment_availability

PNG = "image/png"
JPEG = "image/jpeg"
WEBP = "image/webp"
MAX_SIZE = 5 * 1024 * 1024  # 5 MB


def _png():
    data = BytesIO()
    PilImage.new("RGB", (4, 4), color=(59, 130, 246)).save(data, format="PNG")
    return ContentFile(data.getvalue(), name="sound-system.png")


def _png_at_size(size):
    """Return a valid PNG padded with a CRC-checked text chunk to ``size``."""
    png = _png().read()
    iend = png.rfind(b"\x00\x00\x00\x00IEND")
    if iend < 0:
        raise AssertionError("PNG fixture has no IEND chunk")

    chunk_type = b"tEXt"
    prefix = b"Comment\x00"
    data_length = size - len(png) - 12
    if data_length < len(prefix):
        raise ValueError("Target size is too small for padded PNG fixture")
    chunk_data = prefix + (b"x" * (data_length - len(prefix)))
    chunk_body = chunk_type + chunk_data
    chunk = (
        struct.pack(">I", len(chunk_data))
        + chunk_body
        + struct.pack(">I", zlib.crc32(chunk_body) & 0xFFFFFFFF)
    )
    return ContentFile(png[:iend] + chunk + png[iend:], name="at-limit.png")


def _jpeg():
    data = BytesIO()
    PilImage.new("RGB", (4, 4), color=(37, 99, 235)).save(data, format="JPEG")
    return ContentFile(data.getvalue(), name="sound-system.jpg")


def _webp():
    data = BytesIO()
    PilImage.new("RGB", (4, 4), color=(37, 99, 235)).save(data, format="WEBP")
    return ContentFile(data.getvalue(), name="sound-system.webp")


User = get_user_model()


class EquipmentManagementApiTests(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.admin = User.objects.create_user(
            username="admin", password="pass12345", role=User.Role.ADMIN
        )
        self.requester = User.objects.create_user(
            username="requester", password="pass12345", role=User.Role.REQUESTER
        )
        self.category = EquipmentCategory.objects.create(name="Audio")
        self.mics = Equipment.objects.create(
            name="Wireless Microphone",
            category=self.category,
            total_quantity=8,
            unit="unit",
            asset_code="GSU-MIC-001",
        )
        self.facility = Facility.objects.create(
            name="AVR", facility_type=Facility.FacilityType.AVR, capacity=50
        )
        OperatingHour.objects.create(
            facility=self.facility, day_of_week=0, open_time=time(6, 0), close_time=time(22, 0)
        )

    def _auth(self, user):
        self.client.force_authenticate(user)

    def _payload(self, **overrides):
        payload = dict(
            name="Portable Sound System",
            category_id=self.category.id,
            description="Portable sound system for events.",
            total_quantity=4,
            unit="set",
            condition="GOOD",
            status="AVAILABLE",
            storage_location="GSU Storage Room",
            asset_code="GSU-AUD-001",
            notes="Includes speakers, amplifier and cables.",
        )
        payload.update(overrides)
        return payload

    # ------------------------------------------------------------------
    # Permissions
    # ------------------------------------------------------------------

    def test_requester_cannot_create_equipment(self):
        self._auth(self.requester)
        response = self.client.post("/api/equipment/", self._payload(), format="json")
        self.assertEqual(response.status_code, 403)

    def test_requester_cannot_update_equipment(self):
        self._auth(self.requester)
        response = self.client.patch(
            f"/api/equipment/{self.mics.id}/", {"total_quantity": 10}, format="json"
        )
        self.assertEqual(response.status_code, 403)

    def test_requester_cannot_delete_equipment(self):
        self._auth(self.requester)
        response = self.client.delete(f"/api/equipment/{self.mics.id}/")
        self.assertEqual(response.status_code, 403)
        self.assertTrue(Equipment.objects.filter(pk=self.mics.id).exists())

    def test_requester_can_read_equipment(self):
        self._auth(self.requester)
        response = self.client.get("/api/equipment/")
        self.assertEqual(response.status_code, 200)
        names = [item["name"] for item in response.json()]
        self.assertIn("Wireless Microphone", names)

    # ------------------------------------------------------------------
    # CRUD
    # ------------------------------------------------------------------

    def test_admin_can_create_equipment(self):
        self._auth(self.admin)
        response = self.client.post("/api/equipment/", self._payload(), format="json")
        self.assertEqual(response.status_code, 201, response.content)
        body = response.json()
        self.assertEqual(body["name"], "Portable Sound System")
        self.assertEqual(body["status"], "AVAILABLE")
        self.assertEqual(body["status_label"], "Available")
        self.assertEqual(body["unit"], "set")
        self.assertEqual(body["asset_code"], "GSU-AUD-001")
        self.assertEqual(body["availability"]["total"], 4)
        self.assertEqual(body["availability"]["available"], 4)

    def test_admin_can_edit_equipment_fields(self):
        self._auth(self.admin)
        response = self.client.patch(
            f"/api/equipment/{self.mics.id}/",
            {"total_quantity": 10, "unit": "piece", "notes": "Updated"},
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.content)
        body = response.json()
        self.assertEqual(body["total_quantity"], 10)
        self.assertEqual(body["availability"]["total"], 10)
        self.assertEqual(body["availability"]["available"], 10)

    def test_multipart_create_stays_active(self):
        """Form-parsed creates must not be silently deactivated.

        DRF's HTML form parsers coerce a missing boolean checkbox to False;
        the equipment form (FormData, for image uploads) never sends
        ``is_active``, so the serializer must default it back to True.
        """
        self._auth(self.admin)
        response = self.client.post(
            "/api/equipment/",
            {
                "name": "Form Sound",
                "category_id": self.category.id,
                "total_quantity": 3,
                "unit": "set",
                "condition": "GOOD",
                "status": "AVAILABLE",
            },
            format="multipart",
        )
        self.assertEqual(response.status_code, 201, response.content)
        body = response.json()
        self.assertTrue(body["is_active"])
        self.assertEqual(body["availability"]["available"], 3)

    def test_multipart_edit_does_not_deactivate(self):
        """Editing via the form (multipart, no is_active) keeps the item active."""
        self._auth(self.admin)
        response = self.client.patch(
            f"/api/equipment/{self.mics.id}/",
            {"notes": "Edited via form"},
            format="multipart",
        )
        self.assertEqual(response.status_code, 200, response.content)
        self.assertTrue(response.json()["is_active"])

    def test_cannot_reduce_quantity_below_committed(self):
        """6 of 10 mics committed -> reducing to 4 must be rejected."""
        self._auth(self.admin)
        self.client.patch(f"/api/equipment/{self.mics.id}/", {"total_quantity": 10}, format="json")
        reservation = Reservation.objects.create(
            requester=self.requester,
            event_name="Orientation",
            facility=self.facility,
            date=date(2026, 9, 14),
            start_time=time(9, 0),
            end_time=time(11, 0),
            status=Reservation.Status.APPROVED,
        )
        ReservationItem.objects.create(
            reservation=reservation, equipment=self.mics, quantity=6
        )

        response = self.client.patch(
            f"/api/equipment/{self.mics.id}/", {"total_quantity": 4}, format="json"
        )
        self.assertEqual(response.status_code, 400)
        error = response.json()["total_quantity"][0]
        self.assertIn("Cannot reduce inventory to 4", error)
        self.assertIn("6 units", error)

    def test_can_reduce_quantity_to_exactly_committed(self):
        self._auth(self.admin)
        reservation = Reservation.objects.create(
            requester=self.requester,
            event_name="Orientation",
            facility=self.facility,
            date=date(2026, 9, 14),
            start_time=time(9, 0),
            end_time=time(11, 0),
            status=Reservation.Status.APPROVED,
        )
        ReservationItem.objects.create(
            reservation=reservation, equipment=self.mics, quantity=6
        )
        response = self.client.patch(
            f"/api/equipment/{self.mics.id}/", {"total_quantity": 6}, format="json"
        )
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(response.json()["total_quantity"], 6)

    # ------------------------------------------------------------------
    # Safe deletion / archive
    # ------------------------------------------------------------------

    def test_delete_without_history_hard_deletes(self):
        fresh = Equipment.objects.create(
            name="Never Used", category=self.category, total_quantity=2
        )
        self._auth(self.admin)
        response = self.client.delete(f"/api/equipment/{fresh.id}/")
        self.assertEqual(response.status_code, 204)
        self.assertFalse(Equipment.objects.filter(pk=fresh.id).exists())

    def test_delete_archived_equipment_without_history(self):
        archived = Equipment.objects.create(
            name="Archived Shelf", category=self.category, is_active=False
        )
        self._auth(self.admin)
        response = self.client.delete(f"/api/equipment/{archived.id}/")
        self.assertEqual(response.status_code, 204, response.content)
        self.assertFalse(Equipment.objects.filter(pk=archived.id).exists())

    def test_restore_archived_equipment(self):
        """An archived item must be reachable by the write endpoints.

        Regression: the detail queryset hid inactive rows, so restoring (or
        deleting) an archived item answered 404 even though it existed. The
        fixture uses an official catalog name because reactivation goes through
        the catalog validator, which is separate from this lookup.
        """
        category = EquipmentCategory.objects.create(name="Plastic Chairs")
        archived = Equipment.objects.create(
            name="Plastic Chairs", category=category, is_active=False
        )

        self._auth(self.admin)
        response = self.client.patch(
            f"/api/equipment/{archived.id}/", {"is_active": True}, format="json"
        )
        self.assertEqual(response.status_code, 200, response.content)
        archived.refresh_from_db()
        self.assertTrue(archived.is_active)

    def test_delete_missing_equipment_returns_404(self):
        """A stale id is a 404, never a silent success or a server error."""
        self._auth(self.admin)
        response = self.client.delete("/api/equipment/999999/")
        self.assertEqual(response.status_code, 404)

    def test_delete_equipment_removes_its_assignments_only(self):
        """Deleting a global item clears its facility rows, nothing else."""
        other_facility = Facility.objects.create(
            name="Annex", facility_type=Facility.FacilityType.AVR, capacity=50
        )
        keep = Equipment.objects.create(name="Kept", category=self.category)
        FacilityResource.objects.create(facility=self.facility, equipment=self.mics)
        FacilityResource.objects.create(facility=other_facility, equipment=self.mics)
        FacilityResource.objects.create(facility=self.facility, equipment=keep)

        self._auth(self.admin)
        response = self.client.delete(f"/api/equipment/{self.mics.id}/")
        self.assertEqual(response.status_code, 204, response.content)

        self.assertFalse(
            FacilityResource.objects.filter(equipment_id=self.mics.id).exists()
        )
        self.assertTrue(
            FacilityResource.objects.filter(equipment_id=keep.id).exists()
        )
        self.assertTrue(Equipment.objects.filter(pk=keep.id).exists())

    def test_removing_a_facility_assignment_keeps_the_global_equipment(self):
        annex = Facility.objects.create(
            name="Annex", facility_type=Facility.FacilityType.AVR, capacity=50
        )
        here = FacilityResource.objects.create(
            facility=self.facility, equipment=self.mics
        )
        FacilityResource.objects.create(facility=annex, equipment=self.mics)

        self._auth(self.admin)
        response = self.client.delete(f"/api/facility-resources/{here.id}/")
        self.assertEqual(response.status_code, 204, response.content)

        self.assertTrue(Equipment.objects.filter(pk=self.mics.id).exists())
        self.assertTrue(
            FacilityResource.objects.filter(
                facility=annex, equipment=self.mics
            ).exists()
        )

    def test_deleting_equipment_keeps_other_recommendation_configuration(self):
        keep = Equipment.objects.create(name="Kept", category=self.category)
        assignment = FacilityResource.objects.create(
            facility=self.facility,
            equipment=keep,
            is_recommendable=True,
            recommendation_calculation=FacilityResource.RecommendationCalculation.FIXED,
            recommendation_quantity=2,
        )
        doomed = Equipment.objects.create(name="Doomed", category=self.category)

        self._auth(self.admin)
        response = self.client.delete(f"/api/equipment/{doomed.id}/")
        self.assertEqual(response.status_code, 204, response.content)

        assignment.refresh_from_db()
        self.assertTrue(assignment.is_recommendable)
        self.assertEqual(assignment.recommendation_quantity, 2)

    def test_delete_with_reservation_history_archives(self):
        reservation = Reservation.objects.create(
            requester=self.requester,
            event_name="History event",
            facility=self.facility,
            date=date(2026, 9, 14),
            start_time=time(9, 0),
            end_time=time(11, 0),
            status=Reservation.Status.APPROVED,
        )
        ReservationItem.objects.create(
            reservation=reservation, equipment=self.mics, quantity=2
        )

        self._auth(self.admin)
        response = self.client.delete(f"/api/equipment/{self.mics.id}/")
        self.assertEqual(response.status_code, 200)
        self.assertTrue(response.json()["archived"])

        self.mics.refresh_from_db()
        self.assertFalse(self.mics.is_active)
        # Historical record is preserved.
        self.assertTrue(
            ReservationItem.objects.filter(
                reservation=reservation, equipment=self.mics
            ).exists()
        )

    def test_delete_with_maintenance_history_archives(self):
        MaintenanceRecord.objects.create(
            equipment=self.mics,
            quantity=1,
            issue_type=MaintenanceRecord.IssueType.DAMAGE,
        )
        self._auth(self.admin)
        response = self.client.delete(f"/api/equipment/{self.mics.id}/")
        self.assertEqual(response.status_code, 200)
        self.assertTrue(response.json()["archived"])
        self.mics.refresh_from_db()
        self.assertFalse(self.mics.is_active)

    def test_archived_equipment_hidden_from_default_list_and_availability(self):
        self.mics.is_active = False
        self.mics.save(update_fields=["is_active"])

        self._auth(self.requester)
        response = self.client.get("/api/equipment/")
        self.assertNotIn(
            "Wireless Microphone", [item["name"] for item in response.json()]
        )

        # The availability engine reports 0 available for archived lines.
        report = check_availability(
            self.facility.id,
            date(2026, 9, 14),
            time(9, 0),
            time(11, 0),
            [{"equipment_id": self.mics.id, "quantity": 1}],
        )
        self.assertEqual(report["items"][0]["available"], 0)
        self.assertEqual(report["items"][0]["status"], "UNAVAILABLE")

    def test_staff_can_see_archived_with_include_inactive(self):
        self.mics.is_active = False
        self.mics.save(update_fields=["is_active"])

        self._auth(self.admin)
        response = self.client.get("/api/equipment/?include_inactive=true")
        names = [item["name"] for item in response.json()]
        self.assertIn("Wireless Microphone", names)
        self.assertFalse(
            [item for item in response.json() if item["name"] == "Wireless Microphone"][0][
                "is_active"
            ]
        )

    def test_requester_cannot_see_archived_even_with_include_inactive(self):
        self.mics.is_active = False
        self.mics.save(update_fields=["is_active"])

        self._auth(self.requester)
        response = self.client.get("/api/equipment/?include_inactive=true")
        self.assertNotIn(
            "Wireless Microphone", [item["name"] for item in response.json()]
        )

    # ------------------------------------------------------------------
    # Maintenance
    # ------------------------------------------------------------------

    def test_mark_partial_units_under_maintenance(self):
        self._auth(self.admin)
        response = self.client.post(
            f"/api/equipment/{self.mics.id}/maintenance/",
            {"quantity": 2, "reason": "Two units need servicing"},
            format="json",
        )
        self.assertEqual(response.status_code, 201, response.content)
        body = response.json()
        self.assertEqual(body["quantity"], 2)
        self.assertEqual(body["issue_type"], "MAINTENANCE")

        self.mics.refresh_from_db()
        # Partial maintenance: still AVAILABLE, 6 of 8 usable.
        self.assertEqual(self.mics.status, Equipment.Status.AVAILABLE)
        self._auth(self.requester)
        detail = self.client.get(f"/api/equipment/{self.mics.id}/").json()
        self.assertEqual(detail["availability"]["available"], 6)
        self.assertEqual(detail["availability"]["under_maintenance"], 2)

    def test_full_maintenance_flips_status_and_blocks_reservation(self):
        self._auth(self.admin)
        response = self.client.post(
            f"/api/equipment/{self.mics.id}/maintenance/",
            {"quantity": 8, "reason": "All units serviced"},
            format="json",
        )
        self.assertEqual(response.status_code, 201)
        self.mics.refresh_from_db()
        self.assertEqual(self.mics.status, Equipment.Status.MAINTENANCE)

        # Availability reports 0; a reservation for 1 unit is blocked.
        report = check_availability(
            self.facility.id,
            date(2026, 9, 14),
            time(9, 0),
            time(11, 0),
            [{"equipment_id": self.mics.id, "quantity": 1}],
        )
        self.assertEqual(report["items"][0]["available"], 0)
        self.assertEqual(report["items"][0]["status"], "UNAVAILABLE")

        # Recommendations no longer suggest the item at all.
        FacilityResource.objects.create(
            facility=self.facility,
            equipment=self.mics,
            is_recommendable=True,
            recommendation_calculation="FIXED",
            recommendation_quantity=1,
        )
        recommendations = recommend_resources(
            "SEMINAR",
            50,
            facility_id=self.facility.id,
            target_date=date(2026, 9, 14),
            start_time=time(9, 0),
            end_time=time(11, 0),
        )
        self.assertNotIn(
            "Wireless Microphone", [r["name"] for r in recommendations]
        )

    def test_resolving_maintenance_restores_availability(self):
        self._auth(self.admin)
        created = self.client.post(
            f"/api/equipment/{self.mics.id}/maintenance/",
            {"quantity": 8},
            format="json",
        ).json()
        self.mics.refresh_from_db()
        self.assertEqual(self.mics.status, Equipment.Status.MAINTENANCE)

        response = self.client.post(
            f"/api/maintenance/{created['id']}/resolve/", {}, format="json"
        )
        self.assertEqual(response.status_code, 200)
        self.mics.refresh_from_db()
        self.assertEqual(self.mics.status, Equipment.Status.AVAILABLE)

        detail = self.client.get(f"/api/equipment/{self.mics.id}/").json()
        self.assertEqual(detail["availability"]["available"], 8)

    def test_requester_cannot_mark_maintenance(self):
        self._auth(self.requester)
        response = self.client.post(
            f"/api/equipment/{self.mics.id}/maintenance/",
            {"quantity": 2},
            format="json",
        )
        self.assertEqual(response.status_code, 403)

    def test_cannot_retire_equipment_with_open_maintenance_via_status(self):
        """Setting status away from AVAILABLE is allowed, but that is the only
        path; maintenance records remain tracked independently."""
        self._auth(self.admin)
        response = self.client.patch(
            f"/api/equipment/{self.mics.id}/", {"status": "RETIRED"}, format="json"
        )
        self.assertEqual(response.status_code, 200, response.content)
        body = response.json()
        self.assertEqual(body["status"], "RETIRED")
        self.assertEqual(body["availability"]["available"], 0)

    # ------------------------------------------------------------------
    # History & stats
    # ------------------------------------------------------------------

    def test_usage_history_endpoint(self):
        reservation = Reservation.objects.create(
            requester=self.requester,
            event_name="Recognition Program",
            organization="General Services Office",
            facility=self.facility,
            date=date(2026, 9, 14),
            start_time=time(9, 0),
            end_time=time(11, 0),
            status=Reservation.Status.APPROVED,
        )
        ReservationItem.objects.create(
            reservation=reservation, equipment=self.mics, quantity=4
        )
        self._auth(self.admin)
        response = self.client.get(f"/api/equipment/{self.mics.id}/history/")
        self.assertEqual(response.status_code, 200)
        rows = response.json()
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["reservation_id"], reservation.reservation_id)
        self.assertEqual(rows[0]["event_name"], "Recognition Program")
        # Without a linked organization the snapshot's name is used.
        self.assertEqual(rows[0]["organization_name"], "General Services Office")
        self.assertEqual(rows[0]["quantity"], 4)
        self.assertEqual(rows[0]["status"], "APPROVED")

    def test_usage_history_uses_linked_organization_name(self):
        """The organization name comes from the reservation's org relationship."""
        organization = Organization.objects.create(
            organization_name="College of Arts and Sciences",
            acronym="TESTCAS",
            organization_type=Organization.OrganizationType.INTERNAL,
            contact_person="Dean",
            contact_email="cas@example.com",
            verification_status=Organization.VerificationStatus.APPROVED,
        )
        reservation = Reservation.objects.create(
            requester=self.requester,
            event_name="Recognition Program",
            # A stale free-text snapshot must lose to the linked record.
            organization="Old snapshot name",
            organization_ref=organization,
            facility=self.facility,
            date=date(2026, 9, 14),
            start_time=time(9, 0),
            end_time=time(11, 0),
            status=Reservation.Status.COMPLETED,
        )
        ReservationItem.objects.create(
            reservation=reservation, equipment=self.mics, quantity=2
        )
        self._auth(self.admin)
        response = self.client.get(f"/api/equipment/{self.mics.id}/history/")
        self.assertEqual(response.status_code, 200)
        rows = response.json()
        self.assertEqual(len(rows), 1)
        self.assertEqual(
            rows[0]["organization_name"], "TESTCAS — College of Arts and Sciences"
        )
        self.assertEqual(rows[0]["status"], "COMPLETED")

    def test_stats_include_unavailable_units(self):
        unavailable = Equipment.objects.create(
            name="Broken Projector",
            category=EquipmentCategory.objects.create(name="Projectors"),
            total_quantity=2,
            status=Equipment.Status.UNAVAILABLE,
        )
        stats = equipment_stats()
        self.assertEqual(stats["unavailable_units"], 2)
        self.assertIn("unavailable_units", stats)

        self._auth(self.requester)
        response = self.client.get("/api/equipment/stats/")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json()["unavailable_units"], 2)

    def test_status_filter(self):
        Equipment.objects.create(
            name="Broken Projector",
            category=EquipmentCategory.objects.create(name="Projectors"),
            total_quantity=2,
            status=Equipment.Status.UNAVAILABLE,
        )
        self._auth(self.requester)
        response = self.client.get("/api/equipment/?status=UNAVAILABLE")
        names = [item["name"] for item in response.json()]
        self.assertEqual(names, ["Broken Projector"])

    # ------------------------------------------------------------------
    # Inventory calculation tests
    # ------------------------------------------------------------------

    def test_equipment_with_no_reservations(self):
        """Equipment with no reservations should show full availability."""
        initial_total = equipment_stats()["total_units"]
        eq = Equipment.objects.create(
            name="Sound System",
            category=self.category,
            total_quantity=10,
            unit="units",
        )
        stats = equipment_stats()
        self.assertEqual(stats["total_units"], initial_total + 10)
        self.assertEqual(stats["available_units"], initial_total + 10)
        self.assertEqual(stats["reserved_units"], 0)

    def test_equipment_with_approved_reservation(self):
        """Approved reservations should block inventory."""
        initial_total = equipment_stats()["total_units"]
        eq = Equipment.objects.create(
            name="Sound System",
            category=self.category,
            total_quantity=10,
            unit="units",
        )
        org = Organization.objects.create(
            organization_name="Test Org",
            acronym="TEST",
            organization_type=Organization.OrganizationType.INTERNAL,
            verification_status=Organization.VerificationStatus.APPROVED,
        )
        reservation = Reservation.objects.create(
            organization_ref=org,
            event_name="Test Event",
            facility=self.facility,
            date=date.today(),
            start_time=time(10, 0),
            end_time=time(12, 0),
            status=Reservation.Status.APPROVED,
            requester=self.requester,
        )
        ReservationItem.objects.create(
            reservation=reservation,
            equipment=eq,
            quantity=3,
            returned=False,
        )
        stats = equipment_stats()
        self.assertEqual(stats["total_units"], initial_total + 10)
        self.assertEqual(stats["available_units"], initial_total + 7)  # 10 - 3
        self.assertEqual(stats["reserved_units"], 3)    def test_future_reservations_do_not_reduce_today_availability(self):        """At-a-glance inventory uses today's schedule, not every future date."""        eq = Equipment.objects.create(            name="Sound System",            category=self.category,            total_quantity=10,            unit="units",        )        reservation = Reservation.objects.create(            event_name="Future Event",            facility=self.facility,            date=timezone.localdate() + timedelta(days=1),            start_time=time(10, 0),            end_time=time(12, 0),            status=Reservation.Status.APPROVED,            requester=self.requester,        )        ReservationItem.objects.create(            reservation=reservation,            equipment=eq,            quantity=10,        )        stats = equipment_stats()        availability = equipment_availability(eq)        self.assertEqual(stats["reserved_units"], 0)        self.assertEqual(availability["reserved"], 0)        self.assertEqual(availability["available"], 10)

    def test_pending_reservation_does_not_block_inventory(self):
        """Pending reservations should NOT block inventory."""
        initial_total = equipment_stats()["total_units"]
        eq = Equipment.objects.create(
            name="Sound System",
            category=self.category,
            total_quantity=10,
            unit="units",
        )
        org = Organization.objects.create(
            organization_name="Test Org",
            acronym="TEST",
            organization_type=Organization.OrganizationType.INTERNAL,
            verification_status=Organization.VerificationStatus.APPROVED,
        )
        reservation = Reservation.objects.create(
            organization_ref=org,
            event_name="Test Event",
            facility=self.facility,
            date=date.today(),
            start_time=time(10, 0),
            end_time=time(12, 0),
            status=Reservation.Status.PENDING,
            requester=self.requester,
        )
        ReservationItem.objects.create(
            reservation=reservation,
            equipment=eq,
            quantity=3,
            returned=False,
        )
        stats = equipment_stats()
        self.assertEqual(stats["total_units"], initial_total + 10)
        self.assertEqual(stats["available_units"], initial_total + 10)  # Not blocked
        self.assertEqual(stats["reserved_units"], 0)

    def test_cancelled_and_rejected_reservations_dont_block(self):
        """Cancelled and rejected reservations should NOT block inventory."""
        initial_total = equipment_stats()["total_units"]
        eq = Equipment.objects.create(
            name="Sound System",
            category=self.category,
            total_quantity=10,
            unit="units",
        )
        # Create cancelled reservation
        org1 = Organization.objects.create(
            organization_name="Test Org",
            acronym="TEST1",
            organization_type=Organization.OrganizationType.INTERNAL,
            verification_status=Organization.VerificationStatus.APPROVED,
        )
        cancelled = Reservation.objects.create(
            organization_ref=org1,
            event_name="Cancelled Event",
            facility=self.facility,
            date=date.today(),
            start_time=time(10, 0),
            end_time=time(12, 0),
            status=Reservation.Status.CANCELLED,
            requester=self.requester,
        )
        ReservationItem.objects.create(
            reservation=cancelled,
            equipment=eq,
            quantity=3,
            returned=False,
        )
        # Create rejected reservation
        org2 = Organization.objects.create(
            organization_name="Test Org2",
            acronym="TEST2",
            organization_type=Organization.OrganizationType.INTERNAL,
            verification_status=Organization.VerificationStatus.APPROVED,
        )
        rejected = Reservation.objects.create(
            organization_ref=org2,
            event_name="Rejected Event",
            facility=self.facility,
            date=date.today(),
            start_time=time(14, 0),
            end_time=time(16, 0),
            status=Reservation.Status.REJECTED,
            requester=self.requester,
        )
        ReservationItem.objects.create(
            reservation=rejected,
            equipment=eq,
            quantity=2,
            returned=False,
        )
        stats = equipment_stats()
        self.assertEqual(stats["total_units"], initial_total + 10)
        self.assertEqual(stats["available_units"], initial_total + 10)  # Not blocked
        self.assertEqual(stats["reserved_units"], 0)

    def test_completed_reservation_with_returned_equipment(self):
        """Completed reservations with returned equipment should not block inventory."""
        initial_total = equipment_stats()["total_units"]
        eq = Equipment.objects.create(
            name="Sound System",
            category=self.category,
            total_quantity=10,
            unit="units",
        )
        org = Organization.objects.create(
            organization_name="Test Org",
            acronym="TEST",
            organization_type=Organization.OrganizationType.INTERNAL,
            verification_status=Organization.VerificationStatus.APPROVED,
        )
        reservation = Reservation.objects.create(
            organization_ref=org,
            event_name="Test Event",
            facility=self.facility,
            date=date.today(),
            start_time=time(10, 0),
            end_time=time(12, 0),
            status=Reservation.Status.COMPLETED,
            requester=self.requester,
        )
        ReservationItem.objects.create(
            reservation=reservation,
            equipment=eq,
            quantity=3,
            returned=True,  # Equipment returned
        )
        stats = equipment_stats()
        self.assertEqual(stats["total_units"], initial_total + 10)
        self.assertEqual(stats["available_units"], initial_total + 10)  # Returned
        self.assertEqual(stats["reserved_units"], 0)

    def test_multiple_reservations_same_equipment(self):
        """Multiple approved reservations should sum their quantities."""
        initial_total = equipment_stats()["total_units"]
        eq = Equipment.objects.create(
            name="Sound System",
            category=self.category,
            total_quantity=20,
            unit="units",
        )
        for i in range(3):
            org = Organization.objects.create(
                organization_name=f"Test Org {i}",
                acronym=f"TEST{i}",
                organization_type=Organization.OrganizationType.INTERNAL,
                verification_status=Organization.VerificationStatus.APPROVED,
            )
            reservation = Reservation.objects.create(
                organization_ref=org,
                event_name=f"Test Event {i}",
                facility=self.facility,
                date=date.today(),
                start_time=time(10 + i, 0),
                end_time=time(12 + i, 0),
                status=Reservation.Status.APPROVED,
                requester=self.requester,
            )
            ReservationItem.objects.create(
                reservation=reservation,
                equipment=eq,
                quantity=4,
                returned=False,
            )
        stats = equipment_stats()
        self.assertEqual(stats["total_units"], initial_total + 20)
        self.assertEqual(stats["available_units"], initial_total + 8)  # 20 - 12
        self.assertEqual(stats["reserved_units"], 12)

    def test_partial_availability(self):
        """Equipment with some units reserved should show partial availability."""
        eq = Equipment.objects.create(
            name="Sound System",
            category=self.category,
            total_quantity=10,
            unit="units",
        )
        org = Organization.objects.create(
            organization_name="Test Org",
            acronym="TEST",
            organization_type=Organization.OrganizationType.INTERNAL,
            verification_status=Organization.VerificationStatus.APPROVED,
        )
        reservation = Reservation.objects.create(
            organization_ref=org,
            event_name="Test Event",
            facility=self.facility,
            date=date.today(),
            start_time=time(10, 0),
            end_time=time(12, 0),
            status=Reservation.Status.APPROVED,
            requester=self.requester,
        )
        ReservationItem.objects.create(
            reservation=reservation,
            equipment=eq,
            quantity=4,
            returned=False,
        )
        avail = equipment_availability(eq)
        self.assertEqual(avail["total"], 10)
        self.assertEqual(avail["available"], 6)
        self.assertEqual(avail["reserved"], 4)
        self.assertEqual(avail["status"], "PARTIALLY_AVAILABLE")

    def test_equipment_under_maintenance(self):
        """Equipment under maintenance should have reduced availability."""
        initial_total = equipment_stats()["total_units"]
        eq = Equipment.objects.create(
            name="Sound System",
            category=self.category,
            total_quantity=10,
            unit="units",
        )
        MaintenanceRecord.objects.create(
            equipment=eq,
            quantity=3,
            issue_type=MaintenanceRecord.IssueType.MAINTENANCE,
            description="Test maintenance",
            reported_by=self.requester,
            status=MaintenanceRecord.Status.OPEN,
        )
        stats = equipment_stats()
        self.assertEqual(stats["total_units"], initial_total + 10)
        self.assertEqual(stats["available_units"], initial_total + 7)  # 10 - 3
        self.assertEqual(stats["under_maintenance_units"], 3)

    def test_damaged_equipment(self):
        """Damaged equipment should be tracked but still available if status is AVAILABLE."""
        initial_total = equipment_stats()["total_units"]
        initial_damaged = equipment_stats()["damaged_records"]
        eq = Equipment.objects.create(
            name="Sound System",
            category=self.category,
            total_quantity=10,
            unit="units",
            condition=Equipment.Condition.DAMAGED,
        )
        stats = equipment_stats()
        self.assertEqual(stats["total_units"], initial_total + 10)
        self.assertEqual(stats["available_units"], initial_total + 10)  # Still available if status is AVAILABLE
        self.assertEqual(stats["damaged_records"], initial_damaged + 1)

    def test_overlapping_reservation_dates(self):
        """Overlapping reservations on different dates should both count."""
        initial_total = equipment_stats()["total_units"]
        eq = Equipment.objects.create(
            name="Sound System",
            category=self.category,
            total_quantity=10,
            unit="units",
        )
        # Reservation for today
        org1 = Organization.objects.create(
            organization_name="Test Org",
            acronym="TEST1",
            organization_type=Organization.OrganizationType.INTERNAL,
            verification_status=Organization.VerificationStatus.APPROVED,
        )
        today_res = Reservation.objects.create(
            organization_ref=org1,
            event_name="Today Event",
            facility=self.facility,
            date=date.today(),
            start_time=time(10, 0),
            end_time=time(12, 0),
            status=Reservation.Status.APPROVED,
            requester=self.requester,
        )
        ReservationItem.objects.create(
            reservation=today_res,
            equipment=eq,
            quantity=5,
            returned=False,
        )
        # Reservation for tomorrow
        org2 = Organization.objects.create(
            organization_name="Test Org2",
            acronym="TEST2",
            organization_type=Organization.OrganizationType.INTERNAL,
            verification_status=Organization.VerificationStatus.APPROVED,
        )
        tomorrow = date.today().toordinal() + 1
        tomorrow_res = Reservation.objects.create(
            organization_ref=org2,
            event_name="Tomorrow Event",
            facility=self.facility,
            date=date.fromordinal(tomorrow),
            start_time=time(10, 0),
            end_time=time(12, 0),
            status=Reservation.Status.APPROVED,
            requester=self.requester,
        )
        ReservationItem.objects.create(
            reservation=tomorrow_res,
            equipment=eq,
            quantity=5,
            returned=False,
        )
        stats = equipment_stats()
        # Both reservations count for total inventory planning
        self.assertEqual(stats["total_units"], initial_total + 10)
        self.assertEqual(stats["reserved_units"], 10)  # Capped at total
        self.assertEqual(stats["available_units"], initial_total)  # 0 for this equipment

    def test_zero_available_quantity(self):
        """Equipment with zero available should show RESERVED status, not UNAVAILABLE."""
        eq = Equipment.objects.create(
            name="Sound System",
            category=self.category,
            total_quantity=5,
            unit="units",
        )
        org = Organization.objects.create(
            organization_name="Test Org",
            acronym="TEST",
            organization_type=Organization.OrganizationType.INTERNAL,
            verification_status=Organization.VerificationStatus.APPROVED,
        )
        reservation = Reservation.objects.create(
            organization_ref=org,
            event_name="Test Event",
            facility=self.facility,
            date=date.today(),
            start_time=time(10, 0),
            end_time=time(12, 0),
            status=Reservation.Status.APPROVED,
            requester=self.requester,
        )
        ReservationItem.objects.create(
            reservation=reservation,
            equipment=eq,
            quantity=5,
            returned=False,
        )
        avail = equipment_availability(eq)
        self.assertEqual(avail["available"], 0)
        self.assertEqual(avail["status"], "RESERVED")  # Not UNAVAILABLE

    def test_consistency_between_summary_and_table(self):
        """Summary stats should match individual equipment availability."""
        initial_total = equipment_stats()["total_units"]
        eq1 = Equipment.objects.create(
            name="Sound System 1",
            category=self.category,
            total_quantity=10,
            unit="units",
        )
        eq2 = Equipment.objects.create(
            name="Sound System 2",
            category=self.category,
            total_quantity=5,
            unit="units",
        )
        # Reserve 3 from eq1, 2 from eq2
        org = Organization.objects.create(
            organization_name="Test Org",
            acronym="TEST",
            organization_type=Organization.OrganizationType.INTERNAL,
            verification_status=Organization.VerificationStatus.APPROVED,
        )
        for eq, qty in [(eq1, 3), (eq2, 2)]:
            reservation = Reservation.objects.create(
                organization_ref=org,
                event_name="Test Event",
                facility=self.facility,
                date=date.today(),
                start_time=time(10, 0),
                end_time=time(12, 0),
                status=Reservation.Status.APPROVED,
                requester=self.requester,
            )
            ReservationItem.objects.create(
                reservation=reservation,
                equipment=eq,
                quantity=qty,
                returned=False,
            )
        stats = equipment_stats()
        # Check consistency
        self.assertEqual(stats["total_units"], initial_total + 15)
        self.assertEqual(stats["reserved_units"], 5)
        self.assertEqual(stats["available_units"], initial_total + 10)

        # Verify per-equipment matches
        avail1 = equipment_availability(eq1)
        avail2 = equipment_availability(eq2)
        self.assertEqual(avail1["available"], 7)
        self.assertEqual(avail2["available"], 3)
        self.assertEqual(avail1["available"] + avail2["available"], stats["available_units"] - initial_total)

    def test_reservation_breakdown_endpoint(self):
        """Reservation breakdown should show contributing reservations."""
        eq = Equipment.objects.create(
            name="Sound System",
            category=self.category,
            total_quantity=10,
            unit="units",
        )
        # Create two reservations
        for i in range(2):
            org = Organization.objects.create(
                organization_name=f"Test Org {i}",
                acronym=f"TEST{i}",
                organization_type=Organization.OrganizationType.INTERNAL,
                verification_status=Organization.VerificationStatus.APPROVED,
            )
            reservation = Reservation.objects.create(
                organization_ref=org,
                event_name=f"Test Event {i}",
                facility=self.facility,
                date=date.today(),
                start_time=time(10 + i, 0),
                end_time=time(12 + i, 0),
                status=Reservation.Status.APPROVED,
                requester=self.requester,
            )
            ReservationItem.objects.create(
                reservation=reservation,
                equipment=eq,
                quantity=3,
                returned=False,
            )
        self._auth(self.requester)
        response = self.client.get(f"/api/equipment/{eq.id}/reservation_breakdown/")
        self.assertEqual(response.status_code, 200)
        breakdown = response.json()
        self.assertEqual(len(breakdown), 2)
        self.assertEqual(sum(item["quantity"] for item in breakdown), 6)

    # Equipment image: upload, validation, and cleanup
    # ------------------------------------------------------------------

    def test_admin_can_create_equipment_with_image(self):
        self._auth(self.admin)
        response = self.client.post(
            "/api/equipment/",
            {
                **self._payload(),
                "image": _png(),
            },
            format="multipart",
        )
        self.assertEqual(response.status_code, 201, response.content)
        body = response.json()
        self.assertIn("image", body)
        self.assertTrue(body["image"].endswith(".png"), body["image"])
        self.assertTrue(
            Equipment.objects.filter(pk=body["id"], image__isnull=False).exists()
        )

    def test_admin_can_replace_equipment_image(self):
        self._auth(self.admin)
        item = Equipment.objects.create(
            name="Sound System", category=self.category, image=_png()
        )
        saved_name = item.image.name

        response = self.client.patch(
            f"/api/equipment/{item.id}/",
            {"image": _jpeg()},
            format="multipart",
        )
        self.assertEqual(response.status_code, 200, response.content)
        item.refresh_from_db()
        self.assertTrue(item.image.name.endswith(".jpg"))
        self.assertNotEqual(item.image.name, saved_name)

        # The old file should be removed from storage.
        self.assertFalse(item.image.storage.exists(saved_name))

    def test_admin_can_remove_equipment_image(self):
        self._auth(self.admin)
        item = Equipment.objects.create(
            name="Sound System", category=self.category, image=_png()
        )
        saved_name = item.image.name

        # Removing an image must clear the field and delete the stored file.
        response = self.client.patch(
            f"/api/equipment/{item.id}/", {"image": None}, format="json"
        )
        self.assertEqual(response.status_code, 200, response.content)
        item.refresh_from_db()
        self.assertEqual(item.image.name, '')
        self.assertFalse(item.image.storage.exists(saved_name))

    def test_invalid_image_type_is_rejected(self):
        self._auth(self.admin)
        gif = ContentFile(b"not an image", name="sound-system.gif")
        gif.content_type = "image/gif"

        response = self.client.post(
            "/api/equipment/",
            {
                **self._payload(),
                "image": gif,
            },
            format="multipart",
        )
        self.assertEqual(response.status_code, 400, response.content)
        error = response.json()["image"][0]
        self.assertIn("JPG, PNG, or WEBP", error)

    def test_image_larger_than_5_mb_is_rejected(self):
        self._auth(self.admin)
        giant = ContentFile(b"x" * (MAX_SIZE + 1), name="giant.png")
        giant.content_type = PNG

        response = self.client.post(
            "/api/equipment/",
            {
                **self._payload(),
                "image": giant,
            },
            format="multipart",
        )
        self.assertEqual(response.status_code, 400, response.content)
        error = response.json()["image"][0]
        self.assertIn("smaller than 5 MB", error)

    def test_image_exactly_5_mb_is_accepted(self):
        self._auth(self.admin)
        at_limit = _png_at_size(MAX_SIZE)
        at_limit.content_type = PNG
        self.assertEqual(at_limit.size, MAX_SIZE)

        response = self.client.post(
            "/api/equipment/",
            {
                **self._payload(),
                "image": at_limit,
            },
            format="multipart",
        )
        self.assertEqual(response.status_code, 201, response.content)
        self.assertTrue(Equipment.objects.filter(image__isnull=False).exists())

    def test_archived_equipment_keeps_its_image(self):
        self._auth(self.admin)
        item = Equipment.objects.create(
            name="Kept", category=self.category, image=_png()
        )
        saved_name = item.image.name

        # Equipment with history is archived (not deleted), so its image must stay.
        reservation = Reservation.objects.create(
            requester=self.requester,
            event_name="History",
            facility=self.facility,
            date=date(2026, 9, 14),
            start_time=time(9, 0),
            end_time=time(11, 0),
            status=Reservation.Status.APPROVED,
        )
        ReservationItem.objects.create(
            reservation=reservation,
            equipment=item,
            quantity=1,
        )

        response = self.client.delete(f"/api/equipment/{item.id}/")
        self.assertEqual(response.status_code, 200, response.content)
        self.assertTrue(response.json()["archived"])
        item.refresh_from_db()
        self.assertFalse(item.is_active)
        self.assertTrue(item.image.name.endswith(".png"))
        self.assertTrue(item.image.storage.exists(saved_name))

    def test_deleted_equipment_without_history_removes_its_image(self):
        self._auth(self.admin)
        item = Equipment.objects.create(
            name="Fresh", category=self.category, image=_png()
        )
        saved_name = item.image.name

        with self.captureOnCommitCallbacks(execute=True):
            response = self.client.delete(f"/api/equipment/{item.id}/")
        self.assertEqual(response.status_code, 204, response.content)
        self.assertFalse(Equipment.objects.filter(pk=item.id).exists())
        # The model instance still references the old path, but the file must be gone.
        self.assertFalse(item.image.storage.exists(saved_name))

    def test_deleted_equipment_keeps_an_image_referenced_by_another_record(self):
        self._auth(self.admin)
        item = Equipment.objects.create(
            name="Shared image source", category=self.category, image=_png()
        )
        saved_name = item.image.name
        other = Equipment.objects.create(
            name="Shared image reference", category=self.category, image=saved_name
        )

        with self.captureOnCommitCallbacks(execute=True):
            response = self.client.delete(f"/api/equipment/{item.id}/")

        self.assertEqual(response.status_code, 204, response.content)
        self.assertTrue(other.image.storage.exists(saved_name))

        with self.captureOnCommitCallbacks(execute=True):
            response = self.client.delete(f"/api/equipment/{other.id}/")

        self.assertEqual(response.status_code, 204, response.content)
        self.assertFalse(other.image.storage.exists(saved_name))


class EquipmentGalleryApiTests(TestCase):
    """Multiple images per equipment item: upload, ordering, primary, delete."""

    def setUp(self):
        self.client = APIClient()
        self.admin = User.objects.create_user(
            username="gallery-admin", password="pass12345", role=User.Role.ADMIN
        )
        self.requester = User.objects.create_user(
            username="gallery-requester", password="pass12345", role=User.Role.REQUESTER
        )
        self.category = EquipmentCategory.objects.create(name="Signage")
        self.item = Equipment.objects.create(
            name="Event Signage Stand", category=self.category
        )
        self._auth(self.admin)

    def _auth(self, user):
        self.client.force_authenticate(user)

    def _upload(self, files, equipment=None):
        """POST files the way the admin form does: one `images` key per file."""
        target = equipment or self.item
        return self.client.post(
            f"/api/equipment/{target.id}/images/",
            {"images": files},
            format="multipart",
        )

    def _gallery(self, equipment=None):
        target = equipment or self.item
        response = self.client.get(f"/api/equipment/{target.id}/images/")
        self.assertEqual(response.status_code, 200, response.content)
        return response.json()["images"]

    # ------------------------------------------------------------------
    # Upload
    # ------------------------------------------------------------------

    def test_upload_single_image_creates_primary_entry(self):
        response = self._upload([_png()])
        self.assertEqual(response.status_code, 201, response.content)
        created = response.json()["images"]
        self.assertEqual(len(created), 1)
        self.assertTrue(created[0]["is_primary"])
        self.assertEqual(created[0]["display_order"], 0)
        self.assertTrue(created[0]["url"].startswith("http"), created[0]["url"])
        self.assertIn("/media/equipment/", created[0]["url"])
        self.assertEqual(EquipmentImage.objects.filter(equipment=self.item).count(), 1)

    def test_upload_multiple_images_in_one_request_keeps_order(self):
        response = self._upload([_png(), _jpeg(), _webp()])
        self.assertEqual(response.status_code, 201, response.content)
        created = response.json()["images"]
        self.assertEqual(len(created), 3)
        self.assertEqual(
            [image["display_order"] for image in created], [0, 1, 2]
        )
        # Only the first image of an empty gallery is primary.
        self.assertEqual(
            [image["is_primary"] for image in created], [True, False, False]
        )

    def test_second_upload_appends_and_keeps_existing_primary(self):
        self._upload([_png()])
        primary_id = EquipmentImage.objects.get(equipment=self.item, is_primary=True).id

        response = self._upload([_jpeg()])
        self.assertEqual(response.status_code, 201, response.content)
        self.assertFalse(response.json()["images"][0]["is_primary"])

        gallery = self._gallery()
        self.assertEqual(len(gallery), 2)
        self.assertTrue(gallery[0]["is_primary"])
        self.assertEqual(gallery[0]["id"], primary_id)
        self.assertEqual([image["display_order"] for image in gallery], [0, 1])

    def test_upload_without_files_is_rejected(self):
        response = self.client.post(
            f"/api/equipment/{self.item.id}/images/", {}, format="multipart"
        )
        self.assertEqual(response.status_code, 400, response.content)
        self.assertIn("images", response.json())

    def test_upload_rejects_unsupported_type(self):
        gif = ContentFile(b"not an image", name="signage.gif")
        gif.content_type = "image/gif"
        response = self._upload([gif])
        self.assertEqual(response.status_code, 400, response.content)
        self.assertIn("JPG, PNG, or WEBP", response.json()["images"][0])
        self.assertEqual(EquipmentImage.objects.filter(equipment=self.item).count(), 0)

    def test_upload_rejects_oversized_image(self):
        data = BytesIO()
        PilImage.new("RGB", (4, 4), color=(0, 0, 0)).save(data, format="PNG")
        giant = ContentFile(data.getvalue() + b"0" * (MAX_SIZE + 1), name="huge.png")
        giant.content_type = PNG
        response = self._upload([giant])
        self.assertEqual(response.status_code, 400, response.content)
        self.assertIn("smaller than 5 MB", response.json()["images"][0])

    def test_upload_rejects_a_non_image_with_an_image_extension(self):
        fake = ContentFile(b"definitely not a jpeg", name="fake.jpg")
        fake.content_type = JPEG
        response = self._upload([fake])
        self.assertEqual(response.status_code, 400, response.content)
        self.assertIn("could not be read as an image", response.json()["images"][0])

    # ------------------------------------------------------------------
    # Ordering and primary
    # ------------------------------------------------------------------

    def test_primary_image_is_returned_first(self):
        self._upload([_png(), _jpeg()])
        first, second = list(EquipmentImage.objects.filter(equipment=self.item).order_by("id"))

        response = self.client.post(
            f"/api/equipment/{self.item.id}/images/{second.id}/primary/"
        )
        self.assertEqual(response.status_code, 200, response.content)
        gallery = response.json()["images"]
        self.assertEqual(gallery[0]["id"], second.id)
        self.assertEqual(
            EquipmentImage.objects.filter(equipment=self.item, is_primary=True).count(), 1
        )
        self.assertFalse(
            EquipmentImage.objects.get(pk=first.id).is_primary
        )

    def test_reorder_sets_display_order(self):
        self._upload([_png(), _jpeg(), _webp()])
        images = list(EquipmentImage.objects.filter(equipment=self.item).order_by("id"))
        ids = [image.id for image in images]

        # Reverse everything; the primary is pinned first by the API ordering.
        response = self.client.post(
            f"/api/equipment/{self.item.id}/images/order/",
            {"order": list(reversed(ids))},
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.content)
        # display_order follows the request exactly...
        self.assertEqual(
            list(
                EquipmentImage.objects.filter(equipment=self.item)
                .order_by("display_order")
                .values_list("id", flat=True)
            ),
            list(reversed(ids)),
        )
        # ...while the API still pins the primary image (ids[0], now order 2)
        # in front of the rest, which keep their relative order.
        self.assertEqual(
            [image["id"] for image in response.json()["images"]],
            [ids[0], ids[2], ids[1]],
        )
        self.assertEqual(
            [image["display_order"] for image in response.json()["images"]],
            [2, 0, 1],
        )
        self.assertEqual(
            list(
                EquipmentImage.objects.filter(equipment=self.item)
                .order_by("display_order")
                .values_list("id", flat=True)
            ),
            list(reversed(ids)),
        )

    def test_reorder_requires_every_id_exactly_once(self):
        self._upload([_png(), _jpeg()])
        ids = list(EquipmentImage.objects.filter(equipment=self.item).values_list("id", flat=True))
        for bad_order in ([ids[0]], [ids[0], ids[0]], [ids[0], 99999], "nope", ["x"]):
            response = self.client.post(
                f"/api/equipment/{self.item.id}/images/order/",
                {"order": bad_order},
                format="json",
            )
            self.assertEqual(response.status_code, 400, (bad_order, response.content))

    # ------------------------------------------------------------------
    # Delete
    # ------------------------------------------------------------------

    def test_delete_image_removes_row_and_file(self):
        created = self._upload([_png(), _jpeg()]).json()["images"]
        keep_id = created[0]["id"]
        doomed_id = created[1]["id"]
        doomed_name = EquipmentImage.objects.get(pk=doomed_id).image.name
        keep_name = EquipmentImage.objects.get(pk=keep_id).image.name
        storage = EquipmentImage.objects.get(pk=doomed_id).image.storage

        response = self.client.delete(
            f"/api/equipment/{self.item.id}/images/{doomed_id}/"
        )
        self.assertEqual(response.status_code, 200, response.content)
        gallery = response.json()["images"]
        self.assertEqual([image["id"] for image in gallery], [keep_id])
        self.assertFalse(EquipmentImage.objects.filter(pk=doomed_id).exists())
        self.assertFalse(storage.exists(doomed_name))
        self.assertTrue(storage.exists(keep_name))

    def test_delete_primary_promotes_the_next_image(self):
        created = self._upload([_png(), _jpeg(), _webp()]).json()["images"]
        primary_id = created[0]["id"]
        next_id = created[1]["id"]

        response = self.client.delete(
            f"/api/equipment/{self.item.id}/images/{primary_id}/"
        )
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(response.json()["images"][0]["id"], next_id)
        self.assertTrue(response.json()["images"][0]["is_primary"])
        self.assertEqual(
            EquipmentImage.objects.filter(equipment=self.item, is_primary=True).count(), 1
        )

    def test_emptying_the_gallery_clears_the_legacy_image(self):
        """A deleted legacy picture must not reappear through the fallback."""
        self.item.image = _png()
        self.item.save()
        self.item.refresh_from_db()
        legacy_name = self.item.image.name
        legacy_storage = self.item.image.storage

        # The upload adopts the legacy image, so the gallery holds both.
        self._upload([_jpeg()])
        gallery = self._gallery()
        self.assertEqual(len(gallery), 2)
        adopted_id, added_id = gallery[0]["id"], gallery[1]["id"]
        added_name = EquipmentImage.objects.get(pk=added_id).image.name
        added_storage = EquipmentImage.objects.get(pk=added_id).image.storage

        # Deleting the adopted entry clears the legacy field with it.
        response = self.client.delete(
            f"/api/equipment/{self.item.id}/images/{adopted_id}/"
        )
        self.assertEqual(response.status_code, 200, response.content)
        self.item.refresh_from_db()
        self.assertFalse(self.item.image)
        self.assertFalse(legacy_storage.exists(legacy_name))

        # Emptying the gallery for good leaves no images and no file.
        response = self.client.delete(
            f"/api/equipment/{self.item.id}/images/{added_id}/"
        )
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(response.json()["images"], [])
        self.assertFalse(added_storage.exists(added_name))

        # The API must report no images at all, not a resurrected legacy one.
        detail = self.client.get(f"/api/equipment/{self.item.id}/")
        self.assertEqual(detail.json()["images"], [])

    def test_deleting_unknown_image_returns_404(self):
        response = self.client.delete(f"/api/equipment/{self.item.id}/images/99999/")
        self.assertEqual(response.status_code, 404, response.content)

    # ------------------------------------------------------------------
    # Backward compatibility
    # ------------------------------------------------------------------

    def test_legacy_single_image_is_exposed_as_a_gallery_entry(self):
        item = Equipment.objects.create(
            name="Legacy Stand", category=self.category, image=_png()
        )
        detail = self.client.get(f"/api/equipment/{item.id}/")
        self.assertEqual(detail.status_code, 200, detail.content)
        images = detail.json()["images"]
        self.assertEqual(len(images), 1)
        self.assertIsNone(images[0]["id"])
        self.assertTrue(images[0]["is_primary"])
        self.assertTrue(images[0]["url"].startswith("http"))
        # The legacy field itself is untouched.
        self.assertEqual(detail.json()["image"], images[0]["url"])

    def test_equipment_without_images_reports_an_empty_gallery(self):
        self.assertEqual(self._gallery(), [])
        detail = self.client.get(f"/api/equipment/{self.item.id}/")
        self.assertEqual(detail.json()["images"], [])
        self.assertIsNone(detail.json()["image"])

    def test_upload_adopts_a_legacy_image_into_the_gallery(self):
        """A pre-gallery image must not disappear when the first upload lands."""
        self.item.image = _png()
        self.item.save()
        self.item.refresh_from_db()
        legacy_name = self.item.image.name
        legacy_storage = self.item.image.storage

        response = self._upload([_jpeg()])
        self.assertEqual(response.status_code, 201, response.content)

        gallery = self._gallery()
        self.assertEqual(len(gallery), 2)
        # The adopted legacy image stays first and keeps the primary flag.
        self.assertTrue(gallery[0]["is_primary"])
        self.assertTrue(gallery[0]["url"].endswith(legacy_name.split("/")[-1]))
        self.assertTrue(legacy_storage.exists(legacy_name))

    def test_legacy_single_image_upload_still_works(self):
        response = self.client.patch(
            f"/api/equipment/{self.item.id}/", {"image": _jpeg()}, format="multipart"
        )
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(len(response.json()["images"]), 1)
        self.assertIsNone(response.json()["images"][0]["id"])

    def test_editing_notes_does_not_touch_the_gallery(self):
        created = self._upload([_png(), _jpeg()]).json()["images"]
        response = self.client.patch(
            f"/api/equipment/{self.item.id}/",
            {"name": "Event Signage Stand", "category_id": self.category.id, "notes": "Only notes"},
            format="multipart",
        )
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(
            [image["id"] for image in response.json()["images"]],
            [image["id"] for image in created],
        )

    # ------------------------------------------------------------------
    # End-to-end admin workflow
    # ------------------------------------------------------------------

    def test_admin_gallery_workflow_end_to_end(self):
        """The exact request sequence the admin form performs, start to finish."""
        # 1. Create the item with the fields-only multipart body the form sends.
        created = self.client.post(
            "/api/equipment/",
            {
                "name": "Event Signage Stand",
                "category_id": self.category.id,
                "description": "Stand for event signage.",
                "total_quantity": "2",
                "unit": "unit",
                "condition": "GOOD",
                "status": "AVAILABLE",
                "storage_location": "GSU Storage Room",
                "asset_code": "GSU-SGN-001",
                "notes": "",
            },
            format="multipart",
        )
        self.assertEqual(created.status_code, 201, created.content)
        item = Equipment.objects.get(pk=created.json()["id"])
        self.assertEqual(created.json()["images"], [])

        # 2. Upload three images in one action.
        response = self._upload([_png(), _jpeg(), _webp()], equipment=item)
        self.assertEqual(response.status_code, 201, response.content)
        self.assertEqual(len(response.json()["images"]), 3)

        # 3. Add one more in a second action.
        response = self._upload([_png()], equipment=item)
        self.assertEqual(response.status_code, 201, response.content)

        # 4. Reopening the item shows all four, primary first.
        detail = self.client.get(f"/api/equipment/{item.id}/")
        images = detail.json()["images"]
        self.assertEqual(len(images), 4)
        self.assertTrue(images[0]["is_primary"])
        self.assertEqual([image["display_order"] for image in images], [0, 1, 2, 3])

        # 5. Editing other fields must not disturb the gallery.
        response = self.client.patch(
            f"/api/equipment/{item.id}/",
            {
                "name": "Event Signage Stand",
                "category_id": self.category.id,
                "total_quantity": "2",
                "unit": "unit",
                "condition": "GOOD",
                "status": "AVAILABLE",
                "storage_location": "GSU Storage Room",
                "asset_code": "GSU-SGN-001",
                "notes": "Only notes changed",
            },
            format="multipart",
        )
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(
            [image["id"] for image in response.json()["images"]],
            [image["id"] for image in images],
        )

        # 6. Promote the last image.
        last_id = images[-1]["id"]
        response = self.client.post(
            f"/api/equipment/{item.id}/images/{last_id}/primary/"
        )
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(response.json()["images"][0]["id"], last_id)

        # 7. Reorder the survivors (primary stays pinned in front).
        ids = [image["id"] for image in response.json()["images"]]
        order = [ids[0], ids[3], ids[2], ids[1]]
        response = self.client.post(
            f"/api/equipment/{item.id}/images/order/", {"order": order}, format="json"
        )
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual([image["id"] for image in response.json()["images"]], order)

        # 8. Delete one image and confirm its file is gone.
        doomed_id = ids[1]
        doomed = EquipmentImage.objects.get(pk=doomed_id)
        doomed_name, doomed_storage = doomed.image.name, doomed.image.storage
        response = self.client.delete(
            f"/api/equipment/{item.id}/images/{doomed_id}/"
        )
        self.assertEqual(response.status_code, 200, response.content)
        self.assertFalse(doomed_storage.exists(doomed_name))

        # 9. The final state survives a fresh read ("refresh the browser").
        final = self.client.get(f"/api/equipment/{item.id}/").json()["images"]
        self.assertEqual([image["id"] for image in final], [ids[0], ids[3], ids[2]])
        self.assertTrue(final[0]["is_primary"])
        for image in final:
            self.assertTrue(image["url"].startswith("http"))
            self.assertIn("/media/equipment/", image["url"])

    # ------------------------------------------------------------------
    # Permissions
    # ------------------------------------------------------------------

    def test_requester_can_read_but_not_change_the_gallery(self):
        gallery_id = self._upload([_png()]).json()["images"][0]["id"]
        self._auth(self.requester)

        self.assertEqual(self._gallery()[0]["id"], gallery_id)
        self.assertEqual(self._upload([_jpeg()]).status_code, 403)
        self.assertEqual(
            self.client.delete(
                f"/api/equipment/{self.item.id}/images/{gallery_id}/"
            ).status_code,
            403,
        )
        self.assertEqual(
            self.client.post(
                f"/api/equipment/{self.item.id}/images/{gallery_id}/primary/"
            ).status_code,
            403,
        )
        self.assertEqual(
            self.client.post(
                f"/api/equipment/{self.item.id}/images/order/",
                {"order": [gallery_id]},
                format="json",
            ).status_code,
            403,
        )
        self.assertEqual(
            EquipmentImage.objects.filter(equipment=self.item).count(), 1
        )


class EquipmentPriceApiTests(TestCase):
    """The admin-configured equipment price: exposed through the existing
    equipment API, writable only by GSU staff, never negative, and consumed
    by reservation pricing."""

    def setUp(self):
        self.client = APIClient()
        self.admin = User.objects.create_user(
            username="admin", password="pass12345", role=User.Role.ADMIN
        )
        self.requester = User.objects.create_user(
            username="requester", password="pass12345", role=User.Role.REQUESTER
        )
        self.category = EquipmentCategory.objects.create(name="Sound Systems")
        self.sound = Equipment.objects.create(
            name="Portable Sound System", category=self.category, total_quantity=4
        )

    def _auth(self, user):
        self.client.force_authenticate(user)

    def test_create_with_price_returns_configured_price(self):
        self._auth(self.admin)
        response = self.client.post(
            "/api/equipment/",
            {
                "name": "LED Projector",
                "category_id": self.category.id,
                "total_quantity": 2,
                "price": "500.00",
            },
            format="json",
        )
        self.assertEqual(response.status_code, 201, response.content)
        self.assertEqual(response.json()["price"], "500.00")
        self.assertEqual(
            Equipment.objects.get(name="LED Projector").price, 500
        )

    def test_price_defaults_to_zero_when_omitted(self):
        self._auth(self.admin)
        response = self.client.post(
            "/api/equipment/",
            {"name": "Free Item", "category_id": self.category.id, "total_quantity": 1},
            format="json",
        )
        self.assertEqual(response.status_code, 201, response.content)
        self.assertEqual(response.json()["price"], "0.00")

    def test_admin_can_edit_price(self):
        self._auth(self.admin)
        response = self.client.patch(
            f"/api/equipment/{self.sound.id}/", {"price": "1500.00"}, format="json"
        )
        self.assertEqual(response.status_code, 200, response.content)
        self.sound.refresh_from_db()
        self.assertEqual(str(self.sound.price), "1500.00")

    def test_price_is_visible_to_requesters(self):
        self.sound.price = 1000
        self.sound.save(update_fields=["price"])
        self._auth(self.requester)
        response = self.client.get(f"/api/equipment/{self.sound.id}/")
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(response.json()["price"], "1000.00")

    def test_requester_cannot_modify_price(self):
        """Equipment writes are staff-only (IsGsoStaffOrReadOnly), so a
        requester cannot change a price through the API at all."""
        self._auth(self.requester)
        response = self.client.patch(
            f"/api/equipment/{self.sound.id}/", {"price": "0.00"}, format="json"
        )
        self.assertEqual(response.status_code, 403, response.content)
        self.sound.refresh_from_db()
        self.assertEqual(str(self.sound.price), "0.00")

    def test_negative_price_rejected(self):
        self._auth(self.admin)
        response = self.client.patch(
            f"/api/equipment/{self.sound.id}/", {"price": "-5.00"}, format="json"
        )
        self.assertEqual(response.status_code, 400, response.content)
        self.assertIn("price", response.json())
        self.sound.refresh_from_db()
        self.assertEqual(str(self.sound.price), "0.00")


class EquipmentUnitApiTests(TestCase):
    """The equipment unit field is a controlled vocabulary: exactly
    unit/piece/set/pair/box, validated by the API, with every pre-existing
    record (all "unit") still working untouched."""

    def setUp(self):
        self.client = APIClient()
        self.admin = User.objects.create_user(
            username="admin", password="pass12345", role=User.Role.ADMIN
        )
        self.category = EquipmentCategory.objects.create(name="Audio")

    def _auth(self, user):
        self.client.force_authenticate(user)

    def _create(self, **overrides):
        self._auth(self.admin)
        payload = {"name": "Mic", "category_id": self.category.id, "total_quantity": 1}
        payload.update(overrides)
        return self.client.post("/api/equipment/", payload, format="json")

    def test_all_five_units_accepted(self):
        for unit in ("unit", "piece", "set", "pair", "box"):
            response = self._create(unit=unit, name=f"Mic {unit}")
            self.assertEqual(response.status_code, 201, response.content)
            self.assertEqual(response.json()["unit"], unit)

    def test_omitted_unit_defaults_to_unit(self):
        response = self._create()
        self.assertEqual(response.status_code, 201, response.content)
        self.assertEqual(response.json()["unit"], "unit")

    def test_invalid_unit_rejected_by_api(self):
        for bogus in ("pcs", "baskets", "kilogram", "UNIT", ""):
            response = self._create(unit=bogus, name=f"Bad {bogus or 'empty'}")
            self.assertEqual(response.status_code, 400, response.content)
            self.assertIn("unit", response.json())

    def test_invalid_unit_on_update_rejected(self):
        item = Equipment.objects.create(
            name="Speaker", category=self.category, unit="set"
        )
        self._auth(self.admin)
        response = self.client.patch(
            f"/api/equipment/{item.id}/", {"unit": "containers"}, format="json"
        )
        self.assertEqual(response.status_code, 400, response.content)
        item.refresh_from_db()
        self.assertEqual(item.unit, "set")

    def test_edit_persists_chosen_unit(self):
        response = self._create(unit="pair", name="Stereo Headphones")
        item_id = response.json()["id"]
        response = self.client.get(f"/api/equipment/{item_id}/")
        self.assertEqual(response.json()["unit"], "pair")

    def test_legacy_free_text_still_readable(self):
        """A record created before the controlled vocabulary (raw value stored
        by the old free-text field) still serializes — it is never silently
        rewritten; only new writes are validated."""
        item = Equipment.objects.all().create(
            name="Legacy Item", category=self.category, unit="pcs"
        )
        self._auth(self.admin)
        response = self.client.get(f"/api/equipment/{item.id}/")
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(response.json()["unit"], "pcs")


class EquipmentIssueReportApiTests(TestCase):
    """Requesters report equipment issues through
    ``POST /api/equipment/{id}/report_issue/``.

    Reporting is the ONLY maintenance write a requester may perform: the
    record is attributed to the caller and drives the same availability
    reconciliation as a staff-created one, while resolving records and
    marking units under maintenance stay staff-only.
    """

    def setUp(self):
        self.client = APIClient()
        self.admin = User.objects.create_user(
            username="issue-admin", password="pass12345", role=User.Role.ADMIN
        )
        self.requester = User.objects.create_user(
            username="issue-requester", password="pass12345", role=User.Role.REQUESTER
        )
        self.other = User.objects.create_user(
            username="issue-other", password="pass12345", role=User.Role.REQUESTER
        )
        self.category = EquipmentCategory.objects.create(name="Power")
        self.cord = Equipment.objects.create(
            name="Extension Cord (50 ft)",
            category=self.category,
            total_quantity=4,
            asset_code="GSU-PWR-011",
        )

    def _auth(self, user):
        self.client.force_authenticate(user)

    def _report(self, equipment=None, **overrides):
        target = equipment or self.cord
        payload = dict(
            equipment=target.id,
            issue_type=MaintenanceRecord.IssueType.MISSING,
            description="Missing item after the event.",
            quantity="1",
        )
        payload.update(overrides)
        return self.client.post(
            f"/api/equipment/{target.id}/report_issue/", payload, format="multipart"
        )

    def test_requester_can_report_issue_without_photo(self):
        self._auth(self.requester)
        response = self._report()
        self.assertEqual(response.status_code, 201, response.content)
        body = response.json()
        self.assertEqual(body["equipment"], self.cord.id)
        self.assertEqual(body["issue_type"], "MISSING")
        self.assertEqual(body["description"], "Missing item after the event.")
        self.assertEqual(body["reported_by"], self.requester.id)
        self.assertEqual(body["status"], "OPEN")

        record = MaintenanceRecord.objects.get(pk=body["id"])
        self.assertEqual(record.equipment_id, self.cord.id)
        self.assertEqual(record.reported_by_id, self.requester.id)
        self.assertEqual(
            MaintenanceRecord.objects.filter(equipment=self.cord).count(), 1
        )

    def test_requester_can_report_issue_with_photo(self):
        self._auth(self.requester)
        response = self._report(photo=_png())
        self.assertEqual(response.status_code, 201, response.content)
        record = MaintenanceRecord.objects.get(pk=response.json()["id"])
        self.assertTrue(record.photo.name.endswith(".png"), record.photo.name)

    def test_every_supported_issue_type_is_accepted(self):
        # A distinct item per type: the one-open-report rule would otherwise
        # reject the second report for the same equipment.
        self._auth(self.requester)
        for index, issue_type in enumerate(
            ("DAMAGE", "MISSING", "MALFUNCTION", "MAINTENANCE")
        ):
            target = Equipment.objects.create(
                name=f"Item {index}",
                category=self.category,
                total_quantity=1,
            )
            response = self._report(
                equipment=target,
                issue_type=issue_type,
                description=f"Issue {issue_type}",
            )
            self.assertEqual(response.status_code, 201, (issue_type, response.content))
            self.assertEqual(response.json()["issue_type"], issue_type)

    def test_empty_description_is_allowed(self):
        self._auth(self.requester)
        response = self._report(description="")
        self.assertEqual(response.status_code, 201, response.content)
        self.assertEqual(response.json()["description"], "")

    def test_invalid_issue_type_is_rejected(self):
        self._auth(self.requester)
        response = self._report(issue_type="EXPLODED")
        self.assertEqual(response.status_code, 400, response.content)
        self.assertIn("issue_type", response.json())
        self.assertFalse(MaintenanceRecord.objects.filter(equipment=self.cord).exists())

    def test_unsupported_photo_type_is_rejected(self):
        self._auth(self.requester)
        gif = ContentFile(b"definitely not a png", name="issue.gif")
        gif.content_type = "image/gif"
        response = self._report(photo=gif)
        self.assertEqual(response.status_code, 400, response.content)
        self.assertIn("photo", response.json())
        self.assertIn("JPG, PNG, or WEBP", response.json()["photo"][0])
        self.assertFalse(MaintenanceRecord.objects.filter(equipment=self.cord).exists())

    def test_unauthenticated_report_is_rejected(self):
        response = self._report()
        self.assertIn(response.status_code, (401, 403), response.content)
        self.assertFalse(MaintenanceRecord.objects.filter(equipment=self.cord).exists())

    def test_report_for_unknown_equipment_returns_404(self):
        self._auth(self.requester)
        response = self.client.post(
            "/api/equipment/999999/report_issue/",
            {"issue_type": "DAMAGE", "description": "x", "quantity": "1"},
            format="multipart",
        )
        self.assertEqual(response.status_code, 404, response.content)

    def test_report_is_stored_once(self):
        self._auth(self.requester)
        self._report()
        self.assertEqual(
            MaintenanceRecord.objects.filter(equipment=self.cord).count(), 1
        )

    def test_requester_cannot_resolve_or_mark_maintenance(self):
        """Reporting is allowed; the administrative maintenance actions are not."""
        self._auth(self.requester)
        created = self._report().json()
        self.assertEqual(
            self.client.post(
                f"/api/maintenance/{created['id']}/resolve/", {}, format="json"
            ).status_code,
            403,
        )
        self.assertEqual(
            self.client.post(
                f"/api/equipment/{self.cord.id}/maintenance/",
                {"quantity": 1},
                format="json",
            ).status_code,
            403,
        )

    def test_staff_can_still_report(self):
        self._auth(self.admin)
        response = self._report()
        self.assertEqual(response.status_code, 201, response.content)
        self.assertEqual(response.json()["reported_by"], self.admin.id)

    # ------------------------------------------------------------------
    # Duplicate prevention
    # ------------------------------------------------------------------

    def test_second_report_is_rejected_while_the_first_is_open(self):
        self._auth(self.requester)
        first = self._report()
        self.assertEqual(first.status_code, 201, first.content)

        second = self._report(description="A second, duplicate report.")
        self.assertEqual(second.status_code, 400, second.content)
        body = second.json()
        self.assertEqual(body["code"], "duplicate_open_report")
        self.assertEqual(body["report_id"], first.json()["id"])
        self.assertIn("Edit that report", body["detail"])

        self.assertEqual(
            MaintenanceRecord.objects.filter(
                equipment=self.cord,
                reported_by=self.requester,
                status=MaintenanceRecord.Status.OPEN,
            ).count(),
            1,
        )

    def test_repeated_submissions_do_not_create_duplicates(self):
        """Clicking submit repeatedly must yield exactly one report."""
        self._auth(self.requester)
        statuses = [self._report().status_code for _ in range(3)]
        self.assertEqual(statuses.count(201), 1, statuses)
        self.assertEqual(statuses.count(400), 2, statuses)
        self.assertEqual(
            MaintenanceRecord.objects.filter(
                equipment=self.cord, reported_by=self.requester
            ).count(),
            1,
        )

    def test_new_report_is_allowed_after_the_previous_one_is_resolved(self):
        self._auth(self.requester)
        first = self._report().json()
        self.assertEqual(self._report().status_code, 400)

        self._auth(self.admin)
        resolved = self.client.post(
            f"/api/maintenance/{first['id']}/resolve/", {}, format="json"
        )
        self.assertEqual(resolved.status_code, 200, resolved.content)

        self._auth(self.requester)
        second = self._report(description="It broke again after the repair.")
        self.assertEqual(second.status_code, 201, second.content)
        self.assertNotEqual(second.json()["id"], first["id"])
        self.assertEqual(
            MaintenanceRecord.objects.filter(equipment=self.cord).count(), 2
        )

    def test_different_requesters_can_report_the_same_equipment(self):
        self._auth(self.requester)
        self.assertEqual(self._report().status_code, 201)
        self._auth(self.other)
        response = self._report(description="A different reporter sees the same fault.")
        self.assertEqual(response.status_code, 201, response.content)
        self.assertEqual(
            MaintenanceRecord.objects.filter(
                equipment=self.cord, status=MaintenanceRecord.Status.OPEN
            ).count(),
            2,
        )

    def test_database_rejects_a_duplicate_open_report_but_not_after_resolution(self):
        """The partial unique constraint is the concurrency backstop."""
        first = MaintenanceRecord.objects.create(
            equipment=self.cord,
            reported_by=self.requester,
            issue_type=MaintenanceRecord.IssueType.DAMAGE,
            status=MaintenanceRecord.Status.OPEN,
        )
        with self.assertRaises(IntegrityError):
            with transaction.atomic():
                MaintenanceRecord.objects.create(
                    equipment=self.cord,
                    reported_by=self.requester,
                    issue_type=MaintenanceRecord.IssueType.MISSING,
                    status=MaintenanceRecord.Status.OPEN,
                )

        # A resolved report no longer blocks a new one (partial constraint).
        first.status = MaintenanceRecord.Status.RESOLVED
        first.save(update_fields=["status"])
        MaintenanceRecord.objects.create(
            equipment=self.cord,
            reported_by=self.requester,
            issue_type=MaintenanceRecord.IssueType.MAINTENANCE,
            status=MaintenanceRecord.Status.OPEN,
        )
        self.assertEqual(
            MaintenanceRecord.objects.filter(
                equipment=self.cord,
                reported_by=self.requester,
                status=MaintenanceRecord.Status.OPEN,
            ).count(),
            1,
        )

    # ------------------------------------------------------------------
    # Editing the existing report
    # ------------------------------------------------------------------

    def _edit(self, record_id, **overrides):
        payload = {
            "issue_type": MaintenanceRecord.IssueType.MALFUNCTION,
            "description": "Updated: the plug now sparks.",
        }
        payload.update(overrides)
        return self.client.patch(
            f"/api/maintenance/{record_id}/edit/", payload, format="multipart"
        )

    def test_requester_can_edit_their_open_report(self):
        self._auth(self.requester)
        created = self._report(
            issue_type="DAMAGE", description="Cracked casing."
        ).json()

        response = self._edit(
            created["id"], description="Cracked casing, and it now smokes."
        )
        self.assertEqual(response.status_code, 200, response.content)
        body = response.json()
        self.assertEqual(body["id"], created["id"])
        self.assertEqual(body["description"], "Cracked casing, and it now smokes.")
        self.assertEqual(body["issue_type"], "MALFUNCTION")
        self.assertEqual(body["reported_by"], self.requester.id)
        self.assertEqual(body["equipment"], self.cord.id)
        self.assertEqual(body["created_at"], created["created_at"])

    def test_editing_keeps_the_same_record_and_does_not_add_one(self):
        self._auth(self.requester)
        created = self._report().json()
        response = self._edit(created["id"])
        self.assertEqual(response.status_code, 200, response.content)

        self.assertEqual(
            MaintenanceRecord.objects.filter(
                equipment=self.cord, reported_by=self.requester
            ).count(),
            1,
        )
        record = MaintenanceRecord.objects.get(pk=created["id"])
        self.assertEqual(record.description, "Updated: the plug now sparks.")
        self.assertEqual(record.status, MaintenanceRecord.Status.OPEN)

    def test_editing_can_replace_the_photo(self):
        self._auth(self.requester)
        created = self._report(photo=_png()).json()
        response = self._edit(created["id"], photo=_png())
        self.assertEqual(response.status_code, 200, response.content)
        record = MaintenanceRecord.objects.get(pk=created["id"])
        self.assertTrue(record.photo.name.endswith(".png"), record.photo.name)

    def test_requester_cannot_edit_another_users_report(self):
        self._auth(self.requester)
        created = self._report().json()

        self._auth(self.other)
        response = self._edit(created["id"], description="Hijacked report.")
        self.assertEqual(response.status_code, 403, response.content)

        record = MaintenanceRecord.objects.get(pk=created["id"])
        self.assertEqual(record.description, "Missing item after the event.")
        self.assertEqual(record.reported_by_id, self.requester.id)

    def test_a_resolved_report_can_no_longer_be_edited(self):
        self._auth(self.requester)
        created = self._report().json()
        self._auth(self.admin)
        self.client.post(
            f"/api/maintenance/{created['id']}/resolve/", {}, format="json"
        )

        self._auth(self.requester)
        response = self._edit(created["id"], description="Too late.")
        self.assertEqual(response.status_code, 400, response.content)
        self.assertIn("resolved", response.json()["detail"].lower())

    def test_edit_cannot_reassign_equipment_or_reporter(self):
        """Equipment/reporter come from the record, never from the payload."""
        self._auth(self.requester)
        created = self._report().json()
        target = Equipment.objects.create(
            name="Other item", category=self.category, total_quantity=1
        )

        response = self._edit(
            created["id"], equipment=target.id, reported_by=self.other.id
        )
        self.assertEqual(response.status_code, 200, response.content)
        record = MaintenanceRecord.objects.get(pk=created["id"])
        self.assertEqual(record.equipment_id, self.cord.id)
        self.assertEqual(record.reported_by_id, self.requester.id)
        self.assertFalse(
            MaintenanceRecord.objects.filter(equipment=target).exists()
        )

    def test_edit_validates_issue_type_and_photo(self):
        self._auth(self.requester)
        created = self._report().json()

        bad_type = self._edit(created["id"], issue_type="EXPLODED")
        self.assertEqual(bad_type.status_code, 400, bad_type.content)
        self.assertIn("issue_type", bad_type.json())

        gif = ContentFile(b"definitely not a png", name="edit.gif")
        gif.content_type = "image/gif"
        bad_photo = self._edit(created["id"], photo=gif)
        self.assertEqual(bad_photo.status_code, 400, bad_photo.content)
        self.assertIn("photo", bad_photo.json())

    def test_edit_unknown_report_returns_404(self):
        self._auth(self.requester)
        self.assertEqual(self._edit(999999).status_code, 404)

    def test_edit_requires_authentication(self):
        self._auth(self.requester)
        created = self._report().json()
        self.client.force_authenticate(None)
        self.assertIn(self._edit(created["id"]).status_code, (401, 403))

    # ------------------------------------------------------------------
    # Detail payload + staff management
    # ------------------------------------------------------------------

    def test_equipment_detail_exposes_the_callers_own_open_report(self):
        self._auth(self.requester)
        created = self._report().json()

        detail = self.client.get(f"/api/equipment/{self.cord.id}/").json()
        self.assertIsNotNone(detail["my_open_report"])
        self.assertEqual(detail["my_open_report"]["id"], created["id"])
        self.assertEqual(detail["my_open_report"]["reported_by"], self.requester.id)

        # Another reporter never receives someone else's report here.
        self._auth(self.other)
        other_detail = self.client.get(f"/api/equipment/{self.cord.id}/").json()
        self.assertIsNone(other_detail["my_open_report"])

    def test_detail_hides_the_report_again_once_resolved(self):
        self._auth(self.requester)
        created = self._report().json()
        self._auth(self.admin)
        self.client.post(
            f"/api/maintenance/{created['id']}/resolve/", {}, format="json"
        )
        self._auth(self.requester)
        detail = self.client.get(f"/api/equipment/{self.cord.id}/").json()
        self.assertIsNone(detail["my_open_report"])

    def test_staff_can_still_review_and_manage_reports(self):
        self._auth(self.requester)
        created = self._report().json()

        self._auth(self.admin)
        listing = self.client.get(f"/api/equipment/{self.cord.id}/maintenance/")
        self.assertEqual(listing.status_code, 200, listing.content)
        self.assertIn(created["id"], [row["id"] for row in listing.json()])

        resolved = self.client.post(
            f"/api/maintenance/{created['id']}/resolve/", {}, format="json"
        )
        self.assertEqual(resolved.status_code, 200, resolved.content)
        self.assertEqual(resolved.json()["status"], "RESOLVED")

    def test_report_accepts_a_real_jwt_bearer_token(self):
        """The browser authenticates with a JWT bearer token; the endpoint must
        accept it end to end, not only through ``force_authenticate``."""
        from rest_framework_simplejwt.tokens import RefreshToken

        client = APIClient()
        token = RefreshToken.for_user(self.requester).access_token
        client.credentials(HTTP_AUTHORIZATION=f"Bearer {token}")
        response = client.post(
            f"/api/equipment/{self.cord.id}/report_issue/",
            {
                "issue_type": "MISSING",
                "description": "Reported from the app.",
                "quantity": "1",
            },
            format="multipart",
        )
        self.assertEqual(response.status_code, 201, response.content)
        self.assertEqual(response.json()["reported_by"], self.requester.id)

class EquipmentIssueReportConcurrencyTests(TransactionTestCase):
    """Concurrent submissions must never create two open reports.

    Real parallel requests are used here: whichever request loses the race
    receives the same 400 as the sequential path, because the partial unique
    constraint rejects the duplicate INSERT. This is the behaviour the row
    lock in ``report_issue`` is not sufficient on its own to guarantee on
    backends without ``SELECT ... FOR UPDATE``.
    """

    reset_sequences = True

    def setUp(self):
        self.requester = User.objects.create_user(
            username="race-requester",
            password="pass12345",
            role=User.Role.REQUESTER,
        )
        self.category = EquipmentCategory.objects.create(name="Race")
        self.cord = Equipment.objects.create(
            name="Race Cord", category=self.category, total_quantity=2
        )

    def test_parallel_reports_create_exactly_one_open_record(self):
        barrier = threading.Barrier(4)

        def submit(_index: int) -> int:
            close_old_connections()
            client = APIClient()
            client.force_authenticate(self.requester)
            barrier.wait()
            try:
                response = client.post(
                    f"/api/equipment/{self.cord.id}/report_issue/",
                    {"issue_type": "DAMAGE", "description": "race", "quantity": "1"},
                    format="multipart",
                )
                return response.status_code
            finally:
                close_old_connections()

        with ThreadPoolExecutor(max_workers=4) as pool:
            statuses = sorted(pool.map(submit, range(4)))

        self.assertEqual(statuses.count(201), 1, statuses)
        self.assertEqual(statuses.count(400), 3, statuses)
        self.assertEqual(
            MaintenanceRecord.objects.filter(
                equipment=self.cord,
                reported_by=self.requester,
                status=MaintenanceRecord.Status.OPEN,
            ).count(),
            1,
        )
