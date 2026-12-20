from datetime import date, time
from decimal import Decimal

from django.test import TestCase

from equipment.models import Equipment, EquipmentCategory, FacilityResource
from facilities.models import Facility
from reservations.models import PricingRule, Reservation, ReservationFee, ReservationItem
from reservations.services.pricing import quote_fees, snapshot_reservation_fees


class UnifiedRentalPricingTests(TestCase):
    def setUp(self):
        self.facility, _ = Facility.objects.get_or_create(
            name="Gymnasium", defaults={"facility_type": Facility.FacilityType.GYMNASIUM}
        )
        self.categories = {
            name: EquipmentCategory.objects.get_or_create(name=name)[0]
            for name in ("LED Wall", "Sound System", "Plastic Chairs")
        }
        self.items = {
            name: Equipment.objects.update_or_create(
                name=name,
                defaults={
                    "category": self.categories[name],
                    "unit": "piece" if name == "Plastic Chairs" else "unit",
                    "total_quantity": 100,
                    "is_active": True,
                    # This suite exercises the legacy per-category PricingRule
                    # path, so the equipment-level configuration installed by
                    # the rental-configuration migration is cleared here.
                    "pricing_method": "PER_UNIT",
                    "unit_price": Decimal("0.00"),
                    "half_day_price": Decimal("0.00"),
                    "whole_day_price": Decimal("0.00"),
                    "hourly_rate": Decimal("0.00"),
                    "package_price": Decimal("0.00"),
                    "operator_fee": Decimal("0.00"),
                    "price": Decimal("0.00"),
                },
            )[0]
            for name in self.categories
        }
        for period, price, unit in (
            ("WHOLE_DAY", "5000.00", PricingRule.Unit.FLAT),
            ("HALF_DAY", "2500.00", PricingRule.Unit.FLAT),
            ("PER_HOUR", "650.00", PricingRule.Unit.HOUR),
        ):
            PricingRule.objects.update_or_create(
                fee_type=PricingRule.FeeType.FACILITY,
                facility_type=Facility.FacilityType.GYMNASIUM,
                rental_period=period,
                equipment_category=None,
                defaults={"label": "Gymnasium", "unit": unit, "unit_price": Decimal(price), "is_active": True},
            )
        # LED Wall equipment pricing (period-based)
        for name, period, price, unit in (
            ("LED Wall", "WHOLE_DAY", "15000.00", PricingRule.Unit.FLAT),
            ("LED Wall", "HALF_DAY", "7500.00", PricingRule.Unit.FLAT),
        ):
            PricingRule.objects.update_or_create(
                fee_type=PricingRule.FeeType.EQUIPMENT,
                equipment_category=self.categories[name],
                rental_period=period,
                defaults={"label": name, "unit": unit, "unit_price": Decimal(price), "is_active": True},
            )
        # Plastic Chairs equipment pricing
        PricingRule.objects.update_or_create(
            fee_type=PricingRule.FeeType.EQUIPMENT,
            equipment_category=self.categories["Plastic Chairs"],
            rental_period="",
            defaults={"label": "Plastic Chairs", "unit": PricingRule.Unit.UNIT, "unit_price": Decimal("5.00"), "is_active": True},
        )
        # Ensure Sound System has NO equipment rental pricing (only operator fee)
        PricingRule.objects.filter(
            fee_type=PricingRule.FeeType.EQUIPMENT,
            equipment_category=self.categories["Sound System"],
        ).update(is_active=False)
        # Operator fees (Sound System is ₱1,000, LED Wall is ₱500)
        PricingRule.objects.update_or_create(
            fee_type=PricingRule.FeeType.OPERATOR,
            equipment_category=self.categories["LED Wall"],
            rental_period="",
            defaults={"label": "LED Wall Operator Fee", "unit": PricingRule.Unit.FLAT, "unit_price": Decimal("500.00"), "is_active": True},
        )
        PricingRule.objects.update_or_create(
            fee_type=PricingRule.FeeType.OPERATOR,
            equipment_category=self.categories["Sound System"],
            rental_period="",
            defaults={"label": "Sound System Operator Fee", "unit": PricingRule.Unit.FLAT, "unit_price": Decimal("1000.00"), "is_active": True},
        )
        PricingRule.objects.update_or_create(
            fee_type=PricingRule.FeeType.ENVIRONMENTAL,
            facility_type="",
            equipment_category=None,
            rental_period="",
            defaults={"label": "Environmental Fee", "unit": PricingRule.Unit.FLAT, "unit_price": Decimal("500.00"), "is_active": True},
        )

    def quote(self, requester_type, target_date, start, end):
        return quote_fees(
            requester_type,
            facility=self.facility,
            items=[
                {"equipment": self.items["LED Wall"], "quantity": 1},
                {"equipment": self.items["Sound System"], "quantity": 1},
                {"equipment": self.items["Plastic Chairs"], "quantity": 10},
            ],
            start_time=start,
            end_time=end,
            target_date=target_date,
        )

    def test_external_weekday_whole_day_uses_official_prices_and_no_operator(self):
        quote = self.quote(
            Reservation.RequesterType.EXTERNAL,
            date(2026, 11, 12),
            time(8),
            time(17),
        )
        self.assertEqual(quote["total"], Decimal("20550.00"))
        self.assertEqual(quote["reference_total"], Decimal("20550.00"))
        self.assertEqual(
            [line["rental_period"] for line in quote["fees"] if line["fee_type"] == "FACILITY"],
            ["WHOLE_DAY"],
        )
        self.assertEqual(sum(line["fee_type"] == "OPERATOR" for line in quote["fees"]), 0)
        self.assertEqual(sum(line["fee_type"] == "ENVIRONMENTAL" for line in quote["fees"]), 1)

    def test_external_weekend_half_day_adds_both_operator_fees(self):
        quote = self.quote(
            Reservation.RequesterType.EXTERNAL,
            date(2026, 11, 14),  # Saturday
            time(8),
            time(12),
        )
        self.assertEqual(quote["total"], Decimal("12050.00"))
        operator_fees = [line for line in quote["fees"] if line["fee_type"] == "OPERATOR"]
        self.assertEqual(len(operator_fees), 2)
        # LED Wall operator: ₱500, Sound System operator: ₱1,000
        operator_descriptions = {line["description"] for line in operator_fees}
        self.assertIn("LED Wall Operator Fee", operator_descriptions)
        self.assertIn("Sound System Operator Fee", operator_descriptions)
        led_wall_op = next(line for line in operator_fees if "LED Wall" in line["description"])
        sound_system_op = next(line for line in operator_fees if "Sound System" in line["description"])
        self.assertEqual(led_wall_op["subtotal"], Decimal("500.00"))
        self.assertEqual(sound_system_op["subtotal"], Decimal("1000.00"))

    def test_internal_uses_same_reference_quote_but_zero_total_and_no_fee_records(self):
        quote = self.quote(
            Reservation.RequesterType.CAMPUS,
            date(2026, 11, 14),
            time(16),
            time(20),
        )
        self.assertEqual(quote["reference_total"], Decimal("12050.00"))
        self.assertEqual(quote["total"], Decimal("0.00"))

        reservation = Reservation.objects.create(
            event_name="Internal event",
            facility=self.facility,
            date=date(2026, 11, 14),
            start_time=time(16),
            end_time=time(20),
            requester_type=Reservation.RequesterType.CAMPUS,
        )
        ReservationItem.objects.create(
            reservation=reservation, equipment=self.items["Plastic Chairs"], quantity=10
        )
        self.assertEqual(snapshot_reservation_fees(reservation), Decimal("0.00"))
        reservation.refresh_from_db()
        self.assertEqual(reservation.estimated_total, Decimal("0.00"))
        self.assertFalse(reservation.fees.exists())

    def test_external_snapshot_persists_the_backend_calculated_charge(self):
        reservation = Reservation.objects.create(
            event_name="External event",
            facility=self.facility,
            date=date(2026, 11, 12),
            start_time=time(8),
            end_time=time(17),
            requester_type=Reservation.RequesterType.EXTERNAL,
        )
        for name, quantity in (("LED Wall", 1), ("Sound System", 1), ("Plastic Chairs", 10)):
            ReservationItem.objects.create(
                reservation=reservation,
                equipment=self.items[name],
                quantity=quantity,
            )
        self.assertEqual(snapshot_reservation_fees(reservation), Decimal("20550.00"))
        reservation.refresh_from_db()
        self.assertEqual(reservation.estimated_total, Decimal("20550.00"))
        self.assertEqual(
            reservation.fees.filter(fee_type=ReservationFee.FeeType.ENVIRONMENTAL).count(),
            1,
        )

    def test_extended_hours_fee_uses_end_time_and_rounds_up(self):
        target_date = date(2026, 11, 12)
        for end, expected_hours, expected_amount in (
            (time(17), 0, Decimal("0.00")),
            (time(18), 1, Decimal("650.00")),
            (time(19), 2, Decimal("1300.00")),
            (time(21), 4, Decimal("2600.00")),
            (time(17, 30), 1, Decimal("650.00")),
        ):
            with self.subTest(end=end):
                quote = self.quote(
                    Reservation.RequesterType.EXTERNAL, target_date, time(8), end
                )
                lines = [
                    line for line in quote["fees"]
                    if line["fee_type"] == ReservationFee.FeeType.EXTENDED_HOURS
                ]
                self.assertEqual(len(lines), int(expected_hours > 0))
                if lines:
                    self.assertEqual(lines[0]["quantity"], Decimal(expected_hours))
                    self.assertEqual(lines[0]["subtotal"], expected_amount)

        partial_booking = self.quote(
            Reservation.RequesterType.EXTERNAL,
            target_date,
            time(16),
            time(17, 30),
        )
        partial_line = next(
            line for line in partial_booking["fees"]
            if line["fee_type"] == ReservationFee.FeeType.EXTENDED_HOURS
        )
        self.assertEqual(partial_line["quantity"], Decimal("1"))
        self.assertEqual(partial_line["subtotal"], Decimal("650.00"))

    def test_extended_hours_uses_end_datetime_across_midnight(self):
        quote = self.quote(
            Reservation.RequesterType.EXTERNAL,
            date(2026, 11, 12),
            time(22),
            time(1),
        )
        line = next(
            line for line in quote["fees"]
            if line["fee_type"] == ReservationFee.FeeType.EXTENDED_HOURS
        )
        self.assertEqual(line["quantity"], Decimal("8"))
        self.assertEqual(line["subtotal"], Decimal("5200.00"))

    def test_extended_hours_fee_applies_to_dorm_cafeteria_once_per_reservation(self):
        cafeteria = Facility.objects.create(
            name="Dorm Cafeteria", facility_type=Facility.FacilityType.CAFETERIA
        )
        quote = quote_fees(
            Reservation.RequesterType.EXTERNAL,
            facility=cafeteria,
            items=[
                {"equipment": self.items["LED Wall"], "quantity": 1},
                {"equipment": self.items["Sound System"], "quantity": 2},
                {"equipment": self.items["Plastic Chairs"], "quantity": 300},
            ],
            start_time=time(14),
            end_time=time(19),
            target_date=date(2026, 11, 12),
        )
        lines = [
            line for line in quote["fees"]
            if line["fee_type"] == ReservationFee.FeeType.EXTENDED_HOURS
        ]
        self.assertEqual(len(lines), 1)
        self.assertEqual(lines[0]["quantity"], Decimal("2"))
        self.assertEqual(lines[0]["subtotal"], Decimal("1300.00"))

    def test_extended_hours_fee_is_excluded_for_internal_and_other_facilities(self):
        target_date = date(2026, 11, 12)
        internal = self.quote(
            Reservation.RequesterType.CAMPUS, target_date, time(8), time(19)
        )
        other_facility = Facility.objects.create(
            name="Audio-Visual Room", facility_type=Facility.FacilityType.AVR
        )
        other = quote_fees(
            Reservation.RequesterType.EXTERNAL,
            facility=other_facility,
            start_time=time(8),
            end_time=time(19),
            target_date=target_date,
        )
        self.assertFalse(any(
            line["fee_type"] == ReservationFee.FeeType.EXTENDED_HOURS
            for line in internal["fees"]
        ))
        self.assertFalse(any(
            line["fee_type"] == ReservationFee.FeeType.EXTENDED_HOURS
            for line in other["fees"]
        ))
        self.assertEqual(internal["total"], Decimal("0.00"))

    def test_rescheduling_snapshot_adds_and_removes_extended_hours_fee(self):
        reservation = Reservation.objects.create(
            event_name="External event",
            facility=self.facility,
            date=date(2026, 11, 12),
            start_time=time(8),
            end_time=time(17),
            requester_type=Reservation.RequesterType.EXTERNAL,
        )
        snapshot_reservation_fees(reservation)
        self.assertFalse(
            reservation.fees.filter(
                fee_type=ReservationFee.FeeType.EXTENDED_HOURS
            ).exists()
        )

        reservation.end_time = time(19)
        reservation.save(update_fields=["end_time"])
        snapshot_reservation_fees(reservation)
        reservation.refresh_from_db()
        self.assertEqual(reservation.estimated_total, Decimal("6800.00"))
        self.assertEqual(
            reservation.fees.get(
                fee_type=ReservationFee.FeeType.EXTENDED_HOURS
            ).subtotal,
            Decimal("1300.00"),
        )

        reservation.end_time = time(17)
        reservation.save(update_fields=["end_time"])
        snapshot_reservation_fees(reservation)
        reservation.refresh_from_db()
        self.assertFalse(
            reservation.fees.filter(
                fee_type=ReservationFee.FeeType.EXTENDED_HOURS
            ).exists()
        )

    def test_external_weekday_459pm_end_no_operator_fee(self):
        """Weekday ending at 4:59 PM should NOT trigger operator fees."""
        quote = self.quote(
            Reservation.RequesterType.EXTERNAL,
            date(2026, 11, 12),  # Thursday
            time(16),
            time(16, 59),
        )
        operator_fees = [line for line in quote["fees"] if line["fee_type"] == "OPERATOR"]
        self.assertEqual(len(operator_fees), 0, "No operator fees should apply on weekday before 5 PM")

    def test_external_weekday_500pm_end_no_operator_fee(self):
        """Weekday ending at 5:00 PM (exactly) should NOT trigger operator fees."""
        quote = self.quote(
            Reservation.RequesterType.EXTERNAL,
            date(2026, 11, 12),  # Thursday
            time(8),
            time(17, 0),
        )
        operator_fees = [line for line in quote["fees"] if line["fee_type"] == "OPERATOR"]
        self.assertEqual(len(operator_fees), 0, "No operator fees should apply on weekday ending at 5 PM")

    def test_external_weekday_501pm_end_adds_operator_fees(self):
        """Weekday ending after 5:00 PM should trigger operator fees."""
        quote = self.quote(
            Reservation.RequesterType.EXTERNAL,
            date(2026, 11, 12),  # Thursday
            time(16),
            time(17, 1),
        )
        operator_fees = [line for line in quote["fees"] if line["fee_type"] == "OPERATOR"]
        self.assertEqual(len(operator_fees), 2)
        operator_descriptions = {line["description"] for line in operator_fees}
        self.assertIn("LED Wall Operator Fee", operator_descriptions)
        self.assertIn("Sound System Operator Fee", operator_descriptions)

    def test_external_saturday_adds_operator_fees(self):
        """Saturday should always trigger operator fees, regardless of time."""
        quote = self.quote(
            Reservation.RequesterType.EXTERNAL,
            date(2026, 11, 14),  # Saturday
            time(8),
            time(10),
        )
        operator_fees = [line for line in quote["fees"] if line["fee_type"] == "OPERATOR"]
        self.assertEqual(len(operator_fees), 2)

    def test_external_sunday_adds_operator_fees(self):
        """Sunday should always trigger operator fees, regardless of time."""
        quote = self.quote(
            Reservation.RequesterType.EXTERNAL,
            date(2026, 11, 15),  # Sunday
            time(8),
            time(10),
        )
        operator_fees = [line for line in quote["fees"] if line["fee_type"] == "OPERATOR"]
        self.assertEqual(len(operator_fees), 2)

    def test_external_weekday_past_five_adds_operator_fees(self):
        quote = self.quote(
            Reservation.RequesterType.EXTERNAL,
            date(2026, 11, 12),
            time(16),
            time(18),
        )
        self.assertEqual(sum(line["fee_type"] == "OPERATOR" for line in quote["fees"]), 2)

    def test_sound_system_operator_fee_price(self):
        """Sound System Operator Fee should be ₱1,000 (not ₱500)."""
        quote = quote_fees(
            Reservation.RequesterType.EXTERNAL,
            facility=self.facility,
            items=[{"equipment": self.items["Sound System"], "quantity": 1}],
            start_time=time(16),
            end_time=time(18),  # After 5 PM
            target_date=date(2026, 11, 12),  # Weekday
        )
        operator_fees = [line for line in quote["fees"] if line["fee_type"] == "OPERATOR"]
        sound_system_op = next((line for line in operator_fees if "Sound System" in line["description"]), None)
        self.assertIsNotNone(sound_system_op)
        self.assertEqual(sound_system_op["unit_price"], Decimal("1000.00"))
        self.assertEqual(sound_system_op["subtotal"], Decimal("1000.00"))

    def test_no_unlisted_overtime_or_weekend_maintenance_charge_is_applied(self):
        PricingRule.objects.create(
            fee_type=PricingRule.FeeType.OVERTIME,
            facility_type=Facility.FacilityType.GYMNASIUM,
            label="Legacy overtime",
            unit=PricingRule.Unit.HOUR,
            unit_price=Decimal("300.00"),
        )
        quote = quote_fees(
            Reservation.RequesterType.EXTERNAL,
            facility=self.facility,
            items=[],
            start_time=time(8),
            end_time=time(18),
            target_date=date(2026, 11, 14),
        )
        self.assertEqual(quote["total"], Decimal("6150.00"))
        self.assertFalse(any(line["fee_type"] == PricingRule.FeeType.OVERTIME for line in quote["fees"]))

    def test_operator_edge_cases_follow_date_and_schedule(self):
        external = Reservation.RequesterType.EXTERNAL
        cases = (
            # (date, start, end, expected operator descriptions)
            (date(2026, 11, 10), time(8), time(17), set()),  # Tuesday to 5 PM
            (
                date(2026, 11, 10),
                time(8),
                time(18),
                {"LED Wall Operator Fee", "Sound System Operator Fee"},
            ),
            (
                date(2026, 11, 10),
                time(16),
                time(20),
                {"LED Wall Operator Fee", "Sound System Operator Fee"},
            ),
            (
                date(2026, 11, 14),
                time(8),
                time(12),
                {"LED Wall Operator Fee", "Sound System Operator Fee"},
            ),  # Saturday
            (
                date(2026, 11, 15),
                time(8),
                time(17),
                {"LED Wall Operator Fee", "Sound System Operator Fee"},
            ),  # Sunday
        )
        for target_date, start, end, expected in cases:
            with self.subTest(date=target_date, start=start, end=end):
                quote = self.quote(external, target_date, start, end)
                descriptions = {
                    line["description"]
                    for line in quote["fees"]
                    if line["fee_type"] == PricingRule.FeeType.OPERATOR
                }
                self.assertEqual(descriptions, expected)

    def test_operator_fees_are_evaluated_independently_per_resource(self):
        external = Reservation.RequesterType.EXTERNAL
        weekday_evening = date(2026, 11, 10)
        sound_only = quote_fees(
            external,
            facility=self.facility,
            items=[{"equipment": self.items["Sound System"], "quantity": 1}],
            start_time=time(16),
            end_time=time(18),
            target_date=weekday_evening,
        )
        sound_operators = [
            line
            for line in sound_only["fees"]
            if line["fee_type"] == PricingRule.FeeType.OPERATOR
        ]
        self.assertEqual(len(sound_operators), 1)
        self.assertEqual(sound_operators[0]["subtotal"], Decimal("1000.00"))

        led_only = quote_fees(
            external,
            facility=self.facility,
            items=[{"equipment": self.items["LED Wall"], "quantity": 1}],
            start_time=time(16),
            end_time=time(18),
            target_date=weekday_evening,
        )
        led_operators = [
            line
            for line in led_only["fees"]
            if line["fee_type"] == PricingRule.FeeType.OPERATOR
        ]
        self.assertEqual(len(led_operators), 1)
        self.assertEqual(led_operators[0]["subtotal"], Decimal("500.00"))

    def test_facility_resource_without_operator_config_still_uses_category_fee(self):
        # The official catalog assigns Sound System to the Gymnasium with no
        # resource-level operator configuration. The configured operator fee
        # must still apply on a weekend or weekday past 5:00 PM.
        FacilityResource.objects.create(
            facility=self.facility,
            equipment=self.items["Sound System"],
            additional_fee=Decimal("0.00"),
            operator_available=False,
            operator_required=False,
            operator_fee=Decimal("0.00"),
        )
        weekend = quote_fees(
            Reservation.RequesterType.EXTERNAL,
            facility=self.facility,
            items=[{"equipment": self.items["Sound System"], "quantity": 1}],
            start_time=time(8),
            end_time=time(12),
            target_date=date(2026, 11, 14),
        )
        weekend_operators = [
            line
            for line in weekend["fees"]
            if line["fee_type"] == PricingRule.FeeType.OPERATOR
        ]
        self.assertEqual(len(weekend_operators), 1)
        self.assertEqual(weekend_operators[0]["subtotal"], Decimal("1000.00"))

        weekday = quote_fees(
            Reservation.RequesterType.EXTERNAL,
            facility=self.facility,
            items=[{"equipment": self.items["Sound System"], "quantity": 1}],
            start_time=time(8),
            end_time=time(17),
            target_date=date(2026, 11, 12),
        )
        self.assertFalse(
            any(
                line["fee_type"] == PricingRule.FeeType.OPERATOR
                for line in weekday["fees"]
            )
        )

    def test_equipment_operator_fee_applies_by_schedule_with_facility_resource(self):
        equipment = self.items["Sound System"]
        equipment.operator_fee = Decimal("750.00")
        equipment.save(update_fields=["operator_fee"])
        FacilityResource.objects.create(
            facility=self.facility,
            equipment=equipment,
            additional_fee=Decimal("0.00"),
            operator_fee=Decimal("0.00"),
        )

        weekday_evening = quote_fees(
            Reservation.RequesterType.EXTERNAL,
            facility=self.facility,
            items=[{"equipment": equipment, "quantity": 1}],
            start_time=time(16),
            end_time=time(18),
            target_date=date(2026, 11, 12),
        )
        operator_lines = [
            line
            for line in weekday_evening["fees"]
            if line["fee_type"] == PricingRule.FeeType.OPERATOR
        ]
        self.assertEqual(len(operator_lines), 1)
        self.assertEqual(operator_lines[0]["subtotal"], Decimal("750.00"))
        self.assertIn("Sound System Operator Fee", operator_lines[0]["description"])

        weekday_day = quote_fees(
            Reservation.RequesterType.EXTERNAL,
            facility=self.facility,
            items=[{"equipment": equipment, "quantity": 1}],
            start_time=time(8),
            end_time=time(17),
            target_date=date(2026, 11, 12),
        )
        self.assertFalse(
            any(
                line["fee_type"] == PricingRule.FeeType.OPERATOR
                for line in weekday_day["fees"]
            )
        )

    def test_rescheduling_weekday_to_weekend_recalculates_operator_fees(self):
        reservation = Reservation.objects.create(
            event_name="External reschedule",
            facility=self.facility,
            date=date(2026, 11, 12),  # Thursday
            start_time=time(8),
            end_time=time(12),
            requester_type=Reservation.RequesterType.EXTERNAL,
        )
        for name in ("LED Wall", "Sound System"):
            ReservationItem.objects.create(
                reservation=reservation,
                equipment=self.items[name],
                quantity=1,
            )
        self.assertEqual(snapshot_reservation_fees(reservation), Decimal("10500.00"))
        self.assertFalse(
            reservation.fees.filter(
                fee_type=ReservationFee.FeeType.OPERATOR
            ).exists()
        )

        reservation.date = date(2026, 11, 14)  # Saturday
        reservation.save(update_fields=["date"])
        self.assertEqual(snapshot_reservation_fees(reservation), Decimal("12000.00"))
        reservation.refresh_from_db()
        self.assertEqual(reservation.estimated_total, Decimal("12000.00"))
        operator_fees = reservation.fees.filter(
            fee_type=ReservationFee.FeeType.OPERATOR
        )
        self.assertEqual(operator_fees.count(), 2)
        self.assertEqual(
            {fee.description for fee in operator_fees},
            {"LED Wall Operator Fee", "Sound System Operator Fee"},
        )
