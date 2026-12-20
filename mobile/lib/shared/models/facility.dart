import 'json.dart';

class OperatingHour {
  const OperatingHour({
    required this.dayOfWeek,
    required this.dayLabel,
    this.openTime,
    this.closeTime,
    this.isClosed = false,
  });

  final int dayOfWeek;
  final String dayLabel;
  final String? openTime;
  final String? closeTime;
  final bool isClosed;

  factory OperatingHour.fromJson(Map<String, dynamic> json) => OperatingHour(
    dayOfWeek: jsonInt(json['day_of_week']),
    dayLabel: jsonString(json['day_label']),
    openTime: jsonStringOrNull(json['open_time']),
    closeTime: jsonStringOrNull(json['close_time']),
    isClosed: jsonBool(json['is_closed']),
  );

  String get summary {
    if (isClosed || openTime == null || closeTime == null) return 'Closed';
    return '${_short(openTime!)} – ${_short(closeTime!)}';
  }

  static String _short(String value) {
    final parts = value.split(':');
    if (parts.length < 2) return value;
    return '${parts[0]}:${parts[1]}';
  }
}

class FacilityImage {
  const FacilityImage({this.id, required this.url, this.isPrimary = false});

  final int? id;
  final String url;
  final bool isPrimary;

  factory FacilityImage.fromJson(Map<String, dynamic> json) => FacilityImage(
    id: jsonIntOrNull(json['id']),
    url: jsonString(json['url']),
    isPrimary: jsonBool(json['is_primary']),
  );
}

class Facility {
  const Facility({
    required this.id,
    required this.name,
    required this.facilityType,
    required this.facilityTypeLabel,
    required this.description,
    required this.capacity,
    required this.location,
    required this.status,
    required this.statusLabel,
    required this.isActive,
    required this.rules,
    required this.operatingHours,
    required this.images,
    required this.builtIns,
    required this.builtInAmenities,
    required this.seatingTypeLabel,
    required this.availabilityAvailable,
    required this.availabilityMessage,
    required this.hasHistory,
    required this.reservationCount,
  });

  final int id;
  final String name;
  final String facilityType;
  final String facilityTypeLabel;
  final String description;
  final int capacity;
  final String location;
  final String status;
  final String statusLabel;
  final bool isActive;
  final List<String> rules;
  final List<OperatingHour> operatingHours;
  final List<FacilityImage> images;
  final List<String> builtIns;
  final List<String> builtInAmenities;
  final String seatingTypeLabel;
  final bool? availabilityAvailable;
  final String availabilityMessage;
  final bool hasHistory;
  final int reservationCount;

  factory Facility.fromJson(Map<String, dynamic> json) {
    final availability = jsonMap(json['availability']);
    return Facility(
      id: jsonInt(json['id']),
      name: jsonString(json['name']),
      facilityType: jsonString(json['facility_type']),
      facilityTypeLabel: jsonString(
        json['facility_type_label'],
        fallback: 'Facility',
      ),
      description: jsonString(json['description']),
      capacity: jsonInt(json['capacity']),
      location: jsonString(json['location']),
      status: jsonString(json['status']),
      statusLabel: jsonString(json['status_label']),
      isActive: jsonBool(json['is_active'], fallback: true),
      rules: jsonStringList(json['rules']),
      operatingHours: jsonList(
        json['operating_hours'],
      ).map((item) => OperatingHour.fromJson(jsonMap(item))).toList(),
      images: jsonList(
        json['images'],
      ).map((item) => FacilityImage.fromJson(jsonMap(item))).toList(),
      builtIns: jsonStringList(json['built_ins']),
      builtInAmenities: jsonStringList(json['built_in_amenities']),
      seatingTypeLabel: jsonString(json['seating_type_label']),
      availabilityAvailable: availability['available'] is bool
          ? availability['available'] as bool
          : null,
      availabilityMessage: jsonString(availability['message']),
      hasHistory: jsonBool(json['has_history']),
      reservationCount: jsonInt(json['reservation_count']),
    );
  }

  String? get primaryImageUrl {
    for (final image in images) {
      if (image.isPrimary && image.url.isNotEmpty) return image.url;
    }
    for (final image in images) {
      if (image.url.isNotEmpty) return image.url;
    }
    return null;
  }

  String get hoursSummary {
    if (operatingHours.isEmpty) return 'Operating hours not published';
    final open = operatingHours
        .where((hour) => !hour.isClosed && hour.openTime != null)
        .map((hour) => '${hour.dayLabel.substring(0, 3)} ${hour.summary}')
        .take(2)
        .join(' • ');
    return open.isEmpty ? 'Closed' : open;
  }

  String? hoursFor(DateTime date) {
    final index = date.weekday - 1; // Monday = 0 in the model.
    for (final hour in operatingHours) {
      if (hour.dayOfWeek == index) return hour.summary;
    }
    return null;
  }
}

class EquipmentAvailability {
  const EquipmentAvailability({
    required this.total,
    required this.available,
    required this.reserved,
    required this.underMaintenance,
    required this.status,
  });

  final int total;
  final int available;
  final int reserved;
  final int underMaintenance;
  final String status;

  factory EquipmentAvailability.fromJson(Map<String, dynamic> json) =>
      EquipmentAvailability(
        total: jsonInt(json['total']),
        available: jsonInt(json['available']),
        reserved: jsonInt(json['reserved']),
        underMaintenance: jsonInt(json['under_maintenance']),
        status: jsonString(json['status']),
      );

  static const empty = EquipmentAvailability(
    total: 0,
    available: 0,
    reserved: 0,
    underMaintenance: 0,
    status: '',
  );
}

class EquipmentCategory {
  const EquipmentCategory({required this.id, required this.name});

  final int id;
  final String name;

  factory EquipmentCategory.fromJson(Map<String, dynamic> json) =>
      EquipmentCategory(
        id: jsonInt(json['id']),
        name: jsonString(json['name']),
      );

  static const other = EquipmentCategory(id: 0, name: 'Uncategorized');
}

/// One facility-scoped resource: the shape the reservation wizard uses.
class FacilityResource {
  const FacilityResource({
    required this.id,
    required this.facilityId,
    required this.equipmentId,
    required this.name,
    required this.category,
    required this.unit,
    required this.allocationType,
    required this.status,
    required this.statusLabel,
    required this.equipmentStatus,
    required this.quantity,
    required this.totalQuantity,
    required this.additionalFee,
    required this.operatorAvailable,
    required this.operatorRequired,
    required this.operatorFee,
    required this.isActive,
    required this.availability,
    this.description = '',
    this.equipmentDescription = '',
    this.image,
  });

  final int id;
  final int facilityId;
  final int equipmentId;
  final String name;
  final EquipmentCategory category;
  final String unit;

  /// Allocation policy returned by Django for this facility assignment.
  final String allocationType;
  final String status;
  final String statusLabel;

  /// Operational status of the underlying equipment.
  final String equipmentStatus;
  final int quantity;
  final int totalQuantity;
  final String additionalFee;
  final bool operatorAvailable;
  final bool operatorRequired;
  final String operatorFee;
  final bool isActive;
  final EquipmentAvailability availability;
  final String description;
  final String equipmentDescription;
  final String? image;

  factory FacilityResource.fromJson(Map<String, dynamic> json) {
    final category = jsonMap(json['category']);
    final images = jsonList(json['images']);
    String? image = jsonStringOrNull(json['image']);
    if (image == null && images.isNotEmpty) {
      image = jsonStringOrNull(jsonMap(images.first)['url']);
    }
    return FacilityResource(
      id: jsonInt(json['id']),
      facilityId: jsonInt(json['facility']),
      equipmentId: jsonInt(json['equipment_id']),
      name: jsonString(json['name']),
      category: category.isEmpty
          ? EquipmentCategory.other
          : EquipmentCategory.fromJson(category),
      unit: jsonString(json['unit'], fallback: 'unit'),
      allocationType: jsonString(json['allocation_type'], fallback: 'UNKNOWN'),
      status: jsonString(json['status']),
      statusLabel: jsonString(json['status_label']),
      equipmentStatus: jsonString(
        json['equipment_status'],
        fallback: 'AVAILABLE',
      ),
      quantity: jsonInt(json['quantity']),
      totalQuantity: jsonInt(json['total_quantity']),
      additionalFee: jsonString(json['additional_fee'], fallback: '0.00'),
      operatorAvailable: jsonBool(json['operator_available']),
      operatorRequired: jsonBool(json['operator_required']),
      operatorFee: jsonString(json['operator_fee'], fallback: '0.00'),
      isActive: jsonBool(json['is_active'], fallback: true),
      availability: jsonMap(json['availability']).isEmpty
          ? EquipmentAvailability.empty
          : EquipmentAvailability.fromJson(jsonMap(json['availability'])),
      description: jsonString(json['description']),
      equipmentDescription: jsonString(json['equipment_description']),
      image: image,
    );
  }

  bool belongsToFacility(int id) => facilityId == id;

  /// Keeps only the assignments installed at [facilityId]. The reservation
  /// form must never offer equipment assigned to another facility.
  static List<FacilityResource> forFacility(
    Iterable<FacilityResource> resources,
    int facilityId,
  ) => resources
      .where((resource) => resource.belongsToFacility(facilityId))
      .toList();

  /// Fixed facility equipment stays installed at its assignment and ignores
  /// reservation-overlap stock accounting (Django reports its availability).
  bool get isFixed => allocationType == 'FIXED';

  /// Assignment and equipment can be used, before stock is considered.
  bool get isOperational =>
      isActive &&
      (allocationType == 'RESERVABLE' || allocationType == 'FIXED') &&
      status == 'AVAILABLE' &&
      equipmentStatus == 'AVAILABLE';

  bool get selectable => isOperational && availability.available > 0;

  /// Stock limit for a fresher availability value from the server.
  int maxQuantityFor(int available) =>
      isOperational && available > 0 ? available : 0;

  /// Why this assignment cannot be selected, or an empty string when it can.
  /// The wording mirrors the reason the server reports.
  String get unavailableReason {
    if (selectable) return '';
    if (!isActive) return 'This resource is inactive at this facility';
    if (status != 'AVAILABLE') return statusLabel;
    if (equipmentStatus != 'AVAILABLE') {
      return 'Equipment ${equipmentStatus.toLowerCase().replaceAll('_', ' ')}';
    }
    if (allocationType != 'FIXED' && allocationType != 'RESERVABLE') {
      return 'Refresh equipment availability to continue';
    }
    if (availability.underMaintenance > 0 && availability.available == 0) {
      return 'Under maintenance';
    }
    return 'Unavailable for this schedule';
  }

  /// Availability is facility and schedule specific, so use the server value
  /// directly instead of substituting configured quantity when it is zero.
  int get maxQuantity => selectable ? availability.available : 0;
}
