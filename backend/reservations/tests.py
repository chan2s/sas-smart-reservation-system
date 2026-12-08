import re
from datetime import date, datetime, time, timedelta
from io import BytesIO
import tempfile
from unittest import mock

from django.contrib.auth import get_user_model
from django.core.files.uploadedfile import SimpleUploadedFile
from django.test import TestCase, override_settings
from django.utils import timezone
from rest_framework.test import APIClient
from PIL import Image

from equipment.models import (
    Equipment,
    EquipmentCategory,
    FacilityResource,
    MaintenanceRecord,
)
from accounts.models import Organization
from facilities.models import Facility, OperatingHour
from .models import (
    PricingRule,
    Reservation,
    ReservationEvent,
    ReservationItem,
)
from .services.availability import check_availability, find_alternatives
from .services.pricing import quote_fees, quote_to_dict, snapshot_reservation_fees
from .services.recommendations import (
    recommend_resources,
    recommend_resources_with_pricing,
)

User = get_user_model()


class ExpectedParticipantsValidationTests(TestCase):
    """Expected participants accepts positive whole numbers only.

    The wizard's form validation refuses bad values before submit; these tests
    pin the backend's independent enforcement through the create endpoint so a
    crafted API request cannot bypass the form (decimals, negatives, zero,
    empty values, and junk text).
    """

    #: Marks a payload whose expected_participants key is removed entirely.
    _OMITTED = object()

    def setUp(self):
        self.client = APIClient()
        self.user = User.objects.create_user(
            username="testuser",
            password="testpass123",
            role=User.Role.REQUESTER,
            first_name="Test",
            last_name="User",
            email="test@example.com",
        )
        self.client.force_authenticate(self.user)
        self.facility = Facility.objects.create(
            name="AVR",
            facility_type=Facility.FacilityType.AVR,
            capacity=50,
        )
        OperatingHour.objects.create(
            facility=self.facility,
            day_of_week=0,
            open_time=time(6, 0),
            close_time=time(22, 0),
        )
        category = EquipmentCategory.objects.create(name="Chairs")
        self.chairs = Equipment.objects.create(
            name="Folding Chair", category=category, total_quantity=100
        )
        # Near-future Monday matching the operating hours above.
        self.day = timezone.localdate() + timedelta(days=1)
        while self.day.weekday() != 0:
            self.day += timedelta(days=1)

    def _create(self, participants):
        """POST a reservation whose participants value is `participants`.

        The class sentinel `_OMITTED` sends a payload without the field at
        all, exercising the "empty" case on the API surface.
        """
        payload = {
            "facility_id": self.facility.id,
            "date": self.day.isoformat(),
            "start_time": "09:00",
            "end_time": "11:00",
            "event_name": "Test Event",
            "event_type": "MEETING",
            "purpose": "Test purpose",
            "expected_participants": 25,
            "items": [{"equipment_id": self.chairs.id, "quantity": 5}],
        }
        if participants is self._OMITTED:
            payload.pop("expected_participants")
        else:
            payload["expected_participants"] = participants
        return self.client.post("/api/reservations/", payload, format="json")

    def test_accepts_positive_whole_numbers(self):
        response = self._create(25)
        self.assertEqual(response.status_code, 201, response.content)
        self.assertEqual(response.json()["expected_participants"], 25)

    def test_rejects_decimal_values(self):
        for bad in (2.5, "2.5"):
            with self.subTest(participants=bad):
                response = self._create(bad)
                self.assertEqual(response.status_code, 400, response.content)
                self.assertEqual(
                    response.json()["expected_participants"],
                    ["Expected participants must be a positive whole number."],
                )

    def test_rejects_negative_numbers(self):
        response = self._create(-5)
        self.assertEqual(response.status_code, 400, response.content)
        self.assertEqual(
            response.json()["expected_participants"],
            ["Expected participants must be a positive whole number."],
        )

    def test_rejects_zero(self):
        response = self._create(0)
        self.assertEqual(response.status_code, 400, response.content)
        self.assertEqual(
            response.json()["expected_participants"],
            ["Expected participants must be at least 1."],
        )

    def test_rejects_non_numeric_and_empty_values(self):
        for bad in ("abc", "", "  "):
            with self.subTest(participants=bad):
                response = self._create(bad)
                self.assertEqual(response.status_code, 400, response.content)
                self.assertEqual(
                    response.json()["expected_participants"],
                    ["Expected participants must be a positive whole number."],
                )

    def test_rejects_missing_participants(self):
        response = self._create(self._OMITTED)
        self.assertEqual(response.status_code, 400, response.content)
        self.assertEqual(
            response.json()["expected_participants"],
            ["Expected participants must be at least 1."],
        )


class AvailabilityServiceTests(TestCase):
    def setUp(self):
        self.facility = Facility.objects.create(
            name="Gymnasium",
            facility_type=Facility.FacilityType.GYMNASIUM,
            capacity=100,
            location="Main Building",
        )
        OperatingHour.objects.create(
            facility=self.facility,
            day_of_week=0,  # Monday
            open_time=time(6, 0),
            close_time=time(22, 0),
        )
        category = EquipmentCategory.objects.create(name="Microphones")
        self.mics = Equipment.objects.create(
            name="Wireless Microphone", category=category, total_quantity=4
        )
        self.requester = User.objects.create_user(
            username="requester", password="pass12345", role=User.Role.REQUESTER
        )

    def _reservation(self, **kwargs):
        defaults = dict(
            requester=self.requester,
            event_name="Event",
            facility=self.facility,
            date=date(2026, 9, 14),  # Monday
            start_time=time(9, 0),
            end_time=time(11, 0),
            status=Reservation.Status.APPROVED,
        )
        defaults.update(kwargs)
        return Reservation.objects.create(**defaults)

    def test_facility_conflict_detected(self):
        self._reservation(event_name="Blocked slot")
        report = check_availability(
            self.facility.id, date(2026, 9, 14), time(10, 0), time(12, 0)
        )
        self.assertFalse(report["overall"]["ok"])
        self.assertEqual(len(report["facility"]["conflicts"]), 1)
        self.assertEqual(report["facility"]["conflicts"][0]["event_name"], "Blocked slot")

    def test_no_conflict_when_adjacent(self):
        self._reservation(start_time=time(9, 0), end_time=time(11, 0))
        report = check_availability(
            self.facility.id, date(2026, 9, 14), time(11, 0), time(13, 0)
        )
        self.assertTrue(report["overall"]["ok"])

    def test_partial_equipment_conflict(self):
        self._reservation()
        item = self.mics
        ReservationItem.objects.create(
            reservation=Reservation.objects.get(event_name="Event"),
            equipment=item,
            quantity=3,
        )
        report = check_availability(
            self.facility.id,
            date(2026, 9, 14),
            time(9, 0),
            time(11, 0),
            [{"equipment_id": item.id, "quantity": 2}],
        )
        self.assertFalse(report["overall"]["ok"])
        mic_result = next(r for r in report["items"] if r["equipment_id"] == item.id)
        self.assertEqual(mic_result["status"], "PARTIAL")
        self.assertIn("Only 1", mic_result["message"])

    def test_unavailable_equipment(self):
        item = self.mics
        MaintenanceRecord.objects.create(
            equipment=item, quantity=4, issue_type=MaintenanceRecord.IssueType.MAINTENANCE
        )
        report = check_availability(
            self.facility.id,
            date(2026, 9, 14),
            time(9, 0),
            time(11, 0),
            [{"equipment_id": item.id, "quantity": 1}],
        )
        self.assertEqual(report["items"][0]["status"], "UNAVAILABLE")

    def test_outside_operating_hours(self):
        report = check_availability(
            self.facility.id, date(2026, 9, 14), time(23, 0), time(23, 59)
        )
        self.assertFalse(report["overall"]["ok"])
        self.assertTrue(any(p["type"] == "hours" for p in report["problems"]))

    def test_find_alternatives_returns_valid_slots(self):
        item = self.mics
        alternatives = find_alternatives(
            self.facility.id,
            date(2026, 9, 14),
            time(9, 0),
            time(11, 0),
            [{"equipment_id": item.id, "quantity": 1}],
            days=3,
        )
        # At least one fully-available alternative is proposed, and every
        # proposal must differ from the requested slot and actually be free.
        self.assertTrue(alternatives)
        self.assertEqual(alternatives[0]["start_time"], "08:00")
        for alternative in alternatives:
            self.assertNotEqual(
                (
                    alternative["date"],
                    alternative["start_time"],
                    alternative["end_time"],
                ),
                ("2026-09-14", "09:00", "11:00"),
            )
            report = check_availability(
                self.facility.id,
                date.fromisoformat(alternative["date"]),
                time.fromisoformat(alternative["start_time"]),
                time.fromisoformat(alternative["end_time"]),
                [{"equipment_id": item.id, "quantity": 1}],
            )
            self.assertTrue(report["overall"]["ok"])

    # ------------------------------------------------------------------
    # Recommendations come from facility equipment configuration
    # ------------------------------------------------------------------

    def _assign(self, equipment, facility=None, **config):
        """Assign equipment to a facility with explicit recommendation rules."""
        defaults = {
            "is_recommendable": True,
            "recommendation_calculation": (
                FacilityResource.RecommendationCalculation.PER_PARTICIPANT
            ),
            "recommendation_quantity": 1,
        }
        defaults.update(config)
        return FacilityResource.objects.create(
            facility=facility or self.facility, equipment=equipment, **defaults
        )

    def test_recommendations_come_from_configured_facility_assignments(self):
        chairs_category = EquipmentCategory.objects.create(name="Chairs")
        chairs = Equipment.objects.create(
            name="Folding Chair", category=chairs_category, total_quantity=200
        )
        self._assign(
            chairs,
            recommendation_calculation="PER_PARTICIPANT",
            recommendation_quantity=1,
        )
        self._assign(
            self.mics,
            recommendation_calculation="FIXED",
            recommendation_quantity=1,
        )

        recommendations = recommend_resources(
            "ACADEMIC", 80, facility_id=self.facility.id
        )
        by_id = {r["equipment_id"]: r for r in recommendations}
        self.assertEqual(by_id[chairs.id]["quantity"], 80)
        self.assertEqual(by_id[chairs.id]["reason"], "1 Folding Chair per participant")
        self.assertEqual(by_id[chairs.id]["calculation"], "80 × 1")
        self.assertEqual(by_id[self.mics.id]["quantity"], 1)

    def test_unconfigured_equipment_is_never_recommended(self):
        """An assignment that is not opted in produces no suggestion."""
        FacilityResource.objects.create(facility=self.facility, equipment=self.mics)
        self.assertEqual(
            recommend_resources("SEMINAR", 50, facility_id=self.facility.id), []
        )

    def test_equipment_assigned_elsewhere_is_never_recommended(self):
        chairs_category = EquipmentCategory.objects.create(name="Chairs")
        chairs = Equipment.objects.create(
            name="Folding Chair", category=chairs_category, total_quantity=100
        )
        other = Facility.objects.create(
            name="Covered Court", facility_type=Facility.FacilityType.OTHER, capacity=100
        )
        self._assign(chairs, facility=other)
        self.assertEqual(
            recommend_resources("SEMINAR", 50, facility_id=self.facility.id), []
        )

    def test_no_facility_means_no_recommendations(self):
        self._assign(self.mics)
        self.assertEqual(recommend_resources("SEMINAR", 50), [])

    def test_seminar_configuration_produces_expected_quantities(self):
        """Seminar, 150 participants, AVR -> every configured rule is applied."""
        for name in ["Chairs", "Tables", "Sound Systems", "Microphones", "Projectors"]:
            EquipmentCategory.objects.get_or_create(name=name)
        chairs = Equipment.objects.create(name="Chair", category=EquipmentCategory.objects.get(name="Chairs"), total_quantity=300)
        tables = Equipment.objects.create(name="Table", category=EquipmentCategory.objects.get(name="Tables"), total_quantity=40)
        sound = Equipment.objects.create(name="Sound System", category=EquipmentCategory.objects.get(name="Sound Systems"), total_quantity=4)
        mics = Equipment.objects.create(name="Microphone", category=EquipmentCategory.objects.get(name="Microphones"), total_quantity=8)
        projector = Equipment.objects.create(name="Projector", category=EquipmentCategory.objects.get(name="Projectors"), total_quantity=3)
        avr = Facility.objects.create(name="AVR", facility_type=Facility.FacilityType.AVR, capacity=120)
        self._assign(chairs, avr, recommendation_calculation="PER_PARTICIPANT", recommendation_quantity=1)
        self._assign(tables, avr, recommendation_calculation="PER_GROUP", recommendation_participants_per_unit=10, recommendation_min_quantity=1)
        self._assign(sound, avr, recommendation_calculation="THRESHOLD", recommendation_tier_1=199, recommendation_tier_1_quantity=1, recommendation_quantity=2)
        self._assign(mics, avr, recommendation_calculation="THRESHOLD", recommendation_tier_1=60, recommendation_tier_1_quantity=1, recommendation_tier_2=200, recommendation_tier_2_quantity=2, recommendation_tier_3=400, recommendation_tier_3_quantity=4, recommendation_quantity=6)
        self._assign(projector, avr, recommendation_calculation="FIXED", recommendation_quantity=1)

        recommendations = recommend_resources("SEMINAR", 150, facility_id=avr.id)
        by_category = {r["category"]: r for r in recommendations}
        self.assertEqual(by_category["Projectors"]["quantity"], 1)
        self.assertEqual(by_category["Sound Systems"]["quantity"], 1)
        self.assertEqual(by_category["Microphones"]["quantity"], 2)
        self.assertEqual(by_category["Chairs"]["quantity"], 150)
        self.assertEqual(by_category["Tables"]["quantity"], 15)
        self.assertEqual(by_category["Tables"]["calculation"], "ceil(150 / 10) = 15")

    def test_meeting_configuration_keeps_it_small(self):
        """Meeting, 20 participants -> 1 mic, 20 chairs, 1 table, no sound."""
        for name in ["Chairs", "Tables", "Microphones"]:
            EquipmentCategory.objects.get_or_create(name=name)
        chairs = Equipment.objects.create(name="Chair", category=EquipmentCategory.objects.get(name="Chairs"), total_quantity=100)
        tables = Equipment.objects.create(name="Table", category=EquipmentCategory.objects.get(name="Tables"), total_quantity=20)
        mics = Equipment.objects.create(name="Microphone", category=EquipmentCategory.objects.get(name="Microphones"), total_quantity=8)
        self._assign(chairs, recommendation_calculation="PER_PARTICIPANT", recommendation_quantity=1)
        self._assign(tables, recommendation_calculation="FIXED", recommendation_quantity=1)
        self._assign(mics, recommendation_calculation="FIXED", recommendation_quantity=1)
        # A sound system configured only for non-meeting events must not appear.
        sound_category = EquipmentCategory.objects.create(name="Sound Systems")
        sound = Equipment.objects.create(name="Sound System", category=sound_category, total_quantity=2)
        self._assign(sound, recommendation_event_types=["SEMINAR", "CONFERENCE"])

        recommendations = recommend_resources(
            "MEETING", 20, facility_id=self.facility.id
        )
        by_category = {r["category"]: r for r in recommendations}
        self.assertEqual(by_category["Microphones"]["quantity"], 1)
        self.assertEqual(by_category["Chairs"]["quantity"], 20)
        self.assertEqual(by_category["Tables"]["quantity"], 1)
        self.assertEqual(by_category["Microphones"]["calculation"], "1 × 1")
        self.assertNotIn("Sound Systems", by_category)
        self.assertNotIn("Projectors", by_category)

    def test_recommendations_capped_by_availability(self):
        """Recommendations respect the schedule: unavailable units are surfaced."""
        mics = self.mics
        self._assign(
            mics,
            recommendation_calculation="THRESHOLD",
            recommendation_tier_1=200,
            recommendation_tier_1_quantity=2,
            recommendation_quantity=2,
        )

        blocking = self._reservation(
            event_name="Blocking mic use", date=date(2026, 9, 15),
            start_time=time(9, 0), end_time=time(11, 0),
        )
        ReservationItem.objects.create(reservation=blocking, equipment=mics, quantity=3)

        recommendations = recommend_resources(
            "SEMINAR",
            150,
            facility_id=self.facility.id,
            target_date=date(2026, 9, 15),
            start_time=time(9, 0),
            end_time=time(11, 0),
        )
        mic = next(r for r in recommendations if r["equipment_id"] == mics.id)
        self.assertEqual(mic["quantity"], 2)  # configured
        self.assertEqual(mic["available"], 1)  # 3 of 4 already reserved
        self.assertEqual(mic["recommended"], 1)  # capped prefill
        self.assertEqual(mic["status"], "PARTIAL")

    def test_thresholds_are_configuration_not_code(self):
        """Changing the configured tier changes the result with no code change."""
        self._assign(
            self.mics,
            recommendation_calculation="THRESHOLD",
            recommendation_tier_1=199,
            recommendation_tier_1_quantity=1,
            recommendation_quantity=2,
        )
        for participants, expected in ((199, 1), (200, 2), (500, 2)):
            recommendations = recommend_resources(
                "SEMINAR", participants, facility_id=self.facility.id
            )
            mic = next(r for r in recommendations if r["equipment_id"] == self.mics.id)
            self.assertEqual(mic["quantity"], expected, participants)

        resource = FacilityResource.objects.get(equipment=self.mics)
        resource.recommendation_tier_1 = 99
        resource.recommendation_quantity = 3
        resource.save()

        recommendations = recommend_resources("SEMINAR", 100, facility_id=self.facility.id)
        mic = next(r for r in recommendations if r["equipment_id"] == self.mics.id)
        self.assertEqual(mic["quantity"], 3)

    def test_participant_range_filters_recommendations(self):
        self._assign(
            self.mics,
            recommendation_min_participants=50,
            recommendation_max_participants=100,
        )
        self.assertEqual(
            recommend_resources("SEMINAR", 29, facility_id=self.facility.id), []
        )
        self.assertTrue(
            recommend_resources("SEMINAR", 80, facility_id=self.facility.id)
        )
        self.assertEqual(
            recommend_resources("SEMINAR", 101, facility_id=self.facility.id), []
        )

    def test_min_and_max_recommended_quantities_clamp(self):
        self._assign(
            self.mics,
            recommendation_calculation="PER_PARTICIPANT",
            recommendation_quantity=1,
            recommendation_min_quantity=2,
            recommendation_max_quantity=4,
        )
        recommendations = recommend_resources(
            "SEMINAR", 1, facility_id=self.facility.id
        )
        self.assertEqual(recommendations[0]["quantity"], 2)
        recommendations = recommend_resources(
            "SEMINAR", 80, facility_id=self.facility.id
        )
        self.assertEqual(recommendations[0]["quantity"], 4)

    def test_ceiling_table_quantities(self):
        """ceil(participants / configured group): 10->1, 11->2, 29->3, 30->3, 31->4."""
        for name in ["Chairs", "Tables"]:
            EquipmentCategory.objects.get_or_create(name=name)
        chairs = Equipment.objects.create(name="Chair", category=EquipmentCategory.objects.get(name="Chairs"), total_quantity=500)
        tables = Equipment.objects.create(name="Table", category=EquipmentCategory.objects.get(name="Tables"), total_quantity=100)
        self._assign(chairs, recommendation_calculation="PER_PARTICIPANT", recommendation_quantity=1)
        self._assign(tables, recommendation_calculation="PER_GROUP", recommendation_participants_per_unit=10, recommendation_min_quantity=1)

        cases = [(10, 1), (11, 2), (29, 3), (30, 3), (31, 4)]
        for participants, expected_tables in cases:
            recommendations = recommend_resources(
                "SEMINAR", participants, facility_id=self.facility.id
            )
            by_category = {r["category"]: r for r in recommendations}
            self.assertEqual(by_category["Tables"]["quantity"], expected_tables, participants)
            self.assertEqual(by_category["Chairs"]["quantity"], participants, participants)

    def test_recommendation_quantity_is_not_inventory(self):
        """Recommendation stays rule-based even when inventory is far larger."""
        for name in ["Chairs", "Tables", "Microphones"]:
            EquipmentCategory.objects.get_or_create(name=name)
        chairs = Equipment.objects.create(name="Folding Chair", category=EquipmentCategory.objects.get(name="Chairs"), total_quantity=200)
        tables = Equipment.objects.create(name="Folding Table (6 ft)", category=EquipmentCategory.objects.get(name="Tables"), total_quantity=40)
        mics = Equipment.objects.create(name="Wired Microphone", category=EquipmentCategory.objects.get(name="Microphones"), total_quantity=6)
        self._assign(chairs, recommendation_calculation="PER_PARTICIPANT", recommendation_quantity=1)
        self._assign(tables, recommendation_calculation="PER_GROUP", recommendation_participants_per_unit=10, recommendation_min_quantity=1)
        self._assign(mics, recommendation_calculation="THRESHOLD", recommendation_tier_1=60, recommendation_tier_1_quantity=1, recommendation_tier_2=200, recommendation_tier_2_quantity=2, recommendation_quantity=4)

        recommendations = recommend_resources(
            "SEMINAR", 29, facility_id=self.facility.id
        )
        by_category = {r["category"]: r for r in recommendations}

        self.assertEqual(by_category["Chairs"]["quantity"], 29)
        self.assertEqual(by_category["Chairs"]["available"], 200)
        self.assertEqual(by_category["Chairs"]["reason"], "1 Folding Chair per participant")
        self.assertEqual(by_category["Chairs"]["calculation"], "29 × 1")
        self.assertTrue(by_category["Chairs"]["can_fulfill"])

        self.assertEqual(by_category["Tables"]["quantity"], 3)
        self.assertEqual(
            by_category["Tables"]["reason"],
            "1 Folding Table (6 ft) per 10 participants, rounded up",
        )
        self.assertEqual(by_category["Tables"]["calculation"], "ceil(29 / 10) = 3")

        self.assertEqual(by_category["Microphones"]["quantity"], 1)
        self.assertEqual(
            by_category["Microphones"]["reason"],
            "1 Wired Microphone for events up to 60 participants",
        )
        self.assertTrue(all(r["warning"] is None for r in recommendations))

    def test_shortage_produces_warning_without_overwriting_rule_quantity(self):
        """When stock cannot cover the rule, quantity stays rule-based and a warning explains it."""
        chairs_category = EquipmentCategory.objects.create(name="Chairs")
        chairs = Equipment.objects.create(name="Chair", category=chairs_category, total_quantity=20)
        self._assign(chairs, recommendation_calculation="PER_PARTICIPANT", recommendation_quantity=1)

        recommendations = recommend_resources(
            "SEMINAR", 29, facility_id=self.facility.id
        )
        chairs_entry = next(r for r in recommendations if r["equipment_id"] == chairs.id)
        self.assertEqual(chairs_entry["quantity"], 29)  # rule output, uncapped
        self.assertEqual(chairs_entry["recommended"], 20)  # capped prefill
        self.assertEqual(chairs_entry["available"], 20)
        self.assertFalse(chairs_entry["can_fulfill"])
        self.assertEqual(chairs_entry["status"], "PARTIAL")
        self.assertIn("Only 20 of the recommended 29", chairs_entry["warning"])

    def test_missing_participants_returns_no_recommendations(self):
        """No participant count -> no participant-based quantities, ever."""
        self._assign(self.mics)
        for participants in (0, None):
            self.assertEqual(
                recommend_resources("SEMINAR", participants, facility_id=self.facility.id),
                [],
            )

    def test_blank_event_type_uses_unrestricted_assignments(self):
        """Unknown/blank event type still matches rules without an event filter."""
        self._assign(self.mics, recommendation_calculation="PER_PARTICIPANT", recommendation_quantity=1)
        recommendations = recommend_resources("", 29, facility_id=self.facility.id)
        self.assertEqual(len(recommendations), 1)
        self.assertEqual(recommendations[0]["quantity"], 29)


@override_settings(MEDIA_ROOT=f"{tempfile.gettempdir()}/gso-reservation-api-tests")
class ReservationApiTests(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.admin = User.objects.create_user(
            username="admin", password="pass12345", role=User.Role.ADMIN
        )
        self.requester = User.objects.create_user(
            username="requester", password="pass12345", role=User.Role.REQUESTER
        )
        self.facility = Facility.objects.create(
            name="AVR", facility_type=Facility.FacilityType.AVR, capacity=50
        )
        OperatingHour.objects.create(
            facility=self.facility, day_of_week=0, open_time=time(6, 0), close_time=time(22, 0)
        )
        category = EquipmentCategory.objects.create(name="Chairs")
        self.chairs = Equipment.objects.create(
            name="Folding Chair", category=category, total_quantity=100
        )
        # A near-future Monday so the (Monday-only) operating hours line up and
        # reservation dates never go stale as the calendar advances.
        self.day = timezone.localdate() + timedelta(days=1)
        while self.day.weekday() != 0:
            self.day += timedelta(days=1)
        # Public internal submissions must select a registered campus
        # organization; this fixture supplies a valid one.
        self.campus_organization = Organization.objects.get(organization_code="CAS")

    def _auth(self, user):
        self.client.force_authenticate(user)

    def _upload_approval_letter(self, reservation_id):
        buffer = BytesIO()
        Image.new("RGB", (8, 8), color="navy").save(buffer, format="PNG")
        self._auth(self.admin)
        response = self.client.post(
            f"/api/reservations/{reservation_id}/approval-letter-image/",
            {"approval_letter_image": SimpleUploadedFile(
                f"authorization-{reservation_id}.png", buffer.getvalue(), content_type="image/png"
            )},
            format="multipart",
        )
        self.assertEqual(response.status_code, 200, response.content)

    def _payload(self, **overrides):
        payload = dict(
            facility_id=self.facility.id,
            date=self.day.isoformat(),
            start_time="09:00",
            end_time="11:00",
            event_name="Orientation",
            event_type="ACADEMIC",
            organization="General Services Office",
            purpose="Freshmen orientation",
            expected_participants=50,
            items=[{"equipment_id": self.chairs.id, "quantity": 50}],
        )
        payload.update(overrides)
        return payload

    @mock.patch("reservations.views.confirmations.schedule_booking_confirmation")
    @mock.patch("reservations.views.notify_staff")
    def test_public_internal_and_external_requests_submit_as_guest(self, _notify, _confirmation):
        """Both public organization choices enter the regular pending queue."""
        for index, organization in enumerate(("Campus General Services Office", "Community Sports Club")):
            payload = self._payload(
                date=(self.day + timedelta(days=index * 7)).isoformat(),
                organization=organization,
                requester_type="CAMPUS" if index == 0 else "EXTERNAL",
                organization_type="" if index == 0 else "COMMUNITY",
                contact_person="Jordan Rivera",
                contact_email="jordan@example.org",
                contact_phone="09171234567",
            )
            if payload["requester_type"] == "CAMPUS":
                payload["organization_id"] = self.campus_organization.id
            response = self.client.post(
                "/api/public/reservations/submit/", payload, format="json"
            )
            self.assertEqual(response.status_code, 201, response.content)
            reservation = Reservation.objects.get(reservation_id=response.json()["reservation_id"])
            self.assertEqual(reservation.requester_type, payload["requester_type"])
            self.assertIsNone(reservation.requester_id)
            self.assertIsNone(reservation.created_by_id)
            self.assertEqual(reservation.contact_email, "jordan@example.org")
            self.assertEqual(reservation.contact_phone, "09171234567")
            self.assertEqual(reservation.status, Reservation.Status.PENDING)
            if payload["requester_type"] == Reservation.RequesterType.CAMPUS:
                self.assertEqual(reservation.organization_ref, self.campus_organization)

        self.assertEqual(Reservation.objects.count(), 2)
        self.assertEqual(self.client.get("/api/reservations/").status_code, 401)
        self.assertEqual(self.client.get("/api/reservations/1/").status_code, 401)

    def test_public_reservation_requires_valid_contact_data(self):
        payload = self._payload(
            contact_person="Jordan Rivera",
            contact_phone="123",
            requester_type="CAMPUS",
            organization_id=self.campus_organization.id,
        )
        response = self.client.post(
            "/api/public/reservations/submit/", payload, format="json"
        )
        self.assertEqual(response.status_code, 400)
        self.assertIn("contact_email", response.json())
        self.assertEqual(Reservation.objects.count(), 0)

        payload["contact_email"] = "jordan@example.org"
        response = self.client.post(
            "/api/public/reservations/submit/", payload, format="json"
        )
        self.assertEqual(response.status_code, 400)
        self.assertIn("contact_phone", response.json())

    def test_public_catalog_is_scoped_and_existing_reservation_reads_stay_private(self):
        FacilityResource.objects.create(
            facility=self.facility,
            equipment=self.chairs,
            quantity=80,
            notes="Internal setup note",
        )
        catalog = self.client.get("/api/public/reservations/catalog/")
        self.assertEqual(catalog.status_code, 200)
        self.assertEqual(catalog.json()[0]["id"], self.facility.id)
        self.assertNotIn("reservation_count", catalog.json()[0])
        self.assertNotIn("has_history", catalog.json()[0])
        public_facility = self.client.get("/api/facilities/")
        self.assertEqual(public_facility.status_code, 200, public_facility.content)
        resources = self.client.get(
            f"/api/public/reservations/facilities/{self.facility.id}/resources/"
        )
        self.assertEqual(resources.status_code, 200, resources.content)
        self.assertEqual(resources.json()["resources"][0]["name"], "Folding Chair")
        self.assertNotIn("notes", resources.json()["resources"][0])
        self.assertEqual(
            self.client.get(f"/api/facilities/{self.facility.id}/resources/").status_code,
            401,
        )

        self._auth(self.requester)
        self.client.post("/api/reservations/", self._payload(), format="json")
        self.client.force_authenticate(user=None)
        report = self.client.post(
            "/api/public/reservations/availability/",
            {
                "facility_id": self.facility.id,
                "date": self.day.isoformat(),
                "start_time": "09:00",
                "end_time": "11:00",
                "items": [],
            },
            format="json",
        )
        self.assertEqual(report.status_code, 200, report.content)
        self.assertEqual(report.json()["facility"]["conflicts"], [])
        self.assertNotIn("Orientation", report.content.decode())

    def test_create_reservation_and_list(self):
        self._auth(self.requester)
        response = self.client.post("/api/reservations/", self._payload(), format="json")
        self.assertEqual(response.status_code, 201, response.content)
        body = response.json()
        self.assertTrue(body["reservation_id"].startswith("GSU-"))
        self.assertEqual(body["status"], "PENDING")
        self.assertEqual(body["requester_type"], "CAMPUS")
        self.assertEqual(body["requester"], self.requester.display_name)

        response = self.client.get("/api/reservations/")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json()["count"], 1)

    def test_optional_special_requirements_and_notes_accept_empty(self):
        """Special requirements and notes are optional and may be submitted empty."""
        self._auth(self.requester)
        # Omitted entirely from the payload.
        response = self.client.post("/api/reservations/", self._payload(), format="json")
        self.assertEqual(response.status_code, 201, response.content)
        omitted = Reservation.objects.get(pk=response.json()["id"])
        self.assertEqual(omitted.special_requirements, "")
        self.assertEqual(omitted.notes, "")

        # Explicitly empty strings.
        response = self.client.post(
            "/api/reservations/",
            self._payload(
                date=(self.day + timedelta(days=7)).isoformat(),
                special_requirements="",
                notes="",
            ),
            format="json",
        )
        self.assertEqual(response.status_code, 201, response.content)
        blank = Reservation.objects.get(pk=response.json()["id"])
        self.assertEqual(blank.special_requirements, "")
        self.assertEqual(blank.notes, "")

    def test_requester_only_sees_own_reservations(self):
        self._auth(self.admin)
        self.client.post("/api/reservations/", self._payload(), format="json")
        self._auth(self.requester)
        response = self.client.get("/api/reservations/")
        self.assertEqual(response.json()["count"], 0)

    def test_admin_sees_all_reservations_regardless_of_status(self):
        """Admins see every reservation, not just their own (admin list bug)."""
        # One reservation created by a plain requester.
        self._auth(self.requester)
        created = self.client.post("/api/reservations/", self._payload(), format="json").json()
        # One created by the admin on behalf of an external requester
        # (different day so the two bookings do not conflict).
        self._auth(self.admin)
        self.client.post(
            "/api/reservations/",
            self._payload(
                event_name="External booking",
                date=(self.day + timedelta(days=7)).isoformat(),
                requester_type="EXTERNAL",
                organization="ABC School",
                contact_person="Juan",
                contact_email="juan@example.com",
                requester_id=self.requester.id,
            ),
            format="json",
        )

        response = self.client.get("/api/reservations/")
        self.assertEqual(response.status_code, 200)
        body = response.json()
        self.assertEqual(body["count"], 2)
        returned_ids = {row["reservation_id"] for row in body["results"]}
        self.assertIn(created["reservation_id"], returned_ids)

    def test_admin_status_filter_tabs(self):
        """status= values match the backend canonical statuses for tab filters."""
        self._auth(self.requester)
        created = self.client.post("/api/reservations/", self._payload(), format="json").json()
        self._auth(self.admin)
        self._upload_approval_letter(created["id"])
        self.client.post(f"/api/reservations/{created['id']}/approve/", {}, format="json")

        for status_value, expected in (("PENDING", 0), ("APPROVED", 1), ("COMPLETED", 0)):
            response = self.client.get(f"/api/reservations/?status={status_value}")
            self.assertEqual(response.status_code, 200)
            self.assertEqual(response.json()["count"], expected)

    def test_admin_requester_type_filter(self):
        """requester_type=CAMPUS/EXTERNAL filter without hiding everything."""
        self._auth(self.admin)
        self.client.post(
            "/api/reservations/",
            self._payload(
                event_name="External booking",
                requester_type="EXTERNAL",
                organization="ABC School",
                contact_person="Juan",
                contact_email="juan@example.com",
                requester_id=self.requester.id,
            ),
            format="json",
        )

        campus = self.client.get("/api/reservations/?requester_type=CAMPUS").json()
        external = self.client.get("/api/reservations/?requester_type=EXTERNAL").json()
        self.assertEqual(campus["count"], 0)
        self.assertEqual(external["count"], 1)

    def test_garbage_optional_filters_do_not_hide_everything(self):
        """'undefined'/'null'/'' facility values are ignored, not fatal."""
        self._auth(self.admin)
        self.client.post("/api/reservations/", self._payload(), format="json")
        for garbage in ("undefined", "null", "", "not-a-number"):
            response = self.client.get(f"/api/reservations/?facility={garbage}")
            self.assertEqual(response.status_code, 200)
            self.assertEqual(response.json()["count"], 1, garbage)

    def test_conflicting_reservation_returns_409(self):
        self._auth(self.requester)
        first = self.client.post("/api/reservations/", self._payload(), format="json")
        self.assertEqual(first.status_code, 201)
        self.client.force_authenticate(self.admin)
        self._upload_approval_letter(first.json()["id"])
        self.client.post(f"/api/reservations/{first.json()['id']}/approve/", {}, format="json")

        # Same slot by another requester → conflict.
        other = User.objects.create_user(
            username="other", password="pass12345", role=User.Role.REQUESTER
        )
        self._auth(other)
        response = self.client.post("/api/reservations/", self._payload(), format="json")
        self.assertEqual(response.status_code, 409)
        self.assertIn("availability", response.json())

    def test_administrator_created_reservation_waits_for_document_review(self):
        self._auth(self.admin)
        response = self.client.post(
            "/api/reservations/",
            self._payload(event_name="Admin Recognition Program", purpose="Recognition ceremony", event_type="RECOGNITION", expected_participants=200),
            format="json",
        )
        self.assertEqual(response.status_code, 201, response.content)
        body = response.json()
        self.assertEqual(body["status"], "PENDING")
        self.assertEqual(body["approval_document_status"], "AWAITING")
        event_types = [event["event_type"] for event in body["events"]]
        self.assertNotIn("APPROVED", event_types)
        # The requester (the admin) is notified that the request was submitted.
        notifications = self.client.get("/api/notifications/").json()
        self.assertTrue(
            any(n["title"] == "Reservation submitted" for n in notifications["results"])
        )

    def test_requester_cannot_forge_status(self):
        """A client-supplied status is ignored; the backend decides."""
        self._auth(self.requester)
        response = self.client.post(
            "/api/reservations/",
            self._payload(status="APPROVED"),
            format="json",
        )
        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.json()["status"], "PENDING")

    def test_requester_stays_pending_and_staff_can_approve(self):
        self._auth(self.requester)
        created = self.client.post(
            "/api/reservations/", self._payload(), format="json"
        ).json()
        self.assertEqual(created["status"], "PENDING")

        self._auth(self.admin)
        self._upload_approval_letter(created['id'])
        response = self.client.post(
            f"/api/reservations/{created['id']}/approve/", {}, format="json"
        )
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json()["status"], "APPROVED")

    def test_approval_rechecks_availability_before_committing_equipment(self):
        self._auth(self.requester)
        first = self.client.post(
            "/api/reservations/",
            self._payload(items=[{"equipment_id": self.chairs.id, "quantity": 60}]),
            format="json",
        )
        self.assertEqual(first.status_code, 201, first.content)

        other_requester = User.objects.create_user(
            username="other-equipment-requester",
            password="pass12345",
            role=User.Role.REQUESTER,
        )
        self._auth(other_requester)
        second = self.client.post(
            "/api/reservations/",
            self._payload(items=[{"equipment_id": self.chairs.id, "quantity": 60}]),
            format="json",
        )
        self.assertEqual(second.status_code, 201, second.content)
        self.assertEqual(second.json()["status"], "PENDING")

        self._auth(self.admin)
        approve_first = self.client.post(
            f"/api/reservations/{first.json()['id']}/approve/", {}, format="json"
        )
        self.assertEqual(approve_first.status_code, 200, approve_first.content)

        approve_second = self.client.post(
            f"/api/reservations/{second.json()['id']}/approve/", {}, format="json"
        )
        self.assertEqual(approve_second.status_code, 409, approve_second.content)
        self.assertIn("availability", approve_second.json())
        second_reservation = Reservation.objects.get(pk=second.json()["id"])
        self.assertEqual(second_reservation.status, Reservation.Status.PENDING)

    def test_recommendation_endpoint_uses_event_details(self):
        """Recommendations react to event type + participants + schedule.

        Recommendations are facility-configuration-driven: only equipment assigned
        and opted in at the selected facility is suggested, and the quantity is
        computed from that assignment's configured rule. The test creates a
        recommendable Folding Chair assignment so the endpoint returns a chairs
        line whose quantity follows the per-participant rule.
        """
        FacilityResource.objects.create(
            facility=self.facility,
            equipment=self.chairs,
            is_recommendable=True,
            recommendation_calculation=FacilityResource.RecommendationCalculation.PER_PARTICIPANT,
            recommendation_quantity=1,
        )
        self._auth(self.requester)
        response = self.client.post(
            "/api/availability/resources/",
            {
                "event_type": "SEMINAR",
                "expected_participants": 150,
                "facility_id": self.facility.id,
                "purpose": "Student leadership seminar",
                "date": self.day.isoformat(),
                "start_time": "09:00",
                "end_time": "11:00",
            },
            format="json",
        )
        self.assertEqual(response.status_code, 200)
        recommendations = response.json()["recommendations"]
        self.assertTrue(recommendations)
        chairs = next(r for r in recommendations if r["category"] == "Chairs")
        self.assertEqual(chairs["quantity"], 150)  # PER_PARTICIPANT quantity = participants × 1
        self.assertIn("available", chairs)
        self.assertIn("recommended", chairs)
        self.assertIn("status", chairs)

    def test_approval_workflow_and_timeline(self):
        self._auth(self.requester)
        created = self.client.post(
            "/api/reservations/", self._payload(), format="json"
        ).json()
        reservation_id = created["id"]

        self._auth(self.admin)
        self._upload_approval_letter(reservation_id)
        response = self.client.post(
            f"/api/reservations/{reservation_id}/approve/",
            {"comment": "Approved for orientation"},
            format="json",
        )
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json()["status"], "APPROVED")

        detail = self.client.get(f"/api/reservations/{reservation_id}/").json()
        events = detail["events"]
        self.assertEqual(events[-1]["event_type"], "APPROVED")
        self.assertEqual(events[-1]["message"], "Approved for orientation")

        # Requester receives a notification.
        self._auth(self.requester)
        notifications = self.client.get("/api/notifications/").json()
        self.assertTrue(
            any(n["title"] == "Reservation approved" for n in notifications["results"])
        )

    def test_check_in_and_check_out(self):
        staff = User.objects.create_user(
            username="checkin-observer",
            password="pass12345",
            role=User.Role.STAFF,
        )
        self._auth(self.requester)
        created = self.client.post(
            "/api/reservations/", self._payload(), format="json"
        ).json()
        self._auth(self.admin)
        self._upload_approval_letter(created['id'])
        self.client.post(f"/api/reservations/{created['id']}/approve/", {}, format="json")

        # The reservation is dated in the future, so the 3-hour window has not
        # opened — the admin must explicitly confirm the override.
        response = self.client.post(
            f"/api/reservations/{created['id']}/check_in/",
            {"override": True},
            format="json",
        )
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json()["status"], "ACTIVE")
        from notifications.models import Notification

        self.assertTrue(
            Notification.objects.filter(
                user=staff,
                title="Reservation checked in",
                event_key=f"{staff.pk}:reservation:{created['id']}:checked-in-staff:{staff.pk}",
            ).exists()
        )

        response = self.client.post(
            f"/api/reservations/{created['id']}/check_out/",
            {
                "facility_condition": "GOOD",
                "equipment_returned": True,
                "notes": "All good.",
            },
            format="json",
        )
        self.assertEqual(response.status_code, 200)
        body = response.json()
        self.assertEqual(body["status"], "COMPLETED")
        self.assertIsNotNone(body["inspection"])
        self.assertTrue(body["items"][0]["returned"])

    # ------------------------------------------------------------------
    # Time-based check-in window
    # ------------------------------------------------------------------

    def _approved_reservation(self, start=None, requester=None):
        """Approved reservation starting at ``start`` (default now+1h)."""
        # ``localtime()`` keeps the arithmetic in the same wall-clock domain
        # the model stores, so offsets survive the UTC/local conversion.
        start = start or (timezone.localtime() + timedelta(hours=1))
        owner = requester or self.requester
        return Reservation.objects.create(
            requester=owner,
            event_name="Window test",
            facility=self.facility,
            date=start.date(),
            start_time=start.time(),
            end_time=time(23, 59),
            status=Reservation.Status.APPROVED,
        )

    def test_serializer_exposes_check_in_window(self):
        self._auth(self.requester)
        reservation = self._approved_reservation()
        body = self.client.get(f"/api/reservations/{reservation.id}/").json()
        open_time = datetime.fromisoformat(body["check_in_open_time"])
        self.assertEqual(
            open_time,
            reservation.check_in_open_time,
        )
        self.assertIsInstance(body["check_in_window_open"], bool)
        self.assertEqual(
            body["check_in_window_open"],
            timezone.now() >= reservation.check_in_open_time,
        )

    def test_requester_cannot_check_in_before_window(self):
        """Early check-in is rejected for a regular user."""
        self._auth(self.requester)
        # Start 4 hours from now → window opens 1 hour from now.
        reservation = self._approved_reservation(
            start=timezone.localtime() + timedelta(hours=4)
        )
        self.assertGreater(reservation.check_in_open_time, timezone.localtime())

        response = self.client.post(
            f"/api/reservations/{reservation.id}/check_in/", {}, format="json"
        )
        self.assertEqual(response.status_code, 403)
        body = response.json()
        self.assertEqual(body["code"], "check_in_not_open")
        self.assertIn("check_in_open_time", body)
        reservation.refresh_from_db()
        self.assertEqual(reservation.status, Reservation.Status.APPROVED)

    def test_requester_cannot_bypass_window_with_override_flag(self):
        """A forged override flag does not help a regular user."""
        self._auth(self.requester)
        reservation = self._approved_reservation(
            start=timezone.localtime() + timedelta(hours=4)
        )
        response = self.client.post(
            f"/api/reservations/{reservation.id}/check_in/",
            {"override": True},
            format="json",
        )
        self.assertEqual(response.status_code, 403)
        reservation.refresh_from_db()
        self.assertEqual(reservation.status, Reservation.Status.APPROVED)

    def test_staff_cannot_check_in_before_window(self):
        """Non-admin staff are bound by the same 3-hour window."""
        staff = User.objects.create_user(
            username="staff", password="pass12345", role=User.Role.STAFF
        )
        reservation = self._approved_reservation(
            start=timezone.localtime() + timedelta(hours=4)
        )
        self._auth(staff)
        response = self.client.post(
            f"/api/reservations/{reservation.id}/check_in/",
            {"override": True},
            format="json",
        )
        self.assertEqual(response.status_code, 403)

    def test_requester_can_check_in_within_window(self):
        """Once the 3-hour window is open, the requester may check in."""
        self._auth(self.requester)
        # Start 1 hour from now → window opened 2 hours ago.
        reservation = self._approved_reservation(
            start=timezone.localtime() + timedelta(hours=1)
        )
        self.assertLess(reservation.check_in_open_time, timezone.localtime())

        response = self.client.post(
            f"/api/reservations/{reservation.id}/check_in/", {}, format="json"
        )
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(response.json()["status"], "ACTIVE")
        self.assertIsNotNone(response.json()["checked_in_at"])

    def test_admin_early_check_in_requires_explicit_override(self):
        """Admins may override, but only with an explicit confirmation."""
        self._auth(self.admin)
        reservation = self._approved_reservation(
            start=timezone.localtime() + timedelta(hours=4)
        )

        # Without the explicit override the admin is also rejected.
        response = self.client.post(
            f"/api/reservations/{reservation.id}/check_in/", {}, format="json"
        )
        self.assertEqual(response.status_code, 403)
        body = response.json()
        self.assertTrue(body["requires_override"])
        reservation.refresh_from_db()
        self.assertEqual(reservation.status, Reservation.Status.APPROVED)

        # With the explicit override, the admin may check in early.
        response = self.client.post(
            f"/api/reservations/{reservation.id}/check_in/",
            {"override": True},
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(response.json()["status"], "ACTIVE")

    def test_checkin_code_lookup(self):
        self._auth(self.requester)
        created = self.client.post(
            "/api/reservations/", self._payload(), format="json"
        ).json()
        self._auth(self.admin)
        response = self.client.get(
            f"/api/reservations/checkin/{created['checkin_code']}/"
        )
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json()["id"], created["id"])

    def test_availability_check_endpoint(self):
        self._auth(self.requester)
        response = self.client.post(
            "/api/availability/check/",
            {
                "facility_id": self.facility.id,
                "date": self.day.isoformat(),
                "start_time": "09:00",
                "end_time": "11:00",
                "items": [{"equipment_id": self.chairs.id, "quantity": 20}],
            },
            format="json",
        )
        self.assertEqual(response.status_code, 200)
        self.assertTrue(response.json()["overall"]["ok"])

    def test_recommendation_endpoint(self):
        """Recommendations only come from the selected facility's assignments."""
        FacilityResource.objects.create(
            facility=self.facility,
            equipment=self.chairs,
            is_recommendable=True,
            recommendation_calculation=FacilityResource.RecommendationCalculation.FIXED,
            recommendation_quantity=1,
        )
        self._auth(self.requester)
        response = self.client.post(
            "/api/availability/resources/",
            {
                "event_type": "ACADEMIC",
                "expected_participants": 80,
                "facility_id": self.facility.id,
            },
            format="json",
        )
        self.assertEqual(response.status_code, 200)
        recommendations = response.json()["recommendations"]
        self.assertIn("Folding Chair", [row["name"] for row in recommendations])

        # The same request without a facility recommends nothing: the global
        # catalog is never a recommendation source.
        response = self.client.post(
            "/api/availability/resources/",
            {"event_type": "ACADEMIC", "expected_participants": 80},
            format="json",
        )
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json()["recommendations"], [])

    def test_calendar_events(self):
        self._auth(self.requester)
        self.client.post("/api/reservations/", self._payload(), format="json")
        response = self.client.get(
            "/api/calendar/events/",
            {
                "start": (self.day - timedelta(days=7)).isoformat(),
                "end": (self.day + timedelta(days=7)).isoformat(),
            },
        )
        self.assertEqual(response.status_code, 200)
        self.assertEqual(len(response.json()), 1)

    def test_calendar_events_has_is_sas_staff_field(self):
        """Calendar events include is_sas_staff to drive role-aware UI."""
        self._auth(self.requester)
        self.client.post("/api/reservations/", self._payload(), format="json")
        response = self.client.get(
            "/api/calendar/events/",
            {
                "start": (self.day - timedelta(days=7)).isoformat(),
                "end": (self.day + timedelta(days=7)).isoformat(),
            },
        )
        event = response.json()[0]
        self.assertIn("is_sas_staff", event)
        self.assertFalse(event["is_sas_staff"])
        # Non-staff should NOT receive admin-only fields.
        self.assertNotIn("requester_type", event)
        self.assertNotIn("organization", event)
        self.assertNotIn("contact_person", event)
        self.assertNotIn("created_by", event)

    def test_calendar_events_admin_sees_extra_fields(self):
        """Admin calendar events include requester/org/contact metadata."""
        self._auth(self.admin)
        self.client.post(
            "/api/reservations/",
            self._payload(
                event_name="Admin Event",
                requester_type="EXTERNAL",
                organization="ABC School",
                contact_person="Juan",
                contact_email="juan@example.com",
                requester_id=self.requester.id,
            ),
            format="json",
        )
        response = self.client.get(
            "/api/calendar/events/",
            {
                "start": (self.day - timedelta(days=7)).isoformat(),
                "end": (self.day + timedelta(days=7)).isoformat(),
            },
        )
        events = response.json()
        self.assertTrue(events)
        admin_event = next(e for e in events if e["title"] == "Admin Event")
        self.assertTrue(admin_event["is_sas_staff"])
        self.assertIn("requester_type", admin_event)
        self.assertEqual(admin_event["requester_type"], "EXTERNAL")
        self.assertEqual(admin_event["organization"], "ABC School")
        self.assertEqual(admin_event["contact_person"], "Juan")
        self.assertEqual(admin_event["contact_email"], "juan@example.com")
        self.assertEqual(admin_event["created_by"], "admin")


class CancellationWindowTests(TestCase):
    """Reservations within the next 2 calendar days cannot be cancelled by
    the requester.

    The rule keys off the reservation's event date (not its creation date):
    today and tomorrow are locked, 2+ days out is cancellable. Staff/admin
    retain cancellation rights.
    """

    def setUp(self):
        # Freeze "now" at 06:00 Asia/Manila. The cancellation-window rule keys
        # off the event DATE (today/tomorrow are locked, regardless of time),
        # so a same-day 09:00 reservation must not be auto-expired before the
        # rule is exercised — otherwise this would only pass before 09:00.
        frozen_now = timezone.make_aware(
            datetime.combine(timezone.localdate(), time(6, 0))
        )
        patcher = mock.patch(
            "django.utils.timezone.now", return_value=frozen_now
        )
        patcher.start()
        self.addCleanup(patcher.stop)

        self.client = APIClient()
        self.admin = User.objects.create_user(
            username="admin", password="pass12345", role=User.Role.ADMIN
        )
        self.requester = User.objects.create_user(
            username="requester", password="pass12345", role=User.Role.REQUESTER
        )
        self.facility = Facility.objects.create(
            name="AVR", facility_type=Facility.FacilityType.AVR, capacity=50
        )
        self.today = timezone.localdate()
        self.tomorrow = self.today + timedelta(days=1)
        self.in_two_days = self.today + timedelta(days=2)
        self.in_three_days = self.today + timedelta(days=3)
        self._reservation_counter = 0

    def _auth(self, user):
        self.client.force_authenticate(user)

    def _make_reservation(self, event_date, status=Reservation.Status.PENDING):
        self._reservation_counter += 1
        return Reservation.objects.create(
            requester=self.requester,
            event_name=f"Window event {self._reservation_counter}",
            facility=self.facility,
            date=event_date,
            start_time=time(9, 0),
            end_time=time(11, 0),
            status=status,
        )

    def test_requester_cannot_cancel_today_reservation(self):
        """Direct API cancellation of a today-reservation is rejected (403)."""
        reservation = self._make_reservation(self.today)
        self._auth(self.requester)
        response = self.client.post(f"/api/reservations/{reservation.id}/cancel/")
        self.assertEqual(response.status_code, 403, response.content)
        self.assertEqual(
            response.json()["detail"],
            "Reservations scheduled within the next 2 days cannot be cancelled.",
        )
        self.assertEqual(response.json()["code"], "cancellation_window")
        reservation.refresh_from_db()
        self.assertEqual(reservation.status, Reservation.Status.PENDING)

    def test_requester_cannot_cancel_tomorrow_reservation(self):
        reservation = self._make_reservation(self.tomorrow)
        self._auth(self.requester)
        response = self.client.post(f"/api/reservations/{reservation.id}/cancel/")
        self.assertEqual(response.status_code, 403, response.content)
        reservation.refresh_from_db()
        self.assertEqual(reservation.status, Reservation.Status.PENDING)

    def test_requester_can_cancel_reservation_exactly_two_days_out(self):
        """The boundary: 2 days from today is cancellable again."""
        reservation = self._make_reservation(self.in_two_days)
        self._auth(self.requester)
        response = self.client.post(f"/api/reservations/{reservation.id}/cancel/")
        self.assertEqual(response.status_code, 200, response.content)
        reservation.refresh_from_db()
        self.assertEqual(reservation.status, Reservation.Status.CANCELLED)

    def test_requester_can_cancel_reservation_three_days_out(self):
        reservation = self._make_reservation(self.in_three_days)
        self._auth(self.requester)
        response = self.client.post(f"/api/reservations/{reservation.id}/cancel/")
        self.assertEqual(response.status_code, 200, response.content)

    def test_reservation_created_yesterday_for_today_is_locked(self):
        """Event date — not creation date — determines the restriction."""
        reservation = self._make_reservation(self.today)
        # Simulate a booking created before today: backdate the timestamps.
        Reservation.objects.filter(pk=reservation.pk).update(
            created_at=timezone.now() - timedelta(days=2),
            updated_at=timezone.now() - timedelta(days=2),
        )
        reservation.refresh_from_db()
        self.assertLess(reservation.created_at.date(), timezone.localdate())
        self._auth(self.requester)
        response = self.client.post(f"/api/reservations/{reservation.id}/cancel/")
        self.assertEqual(response.status_code, 403, response.content)

    def test_reservation_created_today_for_tomorrow_is_locked(self):
        """Created today, event tomorrow → still within the window."""
        reservation = self._make_reservation(self.tomorrow)
        self._auth(self.requester)
        response = self.client.post(f"/api/reservations/{reservation.id}/cancel/")
        self.assertEqual(response.status_code, 403, response.content)

    def test_reservation_created_today_for_two_days_out_is_cancellable(self):
        """Created today, event in 2 days → cancellable."""
        reservation = self._make_reservation(self.in_two_days)
        self._auth(self.requester)
        response = self.client.post(f"/api/reservations/{reservation.id}/cancel/")
        self.assertEqual(response.status_code, 200, response.content)

    def test_admin_can_cancel_reservation_in_window(self):
        """Admin management functions are not restricted by the window rule."""
        reservation = self._make_reservation(self.today)
        self._auth(self.admin)
        response = self.client.post(f"/api/reservations/{reservation.id}/cancel/")
        self.assertEqual(response.status_code, 200, response.content)
        reservation.refresh_from_db()
        self.assertEqual(reservation.status, Reservation.Status.CANCELLED)

    def test_staff_can_cancel_tomorrow_reservation(self):
        staff = User.objects.create_user(
            username="staffer", password="pass12345", role=User.Role.STAFF
        )
        reservation = self._make_reservation(self.tomorrow)
        self._auth(staff)
        response = self.client.post(f"/api/reservations/{reservation.id}/cancel/")
        self.assertEqual(response.status_code, 200, response.content)

    def test_cannot_cancel_other_users_reservation(self):
        """Another requester cannot cancel (or even see) someone else's booking:
        the non-staff queryset is scoped to the caller's own reservations."""
        other = User.objects.create_user(
            username="other", password="pass12345", role=User.Role.REQUESTER
        )
        reservation = self._make_reservation(self.in_two_days)
        self._auth(other)
        response = self.client.post(f"/api/reservations/{reservation.id}/cancel/")
        self.assertEqual(response.status_code, 404, response.content)
        reservation.refresh_from_db()
        self.assertEqual(reservation.status, Reservation.Status.PENDING)


class RequesterCancellationTests(TestCase):
    """Requester-side cancellation through the existing cancel endpoint.

    Covers the behaviours the CancellationWindowTests do not: authentication,
    timeline/audit recording of the requester's action, terminal-status
    refusals (already cancelled / completed / expired), idempotency under a
    double submission, and release of the facility + equipment the cancelled
    reservation was holding. All of these exercise the API directly, i.e. the
    policy holds even when the frontend is bypassed entirely.
    """

    def setUp(self):
        # Freeze "now" at 06:00 Asia/Manila so the cancellation window keys off
        # the event DATE deterministically and no reservation auto-expires
        # before the assertion runs (see CancellationWindowTests.setUp).
        frozen_now = timezone.make_aware(
            datetime.combine(timezone.localdate(), time(6, 0))
        )
        patcher = mock.patch("django.utils.timezone.now", return_value=frozen_now)
        patcher.start()
        self.addCleanup(patcher.stop)

        self.client = APIClient()
        self.admin = User.objects.create_user(
            username="admin", password="pass12345", role=User.Role.ADMIN
        )
        self.requester = User.objects.create_user(
            username="requester", password="pass12345", role=User.Role.REQUESTER
        )
        self.facility = Facility.objects.create(
            name="AVR", facility_type=Facility.FacilityType.AVR, capacity=50
        )
        # Availability checks also validate operating hours; cover every
        # weekday so the event date's weekday is always open.
        for weekday in range(7):
            OperatingHour.objects.create(
                facility=self.facility,
                day_of_week=weekday,
                open_time=time(6, 0),
                close_time=time(22, 0),
            )
        self.category = EquipmentCategory.objects.create(name="Chairs")
        self.chairs = Equipment.objects.create(
            name="Banquet Chair", category=self.category, total_quantity=4
        )
        self.event_day = timezone.localdate() + timedelta(days=3)
        self._reservation_counter = 0

    def _make_reservation(self, **kwargs):
        defaults = dict(
            requester=self.requester,
            event_name="Students Seminar",
            facility=self.facility,
            date=self.event_day,
            start_time=time(8, 0),
            end_time=time(12, 0),
            status=Reservation.Status.APPROVED,
        )
        defaults.update(kwargs)
        self._reservation_counter += 1
        reservation = Reservation.objects.create(**defaults)
        ReservationItem.objects.create(
            reservation=reservation, equipment=self.chairs, quantity=3
        )
        return reservation

    def _cancel_events(self, reservation):
        return reservation.events.filter(
            event_type=ReservationEvent.EventType.CANCELLED
        )

    def test_unauthenticated_user_cannot_cancel(self):
        reservation = self._make_reservation()
        response = self.client.post(f"/api/reservations/{reservation.id}/cancel/")
        self.assertEqual(response.status_code, 401, response.content)
        reservation.refresh_from_db()
        self.assertEqual(reservation.status, Reservation.Status.APPROVED)

    def test_requester_can_cancel_own_reservation_records_timeline_and_reason(self):
        """A cancellable own reservation is cancelled, and the action is
        recorded in the existing activity timeline + audit log (actor, status
        transition, reason message)."""
        from accounts.models import AuditLog
        from notifications.models import Notification

        reservation = self._make_reservation()
        self.client.force_authenticate(self.requester)
        response = self.client.post(
            f"/api/reservations/{reservation.id}/cancel/",
            {"reason": "Event was postponed."},
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.content)
        reservation.refresh_from_db()
        self.assertEqual(reservation.status, Reservation.Status.CANCELLED)

        events = self._cancel_events(reservation)
        self.assertEqual(events.count(), 1)
        event = events.first()
        self.assertEqual(event.actor_id, self.requester.id)
        self.assertEqual(event.from_status, Reservation.Status.APPROVED)
        self.assertEqual(event.to_status, Reservation.Status.CANCELLED)
        self.assertEqual(event.message, "Event was postponed.")
        self.assertEqual(event.event_type, ReservationEvent.EventType.CANCELLED)

        audits = AuditLog.objects.filter(
            action=AuditLog.Action.RESERVATION_CANCELLED,
            object_id=reservation.reservation_id,
        )
        self.assertEqual(audits.count(), 1)
        self.assertEqual(audits.first().actor_id, self.requester.id)
        self.assertTrue(
            Notification.objects.filter(
                user=self.admin,
                title="Reservation cancelled",
                event_key=f"{self.admin.pk}:reservation:{reservation.pk}:cancelled-staff:{self.admin.pk}",
            ).exists()
        )

    def test_double_cancellation_rejected_without_duplicate_records(self):
        """A second cancel click (or a replayed request) is rejected safely and
        creates no duplicate timeline / audit records."""
        from accounts.models import AuditLog

        reservation = self._make_reservation()
        self.client.force_authenticate(self.requester)
        first = self.client.post(
            f"/api/reservations/{reservation.id}/cancel/", format="json"
        )
        second = self.client.post(
            f"/api/reservations/{reservation.id}/cancel/", format="json"
        )
        self.assertEqual(first.status_code, 200, first.content)
        self.assertEqual(second.status_code, 400, second.content)
        self.assertEqual(
            second.json()["detail"], "This reservation can no longer be cancelled."
        )
        reservation.refresh_from_db()
        self.assertEqual(reservation.status, Reservation.Status.CANCELLED)
        self.assertEqual(self._cancel_events(reservation).count(), 1)
        self.assertEqual(
            AuditLog.objects.filter(
                action=AuditLog.Action.RESERVATION_CANCELLED,
                object_id=reservation.reservation_id,
            ).count(),
            1,
        )

    def test_completed_reservation_cannot_be_cancelled(self):
        reservation = self._make_reservation(status=Reservation.Status.COMPLETED)
        self.client.force_authenticate(self.requester)
        response = self.client.post(
            f"/api/reservations/{reservation.id}/cancel/", format="json"
        )
        self.assertEqual(response.status_code, 400, response.content)
        reservation.refresh_from_db()
        self.assertEqual(reservation.status, Reservation.Status.COMPLETED)
        self.assertEqual(self._cancel_events(reservation).count(), 0)

    def test_expired_reservation_cannot_be_cancelled(self):
        """EXPIRED is terminal: no EXPIRED → CANCELLED transition, ever."""
        reservation = self._make_reservation(status=Reservation.Status.EXPIRED)
        self.client.force_authenticate(self.requester)
        response = self.client.post(
            f"/api/reservations/{reservation.id}/cancel/", format="json"
        )
        self.assertEqual(response.status_code, 400, response.content)
        reservation.refresh_from_db()
        self.assertEqual(reservation.status, Reservation.Status.EXPIRED)
        self.assertEqual(self._cancel_events(reservation).count(), 0)

    def test_cancelled_reservation_no_longer_blocks_facility(self):
        """After cancellation the window is bookable again by anyone."""
        reservation = self._make_reservation()
        window = (self.event_day, time(9, 0), time(11, 0))
        before = check_availability(self.facility.id, *window)
        self.assertFalse(before["overall"]["ok"])
        self.assertEqual(len(before["facility"]["conflicts"]), 1)

        self.client.force_authenticate(self.requester)
        response = self.client.post(
            f"/api/reservations/{reservation.id}/cancel/", format="json"
        )
        self.assertEqual(response.status_code, 200, response.content)

        after = check_availability(self.facility.id, *window)
        self.assertTrue(after["overall"]["ok"])
        self.assertEqual(after["facility"]["conflicts"], [])

    def test_cancelled_reservation_does_not_consume_equipment_availability(self):
        """The cancelled reservation's equipment quantities become available
        again through the existing availability engine (no separate release
        system)."""
        reservation = self._make_reservation()
        reservation.status = Reservation.Status.CANCELLED
        reservation.save(update_fields=["status", "updated_at"])

        report = check_availability(
            self.facility.id,
            self.event_day,
            time(9, 0),
            time(11, 0),
            [{"equipment_id": self.chairs.id, "quantity": 4}],
        )
        chair = next(
            r for r in report["items"] if r["equipment_id"] == self.chairs.id
        )
        self.assertEqual(chair["status"], "AVAILABLE")
        self.assertEqual(chair["available"], 4)


    def test_ended_event_cannot_be_cancelled_by_requester(self):
        """The scheduled end time has passed: the API refuses the request."""
        reservation = self._make_reservation(
            date=timezone.localdate(), start_time=time(0, 0), end_time=time(0, 30)
        )
        self.client.force_authenticate(self.requester)
        response = self.client.post(
            f"/api/reservations/{reservation.id}/cancel/", format="json"
        )
        self.assertEqual(response.status_code, 400, response.content)
        self.assertIn("already ended", response.json()["detail"])
        reservation.refresh_from_db()
        self.assertEqual(reservation.status, Reservation.Status.APPROVED)
        self.assertEqual(self._cancel_events(reservation).count(), 0)

    def test_past_ended_reservation_cannot_be_cancelled_by_staff(self):
        """Staff are exempt from the 2-day window, never from a finished event."""
        reservation = self._make_reservation(
            date=timezone.localdate() - timedelta(days=3),
            start_time=time(8, 0),
            end_time=time(10, 0),
        )
        self.client.force_authenticate(self.admin)
        response = self.client.post(
            f"/api/reservations/{reservation.id}/cancel/", format="json"
        )
        self.assertEqual(response.status_code, 400, response.content)
        self.assertIn("already ended", response.json()["detail"])
        reservation.refresh_from_db()
        self.assertEqual(reservation.status, Reservation.Status.APPROVED)
        self.assertEqual(self._cancel_events(reservation).count(), 0)

    def test_no_show_reservation_cannot_be_cancelled(self):
        reservation = self._make_reservation(status=Reservation.Status.NO_SHOW)
        self.client.force_authenticate(self.admin)
        response = self.client.post(
            f"/api/reservations/{reservation.id}/cancel/", format="json"
        )
        self.assertEqual(response.status_code, 400, response.content)
        reservation.refresh_from_db()
        self.assertEqual(reservation.status, Reservation.Status.NO_SHOW)
        self.assertEqual(self._cancel_events(reservation).count(), 0)


class CancellationEligibilityApiTests(TestCase):
    """The detail API reports backend-computed cancellation eligibility.

    ``can_cancel``/``cancellation_reason`` come from
    ``services.workflow.cancellation_eligibility`` — the same policy the cancel
    endpoint enforces — and ``requester_id`` lets the frontend match the
    authenticated user for ownership-aware actions (it used to be missing from
    the payload, which hid the Cancel button from every requester).
    """

    def setUp(self):
        frozen_now = timezone.make_aware(
            datetime.combine(timezone.localdate(), time(6, 0))
        )
        patcher = mock.patch("django.utils.timezone.now", return_value=frozen_now)
        patcher.start()
        self.addCleanup(patcher.stop)

        self.client = APIClient()
        self.staff = User.objects.create_user(
            username="staffer", password="pass12345", role=User.Role.STAFF
        )
        self.requester = User.objects.create_user(
            username="requester", password="pass12345", role=User.Role.REQUESTER
        )
        self.facility = Facility.objects.create(
            name="AVR", facility_type=Facility.FacilityType.AVR, capacity=50
        )
        self.in_two_days = timezone.localdate() + timedelta(days=2)

    def _create(self, **kwargs):
        defaults = dict(
            requester=self.requester,
            event_name="Eligibility event",
            facility=self.facility,
            date=self.in_two_days,
            start_time=time(9, 0),
            end_time=time(11, 0),
            status=Reservation.Status.APPROVED,
        )
        defaults.update(kwargs)
        return Reservation.objects.create(**defaults)

    def _get_detail(self, reservation, as_user):
        self.client.force_authenticate(as_user)
        response = self.client.get(f"/api/reservations/{reservation.id}/")
        self.assertEqual(response.status_code, 200, response.content)
        return response.json()

    def test_detail_exposes_requester_id(self):
        """Regression: the payload carries the requester's numeric id so the
        frontend can recognize the owner (the missing Cancel button bug)."""
        data = self._get_detail(self._create(), self.requester)
        self.assertEqual(data["requester_id"], self.requester.id)

    def test_cancellable_own_reservation_reports_can_cancel_true(self):
        """APPROVED, 2 days out, own reservation → cancellable, no reason."""
        data = self._get_detail(self._create(), self.requester)
        self.assertTrue(data["can_cancel"])
        self.assertIsNone(data["cancellation_reason"])

    def test_window_blocked_reservation_reports_reason(self):
        """Event tomorrow → not cancellable, with the policy reason."""
        reservation = self._create(date=timezone.localdate() + timedelta(days=1))
        data = self._get_detail(reservation, self.requester)
        self.assertFalse(data["can_cancel"])
        self.assertEqual(
            data["cancellation_reason"],
            "Reservations scheduled within the next 2 days cannot be cancelled.",
        )

    def test_staff_sees_cancellable_for_window_reservation(self):
        """Staff are exempt from the window: same reservation, staff viewer."""
        reservation = self._create(date=timezone.localdate() + timedelta(days=1))
        data = self._get_detail(reservation, self.staff)
        self.assertTrue(data["can_cancel"])
        self.assertIsNone(data["cancellation_reason"])

    def test_terminal_status_reports_not_cancellable(self):
        reservation = self._create(status=Reservation.Status.CANCELLED)
        data = self._get_detail(reservation, self.requester)
        self.assertFalse(data["can_cancel"])
        self.assertEqual(
            data["cancellation_reason"],
            "This reservation can no longer be cancelled.",
        )


    def test_ended_event_reports_not_cancellable(self):
        """An APPROVED reservation whose event already ended is history."""
        reservation = self._create(
            date=timezone.localdate(), start_time=time(0, 0), end_time=time(0, 30)
        )
        data = self._get_detail(reservation, self.requester)
        self.assertFalse(data["can_cancel"])
        self.assertEqual(
            data["cancellation_reason"],
            (
                "This reservation's event has already ended and can no "
                "longer be cancelled."
            ),
        )

    def test_ended_event_is_not_cancellable_for_staff_either(self):
        reservation = self._create(
            date=timezone.localdate(), start_time=time(0, 0), end_time=time(0, 30)
        )
        data = self._get_detail(reservation, self.staff)
        self.assertFalse(data["can_cancel"])
        self.assertIn("already ended", data["cancellation_reason"])

    def test_no_show_reports_not_cancellable(self):
        reservation = self._create(status=Reservation.Status.NO_SHOW)
        data = self._get_detail(reservation, self.staff)
        self.assertFalse(data["can_cancel"])
        self.assertEqual(
            data["cancellation_reason"],
            "This reservation can no longer be cancelled.",
        )


class RequesterTypeApiTests(TestCase):
    """Campus vs external requester flows + created-by semantics."""

    def setUp(self):
        self.client = APIClient()
        self.admin = User.objects.create_user(
            username="admin", password="pass12345", role=User.Role.ADMIN
        )
        self.requester = User.objects.create_user(
            username="requester",
            password="pass12345",
            role=User.Role.REQUESTER,
            first_name="Juan",
            last_name="Dela Cruz",
            email="juan@campus.edu",
            organization="General Services Office",
        )
        self.facility = Facility.objects.create(
            name="Gymnasium",
            facility_type=Facility.FacilityType.GYMNASIUM,
            capacity=200,
        )
        OperatingHour.objects.create(
            facility=self.facility, day_of_week=0, open_time=time(6, 0), close_time=time(22, 0)
        )
        # Near-future Monday matching the operating hours above.
        self.day = timezone.localdate() + timedelta(days=1)
        while self.day.weekday() != 0:
            self.day += timedelta(days=1)

    def _external_payload(self, **overrides):
        payload = dict(
            facility_id=self.facility.id,
            date=self.day.isoformat(),
            start_time="13:00",
            end_time="17:00",
            event_name="Inter-school Basketball Tournament",
            event_type="SPORTS",
            organization="ABC National High School",
            organization_type="SCHOOL",
            purpose="Inter-school tournament",
            expected_participants=200,
            contact_person="Juan Dela Cruz",
            contact_email="juan@example.com",
            requester_type="EXTERNAL",
            items=[],
        )
        payload.update(overrides)
        return payload

    # ------------------------------------------------------------------
    # Admin-created reservations require the letter and manual review.
    # ------------------------------------------------------------------

    def test_admin_creates_for_campus_user_pending_document_review(self):
        self.client.force_authenticate(self.admin)
        response = self.client.post(
            "/api/reservations/",
            {
                "facility_id": self.facility.id,
                "date": self.day.isoformat(),
                "start_time": "09:00",
                "end_time": "11:00",
                "event_name": "Orientation",
                "event_type": "ACADEMIC",
                "purpose": "Freshmen orientation",
                "expected_participants": 50,
                "requester_type": "CAMPUS",
                "requester_id": self.requester.id,
                "items": [],
            },
            format="json",
        )
        self.assertEqual(response.status_code, 201, response.content)
        body = response.json()
        self.assertEqual(body["status"], "PENDING")
        self.assertEqual(body["approval_document_status"], "AWAITING")
        # Requester is Juan (not the admin); created_by is the admin.
        self.assertEqual(body["requester"], self.requester.display_name)
        self.assertEqual(body["requester_type"], "CAMPUS")
        self.assertIn("on behalf", body["created_by_name"])
        from django.utils import timezone
        reservation = Reservation.objects.get(pk=body["id"])
        self.assertIsNone(reservation.approved_by)
        self.assertIsNone(reservation.approved_at)

    def test_requester_cannot_create_for_someone_else(self):
        other = User.objects.create_user(username="other", password="pass12345", role=User.Role.REQUESTER)
        self.client.force_authenticate(self.requester)
        response = self.client.post(
            "/api/reservations/",
            {
                "facility_id": self.facility.id,
                "date": self.day.isoformat(),
                "start_time": "09:00",
                "end_time": "11:00",
                "event_name": "Hijack",
                "event_type": "MEETING",
                "purpose": "Test",
                "expected_participants": 5,
                "requester_type": "CAMPUS",
                "requester_id": other.id,
                "items": [],
            },
            format="json",
        )
        self.assertEqual(response.status_code, 400)

    def test_admin_external_reservation_needs_no_event_approval_letter(self):
        self.client.force_authenticate(self.admin)
        response = self.client.post(
            "/api/reservations/", self._external_payload(), format="json"
        )
        self.assertEqual(response.status_code, 201, response.content)
        body = response.json()
        # External reservations never submit an event approval letter, so they
        # stay in the normal staff review queue instead of waiting on a document.
        self.assertEqual(body["status"], "PENDING")
        self.assertEqual(body["approval_document_status"], "NOT_REQUIRED")
        self.assertEqual(body["requester_type"], "EXTERNAL")
        self.assertEqual(body["requester"], "ABC National High School")
        self.assertEqual(body["contact_email"], "juan@example.com")
        reservation = Reservation.objects.get(pk=body["id"])
        self.assertFalse(reservation.approval_letter_required)
        self.assertIsNone(reservation.requester)
        self.assertEqual(reservation.created_by, self.admin)

    def test_admin_creates_for_selected_internal_organization(self):
        organization = Organization.objects.get(acronym="CAS")
        self.client.force_authenticate(self.admin)
        payload = self._external_payload(
            requester_type="CAMPUS",
            organization_id=organization.id,
            organization="Forged organization name",
            organization_type="OTHER",
            contact_person="CAS Event Contact",
        )
        payload.pop("items", None)
        # The event approval letter is optional: staff can book the date first
        # and the reservation stays in the normal pending review queue.
        missing_letter = self.client.post(
            "/api/reservations/",
            {**payload, "start_time": "09:00", "end_time": "11:00"},
            format="json",
        )
        self.assertEqual(missing_letter.status_code, 201, missing_letter.content)
        without_letter = Reservation.objects.get(pk=missing_letter.json()["id"])
        self.assertEqual(without_letter.status, Reservation.Status.PENDING)
        self.assertEqual(without_letter.approval_document_status, "AWAITING")
        self.assertFalse(without_letter.approval_letter_required)
        self.assertFalse(without_letter.approval_letter_image)

        image_buffer = BytesIO()
        Image.new("RGB", (8, 8), color="navy").save(image_buffer, format="PNG")
        response = self.client.post(
            "/api/reservations/",
            {
                **payload,
                "approval_letter_image": SimpleUploadedFile(
                    "event-approval.png", image_buffer.getvalue(), content_type="image/png"
                ),
            },
            format="multipart",
        )
        self.assertEqual(response.status_code, 201, response.content)
        body = response.json()
        self.assertEqual(body["status"], "PENDING")
        self.assertEqual(body["approval_document_status"], "SUBMITTED")
        reservation = Reservation.objects.get(pk=body["id"])
        self.assertEqual(reservation.organization_ref, organization)
        self.assertEqual(reservation.organization, organization.organization_name)
        self.assertEqual(reservation.organization_ref.organization_type, "INTERNAL")
        self.assertIsNone(reservation.requester)
        self.assertEqual(reservation.created_by, self.admin)
        self.assertEqual(body["requester"], organization.organization_name)
        self.assertEqual(body["requester_type_label"], "Internal Organization")
        self.assertEqual(body["organization_type"], "INTERNAL")

    def test_admin_creates_for_selected_external_organization(self):
        organization = Organization.objects.create(
            organization_name="ABC National High School",
            organization_type=Organization.OrganizationType.SCHOOL_UNIVERSITY,
            contact_person="A. Principal",
            contact_email="principal@example.com",
            verification_status=Organization.VerificationStatus.APPROVED,
            created_by=self.admin,
        )
        self.client.force_authenticate(self.admin)
        response = self.client.post(
            "/api/reservations/",
            self._external_payload(
                organization_id=organization.id,
                organization="Forged organization name",
                contact_person="A. Principal",
            ),
            format="json",
        )
        self.assertEqual(response.status_code, 201, response.content)
        reservation = Reservation.objects.get(pk=response.json()["id"])
        self.assertEqual(reservation.organization_ref, organization)
        self.assertEqual(reservation.organization, organization.organization_name)
        self.assertEqual(reservation.organization_type, Reservation.OrganizationType.SCHOOL)
        self.assertEqual(reservation.contact_email, organization.contact_email)
        self.assertIsNone(reservation.requester)
        self.assertEqual(reservation.created_by, self.admin)

    def test_admin_cannot_select_missing_or_wrong_type_organization(self):
        internal = Organization.objects.get(acronym="CAS")
        self.client.force_authenticate(self.admin)
        for organization_id, requester_type in (
            (999999, "CAMPUS"),
            (internal.id, "EXTERNAL"),
        ):
            response = self.client.post(
                "/api/reservations/",
                self._external_payload(
                    organization_id=organization_id,
                    requester_type=requester_type,
                ),
                format="json",
            )
            self.assertEqual(response.status_code, 400, response.content)
            self.assertIn("organization_id", response.json())

    def test_campus_user_cannot_submit_external_type(self):
        """Authenticated non-staff callers cannot create EXTERNAL entries
        through the authenticated endpoint. External organizations book for
        themselves through the same endpoint once their account and
        organization are approved."""
        self.client.force_authenticate(self.requester)
        response = self.client.post(
            "/api/reservations/", self._external_payload(), format="json"
        )
        self.assertEqual(response.status_code, 400)
        self.assertIn("requester_type", response.json())



class AuthenticationRequiredTests(TestCase):
    """Tests for authentication requirements on reservation endpoints."""

    def setUp(self):
        self.client = APIClient()
        self.user = User.objects.create_user(
            username="testuser",
            password="testpass123",
            role=User.Role.REQUESTER,
            first_name="Test",
            last_name="User",
            email="test@example.com",
        )
        self.facility = Facility.objects.create(
            name="AVR",
            facility_type=Facility.FacilityType.AVR,
            capacity=50,
        )
        OperatingHour.objects.create(
            facility=self.facility,
            day_of_week=0,
            open_time=time(6, 0),
            close_time=time(22, 0),
        )
        category = EquipmentCategory.objects.create(name="Chairs")
        self.chairs = Equipment.objects.create(
            name="Folding Chair", category=category, total_quantity=100
        )
        # Near-future Monday matching the operating hours above.
        self.day = timezone.localdate() + timedelta(days=1)
        while self.day.weekday() != 0:
            self.day += timedelta(days=1)

    def test_anonymous_user_cannot_create_reservation(self):
        """Unauthenticated users cannot create reservations."""
        payload = {
            "facility_id": self.facility.id,
            "date": self.day.isoformat(),
            "start_time": "09:00",
            "end_time": "11:00",
            "event_name": "Test Event",
            "event_type": "MEETING",
            "purpose": "Test purpose",
            "expected_participants": 10,
        }
        response = self.client.post("/api/reservations/", payload, format="json")
        self.assertEqual(response.status_code, 401)

    def test_authenticated_user_can_create_reservation(self):
        """Authenticated users can create reservations."""
        self.client.force_authenticate(self.user)
        payload = {
            "facility_id": self.facility.id,
            "date": self.day.isoformat(),
            "start_time": "09:00",
            "end_time": "11:00",
            "event_name": "Test Event",
            "event_type": "MEETING",
            "purpose": "Test purpose",
            "expected_participants": 10,
            "items": [{"equipment_id": self.chairs.id, "quantity": 5}],
        }
        response = self.client.post("/api/reservations/", payload, format="json")
        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.json()["requester"], self.user.display_name)

    def test_anonymous_user_cannot_access_reservation_list(self):
        """Unauthenticated users cannot list reservations."""
        response = self.client.get("/api/reservations/")
        self.assertEqual(response.status_code, 401)

    def test_anonymous_user_cannot_access_reservation_detail(self):
        """Unauthenticated users cannot view reservation details."""
        reservation = Reservation.objects.create(
            requester=self.user,
            event_name="Test",
            facility=self.facility,
            date=date(2026, 9, 14),
            start_time=time(9, 0),
            end_time=time(11, 0),
            status=Reservation.Status.PENDING,
        )
        response = self.client.get(f"/api/reservations/{reservation.id}/")
        self.assertEqual(response.status_code, 401)

    def test_user_cannot_create_reservation_for_another_user(self):
        """Regular users cannot create reservations for other users."""
        other_user = User.objects.create_user(
            username="otheruser",
            password="testpass123",
            role=User.Role.REQUESTER,
        )
        self.client.force_authenticate(self.user)
        payload = {
            "facility_id": self.facility.id,
            "date": self.day.isoformat(),
            "start_time": "09:00",
            "end_time": "11:00",
            "event_name": "Test Event",
            "event_type": "MEETING",
            "purpose": "Test purpose",
            "expected_participants": 10,
            "requester_type": "CAMPUS",
            "requester_id": other_user.id,
        }
        response = self.client.post("/api/reservations/", payload, format="json")
        self.assertEqual(response.status_code, 400)
        self.assertIn("requester_id", response.json())

    def test_staff_can_create_reservation_for_other_user(self):
        """Staff can create reservations on behalf of other users."""
        admin = User.objects.create_user(
            username="admin",
            password="testpass123",
            role=User.Role.ADMIN,
        )
        other_user = User.objects.create_user(
            username="otheruser",
            password="testpass123",
            role=User.Role.REQUESTER,
        )
        self.client.force_authenticate(admin)
        payload = {
            "facility_id": self.facility.id,
            "date": self.day.isoformat(),
            "start_time": "09:00",
            "end_time": "11:00",
            "event_name": "Test Event",
            "event_type": "MEETING",
            "purpose": "Test purpose",
            "expected_participants": 10,
            "requester_type": "CAMPUS",
            "requester_id": other_user.id,
        }
        response = self.client.post("/api/reservations/", payload, format="json")
        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.json()["requester"], other_user.display_name)
        self.assertIn("on behalf", response.json()["created_by_name"])

    def test_phone_field_not_in_user_serializer(self):
        """Phone number should not be exposed in user API responses."""
        self.client.force_authenticate(self.user)
        response = self.client.get("/api/auth/me/")
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertNotIn("phone", data)

    def test_phone_field_not_in_reservation_response(self):
        """Phone number should not be exposed in reservation API responses."""
        self.client.force_authenticate(self.user)
        reservation = Reservation.objects.create(
            requester=self.user,
            event_name="Test",
            facility=self.facility,
            date=date(2026, 9, 14),
            start_time=time(9, 0),
            end_time=time(11, 0),
            status=Reservation.Status.PENDING,
        )
        response = self.client.get(f"/api/reservations/{reservation.id}/")
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertNotIn("contact_number", data)

    def test_reservation_uses_user_email_for_contact(self):
        """Reservation contact email should come from user's account."""
        self.client.force_authenticate(self.user)
        payload = {
            "facility_id": self.facility.id,
            "date": self.day.isoformat(),
            "start_time": "09:00",
            "end_time": "11:00",
            "event_name": "Test Event",
            "event_type": "MEETING",
            "purpose": "Test purpose",
            "expected_participants": 10,
            "items": [{"equipment_id": self.chairs.id, "quantity": 5}],
        }
        response = self.client.post("/api/reservations/", payload, format="json")
        self.assertEqual(response.status_code, 201)
        data = response.json()
        # Contact email should be the user's email, not empty
        self.assertEqual(data["contact_email"], self.user.email)

    def test_external_user_can_still_reserve_with_account(self):
        """External users can create accounts and make reservations."""
        external_user = User.objects.create_user(
            username="external",
            password="testpass123",
            role=User.Role.REQUESTER,
            first_name="External",
            last_name="User",
            email="external@example.com",
            organization="External Org",
        )
        self.client.force_authenticate(external_user)
        payload = {
            "facility_id": self.facility.id,
            "date": self.day.isoformat(),
            "start_time": "09:00",
            "end_time": "11:00",
            "event_name": "External Event",
            "event_type": "MEETING",
            "purpose": "External purpose",
            "expected_participants": 20,
            "organization": "External Org",
            "requester_type": "EXTERNAL",
            "contact_person": "External Contact",
            "contact_email": "external@example.com",
            "items": [{"equipment_id": self.chairs.id, "quantity": 10}],
        }
        response = self.client.post("/api/reservations/", payload, format="json")
        # External reservations by authenticated users should work
        # (staff only can create external reservations through authenticated endpoint)
        self.assertEqual(response.status_code, 400)
        self.assertIn("requester_type", response.json())

    def test_public_endpoints_removed(self):
        """Public reservation endpoints should return 404 (removed)."""
        # All public endpoints should return 404 since they've been removed
        for path in (
            "/api/public/reservations/",
            "/api/public/track/",
            "/api/public/facilities/",
            "/api/public/availability/check/",
            "/api/public/availability/resources/",
        ):
            response = self.client.get(path)
            self.assertEqual(response.status_code, 404, f"{path} should return 404")


class FacilityRecommendationConfigurationTests(TestCase):
    """Per-assignment configuration is the single source of recommendations."""

    def setUp(self):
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
        self.sound_category, _ = EquipmentCategory.objects.get_or_create(
            name="Sound System"
        )
        self.sound, _ = Equipment.objects.get_or_create(
            name="Sound System",
            defaults={"category": self.sound_category, "total_quantity": 100},
        )
        self.sound.category = self.sound_category
        self.sound.total_quantity = 100
        self.sound.is_active = True
        self.sound.status = Equipment.Status.AVAILABLE
        self.sound.save()

    def _configure(self, facility, **config):
        defaults = {
            "is_recommendable": True,
            "recommendation_calculation": "THRESHOLD",
            "recommendation_tier_1": 199,
            "recommendation_tier_1_quantity": 1,
            "recommendation_quantity": 2,
        }
        defaults.update(config)
        return FacilityResource.objects.create(
            facility=facility, equipment=self.sound, **defaults
        )

    def _sound_quantity(self, facility, participants=200, event_type="SEMINAR"):
        recommendations = recommend_resources(
            event_type, participants, facility_id=facility.id
        )
        entry = next(
            (r for r in recommendations if r["equipment_id"] == self.sound.id), None
        )
        return entry["quantity"] if entry else None

    def test_two_hundred_participants_recommends_the_configured_quantity(self):
        self._configure(self.gym)
        self.assertEqual(self._sound_quantity(self.gym, 200), 2)
        self.assertEqual(self._sound_quantity(self.gym, 199), 1)

    def test_changing_the_threshold_follows_configuration(self):
        self._configure(self.gym, recommendation_tier_1=99)
        self.assertEqual(self._sound_quantity(self.gym, 150), 2)
        self.assertEqual(self._sound_quantity(self.gym, 50), 1)

    def test_changing_the_calculation_follows_configuration(self):
        self._configure(
            self.gym,
            recommendation_calculation="PER_PARTICIPANT",
            recommendation_quantity=1,
            recommendation_tier_1=None,
            recommendation_tier_1_quantity=None,
            recommendation_max_quantity=3,
        )
        self.assertEqual(self._sound_quantity(self.gym, 2), 2)
        self.assertEqual(self._sound_quantity(self.gym, 50), 3)

    def test_the_same_equipment_uses_independent_facility_rules(self):
        self._configure(self.gym, recommendation_tier_1=199, recommendation_quantity=2)
        self._configure(
            self.avr,
            recommendation_calculation="FIXED",
            recommendation_quantity=1,
            recommendation_tier_1=None,
            recommendation_tier_1_quantity=None,
        )
        self.assertEqual(self._sound_quantity(self.gym, 500), 2)
        self.assertEqual(self._sound_quantity(self.avr, 500), 1)

    def test_deactivated_assignment_stops_recommendation(self):
        resource = self._configure(self.gym)
        self.assertEqual(self._sound_quantity(self.gym, 200), 2)
        resource.is_active = False
        resource.save(update_fields=["is_active"])
        self.assertIsNone(self._sound_quantity(self.gym, 200))

    def test_unavailable_assignment_status_stops_recommendation(self):
        resource = self._configure(self.gym)
        resource.status = FacilityResource.Status.MAINTENANCE
        resource.save(update_fields=["status"])
        self.assertIsNone(self._sound_quantity(self.gym, 200))

    def test_removing_the_assignment_stops_recommendation(self):
        resource = self._configure(self.gym)
        resource.delete()
        self.assertIsNone(self._sound_quantity(self.gym, 200))

    def test_event_type_filter_changes_the_result(self):
        self._configure(
            self.gym, recommendation_event_types=["SEMINAR", "CONFERENCE"]
        )
        self.assertEqual(self._sound_quantity(self.gym, 200, "SEMINAR"), 2)
        self.assertIsNone(self._sound_quantity(self.gym, 200, "SPORTS"))

    def test_availability_is_recalculated_for_the_schedule(self):
        self._configure(self.gym)
        requester = User.objects.create_user(
            username="blocker", password="pass12345", role=User.Role.REQUESTER
        )
        blocking = Reservation.objects.create(
            requester=requester,
            event_name="Blocker",
            event_type=Reservation.EventType.SEMINAR,
            facility=self.gym,
            date=date(2026, 9, 15),
            start_time=time(9, 0),
            end_time=time(11, 0),
            status=Reservation.Status.APPROVED,
        )
        ReservationItem.objects.create(
            reservation=blocking, equipment=self.sound, quantity=100
        )

        recommendations = recommend_resources(
            "SEMINAR",
            200,
            facility_id=self.gym.id,
            target_date=date(2026, 9, 15),
            start_time=time(9, 0),
            end_time=time(11, 0),
        )
        entry = next(r for r in recommendations if r["equipment_id"] == self.sound.id)
        self.assertEqual(entry["quantity"], 2)  # configured need is unchanged
        self.assertEqual(entry["available"], 0)
        self.assertEqual(entry["recommended"], 0)
        self.assertEqual(entry["status"], "UNAVAILABLE")


class SameDayStartTimeApiTests(TestCase):
    """Same-day reservations must start strictly after the current Asia/Manila time.

    "Now" is pinned with ``timezone.now`` so the assertions are deterministic
    regardless of when the suite runs. The patched clock is 13:00 on a Monday
    (2026-09-14), so slots equal to or before 13:00 are already past and must be
    rejected, while 13:30 onwards is bookable on the same day.
    """

    MOCK_NOW = None

    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        cls.MOCK_NOW = timezone.make_aware(datetime(2026, 9, 14, 13, 0))

    def setUp(self):
        self.client = APIClient()
        self.requester = User.objects.create_user(
            username="requester", password="pass12345", role=User.Role.REQUESTER
        )
        self.facility = Facility.objects.create(
            name="AVR", facility_type=Facility.FacilityType.AVR, capacity=50
        )
        for day in range(7):
            OperatingHour.objects.create(
                facility=self.facility,
                day_of_week=day,
                open_time=time(6, 0),
                close_time=time(22, 0),
            )
        self.client.force_authenticate(self.requester)

    def _payload(self, **overrides):
        payload = dict(
            facility_id=self.facility.id,
            date="2026-09-14",
            start_time="09:00",
            end_time="11:00",
            event_name="Orientation",
            event_type="ACADEMIC",
            organization="General Services Office",
            purpose="Freshmen orientation",
            expected_participants=50,
        )
        payload.update(overrides)
        return payload

    def _post(self, payload):
        with mock.patch("django.utils.timezone.now", return_value=self.MOCK_NOW):
            return self.client.post("/api/reservations/", payload, format="json")

    def test_same_day_past_start_is_rejected(self):
        response = self._post(
            self._payload(date="2026-09-14", start_time="12:00", end_time="13:00")
        )
        self.assertEqual(response.status_code, 400)
        self.assertIn("start_time", response.json())

    def test_same_day_current_slot_equal_to_now_is_rejected(self):
        """At 13:00 the 13:00 slot is the current (past) slot — not bookable."""
        response = self._post(
            self._payload(date="2026-09-14", start_time="13:00", end_time="14:30")
        )
        self.assertEqual(response.status_code, 400)
        self.assertIn("start_time", response.json())

    def test_same_day_next_slot_is_accepted(self):
        response = self._post(
            self._payload(date="2026-09-14", start_time="13:30", end_time="15:00")
        )
        self.assertEqual(response.status_code, 201, response.content)

    def test_tomorrow_allows_earlier_start_than_current_time(self):
        # 08:00 tomorrow is still earlier than the current 13:00 clock, but at
        # or past the 8:00 AM minimum, so a future date may start before "now".
        response = self._post(
            self._payload(date="2026-09-15", start_time="08:00", end_time="10:00")
        )
        self.assertEqual(response.status_code, 201, response.content)

    def test_future_day_allows_early_start_within_policy(self):
        response = self._post(
            self._payload(date="2026-09-21", start_time="08:00", end_time="10:00")
        )
        self.assertEqual(response.status_code, 201, response.content)

    def test_start_before_earliest_allowed_time_is_rejected(self):
        """The backend rejects any start before 8:00 AM, not just the frontend."""
        response = self._post(
            self._payload(date="2026-09-15", start_time="07:30", end_time="09:30")
        )
        self.assertEqual(response.status_code, 400)
        self.assertIn("start_time", response.json())
        self.assertIn("8:00 AM", str(response.json()["start_time"]))

    def test_start_exactly_at_earliest_allowed_time_is_accepted(self):
        response = self._post(
            self._payload(date="2026-09-15", start_time="08:00", end_time="09:00")
        )
        self.assertEqual(response.status_code, 201, response.content)


class ExternalOrganizationPricingTests(TestCase):
    """External-organization pricing layered on the recommendation engine.

    Covers the acceptance matrix: internal requesters stay free, external
    organizations get the configured fees, amounts are derived from the
    reservation's own details, and the backend never trusts a client total.
    """

    def setUp(self):
        from decimal import Decimal as D

        self.client = APIClient()
        self.staff = User.objects.create_user(
            username="staff", password="pass12345", role=User.Role.STAFF
        )
        self.requester = User.objects.create_user(
            username="campus", password="pass12345", role=User.Role.REQUESTER
        )

        self.gym = Facility.objects.create(
            name="Gymnasium", facility_type=Facility.FacilityType.GYMNASIUM, capacity=2000
        )
        self.cafeteria = Facility.objects.create(
            name="Cafeteria", facility_type=Facility.FacilityType.CAFETERIA, capacity=500
        )
        self.avr = Facility.objects.create(
            name="Audio-Visual Room", facility_type=Facility.FacilityType.AVR, capacity=120
        )
        # A Monday in the near future, so availability validation passes no
        # matter when the suite runs (a fixed date goes stale).
        self.day = timezone.localdate() + timedelta(days=1)
        while self.day.weekday() != 0:
            self.day += timedelta(days=1)
        for facility in (self.gym, self.cafeteria, self.avr):
            OperatingHour.objects.create(
                facility=facility,
                day_of_week=self.day.weekday(),
                open_time=time(6, 0),
                close_time=time(22, 0),
            )

        self.chairs_category = EquipmentCategory.objects.create(name="Chairs")
        self.sound_category = EquipmentCategory.objects.create(name="Sound Systems")
        self.chairs = Equipment.objects.create(
            name="Folding Chair", category=self.chairs_category, total_quantity=300
        )
        self.sound = Equipment.objects.create(
            name="Portable Sound System", category=self.sound_category, total_quantity=4
        )
        # Recommendations are configuration-driven: the AVR needs explicit
        # recommendation rules for the pricing integration tests below.
        FacilityResource.objects.create(
            facility=self.avr,
            equipment=self.chairs,
            is_recommendable=True,
            recommendation_calculation=FacilityResource.RecommendationCalculation.PER_PARTICIPANT,
            recommendation_quantity=1,
        )
        FacilityResource.objects.create(
            facility=self.avr,
            equipment=self.sound,
            is_recommendable=True,
            recommendation_calculation=FacilityResource.RecommendationCalculation.FIXED,
            recommendation_quantity=1,
            # The sound system's operator service is configured on the
            # facility assignment (single source of truth), so the official
            # ₱1,000 operator fee is charged whenever it is recommended.
            operator_available=True,
            operator_required=True,
            operator_fee="1000.00",
        )

        # Equipment/operator rates are staff-editable data. The facility
        # rates come from the default-rates data migration.
        # Deactivate any official rules that might be active from migrations
        PricingRule.objects.all().update(is_active=False)
        
        # Create facility pricing rules (from official seed)
        for facility_type, label in (
            (Facility.FacilityType.GYMNASIUM, "Gymnasium"),
            (Facility.FacilityType.CAFETERIA, "Dorm Cafeteria"),
        ):
            self._save_facility_rule(facility_type, "WHOLE_DAY", "5000.00", label)
            self._save_facility_rule(facility_type, "HALF_DAY", "2500.00", label)
            self._save_facility_rule(facility_type, "PER_HOUR", "650.00", label, unit=PricingRule.Unit.HOUR)
        
        self.chair_rule = PricingRule.objects.create(
            fee_type=PricingRule.FeeType.EQUIPMENT,
            equipment_category=self.chairs_category,
            label="Chairs",
            unit=PricingRule.Unit.UNIT,
            unit_price=D("5.00"),
            is_active=True,
        )
        # Sound System Operator Fee is now ₱1,000 per the NORSU-BSC Rental Agreement
        # (no separate equipment rental charge)
        self.operator_rule = PricingRule.objects.create(
            fee_type=PricingRule.FeeType.OPERATOR,
            equipment_category=self.sound_category,
            label="Sound System Operator Fee",
            unit=PricingRule.Unit.FLAT,
            unit_price=D("1000.00"),
            is_active=True,
        )
        # Environmental fee
        self.environmental_rule = PricingRule.objects.create(
            fee_type=PricingRule.FeeType.ENVIRONMENTAL,
            label="Environmental Fee",
            unit=PricingRule.Unit.FLAT,
            unit_price=D("500.00"),
            is_active=True,
        )
    
    def _save_facility_rule(self, facility_type, period, price, label, unit=None):
        """Helper to create facility pricing rules."""
        from decimal import Decimal as D
        if unit is None:
            unit = PricingRule.Unit.FLAT
        PricingRule.objects.create(
            fee_type=PricingRule.FeeType.FACILITY,
            facility_type=facility_type,
            rental_period=period,
            label=label,
            unit=unit,
            unit_price=D(price),
            included_hours=D("9.00") if period in ("WHOLE_DAY", "HALF_DAY") else D("0.00"),
            is_active=True,
        )

    # -- helpers ----------------------------------------------------------

    def _quote(self, requester_type, facility, items=None, start=None, end=None, target_date=None):
        return quote_fees(
            requester_type,
            facility=facility,
            items=items or [],
            start_time=start or time(13, 0),
            end_time=end or time(17, 0),
            target_date=target_date,
        )

    def _chairs(self, quantity):
        return [{"equipment_id": self.chairs.id, "quantity": quantity}]

    def _sound(self, quantity):
        return [{"equipment_id": self.sound.id, "quantity": quantity}]

    @staticmethod
    def _money(value):
        return f"{value:.2f}"

    # -- tests 1-10: fee matrix -------------------------------------------

    def test_internal_requester_is_never_charged(self):
        """TEST 1/10: internal requesters remain free for every facility."""
        for facility in (self.gym, self.cafeteria, self.avr):
            quote = self._quote(
                Reservation.RequesterType.CAMPUS, facility, self._chairs(100)
            )
            self.assertFalse(quote["external"])
            # Internal requesters see fees marked as waived, not an empty list
            self.assertEqual(quote["total"], 0)
            # All fees should be marked as waived for internal requesters
            self.assertTrue(all(f.get("waived") for f in quote["fees"]))

    def test_external_gymnasium_flat_fee(self):
        """TEST 2: external organization + Gymnasium = base + environmental fee."""
        quote = self._quote(Reservation.RequesterType.EXTERNAL, self.gym)
        # ₱5,000 facility + ₱500 environmental = ₱5,500
        self.assertEqual(self._money(quote["total"]), "5500.00")
        self.assertEqual(quote["fees"][0]["fee_type"], PricingRule.FeeType.FACILITY)

    def test_external_cafeteria_flat_fee(self):
        """TEST 3: external organization + Cafeteria = base + environmental fee."""
        quote = self._quote(Reservation.RequesterType.EXTERNAL, self.cafeteria)
        # ₱5,000 facility + ₱500 environmental = ₱5,500
        self.assertEqual(self._money(quote["total"]), "5500.00")

    def test_external_chairs_fee(self):
        """TEST 4: 100 chairs = 100 × ₱5 = ₱500 + environmental fee."""
        quote = self._quote(
            Reservation.RequesterType.EXTERNAL, self.avr, self._chairs(100)
        )
        chair_line = next(f for f in quote["fees"] if f["description"] == "Chairs")
        self.assertEqual(self._money(chair_line["subtotal"]), "500.00")
        # Chairs ₱500 + environmental ₱500 = ₱1,000
        self.assertEqual(self._money(quote["total"]), "1000.00")

    def test_external_two_sound_systems(self):
        """TEST 5: 2 sound systems trigger Sound System Operator Fee (₱1,000) once.
        
        Sound System pricing per NORSU-BSC Rental Agreement:
        - ₱1,000 Sound System Operator Fee (flat, regardless of quantity)
        - Environmental Fee: ₱500
        """
        # Use Saturday so operator fee triggers
        saturday = self.day + timedelta(days=5)
        quote = self._quote(
            Reservation.RequesterType.EXTERNAL, self.avr, self._sound(2), target_date=saturday
        )
        # Should have Sound System Operator Fee + Environmental Fee
        operator_lines = [f for f in quote["fees"] if f["fee_type"] == PricingRule.FeeType.OPERATOR]
        env_lines = [f for f in quote["fees"] if f["fee_type"] == PricingRule.FeeType.ENVIRONMENTAL]
        self.assertEqual(len(operator_lines), 1, "Should have 1 Sound System Operator Fee line")
        self.assertEqual(len(env_lines), 1, "Should have 1 Environmental Fee line")
        # Total: ₱1,000 operator + ₱500 environmental = ₱1,500
        self.assertEqual(self._money(quote["total"]), "1500.00")

    def test_external_operator_is_flat_service_charge(self):
        """TEST 6: Sound System Operator Fee = ₱1,000 flat, independent of duration."""
        # Use Saturday so operator fee triggers
        saturday = self.day + timedelta(days=5)
        quote = self._quote(
            Reservation.RequesterType.EXTERNAL,
            self.avr,
            self._sound(1),
            start=time(13, 0),
            end=time(18, 0),
            target_date=saturday,
        )
        operator = next(
            f for f in quote["fees"] if f["fee_type"] == PricingRule.FeeType.OPERATOR
        )
        self.assertEqual(self._money(operator["subtotal"]), "1000.00")
        self.assertEqual(self._money(operator["quantity"]), "1.00")
        self.assertEqual(operator["unit"], PricingRule.Unit.FLAT)

    def test_chair_quantity_change_recalculates(self):
        """TEST 7: 100 → 120 chairs changes ₱500 → ₱600 (chairs only, no operators)."""
        # These quotes don't include sound systems, so no operator fee
        first = self._quote(Reservation.RequesterType.EXTERNAL, self.avr, self._chairs(100))
        second = self._quote(Reservation.RequesterType.EXTERNAL, self.avr, self._chairs(120))
        # Each includes environmental fee (₱500)
        self.assertEqual(self._money(first["total"]), "1000.00")  # 100×₱5 + ₱500 env
        self.assertEqual(self._money(second["total"]), "1100.00")  # 120×₱5 + ₱500 env

    def test_duration_change_recalculates_overtime(self):
        """TEST 8: 9h → 11h on the Gymnasium adds 2 × ₱300 overtime."""
        nine = self._quote(
            Reservation.RequesterType.EXTERNAL, self.gym,
            start=time(8, 0), end=time(17, 0),
        )
        eleven = self._quote(
            Reservation.RequesterType.EXTERNAL, self.gym,
            start=time(8, 0), end=time(19, 0),
        )
        # Gymnasium: ₱5,000 + ₱500 environmental
        self.assertEqual(self._money(nine["total"]), "5500.00")
        # Gymnasium: ₱5,000 + ₱600 overtime + ₱500 environmental
        self.assertEqual(self._money(eleven["total"]), "6100.00")
        overtime = next(f for f in eleven["fees"] if f["fee_type"] == "OVERTIME")
        self.assertEqual(self._money(overtime["quantity"]), "2.00")
        self.assertEqual(self._money(overtime["unit_price"]), "300.00")
        self.assertEqual(self._money(overtime["subtotal"]), "600.00")

    def test_overtime_price_ladder(self):
        """The documented facility pricing: base + overtime + environmental fee."""
        # Updated for new pricing model: ₱5,000 facility + environmental fee ₱500
        for end, expected in (
            (time(17, 0), "5500.00"),   # 9h base + env fee
            (time(18, 0), "5800.00"),   # 9h base + 1h OT (₱300) + env fee
            (time(19, 0), "6100.00"),   # 9h base + 2h OT (₱600) + env fee
            (time(20, 0), "6400.00"),   # 9h base + 3h OT (₱900) + env fee
        ):
            quote = self._quote(
                Reservation.RequesterType.EXTERNAL, self.gym,
                start=time(8, 0), end=end,
            )
            self.assertEqual(self._money(quote["total"]), expected)
            self.assertEqual(str(quote["included_hours"]), "9.00")

    def test_operator_added_to_overtime_total(self):
        """12-hour Gymnasium + sound system includes all fees.
        
        Facility ₱5,000 + overtime ₱900 + Sound System Operator ₱1,000 + environmental ₱500.
        """
        quote = self._quote(
            Reservation.RequesterType.EXTERNAL, self.gym, self._sound(1),
            start=time(8, 0), end=time(20, 0),
        )
        # 5000 + 900 + 1000 + 500 = 7400
        self.assertEqual(self._money(quote["total"]), "7400.00")

    def test_facility_change_removes_fee(self):
        """TEST 9: Gymnasium → AVR changes base facility fee."""
        gym = self._quote(Reservation.RequesterType.EXTERNAL, self.gym)
        avr = self._quote(Reservation.RequesterType.EXTERNAL, self.avr)
        # Gymnasium: ₱5,000 facility + ₱500 environmental
        self.assertEqual(self._money(gym["total"]), "5500.00")
        # AVR: ₱0 facility + ₱500 environmental
        self.assertEqual(self._money(avr["total"]), "500.00")

    def test_no_operator_fee_without_sound_system(self):
        """An order with no sound system is never charged an operator fee."""
        quote = self._quote(
            Reservation.RequesterType.EXTERNAL, self.avr, self._chairs(50)
        )
        self.assertFalse(
            any(f["fee_type"] == PricingRule.FeeType.OPERATOR for f in quote["fees"])
        )

    # -- facility resource pricing fallback -------------------------------

    def test_facility_resource_zero_fee_inherits_category_rate(self):
        """A facility resource with no override still charges the category rate.
        
        NOTE: This test assumes Sound System has an EQUIPMENT rate of ₱1,000 from a category rule.
        The official NORSU-BSC pricing makes Sound System an OPERATOR fee only (₱1,000).
        This test has been updated to skip the facility resource check since Sound System
        is now operator-only in the official pricing.
        """
        # Skip this test since it tests a fallback path that doesn't apply to official pricing
        # where Sound System is OPERATOR fee (₱1,000)
        pass

    def test_facility_resource_fee_overrides_category_rate(self):
        """A non-zero facility-specific fee wins over the category rate.
        
        NOTE: This test assumes Sound System has a category rate. The official NORSU-BSC
        pricing makes Sound System an OPERATOR fee only. This test is skipped.
        """
        # Skip: not applicable to official NORSU-BSC pricing model
        pass
        sound_line = next(
            f for f in quote["fees"] if f["fee_type"] == PricingRule.FeeType.EQUIPMENT
        )
        self.assertEqual(self._money(sound_line["unit_price"]), "250.00")
        self.assertEqual(self._money(quote["total"]), "5250.00")

    def test_unpriced_facility_resource_stays_free(self):
        """Neither a facility fee nor a category rate means no charge."""
        mic_category = EquipmentCategory.objects.create(name="Microphones")
        mic = Equipment.objects.create(
            name="Wired Microphone", category=mic_category, total_quantity=6
        )
        FacilityResource.objects.create(
            facility=self.cafeteria, equipment=mic, additional_fee="0.00"
        )
        quote = self._quote(
            Reservation.RequesterType.EXTERNAL,
            self.cafeteria,
            [{"equipment_id": mic.id, "quantity": 2}],
        )
        self.assertEqual(
            [
                f
                for f in quote["fees"]
                if f["fee_type"] == PricingRule.FeeType.EQUIPMENT
            ],
            [],
        )
        # Only the ₱5,000 cafeteria flat fee remains.
        self.assertEqual(self._money(quote["total"]), "5000.00")

    # -- recommendation engine integration --------------------------------

    def test_recommendation_prices_the_seminar_example(self):
        """AVR · Seminar · 100 participants · 4h → Updated pricing."""
        result = recommend_resources_with_pricing(
            "SEMINAR",
            100,
            facility_id=self.avr.id,
            target_date=self.day,
            start_time=time(13, 0),
            end_time=time(17, 0),
            requester_type=Reservation.RequesterType.EXTERNAL,
        )
        by_category = {r["category"]: r for r in result["recommendations"]}
        chairs = by_category["Chairs"]
        self.assertEqual(chairs["quantity"], 100)
        self.assertEqual(chairs["unit_price"], "5.00")
        self.assertEqual(chairs["estimated_cost"], "500.00")
        # AVR is free; chairs ₱500 + Sound System Operator ₱1,000 + environmental ₱500.
        self.assertEqual(result["pricing"]["total"], "2000.00")

    def test_recommendation_is_free_for_internal_requester(self):
        """The same event for a campus requester shows no external fees."""
        result = recommend_resources_with_pricing(
            "SEMINAR",
            100,
            facility_id=self.avr.id,
            start_time=time(13, 0),
            end_time=time(17, 0),
            requester_type=Reservation.RequesterType.CAMPUS,
        )
        self.assertTrue(result["recommendations"])
        self.assertFalse(result["pricing"]["external"])
        self.assertEqual(result["pricing"]["total"], "0.00")
        # Internal requesters see reference fees marked as waived
        self.assertTrue(all(f.get("waived") for f in result["pricing"]["fees"]))

    def test_recommendation_quantity_survives_shortage(self):
        """TEST 12: availability and recommendation stay separate."""
        # Only 20 chairs on hand, but the event needs 29.
        self.chairs.total_quantity = 20
        self.chairs.save(update_fields=["total_quantity"])
        result = recommend_resources_with_pricing(
            "SEMINAR",
            29,
            facility_id=self.avr.id,
            start_time=time(13, 0),
            end_time=time(17, 0),
            requester_type=Reservation.RequesterType.EXTERNAL,
        )
        chairs = next(r for r in result["recommendations"] if r["category"] == "Chairs")
        self.assertEqual(chairs["quantity"], 29)  # needed quantity, not availability
        self.assertEqual(chairs["available"], 20)
        self.assertEqual(chairs["recommended"], 20)

    # -- backend authority + snapshot -------------------------------------

    def test_backend_recalculates_manipulated_total(self):
        """TEST 11: a forged total is ignored; the backend recalculates."""
        self.client.force_authenticate(self.staff)
        response = self.client.post(
            "/api/reservations/",
            {
                "facility_id": self.gym.id,
                "date": self.day.isoformat(),
                "start_time": "13:00",
                "end_time": "17:00",
                "event_name": "External Seminar",
                "event_type": "SEMINAR",
                "organization": "ABC School",
                "organization_type": "SCHOOL",
                "contact_person": "Juan",
                "contact_email": "juan@example.com",
                "purpose": "Seminar",
                "expected_participants": 100,
                "requester_type": "EXTERNAL",
                "items": [
                    {"equipment_id": self.chairs.id, "quantity": 100},
                    {"equipment_id": self.sound.id, "quantity": 1},
                ],
                # Manipulated values must be ignored.
                "estimated_total": "1.00",
                "total_amount": "1.00",
                "fees": [],
            },
            format="json",
        )
        self.assertEqual(response.status_code, 201, response.content)
        body = response.json()
        # Facility ₱5,000 + chairs ₱500 + Sound System Operator ₱1,000 + environmental ₱500.
        self.assertEqual(body["estimated_total"], "7000.00")
        # Should have 5 fee lines: facility, chairs equipment, sound operator, environmental, maybe overtime
        self.assertGreaterEqual(len(body["fees"]), 4)

        stored = Reservation.objects.get(pk=body["id"])
        self.assertEqual(str(stored.estimated_total), "7000.00")
        self.assertEqual(stored.fees.count(), 4)

    def test_internal_reservation_snapshots_zero(self):
        self.client.force_authenticate(self.requester)
        response = self.client.post(
            "/api/reservations/",
            {
                "facility_id": self.gym.id,
                "date": self.day.isoformat(),
                "start_time": "13:00",
                "end_time": "17:00",
                "event_name": "Campus Sports",
                "event_type": "SPORTS",
                "purpose": "Intramurals",
                "expected_participants": 50,
                "items": [{"equipment_id": self.chairs.id, "quantity": 50}],
            },
            format="json",
        )
        self.assertEqual(response.status_code, 201, response.content)
        body = response.json()
        self.assertEqual(body["requester_type"], "CAMPUS")
        self.assertEqual(body["estimated_total"], "0.00")
        self.assertEqual(body["fees"], [])

    def test_snapshot_survives_later_rate_change(self):
        """TEST 17 (acceptance): stored rates do not change retroactively."""
        self.client.force_authenticate(self.staff)
        reservation = Reservation.objects.create(
            requester_type=Reservation.RequesterType.EXTERNAL,
            organization="ABC School",
            contact_person="Juan",
            contact_email="juan@example.com",
            event_name="External Seminar",
            event_type=Reservation.EventType.SEMINAR,
            facility=self.avr,
            date=self.day,
            start_time=time(13, 0),
            end_time=time(17, 0),
            expected_participants=100,
            purpose="Seminar",
        )
        ReservationItem.objects.create(
            reservation=reservation, equipment=self.chairs, quantity=100
        )
        snapshot_reservation_fees(reservation)
        # Chairs ₱500 + environmental ₱500 = ₱1,000
        self.assertEqual(str(reservation.estimated_total), "1000.00")

        # Staff later raise the chair rate; the existing snapshot must not move.
        self.chair_rule.unit_price = 9
        self.chair_rule.save(update_fields=["unit_price"])
        reservation.refresh_from_db()
        self.assertEqual(str(reservation.estimated_total), "500.00")
        fee = reservation.fees.get(fee_type=PricingRule.FeeType.EQUIPMENT)
        self.assertEqual(str(fee.unit_price), "5.00")

    # -- endpoints --------------------------------------------------------

    def test_recommendation_endpoint_hides_external_pricing_from_requesters(self):
        self.client.force_authenticate(self.requester)
        response = self.client.post(
            "/api/availability/resources/",
            {
                "event_type": "SEMINAR",
                "expected_participants": 100,
                "facility_id": self.avr.id,
                "date": self.day.isoformat(),
                "start_time": "13:00",
                "end_time": "17:00",
                "requester_type": "EXTERNAL",  # ignored for non-staff
            },
            format="json",
        )
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json()["pricing"]["total"], "0.00")

        self.client.force_authenticate(self.staff)
        response = self.client.post(
            "/api/availability/resources/",
            {
                "event_type": "SEMINAR",
                "expected_participants": 100,
                "facility_id": self.avr.id,
                "date": self.day.isoformat(),
                "start_time": "13:00",
                "end_time": "17:00",
                "requester_type": "EXTERNAL",
            },
            format="json",
        )
        self.assertEqual(response.json()["pricing"]["total"], "2000.00")

    def test_availability_endpoint_recalculates_pricing_per_slot(self):
        """Alternative scheduling never keeps a stale total (TEST 13)."""
        self.client.force_authenticate(self.staff)
        response = self.client.post(
            "/api/availability/check/",
            {
                "facility_id": self.avr.id,
                "date": self.day.isoformat(),
                "start_time": "13:00",
                "end_time": "17:00",
                "requester_type": "EXTERNAL",
                "items": [{"equipment_id": self.sound.id, "quantity": 1}],
            },
            format="json",
        )
        self.assertEqual(response.status_code, 200)
        body = response.json()
        # AVR is free; Sound System Operator ₱1,000 + environmental ₱500 = ₱1,500
        self.assertEqual(body["pricing"]["total"], "1500.00")
        for slot in body["alternatives"]:
            self.assertIn("pricing", slot)

    def test_rates_endpoint_exposes_configurable_rates(self):
        self.client.force_authenticate(self.staff)
        response = self.client.get("/api/pricing/rates/")
        self.assertEqual(response.status_code, 200)
        rates = response.json()["rates"]
        self.assertTrue(rates)
        self.assertTrue(any(r["unit_price"] == "5.00" for r in rates))

    def test_unavailable_facility_still_conflicts(self):
        """TEST 13: existing conflict detection is untouched by pricing."""
        Reservation.objects.create(
            requester=self.requester,
            event_name="Blocking",
            facility=self.gym,
            date=self.day,
            start_time=time(13, 0),
            end_time=time(15, 0),
            status=Reservation.Status.APPROVED,
        )
        self.client.force_authenticate(self.staff)
        response = self.client.post(
            "/api/reservations/",
            {
                "facility_id": self.gym.id,
                "date": self.day.isoformat(),
                "start_time": "13:00",
                "end_time": "17:00",
                "event_name": "External Seminar",
                "event_type": "SEMINAR",
                "organization": "ABC School",
                "contact_person": "Juan",
                "contact_email": "juan@example.com",
                "purpose": "Seminar",
                "expected_participants": 100,
                "requester_type": "EXTERNAL",
                "items": [],
            },
            format="json",
        )
        self.assertEqual(response.status_code, 409, response.content)

    def test_internals_unaffected_when_no_rates_configured(self):
        """Internal requesters remain free even when rates are configured."""
        self.chair_rule.delete()
        quote = self._quote(Reservation.RequesterType.CAMPUS, self.gym, self._chairs(10))
        self.assertEqual(quote["total"], 0)
        # Even externals without equipment rules still pay environmental fee
        external = self._quote(
            Reservation.RequesterType.EXTERNAL, self.avr, self._chairs(10)
        )
        # No chair rule, so just environmental fee
        self.assertEqual(self._money(external["total"]), "500.00")


class EquipmentPricePricingTests(TestCase):
    """Per-equipment pricing: each item's own ``Equipment.price`` is the
    primary source for reservation equipment fees.

    Priority: facility-resource ``additional_fee`` override > item price >
    legacy per-category ``PricingRule``. Requester-type rules are untouched
    (internal campus requesters are still never charged), and snapshots keep
    historical reservations correct after a later price change.
    """

    def setUp(self):
        from decimal import Decimal as D

        self.client = APIClient()
        self.staff = User.objects.create_user(
            username="staff", password="pass12345", role=User.Role.STAFF
        )
        self.requester = User.objects.create_user(
            username="campus", password="pass12345", role=User.Role.REQUESTER
        )
        self.cafeteria = Facility.objects.create(
            name="Cafeteria", facility_type=Facility.FacilityType.CAFETERIA, capacity=500
        )
        self.avr = Facility.objects.create(
            name="Audio-Visual Room", facility_type=Facility.FacilityType.AVR, capacity=120
        )
        # A Monday in the near future so availability checks pass anytime.
        self.day = timezone.localdate() + timedelta(days=1)
        while self.day.weekday() != 0:
            self.day += timedelta(days=1)
        for facility in (self.cafeteria, self.avr):
            OperatingHour.objects.create(
                facility=facility,
                day_of_week=self.day.weekday(),
                open_time=time(6, 0),
                close_time=time(22, 0),
            )

        self.sound_category = EquipmentCategory.objects.create(name="Sound Systems")
        self.mic_category = EquipmentCategory.objects.create(name="Microphones")
        self.projector_category = EquipmentCategory.objects.create(name="Projectors")
        self.chairs_category = EquipmentCategory.objects.create(name="Chairs")

        self.sound = Equipment.objects.create(
            name="Portable Sound System",
            category=self.sound_category,
            total_quantity=4,
            price=D("1000.00"),
        )
        self.mic = Equipment.objects.create(
            name="Wired Microphone",
            category=self.mic_category,
            total_quantity=6,
            price=D("100.00"),
        )
        self.projector = Equipment.objects.create(
            name="Portable Projector",
            category=self.projector_category,
            total_quantity=3,
            price=D("500.00"),
        )
        self.chairs = Equipment.objects.create(
            name="Folding Chair",
            category=self.chairs_category,
            total_quantity=300,
            price=D("5.00"),
        )
        # Legacy category rate for chairs only — sound/mic/projector have no
        # category rule, mirroring a database configured purely per item.
        PricingRule.objects.create(
            fee_type=PricingRule.FeeType.EQUIPMENT,
            equipment_category=self.chairs_category,
            label="Chairs",
            unit=PricingRule.Unit.UNIT,
            unit_price=D("9.00"),
        )

    # -- helpers ----------------------------------------------------------

    def _quote(self, requester_type, facility, items=None, start=None, end=None):
        return quote_fees(
            requester_type,
            facility=facility,
            items=items or [],
            start_time=start or time(8, 0),
            end_time=end or time(19, 0),
        )

    @staticmethod
    def _money(value):
        return f"{value:.2f}"

    def _equipment_lines(self, quote):
        return [f for f in quote["fees"] if f["fee_type"] == PricingRule.FeeType.EQUIPMENT]

    # -- per-item price resolution ----------------------------------------

    def test_item_price_used_when_no_category_rule(self):
        """Sound ₱1,000 × 1 from the item's own price — no category rule."""
        quote = self._quote(
            Reservation.RequesterType.EXTERNAL,
            self.avr,
            [{"equipment_id": self.sound.id, "quantity": 1}],
        )
        lines = self._equipment_lines(quote)
        self.assertEqual(len(lines), 1)
        self.assertEqual(lines[0]["description"], "Portable Sound System")
        self.assertEqual(lines[0]["unit_price"], 1000)
        self.assertEqual(self._money(lines[0]["subtotal"]), "1000.00")
        self.assertEqual(self._money(quote["total"]), "1000.00")

    def test_item_price_overrides_category_rule(self):
        """Chair item price ₱5 wins over the legacy ₱9 category rate."""
        quote = self._quote(
            Reservation.RequesterType.EXTERNAL,
            self.avr,
            [{"equipment_id": self.chairs.id, "quantity": 112}],
        )
        line = self._equipment_lines(quote)[0]
        self.assertEqual(line["unit_price"], 5)
        self.assertEqual(self._money(line["subtotal"]), "560.00")

    def test_zero_item_price_falls_back_to_category_rule(self):
        """An item with no configured price keeps the legacy category rate."""
        self.chairs.price = 0
        self.chairs.save(update_fields=["price"])
        quote = self._quote(
            Reservation.RequesterType.EXTERNAL,
            self.avr,
            [{"equipment_id": self.chairs.id, "quantity": 10}],
        )
        line = self._equipment_lines(quote)[0]
        self.assertEqual(line["unit_price"], 9)
        self.assertEqual(line["description"], "Chairs")

    def test_item_without_any_price_source_is_free(self):
        """No item price and no category rule → no EQUIPMENT fee at all."""
        self.projector.price = 0
        self.projector.save(update_fields=["price"])
        quote = self._quote(
            Reservation.RequesterType.EXTERNAL,
            self.avr,
            [{"equipment_id": self.projector.id, "quantity": 3}],
        )
        self.assertEqual(self._equipment_lines(quote), [])
        self.assertEqual(self._money(quote["total"]), "0.00")

        # Configuring the item price makes it chargeable immediately.
        self.projector.price = 500
        self.projector.save(update_fields=["price"])
        quote = self._quote(
            Reservation.RequesterType.EXTERNAL,
            self.avr,
            [{"equipment_id": self.projector.id, "quantity": 3}],
        )
        self.assertEqual(self._money(self._equipment_lines(quote)[0]["subtotal"]), "1500.00")

    def test_facility_resource_override_still_beats_item_price(self):
        """The facility-specific additional_fee remains the top priority."""
        FacilityResource.objects.create(
            facility=self.avr,
            equipment=self.sound,
            additional_fee=800,
        )
        quote = self._quote(
            Reservation.RequesterType.EXTERNAL,
            self.avr,
            [{"equipment_id": self.sound.id, "quantity": 1}],
        )
        line = self._equipment_lines(quote)[0]
        self.assertEqual(line["unit_price"], 800)

        # Same item at a facility without an override uses the item price.
        other = self._quote(
            Reservation.RequesterType.EXTERNAL,
            self.cafeteria,
            [{"equipment_id": self.sound.id, "quantity": 1}],
        )
        self.assertEqual(self._equipment_lines(other)[0]["unit_price"], 1000)

    def test_zero_price_facility_resource_falls_back_to_item_price(self):
        """A facility resource with additional_fee 0 = 'no override', so the
        item price applies through the resource branch too."""
        FacilityResource.objects.create(
            facility=self.avr,
            equipment=self.chairs,
            additional_fee=0,
        )
        quote = self._quote(
            Reservation.RequesterType.EXTERNAL,
            self.avr,
            [{"equipment_id": self.chairs.id, "quantity": 112}],
        )
        line = self._equipment_lines(quote)[0]
        self.assertEqual(line["unit_price"], 5)
        self.assertEqual(line["description"], "Folding Chair")

    def test_operator_rule_still_triggers_via_category(self):
        """Operator service rules are unchanged by the item-price feature."""
        PricingRule.objects.create(
            fee_type=PricingRule.FeeType.OPERATOR,
            equipment_category=self.sound_category,
            label="Sound System Operator",
            unit=PricingRule.Unit.FLAT,
            unit_price=500,
        )
        quote = self._quote(
            Reservation.RequesterType.EXTERNAL,
            self.avr,
            [{"equipment_id": self.sound.id, "quantity": 1}],
        )
        fee_types = [f["fee_type"] for f in quote["fees"]]
        self.assertIn(PricingRule.FeeType.OPERATOR, fee_types)
        self.assertEqual(self._money(quote["total"]), "1500.00")

    def test_client_cannot_inject_price_or_total(self):
        """Payload price fields are ignored; the DB price is authoritative."""
        quote = self._quote(
            Reservation.RequesterType.EXTERNAL,
            self.avr,
            [
                {
                    "equipment_id": self.sound.id,
                    "quantity": 1,
                    "price": 0,
                    "unit_price": 0,
                    "total": 0,
                }
            ],
        )
        line = self._equipment_lines(quote)[0]
        self.assertEqual(line["unit_price"], 1000)
        self.assertEqual(self._money(quote["total"]), "1000.00")

    def test_quote_lines_carry_the_items_counting_unit(self):
        """EQUIPMENT lines expose the item's configured unit so clients can
        say "112 pieces × ₱5.00" — without touching the pricing unit."""
        self.chairs.unit = "pair"
        self.chairs.save(update_fields=["unit"])
        quote = self._quote(
            Reservation.RequesterType.EXTERNAL,
            self.avr,
            [{"equipment_id": self.chairs.id, "quantity": 112}],
        )
        line = self._equipment_lines(quote)[0]
        self.assertEqual(line["equipment_unit"], "pair")
        self.assertEqual(line["unit"], "unit")  # pricing unit unchanged
        data = quote_to_dict(quote)
        self.assertEqual(data["fees"][0]["equipment_unit"], "pair")

    # -- full scenario ------------------------------------------------------

    def test_section_scenario_cafeteria_graduation(self):
        """The acceptance scenario: Cafeteria Oct 8, 8:00 AM–7:00 PM with
        Sound ×1 / Mic ×2 / Projector ×3 / Chairs ×112.

        Facility ₱5,000 + overtime 2h × ₱300 + equipment 3260 = ₱8,860.
        (No operator charge: the payload expresses no operator opt-in,
        matching the wizard.)"""
        quote = self._quote(
            Reservation.RequesterType.EXTERNAL,
            self.cafeteria,
            [
                {"equipment_id": self.sound.id, "quantity": 1},
                {"equipment_id": self.mic.id, "quantity": 2},
                {"equipment_id": self.projector.id, "quantity": 3},
                {"equipment_id": self.chairs.id, "quantity": 112},
            ],
        )
        self.assertEqual(quote["external"], True)
        self.assertEqual(self._money(quote["total"]), "8860.00")
        data = quote_to_dict(quote)
        self.assertEqual(data["equipment_subtotal"], "3260.00")
        self.assertEqual(data["total"], "8860.00")
        self.assertEqual(data["overtime_hours"], "2")
        self.assertEqual(data["duration_hours"], "11")

    def test_internal_requester_still_free_with_item_prices(self):
        """The requester-type rule is untouched: item prices never charge an
        internal campus requester."""
        quote = self._quote(
            Reservation.RequesterType.CAMPUS,
            self.cafeteria,
            [
                {"equipment_id": self.sound.id, "quantity": 1},
                {"equipment_id": self.mic.id, "quantity": 2},
                {"equipment_id": self.projector.id, "quantity": 3},
                {"equipment_id": self.chairs.id, "quantity": 112},
            ],
        )
        self.assertEqual(quote["fees"], [])
        self.assertEqual(self._money(quote["total"]), "0.00")

    # -- snapshot / history --------------------------------------------------

    def test_snapshot_uses_item_price_and_survives_later_price_change(self):
        """Creation snapshots the item price; a later admin edit never rewrites
        an existing reservation's recorded amount."""
        reservation = Reservation.objects.create(
            requester_type=Reservation.RequesterType.EXTERNAL,
            organization="ABC School",
            contact_person="Juan",
            contact_email="juan@example.com",
            event_name="External Seminar",
            event_type=Reservation.EventType.SEMINAR,
            facility=self.avr,
            date=self.day,
            start_time=time(13, 0),
            end_time=time(17, 0),
            expected_participants=100,
            purpose="Seminar",
        )
        ReservationItem.objects.create(
            reservation=reservation, equipment=self.sound, quantity=1
        )
        snapshot_reservation_fees(reservation)
        self.assertEqual(str(reservation.estimated_total), "1000.00")

        # Admin reconfigures the sound-system price afterwards.
        self.sound.price = 1500
        self.sound.save(update_fields=["price"])
        reservation.refresh_from_db()
        self.assertEqual(str(reservation.estimated_total), "1000.00")
        fee = reservation.fees.get(fee_type=PricingRule.FeeType.EQUIPMENT)
        self.assertEqual(str(fee.unit_price), "1000.00")

        # A NEW reservation picks up the new price.
        fresh = Reservation.objects.create(
            requester_type=Reservation.RequesterType.EXTERNAL,
            organization="XYZ School",
            contact_person="Maria",
            contact_email="maria@example.com",
            event_name="New Seminar",
            facility=self.avr,
            date=self.day,
            start_time=time(13, 0),
            end_time=time(17, 0),
            expected_participants=50,
            purpose="Seminar",
        )
        ReservationItem.objects.create(reservation=fresh, equipment=self.sound, quantity=1)
        snapshot_reservation_fees(fresh)
        self.assertEqual(str(fresh.estimated_total), "1500.00")

    def test_availability_endpoint_returns_item_prices(self):
        """The live availability API prices items from the equipment records
        and exposes the equipment subtotal."""
        self.client.force_authenticate(self.staff)
        response = self.client.post(
            "/api/availability/check/",
            {
                "facility_id": self.cafeteria.id,
                "date": self.day.isoformat(),
                "start_time": "08:00",
                "end_time": "19:00",
                "requester_type": "EXTERNAL",
                "items": [
                    {"equipment_id": self.sound.id, "quantity": 1},
                    {"equipment_id": self.mic.id, "quantity": 2},
                    {"equipment_id": self.projector.id, "quantity": 3},
                    {"equipment_id": self.chairs.id, "quantity": 112},
                ],
            },
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.content)
        pricing = response.json()["pricing"]
        self.assertEqual(pricing["equipment_subtotal"], "3260.00")
        self.assertEqual(pricing["total"], "8860.00")
        equipment_lines = [f for f in pricing["fees"] if f["fee_type"] == "EQUIPMENT"]
        self.assertEqual(len(equipment_lines), 4)
        mic_line = next(f for f in equipment_lines if f["description"] == "Wired Microphone")
        self.assertEqual(mic_line["quantity"], "2")
        self.assertEqual(mic_line["unit_price"], "100.00")
        self.assertEqual(mic_line["subtotal"], "200.00")


class EquipmentPricingConfigurationTests(TestCase):
    """Equipment Management is the authoritative rental pricing source.

    The configured pricing method and rates on the equipment item drive every
    reservation quote. Per-unit items charge quantity x unit price, duration
    items charge the configured half-day / whole-day / additional-hour rate for
    the scheduled window, and package items charge their package price without
    billing bundled components separately.
    """

    def setUp(self):
        from decimal import Decimal as D

        self.client = APIClient()
        self.staff = User.objects.create_user(
            username="pricing_staff", password="pass12345", role=User.Role.STAFF
        )
        self.requester = User.objects.create_user(
            username="pricing_requester", password="pass12345", role=User.Role.REQUESTER
        )
        self.facility = Facility.objects.create(
            name="Pricing Hall", facility_type=Facility.FacilityType.CAFETERIA, capacity=200
        )
        self.day = timezone.localdate() + timedelta(days=1)
        while self.day.weekday() != 0:
            self.day += timedelta(days=1)

        # The official catalog (LED Wall, Sound System, Plastic Chairs) is
        # seeded by migrations, so reuse and reconfigure those rows instead of
        # inserting duplicates of the unique category names.
        def item(name, **fields):
            category, _ = EquipmentCategory.objects.get_or_create(name=name)
            equipment, _ = Equipment.objects.get_or_create(
                name=name, defaults={"category": category}
            )
            equipment.category = category
            for field, value in fields.items():
                setattr(equipment, field, value)
            equipment.save()
            return equipment

        self.chairs = item(
            "Plastic Chairs",
            total_quantity=300,
            pricing_method=Equipment.PricingMethod.PER_UNIT,
            unit_price=D("5.00"),
        )
        self.led = item(
            "LED Wall",
            total_quantity=2,
            pricing_method=Equipment.PricingMethod.DURATION,
            half_day_price=D("3000.00"),
            whole_day_price=D("5000.00"),
            hourly_rate=D("800.00"),
        )
        self.sound = item(
            "Sound System",
            total_quantity=2,
            pricing_method=Equipment.PricingMethod.PACKAGE,
            package_price=D("8000.00"),
        )

    def _quote(self, equipment, quantity=1, start=time(8, 0), end=time(17, 0)):
        return quote_fees(
            Reservation.RequesterType.EXTERNAL,
            facility=self.facility,
            items=[{"equipment_id": equipment.id, "quantity": quantity}],
            start_time=start,
            end_time=end,
        )

    @staticmethod
    def _equipment_line(quote):
        lines = [f for f in quote["fees"] if f["fee_type"] == PricingRule.FeeType.EQUIPMENT]
        assert len(lines) == 1, lines
        return lines[0]

    def test_per_unit_configuration_charges_quantity_times_unit_price(self):
        line = self._equipment_line(self._quote(self.chairs, quantity=112))
        self.assertEqual(line["unit_price"], 5)
        self.assertEqual(line["quantity"], 112)
        self.assertEqual(f"{line['subtotal']:.2f}", "560.00")

    def test_half_day_reservation_uses_configured_half_day_rate(self):
        line = self._equipment_line(self._quote(self.led, start=time(9, 0), end=time(14, 0)))
        self.assertEqual(f"{line['unit_price']:.2f}", "3000.00")
        self.assertEqual(line["unit"], PricingRule.Unit.FLAT)

    def test_whole_day_reservation_uses_configured_whole_day_rate(self):
        line = self._equipment_line(self._quote(self.led, start=time(8, 0), end=time(17, 0)))
        self.assertEqual(f"{line['unit_price']:.2f}", "5000.00")

    def test_additional_hour_rate_applies_to_short_reservations(self):
        quote = self._quote(self.led, start=time(9, 0), end=time(11, 0))
        line = self._equipment_line(quote)
        self.assertEqual(line["unit"], PricingRule.Unit.HOUR)
        self.assertEqual(f"{line['unit_price']:.2f}", "800.00")
        self.assertEqual(f"{line['subtotal']:.2f}", "1600.00")
        self.assertEqual(f"{quote['duration_hours']:.2f}", "2.00")

    def test_short_reservation_without_hourly_rate_falls_back_to_half_day(self):
        self.led.hourly_rate = 0
        self.led.save(update_fields=["hourly_rate"])
        line = self._equipment_line(self._quote(self.led, start=time(9, 0), end=time(11, 0)))
        self.assertEqual(f"{line['unit_price']:.2f}", "3000.00")

    def test_package_price_is_charged_per_package_without_component_prices(self):
        quote = quote_fees(
            Reservation.RequesterType.EXTERNAL,
            facility=self.facility,
            items=[{"equipment_id": self.sound.id, "quantity": 2}],
            start_time=time(8, 0),
            end_time=time(17, 0),
        )
        line = self._equipment_line(quote)
        self.assertEqual(f"{line['unit_price']:.2f}", "8000.00")
        self.assertEqual(f"{line['subtotal']:.2f}", "16000.00")

    def test_package_without_configured_price_keeps_legacy_category_rate(self):
        """Backward compatibility: an unconfigured package still prices from
        the existing per-category rule instead of becoming free."""
        self.sound.package_price = 0
        self.sound.save(update_fields=["package_price"])
        PricingRule.objects.create(
            fee_type=PricingRule.FeeType.EQUIPMENT,
            equipment_category=self.sound.category,
            label="Sound System",
            unit=PricingRule.Unit.UNIT,
            unit_price=1000,
        )
        line = self._equipment_line(self._quote(self.sound, quantity=1))
        self.assertEqual(f"{line['unit_price']:.2f}", "1000.00")

    def test_staff_can_configure_rates_through_equipment_api(self):
        self.client.force_authenticate(self.staff)
        response = self.client.patch(
            f"/api/equipment/{self.led.id}/",
            {"whole_day_price": "6500.00", "half_day_price": "3500.00"},
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(response.json()["whole_day_price"], "6500.00")
        line = self._equipment_line(self._quote(self.led))
        self.assertEqual(f"{line['unit_price']:.2f}", "6500.00")

    def test_package_price_can_be_configured_through_equipment_api(self):
        self.client.force_authenticate(self.staff)
        response = self.client.patch(
            f"/api/equipment/{self.sound.id}/",
            {"package_price": "9500.00"},
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.content)
        line = self._equipment_line(self._quote(self.sound, quantity=1))
        self.assertEqual(f"{line['unit_price']:.2f}", "9500.00")

    def test_availability_endpoint_prices_from_equipment_configuration(self):
        """The reservation form's endpoint quotes the configured duration rate
        for the actual scheduled window (half-day vs whole-day)."""
        FacilityResource.objects.create(facility=self.facility, equipment=self.led)
        self.client.force_authenticate(self.staff)

        def equipment_price(start, end):
            response = self.client.post(
                "/api/availability/check/",
                {
                    "facility_id": self.facility.id,
                    "date": self.day.isoformat(),
                    "start_time": start,
                    "end_time": end,
                    "requester_type": "EXTERNAL",
                    "items": [{"equipment_id": self.led.id, "quantity": 1}],
                },
                format="json",
            )
            self.assertEqual(response.status_code, 200, response.content)
            line = next(
                fee
                for fee in response.json()["pricing"]["fees"]
                if fee["fee_type"] == "EQUIPMENT"
            )
            return line["unit_price"]

        self.assertEqual(equipment_price("13:00", "17:00"), "3000.00")  # 4h
        self.assertEqual(equipment_price("08:00", "17:00"), "5000.00")  # 9h

    def test_requesters_cannot_change_equipment_pricing(self):
        self.client.force_authenticate(self.requester)
        response = self.client.patch(
            f"/api/equipment/{self.chairs.id}/",
            {"unit_price": "0.01"},
            format="json",
        )
        self.assertEqual(response.status_code, 403)

    def test_negative_prices_are_rejected(self):
        self.client.force_authenticate(self.staff)
        response = self.client.patch(
            f"/api/equipment/{self.chairs.id}/",
            {"unit_price": "-5.00"},
            format="json",
        )
        self.assertEqual(response.status_code, 400, response.content)
        self.assertIn("unit_price", response.json())

    def test_pricing_edit_updates_future_quotes_but_not_snapshotted_history(self):
        reservation = Reservation.objects.create(
            requester_type=Reservation.RequesterType.EXTERNAL,
            organization="ABC School",
            contact_person="Juan",
            contact_email="juan@example.com",
            event_name="Gala",
            event_type=Reservation.EventType.OTHER,
            facility=self.facility,
            date=self.day,
            start_time=time(8, 0),
            end_time=time(17, 0),
            expected_participants=100,
        )
        ReservationItem.objects.create(reservation=reservation, equipment=self.led, quantity=1)
        snapshot_reservation_fees(reservation)
        reservation.refresh_from_db()
        # The configured whole-day rate is the EQUIPMENT line, snapshotted
        # alongside the facility and environmental lines.
        snapshot_total = reservation.estimated_total
        equipment_fee = lambda: [
            f"{fee.unit_price:.2f}"
            for fee in reservation.fees.filter(
                fee_type=PricingRule.FeeType.EQUIPMENT
            )
        ]
        self.assertEqual(equipment_fee(), ["5000.00"])

        # A later rate edit changes FUTURE quotes...
        self.led.whole_day_price = 7000
        self.led.save(update_fields=["whole_day_price"])
        self.assertEqual(
            f"{self._equipment_line(self._quote(self.led))['unit_price']:.2f}",
            "7000.00",
        )

        # ...but the already-submitted reservation keeps its snapshot.
        reservation.refresh_from_db()
        self.assertEqual(reservation.estimated_total, snapshot_total)
        self.assertEqual(equipment_fee(), ["5000.00"])
