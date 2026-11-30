import '../../../shared/models/json.dart';
import '../../../shared/models/organization.dart';

class AppUser {
  const AppUser({
    required this.id,
    required this.username,
    required this.firstName,
    required this.lastName,
    required this.email,
    required this.role,
    required this.organization,
    required this.displayName,
    required this.affiliation,
    required this.affiliationLabel,
    required this.hasAffiliation,
    required this.canCreateReservations,
    required this.reservationBlockReason,
    required this.isApproved,
    required this.isViewOnly,
    this.organizationVerificationStatus = '',
    this.organizationRef,
  });

  final int id;
  final String username;
  final String firstName;
  final String lastName;
  final String email;
  final String role;
  final String organization;
  final String displayName;
  final String affiliation;
  final String affiliationLabel;
  final bool hasAffiliation;
  final bool canCreateReservations;
  final String reservationBlockReason;
  final bool isApproved;
  final bool isViewOnly;
  final String organizationVerificationStatus;
  final Organization? organizationRef;

  bool get isAdmin => role == 'ADMIN';
  bool get isStaff => role == 'ADMIN' || role == 'STAFF';
  bool get isExternal => affiliation == 'EXTERNAL_ORGANIZATION';

  factory AppUser.fromJson(Map<String, dynamic> json) {
    final orgJson = jsonMap(json['organization_ref']);
    return AppUser(
      id: jsonInt(json['id']),
      username: jsonString(json['username']),
      firstName: jsonString(json['first_name']),
      lastName: jsonString(json['last_name']),
      email: jsonString(json['email']),
      role: jsonString(json['role'], fallback: 'REQUESTER'),
      organization: jsonString(json['organization']),
      displayName: jsonString(
        json['display_name'],
        fallback: jsonString(json['username']),
      ),
      affiliation: jsonString(json['affiliation']),
      affiliationLabel: jsonString(json['affiliation_label']),
      hasAffiliation: jsonBool(json['has_affiliation']),
      canCreateReservations: jsonBool(json['can_create_reservations']),
      reservationBlockReason: jsonString(json['reservation_block_reason']),
      isApproved: jsonBool(json['is_approved'], fallback: true),
      isViewOnly: jsonBool(json['is_view_only']),
      organizationVerificationStatus: jsonString(
        json['organization_verification_status'],
      ),
      organizationRef: orgJson.isEmpty ? null : Organization.fromJson(orgJson),
    );
  }
}
