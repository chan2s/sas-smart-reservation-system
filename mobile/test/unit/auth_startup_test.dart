import 'package:flutter_test/flutter_test.dart';
import 'package:gso_reserve/features/offline/data/app_database.dart';
import 'package:gso_reserve/features/offline/data/cache_repository.dart';
import 'package:gso_reserve/features/auth/domain/user.dart';

void main() {
  group('Auth startup recovery', () {
    late AppDatabase db;
    late CacheRepository cache;

    setUp(() {
      db = AppDatabase.memory();
      cache = CacheRepository(db);
    });

    tearDown(() async {
      await db.close();
    });

    test('cachedProfile returns null when no owner id is stored', () async {
      final result = await cache.cachedProfile(1);
      expect(result, isNull);
    });

    test('cachedProfile returns parsed user from cached profile', () async {
      await cache.putProfile(1, {
        'id': 1,
        'username': 'cached-user',
        'first_name': 'Cached',
        'last_name': 'User',
        'email': 'cached@example.com',
        'role': 'REQUESTER',
        'organization': 'CAS',
        'display_name': 'Cached User',
        'affiliation': 'NORSU',
        'affiliation_label': 'NorSU',
        'has_affiliation': true,
        'can_create_reservations': true,
        'reservation_block_reason': '',
        'is_approved': true,
        'is_view_only': false,
      });

      final user = await cache.cachedProfile(1);
      expect(user, isNotNull);
      expect(user!.username, 'cached-user');
      expect(user!.displayName, 'Cached User');
    });

    test('cachedProfile returns null for invalid cached data', () async {
      await cache.putProfile(2, 'not-valid-json');

      final user = await cache.cachedProfile(2);
      expect(user, isNull);
    });

    test('cachedProfile returns null for non-map cached data', () async {
      await cache.putProfile(3, 'just-a-string');

      final user = await cache.cachedProfile(3);
      expect(user, isNull);
    });

    test('cachedProfile is isolated per owner', () async {
      await cache.putProfile(4, {
        'id': 4,
        'username': 'user-4',
        'first_name': 'User',
        'last_name': 'Four',
        'email': 'four@example.com',
        'role': 'REQUESTER',
        'organization': 'CAS',
        'display_name': 'User Four',
        'affiliation': 'NORSU',
        'affiliation_label': 'NorSU',
        'has_affiliation': true,
        'can_create_reservations': true,
        'reservation_block_reason': '',
        'is_approved': true,
        'is_view_only': false,
      });
      await cache.putProfile(5, {
        'id': 5,
        'username': 'user-5',
        'first_name': 'User',
        'last_name': 'Five',
        'email': 'five@example.com',
        'role': 'STAFF',
        'organization': 'ENG',
        'display_name': 'User Five',
        'affiliation': 'NORSU',
        'affiliation_label': 'NorSU',
        'has_affiliation': true,
        'can_create_reservations': true,
        'reservation_block_reason': '',
        'is_approved': true,
        'is_view_only': false,
      });

      final user4 = await cache.cachedProfile(4);
      final user5 = await cache.cachedProfile(5);
      expect(user4?.username, 'user-4');
      expect(user5?.username, 'user-5');
      expect(user5?.isAdmin, isFalse);
    });

    test('cachedProfile tolerates missing id and defaults to zero', () async {
      await cache.putProfile(6, {
        'username': 'no-id-user',
        'first_name': 'No',
        'last_name': 'Id',
        'email': 'no@example.com',
        'role': 'REQUESTER',
        'organization': 'CAS',
        'display_name': 'No Id',
        'affiliation': 'NORSU',
        'affiliation_label': 'NorSU',
        'has_affiliation': true,
        'can_create_reservations': true,
        'reservation_block_reason': '',
        'is_approved': true,
        'is_view_only': false,
      });

      final user = await cache.cachedProfile(6);
      expect(user, isNotNull);
      expect(user!.id, 0);
      expect(user!.username, 'no-id-user');
    });
  });
}

extension on CacheRepository {
  Future<AppUser?> cachedProfile(int ownerId) async {
    final cached = await getProfile(ownerId);
    if (cached == null || cached.data is! Map) return null;
    try {
      return AppUser.fromJson(cached.data as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }
}
