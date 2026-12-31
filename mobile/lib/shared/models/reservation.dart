import 'json.dart';

class ReservationItem {
  const ReservationItem({
    required this.id,
    required this.equipmentId,
    required this.equipmentName,
    required this.category,
    required this.quantity,
    required this.operatorRequested,
    required this.returned,
  });

  final int id;
  final int equipmentId;
  final String equipmentName;
  final String category;
  final int quantity;
  final bool? operatorRequested;
  final bool returned;

  factory ReservationItem.fromJson(Map<String, dynamic> json) =>
      ReservationItem(
        id: jsonInt(json['id']),
        equipmentId: jsonInt(json['equipment_id'] ?? json['equipment']),
        equipmentName: jsonString(json['equipment_name']),
        category: jsonString(json['category']),
        quantity: jsonInt(json['quantity']),
        operatorRequested: json['operator_requested'] is bool
            ? json['operator_requested'] as bool
            : null,
        returned: jsonBool(json['returned']),
      );

  Map<String, dynamic> toApiItem() => {
    'equipment_id': equipmentId,
    'quantity': quantity,
    if (operatorRequested != null) 'operator': operatorRequested,
  };
}

class ReservationEvent {
  const ReservationEvent({
    required this.eventType,
    required this.eventTypeLabel,
    required this.actorName,
    required this.message,
    required this.createdAt,
    required this.fromStatus,
    required this.toStatus,
  });

  final String eventType;
  final String eventTypeLabel;
  final String actorName;
  final String message;
  final String createdAt;
  final String fromStatus;
  final String toStatus;

  factory ReservationEvent.fromJson(Map<String, dynamic> json) =>
      ReservationEvent(
        eventType: jsonString(json['event_type']),
        eventTypeLabel: jsonString(json['event_type_label']),
        actorName: jsonString(json['actor_name']),
        message: jsonString(json['message']),
        createdAt: jsonString(json['created_at']),
        fromStatus: jsonString(json['from_status']),
        toStatus: jsonString(json['to_status']),
      );
}

class InspectionReport {
  const InspectionReport({
    required this.facilityCondition,
    required this.facilityConditionLabel,
    required this.equipmentReturned,
    required this.missingItems,
    required this.notes,
    required this.reportedByName,
    required this.createdAt,
  });

  final String facilityCondition;
  final String facilityConditionLabel;
  final bool equipmentReturned;
  final String missingItems;
  final String notes;
  final String reportedByName;
  final String createdAt;

  factory InspectionReport.fromJson(Map<String, dynamic> json) =>
      InspectionReport(
        facilityCondition: jsonString(json['facility_condition']),
        facilityConditionLabel: jsonString(json['facility_condition_label']),
        equipmentReturned: jsonBool(json['equipment_returned']),
        missingItems: jsonString(json['missing_items']),
        notes: jsonString(json['notes']),
        reportedByName: jsonString(json['reported_by_name']),
        createdAt: jsonString(json['created_at']),
      );
}

class FeeLine {
  const FeeLine({
    required this.feeType,
    required this.description,
    required this.quantity,
    required this.unitPrice,
    required this.subtotal,
  });

  final String feeType;
  final String description;
  final String quantity;
  final String unitPrice;
  final String subtotal;

  factory FeeLine.fromJson(Map<String, dynamic> json) => FeeLine(
    feeType: jsonString(json['fee_type']),
    description: jsonString(json['description']),
    quantity: jsonString(json['quantity']),
    unitPrice: jsonString(json['unit_price']),
    subtotal: jsonString(json['subtotal']),
  );
}

class PaymentInfo {
  const PaymentInfo({
    required this.paymentType,
    required this.paymentTypeLabel,
    required this.totalAmount,
    required this.downPaymentAmount,
    required this.requiredAmount,
    required this.amountPaid,
    required this.remainingDownpayment,
    required this.remainingBalance,
    required this.status,
    required this.statusLabel,
    required this.isOutstanding,
    this.approvalWarning,
  });

  final String paymentType;
  final String paymentTypeLabel;
  final String totalAmount;
  final String downPaymentAmount;
  final String requiredAmount;
  final String amountPaid;
  final String remainingDownpayment;
  final String remainingBalance;
  final String status;
  final String statusLabel;
  final bool isOutstanding;
  final String? approvalWarning;

  factory PaymentInfo.fromJson(Map<String, dynamic> json) => PaymentInfo(
    paymentType: jsonString(json['payment_type']),
    paymentTypeLabel: jsonString(json['payment_type_label']),
    totalAmount: jsonString(json['total_amount'], fallback: '0.00'),
    downPaymentAmount: jsonString(
      json['down_payment_amount'],
      fallback: '0.00',
    ),
    requiredAmount: jsonString(json['required_amount'], fallback: '0.00'),
    amountPaid: jsonString(json['amount_paid'], fallback: '0.00'),
    remainingDownpayment: jsonString(
      json['remaining_downpayment'],
      fallback: jsonString(json['remaining_balance'], fallback: '0.00'),
    ),
    remainingBalance: jsonString(json['remaining_balance'], fallback: '0.00'),
    status: jsonString(json['status']),
    statusLabel: jsonString(json['status_label']),
    isOutstanding: jsonBool(json['is_outstanding']),
    approvalWarning: jsonStringOrNull(json['approval_warning']),
  );
}

class RescheduleReview {
  const RescheduleReview({
    required this.id,
    required this.status,
    required this.statusLabel,
    required this.requestedDate,
    required this.requestedStartTime,
    required this.requestedEndTime,
    required this.reason,
    required this.submittedAt,
    required this.rejectionReason,
    required this.adminMessage,
  });

  final int id;
  final String status;
  final String statusLabel;
  final String requestedDate;
  final String requestedStartTime;
  final String requestedEndTime;
  final String reason;
  final String submittedAt;
  final String rejectionReason;
  final String adminMessage;

  factory RescheduleReview.fromJson(Map<String, dynamic> json) =>
      RescheduleReview(
        id: jsonInt(json['id']),
        status: jsonString(json['status']),
        statusLabel: jsonString(json['status_label']),
        requestedDate: jsonString(json['requested_date']),
        requestedStartTime: jsonString(json['requested_start_time']),
        requestedEndTime: jsonString(json['requested_end_time']),
        reason: jsonString(json['reason']),
        submittedAt: jsonString(json['submitted_at']),
        rejectionReason: jsonString(json['rejection_reason']),
        adminMessage: jsonString(json['admin_message']),
      );
}

class Reservation {
  const Reservation({
    required this.id,
    required this.reference,
    required this.eventName,
    required this.eventType,
    required this.eventTypeLabel,
    required this.requesterType,
    required this.organization,
    required this.facility,
    required this.facilityId,
    required this.date,
    required this.startTime,
    required this.endTime,
    required this.status,
    required this.statusLabel,
    required this.statusReason,
    required this.requester,
    required this.createdByName,
    required this.expectedParticipants,
    required this.contactPerson,
    required this.contactEmail,
    required this.contactPhone,
    required this.purpose,
    required this.description,
    required this.notes,
    required this.specialRequirements,
    required this.items,
    required this.events,
    required this.fees,
    required this.estimatedTotal,
    required this.resources,
    required this.canCancel,
    required this.cancellationReason,
    required this.canEdit,
    required this.changesRequested,
    required this.checkInWindowOpen,
    required this.checkInOpenTime,
    required this.checkedInAt,
    required this.checkedOutAt,
    required this.checkinCode,
    required this.rejectionReason,
    required this.rebookedFromId,
    required this.rebookedFromReference,
    required this.createdAt,
    required this.approvalDocumentStatus,
    required this.approvalDocumentStatusLabel,
    required this.approvalPdfAvailable,
    required this.approvalDocxAvailable,
    required this.gsoLetterAvailable,
    required this.casLetterAvailable,
    this.inspection,
    this.payment,
    this.rescheduleRequest,
    this.rescheduledToReference,
  });

  final int id;
  final String reference;
  final String eventName;
  final String eventType;
  final String eventTypeLabel;
  final String requesterType;
  final String organization;
  final String facility;
  final int facilityId;
  final String date;
  final String startTime;
  final String endTime;
  final String status;
  final String statusLabel;
  final String statusReason;
  final String requester;
  final String createdByName;
  final int expectedParticipants;
  final String contactPerson;
  final String contactEmail;
  final String? contactPhone;
  final String purpose;
  final String description;
  final String notes;
  final String specialRequirements;
  final List<ReservationItem> items;
  final List<ReservationEvent> events;
  final List<FeeLine> fees;
  final String estimatedTotal;
  final List<String> resources;
  final bool canCancel;
  final String? cancellationReason;
  final bool canEdit;
  final bool changesRequested;
  final bool checkInWindowOpen;
  final String checkInOpenTime;
  final String? checkedInAt;
  final String? checkedOutAt;
  final String checkinCode;
  final String rejectionReason;
  final int? rebookedFromId;
  final String rebookedFromReference;
  final String createdAt;
  final String approvalDocumentStatus;
  final String approvalDocumentStatusLabel;
  final bool approvalPdfAvailable;
  final bool approvalDocxAvailable;
  final bool gsoLetterAvailable;
  final bool casLetterAvailable;
  final InspectionReport? inspection;
  final PaymentInfo? payment;
  final RescheduleReview? rescheduleRequest;
  final String? rescheduledToReference;

  factory Reservation.fromJson(Map<String, dynamic> json) {
    final inspectionJson = jsonMap(json['inspection']);
    final paymentJson = jsonMap(json['payment']);
    final rescheduleJson = jsonMap(json['reschedule_request']);
    final rescheduledTo = jsonMap(json['rescheduled_to']);
    return Reservation(
      id: jsonInt(json['id']),
      reference: jsonString(json['reservation_id']),
      eventName: jsonString(json['event_name']),
      eventType: jsonString(json['event_type']),
      eventTypeLabel: jsonString(json['event_type_label']),
      requesterType: jsonString(json['requester_type']),
      organization: jsonString(json['organization']),
      facility: jsonString(json['facility']),
      facilityId: jsonInt(json['facility_id']),
      date: jsonString(json['date']),
      startTime: jsonString(json['start_time']),
      endTime: jsonString(json['end_time']),
      status: jsonString(json['status']),
      statusLabel: jsonString(json['status_label']),
      statusReason: jsonString(json['status_reason']),
      requester: jsonString(json['requester']),
      createdByName: jsonString(json['created_by_name']),
      expectedParticipants: jsonInt(json['expected_participants']),
      contactPerson: jsonString(json['contact_person']),
      contactEmail: jsonString(json['contact_email']),
      contactPhone: jsonStringOrNull(json['contact_phone']),
      purpose: jsonString(json['purpose']),
      description: jsonString(json['description']),
      notes: jsonString(json['notes']),
      specialRequirements: jsonString(json['special_requirements']),
      items: jsonList(
        json['items'],
      ).map((item) => ReservationItem.fromJson(jsonMap(item))).toList(),
      events: jsonList(
        json['events'],
      ).map((item) => ReservationEvent.fromJson(jsonMap(item))).toList(),
      fees: jsonList(
        json['fees'],
      ).map((item) => FeeLine.fromJson(jsonMap(item))).toList(),
      estimatedTotal: jsonString(json['estimated_total'], fallback: '0.00'),
      resources: jsonStringList(json['resources']),
      canCancel: jsonBool(json['can_cancel']),
      cancellationReason: jsonStringOrNull(json['cancellation_reason']),
      canEdit: jsonBool(json['can_edit']),
      changesRequested: jsonBool(json['changes_requested']),
      checkInWindowOpen: jsonBool(json['check_in_window_open']),
      checkInOpenTime: jsonString(json['check_in_open_time']),
      checkedInAt: jsonStringOrNull(json['checked_in_at']),
      checkedOutAt: jsonStringOrNull(json['checked_out_at']),
      checkinCode: jsonString(json['checkin_code']),
      rejectionReason: jsonString(json['rejection_reason']),
      rebookedFromId: jsonIntOrNull(json['rebooked_from']),
      rebookedFromReference: jsonString(json['rebooked_from_reference']),
      createdAt: jsonString(json['created_at']),
      approvalDocumentStatus: jsonString(json['approval_document_status']),
      approvalDocumentStatusLabel: jsonString(
        json['approval_document_status_label'],
      ),
      approvalPdfAvailable: jsonBool(json['approval_pdf_available']),
      approvalDocxAvailable: jsonBool(json['approval_docx_available']),
      gsoLetterAvailable: jsonBool(json['gso_routing_letter_available']),
      casLetterAvailable: jsonBool(json['cas_routing_letter_available']),
      inspection: inspectionJson.isEmpty
          ? null
          : InspectionReport.fromJson(inspectionJson),
      payment: paymentJson.isEmpty ? null : PaymentInfo.fromJson(paymentJson),
      rescheduleRequest: rescheduleJson.isEmpty
          ? null
          : RescheduleReview.fromJson(rescheduleJson),
      rescheduledToReference: jsonStringOrNull(rescheduledTo['reservation_id']),
    );
  }

  /// Compact snapshot for offline display. It intentionally contains only
  /// presentation fields; actions are never derived from cached data.
  Map<String, dynamic> toCacheMap() => {
    'id': id,
    'reservation_id': reference,
    'event_name': eventName,
    'event_type': eventType,
    'event_type_label': eventTypeLabel,
    'requester_type': requesterType,
    'organization': organization,
    'facility': facility,
    'facility_id': facilityId,
    'date': date,
    'start_time': startTime,
    'end_time': endTime,
    'status': status,
    'status_label': statusLabel,
    'status_reason': statusReason,
    'requester': requester,
    'expected_participants': expectedParticipants,
    'contact_person': contactPerson,
    'contact_email': contactEmail,
    'contact_phone': contactPhone,
    'purpose': purpose,
    'description': description,
    'notes': notes,
    'special_requirements': specialRequirements,
    'resources': resources,
    'estimated_total': estimatedTotal,
    'can_cancel': canCancel,
    'can_edit': canEdit,
    'changes_requested': changesRequested,
    'check_in_window_open': checkInWindowOpen,
    'check_in_open_time': checkInOpenTime,
    'checked_in_at': checkedInAt,
    'checked_out_at': checkedOutAt,
    'checkin_code': checkinCode,
    'rejection_reason': rejectionReason,
    'rebooked_from': rebookedFromId,
    'rebooked_from_reference': rebookedFromReference,
    'created_at': createdAt,
    'approval_document_status': approvalDocumentStatus,
    'approval_document_status_label': approvalDocumentStatusLabel,
    'approval_pdf_available': approvalPdfAvailable,
    'approval_docx_available': approvalDocxAvailable,
    'gso_routing_letter_available': gsoLetterAvailable,
    'cas_routing_letter_available': casLetterAvailable,
  };

  bool get isGuest => contactPerson.isNotEmpty && requester.isEmpty;
  bool get isTerminal => const {
    'COMPLETED',
    'REJECTED',
    'CANCELLED',
    'EXPIRED',
  }.contains(status);
}

class ReservationPage {
  const ReservationPage({required this.count, required this.results});

  final int count;
  final List<Reservation> results;

  factory ReservationPage.fromJson(Map<String, dynamic> json) =>
      ReservationPage(
        count: jsonInt(json['count']),
        results: jsonList(
          json['results'],
        ).map((item) => Reservation.fromJson(jsonMap(item))).toList(),
      );

  Map<String, dynamic> toCacheJson() => {
    'count': count,
    'results': results.map((item) => item.toCacheMap()).toList(),
  };
}
