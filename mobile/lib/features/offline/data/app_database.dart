import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

part 'app_database.g.dart';

/// Device cache and offline queue.
///
/// Drift is never a source of truth: successful server reads only, scoped by
/// owner, with explicit freshness timestamps.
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

class PendingOperations extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get ownerId => integer()();
  TextColumn get kind => text()();
  TextColumn get payload => text()();
  TextColumn get clientRequestId => text()();
  TextColumn get status => text().withDefault(const Constant('PENDING'))();
  IntColumn get attempts => integer().withDefault(const Constant(0))();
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
}

@DriftDatabase(
  tables: [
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
  int get schemaVersion => 1;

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
    return rows
        .map(
          (row) => PendingOperationRow(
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
          ),
        )
        .toList();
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
    required DateTime now,
  }) {
    return (update(pendingOperations)..where((t) => t.id.equals(id))).write(
      PendingOperationsCompanion(
        status: Value(status),
        lastError: Value(lastError),
        attempts: attempts == null ? const Value.absent() : Value(attempts),
        updatedAt: Value(now),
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
    if (row == null) return null;
    return PendingOperationRow(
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
    );
  }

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

  Future<void> clearOwner(int ownerId) async {
    await transaction(() async {
      await (delete(
        cachedSnapshots,
      )..where((t) => t.ownerId.equals(ownerId))).go();
      await (delete(
        cachedProfiles,
      )..where((t) => t.ownerId.equals(ownerId))).go();
      await (delete(
        pendingOperations,
      )..where((t) => t.ownerId.equals(ownerId))).go();
      await (delete(
        syncLogEntries,
      )..where((t) => t.ownerId.equals(ownerId))).go();
    });
  }

  Future<void> clearAll() async {
    await transaction(() async {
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
}

LazyDatabase openAppDatabase() {
  return LazyDatabase(() async {
    final directory = await getApplicationDocumentsDirectory();
    final file = File(p.join(directory.path, 'gso_reserve.sqlite'));
    return NativeDatabase.createInBackground(file);
  });
}
