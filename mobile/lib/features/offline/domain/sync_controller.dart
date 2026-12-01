import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/logging/debug_log.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/network/connectivity_service.dart';
import '../../../shared/providers.dart';
import '../../auth/presentation/auth_controller.dart';
import '../data/queue_repository.dart';
import 'sync_backoff.dart';

class SyncState {
  const SyncState({
    this.syncing = false,
    this.pendingCount = 0,
    this.failedCount = 0,
    this.items = const [],
    this.message,
    this.online = true,
    this.backendReachable = true,
    this.lastSync,
    this.lastError,
    this.nextRetryAt,
  });

  final bool syncing;

  /// Drafts still waiting for the server (PENDING or SYNCING).
  final int pendingCount;

  /// Operations the server rejected permanently. They are kept for the user
  /// and are never retried automatically.
  final int failedCount;

  final List<QueueItem> items;
  final String? message;

  /// Internet reachability reported by the platform.
  final bool online;

  /// Result of the last `/health/` probe. Connectivity alone is never enough.
  final bool backendReachable;

  final DateTime? lastSync;
  final String? lastError;
  final DateTime? nextRetryAt;

  bool get offline => !online;
  bool get backendDown => online && !backendReachable;
  bool get hasPending => pendingCount > 0;
  bool get needsAttention => failedCount > 0;
  bool get isBusy => syncing;

  SyncState copyWith({
    bool? syncing,
    int? pendingCount,
    int? failedCount,
    List<QueueItem>? items,
    String? message,
    bool? online,
    bool? backendReachable,
    DateTime? lastSync,
    String? lastError,
    DateTime? nextRetryAt,
    bool clearMessage = false,
    bool clearError = false,
    bool clearNextRetry = false,
  }) => SyncState(
    syncing: syncing ?? this.syncing,
    pendingCount: pendingCount ?? this.pendingCount,
    failedCount: failedCount ?? this.failedCount,
    items: items ?? this.items,
    message: clearMessage ? null : (message ?? this.message),
    online: online ?? this.online,
    backendReachable: backendReachable ?? this.backendReachable,
    lastSync: lastSync ?? this.lastSync,
    lastError: clearError ? null : (lastError ?? this.lastError),
    nextRetryAt: clearNextRetry ? null : (nextRetryAt ?? this.nextRetryAt),
  );
}

final syncControllerProvider = NotifierProvider<SyncController, SyncState>(
  SyncController.new,
);

/// Central writer for the offline queue.
///
/// Only authenticated reservation creation can be queued. Approvals, edits,
/// check-ins, payments, public submissions and availability-sensitive actions
/// always require the server and are never fabricated locally.
class SyncController extends Notifier<SyncState> {
  Future<void>? _current;
  Timer? _timer;
  StreamSubscription<bool>? _connectivity;
  Future<void> _ready = Future<void>.value();

  /// Resolves once startup recovery has run. Useful for tests.
  Future<void> get ready => _ready;

  @override
  SyncState build() {
    final user = ref.watch(authControllerProvider).valueOrNull;
    // A rebuild means a new session (login, logout or account switch). Do not
    // let a manual trigger for the new account reuse the previous account's
    // in-flight future; that run is guarded by its owner id below.
    _current = null;
    _timer?.cancel();
    _timer = null;
    _connectivity?.cancel();
    _connectivity = null;
    if (user == null) {
      return const SyncState();
    }

    final connectivity = ref.watch(connectivityServiceProvider);
    _connectivity = connectivity.onlineChanges.listen((online) {
      state = state.copyWith(online: online);
      if (online) {
        unawaited(syncNow());
      }
    });
    ref.onDispose(() {
      _connectivity?.cancel();
      _timer?.cancel();
      _timer = null;
    });

    _ready = _bootstrap(user.id, connectivity);
    return const SyncState();
  }

  Future<void> _bootstrap(int ownerId, ConnectivityService connectivity) async {
    final queue = ref.read(queueRepositoryProvider);
    try {
      // A process killed mid-request leaves SYNCING rows behind. They become
      // retryable again instead of being stranded forever.
      final recovered = await queue.recoverInterrupted(ownerId);
      final lastSync = await queue.lastSync(ownerId);
      final lastError = await queue.lastError(ownerId);
      final online = await connectivity.isOnline();
      if (!_isCurrentOwner(ownerId)) return;
      state = state.copyWith(
        online: online,
        lastSync: lastSync,
        lastError: lastError,
      );
      await refreshPending();
      if (!_isCurrentOwner(ownerId)) return;
      if (recovered > 0) {
        await queue.log(
          ownerId,
          'Recovered $recovered interrupted sync item(s).',
        );
      }
      if (online && state.pendingCount > 0) {
        unawaited(syncNow());
      }
    } catch (_) {
      // Offline startup must never fail because the local queue could not be
      // read; the next trigger retries it.
    }
  }

  Future<void> refreshPending() async {
    final user = ref.read(authControllerProvider).valueOrNull;
    if (user == null) return;
    final items = await ref.read(queueRepositoryProvider).pending(user.id);
    _publish(items);
  }

  void _publish(List<QueueItem> items) {
    final failed = items.where((item) => item.isFailed).length;
    final pending = items.where((item) => !item.isFailed).length;
    DateTime? next;
    for (final item in items) {
      if (item.isFailed || item.nextAttemptAt == null) continue;
      if (next == null || item.nextAttemptAt!.isBefore(next)) {
        next = item.nextAttemptAt;
      }
    }
    state = state.copyWith(
      items: items,
      pendingCount: pending,
      failedCount: failed,
      nextRetryAt: next,
      clearNextRetry: next == null,
    );
  }

  /// Saves an authenticated reservation draft locally and schedules a sync.
  /// The same `client_request_id` is reused on every retry, so the backend's
  /// idempotency key prevents duplicate reservations.
  Future<QueueItem> queueReservation(Map<String, dynamic> payload) async {
    final user = ref.read(authControllerProvider).valueOrNull;
    if (user == null) {
      throw StateError('Sign in before saving a reservation offline.');
    }
    final requested = payload['client_request_id']?.toString().trim() ?? '';
    final clientRequestId = requested.isEmpty ? const Uuid().v4() : requested;
    final stored = <String, dynamic>{
      ...payload,
      'client_request_id': clientRequestId,
      'offline_queued': true,
    };
    final item = await ref
        .read(queueRepositoryProvider)
        .enqueueCreate(
          ownerId: user.id,
          payload: stored,
          clientRequestId: clientRequestId,
        );
    await refreshPending();
    final online = await ref.read(connectivityServiceProvider).isOnline();
    state = state.copyWith(online: online);
    if (online) {
      unawaited(syncNow());
    }
    return item;
  }

  /// Edits a draft that has never been accepted by the server. The idempotency
  /// key is preserved.
  Future<void> updateDraft(int id, Map<String, dynamic> payload) async {
    final user = ref.read(authControllerProvider).valueOrNull;
    if (user == null) return;
    final item = state.items.where((item) => item.id == id).firstOrNull;
    if (item == null) return;
    final merged = <String, dynamic>{
      ...payload,
      'client_request_id': item.clientRequestId,
      'offline_queued': true,
    };
    await ref.read(queueRepositoryProvider).updateDraft(id, user.id, merged);
    await refreshPending();
  }

  /// Deletes a local-only draft. It never touches a server-owned reservation.
  Future<void> discardDraft(int id) async {
    final user = ref.read(authControllerProvider).valueOrNull;
    if (user == null) return;
    await ref.read(queueRepositoryProvider).discardDraft(id, user.id);
    await refreshPending();
  }

  /// Explicit user action; permanent failures are otherwise never retried.
  Future<void> retryFailed() async {
    final user = ref.read(authControllerProvider).valueOrNull;
    if (user == null) return;
    await ref.read(queueRepositoryProvider).requeueFailed(user.id);
    await refreshPending();
    await syncNow(force: true);
  }

  Future<void> syncNow({bool force = false}) {
    final running = _current;
    if (running != null) return running;
    final run = _sync(force: force).catchError((
      Object error,
      StackTrace stackTrace,
    ) {
      // A local database failure must not become an unhandled async error in
      // the UI or the background task. The queue is untouched, so the next
      // trigger retries it.
      httpLog(
        'Synchronization stopped unexpectedly',
        error: error,
        stackTrace: stackTrace,
      );
    });
    late final Future<void> tracked;
    tracked = run.whenComplete(() {
      if (identical(_current, tracked)) _current = null;
    });
    _current = tracked;
    return tracked;
  }

  Future<void> _sync({required bool force}) async {
    final user = ref.read(authControllerProvider).valueOrNull;
    if (user == null) return;

    final queue = ref.read(queueRepositoryProvider);
    final connectivity = ref.read(connectivityServiceProvider);
    final api = ref.read(apiClientProvider);

    var items = await queue.pending(user.id);
    if (!_isCurrentOwner(user.id)) return;
    _publish(items);
    final actionable = items.where((item) => !item.isFailed).toList();
    if (actionable.isEmpty) {
      state = state.copyWith(syncing: false, clearMessage: true);
      return;
    }

    state = state.copyWith(syncing: true, clearMessage: true, clearError: true);
    try {
      final online = await connectivity.isOnline();
      state = state.copyWith(online: online);
      if (!online) {
        await _recordFailure(
          queue,
          user.id,
          'No internet connection. Your draft stays on this device.',
        );
        return;
      }

      // Connectivity is not availability: Django may be down while Wi-Fi is up.
      final reachable = await api.health();
      state = state.copyWith(backendReachable: reachable);
      if (!reachable) {
        await _recordFailure(
          queue,
          user.id,
          'The GSO Reserve server is unreachable. Your draft stays on this '
          'device and will retry automatically.',
        );
        return;
      }

      var synced = 0;
      var deferredClaim = false;
      final now = DateTime.now();
      for (final item in actionable) {
        if (!force &&
            item.nextAttemptAt != null &&
            item.nextAttemptAt!.isAfter(now)) {
          continue;
        }
        // Atomic claim: a second trigger can never send the same operation.
        if (!await queue.claim(item.id)) {
          // Another isolate (for example WorkManager) holds the claim, or a
          // previous process died before releasing it. Do not send twice; make
          // sure a retry is scheduled instead of stranding the draft.
          deferredClaim = true;
          continue;
        }

        final payload = <String, dynamic>{
          ...item.payload,
          'client_request_id': item.clientRequestId,
          'offline_queued': true,
        };
        final attempts = item.attempts + 1;
        try {
          final created = await ref
              .read(reservationRepositoryProvider)
              .createReservation(payload);
          await queue.markSynced(
            item.id,
            user.id,
            reference: created.reference,
          );
          synced++;
        } on ApiException catch (error) {
          final retryable =
              error.isNetwork || error.status == 429 || error.status >= 500;
          final authFailure = error.status == 401 || error.status == 403;
          await queue.markFailure(
            item.id,
            user.id,
            // A 401 usually means the session needs to be re-established; keep
            // the draft rather than calling it a permanent failure.
            retryable: retryable || error.status == 401,
            error: error.message,
            attempts: attempts,
            nextAttemptAt: retryable
                ? DateTime.now().add(retryDelayForAttempt(attempts))
                : null,
          );
          await queue.setLastError(user.id, error.message);
          if (authFailure) break;
        } catch (error) {
          await queue.markFailure(
            item.id,
            user.id,
            retryable: true,
            error: '$error',
            attempts: attempts,
            nextAttemptAt: DateTime.now().add(retryDelayForAttempt(attempts)),
          );
          await queue.setLastError(user.id, '$error');
        }
      }

      if (synced > 0) {
        await queue.setLastSync(user.id, DateTime.now());
        await queue.setLastError(user.id, null);
        // Only refresh providers that are currently on screen. Invalidating an
        // unmounted provider would mount it and start an unwanted request.
        ref.read(syncRevisionProvider.notifier).state++;
      }

      items = await queue.pending(user.id);
      if (!_isCurrentOwner(user.id)) return;
      _publish(items);
      final pendingAfter = items.where((item) => !item.isFailed).length;
      final failedAfter = items.where((item) => item.isFailed).length;
      final message = synced > 0
          ? '$synced draft${synced == 1 ? '' : 's'} synchronized.'
          : failedAfter > 0
          ? '$failedAfter draft${failedAfter == 1 ? '' : 's'} need attention.'
          : pendingAfter > 0
          ? 'Cannot sync yet. Your draft is still saved on this device.'
          : null;
      final fallbackRetry = deferredClaim
          ? DateTime.now().add(const Duration(minutes: 5))
          : null;
      state = state.copyWith(
        syncing: false,
        message: message,
        lastSync: synced > 0 ? DateTime.now() : state.lastSync,
        backendReachable: true,
        nextRetryAt: _earliestRetry(items) ?? fallbackRetry,
      );
      _scheduleRetry(
        items,
        fallback: deferredClaim ? const Duration(minutes: 5) : null,
      );
    } finally {
      try {
        if (state.syncing && _isCurrentOwner(user.id)) {
          state = state.copyWith(syncing: false);
        }
      } catch (_) {
        // The provider was disposed mid-sync (for example on logout). The
        // queue state is already persisted, so the next session resumes it.
      }
    }
  }

  Future<void> _recordFailure(
    QueueRepository queue,
    int ownerId,
    String message,
  ) async {
    await queue.setLastError(ownerId, message);
    if (!_isCurrentOwner(ownerId)) return;
    final items = await queue.pending(ownerId);
    if (!_isCurrentOwner(ownerId)) return;
    _publish(items);
    state = state.copyWith(
      syncing: false,
      lastError: message,
      message: message,
      nextRetryAt:
          _earliestRetry(items) ?? DateTime.now().add(retryDelayForAttempt(1)),
    );
    _scheduleRetry(items, fallback: const Duration(seconds: 45));
  }

  /// Async work from a previous session must never publish counts or draft
  /// payloads into the state of the account that is now signed in.
  bool _isCurrentOwner(int ownerId) {
    try {
      return ref.read(authControllerProvider).valueOrNull?.id == ownerId;
    } catch (_) {
      return false;
    }
  }

  DateTime? _earliestRetry(List<QueueItem> items) {
    DateTime? next;
    for (final item in items) {
      if (item.isFailed || item.nextAttemptAt == null) continue;
      if (next == null || item.nextAttemptAt!.isBefore(next)) {
        next = item.nextAttemptAt;
      }
    }
    return next;
  }

  void _scheduleRetry(List<QueueItem> items, {Duration? fallback}) {
    _timer?.cancel();
    final earliest = _earliestRetry(items);
    final next =
        earliest ?? (fallback == null ? null : DateTime.now().add(fallback));
    if (next == null) return;
    var delay = next.difference(DateTime.now());
    if (delay.isNegative) delay = Duration.zero;
    // Wake periodically so a recovered backend is noticed even when a long
    // backoff is still pending.
    const ceiling = Duration(minutes: 15);
    if (delay > ceiling) delay = ceiling;
    _timer = Timer(delay + const Duration(seconds: 1), () {
      unawaited(syncNow());
    });
  }
}
