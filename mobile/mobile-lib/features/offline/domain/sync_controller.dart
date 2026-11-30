import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../shared/providers.dart';
import '../../auth/presentation/auth_controller.dart';
import '../data/queue_repository.dart';

class SyncState {
  const SyncState({
    this.syncing = false,
    this.pendingCount = 0,
    this.items = const [],
    this.message,
    this.online = true,
    this.lastSync,
  });

  final bool syncing;
  final int pendingCount;
  final List<QueueItem> items;
  final String? message;
  final bool online;
  final DateTime? lastSync;

  SyncState copyWith({
    bool? syncing,
    int? pendingCount,
    List<QueueItem>? items,
    String? message,
    bool? online,
    DateTime? lastSync,
    bool clearMessage = false,
  }) => SyncState(
    syncing: syncing ?? this.syncing,
    pendingCount: pendingCount ?? this.pendingCount,
    items: items ?? this.items,
    message: clearMessage ? null : (message ?? this.message),
    online: online ?? this.online,
    lastSync: lastSync ?? this.lastSync,
  );
}

final syncControllerProvider = NotifierProvider<SyncController, SyncState>(
  SyncController.new,
);

class SyncController extends Notifier<SyncState> {
  StreamSubscription<List<ConnectivityResult>>? _connectivity;
  bool _running = false;

  @override
  SyncState build() {
    final user = ref.watch(authControllerProvider).valueOrNull;
    _connectivity?.cancel();
    if (user == null) {
      return const SyncState();
    }

    _connectivity = Connectivity().onConnectivityChanged.listen((results) {
      final online = !results.contains(ConnectivityResult.none);
      state = state.copyWith(online: online);
      if (online) {
        syncNow();
      }
    });
    ref.onDispose(() => _connectivity?.cancel());

    Future<void>.microtask(() async {
      await refreshPending();
      final results = await Connectivity().checkConnectivity();
      final online = !results.contains(ConnectivityResult.none);
      state = state.copyWith(online: online);
      if (online) await syncNow();
    });

    return const SyncState();
  }

  Future<void> refreshPending() async {
    final user = ref.read(authControllerProvider).valueOrNull;
    if (user == null) return;
    final items = await ref.read(queueRepositoryProvider).pending(user.id);
    state = state.copyWith(pendingCount: items.length, items: items);
  }

  Future<void> queueReservation(Map<String, dynamic> payload) async {
    final user = ref.read(authControllerProvider).valueOrNull;
    if (user == null) return;
    final clientRequestId = payload['client_request_id']?.toString() ?? '';
    if (clientRequestId.isEmpty) {
      throw StateError(
        'A client_request_id is required to queue a reservation.',
      );
    }
    await ref
        .read(queueRepositoryProvider)
        .enqueueCreate(
          ownerId: user.id,
          payload: payload,
          clientRequestId: clientRequestId,
        );
    await refreshPending();
    final results = await Connectivity().checkConnectivity();
    if (!results.contains(ConnectivityResult.none)) {
      await syncNow();
    }
  }

  /// Single-writer sync. Only reservation creates can ever be queued.
  Future<void> syncNow() async {
    if (_running) return;
    final user = ref.read(authControllerProvider).valueOrNull;
    if (user == null) return;

    final queue = ref.read(queueRepositoryProvider);
    final items = await queue.pending(user.id);
    if (items.isEmpty) {
      state = state.copyWith(
        pendingCount: 0,
        items: const [],
        syncing: false,
        clearMessage: true,
      );
      return;
    }

    _running = true;
    state = state.copyWith(
      syncing: true,
      pendingCount: items.length,
      items: items,
    );

    var synced = 0;
    var failed = 0;
    var retryable = 0;
    for (final item in items) {
      if (item.status == 'FAILED') continue;
      await queue.markSyncing(item.id);
      try {
        final created = await ref
            .read(reservationRepositoryProvider)
            .createReservation(item.payload);
        await queue.markSynced(item.id, user.id, reference: created.reference);
        synced++;
        ref.invalidate(reservationDetailProvider(created.id));
      } on ApiException catch (error) {
        final isRetryable =
            error.status == 0 || error.status == 429 || error.status >= 500;
        await queue.markFailure(
          item.id,
          user.id,
          retryable: isRetryable,
          error: error.message,
          attempts: item.attempts + 1,
        );
        if (isRetryable) {
          retryable++;
        } else {
          failed++;
        }
        if (error.status == 401 || error.status == 403) break;
      } catch (error) {
        await queue.markFailure(
          item.id,
          user.id,
          retryable: true,
          error: '$error',
          attempts: item.attempts + 1,
        );
        retryable++;
      }
    }

    final remaining = await queue.pending(user.id);
    final message = synced > 0
        ? '$synced reservation${synced == 1 ? '' : 's'} synchronized.'
        : failed > 0
        ? '$failed queued reservation${failed == 1 ? '' : 's'} need attention.'
        : retryable > 0
        ? 'Cannot sync yet. Your reservation is still saved on this device.'
        : null;

    state = SyncState(
      syncing: false,
      pendingCount: remaining.where((item) => item.status != 'FAILED').length,
      items: remaining,
      message: message,
      online: state.online,
      lastSync: DateTime.now(),
    );
    ref.invalidate(reservationsProvider);
    ref.invalidate(dashboardProvider);
  }
}
