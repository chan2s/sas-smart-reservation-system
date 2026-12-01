import 'dart:async';

import '../../../core/logging/debug_log.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/storage/token_store.dart';
import '../../../shared/models/json.dart';
import '../../offline/data/cache_repository.dart';
import '../domain/user.dart';

class AuthRepository {
  AuthRepository({
    required this.client,
    required this.tokens,
    required this.cache,
  });

  final ApiClient client;
  final TokenStore tokens;
  final CacheRepository cache;

  /// Secure-storage read-back after a login. Bounded so a stuck Keystore can
  /// never leave the login form waiting indefinitely.
  static const _persistenceTimeout = Duration(seconds: 5);

  Future<AppUser> login(String username, String password) async {
    authLog('Sending login request to POST /auth/login/');
    final data = await client.post<Map<String, dynamic>>(
      '/auth/login/',
      data: {'username': username.trim(), 'password': password},
      parse: jsonMap,
    );
    authLog('Login response received');

    final access = data['access']?.toString();
    final refresh = data['refresh']?.toString();
    if (access == null ||
        access.isEmpty ||
        refresh == null ||
        refresh.isEmpty) {
      authLog('Login response did not contain a complete token pair');
      throw ApiException(
        status: 500,
        message: 'The server returned an incomplete session.',
      );
    }
    authLog('Token extraction successful');

    authLog('Secure storage write started');
    try {
      await tokens.save(access: access, refresh: refresh);
      // A session that cannot be read back is not a session: reporting success
      // here would authenticate the UI while every request goes out unsigned.
      await _confirmSessionPersisted();
      authLog('Secure storage write completed');

      final loginProfile = jsonMap(data['user']);
      final hasLoginProfile =
          jsonInt(loginProfile['id']) > 0 &&
          jsonString(loginProfile['username']).isNotEmpty;
      final profile = hasLoginProfile
          ? loginProfile
          : await _fetchProfile('The login response had no profile');
      if (jsonInt(profile['id']) <= 0 ||
          jsonString(profile['username']).isEmpty) {
        authLog('Server returned an unusable profile for this session');
        throw ApiException(
          status: 500,
          message:
              'Signed in, but the server did not return a usable profile for '
              'this account.',
        );
      }

      final user = AppUser.fromJson(profile);
      authLog('Authenticated user role verified: ${user.role}');
      await prepareAccount(user.id);
      await cache.putProfile(user.id, profile);
      await cache.setLastOwnerId(user.id);
      authLog('Profile cached for the authenticated user');
      return user;
    } catch (error, stackTrace) {
      // Credentials were valid but the session could not be completed. Never
      // leave a usable token pair behind for a login the user saw fail.
      authLog(
        'Login did not complete; discarding the new session',
        error: error,
        stackTrace: stackTrace,
      );
      try {
        await tokens.clear();
      } catch (_) {
        // The login still fails; a later restore attempt handles the leftovers.
      }
      rethrow;
    }
  }

  /// Verifies that the access token written during login is readable.
  Future<void> _confirmSessionPersisted() async {
    String? persisted;
    try {
      persisted = await tokens.readAccess().timeout(_persistenceTimeout);
    } catch (error, stackTrace) {
      authLog(
        'Secure storage read-back failed',
        error: error,
        stackTrace: stackTrace,
      );
      persisted = null;
    }
    if (persisted == null || persisted.isEmpty) {
      throw ApiException(
        status: 500,
        message:
            'Signed in, but this device could not save the session. Please '
            'try again.',
      );
    }
  }

  /// Clears another account's cached/queued data before this account is used.
  Future<void> prepareAccount(int userId) async {
    final last = await cache.lastOwnerId();
    if (last != null && last != userId) {
      await cache.clearOwner(last);
    }
  }

  Future<AppUser> me() async {
    final data = await _fetchProfile('Profile retrieval started');
    final user = AppUser.fromJson(data);
    await cache.putProfile(user.id, data);
    await cache.setLastOwnerId(user.id);
    return user;
  }

  Future<Map<String, dynamic>> _fetchProfile(String reason) async {
    authLog(reason);
    try {
      final data = await client.get<Map<String, dynamic>>(
        '/auth/me/',
        parse: jsonMap,
      );
      authLog('Profile retrieval completed');
      return data;
    } on ApiException catch (error, stackTrace) {
      authLog(
        'Profile retrieval failed (status=${error.status})',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    }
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
