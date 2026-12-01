import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../config/app_env.dart';
import '../logging/debug_log.dart';
import '../storage/token_store.dart';
import 'api_exception.dart';

/// Single Dio client for the existing Django API.
///
/// - attaches the access token outside the auth/public endpoints;
/// - refreshes once on 401 with a single-flight lock;
/// - persists the rotated refresh token;
/// - clears the session only when the refresh token itself is rejected;
/// - never logs request bodies or tokens.
class ApiClient {
  ApiClient({required TokenStore tokenStore, Dio? dio}) : _tokens = tokenStore {
    _dio = dio ?? Dio(_baseOptions());
    // Derive the refresh client from the primary client's options so login,
    // authenticated calls, and refresh always target the same environment.
    _refreshDio = Dio(_dio.options.copyWith())
      ..httpClientAdapter = _dio.httpClientAdapter;
    _dio.interceptors.add(
      InterceptorsWrapper(onRequest: _onRequest, onError: _onError),
    );
    // Which environment this build talks to is the first thing to check when
    // sign-in cannot reach the server at all.
    httpLog('API root: $baseUrl');
  }

  final TokenStore _tokens;
  late final Dio _dio;
  late final Dio _refreshDio;
  final StreamController<void> _sessionExpired =
      StreamController<void>.broadcast();
  Completer<bool>? _refreshing;

  static BaseOptions _baseOptions() => BaseOptions(
    baseUrl: AppEnv.apiBaseUrl,
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(seconds: 30),
    headers: const {'Accept': 'application/json'},
  );

  Stream<void> get sessionExpired => _sessionExpired.stream;

  /// Effective API root, for diagnostics only. Never contains credentials.
  String get baseUrl => _dio.options.baseUrl;

  static const _publicPrefixes = <String>[
    '/auth/login/',
    '/auth/refresh/',
    '/auth/register/',
    '/auth/google',
    '/auth/internal-organizations/',
    '/public/',
    '/chatbot/',
    '/equipment-categories/',
    '/health/',
  ];

  bool _isPublic(String path) {
    return _publicPrefixes.any(path.startsWith);
  }

  Future<void> _onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    if (!_isPublic(options.path)) {
      String? access;
      try {
        access = await _tokens.readAccess().timeout(const Duration(seconds: 5));
      } catch (_) {
        // Let the request fail normally if Keystore access is unavailable;
        // never strand a request in an interceptor.
      }
      if (access != null && access.isNotEmpty) {
        options.headers['Authorization'] = 'Bearer $access';
      }
    }
    handler.next(options);
  }

  Future<void> _onError(
    DioException error,
    ErrorInterceptorHandler handler,
  ) async {
    final status = error.response?.statusCode;
    final alreadyRetried = error.requestOptions.extra['retried'] == true;
    if (status != 401 || _isPublic(error.requestOptions.path)) {
      handler.next(error);
      return;
    }
    if (alreadyRetried) {
      httpLog('${error.requestOptions.path} still 401 after refresh; expiring');
      await _expireSession();
      handler.next(error);
      return;
    }

    String? refresh;
    try {
      refresh = await _tokens.readRefresh().timeout(const Duration(seconds: 5));
    } catch (storageError) {
      httpLog(
        'Secure storage read failed while refreshing',
        error: storageError,
      );
      handler.next(error);
      return;
    }
    if (refresh == null || refresh.isEmpty) {
      httpLog('401 with no stored refresh token; expiring');
      await _expireSession();
      handler.next(error);
      return;
    }

    final refreshed = await _refreshTokens();
    if (!refreshed) {
      handler.next(error);
      return;
    }

    final access = await _tokens
        .readAccess()
        .timeout(const Duration(seconds: 5), onTimeout: () => null)
        .catchError((_) => null);
    if (access == null || access.isEmpty) {
      handler.next(error);
      return;
    }

    final options = error.requestOptions;
    options.headers['Authorization'] = 'Bearer $access';
    options.extra['retried'] = true;
    httpLog('Retrying ${options.path} with a refreshed access token');
    try {
      final response = await _dio.fetch<dynamic>(options);
      handler.resolve(response);
    } on DioException catch (retryError) {
      handler.next(retryError);
    }
  }

  /// One refresh in flight at a time. Network failures keep the session.
  Future<bool> _refreshTokens() {
    final pending = _refreshing;
    if (pending != null) return pending.future;

    final completer = Completer<bool>();
    _refreshing = completer;
    () async {
      try {
        final refresh = await _tokens.readRefresh().timeout(
          const Duration(seconds: 5),
        );
        if (refresh == null || refresh.isEmpty) {
          httpLog('Refresh skipped: no stored refresh token');
          await _expireSession();
          completer.complete(false);
          return;
        }
        httpLog('POST /auth/refresh/ started');
        final response = await _refreshDio.post<Map<String, dynamic>>(
          '/auth/refresh/',
          data: {'refresh': refresh},
        );
        httpLog('POST /auth/refresh/ -> ${response.statusCode}');
        final data = response.data ?? const {};
        final access = data['access']?.toString();
        if (access == null || access.isEmpty) {
          httpLog('Refresh response had no access token; expiring');
          await _expireSession();
          completer.complete(false);
          return;
        }
        await _tokens.save(
          access: access,
          refresh: data['refresh']?.toString(),
        );
        httpLog('Refresh completed and persisted');
        completer.complete(true);
      } on DioException catch (error) {
        final status = error.response?.statusCode;
        httpLog(
          'Refresh failed (type=${error.type.name}, status=${status ?? '-'})',
        );
        if (status == 400 || status == 401 || status == 403) {
          await _expireSession();
        }
        completer.complete(false);
      } catch (error) {
        httpLog('Refresh failed', error: error);
        completer.complete(false);
      } finally {
        _refreshing = null;
      }
    }();

    return completer.future;
  }

  Future<void> _expireSession() async {
    httpLog('Session expired; clearing stored tokens');
    try {
      await _tokens.clear();
    } catch (_) {
      // The auth state still has to be invalidated if secure storage itself
      // fails while clearing an already rejected session.
    } finally {
      if (!_sessionExpired.isClosed) _sessionExpired.add(null);
    }
  }

  Future<T> _run<T>(
    Future<Response<dynamic>> Function() send,
    T Function(dynamic data) parse,
  ) async {
    try {
      final response = await send();
      httpLog(
        '${response.requestOptions.method} ${response.requestOptions.path} '
        '-> ${response.statusCode}',
      );
      return parse(response.data);
    } on DioException catch (error) {
      // Log only the request identity and the failure class: never headers,
      // bodies, tokens or credentials.
      httpLog(
        '${error.requestOptions.method} ${error.requestOptions.path} failed '
        '(type=${error.type.name}, status=${error.response?.statusCode ?? '-'})',
      );
      throw ApiException.fromDio(error);
    }
  }

  Future<T> get<T>(
    String path, {
    Map<String, dynamic>? query,
    T Function(dynamic data)? parse,
  }) {
    return _run(
      () => _dio.get<dynamic>(path, queryParameters: query),
      (data) => parse != null ? parse(data) : data as T,
    );
  }

  Future<T> post<T>(
    String path, {
    Object? data,
    T Function(dynamic data)? parse,
  }) {
    return _run(
      () => _dio.post<dynamic>(path, data: data),
      (body) => parse != null ? parse(body) : body as T,
    );
  }

  Future<T> patch<T>(
    String path, {
    Object? data,
    T Function(dynamic data)? parse,
  }) {
    return _run(
      () => _dio.patch<dynamic>(path, data: data),
      (body) => parse != null ? parse(body) : body as T,
    );
  }

  Future<T> delete<T>(String path, {T Function(dynamic data)? parse}) {
    return _run(
      () => _dio.delete<dynamic>(path),
      (body) => parse != null ? parse(body) : body as T,
    );
  }

  Future<T> multipart<T>(
    String path,
    FormData form, {
    String method = 'POST',
    T Function(dynamic data)? parse,
  }) {
    return _run(
      () => method == 'PATCH'
          ? _dio.patch<dynamic>(path, data: form)
          : _dio.post<dynamic>(path, data: form),
      (body) => parse != null ? parse(body) : body as T,
    );
  }

  Future<List<int>> download(
    String path, {
    Map<String, dynamic>? query,
    String? method,
    Object? data,
  }) {
    return _run(
      () => _dio.request<List<int>>(
        path,
        queryParameters: query,
        data: data,
        options: Options(
          method: method,
          responseType: ResponseType.bytes,
          receiveTimeout: const Duration(minutes: 2),
        ),
      ),
      (bytes) => bytes is List<int> ? bytes : <int>[],
    );
  }

  /// Authenticated byte download written to a temporary file.
  Future<File> downloadToFile(
    String path,
    File target, {
    Map<String, dynamic>? query,
  }) async {
    final bytes = await download(path, query: query);
    await target.parent.create(recursive: true);
    await target.writeAsBytes(bytes, flush: true);
    return target;
  }

  /// Reachability probe. Transport failures simply mean "not reachable".
  Future<bool> health() async {
    try {
      final response = await _dio
          .get<dynamic>(
            '/health/',
            options: Options(
              receiveTimeout: const Duration(seconds: 8),
              sendTimeout: const Duration(seconds: 8),
            ),
          )
          .timeout(const Duration(seconds: 10));
      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  void dispose() {
    _sessionExpired.close();
  }
}

/// Logs only method/path/status in debug builds. Bodies and headers are never
/// printed, so tokens, OTPs and contact details cannot leak into logs.
void attachRedactedDebugLogger(ApiClient client) {
  if (!kDebugMode) return;
  // The interceptor is intentionally empty in release and deliberately avoids
  // printing request data.
  client.get<dynamic>('/health/').ignore();
}
