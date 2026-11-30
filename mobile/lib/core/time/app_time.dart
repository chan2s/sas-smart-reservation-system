import 'package:intl/intl.dart';

/// All reservation times are owned by the server and interpreted in
/// Asia/Manila. The app renders them in that zone regardless of device locale.
class AppTime {
  static const manilaOffset = Duration(hours: 8);

  static DateTime nowManila() => DateTime.now().toUtc().add(manilaOffset);

  static DateTime? parseDateTime(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return null;
    return parsed.toUtc().add(manilaOffset);
  }

  static DateTime? parseDate(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    return DateTime.tryParse(raw);
  }

  /// `15:30:00` and `15:30` both become "3:30 PM".
  static String time12(String? raw) {
    if (raw == null || raw.isEmpty) return '—';
    final parts = raw.split(':');
    if (parts.length < 2) return raw;
    final hour = int.tryParse(parts[0]);
    final minute = int.tryParse(parts[1]);
    if (hour == null || minute == null) return raw;
    final normalizedHour = hour % 24;
    final suffix = normalizedHour >= 12 ? 'PM' : 'AM';
    final displayHour = normalizedHour % 12 == 0 ? 12 : normalizedHour % 12;
    return '$displayHour:${minute.toString().padLeft(2, '0')} $suffix';
  }

  /// 24-hour value expected by the API (`HH:mm`).
  static String apiTime(int hour, int minute) =>
      '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';

  static String dateLong(String? isoDate) {
    final date = parseDate(isoDate);
    if (date == null) return '—';
    return DateFormat('EEE, MMM d, y').format(date);
  }

  static String dateShort(String? isoDate) {
    final date = parseDate(isoDate);
    if (date == null) return '—';
    return DateFormat('MMM d, y').format(date);
  }

  static String dateTime(String? isoDateTime) {
    final date = parseDateTime(isoDateTime);
    if (date == null) return '—';
    return DateFormat('MMM d, y • h:mm a').format(date);
  }

  static String timeAgo(String? isoDateTime) {
    final date = parseDateTime(isoDateTime);
    if (date == null) return '';
    final diff = nowManila().difference(date);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    return DateFormat('MMM d').format(date);
  }

  /// Parses a `HH:mm` API time to a TimeOfDay-compatible record.
  static (int hour, int minute)? parseTime(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final parts = raw.split(':');
    if (parts.length < 2) return null;
    final hour = int.tryParse(parts[0]);
    final minute = int.tryParse(parts[1]);
    if (hour == null || minute == null) return null;
    return (hour, minute);
  }

  static String apiDate(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  static String durationLabel(String start, String end) {
    final s = parseTime(start);
    final e = parseTime(end);
    if (s == null || e == null) return '';
    var minutes = (e.$1 * 60 + e.$2) - (s.$1 * 60 + s.$2);
    if (minutes <= 0) minutes += 24 * 60;
    final hours = minutes ~/ 60;
    final rest = minutes % 60;
    if (rest == 0) return '$hours ${hours == 1 ? 'hour' : 'hours'}';
    return '$hours h $rest m';
  }
}

String money(String? raw) {
  final value = double.tryParse((raw ?? '0').replaceAll(',', ''));
  if (value == null) return '₱${raw ?? '0.00'}';
  return NumberFormat.currency(
    locale: 'en_PH',
    symbol: '₱',
    decimalDigits: 2,
  ).format(value);
}
