import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/network/api_client.dart';
import '../../../shared/models/admin.dart';
import '../../../shared/models/dashboard.dart';
import '../../../shared/models/equipment.dart';
import '../../../shared/models/facility.dart';
import '../../../shared/models/json.dart';
import '../../../shared/models/organization.dart';

class CatalogRepository {
  CatalogRepository(this.client);

  final ApiClient client;

  Future<List<Facility>> facilities({bool includeInactive = false}) =>
      client.get<List<Facility>>(
        '/facilities/',
        query: {if (includeInactive) 'include_inactive': 'true'},
        parse: (data) => jsonList(
          data,
        ).map((item) => Facility.fromJson(jsonMap(item))).toList(),
      );

  Future<Facility> facility(int id) => client.get<Facility>(
    '/facilities/$id/',
    parse: (data) => Facility.fromJson(jsonMap(data)),
  );

  Future<Facility> saveFacility(
    Map<String, dynamic> payload, {
    int? id,
    File? image,
  }) async {
    if (image == null) {
      return id == null
          ? client.post<Facility>(
              '/facilities/',
              data: payload,
              parse: (data) => Facility.fromJson(jsonMap(data)),
            )
          : client.patch<Facility>(
              '/facilities/$id/',
              data: payload,
              parse: (data) => Facility.fromJson(jsonMap(data)),
            );
    }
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
        'image',
        await MultipartFile.fromFile(
          image.path,
          filename: p.basename(image.path),
        ),
      ),
    );
    return id == null
        ? client.multipart<Facility>(
            '/facilities/',
            form,
            parse: (data) => Facility.fromJson(jsonMap(data)),
          )
        : client.multipart<Facility>(
            '/facilities/$id/',
            form,
            method: 'PATCH',
            parse: (data) => Facility.fromJson(jsonMap(data)),
          );
  }

  Future<Map<String, dynamic>> deleteFacility(int id) =>
      client.delete<Map<String, dynamic>>(
        '/facilities/$id/',
        parse: (data) => jsonMap(data),
      );

  Future<List<Equipment>> equipment({
    String? search,
    bool includeInactive = false,
  }) => client.get<List<Equipment>>(
    '/equipment/',
    query: {
      if (search != null && search.isNotEmpty) 'search': search,
      if (includeInactive) 'include_inactive': 'true',
    },
    parse: (data) => jsonList(
      data,
    ).map((item) => Equipment.fromJson(jsonMap(item))).toList(),
  );

  Future<Equipment> equipmentItem(int id) => client.get<Equipment>(
    '/equipment/$id/',
    parse: (data) => Equipment.fromJson(jsonMap(data)),
  );

  Future<List<EquipmentCategory>> equipmentCategories() =>
      client.get<List<EquipmentCategory>>(
        '/equipment-categories/',
        parse: (data) => jsonList(
          data,
        ).map((item) => EquipmentCategory.fromJson(jsonMap(item))).toList(),
      );

  Future<Equipment> saveEquipment(
    Map<String, dynamic> payload, {
    int? id,
    File? image,
  }) async {
    if (image == null) {
      return id == null
          ? client.post<Equipment>(
              '/equipment/',
              data: payload,
              parse: (data) => Equipment.fromJson(jsonMap(data)),
            )
          : client.patch<Equipment>(
              '/equipment/$id/',
              data: payload,
              parse: (data) => Equipment.fromJson(jsonMap(data)),
            );
    }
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
        'image',
        await MultipartFile.fromFile(
          image.path,
          filename: p.basename(image.path),
        ),
      ),
    );
    return id == null
        ? client.multipart<Equipment>(
            '/equipment/',
            form,
            parse: (data) => Equipment.fromJson(jsonMap(data)),
          )
        : client.multipart<Equipment>(
            '/equipment/$id/',
            form,
            method: 'PATCH',
            parse: (data) => Equipment.fromJson(jsonMap(data)),
          );
  }

  Future<Map<String, dynamic>> deleteEquipment(int id) =>
      client.delete<Map<String, dynamic>>(
        '/equipment/$id/',
        parse: (data) => jsonMap(data),
      );

  Future<List<MaintenanceRecord>> maintenanceFor(int equipmentId) =>
      client.get<List<MaintenanceRecord>>(
        '/equipment/$equipmentId/maintenance/',
        parse: (data) => jsonList(
          data,
        ).map((item) => MaintenanceRecord.fromJson(jsonMap(item))).toList(),
      );

  Future<MaintenanceRecord> setMaintenance(
    int equipmentId, {
    required int quantity,
    String reason = '',
  }) => client.post<MaintenanceRecord>(
    '/equipment/$equipmentId/maintenance/',
    data: {'quantity': quantity, 'reason': reason},
    parse: (data) => MaintenanceRecord.fromJson(jsonMap(data)),
  );

  Future<MaintenanceRecord> resolveMaintenance(int id) =>
      client.post<MaintenanceRecord>(
        '/maintenance/$id/resolve/',
        parse: (data) => MaintenanceRecord.fromJson(jsonMap(data)),
      );

  Future<MaintenanceRecord> reportIssue(
    int equipmentId, {
    required String issueType,
    required String description,
    required int quantity,
    File? photo,
  }) async {
    final form = FormData();
    form.fields.add(MapEntry('issue_type', issueType));
    form.fields.add(MapEntry('description', description));
    form.fields.add(MapEntry('quantity', '$quantity'));
    if (photo != null) {
      form.files.add(
        MapEntry(
          'photo',
          await MultipartFile.fromFile(
            photo.path,
            filename: p.basename(photo.path),
          ),
        ),
      );
    }
    return client.multipart<MaintenanceRecord>(
      '/equipment/$equipmentId/report_issue/',
      form,
      parse: (data) => MaintenanceRecord.fromJson(jsonMap(data)),
    );
  }

  Future<List<FacilityResource>> resourceAssignments({int? facilityId}) =>
      client.get<List<FacilityResource>>(
        '/facility-resources/',
        query: {if (facilityId != null) 'facility': facilityId},
        parse: (data) => jsonList(
          data,
        ).map((item) => FacilityResource.fromJson(jsonMap(item))).toList(),
      );

  Future<FacilityResource> updateResourceAssignment(
    int id,
    Map<String, dynamic> payload,
  ) => client.patch<FacilityResource>(
    '/facility-resources/$id/',
    data: payload,
    parse: (data) => FacilityResource.fromJson(jsonMap(data)),
  );

  Future<FacilityResource> createResourceAssignment(
    Map<String, dynamic> payload,
  ) => client.post<FacilityResource>(
    '/facility-resources/',
    data: payload,
    parse: (data) => FacilityResource.fromJson(jsonMap(data)),
  );

  Future<void> deleteResourceAssignment(int id) =>
      client.delete<void>('/facility-resources/$id/');

  Future<Paged<Organization>> organizations({
    String? status,
    String? type,
    String? search,
    String? isActive,
    int page = 1,
  }) => client.get<Paged<Organization>>(
    '/auth/organizations/',
    query: {
      if (status != null && status.isNotEmpty) 'status': status,
      if (type != null && type.isNotEmpty) 'type': type,
      if (search != null && search.isNotEmpty) 'search': search,
      if (isActive != null && isActive.isNotEmpty) 'is_active': isActive,
      'page': page,
    },
    parse: (data) {
      final map = jsonMap(data);
      if (map['results'] == null) {
        return Paged<Organization>(
          count: jsonList(data).length,
          results: jsonList(
            data,
          ).map((item) => Organization.fromJson(jsonMap(item))).toList(),
        );
      }
      return Paged<Organization>.fromJson(map, Organization.fromJson);
    },
  );

  Future<Organization> organization(int id) => client.get<Organization>(
    '/auth/organizations/$id/',
    parse: (data) => Organization.fromJson(jsonMap(data)),
  );

  Future<Organization> verifyOrganization(
    int id,
    String action, {
    String notes = '',
  }) => client.post<Organization>(
    '/auth/organizations/$id/verify/',
    data: {'action': action, 'notes': notes},
    parse: (data) => Organization.fromJson(jsonMap(data)),
  );

  Future<Organization> updateOrganization(
    int id,
    Map<String, dynamic> payload,
  ) => client.patch<Organization>(
    '/auth/organizations/$id/edit/',
    data: payload,
    parse: (data) => Organization.fromJson(jsonMap(data)),
  );

  Future<int> duplicateGroups() => client.get<int>(
    '/auth/organizations/duplicates/',
    parse: (data) => jsonInt(jsonMap(data)['count']),
  );

  Future<List<Map<String, dynamic>>> calendar({
    required String start,
    required String end,
    int? facilityId,
    String? status,
    int? equipmentId,
  }) => client.get<List<Map<String, dynamic>>>(
    '/calendar/events/',
    query: {
      'start': start,
      'end': end,
      if (facilityId != null) 'facility': facilityId,
      if (status != null && status.isNotEmpty) 'status': status,
      if (equipmentId != null) 'equipment': equipmentId,
    },
    parse: (data) => jsonList(data).map(jsonMap).toList(),
  );

  Future<DashboardSummary> summary() => client.get<DashboardSummary>(
    '/analytics/summary/',
    parse: (data) => DashboardSummary.fromJson(jsonMap(data)),
  );

  Future<List<TrendPoint>> trends({int months = 6}) =>
      client.get<List<TrendPoint>>(
        '/analytics/trends/',
        query: {'months': months},
        parse: (data) => jsonList(
          data,
        ).map((item) => TrendPoint.fromJson(jsonMap(item))).toList(),
      );

  Future<Utilization> utilization({int days = 30}) => client.get<Utilization>(
    '/analytics/utilization/',
    query: {'days': days},
    parse: (data) => Utilization.fromJson(jsonMap(data)),
  );

  Future<Insights> insights() => client.get<Insights>(
    '/analytics/insights/',
    parse: (data) => Insights.fromJson(jsonMap(data)),
  );

  Future<List<ReportDefinition>> reports() =>
      client.get<List<ReportDefinition>>(
        '/reports/',
        parse: (data) => jsonList(
          data,
        ).map((item) => ReportDefinition.fromJson(jsonMap(item))).toList(),
      );

  Future<ReportDetail> report(String slug, {String? from, String? to}) =>
      client.get<ReportDetail>(
        '/reports/$slug/',
        query: {
          if (from != null && from.isNotEmpty) 'from': from,
          if (to != null && to.isNotEmpty) 'to': to,
        },
        parse: (data) => ReportDetail.fromJson(jsonMap(data)),
      );

  Future<File> exportReport(
    String slug,
    String format, {
    String? from,
    String? to,
  }) async {
    final dir = await getTemporaryDirectory();
    final target = File(p.join(dir.path, '${slug}_report.$format'));
    return client.downloadToFile(
      '/reports/$slug/export/$format/',
      target,
      query: {
        if (from != null && from.isNotEmpty) 'from': from,
        if (to != null && to.isNotEmpty) 'to': to,
      },
    );
  }
}
