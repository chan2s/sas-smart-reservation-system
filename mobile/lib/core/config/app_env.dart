import 'package:flutter/foundation.dart';

/// Build-time environment for the single Django backend.
///
/// Pass the API origin with `--dart-define=API_BASE_URL=...`. The `/api`
/// prefix used by this application is added here so every request goes
/// through the same configured API root.
class AppEnv {
  static const String _configuredApiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://10.0.2.2:8000',
  );
  static const String _environmentOverride = String.fromEnvironment('APP_ENV');

  /// API root including `/api`, without a trailing slash.
  static final String apiBaseUrl = _buildApiBaseUrl(_configuredApiBaseUrl);

  static String _buildApiBaseUrl(String configuredUrl) {
    final value = configuredUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.host.isEmpty ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw StateError('API_BASE_URL must be an absolute HTTP(S) URL.');
    }

    final path = uri.path.replaceFirst(RegExp(r'/+$'), '');
    final apiPath = path == '/api' || path.endsWith('/api')
        ? path
        : '$path/api';
    return uri
        .replace(path: apiPath)
        .toString()
        .replaceFirst(RegExp(r'/+$'), '');
  }

  static String get environmentLabel {
    final override = _environmentOverride.trim();
    if (override.isNotEmpty) return override;
    return kReleaseMode ? 'production' : 'development';
  }

  static bool get isRelease => kReleaseMode;
}
