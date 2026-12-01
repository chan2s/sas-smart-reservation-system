import 'dart:convert';

import '../data/app_database.dart';

class QueueItem {
  const QueueItem({
    required this.id,
    required this.status,
    required this.clientRequestId,
    required this.payload,
    required this.attempts,
    required this.lastError,
    required this.createdAt,
    this.nextAttemptAt,
    this.lastAttemptAt,
  });

  final int id;
  final String status;
  final String clientRequestId;
  final Map<String, dynamic> payload;
  final int attempts;
  final String? lastError;
  final DateTime createdAt;
  final DateTime? nextAttemptAt;
  final DateTime? lastAttemptAt;

  bool get isFailed => status == 'FAILED';
  bool get isSyncing => status == 'SYNCING';

  /// A draft exists only on this device and has never been confirmed by the
  /// server. It must never be rendered as an official reservation.
  bool get isLocalDraft => status != 'SYNCED';

  factory QueueItem.fromRow(PendingOperationRow row) => QueueItem(
    id: row.id,
    status: row.status,
    clientRequestId: row.clientRequestId,
    payload: _decodePayload(row.payload),
    attempts: row.attempts,
    lastError: row.lastError,
    createdAt: row.createdAt,
    nextAttemptAt: row.nextAttemptAt,
    lastAttemptAt: row.lastAttemptAt,
  );

  /// A corrupt row must not make the whole queue unreadable. It surfaces as an
  /// empty payload, is sent, and is rejected by the server like any other
  /// invalid draft.
  static Map<String, dynamic> _decodePayload(String payload) {
    try {
      final decoded = jsonDecode(payload);
      return decoded is Map<String, dynamic> ? decoded : const {};
    } catch (_) {
      return const {};
    }
  }
}

/// The only queueable write is an authenticated reservation create.
///
/// It is safe because the endpoint accepts `client_request_id`. Public
/// submissions, approvals, edits, payments and check-ins are never queued.
class QueueRepository {
  QueueRepository(this.db);

  static const kindReservationCreate = 'reservation.create';

  final AppDatabase db;

  /// Stores a local draft exactly once per `clientRequestId`. A repeated
  /// attempt (double tap, app restart) updates the existing draft instead of
  /// creating a second one.
  Future<QueueItem> enqueueCreate({
    required int ownerId,
    required Map<String, dynamic> payload,
    required String clientRequestId,
  }) async {
    final existing = await db.findOperation(ownerId, clientRequestId);
    if (existing != null) {
      return QueueItem.fromRow(existing);
    }
    final id = await db.insertOperation(
      ownerId: ownerId,
      kind: kindReservationCreate,
      payload: jsonEncode(payload),
      clientRequestId: clientRequestId,
      now: DateTime.now(),
    );
    await db.log(ownerId, 'Reservation saved on this device for sync.');
    final row = await db.findOperation(ownerId, clientRequestId);
    return QueueItem.fromRow(row ?? _placeholder(id, ownerId, payload));
  }

  Future<List<QueueItem>> pending(int ownerId) async {
    final rows = await db.pendingForOwner(ownerId);
    return rows.map(QueueItem.fromRow).toList();
  }

  Future<Map<String, int>> counts(int ownerId) => db.operationCounts(ownerId);

  Future<bool> claim(int id) => db.claimOperation(id, DateTime.now());

  Future<void> markSynced(int id, int ownerId, {String? reference}) async {
    await db.updateOperation(
      id,
      status: 'SYNCED',
      attempts: 0,
      clearNextAttempt: true,
      now: DateTime.now(),
    );
    await db.log(
      ownerId,
      reference == null
          ? 'Queued reservation synchronized.'
          : 'Queued reservation $reference synchronized.',
    );
  }

  Future<void> markFailure(
    int id,
    int ownerId, {
    required bool retryable,
    required String error,
    required int attempts,
    DateTime? nextAttemptAt,
  }) async {
    await db.updateOperation(
      id,
      status: retryable ? 'PENDING' : 'FAILED',
      lastError: error,
      attempts: attempts,
      nextAttemptAt: nextAttemptAt,
      clearNextAttempt: !retryable,
      now: DateTime.now(),
    );
    await db.log(
      ownerId,
      retryable
          ? 'Queued reservation could not sync; will retry. $error'
          : 'Queued reservation needs attention. $error',
      level: retryable ? 'info' : 'error',
    );
  }

  /// Edits a draft that has never been accepted by the server.
  Future<void> updateDraft(
    int id,
    int ownerId,
    Map<String, dynamic> payload,
  ) async {
    await db.updateOperationPayload(
      id,
      jsonEncode(payload),
      now: DateTime.now(),
    );
    await db.log(ownerId, 'Local reservation draft updated.');
  }

  /// Removes a local-only draft. Server-owned reservations are deleted through
  /// the API, never through this queue.
  Future<void> discardDraft(int id, int ownerId) async {
    await db.deleteOperation(id, ownerId);
    await db.log(ownerId, 'Local reservation draft discarded.');
  }

  Future<void> requeueFailed(int ownerId) async {
    await db.requeueFailed(ownerId);
    await db.log(ownerId, 'Failed reservation drafts queued for another try.');
  }

  Future<int> recoverInterrupted(int ownerId) =>
      db.resetInterruptedOperations(ownerId);

  Future<List<SyncLogEntry>> logs(int ownerId) => db.recentLogs(ownerId);

  Future<void> log(int ownerId, String message, {String level = 'info'}) =>
      db.log(ownerId, message, level: level);

  // --- Persisted sync metadata ---------------------------------------------

  Future<DateTime?> lastSync(int ownerId) async {
    final raw = await db.metadata('sync:last_success:$ownerId');
    return raw == null ? null : DateTime.tryParse(raw);
  }

  Future<void> setLastSync(int ownerId, DateTime value) =>
      db.setMetadata('sync:last_success:$ownerId', value.toIso8601String());

  Future<String?> lastError(int ownerId) =>
      db.metadata('sync:last_error:$ownerId');

  Future<void> setLastError(int ownerId, String? value) {
    if (value == null || value.isEmpty) {
      return db.removeMetadata('sync:last_error:$ownerId');
    }
    return db.setMetadata('sync:last_error:$ownerId', value);
  }

  PendingOperationRow _placeholder(
    int id,
    int ownerId,
    Map<String, dynamic> payload,
  ) => PendingOperationRow(
    id: id,
    ownerId: ownerId,
    kind: kindReservationCreate,
    payload: jsonEncode(payload),
    clientRequestId: payload['client_request_id']?.toString() ?? '',
    status: 'PENDING',
    attempts: 0,
    lastError: null,
    createdAt: DateTime.now(),
    updatedAt: DateTime.now(),
  );
}
