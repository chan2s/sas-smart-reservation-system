import 'dart:async';

import '../../../shared/models/availability.dart';

/// Delays work until rapid input has settled.
///
/// Typing a participant count or using a quantity stepper fires many changes.
/// Only the last one should reach the server.
class Debouncer {
  Debouncer({this.delay = const Duration(milliseconds: 350)});

  final Duration delay;
  Timer? _timer;

  bool get isPending => _timer?.isActive ?? false;

  void schedule(void Function() action) {
    _timer?.cancel();
    _timer = Timer(delay, action);
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
  }

  void dispose() => cancel();
}

/// Drops responses that a newer request has already superseded.
class RequestSequencer {
  int _latest = 0;

  int begin() => ++_latest;

  bool isCurrent(int token) => token == _latest;

  /// Invalidates the request currently in flight without starting a new one.
  void cancel() {
    _latest++;
  }
}

/// How the requester's chosen quantity compares with the recommendation.
enum RecommendationMatch {
  notSelected,
  below,
  meets,
  above,
  exceedsStock,
}

/// One recommendation joined with the quantity the requester will request.
class RecommendationFeedback {
  const RecommendationFeedback({
    required this.recommendation,
    required this.selected,
    required this.available,
  });

  final ResourceRecommendation recommendation;
  final int selected;

  /// Units free for this schedule, from the latest server response.
  final int available;

  int get target => recommendation.recommended;

  /// The configured rule needs more units than the schedule can provide.
  bool get stockShortage => recommendation.quantity > available;

  bool get exceedsStock => selected > available;

  RecommendationMatch get match {
    if (selected <= 0) return RecommendationMatch.notSelected;
    if (exceedsStock) return RecommendationMatch.exceedsStock;
    if (selected < target) return RecommendationMatch.below;
    if (selected == target) return RecommendationMatch.meets;
    return RecommendationMatch.above;
  }

  bool get meetsRecommendation => match == RecommendationMatch.meets;

  String get matchLabel => switch (match) {
    RecommendationMatch.notSelected => 'Not selected',
    RecommendationMatch.below => 'Below recommendation',
    RecommendationMatch.meets => 'Meets recommendation',
    RecommendationMatch.above => 'Above recommendation',
    RecommendationMatch.exceedsStock => 'Exceeds availability',
  };

  /// Compact status used under the quantity stepper.
  String get comparisonMessage => switch (match) {
    RecommendationMatch.notSelected =>
      'Recommended: $target. Select this item to add it.',
    RecommendationMatch.below =>
      'Recommended: $target. Selected $selected, so ${
        target - selected
      } more ${target - selected == 1 ? 'unit is' : 'units are'} suggested.',
    RecommendationMatch.meets => 'Meets the recommendation of $target.',
    RecommendationMatch.above =>
      'Above the recommendation of $target, but within available stock.',
    RecommendationMatch.exceedsStock =>
      'Only $available ${available == 1 ? 'unit is' : 'units are'} available '
          'for this schedule.',
  };

  /// Why the server recommends this quantity (its configuration decides).
  String get reason {
    final reason = recommendation.reason.trim();
    final calculation = recommendation.calculation.trim();
    if (reason.isEmpty) return calculation;
    if (calculation.isEmpty) return reason;
    return '$reason · $calculation';
  }
}

/// Lifecycle of the availability shown on the reservation form.
enum AvailabilityPhase {
  incomplete,
  checking,
  verified,
  conflict,
  failed,
  unverified,
}

class AvailabilityStatus {
  const AvailabilityStatus({
    required this.phase,
    this.message = '',
    this.verifiedAt,
  });

  final AvailabilityPhase phase;
  final String message;
  final DateTime? verifiedAt;

  bool get isVerified => phase == AvailabilityPhase.verified;

  String get label => switch (phase) {
    AvailabilityPhase.incomplete => 'Choose a schedule',
    AvailabilityPhase.checking => 'Checking availability',
    AvailabilityPhase.verified => 'Available',
    AvailabilityPhase.conflict => 'Conflict',
    AvailabilityPhase.failed => 'Check failed',
    AvailabilityPhase.unverified => 'Unverified',
  };

  /// Short sentence for banners and cards.
  String get detail => switch (phase) {
    AvailabilityPhase.incomplete =>
      'Choose a date and both times to check availability.',
    AvailabilityPhase.checking => 'Checking the latest server availability…',
    AvailabilityPhase.verified => message.isEmpty
        ? 'Equipment availability is confirmed for this schedule.'
        : message,
    AvailabilityPhase.conflict => message.isEmpty
        ? 'Some equipment is not available for this schedule.'
        : message,
    AvailabilityPhase.failed =>
      'Availability could not be checked. Try again before submitting.',
    AvailabilityPhase.unverified =>
      'Availability is not verified. Cached values are shown and the server '
          'will check again when the reservation is submitted.',
  };

  StatusTone get tone => switch (phase) {
    AvailabilityPhase.verified => StatusTone.positive,
    AvailabilityPhase.conflict || AvailabilityPhase.failed =>
      StatusTone.negative,
    AvailabilityPhase.checking => StatusTone.neutral,
    AvailabilityPhase.incomplete || AvailabilityPhase.unverified =>
      StatusTone.warning,
  };
}

enum StatusTone { positive, negative, warning, neutral }

/// Builds the phase shown on the form from the current request and state.
AvailabilityStatus describeAvailability({
  required bool scheduleComplete,
  required bool checking,
  required bool offline,
  required String? error,
  required AvailabilityCheck? report,
  required DateTime? verifiedAt,
}) {
  if (!scheduleComplete) {
    return const AvailabilityStatus(phase: AvailabilityPhase.incomplete);
  }
  if (checking) {
    return AvailabilityStatus(
      phase: AvailabilityPhase.checking,
      verifiedAt: verifiedAt,
    );
  }
  if (offline) {
    return AvailabilityStatus(
      phase: AvailabilityPhase.unverified,
      verifiedAt: verifiedAt,
    );
  }
  if (error != null && report == null) {
    return AvailabilityStatus(
      phase: AvailabilityPhase.failed,
      message: error,
      verifiedAt: verifiedAt,
    );
  }
  if (report != null) {
    return AvailabilityStatus(
      phase: report.ok
          ? AvailabilityPhase.verified
          : AvailabilityPhase.conflict,
      message: report.message,
      verifiedAt: verifiedAt,
    );
  }
  return AvailabilityStatus(
    phase: AvailabilityPhase.unverified,
    verifiedAt: verifiedAt,
  );
}
