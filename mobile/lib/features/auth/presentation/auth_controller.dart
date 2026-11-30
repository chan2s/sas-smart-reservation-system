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
    final access = await tokens.readAccess();
    if (access == null || access.isEmpty) return null;

    try {
      final result = await _repo.me().timeout(_restoreTimeout);
      return result;
    } on TimeoutException {
      state = const AsyncLoading();
      final cached = await _repo.cachedProfile();
      if (cached != null) return cached;
      ref.read(authRepositoryProvider).logout();
      return null;
    } on ApiException catch (error) {
      if (error.status == 401 || error.status == 403) {
        await _repo.logout();
        return null;
      }
      // Network failure: keep the secure session and show the cached profile
      // so the user can browse saved data. Writes still fail at the server.
      final cached = await _repo.cachedProfile();
      if (cached != null) return cached;
      ref.read(authRepositoryProvider).logout();
      return null;
    } catch (_) {
      final cached = await _repo.cachedProfile();
      if (cached != null) return cached;
      ref.read(authRepositoryProvider).logout();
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
      final user = await _repo.me();
      state = AsyncData(user);
      return user;
    } on ApiException {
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
