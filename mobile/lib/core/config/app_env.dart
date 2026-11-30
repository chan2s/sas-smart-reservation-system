import 'package:flutter/foundation.dart';

/// Build-time environment for the single Django backend.
///
/// Override with:
/// `flutter build apk --dart-define=API_BASE_URL=https://api.example.com`
///
/// The default is the Android emulator loopback host for local Django.
class AppEnv {
  static const String _rawBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://10.0.2.2:8000',
  );

  /// API origin without a trailing slash.
  static String get apiBaseUrl {
    final trimmed = _rawBaseUrl.trim();
    return trimmed.endsWith('/')
        ? trimmed.substring(0, trimmed.length - 1)
        : trimmed;
  }

  static String get apiPrefix => '$apiBaseUrl/api';

  static bool get isRelease => kReleaseMode;

  /// Exposed on the profile screen so testers can confirm the target backend.
  static String get environmentLabel =>
      const String.fromEnvironment('APP_ENV', defaultValue: 'development');
}
