import 'package:collection/collection.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_exception.dart';
import '../../../shared/models/json.dart';
import '../../../shared/models/notification.dart';
import '../../offline/data/cache_repository.dart';

class NotificationRepository {
  NotificationRepository(this.client, {this.cache});

  final ApiClient client;
  final CacheRepository? cache;

  static const _key = 'notifications:page1';

  Future<NotificationPage> list({bool unread = false, int page = 1}) =>
      client.get<NotificationPage>(
        '/notifications/',
        query: {if (unread) 'unread': 'true', 'page': page},
        parse: (data) => NotificationPage.fromJson(jsonMap(data)),
      );

  /// Emits the last successful page immediately, then refreshes it.
  Stream<NotificationPage> watch(int ownerId) async* {
    final cached = await cache?.get(ownerId, _key);
    NotificationPage? fromCache;
    if (cached != null) {
      fromCache = NotificationPage.fromJson(jsonMap(cached.data));
      yield fromCache;
    }
    try {
      final data = await client.get<dynamic>(
        '/notifications/',
        query: {'page': 1},
      );
      final map = jsonMap(data);
      await cache?.put(ownerId, _key, map);
      if (fromCache == null ||
          !const DeepCollectionEquality().equals(jsonMap(cached?.data), map)) {
        yield NotificationPage.fromJson(map);
      }
    } on ApiException catch (error) {
      if (fromCache == null || (!error.isNetwork && error.status < 500)) {
        rethrow;
      }
    }
  }

  Future<int> unreadCount() => client.get<int>(
    '/notifications/unread_count/',
    parse: (data) => jsonInt(jsonMap(data)['count']),
  );

  Future<void> markRead(int id) =>
      client.post<void>('/notifications/$id/mark_read/');

  Future<void> markAllRead() =>
      client.post<void>('/notifications/mark_all_read/');
}
