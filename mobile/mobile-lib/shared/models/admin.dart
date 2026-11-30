import 'json.dart';

class AdminUser {
  const AdminUser({
    required this.id,
    required this.username,
    required this.displayName,
    required this.email,
    required this.role,
    required this.roleLabel,
    required this.isActive,
    required this.isProtected,
    required this.dateJoined,
    required this.organization,
  });

  final int id;
  final String username;
  final String displayName;
  final String email;
  final String role;
  final String roleLabel;
  final bool isActive;
  final bool isProtected;
  final String dateJoined;
  final String organization;

  factory AdminUser.fromJson(Map<String, dynamic> json) {
    final org = jsonMap(json['organization_ref']);
    return AdminUser(
      id: jsonInt(json['id']),
      username: jsonString(json['username']),
      displayName: jsonString(
        json['display_name'],
        fallback: jsonString(json['username']),
      ),
      email: jsonString(json['email']),
      role: jsonString(json['role']),
      roleLabel: jsonString(json['role_label']),
      isActive: jsonBool(json['is_active'], fallback: true),
      isProtected: jsonBool(json['is_protected']),
      dateJoined: jsonString(json['date_joined']),
      organization: jsonString(
        org['display_name'],
        fallback: jsonString(json['organization']),
      ),
    );
  }

  String get firstName => '';
}

class LoginActivityEntry {
  const LoginActivityEntry({
    required this.id,
    required this.userName,
    required this.email,
    required this.methodLabel,
    required this.ipAddress,
    required this.createdAt,
  });

  final int id;
  final String userName;
  final String email;
  final String methodLabel;
  final String? ipAddress;
  final String createdAt;

  factory LoginActivityEntry.fromJson(Map<String, dynamic> json) =>
      LoginActivityEntry(
        id: jsonInt(json['id']),
        userName: jsonString(json['user_name']),
        email: jsonString(json['email']),
        methodLabel: jsonString(json['method_label']),
        ipAddress: jsonStringOrNull(json['ip_address']),
        createdAt: jsonString(json['created_at']),
      );
}

class AuditLogEntry {
  const AuditLogEntry({
    required this.id,
    required this.actorName,
    required this.actionLabel,
    required this.objectType,
    required this.objectRepr,
    required this.detail,
    required this.createdAt,
  });

  final int id;
  final String actorName;
  final String actionLabel;
  final String objectType;
  final String objectRepr;
  final String detail;
  final String createdAt;

  factory AuditLogEntry.fromJson(Map<String, dynamic> json) => AuditLogEntry(
    id: jsonInt(json['id']),
    actorName: jsonString(json['actor_name']),
    actionLabel: jsonString(
      json['action_label'],
      fallback: jsonString(json['action']),
    ),
    objectType: jsonString(json['object_type']),
    objectRepr: jsonString(json['object_repr']),
    detail: jsonString(json['detail']),
    createdAt: jsonString(json['created_at']),
  );
}

class Paged<T> {
  const Paged({
    required this.count,
    required this.results,
    this.hasMore = false,
  });

  final int count;
  final List<T> results;
  final bool hasMore;

  factory Paged.fromJson(
    Map<String, dynamic> json,
    T Function(Map<String, dynamic>) parse,
  ) => Paged(
    count: jsonInt(json['count']),
    results: jsonList(
      json['results'],
    ).map((item) => parse(jsonMap(item))).toList(),
    hasMore: json['next'] != null,
  );
}
