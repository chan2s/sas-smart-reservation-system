import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/logging/debug_log.dart';
import '../../../core/network/api_exception.dart';
import '../../../shared/providers.dart';
import '../data/auth_repository.dart';
import '../domain/user.dart';

final authControllerProvider = AsyncNotifierProvider<AuthController, AppUser?>(
  AuthController.new,
);

class AuthController extends AsyncNotifier<AppUser?> {
  AuthRepository get _repo => ref.read(authRepositoryProvider);

  static const _restoreTimeout = Duration(seconds: 12);

  /// True while an interactive sign-in is running. The router must never treat
  /// that loading state as a session restore (which would replace the login
  /// form with the splash screen and discard the error).
  bool _signingIn = false;

  bool get isSigningIn => _signingIn;

  /// Bumped whenever an interactive session change starts (login or logout) so
  /// a restore that finishes later cannot overwrite the newer session.
  int _sessionRevision = 0;

  @override
  Future<AppUser?> build() async {
    final revision = _sessionRevision;
    authLog('Restoring stored session');

    final client = ref.watch(apiClientProvider);
    final subscription = client.sessionExpired.listen((_) => _expire());
    ref.onDispose(subscription.cancel);

    final tokens = ref.watch(tokenStoreProvider);
    String? access;
    try {
      access = await tokens.readAccess().timeout(_restoreTimeout);
    } catch (error, stackTrace) {
      // Secure storage can fail during device startup (for example, while the
      // Keystore is initializing). Do not authenticate from a profile cache
      // unless a stored session was confirmed.
      authLog(
        'Secure storage read failed during restore',
        error: error,
        stackTrace: stackTrace,
      );
      return _restoreResult(null, revision);
    }
    if (access == null || access.isEmpty) {
      authLog('No stored session; starting unauthenticated');
      return _restoreResult(null, revision);
    }

    AppUser? restored;
    try {
      restored = await _repo.me().timeout(_restoreTimeout);
      authLog('Stored session confirmed by the server');
    } on TimeoutException {
      authLog('Profile request timed out; trying the cached profile');
      restored = await _cachedProfile();
    } on ApiException catch (error) {
      if (error.status == 401 || error.status == 403) {
        // A rejected refresh clears the token store. If the tokens remain,
        // refresh failed because the device could not reach the server, so an
        // offline cached profile can still be used.
        final stillHasSession = await tokens
            .readAccess()
            .timeout(_restoreTimeout, onTimeout: () => null)
            .catchError((_) => null);
        if (stillHasSession == null || stillHasSession.isEmpty) {
          authLog('Stored session was rejected by the server');
          restored = null;
        } else {
          authLog(
            'Profile request was rejected but the session is stored; using the '
            'cached profile',
          );
          restored = await _cachedProfile();
        }
      } else {
        // Network failure: keep the secure session and show the cached profile
        // so the user can browse saved data. Writes still fail at the server.
        authLog(
          'Profile request failed (status=${error.status}); using the cached '
          'profile',
        );
        restored = await _cachedProfile();
      }
    } catch (error, stackTrace) {
      authLog(
        'Profile request failed; trying the cached profile',
        error: error,
        stackTrace: stackTrace,
      );
      restored = await _cachedProfile();
    }
    return _restoreResult(restored, revision);
  }

  /// A restore that finished after a sign-in (or sign-out) must not replace the
  /// newer session with the stale result it read from storage.
  AppUser? _restoreResult(AppUser? restored, int revision) {
    if (revision != _sessionRevision) {
      final current = state.valueOrNull;
      authLog(
        'Restore finished after a newer session change; keeping the current '
        'session',
      );
      return current;
    }
    if (restored == null) {
      authLog('Authentication status: unauthenticated');
    } else {
      authLog('Authentication status: authenticated (role=${restored.role})');
    }
    return restored;
  }

  Future<AppUser?> _cachedProfile() async {
    try {
      return await _repo.cachedProfile().timeout(_restoreTimeout);
    } catch (_) {
      return null;
    }
  }

  Future<AppUser> login(String username, String password) async {
    _sessionRevision++;
    final revision = _sessionRevision;
    _signingIn = true;
    authLog('Login submitted');
    state = const AsyncLoading();
    try {
      final user = await _repo.login(username, password);
      state = AsyncData(user);
      authLog('Authentication state updated (role=${user.role})');
      return user;
    } catch (error, stackTrace) {
      if (revision == _sessionRevision) {
        state = const AsyncData(null);
      }
      authLog('Login failed', error: error, stackTrace: stackTrace);
      Error.throwWithStackTrace(error, stackTrace);
    } finally {
      _signingIn = false;
    }
  }

  Future<void> logout() async {
    _sessionRevision++;
    _signingIn = false;
    final user = state.valueOrNull;
    await _repo.logout();
    if (user != null) {
      await ref.read(cacheRepositoryProvider).clearOwner(user.id);
    }
    state = const AsyncData(null);
    authLog('Signed out');
  }

  Future<AppUser?> refreshUser() async {
    final revision = _sessionRevision;
    try {
      final user = await _repo.me().timeout(_restoreTimeout);
      if (revision != _sessionRevision) return state.valueOrNull;
      state = AsyncData(user);
      return user;
    } on ApiException catch (error) {
      authLog('Profile refresh failed (status=${error.status})');
      return state.valueOrNull;
    } catch (error, stackTrace) {
      authLog('Profile refresh failed', error: error, stackTrace: stackTrace);
      return state.valueOrNull;
    }
  }

  Future<void> _expire() async {
    if (_signingIn) {
      // A 401 from a request that belonged to the previous session must not
      // invalidate the session being established by the current sign-in.
      authLog('Ignoring session-expired event during an in-flight sign-in');
      return;
    }
    authLog('Session expired; clearing authentication state');
    final user = state.valueOrNull;
    if (user != null) {
      // Expiry is not a logout: cached reads may be cleared, but an unsent
      // reservation draft must remain available if the same account signs in
      // again. An explicit logout still discards pending data.
      await ref
          .read(cacheRepositoryProvider)
          .clearOwner(user.id, keepPending: true);
    }
    _sessionRevision++;
    state = const AsyncData(null);
  }
}
