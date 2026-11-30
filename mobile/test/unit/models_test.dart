import 'package:flutter_test/flutter_test.dart';
import 'package:gso_reserve/core/time/app_time.dart';
import 'package:gso_reserve/shared/models/availability.dart';
import 'package:gso_reserve/shared/models/facility.dart';
import 'package:gso_reserve/shared/models/notification.dart';
import 'package:gso_reserve/shared/models/reservation.dart';

void main() {
  group('Reservation DTO', () {
    test('parses summary and backend eligibility flags', () {
      final reservation = Reservation.fromJson({
        'id': 7,
        'reservation_id': 'GSO-2026-000007',
        'event_name': 'Leadership Seminar',
        'event_type': 'SEMINAR',
        'event_type_label': 'Seminar',
        'requester_type': 'CAMPUS',
        'organization': 'CAS',
        'facility': 'AVR',
        'facility_id': 2,
        'date': '2026-12-10',
        'start_time': '08:00:00',
        'end_time': '12:00:00',
        'status': 'PENDING',
        'status_label': 'Pending',
        'expected_participants': 40,
        'contact_person': 'Maria',
        'contact_email': 'maria@example.com',
        'contact_phone': null,
        'can_cancel': true,
        'cancellation_reason': null,
        'can_edit': true,
        'changes_requested': true,
        'check_in_window_open': false,
        'items': [
          {
            'id': 1,
            'equipment_id': 5,
            'equipment_name': 'Monobloc chair',
            'quantity': 40,
            'operator_requested': null,
            'returned': false,
          },
        ],
        'payment': {
          'payment_type': 'DOWN_PAYMENT',
          'total_amount': '5000.00',
          'amount_paid': '2500.00',
          'remaining_balance': '2500.00',
          'status': 'PARTIALLY_PAID',
          'is_outstanding': true,
        },
      });

      expect(reservation.reference, 'GSO-2026-000007');
      expect(reservation.canCancel, isTrue);
      expect(reservation.changesRequested, isTrue);
      expect(reservation.contactPhone, isNull);
      expect(reservation.items.single.quantity, 40);
      expect(reservation.payment!.isOutstanding, isTrue);
      expect(reservation.isTerminal, isFalse);
    });

    test('cached snapshot round-trips presentation fields', () {
      final original = Reservation.fromJson({
        'id': 1,
        'reservation_id': 'R-1',
        'event_name': 'Meeting',
        'status': 'APPROVED',
        'status_label': 'Approved',
        'date': '2026-12-01',
        'start_time': '09:00',
        'end_time': '10:00',
        'facility': 'Hall',
      });
      final restored = Reservation.fromJson(original.toCacheMap());
      expect(restored.reference, 'R-1');
      expect(restored.status, 'APPROVED');
      expect(restored.facility, 'Hall');
    });
  });

  group('Availability conflict', () {
    test('parses structured 409 report without conflict identity', () {
      final report = AvailabilityCheck.fromConflict({
        'detail': 'Resource conflict detected',
        'availability': {
          'facility': {'id': 1, 'name': 'Gym', 'available': false},
          'problems': [
            {'type': 'hours', 'message': 'Outside operating hours.'},
          ],
          'overall': {'ok': false, 'message': 'Not available'},
          'alternatives': [
            {'date': '2026-12-02', 'start_time': '08:00', 'end_time': '12:00'},
          ],
        },
      });
      expect(report.ok, isFalse);
      expect(report.facilityName, 'Gym');
      expect(report.problems.single.type, 'hours');
      expect(report.alternatives.single.date, '2026-12-02');
    });
  });

  group('Facility DTO', () {
    test('uses gallery primary image and operating hours', () {
      final facility = Facility.fromJson({
        'id': 3,
        'name': 'Gymnasium',
        'facility_type_label': 'Gymnasium',
        'capacity': 500,
        'location': 'Main Campus',
        'status': 'OPERATIONAL',
        'status_label': 'Operational',
        'is_active': true,
        'images': [
          {'id': 1, 'url': 'https://example.com/one.jpg', 'is_primary': false},
          {'id': 2, 'url': 'https://example.com/two.jpg', 'is_primary': true},
        ],
        'operating_hours': [
          {
            'day_of_week': 0,
            'day_label': 'Monday',
            'open_time': '08:00:00',
            'close_time': '17:00:00',
            'is_closed': false,
          },
        ],
        'has_history': true,
      });
      expect(facility.primaryImageUrl, 'https://example.com/two.jpg');
      expect(facility.operatingHours.single.summary, '08:00 – 17:00');
      expect(facility.hasHistory, isTrue);
    });
  });

  group('Notification deep links', () {
    test('maps a web reservation path to a mobile route', () {
      final notification = AppNotification.fromJson({
        'id': 1,
        'title': 'Approved',
        'message': 'Your reservation was approved.',
        'link': '/reservations/12',
        'created_at': '2026-11-30T10:00:00+0800',
      });
      expect(notification.mobileRoute, '/reservations/12');
    });

    test('returns null for unknown links', () {
      final notification = AppNotification.fromJson({
        'id': 2,
        'link': '/equipment/4',
      });
      expect(notification.mobileRoute, isNull);
    });
  });

  group('Formatting', () {
    test('12-hour times and Manila-safe durations', () {
      expect(AppTime.time12('08:05:00'), '8:05 AM');
      expect(AppTime.time12('13:00'), '1:00 PM');
      expect(AppTime.time12('00:30'), '12:30 AM');
      expect(AppTime.durationLabel('08:00', '12:30'), '4 h 30 m');
      expect(AppTime.apiDate(DateTime(2026, 1, 5)), '2026-01-05');
    });

    test('currency formats fixed-point strings', () {
      expect(money('5000.00'), contains('5,000.00'));
      expect(money('0.00'), contains('0.00'));
    });
  });
}
