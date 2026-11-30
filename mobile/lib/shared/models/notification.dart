import 'json.dart';

class AppNotification {
  const AppNotification({
    required this.id,
    required this.type,
    required this.typeLabel,
    required this.title,
    required this.message,
    required this.link,
    required this.read,
    required this.createdAt,
    required this.timeAgo,
    this.source = 'notification',
    this.stage,
    this.reference,
  });

  final int id;
  final String type;
  final String typeLabel;
  final String title;
  final String message;
  final String link;
  final bool read;
  final String createdAt;
  final String timeAgo;
  final String source;
  final String? stage;
  final String? reference;

  factory AppNotification.fromJson(Map<String, dynamic> json) =>
      AppNotification(
        id: jsonInt(json['id']),
        type: jsonString(json['type']),
        typeLabel: jsonString(json['type_label']),
        title: jsonString(json['title']),
        message: jsonString(json['message']),
        link: jsonString(json['link']),
        read: jsonBool(json['read']),
        createdAt: jsonString(json['created_at']),
        timeAgo: jsonString(json['time_ago']),
        source: jsonString(json['source'], fallback: 'notification'),
        stage: jsonStringOrNull(json['stage']),
        reference: jsonStringOrNull(json['reference']),
      );

  /// Maps the backend's web link (`/reservations/12`) to a mobile route.
  String? get mobileRoute {
    final match = RegExp(r'/reservations/(\d+)').firstMatch(link);
    if (match != null) return '/reservations/${match.group(1)}';
    return null;
  }
}

class NotificationPage {
  const NotificationPage({required this.count, required this.results});

  final int count;
  final List<AppNotification> results;

  factory NotificationPage.fromJson(Map<String, dynamic> json) =>
      NotificationPage(
        count: jsonInt(json['count']),
        results: jsonList(
          json['results'],
        ).map((item) => AppNotification.fromJson(jsonMap(item))).toList(),
      );
}
