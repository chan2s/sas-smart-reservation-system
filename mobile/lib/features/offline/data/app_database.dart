import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

part 'app_database.g.dart';

/// Device cache and offline queue.
///
/// Drift is never a source of truth: successful server reads only, scoped by
/// owner where the data is account-specific, with explicit freshness stamps.
/// Tokens, passwords and OTPs are never written here.

/// Shared reference data (safe to keep across accounts).
@TableIndex(name: 'idx_cached_facilities_fetched', columns: {#fetchedAt})
class CachedFacilities extends Table {
  IntColumn get id => integer()();
  TextColumn get payload => text()();
  DateTimeColumn get fetchedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex(name: 'idx_cached_equipment_fetched', columns: {#fetchedAt})
class CachedEquipment extends Table {
  IntColumn get id => integer()();
  TextColumn get payload => text()();
  DateTimeColumn get fetchedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Organizations carry staff-only contact details, so this cache is scoped to
/// the account that was authorized to read them.
@TableIndex(
  name: 'idx_cached_organizations_owner_fetched',
  columns: {#ownerId, #fetchedAt},
)
class CachedOrganizations extends Table {
  IntColumn get ownerId => integer()();
  IntColumn get id => integer()();
  TextColumn get payload => text()();
  DateTimeColumn get fetchedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {ownerId, id};
}

/// Server-owned reservations. `ownerId` is the signed-in account that was
/// authorized to read the row, so two accounts can never see each other's
/// cache even when a staff member can read the same server record.
@TableIndex(
  name: 'idx_cached_reservations_owner_status',
  columns: {#ownerId, #status},
)
@TableIndex(
  name: 'idx_cached_reservations_owner_date',
  columns: {#ownerId, #date},
)
class CachedReservations extends Table {
  IntColumn get ownerId => integer()();
  IntColumn get id => integer()();
  TextColumn get status => text().withDefault(const Constant(''))();
  TextColumn get date => text().withDefault(const Constant(''))();
  TextColumn get payload => text()();
  DateTimeColumn get fetchedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {ownerId, id};
}

/// Query-shaped responses that are not single entities (filtered/paginated
/// reservation lists, dashboard summaries, notification pages, …).
class CachedSnapshots extends Table {
  IntColumn get ownerId => integer()();
  TextColumn get cacheKey => text()();
  TextColumn get payload => text()();
  DateTimeColumn get fetchedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {ownerId, cacheKey};
}

class CachedProfiles extends Table {
  IntColumn get ownerId => integer()();
  TextColumn get payload => text()();
  DateTimeColumn get fetchedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {ownerId};
}

/// One row per queued write. Only authenticated reservation creation is ever
/// queued; `clientRequestId` is the backend idempotency key and is unique per
/// owner so a retry can never create a duplicate reservation.
@TableIndex(
  name: 'idx_pending_operations_owner_status',
  columns: {#ownerId, #status},
)
@TableIndex(
  name: 'idx_pending_operations_client_request',
  columns: {#ownerId, #clientRequestId},
  unique: true,
)
class PendingOperations extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get ownerId => integer()();
  TextColumn get kind => text()();
  TextColumn get payload => text()();
  TextColumn get clientRequestId => text()();
  TextColumn get status => text().withDefault(const Constant('PENDING'))();
  IntColumn get attempts => integer().withDefault(const Constant(0))();
  DateTimeColumn get nextAttemptAt => dateTime().nullable()();
  DateTimeColumn get lastAttemptAt => dateTime().nullable()();
  TextColumn get lastError => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
}

class SyncLogEntries extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get ownerId => integer()();
  TextColumn get message => text()();
  TextColumn get level => text().withDefault(const Constant('info'))();
  DateTimeColumn get createdAt => dateTime()();
}

class AppMetadata extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

class SnapshotRow {
  const SnapshotRow({required this.payload, required this.fetchedAt});

  final String payload;
  final DateTime fetchedAt;
}

class CachedEntityRow {
  const CachedEntityRow({
    required this.id,
    required this.payload,
    required this.fetchedAt,
  });

  final int id;
  final String payload;
  final DateTime fetchedAt;
}

class CachedReservationRow {
  const CachedReservationRow({
    required this.id,
    required this.status,
    required this.date,
    required this.payload,
    required this.fetchedAt,
  });

  final int id;
  final String status;
  final String date;
  final String payload;
  final DateTime fetchedAt;
}

class PendingOperationRow {
  const PendingOperationRow({
    required this.id,
    required this.ownerId,
    required this.kind,
    required this.payload,
    required this.clientRequestId,
    required this.status,
    required this.attempts,
    required this.lastError,
    required this.createdAt,
    required this.updatedAt,
    this.nextAttemptAt,
    this.lastAttemptAt,
  });

  final int id;
  final int ownerId;
  final String kind;
  final String payload;
  final String clientRequestId;
  final String status;
  final int attempts;
  final String? lastError;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? nextAttemptAt;
  final DateTime? lastAttemptAt;

  bool get isRetryable =>
      status == 'PENDING' || status == 'SYNCING' || status == 'FAILED';
  bool get isFailed => status == 'FAILED';
}

@DriftDatabase(
  tables: [
    CachedFacilities,
    CachedEquipment,
    CachedOrganizations,
    CachedReservations,
    CachedSnapshots,
    CachedProfiles,
    PendingOperations,
    SyncLogEntries,
    AppMetadata,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  AppDatabase.memory() : super(NativeDatabase.memory());

  @override
  int get schemaVersion => 2;

  /// Existing v1 installations keep their snapshots, profiles and queue.
  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await _ensureIndexes();
    },
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await m.createTable(cachedFacilities);
        await m.createTable(cachedEquipment);
        await m.createTable(cachedOrganizations);
        await m.createTable(cachedReservations);
        await m.addColumn(pendingOperations, pendingOperations.nextAttemptAt);
        await m.addColumn(pendingOperations, pendingOperations.lastAttemptAt);
        // A unique idempotency key can only be enforced if the pre-existing
        // queue did not already contain a duplicate. Keep the oldest row.
        await customStatement(
          'DELETE FROM pending_operations WHERE id NOT IN ('
          'SELECT MIN(id) FROM pending_operations '
          'GROUP BY owner_id, client_request_id)',
        );
        await _ensureIndexes();
      }
    },
    beforeOpen: (details) async {
      // Enforce the constraints even when a platform SQLite build ignores
      // them by default, and make sure a database restored from a backup has
      // the indexes the query planner relies on.
      await customStatement('PRAGMA foreign_keys = ON');
      if (details.wasCreated) return;
      await _ensureIndexes();
    },
  );

  Future<void> _ensureIndexes() async {
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_cached_facilities_fetched '
      'ON cached_facilities (fetched_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_cached_equipment_fetched '
      'ON cached_equipment (fetched_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_cached_organizations_owner_fetched '
      'ON cached_organizations (owner_id, fetched_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_cached_reservations_owner_status '
      'ON cached_reservations (owner_id, status)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_cached_reservations_owner_date '
      'ON cached_reservations (owner_id, date)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_pending_operations_owner_status '
      'ON pending_operations (owner_id, status)',
    );
    await customStatement(
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_pending_operations_client_request '
      'ON pending_operations (owner_id, client_request_id)',
    );
  }

  // --- Shared reference data ------------------------------------------------

  Future<void> replaceFacilities(
    List<CachedEntityRow> rows,
    DateTime now,
  ) async {
    await transaction(() async {
      await delete(cachedFacilities).go();
      await batch(
        (b) => b.insertAll(cachedFacilities, [
          for (final row in rows)
            CachedFacilitiesCompanion.insert(
              id: Value(row.id),
              payload: row.payload,
              fetchedAt: now,
            ),
        ]),
      );
    });
  }

  Future<List<CachedEntityRow>> readFacilities() async {
    final rows = await select(cachedFacilities).get();
    return [
      for (final row in rows)
        CachedEntityRow(
          id: row.id,
          payload: row.payload,
          fetchedAt: row.fetchedAt,
        ),
    ];
  }

  Future<void> upsertFacility(CachedEntityRow row, DateTime now) {
    return into(cachedFacilities).insertOnConflictUpdate(
      CachedFacilitiesCompanion.insert(
        id: Value(row.id),
        payload: row.payload,
        fetchedAt: now,
      ),
    );
  }

  Future<CachedEntityRow?> readFacility(int id) async {
    final row = await (select(
      cachedFacilities,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) return null;
    return CachedEntityRow(
      id: row.id,
      payload: row.payload,
      fetchedAt: row.fetchedAt,
    );
  }

  Future<void> replaceEquipment(
    List<CachedEntityRow> rows,
    DateTime now,
  ) async {
    await transaction(() async {
      await delete(cachedEquipment).go();
      await batch(
        (b) => b.insertAll(cachedEquipment, [
          for (final row in rows)
            CachedEquipmentCompanion.insert(
              id: Value(row.id),
              payload: row.payload,
              fetchedAt: now,
            ),
        ]),
      );
    });
  }

  Future<List<CachedEntityRow>> readEquipment() async {
    final rows = await select(cachedEquipment).get();
    return [
      for (final row in rows)
        CachedEntityRow(
          id: row.id,
          payload: row.payload,
          fetchedAt: row.fetchedAt,
        ),
    ];
  }

  Future<void> upsertEquipment(CachedEntityRow row, DateTime now) {
    return into(cachedEquipment).insertOnConflictUpdate(
      CachedEquipmentCompanion.insert(
        id: Value(row.id),
        payload: row.payload,
        fetchedAt: now,
      ),
    );
  }

  Future<CachedEntityRow?> readEquipmentItem(int id) async {
    final row = await (select(
      cachedEquipment,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) return null;
    return CachedEntityRow(
      id: row.id,
      payload: row.payload,
      fetchedAt: row.fetchedAt,
    );
  }

  /// Organization lists are filtered/paginated, so rows are upserted instead of
  /// replacing the account's previously cached records.
  Future<void> upsertOrganizations(
    int ownerId,
    List<CachedEntityRow> rows,
    DateTime now,
  ) async {
    if (rows.isEmpty) return;
    await batch(
      (b) => b.insertAllOnConflictUpdate(cachedOrganizations, [
        for (final row in rows)
          CachedOrganizationsCompanion.insert(
            ownerId: ownerId,
            id: row.id,
            payload: row.payload,
            fetchedAt: now,
          ),
      ]),
    );
  }

  Future<List<CachedEntityRow>> readOrganizations(int ownerId) async {
    final rows = await (select(
      cachedOrganizations,
    )..where((t) => t.ownerId.equals(ownerId))).get();
    return [
      for (final row in rows)
        CachedEntityRow(
          id: row.id,
          payload: row.payload,
          fetchedAt: row.fetchedAt,
        ),
    ];
  }

  Future<CachedEntityRow?> readOrganization(int ownerId, int id) async {
    final row =
        await (select(cachedOrganizations)
              ..where((t) => t.ownerId.equals(ownerId) & t.id.equals(id)))
            .getSingleOrNull();
    if (row == null) return null;
    return CachedEntityRow(
      id: row.id,
      payload: row.payload,
      fetchedAt: row.fetchedAt,
    );
  }

  // --- Account-scoped reservations -----------------------------------------

  Future<void> upsertReservations(
    int ownerId,
    List<({int id, String status, String date, String payload})> rows,
    DateTime now,
  ) async {
    if (rows.isEmpty) return;
    await batch(
      (b) => b.insertAllOnConflictUpdate(cachedReservations, [
        for (final row in rows)
          CachedReservationsCompanion.insert(
            ownerId: ownerId,
            id: row.id,
            status: Value(row.status),
            date: Value(row.date),
            payload: row.payload,
            fetchedAt: now,
          ),
      ]),
    );
  }

  Future<List<CachedReservationRow>> readReservations(
    int ownerId, {
    String? status,
    int limit = 100,
  }) async {
    final query = select(cachedReservations)
      ..where((t) => t.ownerId.equals(ownerId));
    if (status != null && status.isNotEmpty) {
      query.where((t) => t.status.equals(status));
    }
    query
      ..orderBy([(t) => OrderingTerm.desc(t.fetchedAt)])
      ..limit(limit);
    final rows = await query.get();
    return rows
        .map(
          (row) => CachedReservationRow(
            id: row.id,
            status: row.status,
            date: row.date,
            payload: row.payload,
            fetchedAt: row.fetchedAt,
          ),
        )
        .toList();
  }

  Future<CachedReservationRow?> readReservation(int ownerId, int id) async {
    final row =
        await (select(cachedReservations)
              ..where((t) => t.ownerId.equals(ownerId) & t.id.equals(id)))
            .getSingleOrNull();
    if (row == null) return null;
    return CachedReservationRow(
      id: row.id,
      status: row.status,
      date: row.date,
      payload: row.payload,
      fetchedAt: row.fetchedAt,
    );
  }

  Future<void> deleteReservation(int ownerId, int id) {
    return (delete(
      cachedReservations,
    )..where((t) => t.ownerId.equals(ownerId) & t.id.equals(id))).go();
  }

  // --- Query snapshots ------------------------------------------------------

  Future<void> writeSnapshot(
    int ownerId,
    String key,
    String payload,
    DateTime fetchedAt,
  ) {
    return into(cachedSnapshots).insertOnConflictUpdate(
      CachedSnapshotsCompanion.insert(
        ownerId: ownerId,
        cacheKey: key,
        payload: payload,
        fetchedAt: fetchedAt,
      ),
    );
  }

  Future<SnapshotRow?> readSnapshot(int ownerId, String key) async {
    final row =
        await (select(
              cachedSnapshots,
            )..where((t) => t.ownerId.equals(ownerId) & t.cacheKey.equals(key)))
            .getSingleOrNull();
    if (row == null) return null;
    return SnapshotRow(payload: row.payload, fetchedAt: row.fetchedAt);
  }

  Future<void> deleteSnapshot(int ownerId, String key) {
    return (delete(
      cachedSnapshots,
    )..where((t) => t.ownerId.equals(ownerId) & t.cacheKey.equals(key))).go();
  }

  Future<void> writeProfile(int ownerId, String payload, DateTime fetchedAt) {
    return into(cachedProfiles).insertOnConflictUpdate(
      CachedProfilesCompanion.insert(
        ownerId: Value(ownerId),
        payload: payload,
        fetchedAt: fetchedAt,
      ),
    );
  }

  Future<SnapshotRow?> readProfile(int ownerId) async {
    final row = await (select(
      cachedProfiles,
    )..where((t) => t.ownerId.equals(ownerId))).getSingleOrNull();
    if (row == null) return null;
    return SnapshotRow(payload: row.payload, fetchedAt: row.fetchedAt);
  }

  // --- Queue ----------------------------------------------------------------

  Future<List<PendingOperationRow>> pendingForOwner(int ownerId) async {
    final rows =
        await (select(pendingOperations)
              ..where(
                (t) =>
                    t.ownerId.equals(ownerId) &
                    t.status.isIn(const ['PENDING', 'FAILED', 'SYNCING']),
              )
              ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
            .get();
    return rows.map(_pendingRow).toList();
  }

  Future<Map<String, int>> operationCounts(int ownerId) async {
    final rows = await (select(
      pendingOperations,
    )..where((t) => t.ownerId.equals(ownerId))).get();
    final counts = <String, int>{};
    for (final row in rows) {
      counts[row.status] = (counts[row.status] ?? 0) + 1;
    }
    return counts;
  }

  Future<int> insertOperation({
    required int ownerId,
    required String kind,
    required String payload,
    required String clientRequestId,
    required DateTime now,
  }) {
    return into(pendingOperations).insert(
      PendingOperationsCompanion.insert(
        ownerId: ownerId,
        kind: kind,
        payload: payload,
        clientRequestId: clientRequestId,
        createdAt: now,
        updatedAt: now,
      ),
    );
  }

  Future<void> updateOperation(
    int id, {
    required String status,
    String? lastError,
    int? attempts,
    DateTime? nextAttemptAt,
    bool clearNextAttempt = false,
    required DateTime now,
  }) {
    return (update(pendingOperations)..where((t) => t.id.equals(id))).write(
      PendingOperationsCompanion(
        status: Value(status),
        lastError: Value(lastError),
        attempts: attempts == null ? const Value.absent() : Value(attempts),
        nextAttemptAt: clearNextAttempt
            ? const Value(null)
            : nextAttemptAt == null
            ? const Value.absent()
            : Value(nextAttemptAt),
        updatedAt: Value(now),
      ),
    );
  }

  /// Atomically moves a queued operation from PENDING to SYNCING. Returns false
  /// when another trigger already claimed it, which is how duplicate
  /// synchronization is prevented even across concurrent entry points.
  Future<bool> claimOperation(int id, DateTime now) async {
    final updated =
        await (update(
          pendingOperations,
        )..where((t) => t.id.equals(id) & t.status.equals('PENDING'))).write(
          PendingOperationsCompanion(
            status: const Value('SYNCING'),
            lastAttemptAt: Value(now),
            updatedAt: Value(now),
          ),
        );
    return updated == 1;
  }

  /// A row left in SYNCING by a terminated process becomes retryable again.
  Future<int> resetInterruptedOperations(
    int ownerId, {
    Duration olderThan = const Duration(minutes: 5),
  }) {
    final cutoff = DateTime.now().subtract(olderThan);
    return (update(pendingOperations)..where(
          (t) =>
              t.ownerId.equals(ownerId) &
              t.status.equals('SYNCING') &
              t.updatedAt.isSmallerThanValue(cutoff),
        ))
        .write(
          PendingOperationsCompanion(
            status: const Value('PENDING'),
            updatedAt: Value(DateTime.now()),
          ),
        );
  }

  Future<PendingOperationRow?> findOperation(
    int ownerId,
    String clientRequestId,
  ) async {
    final row =
        await (select(pendingOperations)..where(
              (t) =>
                  t.ownerId.equals(ownerId) &
                  t.clientRequestId.equals(clientRequestId),
            ))
            .getSingleOrNull();
    return row == null ? null : _pendingRow(row);
  }

  Future<void> updateOperationPayload(
    int id,
    String payload, {
    required DateTime now,
  }) {
    return (update(pendingOperations)..where((t) => t.id.equals(id))).write(
      PendingOperationsCompanion(
        payload: Value(payload),
        lastError: const Value(null),
        nextAttemptAt: const Value(null),
        status: const Value('PENDING'),
        updatedAt: Value(now),
      ),
    );
  }

  Future<void> deleteOperation(int id, int ownerId) {
    return (delete(
      pendingOperations,
    )..where((t) => t.id.equals(id) & t.ownerId.equals(ownerId))).go();
  }

  Future<void> requeueFailed(int ownerId) {
    return (update(pendingOperations)
          ..where((t) => t.ownerId.equals(ownerId) & t.status.equals('FAILED')))
        .write(
          PendingOperationsCompanion(
            status: const Value('PENDING'),
            attempts: const Value(0),
            nextAttemptAt: const Value(null),
            updatedAt: Value(DateTime.now()),
          ),
        );
  }

  PendingOperationRow _pendingRow(PendingOperation row) => PendingOperationRow(
    id: row.id,
    ownerId: row.ownerId,
    kind: row.kind,
    payload: row.payload,
    clientRequestId: row.clientRequestId,
    status: row.status,
    attempts: row.attempts,
    lastError: row.lastError,
    createdAt: row.createdAt,
    updatedAt: row.updatedAt,
    nextAttemptAt: row.nextAttemptAt,
    lastAttemptAt: row.lastAttemptAt,
  );

  // --- Sync log / metadata --------------------------------------------------

  Future<void> log(int ownerId, String message, {String level = 'info'}) {
    return into(syncLogEntries).insert(
      SyncLogEntriesCompanion.insert(
        ownerId: ownerId,
        message: message,
        level: Value(level),
        createdAt: DateTime.now(),
      ),
    );
  }

  Future<List<SyncLogEntry>> recentLogs(int ownerId, {int limit = 30}) async {
    return (select(syncLogEntries)
          ..where((t) => t.ownerId.equals(ownerId))
          ..orderBy([(t) => OrderingTerm.desc(t.createdAt)])
          ..limit(limit))
        .get();
  }

  /// Clears account-specific data. A session expiry passes
  /// [keepPending] so queued drafts survive until the user signs in again;
  /// an explicit logout discards them.
  Future<void> clearOwner(int ownerId, {bool keepPending = false}) async {
    await transaction(() async {
      await (delete(
        cachedReservations,
      )..where((t) => t.ownerId.equals(ownerId))).go();
      await (delete(
        cachedOrganizations,
      )..where((t) => t.ownerId.equals(ownerId))).go();
      await (delete(
        cachedSnapshots,
      )..where((t) => t.ownerId.equals(ownerId))).go();
      await (delete(
        cachedProfiles,
      )..where((t) => t.ownerId.equals(ownerId))).go();
      if (!keepPending) {
        await (delete(
          pendingOperations,
        )..where((t) => t.ownerId.equals(ownerId))).go();
      }
      await (delete(
        syncLogEntries,
      )..where((t) => t.ownerId.equals(ownerId))).go();
      // Only this account's sync metadata: another signed-in account's
      // last-success/error state must never be cleared by this action.
      await (delete(
        appMetadata,
      )..where((t) => t.key.like('sync:%:$ownerId'))).go();
    });
  }

  /// Clears everything, including shared reference data.
  Future<void> clearAll() async {
    await transaction(() async {
      await delete(cachedFacilities).go();
      await delete(cachedEquipment).go();
      await delete(cachedOrganizations).go();
      await delete(cachedReservations).go();
      await delete(cachedSnapshots).go();
      await delete(cachedProfiles).go();
      await delete(pendingOperations).go();
      await delete(syncLogEntries).go();
      await delete(appMetadata).go();
    });
  }

  Future<String?> metadata(String key) async {
    final row = await (select(
      appMetadata,
    )..where((t) => t.key.equals(key))).getSingleOrNull();
    return row?.value;
  }

  Future<void> setMetadata(String key, String value) {
    return into(appMetadata).insertOnConflictUpdate(
      AppMetadataCompanion.insert(key: key, value: value),
    );
  }

  Future<void> removeMetadata(String key) {
    return (delete(appMetadata)..where((t) => t.key.equals(key))).go();
  }
}

LazyDatabase openAppDatabase() {
  return LazyDatabase(() async {
    final directory = await getApplicationDocumentsDirectory();
    final file = File(p.join(directory.path, 'gso_reserve.sqlite'));
    // Background isolate so a large cache write never blocks the UI thread.
    return NativeDatabase.createInBackground(file);
  });
}
