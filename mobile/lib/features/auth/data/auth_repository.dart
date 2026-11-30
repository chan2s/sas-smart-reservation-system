import '../../../core/network/api_client.dart';
import '../../../core/network/api_exception.dart';
import '../../../shared/models/json.dart';
import '../../offline/data/cache_repository.dart';
import '../domain/user.dart';
import '../../../core/storage/token_store.dart';

class AuthRepository {
  AuthRepository({
    required this.client,
    required this.tokens,
    required this.cache,
  });

  final ApiClient client;
  final TokenStore tokens;
  final CacheRepository cache;

  Future<AppUser> login(String username, String password) async {
    final data = await client.post<Map<String, dynamic>>(
      '/auth/login/',
      data: {'username': username.trim(), 'password': password},
      parse: jsonMap,
    );
    final access = data['access']?.toString();
    final refresh = data['refresh']?.toString();
    if (access == null || refresh == null) {
      throw ApiException(
        status: 500,
        message: 'The server returned an incomplete session.',
      );
    }
    await tokens.save(access: access, refresh: refresh);
    final userMap = jsonMap(data['user']);
    final user = AppUser.fromJson(userMap);
    await prepareAccount(user.id);
    await cache.putProfile(user.id, userMap);
    await cache.setLastOwnerId(user.id);
    return user;
  }

  /// Clears another account's cached/queued data before this account is used.
  Future<void> prepareAccount(int userId) async {
    final last = await cache.lastOwnerId();
    if (last != null && last != userId) {
      await cache.clearOwner(last);
    }
  }

  Future<AppUser> me() async {
    final data = await client.get<Map<String, dynamic>>(
      '/auth/me/',
      parse: jsonMap,
    );
    final user = AppUser.fromJson(data);
    await cache.putProfile(user.id, data);
    await cache.setLastOwnerId(user.id);
    return user;
  }

  Future<AppUser?> cachedProfile() async {
    final ownerId = await cache.lastOwnerId();
    if (ownerId == null) return null;
    final cached = await cache.getProfile(ownerId);
    if (cached == null || cached.data is! Map) return null;
    try {
      return AppUser.fromJson(jsonMap(cached.data));
    } catch (_) {
      return null;
    }
  }

  Future<AppUser> register(Map<String, dynamic> payload) async {
    final data = await client.post<Map<String, dynamic>>(
      '/auth/register/',
      data: payload,
      parse: jsonMap,
    );
    return AppUser.fromJson(data);
  }

  Future<Map<String, dynamic>> affiliation() =>
      client.get<Map<String, dynamic>>('/auth/affiliation/', parse: jsonMap);

  Future<Map<String, dynamic>> setAffiliation(Map<String, dynamic> payload) =>
      client.post<Map<String, dynamic>>(
        '/auth/affiliation/',
        data: payload,
        parse: jsonMap,
      );

  Future<bool> health() => client.health();

  Future<void> logout() => tokens.clear();
}
