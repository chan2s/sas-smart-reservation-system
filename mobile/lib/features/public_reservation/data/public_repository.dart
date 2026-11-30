import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import '../../../core/network/api_client.dart';
import '../../../shared/models/availability.dart';
import '../../../shared/models/facility.dart';
import '../../../shared/models/json.dart';
import '../../../shared/models/organization.dart';

class VerificationSession {
  const VerificationSession({
    required this.session,
    required this.expiresAt,
    required this.resendAvailableAt,
    required this.emailHint,
  });

  final String session;
  final String expiresAt;
  final String resendAvailableAt;
  final String emailHint;

  factory VerificationSession.fromJson(Map<String, dynamic> json) =>
      VerificationSession(
        session: jsonString(json['verification_session']),
        expiresAt: jsonString(json['expires_at']),
        resendAvailableAt: jsonString(json['resend_available_at']),
        emailHint: jsonString(json['email_hint']),
      );
}

class PublicTracking {
  const PublicTracking({
    required this.reference,
    required this.status,
    required this.statusLabel,
    required this.eventName,
    required this.organization,
    required this.facility,
    required this.date,
    required this.startTime,
    required this.endTime,
    required this.createdAt,
    required this.approvalDocumentStatus,
    required this.approvalDocumentStatusLabel,
    required this.canEdit,
    required this.canRequestReschedule,
    this.rescheduleStatus,
    this.rescheduleReason = '',
    this.rescheduleMessage = '',
  });

  final String reference;
  final String status;
  final String statusLabel;
  final String eventName;
  final String organization;
  final String facility;
  final String date;
  final String startTime;
  final String endTime;
  final String createdAt;
  final String approvalDocumentStatus;
  final String approvalDocumentStatusLabel;
  final bool canEdit;
  final bool canRequestReschedule;
  final String? rescheduleStatus;
  final String rescheduleReason;
  final String rescheduleMessage;

  factory PublicTracking.fromJson(Map<String, dynamic> json) {
    final reschedule = jsonMap(json['reschedule']);
    final request = jsonMap(reschedule['request']);
    return PublicTracking(
      reference: jsonString(json['reservation_id']),
      status: jsonString(json['status']),
      statusLabel: jsonString(json['status_label']),
      eventName: jsonString(json['event_name']),
      organization: jsonString(json['organization']),
      facility: jsonString(json['facility']),
      date: jsonString(json['date']),
      startTime: jsonString(json['start_time']),
      endTime: jsonString(json['end_time']),
      createdAt: jsonString(json['created_at']),
      approvalDocumentStatus: jsonString(json['approval_document_status']),
      approvalDocumentStatusLabel: jsonString(
        json['approval_document_status_label'],
      ),
      canEdit: jsonBool(json['can_edit']),
      canRequestReschedule: jsonBool(reschedule['can_request']),
      rescheduleStatus: request.isEmpty ? null : jsonString(request['status']),
      rescheduleReason: jsonString(request['reason']),
      rescheduleMessage: jsonString(
        request['admin_message'],
        fallback: jsonString(request['rejection_reason']),
      ),
    );
  }
}

class PublicSubmission {
  const PublicSubmission({
    required this.id,
    required this.reference,
    required this.status,
    required this.eventName,
    required this.organization,
    required this.facility,
    required this.date,
    required this.startTime,
    required this.endTime,
  });

  final int id;
  final String reference;
  final String status;
  final String eventName;
  final String organization;
  final String facility;
  final String date;
  final String startTime;
  final String endTime;

  factory PublicSubmission.fromJson(Map<String, dynamic> json) =>
      PublicSubmission(
        id: jsonInt(json['id']),
        reference: jsonString(json['reservation_id']),
        status: jsonString(json['status']),
        eventName: jsonString(json['event_name']),
        organization: jsonString(json['organization']),
        facility: jsonString(json['facility']),
        date: jsonString(json['date']),
        startTime: jsonString(json['start_time']),
        endTime: jsonString(json['end_time']),
      );
}

class PublicEditDetails {
  const PublicEditDetails({required this.values});

  final Map<String, dynamic> values;

  factory PublicEditDetails.fromJson(Map<String, dynamic> json) =>
      PublicEditDetails(values: json);
}

class BookerDetails {
  const BookerDetails({required this.session, required this.values});

  final String session;
  final Map<String, dynamic> values;

  factory BookerDetails.fromJson(Map<String, dynamic> json) => BookerDetails(
    session: jsonString(json['booker_session']),
    values: jsonMap(json['details']),
  );
}

class PublicRepository {
  PublicRepository(this.client);

  final ApiClient client;

  Future<List<Facility>> catalog() => client.get<List<Facility>>(
    '/public/reservations/catalog/',
    parse: (data) =>
        jsonList(data).map((item) => Facility.fromJson(jsonMap(item))).toList(),
  );

  Future<List<InternalOrganization>> internalOrganizations() =>
      client.get<List<InternalOrganization>>(
        '/auth/internal-organizations/',
        parse: (data) => jsonList(
          data,
        ).map((item) => InternalOrganization.fromJson(jsonMap(item))).toList(),
      );

  Future<List<PublicOrganization>> searchOrganizations(String search) =>
      client.get<List<PublicOrganization>>(
        '/public/reservations/organizations/',
        query: {if (search.trim().isNotEmpty) 'search': search.trim()},
        parse: (data) => jsonList(
          data,
        ).map((item) => PublicOrganization.fromJson(jsonMap(item))).toList(),
      );

  Future<List<FacilityResource>> facilityResources(
    int facilityId, {
    String? date,
    String? start,
    String? end,
  }) => client.get<List<FacilityResource>>(
    '/public/reservations/facilities/$facilityId/resources/',
    query: {
      if (date != null) 'date': date,
      if (start != null) 'start': start,
      if (end != null) 'end': end,
    },
    parse: (data) {
      final resources = jsonMap(data)['resources'];
      return jsonList(
        resources,
      ).map((item) => FacilityResource.fromJson(jsonMap(item))).toList();
    },
  );

  Future<AvailabilityCheck> checkAvailability(Map<String, dynamic> payload) =>
      client.post<AvailabilityCheck>(
        '/public/reservations/availability/',
        data: payload,
        parse: (data) => AvailabilityCheck.fromJson(jsonMap(data)),
      );

  Future<RecommendationBundle> recommendations(Map<String, dynamic> payload) =>
      client.post<RecommendationBundle>(
        '/public/reservations/recommendations/',
        data: payload,
        parse: (data) => RecommendationBundle.fromJson(jsonMap(data)),
      );

  Future<List<BookedDateEvent>> bookedDates({
    required int facilityId,
    required String start,
    required String end,
  }) => client.get<List<BookedDateEvent>>(
    '/public/reservations/booked-dates/',
    query: {'facility_id': facilityId, 'start': start, 'end': end},
    parse: (data) => jsonList(
      data,
    ).map((item) => BookedDateEvent.fromJson(jsonMap(item))).toList(),
  );

  Future<PublicSubmission> submit(
    Map<String, dynamic> payload, {
    File? approvalLetter,
  }) async {
    if (approvalLetter == null) {
      return client.post<PublicSubmission>(
        '/public/reservations/submit/',
        data: payload,
        parse: (data) => PublicSubmission.fromJson(jsonMap(data)),
      );
    }
    final form = FormData();
    payload.forEach((key, value) {
      if (value == null) return;
      form.fields.add(
        MapEntry(key, value is List ? jsonEncode(value) : value.toString()),
      );
    });
    form.files.add(
      MapEntry(
        'approval_letter_image',
        await MultipartFile.fromFile(
          approvalLetter.path,
          filename: approvalLetter.uri.pathSegments.last,
        ),
      ),
    );
    return client.multipart<PublicSubmission>(
      '/public/reservations/submit/',
      form,
      parse: (data) => PublicSubmission.fromJson(jsonMap(data)),
    );
  }

  Future<PublicTracking> track(String reference) => client.post<PublicTracking>(
    '/public/reservations/track/',
    data: {'reservation_id': reference.trim()},
    parse: (data) => PublicTracking.fromJson(jsonMap(data)),
  );

  Future<PublicEditDetails> editDetails(String reference) =>
      client.post<PublicEditDetails>(
        '/public/reservations/edit-details/',
        data: {'reservation_id': reference.trim()},
        parse: (data) => PublicEditDetails.fromJson(jsonMap(data)),
      );

  Future<VerificationSession> requestEditOTP(
    String reference,
    Map<String, dynamic> payload,
  ) => client.post<VerificationSession>(
    '/public/reservations/request-edit-otp/',
    data: {'reservation_id': reference.trim(), ...payload},
    parse: (data) => VerificationSession.fromJson(jsonMap(data)),
  );

  Future<VerificationSession> resendEditOTP(String reference, String session) =>
      client.post<VerificationSession>(
        '/public/reservations/resend-edit-otp/',
        data: {
          'reservation_id': reference.trim(),
          'verification_session': session,
        },
        parse: (data) => VerificationSession.fromJson(jsonMap(data)),
      );

  Future<PublicTracking> verifyEditOTP(
    String reference,
    String session,
    String otp,
  ) => client.post<PublicTracking>(
    '/public/reservations/verify-edit-otp/',
    data: {
      'reservation_id': reference.trim(),
      'verification_session': session,
      'otp': otp,
    },
    parse: (data) => PublicTracking.fromJson(jsonMap(data)),
  );

  Future<PublicTracking> uploadApprovalLetter(
    String reference,
    File file,
  ) async {
    final form = FormData();
    form.fields.add(MapEntry('reservation_id', reference.trim()));
    form.files.add(
      MapEntry(
        'approval_letter_image',
        await MultipartFile.fromFile(
          file.path,
          filename: file.uri.pathSegments.last,
        ),
      ),
    );
    return client.multipart<PublicTracking>(
      '/public/reservations/approval-letter/',
      form,
      parse: (data) => PublicTracking.fromJson(jsonMap(data)),
    );
  }

  Future<VerificationSession> requestRescheduleOTP(
    String reference,
    Map<String, dynamic> payload,
  ) => client.post<VerificationSession>(
    '/public/reservations/request-reschedule-otp/',
    data: {'reservation_id': reference.trim(), ...payload},
    parse: (data) => VerificationSession.fromJson(jsonMap(data)),
  );

  Future<PublicTracking> verifyRescheduleOTP(
    String reference,
    String session,
    String otp,
  ) => client.post<PublicTracking>(
    '/public/reservations/verify-reschedule-otp/',
    data: {
      'reservation_id': reference.trim(),
      'verification_session': session,
      'otp': otp,
    },
    parse: (data) => PublicTracking.fromJson(jsonMap(data)),
  );

  Future<VerificationSession> bookerLookup(String phone) =>
      client.post<VerificationSession>(
        '/public/reservations/booker-lookup/',
        data: {'phone': phone.trim()},
        parse: (data) => VerificationSession.fromJson(jsonMap(data)),
      );

  Future<VerificationSession> bookerResend(String session) =>
      client.post<VerificationSession>(
        '/public/reservations/booker-resend/',
        data: {'verification_session': session},
        parse: (data) => VerificationSession.fromJson(jsonMap(data)),
      );

  Future<BookerDetails> bookerVerify(String session, String otp) =>
      client.post<BookerDetails>(
        '/public/reservations/booker-verify/',
        data: {'verification_session': session, 'otp': otp},
        parse: (data) => BookerDetails.fromJson(jsonMap(data)),
      );
}
