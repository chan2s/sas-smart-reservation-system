import 'json.dart';

class DashboardReservationRow {
  const DashboardReservationRow({
    required this.id,
    required this.reference,
    required this.eventName,
    required this.facility,
    required this.date,
    required this.startTime,
    required this.endTime,
    required this.status,
    required this.statusLabel,
    required this.requester,
  });

  final int id;
  final String reference;
  final String eventName;
  final String facility;
  final String date;
  final String startTime;
  final String endTime;
  final String status;
  final String statusLabel;
  final String requester;

  factory DashboardReservationRow.fromJson(Map<String, dynamic> json) =>
      DashboardReservationRow(
        id: jsonInt(json['id']),
        reference: jsonString(json['reservation_id']),
        eventName: jsonString(json['event_name']),
        facility: jsonString(json['facility']),
        date: jsonString(json['date']),
        startTime: jsonString(json['start_time']),
        endTime: jsonString(json['end_time']),
        status: jsonString(json['status']),
        statusLabel: jsonString(json['status_label']),
        requester: jsonString(json['requester']),
      );
}

class EquipmentAttentionRow {
  const EquipmentAttentionRow({
    required this.id,
    required this.name,
    required this.category,
    required this.available,
    required this.totalQuantity,
    required this.conditionLabel,
  });

  final int id;
  final String name;
  final String category;
  final int available;
  final int totalQuantity;
  final String conditionLabel;

  factory EquipmentAttentionRow.fromJson(Map<String, dynamic> json) =>
      EquipmentAttentionRow(
        id: jsonInt(json['id']),
        name: jsonString(json['name']),
        category: jsonString(json['category']),
        available: jsonInt(json['available']),
        totalQuantity: jsonInt(json['total_quantity']),
        conditionLabel: jsonString(json['condition_label']),
      );
}

class DashboardSummary {
  const DashboardSummary({
    required this.totalReservations,
    required this.pendingRequests,
    required this.activeToday,
    required this.facilities,
    required this.equipmentTypes,
    required this.todayDate,
    required this.today,
    required this.upcoming,
    required this.pending,
    required this.recent,
    required this.equipmentAttention,
    required this.cancellationRate,
    required this.noShowRate,
    required this.campusReservations,
    required this.externalReservations,
  });

  final int totalReservations;
  final int pendingRequests;
  final int activeToday;
  final int facilities;
  final int equipmentTypes;
  final String todayDate;
  final List<DashboardReservationRow> today;
  final List<DashboardReservationRow> upcoming;
  final List<DashboardReservationRow> pending;
  final List<DashboardReservationRow> recent;
  final List<EquipmentAttentionRow> equipmentAttention;
  final double cancellationRate;
  final double noShowRate;
  final int campusReservations;
  final int externalReservations;

  factory DashboardSummary.fromJson(Map<String, dynamic> json) {
    List<DashboardReservationRow> rows(String key) => jsonList(
      json[key],
    ).map((item) => DashboardReservationRow.fromJson(jsonMap(item))).toList();
    return DashboardSummary(
      totalReservations: jsonInt(json['total_reservations']),
      pendingRequests: jsonInt(json['pending_requests']),
      activeToday: jsonInt(json['active_today']),
      facilities: jsonInt(json['facilities']),
      equipmentTypes: jsonInt(json['equipment_types']),
      todayDate: jsonString(json['today_date']),
      today: rows('today'),
      upcoming: rows('upcoming'),
      pending: rows('pending'),
      recent: rows('recent'),
      equipmentAttention: jsonList(
        json['equipment_attention'],
      ).map((item) => EquipmentAttentionRow.fromJson(jsonMap(item))).toList(),
      cancellationRate: jsonDouble(json['cancellation_rate']),
      noShowRate: jsonDouble(json['no_show_rate']),
      campusReservations: jsonInt(json['campus_reservations']),
      externalReservations: jsonInt(json['external_reservations']),
    );
  }
}

class TrendPoint {
  const TrendPoint({required this.label, required this.total});

  final String label;
  final int total;

  factory TrendPoint.fromJson(Map<String, dynamic> json) => TrendPoint(
    label: jsonString(json['label'], fallback: jsonString(json['month'])),
    total: jsonInt(json['total']),
  );
}

class UtilizationRow {
  const UtilizationRow({
    required this.name,
    required this.utilization,
    this.capacityHours = 0,
    this.bookedHours = 0,
  });

  final String name;
  final double utilization;
  final double capacityHours;
  final double bookedHours;

  factory UtilizationRow.fromJson(Map<String, dynamic> json) => UtilizationRow(
    name: jsonString(json['name']),
    utilization: jsonDouble(json['utilization']),
    capacityHours: jsonDouble(json['capacity_hours']),
    bookedHours: jsonDouble(json['booked_hours']),
  );
}

class Utilization {
  const Utilization({
    required this.facilityOverall,
    required this.equipmentOverall,
    required this.facilities,
    required this.equipment,
  });

  final double facilityOverall;
  final double equipmentOverall;
  final List<UtilizationRow> facilities;
  final List<UtilizationRow> equipment;

  factory Utilization.fromJson(Map<String, dynamic> json) {
    final facility = jsonMap(json['facility']);
    final equipment = jsonMap(json['equipment']);
    return Utilization(
      facilityOverall: jsonDouble(facility['overall']),
      equipmentOverall: jsonDouble(equipment['overall']),
      facilities: jsonList(
        facility['facilities'],
      ).map((item) => UtilizationRow.fromJson(jsonMap(item))).toList(),
      equipment: jsonList(
        equipment['items'],
      ).map((item) => UtilizationRow.fromJson(jsonMap(item))).toList(),
    );
  }
}

class Insights {
  const Insights({
    required this.cancellationRate,
    required this.noShowRate,
    required this.mostRequestedFacilities,
    required this.mostRequestedEquipment,
  });

  final double cancellationRate;
  final double noShowRate;
  final List<({String name, int count})> mostRequestedFacilities;
  final List<({String name, int quantity})> mostRequestedEquipment;

  factory Insights.fromJson(Map<String, dynamic> json) {
    final most = jsonMap(json['most_requested']);
    return Insights(
      cancellationRate: jsonDouble(json['cancellation_rate']),
      noShowRate: jsonDouble(json['no_show_rate']),
      mostRequestedFacilities: jsonList(most['facilities'])
          .map(
            (item) => (
              name: jsonString(jsonMap(item)['facility__name']),
              count: jsonInt(jsonMap(item)['count']),
            ),
          )
          .toList(),
      mostRequestedEquipment: jsonList(most['equipment'])
          .map(
            (item) => (
              name: jsonString(jsonMap(item)['equipment__name']),
              quantity: jsonInt(jsonMap(item)['quantity']),
            ),
          )
          .toList(),
    );
  }
}

class ReportDefinition {
  const ReportDefinition({
    required this.slug,
    required this.title,
    required this.description,
  });

  final String slug;
  final String title;
  final String description;

  factory ReportDefinition.fromJson(Map<String, dynamic> json) =>
      ReportDefinition(
        slug: jsonString(json['slug']),
        title: jsonString(json['title']),
        description: jsonString(json['description']),
      );
}

class ReportDetail {
  const ReportDetail({
    required this.title,
    required this.description,
    required this.headers,
    required this.rows,
    required this.count,
  });

  final String title;
  final String description;
  final List<String> headers;
  final List<List<String>> rows;
  final int count;

  factory ReportDetail.fromJson(Map<String, dynamic> json) {
    final preview = jsonMap(json['preview']);
    return ReportDetail(
      title: jsonString(json['title']),
      description: jsonString(json['description']),
      headers: jsonStringList(preview['headers']),
      rows: jsonList(preview['rows'])
          .map((row) => jsonList(row).map((cell) => cell.toString()).toList())
          .toList(),
      count: jsonInt(preview['count']),
    );
  }
}

class CampusUserOption {
  const CampusUserOption({
    required this.id,
    required this.displayName,
    required this.username,
    required this.email,
    required this.organization,
  });

  final int id;
  final String displayName;
  final String username;
  final String email;
  final String organization;

  factory CampusUserOption.fromJson(Map<String, dynamic> json) =>
      CampusUserOption(
        id: jsonInt(json['id']),
        displayName: jsonString(json['display_name']),
        username: jsonString(json['username']),
        email: jsonString(json['email']),
        organization: jsonString(json['organization']),
      );
}
