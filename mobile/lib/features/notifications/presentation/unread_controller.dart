import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/providers.dart';
import '../../auth/presentation/auth_controller.dart';

final unreadCountProvider = NotifierProvider<UnreadController, int>(
  UnreadController.new,
);

class UnreadController extends Notifier<int> {
  Timer? _timer;

  @override
  int build() {
    final user = ref.watch(authControllerProvider).valueOrNull;
    _timer?.cancel();
    ref.onDispose(() => _timer?.cancel());
    if (user == null) return 0;
    Future<void>.microtask(refresh);
    _timer = Timer.periodic(const Duration(seconds: 60), (_) => refresh());
    return 0;
  }

  Future<void> refresh() async {
    if (ref.read(authControllerProvider).valueOrNull == null) return;
    try {
      final count = await ref
          .read(notificationRepositoryProvider)
          .unreadCount();
      state = count;
    } catch (_) {
      // Polling failures are non-fatal; the last count remains visible.
    }
  }

  Future<void> markAllRead() async {
    try {
      await ref.read(notificationRepositoryProvider).markAllRead();
      state = 0;
      ref.invalidate(notificationsProvider);
    } catch (_) {
      // The page surfaces its own errors.
    }
  }
}
