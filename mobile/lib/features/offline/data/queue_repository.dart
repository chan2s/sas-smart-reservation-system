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
  });

  final int id;
  final String status;
  final String clientRequestId;
  final Map<String, dynamic> payload;
  final int attempts;
  final String? lastError;
  final DateTime createdAt;

  factory QueueItem.fromRow(PendingOperationRow row) => QueueItem(
    id: row.id,
    status: row.status,
    clientRequestId: row.clientRequestId,
    payload: jsonDecode(row.payload) as Map<String, dynamic>,
    attempts: row.attempts,
    lastError: row.lastError,
    createdAt: row.createdAt,
  );
}

/// The only queueable write is an authenticated reservation create.
///
/// It is safe because the endpoint accepts `client_request_id`. Public
/// submissions, approvals, edits, payments and check-ins are never queued.
class QueueRepository {
  QueueRepository(this.db);

  static const kindReservationCreate = 'reservation.create';

  final AppDatabase db;

  Future<void> enqueueCreate({
    required int ownerId,
    required Map<String, dynamic> payload,
    required String clientRequestId,
  }) async {
    final existing = await db.findOperation(ownerId, clientRequestId);
    if (existing != null) return;
    await db.insertOperation(
      ownerId: ownerId,
      kind: kindReservationCreate,
      payload: jsonEncode(payload),
      clientRequestId: clientRequestId,
      now: DateTime.now(),
    );
    await db.log(ownerId, 'Reservation queued for synchronization.');
  }

  Future<List<QueueItem>> pending(int ownerId) async {
    final rows = await db.pendingForOwner(ownerId);
    return rows.map(QueueItem.fromRow).toList();
  }

  Future<void> markSyncing(int id) => db.updateOperation(
    id,
    status: 'SYNCING',
    attempts: 1,
    now: DateTime.now(),
  );

  Future<void> markSynced(int id, int ownerId, {String? reference}) async {
    await db.updateOperation(id, status: 'SYNCED', now: DateTime.now());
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
  }) async {
    await db.updateOperation(
      id,
      status: retryable ? 'PENDING' : 'FAILED',
      lastError: error,
      attempts: attempts,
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

  Future<List<SyncLogEntry>> logs(int ownerId) => db.recentLogs(ownerId);

  Future<void> log(int ownerId, String message, {String level = 'info'}) =>
      db.log(ownerId, message, level: level);
}
