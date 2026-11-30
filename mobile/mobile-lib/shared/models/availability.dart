import 'json.dart';

class PricingFeeLine {
  const PricingFeeLine({
    required this.feeType,
    required this.feeTypeLabel,
    required this.description,
    required this.quantity,
    required this.unit,
    required this.unitPrice,
    required this.subtotal,
    this.waived = false,
    this.waiverReason = '',
  });

  final String feeType;
  final String feeTypeLabel;
  final String description;
  final String quantity;
  final String unit;
  final String unitPrice;
  final String subtotal;
  final bool waived;
  final String waiverReason;

  factory PricingFeeLine.fromJson(Map<String, dynamic> json) => PricingFeeLine(
    feeType: jsonString(json['fee_type']),
    feeTypeLabel: jsonString(json['fee_type_label']),
    description: jsonString(json['description']),
    quantity: jsonString(json['quantity']),
    unit: jsonString(json['unit']),
    unitPrice: jsonString(json['unit_price']),
    subtotal: jsonString(json['subtotal']),
    waived: jsonBool(json['waived']),
    waiverReason: jsonString(json['waiver_reason']),
  );
}

class PricingQuote {
  const PricingQuote({
    required this.requesterType,
    required this.external,
    required this.fees,
    required this.total,
    required this.referenceTotal,
    required this.note,
    required this.currency,
    required this.durationHours,
  });

  final String requesterType;
  final bool external;
  final List<PricingFeeLine> fees;
  final String total;
  final String referenceTotal;
  final String note;
  final String currency;
  final String durationHours;

  factory PricingQuote.fromJson(Map<String, dynamic> json) => PricingQuote(
    requesterType: jsonString(json['requester_type']),
    external: jsonBool(json['external']),
    fees: jsonList(
      json['fees'],
    ).map((item) => PricingFeeLine.fromJson(jsonMap(item))).toList(),
    total: jsonString(json['total'], fallback: '0.00'),
    referenceTotal: jsonString(json['reference_total'], fallback: '0.00'),
    note: jsonString(json['note']),
    currency: jsonString(json['currency'], fallback: 'PHP'),
    durationHours: jsonString(json['duration_hours']),
  );
}

class AvailabilityProblem {
  const AvailabilityProblem({required this.type, required this.message});

  final String type;
  final String message;

  factory AvailabilityProblem.fromJson(Map<String, dynamic> json) =>
      AvailabilityProblem(
        type: jsonString(json['type']),
        message: jsonString(json['message']),
      );
}

class AvailabilityItem {
  const AvailabilityItem({
    required this.equipmentId,
    required this.name,
    required this.requested,
    required this.available,
    required this.total,
    required this.status,
    required this.message,
  });

  final int equipmentId;
  final String name;
  final int requested;
  final int available;
  final int total;
  final String status;
  final String message;

  factory AvailabilityItem.fromJson(Map<String, dynamic> json) =>
      AvailabilityItem(
        equipmentId: jsonInt(json['equipment_id']),
        name: jsonString(json['name']),
        requested: jsonInt(json['requested']),
        available: jsonInt(json['available']),
        total: jsonInt(json['total']),
        status: jsonString(json['status']),
        message: jsonString(json['message']),
      );
}

class AlternativeSlot {
  const AlternativeSlot({
    required this.date,
    required this.startTime,
    required this.endTime,
    this.pricing,
  });

  final String date;
  final String startTime;
  final String endTime;
  final PricingQuote? pricing;

  factory AlternativeSlot.fromJson(Map<String, dynamic> json) =>
      AlternativeSlot(
        date: jsonString(json['date']),
        startTime: jsonString(json['start_time']),
        endTime: jsonString(json['end_time']),
        pricing: jsonMap(json['pricing']).isEmpty
            ? null
            : PricingQuote.fromJson(jsonMap(json['pricing'])),
      );
}

class AvailabilityCheck {
  const AvailabilityCheck({
    required this.facilityName,
    required this.facilityAvailable,
    required this.items,
    required this.problems,
    required this.ok,
    required this.message,
    this.pricing,
    this.alternatives = const [],
  });

  final String facilityName;
  final bool facilityAvailable;
  final List<AvailabilityItem> items;
  final List<AvailabilityProblem> problems;
  final bool ok;
  final String message;
  final PricingQuote? pricing;
  final List<AlternativeSlot> alternatives;

  factory AvailabilityCheck.fromJson(Map<String, dynamic> json) {
    final facility = jsonMap(json['facility']);
    final overall = jsonMap(json['overall']);
    return AvailabilityCheck(
      facilityName: jsonString(facility['name']),
      facilityAvailable: jsonBool(facility['available']),
      items: jsonList(
        json['items'],
      ).map((item) => AvailabilityItem.fromJson(jsonMap(item))).toList(),
      problems: jsonList(
        json['problems'],
      ).map((item) => AvailabilityProblem.fromJson(jsonMap(item))).toList(),
      ok: jsonBool(overall['ok']),
      message: jsonString(overall['message']),
      pricing: jsonMap(json['pricing']).isEmpty
          ? null
          : PricingQuote.fromJson(jsonMap(json['pricing'])),
      alternatives: jsonList(
        json['alternatives'],
      ).map((item) => AlternativeSlot.fromJson(jsonMap(item))).toList(),
    );
  }

  /// Parses the structured `availability` report inside a 409 body.
  factory AvailabilityCheck.fromConflict(Map<String, dynamic> json) {
    return AvailabilityCheck.fromJson(
      json['availability'] is Map ? jsonMap(json['availability']) : json,
    );
  }
}

class ResourceRecommendation {
  const ResourceRecommendation({
    required this.equipmentId,
    required this.name,
    required this.category,
    required this.quantity,
    required this.available,
    required this.recommended,
    required this.status,
    required this.canFulfill,
    required this.reason,
    required this.calculation,
    this.warning,
    this.estimatedCost,
  });

  final int equipmentId;
  final String name;
  final String category;
  final int quantity;
  final int available;
  final int recommended;
  final String status;
  final bool canFulfill;
  final String reason;
  final String calculation;
  final String? warning;
  final String? estimatedCost;

  factory ResourceRecommendation.fromJson(Map<String, dynamic> json) =>
      ResourceRecommendation(
        equipmentId: jsonInt(json['equipment_id']),
        name: jsonString(json['name']),
        category: jsonString(json['category']),
        quantity: jsonInt(json['quantity']),
        available: jsonInt(json['available']),
        recommended: jsonInt(json['recommended']),
        status: jsonString(json['status']),
        canFulfill: jsonBool(json['can_fulfill']),
        reason: jsonString(json['reason']),
        calculation: jsonString(json['calculation']),
        warning: jsonStringOrNull(json['warning']),
        estimatedCost: jsonStringOrNull(json['estimated_cost']),
      );
}

class RecommendationBundle {
  const RecommendationBundle({required this.recommendations, this.pricing});

  final List<ResourceRecommendation> recommendations;
  final PricingQuote? pricing;

  factory RecommendationBundle.fromJson(Map<String, dynamic> json) =>
      RecommendationBundle(
        recommendations: jsonList(json['recommendations'])
            .map((item) => ResourceRecommendation.fromJson(jsonMap(item)))
            .toList(),
        pricing: jsonMap(json['pricing']).isEmpty
            ? null
            : PricingQuote.fromJson(jsonMap(json['pricing'])),
      );
}

class BookedDateEvent {
  const BookedDateEvent({
    required this.eventName,
    required this.facilityName,
    required this.date,
    required this.startTime,
    required this.endTime,
    required this.status,
    required this.statusLabel,
    this.resources = const [],
  });

  final String eventName;
  final String facilityName;
  final String date;
  final String startTime;
  final String endTime;
  final String status;
  final String statusLabel;
  final List<String> resources;

  factory BookedDateEvent.fromJson(Map<String, dynamic> json) =>
      BookedDateEvent(
        eventName: jsonString(json['event_name']),
        facilityName: jsonString(json['facility_name']),
        date: jsonString(json['date']),
        startTime: jsonString(json['start_time']),
        endTime: jsonString(json['end_time']),
        status: jsonString(json['status']),
        statusLabel: jsonString(json['status_label']),
        resources: jsonStringList(json['resources']),
      );
}
