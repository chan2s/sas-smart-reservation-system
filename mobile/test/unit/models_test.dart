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
        'reservation_id': 'GSU-2026-000007',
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

      expect(reservation.reference, 'GSU-2026-000007');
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

  group('Facility resource allocation', () {
    Map<String, dynamic> resourceJson({
      String allocationType = 'RESERVABLE',
      String assignmentStatus = 'AVAILABLE',
      String equipmentStatus = 'AVAILABLE',
      int available = 2,
      int reserved = 0,
      int underMaintenance = 0,
    }) => {
      'id': 12,
      'facility': 4,
      'equipment_id': 31,
      'name': 'Gymnasium LED Wall',
      'unit': 'system',
      'allocation_type': allocationType,
      'status': assignmentStatus,
      'status_label': assignmentStatus == 'AVAILABLE'
          ? 'Available'
          : assignmentStatus == 'MAINTENANCE'
          ? 'Under Maintenance'
          : 'Unavailable',
      'equipment_status': equipmentStatus,
      'quantity': 1,
      'total_quantity': 1,
      'is_active': true,
      'availability': {
        'total': 1,
        'available': available,
        'reserved': reserved,
        'under_maintenance': underMaintenance,
        'status': available > 0 ? 'AVAILABLE' : 'UNAVAILABLE',
      },
    };

    test('deserializes fixed allocation and uses server availability', () {
      final resource = FacilityResource.fromJson(
        resourceJson(allocationType: 'FIXED', available: 1),
      );

      expect(resource.allocationType, 'FIXED');
      expect(resource.facilityId, 4);
      expect(resource.equipmentId, 31);
      expect(resource.belongsToFacility(4), isTrue);
      expect(resource.belongsToFacility(9), isFalse);
      expect(resource.selectable, isTrue);
      expect(resource.maxQuantity, 1);
    });

    test('blocks inactive, maintenance and unavailable assignments', () {
      final underMaintenance = FacilityResource.fromJson(
        resourceJson(available: 0, underMaintenance: 1),
      );
      final nonOperational = FacilityResource.fromJson(
        resourceJson(equipmentStatus: 'UNAVAILABLE', available: 0),
      );
      final assignmentUnavailable = FacilityResource.fromJson(
        resourceJson(assignmentStatus: 'UNAVAILABLE', available: 0),
      );

      for (final resource in [
        underMaintenance,
        nonOperational,
        assignmentUnavailable,
      ]) {
        expect(resource.selectable, isFalse);
        expect(resource.maxQuantity, 0);
      }
    });

    test('fixed equipment ignores overlapping reservations', () {
      // Django reports fixed installations independently of reservation
      // overlaps; two Gymnasium events may both use the LED wall.
      final first = FacilityResource.fromJson(
        resourceJson(allocationType: 'FIXED', available: 1, reserved: 4),
      );
      final second = FacilityResource.fromJson(
        resourceJson(allocationType: 'FIXED', available: 1, reserved: 7),
      );

      for (final resource in [first, second]) {
        expect(resource.isFixed, isTrue);
        expect(resource.selectable, isTrue);
        expect(resource.maxQuantity, 1);
        expect(resource.unavailableReason, isEmpty);
      }
    });

    test('filters out equipment assigned to another facility', () {
      final gymnasium = FacilityResource.fromJson(
        resourceJson(allocationType: 'FIXED', available: 1),
      );
      final dorm = FacilityResource.fromJson({
        ...resourceJson(allocationType: 'RESERVABLE', available: 3),
        'id': 13,
        'facility': 9,
        'equipment_id': 40,
        'name': 'Monobloc chairs',
      });

      final gymnasiumResources = FacilityResource.forFacility([
        gymnasium,
        dorm,
      ], 4);
      expect(gymnasiumResources.map((item) => item.name), [
        'Gymnasium LED Wall',
      ]);

      final dormResources = FacilityResource.forFacility([gymnasium, dorm], 9);
      expect(dormResources.map((item) => item.name), ['Monobloc chairs']);
      expect(
        FacilityResource.forFacility([gymnasium], 9),
        isEmpty,
        reason: 'A fixed item is never offered outside its facility.',
      );
    });

    test('fixed equipment outside its facility cannot be selected', () {
      // The server returns zero availability for a facility where the fixed
      // item is not installed, and the assignment does not belong to it.
      final resource = FacilityResource.fromJson(
        resourceJson(allocationType: 'FIXED', available: 0, reserved: 2),
      );

      expect(resource.belongsToFacility(9), isFalse);
      expect(resource.selectable, isFalse);
      expect(resource.maxQuantity, 0);
    });

    test('ordinary equipment still respects reservation overlaps', () {
      final resource = FacilityResource.fromJson(
        resourceJson(allocationType: 'RESERVABLE', available: 0, reserved: 2),
      );

      expect(resource.isFixed, isFalse);
      expect(resource.selectable, isFalse);
      expect(resource.maxQuantity, 0);
      expect(resource.unavailableReason, 'Unavailable for this schedule');
    });

    test('reports why fixed equipment is unavailable', () {
      expect(
        FacilityResource.fromJson(
          resourceJson(
            allocationType: 'FIXED',
            available: 0,
            underMaintenance: 1,
          ),
        ).unavailableReason,
        'Under maintenance',
      );
      expect(
        FacilityResource.fromJson(
          resourceJson(
            allocationType: 'FIXED',
            available: 0,
            equipmentStatus: 'OUT_OF_SERVICE',
          ),
        ).unavailableReason,
        'Equipment out of service',
      );
      expect(
        FacilityResource.fromJson(
          resourceJson(
            allocationType: 'FIXED',
            assignmentStatus: 'UNAVAILABLE',
            available: 0,
          ),
        ).unavailableReason,
        'Unavailable',
      );
    });

    test('keeps older cached API records readable but not selectable', () {
      final oldPayload = resourceJson()..remove('allocation_type');
      oldPayload.remove('equipment_status');
      final resource = FacilityResource.fromJson(oldPayload);

      expect(resource.allocationType, 'UNKNOWN');
      expect(resource.equipmentStatus, 'AVAILABLE');
      expect(resource.selectable, isFalse);
      expect(resource.maxQuantity, 0);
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
