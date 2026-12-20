import 'package:flutter_test/flutter_test.dart';
import 'package:gso_reserve/features/reservations/domain/equipment_advisor.dart';
import 'package:gso_reserve/shared/models/availability.dart';
import 'package:gso_reserve/shared/models/facility.dart';

Map<String, dynamic> recommendationJson({
  int participants = 50,
  int quantity = 50,
  int available = 50,
  int recommended = 50,
  String reason = '1 chair per participant',
  String calculation = '50 × 1',
}) => {
  'equipment_id': 7,
  'name': 'Monobloc chair',
  'category': 'Seating',
  'quantity': quantity,
  'available': available,
  'recommended': recommended,
  'status': available >= quantity ? 'AVAILABLE' : 'PARTIAL',
  'can_fulfill': available >= quantity,
  'reason': reason,
  'calculation': calculation,
  'warning': available < quantity
      ? 'Only $available of the recommended $quantity units are currently available.'
      : null,
};

RecommendationFeedback feedbackFor({
  required int selected,
  int participants = 50,
  int quantity = 50,
  int available = 50,
  int recommended = 50,
}) => RecommendationFeedback(
  recommendation: ResourceRecommendation.fromJson(
    recommendationJson(
      participants: participants,
      quantity: quantity,
      available: available,
      recommended: recommended,
      calculation: '$participants × 1',
    ),
  ),
  selected: selected,
  available: available,
);

void main() {
  group('Chair recommendation feedback', () {
    test('meets the recommendation for the entered participant count', () {
      for (final participants in [50, 100, 200]) {
        final feedback = feedbackFor(
          selected: participants,
          participants: participants,
          quantity: participants,
          available: 300,
          recommended: participants,
        );
        expect(feedback.target, participants);
        expect(feedback.match, RecommendationMatch.meets);
        expect(feedback.meetsRecommendation, isTrue);
        expect(feedback.comparisonMessage, contains('$participants'));
      }
    });

    test('reports a selected quantity below the recommendation', () {
      final feedback = feedbackFor(selected: 30);
      expect(feedback.match, RecommendationMatch.below);
      expect(feedback.matchLabel, 'Below recommendation');
      expect(feedback.comparisonMessage, contains('20 more units'));
    });

    test('allows a manual quantity above the recommendation within stock', () {
      final feedback = feedbackFor(selected: 70, available: 80);
      expect(feedback.match, RecommendationMatch.above);
      expect(feedback.exceedsStock, isFalse);
      expect(feedback.comparisonMessage, contains('within available stock'));
    });

    test('warns when the selected quantity exceeds available stock', () {
      final feedback = feedbackFor(selected: 90, available: 80);
      expect(feedback.match, RecommendationMatch.exceedsStock);
      expect(feedback.exceedsStock, isTrue);
      expect(feedback.comparisonMessage, contains('Only 80 units are available'));
    });

    test('flags a configured rule that stock cannot fully satisfy', () {
      final feedback = feedbackFor(
        selected: 150,
        participants: 200,
        quantity: 200,
        available: 150,
        recommended: 150,
      );
      expect(feedback.stockShortage, isTrue);
      expect(feedback.meetsRecommendation, isTrue);
      expect(feedback.recommendation.warning, contains('Only 150'));
    });

    test('keeps the reason and calculation from the backend', () {
      final feedback = feedbackFor(selected: 50);
      expect(feedback.reason, '1 chair per participant · 50 × 1');
    });

    test('nothing is selected yet', () {
      final feedback = feedbackFor(selected: 0);
      expect(feedback.match, RecommendationMatch.notSelected);
      expect(feedback.comparisonMessage, contains('Recommended: 50'));
    });
  });

  group('Debouncer', () {
    test('collapses rapid participant edits and keeps the latest value', () async {
      final debouncer = Debouncer(delay: const Duration(milliseconds: 20));
      addTearDown(debouncer.dispose);
      var value = '';
      for (final edit in ['5', '50', '500']) {
        debouncer.schedule(() => value = edit);
      }
      expect(debouncer.isPending, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(value, '500');
      expect(debouncer.isPending, isFalse);
    });

    test('cancel stops a pending request', () async {
      final debouncer = Debouncer(delay: const Duration(milliseconds: 20));
      addTearDown(debouncer.dispose);
      var calls = 0;
      debouncer.schedule(() => calls++);
      debouncer.cancel();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(calls, 0);
    });
  });

  group('Stale availability responses', () {
    test('an older request cannot replace a newer result', () {
      final sequencer = RequestSequencer();
      final first = sequencer.begin();
      final second = sequencer.begin();
      expect(sequencer.isCurrent(first), isFalse);
      expect(sequencer.isCurrent(second), isTrue);

      sequencer.cancel();
      expect(sequencer.isCurrent(second), isFalse);
    });
  });

  group('Availability status', () {
    AvailabilityStatus status({
      bool scheduleComplete = true,
      bool checking = false,
      bool offline = false,
      String? error,
      AvailabilityCheck? report,
    }) => describeAvailability(
      scheduleComplete: scheduleComplete,
      checking: checking,
      offline: offline,
      error: error,
      report: report,
      verifiedAt: null,
    );

    test('incomplete schedule cannot claim a result', () {
      final value = status(scheduleComplete: false);
      expect(value.phase, AvailabilityPhase.incomplete);
      expect(value.label, 'Choose a schedule');
    });

    test('checking takes precedence over an older report', () {
      final value = status(checking: true);
      expect(value.phase, AvailabilityPhase.checking);
    });

    test('offline availability is unverified, never available', () {
      final value = status(offline: true);
      expect(value.phase, AvailabilityPhase.unverified);
      expect(value.detail, contains('not verified'));
      expect(value.isVerified, isFalse);
    });

    test('a failed check is reported as failed', () {
      final value = status(error: 'Network unreachable');
      expect(value.phase, AvailabilityPhase.failed);
      expect(value.detail, contains('could not be checked'));
    });

    test('a server report marks the window available or in conflict', () {
      final ok = AvailabilityCheck.fromJson({
        'facility': {'name': 'Gym', 'available': true},
        'overall': {'ok': true, 'message': 'All resources available.'},
      });
      expect(status(report: ok).phase, AvailabilityPhase.verified);

      final conflict = AvailabilityCheck.fromJson({
        'facility': {'name': 'Gym', 'available': true},
        'overall': {'ok': false, 'message': 'Chairs are fully reserved.'},
      });
      expect(status(report: conflict).phase, AvailabilityPhase.conflict);
    });
  });

  group('Live resource limits', () {
    FacilityResource resource({int available = 2, String allocation = 'RESERVABLE'}) =>
        FacilityResource.fromJson({
          'id': 1,
          'facility': 4,
          'equipment_id': 7,
          'name': 'Monobloc chair',
          'unit': 'unit',
          'allocation_type': allocation,
          'status': 'AVAILABLE',
          'status_label': 'Available',
          'equipment_status': 'AVAILABLE',
          'quantity': 2,
          'total_quantity': 10,
          'is_active': true,
          'availability': {
            'total': 10,
            'available': available,
            'reserved': 0,
            'under_maintenance': 0,
            'status': available > 0 ? 'AVAILABLE' : 'UNAVAILABLE',
          },
        });

    test('a fresher availability value replaces the cached limit', () {
      final item = resource(available: 2);
      expect(item.maxQuantityFor(6), 6);
      expect(item.maxQuantityFor(0), 0);
    });

    test('fixed equipment uses the live server value too', () {
      final item = resource(available: 1, allocation: 'FIXED');
      expect(item.isOperational, isTrue);
      expect(item.maxQuantityFor(1), 1);
    });

    test('maintenance still blocks a fresh value', () {
      final item = FacilityResource.fromJson({
        'id': 2,
        'facility': 4,
        'equipment_id': 8,
        'name': 'Sound System',
        'allocation_type': 'FIXED',
        'status': 'MAINTENANCE',
        'status_label': 'Under Maintenance',
        'equipment_status': 'AVAILABLE',
        'quantity': 1,
        'total_quantity': 1,
        'is_active': true,
        'availability': {
          'total': 1,
          'available': 0,
          'reserved': 0,
          'under_maintenance': 1,
          'status': 'UNAVAILABLE',
        },
      });
      expect(item.isOperational, isFalse);
      expect(item.maxQuantityFor(1), 0);
      expect(item.unavailableReason, 'Under Maintenance');
    });
  });
}
