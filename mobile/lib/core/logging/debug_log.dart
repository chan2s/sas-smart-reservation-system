import 'package:flutter/foundation.dart';

/// Debug-only diagnostics for the authentication and navigation flow.
///
/// These helpers do nothing in release builds. Call sites must never pass a
/// password, access token, refresh token, OTP, or a request/response body: only
/// endpoints, HTTP statuses, roles and exception types belong in these lines.
void authLog(String message, {Object? error, StackTrace? stackTrace}) =>
    _debugLog('AUTH', message, error, stackTrace);

void httpLog(String message, {Object? error, StackTrace? stackTrace}) =>
    _debugLog('HTTP', message, error, stackTrace);

void routerLog(String message) => _debugLog('ROUTER', message, null, null);

void _debugLog(
  String tag,
  String message,
  Object? error,
  StackTrace? stackTrace,
) {
  if (!kDebugMode) return;
  debugPrint('[$tag] $message');
  if (error != null) debugPrint('[$tag] ${error.runtimeType}: $error');
  if (stackTrace != null) debugPrint('[$tag] stack trace:\n$stackTrace');
}
