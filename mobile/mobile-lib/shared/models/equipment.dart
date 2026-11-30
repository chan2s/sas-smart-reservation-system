import 'facility.dart';
import 'json.dart';

class Equipment {
  const Equipment({
    required this.id,
    required this.name,
    required this.category,
    required this.description,
    required this.totalQuantity,
    required this.unit,
    required this.condition,
    required this.conditionLabel,
    required this.status,
    required this.statusLabel,
    required this.isActive,
    required this.availability,
    required this.storageLocation,
    required this.assetCode,
    required this.price,
    required this.unitPrice,
    required this.wholeDayPrice,
    required this.notes,
    this.image,
    this.openMaintenance = 0,
    this.hasHistory = false,
  });

  final int id;
  final String name;
  final EquipmentCategory category;
  final String description;
  final int totalQuantity;
  final String unit;
  final String condition;
  final String conditionLabel;
  final String status;
  final String statusLabel;
  final bool isActive;
  final EquipmentAvailability availability;
  final String storageLocation;
  final String assetCode;
  final String price;
  final String unitPrice;
  final String wholeDayPrice;
  final String notes;
  final String? image;
  final int openMaintenance;
  final bool hasHistory;

  factory Equipment.fromJson(Map<String, dynamic> json) {
    final category = jsonMap(json['category']);
    final images = jsonList(json['images']);
    String? image = jsonStringOrNull(json['image']);
    if (image == null && images.isNotEmpty) {
      image = jsonStringOrNull(jsonMap(images.first)['url']);
    }
    return Equipment(
      id: jsonInt(json['id']),
      name: jsonString(json['name']),
      category: category.isEmpty
          ? EquipmentCategory.other
          : EquipmentCategory.fromJson(category),
      description: jsonString(json['description']),
      totalQuantity: jsonInt(json['total_quantity']),
      unit: jsonString(json['unit'], fallback: 'unit'),
      condition: jsonString(json['condition']),
      conditionLabel: jsonString(json['condition_label']),
      status: jsonString(json['status']),
      statusLabel: jsonString(json['status_label']),
      isActive: jsonBool(json['is_active'], fallback: true),
      availability: jsonMap(json['availability']).isEmpty
          ? EquipmentAvailability.empty
          : EquipmentAvailability.fromJson(jsonMap(json['availability'])),
      storageLocation: jsonString(json['storage_location']),
      assetCode: jsonString(json['asset_code']),
      price: jsonString(json['price'], fallback: '0.00'),
      unitPrice: jsonString(json['unit_price'], fallback: '0.00'),
      wholeDayPrice: jsonString(json['whole_day_price'], fallback: '0.00'),
      notes: jsonString(json['notes']),
      image: image,
      openMaintenance: jsonInt(json['open_maintenance']),
      hasHistory: jsonBool(json['has_history']),
    );
  }
}

class MaintenanceRecord {
  const MaintenanceRecord({
    required this.id,
    required this.equipmentId,
    required this.equipmentName,
    required this.quantity,
    required this.issueType,
    required this.issueTypeLabel,
    required this.description,
    required this.status,
    required this.statusLabel,
    required this.reportedByName,
    required this.createdAt,
    this.resolvedAt,
  });

  final int id;
  final int equipmentId;
  final String equipmentName;
  final int quantity;
  final String issueType;
  final String issueTypeLabel;
  final String description;
  final String status;
  final String statusLabel;
  final String reportedByName;
  final String createdAt;
  final String? resolvedAt;

  factory MaintenanceRecord.fromJson(Map<String, dynamic> json) =>
      MaintenanceRecord(
        id: jsonInt(json['id']),
        equipmentId: jsonInt(json['equipment']),
        equipmentName: jsonString(json['equipment_name']),
        quantity: jsonInt(json['quantity']),
        issueType: jsonString(json['issue_type']),
        issueTypeLabel: jsonString(json['issue_type_label']),
        description: jsonString(json['description']),
        status: jsonString(json['status']),
        statusLabel: jsonString(json['status_label']),
        reportedByName: jsonString(json['reported_by_name']),
        createdAt: jsonString(json['created_at']),
        resolvedAt: jsonStringOrNull(json['resolved_at']),
      );
}
