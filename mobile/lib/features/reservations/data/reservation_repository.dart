import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/network/api_client.dart';
import '../../../shared/models/availability.dart';
import '../../../shared/models/dashboard.dart';
import '../../../shared/models/facility.dart';
import '../../../shared/models/json.dart';
import '../../../shared/models/reservation.dart';

class ReservationRepository {
  ReservationRepository(this.client);

  final ApiClient client;

  Future<ReservationPage> list({
    String? status,
    String? requesterType,
    String? organization,
    String? date,
    String? from,
    String? to,
    int? facility,
    String? search,
    int page = 1,
    String? ordering,
  }) => client.get<ReservationPage>(
    '/reservations/',
    query: {
      'page': page,
      if (status != null && status.isNotEmpty) 'status': status,
      if (requesterType != null && requesterType.isNotEmpty)
        'requester_type': requesterType,
      if (organization != null && organization.isNotEmpty)
        'organization': organization,
      if (date != null && date.isNotEmpty) 'date': date,
      if (from != null && from.isNotEmpty) 'from': from,
      if (to != null && to.isNotEmpty) 'to': to,
      if (facility != null) 'facility': facility,
      if (search != null && search.isNotEmpty) 'search': search,
      if (ordering != null && ordering.isNotEmpty) 'ordering': ordering,
    },
    parse: (data) => ReservationPage.fromJson(jsonMap(data)),
  );

  Future<Map<String, int>> counts() => client.get<Map<String, int>>(
    '/reservations/counts/',
    parse: (data) {
      final map = jsonMap(data);
      final source = map['counts'] is Map ? jsonMap(map['counts']) : map;
      return source.map((key, value) => MapEntry(key, jsonInt(value)));
    },
  );

  Future<Reservation> detail(int id) => client.get<Reservation>(
    '/reservations/$id/',
    parse: (data) => Reservation.fromJson(jsonMap(data)),
  );

  Future<Reservation> createReservation(
    Map<String, dynamic> payload, {
    File? approvalLetter,
  }) async {
    if (approvalLetter == null) {
      return client.post<Reservation>(
        '/reservations/',
        data: payload,
        parse: (data) => Reservation.fromJson(jsonMap(data)),
      );
    }
    final form = await _formFromPayload(payload, approvalLetter);
    return client.multipart<Reservation>(
      '/reservations/',
      form,
      parse: (data) => Reservation.fromJson(jsonMap(data)),
    );
  }

  Future<Reservation> resubmit(int id, Map<String, dynamic> payload) =>
      client.post<Reservation>(
        '/reservations/$id/resubmit/',
        data: payload,
        parse: (data) => Reservation.fromJson(jsonMap(data)),
      );

  Future<Map<String, dynamic>> requestEditOTP(
    int id,
    Map<String, dynamic> payload,
  ) => client.post<Map<String, dynamic>>(
    '/reservations/$id/request-edit-otp/',
    data: payload,
    parse: jsonMap,
  );

  Future<Map<String, dynamic>> resendEditOTP(int id, String session) =>
      client.post<Map<String, dynamic>>(
        '/reservations/$id/resend-edit-otp/',
        data: {'verification_session': session},
        parse: jsonMap,
      );

  Future<Reservation> verifyEditOTP(int id, String session, String otp) =>
      client.post<Reservation>(
        '/reservations/$id/verify-edit-otp/',
        data: {'verification_session': session, 'otp': otp},
        parse: (data) => Reservation.fromJson(jsonMap(data)),
      );

  Future<Reservation> action(
    int id,
    String action, [
    Map<String, dynamic> body = const {},
  ]) => client.post<Reservation>(
    '/reservations/$id/$action/',
    data: body,
    parse: (data) => Reservation.fromJson(jsonMap(data)),
  );

  Future<Reservation> checkIn(int id, {bool override = false}) =>
      action(id, 'check_in', {if (override) 'override': true});

  Future<Reservation> checkOut(
    int id, {
    required String facilityCondition,
    required bool equipmentReturned,
    required String missingItems,
    required String notes,
    File? photo,
  }) async {
    if (photo == null) {
      return action(id, 'check_out', {
        'facility_condition': facilityCondition,
        'equipment_returned': equipmentReturned,
        'missing_items': missingItems,
        'notes': notes,
      });
    }
    final form = FormData();
    form.fields.add(MapEntry('facility_condition', facilityCondition));
    form.fields.add(MapEntry('equipment_returned', '$equipmentReturned'));
    form.fields.add(MapEntry('missing_items', missingItems));
    form.fields.add(MapEntry('notes', notes));
    form.files.add(
      MapEntry(
        'photo',
        await MultipartFile.fromFile(
          photo.path,
          filename: p.basename(photo.path),
        ),
      ),
    );
    return client.multipart<Reservation>(
      '/reservations/$id/check_out/',
      form,
      parse: (data) => Reservation.fromJson(jsonMap(data)),
    );
  }

  Future<Map<String, dynamic>> paymentInfo(int id) => client
      .get<Map<String, dynamic>>('/reservations/$id/payments/', parse: jsonMap);

  Future<Map<String, dynamic>> recordPayment(
    int id, {
    required String paymentType,
    required String amountPaid,
  }) => client.post<Map<String, dynamic>>(
    '/reservations/$id/payments/',
    data: {'payment_type': paymentType, 'amount_paid': amountPaid},
    parse: jsonMap,
  );

  Future<Reservation> uploadApprovalLetter(int id, File file) async {
    final form = FormData();
    form.files.add(
      MapEntry(
        'approval_letter_image',
        await MultipartFile.fromFile(
          file.path,
          filename: p.basename(file.path),
        ),
      ),
    );
    return client.multipart<Reservation>(
      '/reservations/$id/approval-letter-image/',
      form,
      parse: (data) => Reservation.fromJson(jsonMap(data)),
    );
  }

  Future<Reservation> checkinByCode(String code) => client.get<Reservation>(
    '/reservations/checkin/${code.trim()}/',
    parse: (data) => Reservation.fromJson(jsonMap(data)),
  );

  Future<List<CampusUserOption>> campusUsers(String search) =>
      client.get<List<CampusUserOption>>(
        '/reservations/users/',
        query: {'search': search},
        parse: (data) => jsonList(
          jsonMap(data)['results'],
        ).map((item) => CampusUserOption.fromJson(jsonMap(item))).toList(),
      );

  Future<AvailabilityCheck> checkAvailability(
    Map<String, dynamic> payload, {
    int? excludeId,
  }) => client.post<AvailabilityCheck>(
    '/availability/check/',
    data: {...payload, if (excludeId != null) 'exclude_id': excludeId},
    parse: (data) => AvailabilityCheck.fromJson(jsonMap(data)),
  );

  Future<RecommendationBundle> recommendations(Map<String, dynamic> payload) =>
      client.post<RecommendationBundle>(
        '/availability/resources/',
        data: payload,
        parse: (data) => RecommendationBundle.fromJson(jsonMap(data)),
      );

  Future<List<FacilityResource>> facilityResources(
    int facilityId, {
    String? date,
    String? start,
    String? end,
  }) => client.get<List<FacilityResource>>(
    '/facilities/$facilityId/resources/',
    query: {
      if (date != null) 'date': date,
      if (start != null) 'start': start,
      if (end != null) 'end': end,
    },
    parse: (data) => jsonList(
      jsonMap(data)['resources'],
    ).map((item) => FacilityResource.fromJson(jsonMap(item))).toList(),
  );

  /// Downloads an authenticated PDF/DOCX into temporary storage.
  Future<File> downloadDocument(
    int id,
    String path, {
    required String filename,
  }) async {
    final dir = await getTemporaryDirectory();
    final target = File(p.join(dir.path, '${id}_$filename'));
    return client.downloadToFile(path, target);
  }

  String approvalDocumentPath(int id) => '/reservations/$id/approval-document/';

  String approvalDocxPath(int id) =>
      '/reservations/$id/approval-document-docx/';

  String routingLetterPath(int id, String kind, {bool preview = false}) =>
      '/reservations/$id/routing-letter/?kind=$kind${preview ? '&preview=1' : ''}';

  Future<FormData> _formFromPayload(
    Map<String, dynamic> payload,
    File file,
  ) async {
    final form = FormData();
    payload.forEach((key, value) {
      if (value == null) return;
      form.fields.add(
        MapEntry(
          key,
          value is List || value is Map ? jsonEncode(value) : '$value',
        ),
      );
    });
    form.files.add(
      MapEntry(
        'approval_letter_image',
        await MultipartFile.fromFile(
          file.path,
          filename: p.basename(file.path),
        ),
      ),
    );
    return form;
  }
}
