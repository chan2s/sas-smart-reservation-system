import 'package:flutter/foundation.dart';

/// Build-time API environment for development and production.
///
/// Debug builds default to the local Django API on the physical-device LAN.
/// Profile and release builds default to production. Both values can be
/// selected explicitly with `APP_ENV` or overridden with `API_BASE_URL`.
class AppEnv {
  static const String _environmentOverride = String.fromEnvironment('APP_ENV');
  static const String _apiBaseUrlOverride = String.fromEnvironment(
    'API_BASE_URL',
  );
  static const String _developmentApiBaseUrl = 'http://192.168.1.5:8000/api';
  static const String _productionApiBaseUrl =
      'https://sasreserve.pgsytems.asia/api';

  static String get environment {
    final override = _environmentOverride.trim().toLowerCase();
    if (override.isNotEmpty) return override;
    return kDebugMode ? 'development' : 'production';
  }

  static bool get isProduction => environment == 'production';

  /// API root including `/api`, with no trailing slash.
  static String get apiBaseUrl {
    if (environment != 'development' && environment != 'production') {
      throw StateError('APP_ENV must be development or production.');
    }

    final override = _apiBaseUrlOverride.trim();
    final configured = override.isNotEmpty
        ? override
        : isProduction
        ? _productionApiBaseUrl
        : _developmentApiBaseUrl;
    final normalized = configured.replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(normalized);
    if (uri == null ||
        uri.host.isEmpty ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw StateError('API_BASE_URL must be an absolute HTTP(S) URL.');
    }
    if (isProduction && uri.scheme != 'https') {
      throw StateError('Production API_BASE_URL must use HTTPS.');
    }
    return normalized;
  }

  static bool get isRelease => kReleaseMode;

  /// Exposed on the profile screen so testers can confirm the target backend.
  static String get environmentLabel => environment;
}
