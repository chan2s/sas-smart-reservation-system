import 'dart:io';

import '../../../core/time/app_time.dart';
import '../../../shared/models/facility.dart';
import '../../../shared/models/reservation.dart';

class DraftItem {
  DraftItem({
    required this.equipmentId,
    required this.name,
    required this.unit,
    required this.quantity,
    this.operator = false,
  });

  final int equipmentId;
  final String name;
  final String unit;
  int quantity;
  bool operator;

  Map<String, dynamic> toApiItem() => {
    'equipment_id': equipmentId,
    'quantity': quantity,
    'operator': operator,
  };
}

/// In-memory wizard state. Never persisted with OTPs or tokens.
class ReservationDraft {
  ReservationDraft({required this.publicFlow, required this.staffFlow});

  final bool publicFlow;
  final bool staffFlow;

  String requesterType = 'CAMPUS';
  int? organizationId;
  String organizationName = '';
  String organizationType = '';
  int? requesterId;
  String requesterLabel = '';

  Facility? facility;
  DateTime? date;
  String startTime = '';
  String endTime = '';

  String eventName = '';
  String eventType = '';
  String purpose = '';
  String description = '';
  String notes = '';
  String specialRequirements = '';
  String contactPerson = '';
  String contactEmail = '';
  String contactPhone = '';
  int expectedParticipants = 0;

  final Map<int, DraftItem> items = {};
  File? approvalLetter;
  String? bookerSession;
  int? rebookedFromId;
  String? clientRequestId;

  bool get isExternal => requesterType == 'EXTERNAL';

  String get dateValue => date == null ? '' : AppTime.apiDate(date!);

  List<Map<String, dynamic>> get apiItems => items.values
      .where((item) => item.quantity > 0)
      .map((item) => item.toApiItem())
      .toList();

  Map<String, dynamic> toCreatePayload({bool offlineQueued = false}) {
    final payload = <String, dynamic>{
      'facility_id': facility?.id,
      'date': dateValue,
      'start_time': startTime,
      'end_time': endTime,
      'event_name': eventName.trim(),
      'event_type': eventType,
      'purpose': purpose.trim(),
      'description': description.trim(),
      'expected_participants': expectedParticipants,
      'contact_person': contactPerson.trim(),
      'contact_email': contactEmail.trim(),
      'contact_phone': contactPhone.trim(),
      'special_requirements': specialRequirements.trim(),
      'notes': notes.trim(),
      'items': apiItems,
      'requester_type': requesterType,
      'organization': organizationName.trim(),
    };
    if (organizationId != null) payload['organization_id'] = organizationId;
    if (isExternal && organizationType.isNotEmpty) {
      payload['organization_type'] = organizationType;
    }
    if (requesterId != null) payload['requester_id'] = requesterId;
    if (rebookedFromId != null) payload['rebooked_from_id'] = rebookedFromId;
    if (clientRequestId != null) payload['client_request_id'] = clientRequestId;
    if (bookerSession != null) payload['booker_session'] = bookerSession;
    if (offlineQueued) payload['offline_queued'] = true;
    return payload;
  }

  /// Narrow payload accepted by both OTP edit and staff resubmit endpoints.
  Map<String, dynamic> toResubmitPayload() => {
    'facility_id': facility?.id,
    'date': dateValue,
    'start_time': startTime,
    'end_time': endTime,
    'event_name': eventName.trim(),
    'event_type': eventType,
    'purpose': purpose.trim(),
    'expected_participants': expectedParticipants,
    'notes': notes.trim(),
    'contact_person': contactPerson.trim(),
    'contact_phone': contactPhone.trim(),
    'items': apiItems,
  };

  Map<String, dynamic> toAvailabilityPayload() => {
    'facility_id': facility?.id,
    'date': dateValue,
    'start_time': startTime,
    'end_time': endTime,
    'items': apiItems,
    if (!publicFlow) 'requester_type': requesterType,
  };

  Map<String, dynamic> toRecommendationPayload() => {
    'facility_id': facility?.id,
    'event_type': eventType,
    'event_name': eventName.trim(),
    'expected_participants': expectedParticipants,
    'purpose': purpose.trim(),
    'special_requirements': specialRequirements.trim(),
    'date': dateValue,
    'start_time': startTime,
    'end_time': endTime,
    if (!publicFlow) 'requester_type': requesterType,
  };

  static ReservationDraft fromReservation(
    Reservation reservation, {
    required bool publicFlow,
    required bool staffFlow,
  }) {
    final draft = ReservationDraft(publicFlow: publicFlow, staffFlow: staffFlow)
      ..requesterType = reservation.requesterType
      ..organizationName = reservation.organization
      ..eventName = reservation.eventName
      ..eventType = reservation.eventType
      ..purpose = reservation.purpose
      ..description = reservation.description
      ..notes = reservation.notes
      ..contactPerson = reservation.contactPerson
      ..contactEmail = reservation.contactEmail
      ..contactPhone = reservation.contactPhone ?? ''
      ..expectedParticipants = reservation.expectedParticipants
      ..startTime = reservation.startTime
      ..endTime = reservation.endTime
      ..date = AppTime.parseDate(reservation.date);
    for (final item in reservation.items) {
      draft.items[item.equipmentId] = DraftItem(
        equipmentId: item.equipmentId,
        name: item.equipmentName,
        unit: 'unit',
        quantity: item.quantity,
        operator: item.operatorRequested ?? true,
      );
    }
    return draft;
  }

  void copyScheduleFrom(Reservation reservation) {
    date = AppTime.parseDate(reservation.date);
    startTime = reservation.startTime;
    endTime = reservation.endTime;
  }
}
