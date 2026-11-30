import 'dart:convert';

import '../../../core/network/api_exception.dart';
import '../data/app_database.dart';

class CachedJson {
  const CachedJson({required this.data, required this.fetchedAt});

  final dynamic data;
  final DateTime fetchedAt;
}

/// Thin, owner-scoped wrapper over Drift snapshots.
class CacheRepository {
  CacheRepository(this.db);

  final AppDatabase db;

  Future<void> put(int ownerId, String key, Object? payload) async {
    await db.writeSnapshot(ownerId, key, jsonEncode(payload), DateTime.now());
  }

  Future<CachedJson?> get(int ownerId, String key) async {
    final row = await db.readSnapshot(ownerId, key);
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

  Future<void> putProfile(int ownerId, Object? payload) async {
    await db.writeProfile(ownerId, jsonEncode(payload), DateTime.now());
  }

  Future<CachedJson?> getProfile(int ownerId) async {
    final row = await db.readProfile(ownerId);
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
    final raw = await db.metadata('last_owner_id');
    return int.tryParse(raw ?? '');
  }

  Future<void> setLastOwnerId(int id) => db.setMetadata('last_owner_id', '$id');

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

  Future<void> clearOwner(int ownerId) => db.clearOwner(ownerId);

  Future<void> clearAll() => db.clearAll();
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
