import '../../../core/network/api_client.dart';
import '../../../shared/models/json.dart';
import '../../../shared/models/notification.dart';

class NotificationRepository {
  NotificationRepository(this.client);

  final ApiClient client;

  Future<NotificationPage> list({bool unread = false, int page = 1}) =>
      client.get<NotificationPage>(
        '/notifications/',
        query: {if (unread) 'unread': 'true', 'page': page},
        parse: (data) => NotificationPage.fromJson(jsonMap(data)),
      );

  Future<int> unreadCount() => client.get<int>(
    '/notifications/unread_count/',
    parse: (data) => jsonInt(jsonMap(data)['count']),
  );

  Future<void> markRead(int id) =>
      client.post<void>('/notifications/$id/mark_read/');

  Future<void> markAllRead() =>
      client.post<void>('/notifications/mark_all_read/');
}
