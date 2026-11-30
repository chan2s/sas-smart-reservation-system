import 'json.dart';

class Organization {
  const Organization({
    required this.id,
    required this.code,
    required this.name,
    required this.acronym,
    required this.displayName,
    required this.organizationType,
    required this.organizationTypeLabel,
    required this.isInternal,
    required this.isActive,
    required this.verificationStatus,
    required this.verificationStatusLabel,
    required this.memberCount,
    required this.totalReservations,
    this.contactPerson = '',
    this.contactEmail = '',
    this.contactNumber = '',
    this.address = '',
    this.purpose = '',
    this.reviewNotes = '',
    this.createdAt = '',
    this.lastReservationDate,
  });

  final int id;
  final String code;
  final String name;
  final String acronym;
  final String displayName;
  final String organizationType;
  final String organizationTypeLabel;
  final bool isInternal;
  final bool isActive;
  final String verificationStatus;
  final String verificationStatusLabel;
  final int memberCount;
  final int totalReservations;
  final String contactPerson;
  final String contactEmail;
  final String contactNumber;
  final String address;
  final String purpose;
  final String reviewNotes;
  final String createdAt;
  final String? lastReservationDate;

  factory Organization.fromJson(Map<String, dynamic> json) => Organization(
    id: jsonInt(json['id']),
    code: jsonString(json['organization_code']),
    name: jsonString(json['organization_name']),
    acronym: jsonString(json['acronym']),
    displayName: jsonString(
      json['display_name'],
      fallback: jsonString(json['organization_name']),
    ),
    organizationType: jsonString(json['organization_type']),
    organizationTypeLabel: jsonString(json['organization_type_label']),
    isInternal:
        jsonBool(json['is_internal']) ||
        json['organization_type'] == 'INTERNAL',
    isActive: jsonBool(json['is_active'], fallback: true),
    verificationStatus: jsonString(json['verification_status']),
    verificationStatusLabel: jsonString(json['verification_status_label']),
    memberCount: jsonInt(json['member_count']),
    totalReservations: jsonInt(json['total_reservations']),
    contactPerson: jsonString(json['contact_person']),
    contactEmail: jsonString(json['contact_email']),
    contactNumber: jsonString(json['contact_number']),
    address: jsonString(json['address']),
    purpose: jsonString(json['purpose']),
    reviewNotes: jsonString(json['review_notes']),
    createdAt: jsonString(json['created_at']),
    lastReservationDate: jsonStringOrNull(json['last_reservation_date']),
  );
}

/// Public external-organization search result (identity only).
class PublicOrganization {
  const PublicOrganization({
    required this.id,
    required this.code,
    required this.name,
    required this.organizationType,
    required this.organizationTypeLabel,
  });

  final int id;
  final String code;
  final String name;
  final String organizationType;
  final String organizationTypeLabel;

  factory PublicOrganization.fromJson(Map<String, dynamic> json) =>
      PublicOrganization(
        id: jsonInt(json['id']),
        code: jsonString(json['organization_code']),
        name: jsonString(json['organization_name']),
        organizationType: jsonString(json['organization_type']),
        organizationTypeLabel: jsonString(json['organization_type_label']),
      );
}

/// Managed campus organization (`/api/auth/internal-organizations/`).
class InternalOrganization {
  const InternalOrganization({
    required this.id,
    required this.code,
    required this.acronym,
    required this.name,
    required this.displayName,
  });

  final int id;
  final String code;
  final String acronym;
  final String name;
  final String displayName;

  factory InternalOrganization.fromJson(Map<String, dynamic> json) =>
      InternalOrganization(
        id: jsonInt(json['id']),
        code: jsonString(json['organization_code']),
        acronym: jsonString(json['acronym']),
        name: jsonString(json['organization_name']),
        displayName: jsonString(
          json['display_name'],
          fallback: jsonString(json['organization_name']),
        ),
      );
}
