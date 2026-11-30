import 'package:dio/dio.dart';

/// Typed failure used by every repository and screen.
class ApiException implements Exception {
  ApiException({
    required this.status,
    required this.message,
    this.code,
    this.data,
  });

  /// HTTP status, or 0 for a transport failure.
  final int status;
  final String message;
  final String? code;
  final Map<String, dynamic>? data;

  bool get isNetwork => status == 0;
  bool get isUnauthorized => status == 401;
  bool get isForbidden => status == 403;
  bool get isNotFound => status == 404;
  bool get isConflict => status == 409;
  bool get isThrottled => status == 429;

  Map<String, dynamic> get availability {
    final value = data?['availability'];
    return value is Map<String, dynamic> ? value : const {};
  }

  Map<String, dynamic> get payment {
    final value = data?['payment'];
    return value is Map<String, dynamic> ? value : const {};
  }

  bool get isPaymentWarning => code == 'PAYMENT_WARNING';

  bool get requiresEarlyOverride =>
      code == 'check_in_not_open' && data?['requires_override'] == true;

  DateTime? get checkInOpenTime {
    final raw = data?['check_in_open_time'];
    if (raw is! String) return null;
    return DateTime.tryParse(raw);
  }

  /// DRF field errors (`{"field": ["message"]}`) flattened to first messages.
  Map<String, String> get fieldErrors {
    final result = <String, String>{};
    final body = data;
    if (body == null) return result;
    body.forEach((key, value) {
      if (key == 'detail' || key == 'code' || key == 'availability') return;
      if (value is String && value.trim().isNotEmpty) {
        result[key] = value;
      } else if (value is List && value.isNotEmpty) {
        result[key] = value.first.toString();
      } else if (value is Map && value['detail'] is String) {
        result[key] = value['detail'] as String;
      }
    });
    return result;
  }

  /// Best message for a field, falling back to the general message.
  String messageFor(String field) => fieldErrors[field] ?? message;

  static ApiException fromDio(DioException error) {
    final response = error.response;
    if (response == null) {
      final kind = error.type;
      final message = switch (kind) {
        DioExceptionType.connectionTimeout ||
        DioExceptionType.sendTimeout ||
        DioExceptionType.receiveTimeout =>
          'The server did not respond in time. Check your connection and try again.',
        DioExceptionType.connectionError =>
          'Cannot reach the GSO Reserve server. Check your connection.',
        DioExceptionType.cancel => 'The request was cancelled.',
        _ => 'A network error occurred. Check your connection and try again.',
      };
      return ApiException(status: 0, message: message);
    }

    final raw = response.data;
    Map<String, dynamic>? body;
    if (raw is Map && raw.keys.every((key) => key is String)) {
      body = raw.map((key, value) => MapEntry(key as String, value));
    }

    String message = _defaultMessage(response.statusCode ?? 0);
    if (body != null) {
      final detail = body['detail'];
      if (detail is String && detail.trim().isNotEmpty) {
        message = detail;
      } else {
        for (final entry in body.entries) {
          if (entry.key == 'code' || entry.key == 'availability') continue;
          final value = entry.value;
          if (value is String && value.trim().isNotEmpty) {
            message = value;
            break;
          }
          if (value is List && value.isNotEmpty) {
            message = value.first.toString();
            break;
          }
        }
      }
    }

    return ApiException(
      status: response.statusCode ?? 0,
      message: message,
      code: body?['code']?.toString(),
      data: body,
    );
  }

  static String _defaultMessage(int status) {
    switch (status) {
      case 400:
        return 'Please check the information you entered.';
      case 401:
        return 'Your session has expired. Please sign in again.';
      case 403:
        return 'You are not allowed to perform this action.';
      case 404:
        return 'The requested record was not found.';
      case 409:
        return 'This request conflicts with the current schedule.';
      case 429:
        return 'Too many requests. Please wait a moment and try again.';
      case 500:
      case 502:
      case 503:
      case 504:
        return 'The server is temporarily unavailable. Please try again.';
      default:
        return 'Request failed ($status).';
    }
  }

  @override
  String toString() => message;
}
