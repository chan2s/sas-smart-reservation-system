import '../../../core/network/api_client.dart';
import '../../../shared/models/admin.dart';
import '../../../shared/models/json.dart';

class AdminRepository {
  AdminRepository(this.client);

  final ApiClient client;

  Future<Paged<AdminUser>> users({
    String? search,
    String? role,
    String? isActive,
    int page = 1,
  }) => client.get<Paged<AdminUser>>(
    '/auth/users/',
    query: {
      if (search != null && search.isNotEmpty) 'search': search,
      if (role != null && role.isNotEmpty) 'role': role,
      if (isActive != null && isActive.isNotEmpty) 'is_active': isActive,
      'page': page,
    },
    parse: (data) => Paged.fromJson(jsonMap(data), AdminUser.fromJson),
  );

  Future<Map<String, dynamic>> createUser(Map<String, dynamic> payload) =>
      client.post<Map<String, dynamic>>(
        '/auth/users/',
        data: payload,
        parse: jsonMap,
      );

  Future<AdminUser> updateUser(int id, Map<String, dynamic> payload) =>
      client.patch<AdminUser>(
        '/auth/users/$id/',
        data: payload,
        parse: (data) => AdminUser.fromJson(jsonMap(data)),
      );

  Future<void> setStatus(int id, bool active) =>
      client.post<void>('/auth/users/$id/status/', data: {'is_active': active});

  Future<Map<String, dynamic>> resetPassword(int id, {String? password}) =>
      client.post<Map<String, dynamic>>(
        '/auth/users/$id/password/',
        data: {
          if (password != null && password.isNotEmpty) 'password': password,
        },
        parse: jsonMap,
      );

  Future<void> deleteUser(int id) => client.delete<void>('/auth/users/$id/');

  Future<Paged<LoginActivityEntry>> loginActivity({
    String? search,
    String? method,
    String? dateFrom,
    String? dateTo,
    int page = 1,
  }) => client.get<Paged<LoginActivityEntry>>(
    '/auth/login-activity/',
    query: {
      if (search != null && search.isNotEmpty) 'search': search,
      if (method != null && method.isNotEmpty) 'method': method,
      if (dateFrom != null && dateFrom.isNotEmpty) 'date_from': dateFrom,
      if (dateTo != null && dateTo.isNotEmpty) 'date_to': dateTo,
      'page': page,
    },
    parse: (data) => Paged.fromJson(jsonMap(data), LoginActivityEntry.fromJson),
  );

  Future<Paged<AuditLogEntry>> auditLog({
    String? action,
    String? search,
    int page = 1,
  }) => client.get<Paged<AuditLogEntry>>(
    '/auth/audit-log/',
    query: {
      if (action != null && action.isNotEmpty) 'action': action,
      if (search != null && search.isNotEmpty) 'search': search,
      'page': page,
    },
    parse: (data) => Paged.fromJson(jsonMap(data), AuditLogEntry.fromJson),
  );
}
