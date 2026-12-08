"""
Tests for the returning-booker lookup with reservation history.

Verifies that:
1. Verified bookers receive their organization's reservation history
2. Summary statistics are correctly calculated
3. Recent and pending reservations are returned
4. Empty organizations show appropriate empty states
5. No unauthorized access to other organizations' history
"""

import json
from unittest.mock import patch

from django.core.cache import cache
from django.test import TestCase
from django.utils import timezone
from datetime import timedelta

from accounts.models import Organization
from reservations.models import Reservation, BookerLookupVerification
from reservations.services import booker_lookup


class BooterLookupHistoryTests(TestCase):
    """Test reservation history in booker lookup responses."""

    def setUp(self):
        """Create test data: organization and reservations."""
        # Create organization
        self.organization = Organization.objects.create(
            organization_name="Test Organization",
            organization_type="SCHOOL_UNIVERSITY",
            contact_person="Test Person",
            contact_email="test@example.com",
            contact_number="+639123456789",
            normalized_name="test organization",
            verification_status=Organization.VerificationStatus.APPROVED,
            is_active=True,
        )

        # Create a facility for reservations
        from facilities.models import Facility
        self.facility = Facility.objects.create(
            name="Test Facility",
            capacity=100,
            location="Test Location",
            facility_type=Facility.FacilityType.OTHER,
            is_active=True,
        )

    def test_phone_lookup_keeps_internal_and_external_profiles_separate(self):
        """A shared phone cannot make either requester type resolve the other."""
        phone = "+639222222222"
        internal = Organization.objects.create(
            organization_name="Returning Internal Unit",
            organization_type=Organization.OrganizationType.INTERNAL,
            acronym="RIU",
            contact_person="Internal representative",
            contact_email="internal-office@example.com",
            verification_status=Organization.VerificationStatus.APPROVED,
            is_active=True,
        )

        external_reservation = Reservation.objects.create(
            reservation_id="GSU-2026-90001",
            facility=self.facility,
            organization_ref=self.organization,
            organization=self.organization.organization_name,
            organization_type="SCHOOL",
            contact_phone=phone,
            contact_email="external-booker@example.com",
            contact_person="External representative",
            date=timezone.now().date() + timedelta(days=5),
            start_time=timezone.now().time(),
            end_time=timezone.now().time(),
            event_name="External event",
            purpose="Testing",
            requester_type=Reservation.RequesterType.EXTERNAL,
            status=Reservation.Status.PENDING,
        )
        internal_reservation = Reservation.objects.create(
            reservation_id="GSU-2026-90002",
            facility=self.facility,
            organization_ref=internal,
            organization=internal.organization_name,
            organization_type="",
            contact_phone=phone,
            contact_email="internal-booker@example.com",
            contact_person="Internal representative",
            date=timezone.now().date() + timedelta(days=5),
            start_time=timezone.now().time(),
            end_time=timezone.now().time(),
            event_name="Internal event",
            purpose="Testing",
            requester_type=Reservation.RequesterType.CAMPUS,
            status=Reservation.Status.PENDING,
        )

        internal_match, internal_match_reservation = booker_lookup.organization_for_phone(
            phone, Reservation.RequesterType.CAMPUS
        )
        external_match, external_match_reservation = booker_lookup.organization_for_phone(
            phone, Reservation.RequesterType.EXTERNAL
        )

        assert internal_match == internal
        assert internal_match_reservation == internal_reservation
        assert external_match == self.organization
        assert external_match_reservation == external_reservation

        with patch(
            "notifications.email_service.send_booker_lookup_otp", return_value=True
        ) as send_otp:
            lookup_response = self.client.post(
                "/api/public/reservations/booker-lookup/",
                data=json.dumps(
                    {"phone": phone, "requester_type": Reservation.RequesterType.CAMPUS}
                ),
                content_type="application/json",
            )

        assert lookup_response.status_code == 202
        assert "details" not in lookup_response.json()
        assert send_otp.call_args.args[0] == "internal-booker@example.com"
        otp = send_otp.call_args.args[1]
        verify_response = self.client.post(
            "/api/public/reservations/booker-verify/",
            data=json.dumps(
                {
                    "verification_session": lookup_response.json()["verification_session"],
                    "otp": otp,
                }
            ),
            content_type="application/json",
        )
        assert verify_response.status_code == 200
        booker_token = verify_response.json()["booker_session"]
        details = verify_response.json()["details"]
        assert details["organization_id"] == internal.id
        assert details["organization_name"] == internal.organization_name
        assert details["organization_type"] == "INTERNAL"
        assert details["contact_person"] == "Internal representative"
        assert details["contact_email"] == "internal-booker@example.com"

        internal_reservation.contact_person = "Updated internal representative"
        internal_reservation.contact_email = "updated-internal@example.com"
        internal_reservation.contact_phone = "+639333333333"
        internal_reservation.save(
            update_fields=["contact_person", "contact_email", "contact_phone"]
        )
        booker_lookup.apply_booker_updates(internal_reservation, booker_token)
        internal.refresh_from_db()
        assert internal.contact_person == "Updated internal representative"
        assert internal.contact_email == "updated-internal@example.com"
        assert internal.contact_number == "+639333333333"

        # The test exercises two separate booker flows using one client/IP;
        # reset the anonymous endpoint throttle between those independent flows.
        cache.clear()
        with patch(
            "notifications.email_service.send_booker_lookup_otp", return_value=True
        ) as send_external_otp:
            external_lookup = self.client.post(
                "/api/public/reservations/booker-lookup/",
                data=json.dumps(
                    {"phone": phone, "requester_type": Reservation.RequesterType.EXTERNAL}
                ),
                content_type="application/json",
            )
        assert external_lookup.status_code == 202
        assert send_external_otp.call_args.args[0] == "external-booker@example.com"
        external_verify = self.client.post(
            "/api/public/reservations/booker-verify/",
            data=json.dumps(
                {
                    "verification_session": external_lookup.json()["verification_session"],
                    "otp": send_external_otp.call_args.args[1],
                }
            ),
            content_type="application/json",
        )
        assert external_verify.status_code == 200, external_verify.content
        assert external_verify.json()["details"]["organization_id"] == self.organization.id
        assert external_verify.json()["details"]["organization_type"] == "SCHOOL"

    def test_internal_returning_booker_recovers_and_repairs_legacy_organization_link(self):
        """A normalized Internal name recovers its record and repairs the old FK after OTP."""
        phone = "+639222222223"
        internal = Organization.objects.create(
            organization_name="Returning Internal Unit",
            organization_type=Organization.OrganizationType.INTERNAL,
            acronym="RIU",
            contact_person="Internal representative",
            contact_email="internal-office@example.com",
            verification_status=Organization.VerificationStatus.APPROVED,
            is_active=True,
        )
        legacy_reservation = Reservation.objects.create(
            reservation_id="GSU-2026-90003",
            facility=self.facility,
            organization_ref=None,
            organization=internal.organization_name.lower(),
            organization_type="",
            contact_phone=phone,
            contact_email="legacy-booker@example.com",
            contact_person="Legacy representative",
            date=timezone.now().date() + timedelta(days=5),
            start_time=timezone.now().time(),
            end_time=timezone.now().time(),
            event_name="Legacy internal event",
            purpose="Testing",
            requester_type=Reservation.RequesterType.CAMPUS,
            status=Reservation.Status.PENDING,
        )

        match, matched_reservation = booker_lookup.organization_for_phone(
            phone, Reservation.RequesterType.CAMPUS
        )
        assert match == internal
        assert matched_reservation == legacy_reservation
        assert booker_lookup.organization_for_phone(
            phone, Reservation.RequesterType.EXTERNAL
        ) == (None, None)

        with patch(
            "notifications.email_service.send_booker_lookup_otp", return_value=True
        ) as send_otp:
            lookup_response = self.client.post(
                "/api/public/reservations/booker-lookup/",
                data=json.dumps(
                    {"phone": phone, "requester_type": Reservation.RequesterType.CAMPUS}
                ),
                content_type="application/json",
            )
        assert lookup_response.status_code == 202
        assert send_otp.call_args.args[0] == "legacy-booker@example.com"
        verify_response = self.client.post(
            "/api/public/reservations/booker-verify/",
            data=json.dumps(
                {
                    "verification_session": lookup_response.json()["verification_session"],
                    "otp": send_otp.call_args.args[1],
                }
            ),
            content_type="application/json",
        )
        assert verify_response.status_code == 200
        assert verify_response.json()["details"]["organization_id"] == internal.id
        assert verify_response.json()["details"]["organization_name"] == internal.organization_name
        assert verify_response.json()["details"]["organization_type"] == "INTERNAL"
        token = verify_response.json()["booker_session"]

        new_reservation = Reservation.objects.create(
            reservation_id="GSU-2026-90004",
            facility=self.facility,
            organization_ref=internal,
            organization=internal.organization_name,
            organization_type="",
            contact_phone=phone,
            contact_email="legacy-booker@example.com",
            contact_person="Updated representative",
            date=timezone.now().date() + timedelta(days=12),
            start_time=timezone.now().time(),
            end_time=timezone.now().time(),
            event_name="New internal event",
            purpose="Testing",
            requester_type=Reservation.RequesterType.CAMPUS,
            status=Reservation.Status.PENDING,
        )
        booker_lookup.apply_booker_updates(new_reservation, token)

        legacy_reservation.refresh_from_db()
        assert legacy_reservation.organization_ref == internal
        verification = BookerLookupVerification.objects.get(
            booker_token_hash=booker_lookup.hash_session_token(token)
        )
        assert verification.organization == internal
        assert booker_lookup.details_for(verification)["reservation_summary"]["total"] == 2

    def test_details_for_returns_reservation_summary(self):
        """Booker lookup details include organization summary and history."""
        # Create some reservations
        now = timezone.now()
        base_date = now.date()

        # Pending reservation
        pending = Reservation.objects.create(
            reservation_id="GSU-2026-00001",
            facility=self.facility,
            organization_ref=self.organization,
            organization="Test Organization",
            organization_type="SCHOOL",
            contact_email="test@example.com",
            contact_person="Test Person",
            date=base_date + timedelta(days=5),
            start_time=timezone.now().time(),
            end_time=timezone.now().time(),
            event_name="Pending Event",
            purpose="Testing",
            requester_type=Reservation.RequesterType.EXTERNAL,
            status=Reservation.Status.PENDING,
            created_at=now - timedelta(hours=24),
        )

        # Approved reservation
        approved = Reservation.objects.create(
            reservation_id="GSU-2026-00002",
            facility=self.facility,
            organization_ref=self.organization,
            organization="Test Organization",
            organization_type="SCHOOL",
            contact_email="test@example.com",
            contact_person="Test Person",
            date=base_date + timedelta(days=10),
            start_time=timezone.now().time(),
            end_time=timezone.now().time(),
            event_name="Approved Event",
            purpose="Testing",
            requester_type=Reservation.RequesterType.EXTERNAL,
            status=Reservation.Status.APPROVED,
            created_at=now - timedelta(hours=48),
        )

        active = Reservation.objects.create(
            reservation_id="GSU-2026-00004",
            facility=self.facility,
            organization_ref=self.organization,
            organization="Test Organization",
            organization_type="SCHOOL",
            contact_email="test@example.com",
            contact_person="Test Person",
            date=base_date + timedelta(days=12),
            start_time=timezone.now().time(),
            end_time=timezone.now().time(),
            event_name="Active Event",
            purpose="Testing",
            requester_type=Reservation.RequesterType.EXTERNAL,
            status=Reservation.Status.ACTIVE,
            created_at=now - timedelta(hours=60),
        )

        # Completed reservation
        completed = Reservation.objects.create(
            reservation_id="GSU-2026-00003",
            facility=self.facility,
            organization_ref=self.organization,
            organization="Test Organization",
            organization_type="SCHOOL",
            contact_email="test@example.com",
            contact_person="Test Person",
            date=base_date - timedelta(days=5),
            start_time=timezone.now().time(),
            end_time=timezone.now().time(),
            event_name="Completed Event",
            purpose="Testing",
            requester_type=Reservation.RequesterType.EXTERNAL,
            status=Reservation.Status.COMPLETED,
            created_at=now - timedelta(days=7),
        )

        # Create a mock verification
        verification = BookerLookupVerification(
            phone="+639123456789",
            organization=self.organization,
            contact_person="Test Person",
            contact_email="test@example.com",
        )

        # Get details
        details = booker_lookup.details_for(verification)

        # Verify summary exists
        assert "reservation_summary" in details
        summary = details["reservation_summary"]
        assert summary["total"] == 4
        assert summary["pending"] == 1
        assert summary["approved"] == 2  # APPROVED and ACTIVE
        assert summary["completed"] == 1
        assert summary["rejected"] == 0
        assert sum(
            summary[key] for key in ("pending", "approved", "completed", "rejected")
        ) == summary["total"]

        # Verify recent reservations
        assert "recent_reservations" in details
        recent = details["recent_reservations"]
        assert len(recent) == 4
        recent_statuses = [reservation["status"] for reservation in recent]
        assert Reservation.Status.PENDING in recent_statuses
        assert Reservation.Status.APPROVED in recent_statuses

        # Verify pending reservations
        assert "pending_reservations" in details
        pending_res = details["pending_reservations"]
        statuses = [r["status"] for r in pending_res]
        assert statuses == [Reservation.Status.PENDING]

    def test_details_for_empty_organization_has_zero_counts(self):
        """Organization with no reservations shows zero summary."""
        # Create a new organization with no reservations
        empty_org = Organization.objects.create(
            organization_name="Empty Organization",
            organization_type="SCHOOL_UNIVERSITY",
            contact_person="Empty Person",
            contact_email="empty@example.com",
            normalized_name="empty organization",
            verification_status=Organization.VerificationStatus.APPROVED,
            is_active=True,
        )

        verification = BookerLookupVerification(
            phone="+639000000000",
            organization=empty_org,
            contact_person="Empty Person",
            contact_email="empty@example.com",
        )

        details = booker_lookup.details_for(verification)

        summary = details["reservation_summary"]
        assert summary["total"] == 0
        assert summary["pending"] == 0
        assert summary["approved"] == 0
        assert summary["completed"] == 0
        assert summary["rejected"] == 0
        assert len(details["recent_reservations"]) == 0
        assert len(details["pending_reservations"]) == 0

    def test_details_for_null_organization_has_zero_counts(self):
        """Verification with no organization shows zero summary."""
        verification = BookerLookupVerification(
            phone="+639000000000",
            organization=None,
            contact_person="Unknown Person",
            contact_email="unknown@example.com",
        )

        details = booker_lookup.details_for(verification)

        # Should have the detail fields
        assert details["organization_id"] is None
        assert details["organization_name"] == ""

        # Should have empty summary
        summary = details["reservation_summary"]
        assert summary["total"] == 0
        assert len(details["recent_reservations"]) == 0
        assert len(details["pending_reservations"]) == 0

    def test_rejected_cancelled_counted_in_rejected(self):
        """REJECTED, CANCELLED, EXPIRED, NO_SHOW all count as 'rejected'."""
        now = timezone.now()
        base_date = now.date()

        # Create various terminal-status reservations
        statuses_to_count = [
            Reservation.Status.REJECTED,
            Reservation.Status.CANCELLED,
            Reservation.Status.EXPIRED,
            Reservation.Status.NO_SHOW,
        ]

        for idx, status in enumerate(statuses_to_count):
            Reservation.objects.create(
                reservation_id=f"GSU-2026-0000{idx}",
                facility=self.facility,
                organization_ref=self.organization,
                organization="Test Organization",
                organization_type="SCHOOL",
                contact_email="test@example.com",
                contact_person="Test Person",
                date=base_date - timedelta(days=idx + 1),
                start_time=timezone.now().time(),
                end_time=timezone.now().time(),
                event_name=f"Event {status}",
                purpose="Testing",
                requester_type=Reservation.RequesterType.EXTERNAL,
                status=status,
                created_at=now - timedelta(days=idx + 1),
            )

        verification = BookerLookupVerification(
            phone="+639123456789",
            organization=self.organization,
            contact_person="Test Person",
            contact_email="test@example.com",
        )

        details = booker_lookup.details_for(verification)
        summary = details["reservation_summary"]

        assert summary["total"] == 4
        assert summary["rejected"] == 4

    def test_recent_reservations_ordered_by_created_at(self):
        """Recent reservations are returned in descending created_at order."""
        now = timezone.now()
        base_date = now.date()

        # Create reservations with staggered creation times
        for i in range(3):
            reservation = Reservation.objects.create(
                reservation_id=f"GSU-2026-000{i}",
                facility=self.facility,
                organization_ref=self.organization,
                organization="Test Organization",
                organization_type="SCHOOL",
                contact_email="test@example.com",
                contact_person="Test Person",
                date=base_date + timedelta(days=i),
                start_time=timezone.now().time(),
                end_time=timezone.now().time(),
                event_name=f"Event {i}",
                purpose="Testing",
                requester_type=Reservation.RequesterType.EXTERNAL,
                status=Reservation.Status.COMPLETED,
                created_at=now - timedelta(hours=i),  # Each older by 1 hour
            )
            Reservation.objects.filter(pk=reservation.pk).update(
                created_at=now - timedelta(hours=i)
            )

        verification = BookerLookupVerification(
            phone="+639123456789",
            organization=self.organization,
            contact_person="Test Person",
            contact_email="test@example.com",
        )

        details = booker_lookup.details_for(verification)
        recent = details["recent_reservations"]

        # Should be in descending order (most recent first)
        assert recent[0]["event_name"] == "Event 0"  # Created most recently
        assert recent[1]["event_name"] == "Event 1"
        assert recent[2]["event_name"] == "Event 2"  # Created oldest

