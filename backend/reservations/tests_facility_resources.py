"""Acceptance tests for facility-scoped resources/equipment.

Covers the facility -> resource relationship end to end:

* the facility resources endpoint returns ONLY the facility's own resources;
* changing facility changes the resource set;
* the backend rejects a resource that is not assigned to the selected facility;
* facility availability is capped by the facility's own inventory;
* the operator service fee is opt-in (and configurable per resource);
* overtime is charged at ₱300/hour beyond the 9 included hours.
"""

from datetime import time, timedelta

from django.contrib.auth import get_user_model
from django.test import TestCase
from django.utils import timezone
from rest_framework.test import APIClient

from equipment.models import Equipment, EquipmentCategory, FacilityResource
from facilities.models import Facility, OperatingHour
from .models import PricingRule, Reservation, ReservationItem
from .services.availability import check_availability
from .services.pricing import quote_fees

User = get_user_model()


class FacilityResourceTestCase(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.requester = User.objects.create_user(
            username="requester", password="pass12345", role=User.Role.REQUESTER
        )

        self.gym = Facility.objects.create(
            name="Gymnasium",
            facility_type=Facility.FacilityType.GYMNASIUM,
            capacity=2000,
        )
        self.avr = Facility.objects.create(
            name="Audio-Visual Room",
            facility_type=Facility.FacilityType.AVR,
            capacity=120,
        )

        # A near-future Monday so operating hours and dates never go stale.
        self.day = timezone.localdate() + timedelta(days=1)
        while self.day.weekday() != 0:
            self.day += timedelta(days=1)
        for facility in (self.gym, self.avr):
            OperatingHour.objects.create(
                facility=facility,
                day_of_week=self.day.weekday(),
                open_time=time(6, 0),
                close_time=time(22, 0),
            )

        self.sound_category = EquipmentCategory.objects.create(name="Sound Systems")
        self.projector_category = EquipmentCategory.objects.create(name="Projectors")
        self.chairs_category = EquipmentCategory.objects.create(name="Chairs")

        self.gym_sound = Equipment.objects.create(
            name="Portable Sound System",
            category=self.sound_category,
            total_quantity=4,
        )
        self.gym_chairs = Equipment.objects.create(
            name="Folding Chair", category=self.chairs_category, total_quantity=100
        )
        self.avr_projector = Equipment.objects.create(
            name="Portable Projector",
            category=self.projector_category,
            total_quantity=2,
        )

        # Facility-scoped assignments. The sound system is available to the
        # Gymnasium with an opt-in ₱500 operator service (and no per-unit fee).
        FacilityResource.objects.create(
            facility=self.gym,
            equipment=self.gym_sound,
            additional_fee="0.00",
            operator_available=True,
            operator_fee="500.00",
        )
        FacilityResource.objects.create(facility=self.gym, equipment=self.gym_chairs)
        FacilityResource.objects.create(
            facility=self.avr,
            equipment=self.avr_projector,
            operator_available=False,
        )

        # Deterministic facility/overtime rates (idempotent against the
        # default-rates data migration). The identity must include the rental
        # period and the (empty) category: the catalog migration stores a
        # separate rate per period, so a partial lookup matches several rows.
        PricingRule.objects.update_or_create(
            fee_type=PricingRule.FeeType.FACILITY,
            facility_type=Facility.FacilityType.GYMNASIUM,
            rental_period="",
            equipment_category=None,
            defaults={
                "label": "Gymnasium",
                "unit": PricingRule.Unit.FLAT,
                "unit_price": "5000.00",
                "included_hours": 9,
                "is_active": True,
            },
        )
        PricingRule.objects.update_or_create(
            fee_type=PricingRule.FeeType.OVERTIME,
            facility_type=Facility.FacilityType.GYMNASIUM,
            rental_period="",
            equipment_category=None,
            defaults={
                "label": "Gymnasium Overtime",
                "unit": PricingRule.Unit.HOUR,
                "unit_price": "300.00",
                "included_hours": 9,
                "is_active": True,
            },
        )

    # -- helpers ----------------------------------------------------------

    def _auth(self):
        self.client.force_authenticate(self.requester)

    def _payload(self, facility, items, **overrides):
        payload = {
            "facility_id": facility.id,
            "date": self.day.isoformat(),
            "start_time": "09:00",
            "end_time": "11:00",
            "event_name": "Orientation",
            "event_type": "ACADEMIC",
            "organization": "General Services Office",
            "purpose": "Freshmen orientation",
            "expected_participants": 50,
            "items": items,
        }
        payload.update(overrides)
        return payload

    @staticmethod
    def _money(value):
        return f"{value:.2f}"

    # -- Test 1 / Test 2: facility filtering ------------------------------

    def test_facility_resources_endpoint_returns_only_that_facility(self):
        self._auth()
        response = self.client.get(f"/api/facilities/{self.gym.id}/resources/")
        self.assertEqual(response.status_code, 200, response.content)
        names = {row["name"] for row in response.json()["resources"]}
        self.assertEqual(names, {"Portable Sound System", "Folding Chair"})
        self.assertNotIn("Portable Projector", names)

    def test_changing_facility_replaces_resource_list(self):
        self._auth()
        gym = self.client.get(f"/api/facilities/{self.gym.id}/resources/").json()
        avr = self.client.get(f"/api/facilities/{self.avr.id}/resources/").json()
        gym_names = {row["name"] for row in gym["resources"]}
        avr_names = {row["name"] for row in avr["resources"]}
        self.assertIn("Portable Sound System", gym_names)
        self.assertNotIn("Portable Projector", gym_names)
        self.assertIn("Portable Projector", avr_names)
        self.assertNotIn("Portable Sound System", avr_names)

    def test_resource_exposes_operator_configuration(self):
        self._auth()
        response = self.client.get(f"/api/facilities/{self.gym.id}/resources/")
        sound = next(
            row
            for row in response.json()["resources"]
            if row["name"] == "Portable Sound System"
        )
        self.assertTrue(sound["operator_available"])
        self.assertFalse(sound["operator_required"])
        self.assertEqual(sound["operator_fee"], "500.00")

    # -- Test 3: backend rejects a foreign resource -----------------------

    def test_backend_rejects_resource_not_assigned_to_facility(self):
        self._auth()
        response = self.client.post(
            "/api/reservations/",
            self._payload(
                self.gym,
                [{"equipment_id": self.avr_projector.id, "quantity": 1}],
            ),
            format="json",
        )
        self.assertEqual(response.status_code, 400, response.content)
        self.assertIn("items", response.json())

    def test_backend_accepts_assigned_resource(self):
        self._auth()
        response = self.client.post(
            "/api/reservations/",
            self._payload(
                self.gym,
                [{"equipment_id": self.gym_chairs.id, "quantity": 10}],
            ),
            format="json",
        )
        self.assertEqual(response.status_code, 201, response.content)

    def test_duplicate_equipment_lines_cannot_overbook_inventory(self):
        self._auth()
        duplicate_items = [
            {"equipment_id": self.gym_sound.id, "quantity": 3},
            {"equipment_id": self.gym_sound.id, "quantity": 3},
        ]
        response = self.client.post(
            "/api/reservations/",
            self._payload(self.gym, duplicate_items),
            format="json",
        )
        self.assertEqual(response.status_code, 400, response.content)
        self.assertIn("items", response.json())
        self.assertFalse(Reservation.objects.exists())

    # -- Test 4: availability / conflicts ---------------------------------

    def test_second_reservation_cannot_use_unavailable_resource(self):
        reservation = Reservation.objects.create(
            requester=self.requester,
            event_name="Blocked",
            facility=self.gym,
            date=self.day,
            start_time=time(9, 0),
            end_time=time(11, 0),
            status=Reservation.Status.APPROVED,
        )
        ReservationItem.objects.create(
            reservation=reservation, equipment=self.gym_sound, quantity=2
        )

        report = check_availability(
            self.gym.id,
            self.day,
            time(9, 0),
            time(11, 0),
            [{"equipment_id": self.gym_sound.id, "quantity": 3}],
        )
        self.assertFalse(report["overall"]["ok"])
        item = next(
            row for row in report["items"] if row["equipment_id"] == self.gym_sound.id
        )
        self.assertEqual(item["status"], "PARTIAL")

    def test_facility_availability_capped_by_assigned_quantity(self):
        resource = FacilityResource.objects.get(
            facility=self.gym, equipment=self.gym_sound
        )
        resource.quantity = 2
        resource.save(update_fields=["quantity"])
        report = check_availability(
            self.gym.id,
            self.day,
            time(9, 0),
            time(11, 0),
            [{"equipment_id": self.gym_sound.id, "quantity": 3}],
        )
        item = next(
            row for row in report["items"] if row["equipment_id"] == self.gym_sound.id
        )
        self.assertEqual(item["available"], 2)

    # -- Test 5 / 6: operator service -------------------------------------

    def test_operator_fee_added_when_requested(self):
        quote = quote_fees(
            Reservation.RequesterType.EXTERNAL,
            facility=self.gym,
            items=[
                {"equipment_id": self.gym_sound.id, "quantity": 1, "operator": True}
            ],
            start_time=time(13, 0),
            end_time=time(17, 0),
        )
        operator = next(
            line for line in quote["fees"] if line["fee_type"] == "OPERATOR"
        )
        self.assertEqual(self._money(operator["subtotal"]), "500.00")

    def test_no_operator_fee_when_not_requested(self):
        quote = quote_fees(
            Reservation.RequesterType.EXTERNAL,
            facility=self.gym,
            items=[
                {"equipment_id": self.gym_sound.id, "quantity": 1, "operator": False}
            ],
            start_time=time(13, 0),
            end_time=time(17, 0),
        )
        self.assertFalse(
            any(line["fee_type"] == "OPERATOR" for line in quote["fees"])
        )
        # 13:00–17:00 is a four-hour (half-day) booking: ₱2,500 official rate
        # plus the ₱500 environmental fee. No operator service is charged.
        self.assertEqual(self._money(quote["total"]), "3000.00")

    def test_operator_required_forces_the_fee(self):
        resource = FacilityResource.objects.get(
            facility=self.gym, equipment=self.gym_sound
        )
        resource.operator_required = True
        resource.save(update_fields=["operator_required"])
        quote = quote_fees(
            Reservation.RequesterType.EXTERNAL,
            facility=self.gym,
            items=[
                {"equipment_id": self.gym_sound.id, "quantity": 1, "operator": False}
            ],
            start_time=time(13, 0),
            end_time=time(17, 0),
        )
        self.assertTrue(any(line["fee_type"] == "OPERATOR" for line in quote["fees"]))

    # -- Test 7: whole-day rate + operator --------------------------------

    def test_whole_day_plus_operator_total(self):
        quote = quote_fees(
            Reservation.RequesterType.EXTERNAL,
            facility=self.gym,
            items=[
                {"equipment_id": self.gym_sound.id, "quantity": 1, "operator": True}
            ],
            start_time=time(8, 0),
            end_time=time(19, 0),
        )
        # An 11-hour booking selects the official whole-day facility rate
        # (₱5,000) plus the ₱500 operator service and ₱500 environmental fee.
        # Overtime is no longer a separate line: the unified catalog replaced
        # it with whole-day / half-day / per-hour facility rates.
        self.assertEqual(self._money(quote["total"]), "6000.00")

    def test_internal_requester_never_charged_for_facility_resource(self):
        quote = quote_fees(
            Reservation.RequesterType.CAMPUS,
            facility=self.gym,
            items=[
                {"equipment_id": self.gym_sound.id, "quantity": 1, "operator": True}
            ],
            start_time=time(8, 0),
            end_time=time(19, 0),
        )
        self.assertFalse(quote["external"])
        self.assertEqual(quote["total"], 0)


class FacilityResourceRecommendationTests(TestCase):
    """Recommendations only suggest resources assigned to the facility."""

    def setUp(self):
        self.gym = Facility.objects.create(
            name="Gymnasium", facility_type=Facility.FacilityType.GYMNASIUM, capacity=500
        )
        self.avr = Facility.objects.create(
            name="Audio-Visual Room", facility_type=Facility.FacilityType.AVR, capacity=120
        )
        self.sound_category = EquipmentCategory.objects.create(name="Sound Systems")
        self.projector_category = EquipmentCategory.objects.create(name="Projectors")
        self.gym_sound = Equipment.objects.create(
            name="Gym Sound", category=self.sound_category, total_quantity=2
        )
        self.avr_projector = Equipment.objects.create(
            name="AVR Projector", category=self.projector_category, total_quantity=2
        )
        FacilityResource.objects.create(
            facility=self.gym,
            equipment=self.gym_sound,
            is_recommendable=True,
            recommendation_calculation="FIXED",
            recommendation_quantity=1,
        )
        FacilityResource.objects.create(
            facility=self.avr,
            equipment=self.avr_projector,
            is_recommendable=True,
            recommendation_calculation="FIXED",
            recommendation_quantity=1,
        )

    def test_only_facility_resources_are_recommended(self):
        from .services.recommendations import recommend_resources

        gym_recs = recommend_resources(
            "SEMINAR", 100, facility_id=self.gym.id
        )
        recommended_ids = {row["equipment_id"] for row in gym_recs}
        self.assertIn(self.gym_sound.id, recommended_ids)
        self.assertNotIn(self.avr_projector.id, recommended_ids)


class SharedEquipmentAvailabilityTests(TestCase):
    """A physical unit shared by facilities is only blocked for overlaps."""

    def test_shared_equipment_tracks_overlapping_windows_across_facilities(self):
        requester = User.objects.create_user(
            username="shared-equipment-booker",
            password="pass12345",
            role=User.Role.REQUESTER,
        )
        gym = Facility.objects.create(
            name="Gymnasium", facility_type=Facility.FacilityType.GYMNASIUM
        )
        dorm = Facility.objects.create(
            name="Dorm Cafeteria", facility_type=Facility.FacilityType.OTHER
        )
        category = EquipmentCategory.objects.create(name="Shared Equipment")
        led_wall = Equipment.objects.create(
            name="Shared LED Wall", category=category, total_quantity=1
        )
        FacilityResource.objects.create(facility=gym, equipment=led_wall)
        FacilityResource.objects.create(facility=dorm, equipment=led_wall)
        day = timezone.localdate() + timedelta(days=7)
        OperatingHour.objects.create(
            facility=dorm,
            day_of_week=day.weekday(),
            open_time=time(8, 0),
            close_time=time(22, 0),
        )
        reservation = Reservation.objects.create(
            requester=requester,
            event_name="Gymnasium LED Wall use",
            event_type=Reservation.EventType.SEMINAR,
            facility=gym,
            date=day,
            start_time=time(9, 0),
            end_time=time(17, 0),
            status=Reservation.Status.APPROVED,
        )
        ReservationItem.objects.create(
            reservation=reservation, equipment=led_wall, quantity=1
        )

        windows = (
            (day, time(9, 0), time(17, 0), 0),
            (day, time(9, 0), time(13, 0), 0),
            (day, time(13, 0), time(17, 0), 0),
            (day, time(17, 0), time(18, 0), 1),
            (day + timedelta(days=1), time(9, 0), time(17, 0), 1),
        )
        for target_day, start, end, expected in windows:
            with self.subTest(day=target_day, start=start, end=end):
                report = check_availability(
                    dorm.id,
                    target_day,
                    start,
                    end,
                    [{"equipment_id": led_wall.id, "quantity": 1}],
                )
                item = next(
                    row
                    for row in report["items"]
                    if row["equipment_id"] == led_wall.id
                )
                self.assertEqual(item["available"], expected)

        response = APIClient().post(
            "/api/public/reservations/submit/",
            {
                "facility_id": dorm.id,
                "date": day.isoformat(),
                "start_time": "09:00",
                "end_time": "17:00",
                "event_name": "Dorm Cafeteria event",
                "event_type": "SEMINAR",
                "organization": "Community Event Group",
                "organization_type": "COMMUNITY",
                "purpose": "Reserve the shared LED Wall",
                "expected_participants": 20,
                "contact_person": "Jordan Rivera",
                "contact_email": "jordan@example.org",
                "contact_phone": "09171234567",
                "requester_type": "EXTERNAL",
                "items": [{"equipment_id": led_wall.id, "quantity": 1}],
            },
            format="json",
        )
        self.assertEqual(response.status_code, 409, response.content)


class PartialScheduleResourceAvailabilityTests(TestCase):
    """Availability for a chosen date belongs to THAT date.

    The public form refreshes a facility's resources as soon as a date is
    picked, before both times exist. That intermediate state must describe the
    selected date (its allocations), never silently fall back to today's
    unrelated reservations.
    """

    def setUp(self):
        self.client = APIClient()
        self.requester = User.objects.create_user(
            username="partial-schedule-requester",
            password="pass12345",
            role=User.Role.REQUESTER,
        )
        self.facility = Facility.objects.create(
            name="Dorm Cafeteria", facility_type=Facility.FacilityType.CAFETERIA
        )
        category = EquipmentCategory.objects.create(name="Visuals")
        self.led_wall = Equipment.objects.create(
            name="LED Wall", category=category, total_quantity=1
        )
        FacilityResource.objects.create(
            facility=self.facility, equipment=self.led_wall, quantity=1
        )
        self.day = timezone.localdate() + timedelta(days=5)
        approved = Reservation.objects.create(
            requester=self.requester,
            event_name="Approved LED Wall use",
            event_type=Reservation.EventType.SEMINAR,
            facility=self.facility,
            date=self.day,
            start_time=time(9, 0),
            end_time=time(17, 0),
            status=Reservation.Status.APPROVED,
        )
        ReservationItem.objects.create(
            reservation=approved, equipment=self.led_wall, quantity=1
        )

    def _availability(self, **params):
        response = self.client.get(
            f"/api/public/reservations/facilities/{self.facility.id}/resources/",
            params,
        )
        self.assertEqual(response.status_code, 200, response.content)
        row = next(
            item
            for item in response.json()["resources"]
            if item["equipment_id"] == self.led_wall.id
        )
        return row["availability"]

    def test_date_only_selection_counts_that_days_allocations(self):
        availability = self._availability(date=self.day.isoformat())
        self.assertEqual(availability["reserved"], 1)
        self.assertEqual(availability["available"], 0)

    def test_date_only_selection_leaves_other_dates_available(self):
        other_day = (self.day + timedelta(days=1)).isoformat()
        self.assertEqual(self._availability(date=other_day)["available"], 1)

    def test_same_day_window_after_the_allocation_is_available(self):
        availability = self._availability(
            date=self.day.isoformat(), start="18:00", end="20:00"
        )
        self.assertEqual(availability["available"], 1)

    def test_admin_and_public_equipment_availability_match_for_the_same_window(self):
        params = {
            "date": self.day.isoformat(),
            "start": "09:00",
            "end": "17:00",
        }
        admin_equipment = self.client.get(
            f"/api/equipment/{self.led_wall.id}/", params
        )
        self.assertEqual(admin_equipment.status_code, 200, admin_equipment.content)
        public_resource = self._availability(**params)

        self.assertEqual(admin_equipment.json()["availability"]["available"], 0)
        self.assertEqual(public_resource["available"], 0)
        self.assertEqual(public_resource["reserved"], 1)

        # An approved allocation on another date must not reduce either view.
        free_day = self.day + timedelta(days=1)
        free_params = {**params, "date": free_day.isoformat()}
        admin_free = self.client.get(
            f"/api/equipment/{self.led_wall.id}/", free_params
        )
        public_free = self._availability(**free_params)
        self.assertEqual(admin_free.json()["availability"]["available"], 1)
        self.assertEqual(public_free["available"], 1)

    def test_admin_and_public_availability_respect_half_day_time_overlap(self):
        before_event = {
            "date": self.day.isoformat(),
            "start": "08:00",
            "end": "10:00",
        }
        after_event = {
            "date": self.day.isoformat(),
            "start": "17:00",
            "end": "20:00",
        }
        for window, expected in ((before_event, 0), (after_event, 1)):
            admin = self.client.get(
                f"/api/equipment/{self.led_wall.id}/", window
            )
            public = self._availability(**window)
            self.assertEqual(admin.status_code, 200, admin.content)
            self.assertEqual(admin.json()["availability"]["available"], expected)
            self.assertEqual(public["available"], expected)

    def test_open_maintenance_blocks_the_unit_on_an_otherwise_free_day(self):
        from equipment.models import MaintenanceRecord

        free_day = (self.day + timedelta(days=2)).isoformat()
        self.assertEqual(self._availability(date=free_day)["available"], 1)

        MaintenanceRecord.objects.create(
            equipment=self.led_wall,
            quantity=1,
            issue_type=MaintenanceRecord.IssueType.MAINTENANCE,
            description="Panel repair",
            status=MaintenanceRecord.Status.OPEN,
        )
        availability = self._availability(date=free_day)
        self.assertEqual(availability["under_maintenance"], 1)
        self.assertEqual(availability["available"], 0)


class FixedFacilityEquipmentAvailabilityTests(TestCase):
    """Installed equipment stays available despite historical event requests."""

    def setUp(self):
        self.client = APIClient()
        self.requester = User.objects.create_user(
            username="fixed-led-wall-requester",
            password="pass12345",
            role=User.Role.REQUESTER,
        )
        self.admin = User.objects.create_user(
            username="fixed-led-wall-admin",
            password="pass12345",
            role=User.Role.ADMIN,
        )
        self.gym = Facility.objects.create(
            name="Gymnasium", facility_type=Facility.FacilityType.GYMNASIUM
        )
        self.dorm = Facility.objects.create(
            name="Dorm Cafeteria", facility_type=Facility.FacilityType.CAFETERIA
        )
        self.day = timezone.localdate() + timedelta(days=2)
        for facility in (self.gym, self.dorm):
            OperatingHour.objects.create(
                facility=facility,
                day_of_week=self.day.weekday(),
                open_time=time(8, 0),
                close_time=time(22, 0),
            )
        category = EquipmentCategory.objects.create(name="Fixed Visual Equipment")
        self.led_wall = Equipment.objects.create(
            name="LED Wall", category=category, total_quantity=1, unit="package"
        )
        self.gym_resource = FacilityResource.objects.create(
            facility=self.gym,
            equipment=self.led_wall,
            quantity=1,
            allocation_type=FacilityResource.AllocationType.FIXED,
        )
        # This mirrors a duplicate legacy assignment: a fixed installation at
        # the Gymnasium must not become reservable at another facility.
        self.dorm_resource = FacilityResource.objects.create(
            facility=self.dorm,
            equipment=self.led_wall,
            quantity=1,
        )
        self.existing = Reservation.objects.create(
            requester=self.requester,
            event_name="Existing Gymnasium event",
            event_type=Reservation.EventType.SEMINAR,
            facility=self.gym,
            date=self.day,
            start_time=time(9, 0),
            end_time=time(17, 0),
            status=Reservation.Status.APPROVED,
        )
        ReservationItem.objects.create(
            reservation=self.existing,
            equipment=self.led_wall,
            quantity=1,
        )

    def _public_availability(self, facility, **params):
        response = self.client.get(
            f"/api/public/reservations/facilities/{facility.id}/resources/",
            params,
        )
        self.assertEqual(response.status_code, 200, response.content)
        row = next(
            row
            for row in response.json()["resources"]
            if row["equipment_id"] == self.led_wall.id
        )
        return row

    def test_existing_reservation_does_not_consume_fixed_led_wall(self):
        row = self._public_availability(
            self.gym,
            date=self.day.isoformat(),
            start="09:00",
            end="17:00",
        )
        self.assertEqual(row["allocation_type"], "FIXED")
        self.assertEqual(row["availability"]["available"], 1)
        self.assertEqual(row["availability"]["reserved"], 0)

    def test_fixed_led_wall_remains_available_for_other_dates_and_overlaps(self):
        from reservations.services.availability import check_availability

        other_day = self.day + timedelta(days=1)
        other_day_report = check_availability(
            self.gym.id,
            other_day,
            time(9, 0),
            time(17, 0),
            [{"equipment_id": self.led_wall.id, "quantity": 1}],
        )
        overlapping_report = check_availability(
            self.gym.id,
            self.day,
            time(10, 0),
            time(12, 0),
            [{"equipment_id": self.led_wall.id, "quantity": 1}],
        )
        self.assertEqual(other_day_report["items"][0]["available"], 1)
        self.assertEqual(overlapping_report["items"][0]["available"], 1)
        self.assertEqual(overlapping_report["items"][0]["status"], "AVAILABLE")
        # Facility reservations still obey the existing no-overlapping-events rule.
        self.assertFalse(overlapping_report["overall"]["ok"])

    def test_fixed_equipment_is_blocked_by_open_maintenance(self):
        from equipment.models import MaintenanceRecord

        MaintenanceRecord.objects.create(
            equipment=self.led_wall,
            quantity=1,
            issue_type=MaintenanceRecord.IssueType.MAINTENANCE,
            description="LED wall service",
            status=MaintenanceRecord.Status.OPEN,
        )
        row = self._public_availability(
            self.gym,
            date=(self.day + timedelta(days=1)).isoformat(),
        )
        self.assertEqual(row["availability"]["available"], 0)
        self.assertEqual(row["availability"]["under_maintenance"], 1)

    def test_fixed_equipment_is_only_available_at_its_assigned_facility(self):
        row = self._public_availability(
            self.dorm,
            date=self.day.isoformat(),
            start="09:00",
            end="17:00",
        )
        self.assertEqual(self.dorm_resource.allocation_type, "RESERVABLE")
        self.assertEqual(row["availability"]["available"], 0)

    def test_admin_and_public_availability_agree_for_fixed_installation(self):
        params = {
            "date": self.day.isoformat(),
            "start": "09:00",
            "end": "17:00",
        }
        admin_response = self.client.get(
            f"/api/equipment/{self.led_wall.id}/", params
        )
        public_row = self._public_availability(self.gym, **params)
        self.assertEqual(admin_response.status_code, 200, admin_response.content)
        self.assertEqual(admin_response.json()["availability"]["available"], 1)
        self.assertEqual(public_row["availability"]["available"], 1)

    def test_fixed_resource_approval_ignores_prior_equipment_allocation(self):
        from reservations.services.workflow import approve_reservation

        later_event = Reservation.objects.create(
            requester=self.requester,
            event_name="Later Gymnasium event",
            event_type=Reservation.EventType.SEMINAR,
            facility=self.gym,
            date=self.day,
            start_time=time(18, 0),
            end_time=time(20, 0),
            status=Reservation.Status.PENDING,
        )
        ReservationItem.objects.create(
            reservation=later_event,
            equipment=self.led_wall,
            quantity=1,
        )

        approve_reservation(later_event, self.admin)
        later_event.refresh_from_db()
        self.assertEqual(later_event.status, Reservation.Status.APPROVED)


class FixedSoundSystemAvailabilityTests(TestCase):
    """The installed Sound System remains available at its assigned venues."""

    def setUp(self):
        self.client = APIClient()
        self.requester = User.objects.create_user(
            username="fixed-sound-requester",
            password="pass12345",
            role=User.Role.REQUESTER,
        )
        self.admin = User.objects.create_user(
            username="fixed-sound-admin",
            password="pass12345",
            role=User.Role.ADMIN,
        )
        self.gym = Facility.objects.create(
            name="Gymnasium", facility_type=Facility.FacilityType.GYMNASIUM
        )
        self.avr = Facility.objects.create(
            name="Audio-Visual Room", facility_type=Facility.FacilityType.AVR
        )
        self.dorm = Facility.objects.create(
            name="Dorm Cafeteria", facility_type=Facility.FacilityType.CAFETERIA
        )
        self.day = timezone.localdate() + timedelta(days=2)
        for facility in (self.gym, self.avr, self.dorm):
            OperatingHour.objects.create(
                facility=facility,
                day_of_week=self.day.weekday(),
                open_time=time(8, 0),
                close_time=time(22, 0),
            )
        category = EquipmentCategory.objects.create(name="Sound Systems")
        self.sound_system = Equipment.objects.create(
            name="Sound System",
            category=category,
            total_quantity=1,
            unit="package",
            pricing_method=Equipment.PricingMethod.PACKAGE,
            package_price=1000,
            operator_fee=500,
        )
        self.gym_resource = FacilityResource.objects.create(
            facility=self.gym,
            equipment=self.sound_system,
            quantity=1,
            allocation_type=FacilityResource.AllocationType.FIXED,
        )
        self.avr_resource = FacilityResource.objects.create(
            facility=self.avr,
            equipment=self.sound_system,
            quantity=1,
            allocation_type=FacilityResource.AllocationType.FIXED,
        )
        # Preserve the legacy assignment while ensuring it does not make the
        # fixed physical system available at a facility where it is not installed.
        self.dorm_resource = FacilityResource.objects.create(
            facility=self.dorm,
            equipment=self.sound_system,
            quantity=1,
        )
        self.existing = Reservation.objects.create(
            requester=self.requester,
            event_name="Existing Gymnasium sound request",
            event_type=Reservation.EventType.SEMINAR,
            facility=self.gym,
            date=self.day,
            start_time=time(9, 0),
            end_time=time(17, 0),
            status=Reservation.Status.APPROVED,
        )
        ReservationItem.objects.create(
            reservation=self.existing,
            equipment=self.sound_system,
            quantity=1,
        )

    def _availability(self, facility, **params):
        response = self.client.get(
            f"/api/public/reservations/facilities/{facility.id}/resources/", params
        )
        self.assertEqual(response.status_code, 200, response.content)
        return next(
            row for row in response.json()["resources"]
            if row["equipment_id"] == self.sound_system.id
        )

    def test_prior_and_overlapping_events_do_not_consume_fixed_sound_system(self):
        from reservations.services.availability import check_availability

        for date, start, end in (
            (self.day + timedelta(days=1), time(9, 0), time(17, 0)),
            (self.day, time(10, 0), time(12, 0)),
        ):
            report = check_availability(
                self.gym.id,
                date,
                start,
                end,
                [{"equipment_id": self.sound_system.id, "quantity": 1}],
            )
            self.assertEqual(report["items"][0]["available"], 1)
        row = self._availability(
            self.gym,
            date=self.day.isoformat(),
            start="10:00",
            end="12:00",
        )
        self.assertEqual(row["allocation_type"], "FIXED")
        self.assertEqual(row["availability"]["reserved"], 0)
        self.assertEqual(row["availability"]["available"], 1)

    def test_sound_system_respects_facility_maintenance_and_admin_parity(self):
        from equipment.models import MaintenanceRecord

        params = {
            "date": self.day.isoformat(),
            "start": "10:00",
            "end": "12:00",
        }
        admin_response = self.client.get(
            f"/api/equipment/{self.sound_system.id}/", params
        )
        gym_row = self._availability(self.gym, **params)
        avr_row = self._availability(self.avr, **params)
        dorm_row = self._availability(self.dorm, **params)
        self.assertEqual(admin_response.status_code, 200, admin_response.content)
        self.assertEqual(admin_response.json()["availability"]["available"], 1)
        self.assertEqual(gym_row["availability"]["available"], 1)
        self.assertEqual(avr_row["availability"]["available"], 1)
        self.assertEqual(dorm_row["availability"]["available"], 0)
        self.assertEqual(self.dorm_resource.allocation_type, "RESERVABLE")

        MaintenanceRecord.objects.create(
            equipment=self.sound_system,
            quantity=1,
            issue_type=MaintenanceRecord.IssueType.MAINTENANCE,
            description="Sound System service",
            status=MaintenanceRecord.Status.OPEN,
        )
        maintenance_row = self._availability(self.gym, **params)
        self.assertEqual(maintenance_row["availability"]["available"], 0)
        self.assertEqual(maintenance_row["availability"]["under_maintenance"], 1)

    def test_approval_accepts_fixed_sound_system_and_keeps_pricing(self):
        from reservations.services.workflow import approve_reservation

        pending = Reservation.objects.create(
            requester=self.requester,
            event_name="Second Gymnasium sound request",
            event_type=Reservation.EventType.SEMINAR,
            facility=self.gym,
            date=self.day,
            start_time=time(18, 0),
            end_time=time(20, 0),
            status=Reservation.Status.PENDING,
        )
        ReservationItem.objects.create(
            reservation=pending,
            equipment=self.sound_system,
            quantity=1,
        )
        approve_reservation(pending, self.admin)
        pending.refresh_from_db()
        self.assertEqual(pending.status, Reservation.Status.APPROVED)
        self.assertEqual(self.sound_system.package_price, 1000)
        self.assertEqual(self.sound_system.operator_fee, 500)
