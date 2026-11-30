import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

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

  @override
  Future<AppUser?> build() async {
    final client = ref.watch(apiClientProvider);
    final subscription = client.sessionExpired.listen((_) => _expire());
    ref.onDispose(subscription.cancel);

    final tokens = ref.watch(tokenStoreProvider);
    String? access;
    try {
      access = await tokens.readAccess().timeout(_restoreTimeout);
    } catch (_) {
      // Secure storage can fail during device startup (for example, while the
      // Keystore is initializing). Do not authenticate from a profile cache
      // unless a stored session was confirmed.
      return null;
    }
    if (access == null || access.isEmpty) return null;

    try {
      final result = await _repo.me().timeout(_restoreTimeout);
      return result;
    } on TimeoutException {
      return _cachedProfile();
    } on ApiException catch (error) {
      if (error.status == 401 || error.status == 403) {
        // A rejected refresh clears the token store. If the tokens remain,
        // refresh failed because the device could not reach the server, so an
        // offline cached profile can still be used.
        final stillHasSession = await tokens
            .readAccess()
            .timeout(_restoreTimeout, onTimeout: () => null)
            .catchError((_) => null);
        if (stillHasSession == null || stillHasSession.isEmpty) return null;
        return _cachedProfile();
      }
      // Network failure: keep the secure session and show the cached profile
      // so the user can browse saved data. Writes still fail at the server.
      return _cachedProfile();
    } catch (_) {
      return _cachedProfile();
    }
  }

  Future<AppUser?> _cachedProfile() async {
    try {
      return await _repo.cachedProfile().timeout(_restoreTimeout);
    } catch (_) {
      return null;
    }
  }

  Future<AppUser> login(String username, String password) async {
    state = const AsyncLoading();
    try {
      final user = await _repo.login(username, password);
      state = AsyncData(user);
      return user;
    } catch (error, stack) {
      state = const AsyncData(null);
      Error.throwWithStackTrace(error, stack);
    }
  }

  Future<void> logout() async {
    final user = state.valueOrNull;
    await _repo.logout();
    if (user != null) {
      await ref.read(cacheRepositoryProvider).clearOwner(user.id);
    }
    state = const AsyncData(null);
  }

  Future<AppUser?> refreshUser() async {
    try {
      final user = await _repo.me().timeout(_restoreTimeout);
      state = AsyncData(user);
      return user;
    } on ApiException {
      return state.valueOrNull;
    } catch (_) {
      return state.valueOrNull;
    }
  }

  Future<void> _expire() async {
    final user = state.valueOrNull;
    if (user != null) {
      await ref.read(cacheRepositoryProvider).clearOwner(user.id);
    }
    state = const AsyncData(null);
  }
}
