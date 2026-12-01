import 'dart:convert';

import '../../../core/logging/debug_log.dart';
import '../../../core/network/api_exception.dart';
import '../../../shared/models/json.dart';
import '../data/app_database.dart';

class CachedJson {
  const CachedJson({required this.data, required this.fetchedAt});

  final dynamic data;
  final DateTime fetchedAt;
}

/// Owner-scoped, typed access to the local cache.
///
/// The cache is written only from successful, already-authorized server
/// responses. It never contains passwords, OTPs or authentication tokens.
///
/// Every read and write is best-effort. A missing, corrupt, closed or
/// un-migratable database must degrade to a network read — never crash a
/// screen. Queue writes live in [QueueRepository] instead, because losing those
/// silently would lose a user's draft.
class CacheRepository {
  CacheRepository(this.db);

  final AppDatabase db;

  Future<T?> _read<T>(
    Future<T> Function() action, {
    required String what,
  }) async {
    try {
      return await action();
    } catch (error, stackTrace) {
      httpLog(
        'Local cache read failed ($what)',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  Future<void> _write(
    Future<void> Function() action, {
    required String what,
  }) async {
    try {
      await action();
    } catch (error, stackTrace) {
      httpLog(
        'Local cache write failed ($what)',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  // --- Generic query snapshots ---------------------------------------------

  Future<void> put(int ownerId, String key, Object? payload) {
    return _write(
      () => db.writeSnapshot(ownerId, key, jsonEncode(payload), DateTime.now()),
      what: key,
    );
  }

  Future<CachedJson?> get(int ownerId, String key) async {
    final row = await _read(() => db.readSnapshot(ownerId, key), what: key);
    if (row == null) return null;
    try {
      return CachedJson(
        data: jsonDecode(row.payload),
        fetchedAt: row.fetchedAt,
      );
    } catch (_) {
      // A corrupt snapshot must never break the screen; simply re-fetch.
      return null;
    }
  }

  Future<void> remove(int ownerId, String key) {
    return _write(() => db.deleteSnapshot(ownerId, key), what: key);
  }

  Future<void> putProfile(int ownerId, Object? payload) {
    return _write(
      () => db.writeProfile(ownerId, jsonEncode(payload), DateTime.now()),
      what: 'profile',
    );
  }

  Future<CachedJson?> getProfile(int ownerId) async {
    final row = await _read(() => db.readProfile(ownerId), what: 'profile');
    if (row == null) return null;
    try {
      return CachedJson(
        data: jsonDecode(row.payload),
        fetchedAt: row.fetchedAt,
      );
    } catch (_) {
      return null;
    }
  }

  Future<int?> lastOwnerId() async {
    final raw = await _read(
      () => db.metadata('last_owner_id'),
      what: 'last owner',
    );
    return int.tryParse(raw ?? '');
  }

  Future<void> setLastOwnerId(int id) {
    return _write(
      () => db.setMetadata('last_owner_id', '$id'),
      what: 'last owner',
    );
  }

  /// Fetches from the server and caches the successful body. Only transport
  /// failures and 5xx responses fall back to the snapshot; authorization
  /// failures never resurrect stale data.
  Future<CachedData<T>> fetch<T>({
    required int ownerId,
    required String key,
    required Future<T> Function() fetch,
    required Object? Function(T value) encode,
    required T Function(dynamic data) decode,
  }) async {
    try {
      final value = await fetch();
      await put(ownerId, key, encode(value));
      return CachedData(value: value);
    } on ApiException catch (error) {
      if (!error.isNetwork && error.status < 500) rethrow;
      final cached = await get(ownerId, key);
      if (cached == null) rethrow;
      return CachedData(
        value: decode(cached.data),
        fetchedAt: cached.fetchedAt,
        fromCache: true,
      );
    }
  }

  // --- Shared reference data ------------------------------------------------

  Future<void> putFacilities(List<Map<String, dynamic>> rows) {
    return _write(
      () => db.replaceFacilities(_entities(rows), DateTime.now()),
      what: 'facilities',
    );
  }

  Future<CachedJson?> facilities() async {
    final rows = await _read(db.readFacilities, what: 'facilities');
    return rows == null ? null : _list(rows);
  }

  Future<void> putFacility(Map<String, dynamic> row) {
    final now = DateTime.now();
    return _write(
      () => db.upsertFacility(
        CachedEntityRow(
          id: jsonInt(row['id']),
          payload: jsonEncode(row),
          fetchedAt: now,
        ),
        now,
      ),
      what: 'facility',
    );
  }

  Future<CachedJson?> facility(int id) async {
    final row = await _read(() => db.readFacility(id), what: 'facility');
    return _single(row);
  }

  Future<void> putEquipment(List<Map<String, dynamic>> rows) {
    return _write(
      () => db.replaceEquipment(_entities(rows), DateTime.now()),
      what: 'equipment',
    );
  }

  Future<CachedJson?> equipment() async {
    final rows = await _read(db.readEquipment, what: 'equipment');
    return rows == null ? null : _list(rows);
  }

  Future<void> putEquipmentItem(Map<String, dynamic> row) {
    final now = DateTime.now();
    return _write(
      () => db.upsertEquipment(
        CachedEntityRow(
          id: jsonInt(row['id']),
          payload: jsonEncode(row),
          fetchedAt: now,
        ),
        now,
      ),
      what: 'equipment item',
    );
  }

  Future<CachedJson?> equipmentItem(int id) async {
    final row = await _read(
      () => db.readEquipmentItem(id),
      what: 'equipment item',
    );
    return _single(row);
  }

  Future<void> putOrganizations(int ownerId, List<Map<String, dynamic>> rows) {
    return _write(
      () => db.upsertOrganizations(ownerId, _entities(rows), DateTime.now()),
      what: 'organizations',
    );
  }

  Future<CachedJson?> organizations(int ownerId) async {
    final rows = await _read(
      () => db.readOrganizations(ownerId),
      what: 'organizations',
    );
    return rows == null ? null : _list(rows);
  }

  Future<CachedJson?> organization(int ownerId, int id) async {
    final row = await _read(
      () => db.readOrganization(ownerId, id),
      what: 'organization',
    );
    return _single(row);
  }

  // --- Account-scoped reservations -----------------------------------------

  Future<void> putReservations(int ownerId, List<Map<String, dynamic>> rows) {
    final now = DateTime.now();
    return _write(
      () => db.upsertReservations(ownerId, [
        for (final row in rows)
          (
            id: jsonInt(row['id']),
            status: jsonString(row['status']),
            date: jsonString(row['date']),
            payload: jsonEncode(row),
          ),
      ], now),
      what: 'reservations',
    );
  }

  Future<CachedJson?> reservation(int ownerId, int id) async {
    final row = await _read(
      () => db.readReservation(ownerId, id),
      what: 'reservation',
    );
    if (row == null) return null;
    return _decodeReservation(row.payload, row.fetchedAt);
  }

  Future<List<CachedJson>> reservations(
    int ownerId, {
    String? status,
    int limit = 100,
  }) async {
    final rows = await _read(
      () => db.readReservations(ownerId, status: status, limit: limit),
      what: 'reservations',
    );
    if (rows == null) return const [];
    return rows
        .map((row) => _decodeReservation(row.payload, row.fetchedAt))
        .whereType<CachedJson>()
        .toList();
  }

  Future<void> removeReservation(int ownerId, int id) {
    return _write(() => db.deleteReservation(ownerId, id), what: 'reservation');
  }

  // --- Account lifecycle ----------------------------------------------------

  Future<void> clearOwner(int ownerId, {bool keepPending = false}) {
    return _write(
      () => db.clearOwner(ownerId, keepPending: keepPending),
      what: 'owner clear',
    );
  }

  Future<void> clearAll() {
    return _write(db.clearAll, what: 'cache clear');
  }

  // --- Helpers --------------------------------------------------------------

  List<CachedEntityRow> _entities(List<Map<String, dynamic>> rows) => [
    for (final row in rows)
      CachedEntityRow(
        id: jsonInt(row['id']),
        payload: jsonEncode(row),
        fetchedAt: DateTime.now(),
      ),
  ];

  CachedJson? _list(List<CachedEntityRow> rows) {
    if (rows.isEmpty) return null;
    final data = <dynamic>[];
    DateTime? newest;
    for (final row in rows) {
      try {
        data.add(jsonDecode(row.payload));
      } catch (_) {
        continue;
      }
      if (newest == null || row.fetchedAt.isAfter(newest)) {
        newest = row.fetchedAt;
      }
    }
    if (data.isEmpty) return null;
    return CachedJson(data: data, fetchedAt: newest ?? DateTime.now());
  }

  CachedJson? _single(CachedEntityRow? row) {
    if (row == null) return null;
    try {
      return CachedJson(
        data: jsonDecode(row.payload),
        fetchedAt: row.fetchedAt,
      );
    } catch (_) {
      return null;
    }
  }

  CachedJson? _decodeReservation(String payload, DateTime fetchedAt) {
    try {
      return CachedJson(data: jsonDecode(payload), fetchedAt: fetchedAt);
    } catch (_) {
      return null;
    }
  }
}

class CachedData<T> {
  const CachedData({
    required this.value,
    this.fetchedAt,
    this.fromCache = false,
  });

  final T value;
  final DateTime? fetchedAt;
  final bool fromCache;
}
