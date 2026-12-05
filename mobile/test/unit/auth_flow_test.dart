import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:gso_reserve/core/network/api_client.dart';
import 'package:gso_reserve/core/router/app_router.dart';
import 'package:gso_reserve/core/storage/token_store.dart';
import 'package:gso_reserve/features/auth/presentation/auth_controller.dart';
import 'package:gso_reserve/features/auth/presentation/login_page.dart';
import 'package:gso_reserve/features/auth/presentation/splash_page.dart';
import 'package:gso_reserve/features/offline/data/app_database.dart';
import 'package:gso_reserve/features/public_reservation/presentation/public_home_page.dart';
import 'package:gso_reserve/shared/providers.dart';

/// In-memory replacement for the Keystore-backed [TokenStore].
class FakeTokenStore extends TokenStore {
  FakeTokenStore({this.access, this.refresh});

  String? access;
  String? refresh;
  bool failReads = false;
  bool failWrites = false;

  @override
  Future<String?> readAccess() async {
    if (failReads) throw PlatformException(code: 'storage_unavailable');
    return access;
  }

  @override
  Future<String?> readRefresh() async {
    if (failReads) throw PlatformException(code: 'storage_unavailable');
    return refresh;
  }

  @override
  Future<void> save({required String access, String? refresh}) async {
    if (failWrites) throw PlatformException(code: 'storage_unavailable');
    this.access = access;
    if (refresh != null && refresh.isNotEmpty) this.refresh = refresh;
  }

  @override
  Future<void> clear() async {
    access = null;
    refresh = null;
  }
}

/// Minimal in-memory stand-in for the Django authentication API.
class FakeBackend {
  FakeBackend({
    this.access = 'access-1',
    this.refresh = 'refresh-1',
    Map<String, dynamic>? profile,
  }) : profile = profile ?? Map<String, dynamic>.from(defaultProfile);

  static const Map<String, dynamic> defaultProfile = {
    'id': 7,
    'username': 'admin',
    'first_name': 'Ada',
    'last_name': 'Admin',
    'email': 'admin@example.com',
    'role': 'ADMIN',
    'organization': 'GSU',
    'display_name': 'Ada Admin',
    'affiliation': 'NORSU',
    'affiliation_label': 'NorSU',
    'has_affiliation': true,
    'can_create_reservations': true,
    'reservation_block_reason': '',
    'is_approved': true,
    'is_view_only': false,
  };

  String access;
  String refresh;
  Map<String, dynamic> profile;
  Map<String, dynamic>? meProfile;

  int loginStatus = 200;
  bool includeTokens = true;
  bool includeLoginProfile = true;
  int meStatus = 200;
  int refreshStatus = 200;
  Duration meDelay = Duration.zero;
  bool offline = false;

  int rotations = 0;
  final List<String> calls = [];

  Future<ResponseBody> respond(RequestOptions options) async {
    final path = options.path;
    calls.add('${options.method} $path');

    if (path.contains('/auth/login/')) {
      if (offline) throw _transportFailure(options);
      if (loginStatus != 200) {
        return _json({
          'detail': 'No active account found with the given credentials',
        }, loginStatus);
      }
      rotations++;
      access = 'access-login-$rotations';
      refresh = 'refresh-login-$rotations';
      return _json({
        if (includeTokens) ...{'access': access, 'refresh': refresh},
        if (includeLoginProfile) 'user': profile,
      }, 200);
    }

    if (path.contains('/auth/refresh/')) {
      if (offline) throw _transportFailure(options);
      if (refreshStatus != 200) {
        return _json({'detail': 'Token is invalid or expired'}, refreshStatus);
      }
      rotations++;
      access = 'access-refreshed-$rotations';
      refresh = 'refresh-refreshed-$rotations';
      return _json({'access': access, 'refresh': refresh}, 200);
    }

    if (path.contains('/auth/me/')) {
      if (meDelay > Duration.zero) await Future<void>.delayed(meDelay);
      if (offline) throw _transportFailure(options);
      final body = meProfile ?? profile;
      if (meStatus != 200) {
        return _json({'detail': 'Server error. Please try again.'}, meStatus);
      }
      if (_bearer(options) != access) {
        return _json({
          'detail': 'Given token not valid for any token type',
        }, 401);
      }
      return _json(body, 200);
    }

    if (path.contains('/analytics/summary/')) {
      if (_bearer(options) != access) {
        return _json({
          'detail': 'Authentication credentials were not provided.',
        }, 401);
      }
      return _json({
        'total_reservations': 4,
        'pending_requests': 1,
        'active_today': 0,
      }, 200);
    }

    if (path.contains('/notifications/unread_count/')) {
      return _json({'count': 0, 'notifications': 0, 'alerts': 0}, 200);
    }

    if (path.contains('/auth/internal-organizations/')) {
      return _json(const <dynamic>[], 200);
    }

    return _json({'detail': 'Not found'}, 404);
  }

  String? _bearer(RequestOptions options) {
    final header = options.headers['Authorization'];
    return header is String && header.startsWith('Bearer ')
        ? header.substring('Bearer '.length)
        : null;
  }

  DioException _transportFailure(RequestOptions options) => DioException(
    requestOptions: options,
    type: DioExceptionType.connectionError,
    message: 'offline',
  );

  ResponseBody _json(Object? body, int status) => ResponseBody.fromString(
    jsonEncode(body ?? const <String, dynamic>{}),
    status,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
}

class FakeAdapter implements HttpClientAdapter {
  FakeAdapter(this.backend);

  final FakeBackend backend;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => backend.respond(options);

  @override
  void close({bool force = false}) {}
}

typedef TestApp = ({
  GoRouter router,
  AppDatabase database,
  ProviderContainer container,
});

Future<TestApp> pumpAuthApp(
  WidgetTester tester, {
  required FakeBackend backend,
  required FakeTokenStore tokens,
  bool settle = true,
}) async {
  final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api'))
    ..httpClientAdapter = FakeAdapter(backend);
  final database = AppDatabase.memory();
  addTearDown(database.close);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        tokenStoreProvider.overrideWithValue(tokens),
        appDatabaseProvider.overrideWithValue(database),
        apiClientProvider.overrideWith(
          (ref) => ApiClient(tokenStore: tokens, dio: dio),
        ),
      ],
      child: Consumer(
        builder: (context, ref, _) =>
            MaterialApp.router(routerConfig: ref.watch(routerProvider)),
      ),
    ),
  );
  if (settle) await settleFor(tester);
  final context = tester.element(find.byType(MaterialApp));
  final container = ProviderScope.containerOf(context, listen: false);
  return (
    router: container.read(routerProvider),
    database: database,
    container: container,
  );
}

/// Pumps frames without depending on animations (network fakes use timers).
Future<void> settleFor(
  WidgetTester tester, [
  Duration total = const Duration(seconds: 2),
]) async {
  const step = Duration(milliseconds: 50);
  var elapsed = Duration.zero;
  while (elapsed < total) {
    await tester.pump(step);
    elapsed += step;
  }
}

String location(GoRouter router) =>
    router.routerDelegate.currentConfiguration.uri.toString();

Future<void> signIn(
  WidgetTester tester,
  GoRouter router, {
  String username = 'admin',
  String password = 'secret',
  bool settle = true,
}) async {
  router.go('/login');
  await settleFor(tester);
  await tester.enterText(find.byType(TextFormField).at(0), username);
  await tester.enterText(find.byType(TextFormField).at(1), password);
  await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
  if (settle) await settleFor(tester);
}

void main() {
  group('login', () {
    testWidgets('valid admin credentials persist the session and open the '
        'dashboard', (tester) async {
      final backend = FakeBackend();
      final tokens = FakeTokenStore();
      final app = await pumpAuthApp(tester, backend: backend, tokens: tokens);

      await signIn(tester, app.router);

      expect(location(app.router), '/dashboard');
      expect(tokens.access, isNotNull);
      expect(tokens.refresh, isNotNull);
      expect(backend.calls, contains('POST /auth/login/'));
      expect(find.text('Hello, Ada Admin'), findsOneWidget);
      // The login response already carries the profile, so no second request
      // should be needed to authenticate.
      expect(backend.calls, isNot(contains('GET /auth/me/')));
    });

    testWidgets('submitting the form does not replace the form with the splash '
        'screen', (tester) async {
      final backend = FakeBackend();
      final tokens = FakeTokenStore();
      final app = await pumpAuthApp(tester, backend: backend, tokens: tokens);

      app.router.go('/login');
      await settleFor(tester);
      await tester.enterText(find.byType(TextFormField).at(0), 'admin');
      await tester.enterText(find.byType(TextFormField).at(1), 'secret');
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));

      expect(find.byType(SplashPage), findsNothing);
      expect(find.byType(LoginPage), findsOneWidget);

      await settleFor(tester);
      expect(location(app.router), '/dashboard');
    });

    testWidgets('invalid credentials stay on the login page with a visible '
        'error', (tester) async {
      final backend = FakeBackend()..loginStatus = 401;
      final tokens = FakeTokenStore();
      final app = await pumpAuthApp(tester, backend: backend, tokens: tokens);

      await signIn(tester, app.router);

      expect(location(app.router), '/login');
      expect(find.byType(LoginPage), findsOneWidget);
      expect(
        find.text('No active account found with the given credentials'),
        findsOneWidget,
      );
      expect(app.container.read(authControllerProvider).valueOrNull, isNull);
      expect(tokens.access, isNull);
    });

    testWidgets('a login response without a profile falls back to /auth/me/', (
      tester,
    ) async {
      final backend = FakeBackend()..includeLoginProfile = false;
      final tokens = FakeTokenStore();
      final app = await pumpAuthApp(tester, backend: backend, tokens: tokens);

      await signIn(tester, app.router);

      expect(location(app.router), '/dashboard');
      expect(backend.calls, contains('GET /auth/me/'));
      expect(find.text('Hello, Ada Admin'), findsOneWidget);
    });

    testWidgets('failed profile retrieval after a good password does not '
        'leave the app authenticated', (tester) async {
      final backend = FakeBackend()
        ..includeLoginProfile = false
        ..meStatus = 500;
      final tokens = FakeTokenStore();
      final app = await pumpAuthApp(tester, backend: backend, tokens: tokens);

      await signIn(tester, app.router);

      expect(location(app.router), '/login');
      expect(app.container.read(authControllerProvider).valueOrNull, isNull);
      expect(tokens.access, isNull);
      expect(find.byType(SnackBar), findsOneWidget);
    });

    testWidgets('a session that cannot be written is not reported as a '
        'successful login', (tester) async {
      final backend = FakeBackend();
      final tokens = FakeTokenStore()..failWrites = true;
      final app = await pumpAuthApp(tester, backend: backend, tokens: tokens);

      await signIn(tester, app.router);

      expect(location(app.router), '/login');
      expect(app.container.read(authControllerProvider).valueOrNull, isNull);
      expect(find.byType(SnackBar), findsOneWidget);
    });

    testWidgets('a session that cannot be read back is not reported as a '
        'successful login', (tester) async {
      final backend = FakeBackend();
      final tokens = FakeTokenStore()..failReads = true;
      final app = await pumpAuthApp(tester, backend: backend, tokens: tokens);

      await signIn(tester, app.router);

      expect(location(app.router), '/login');
      expect(app.container.read(authControllerProvider).valueOrNull, isNull);
      expect(find.textContaining('could not save the session'), findsOneWidget);
    });

    testWidgets('a backend outage during login keeps the user unauthenticated '
        'and recovers on retry', (tester) async {
      final backend = FakeBackend()..offline = true;
      final tokens = FakeTokenStore();
      final app = await pumpAuthApp(tester, backend: backend, tokens: tokens);

      await signIn(tester, app.router);

      expect(location(app.router), '/login');
      expect(tokens.access, isNull);
      expect(find.textContaining('Cannot reach'), findsOneWidget);

      backend.offline = false;
      await signIn(tester, app.router, settle: false);
      await settleFor(tester);

      expect(location(app.router), '/dashboard');
    });

    testWidgets('signing out and back in reaches the dashboard again', (
      tester,
    ) async {
      final backend = FakeBackend();
      final tokens = FakeTokenStore();
      final app = await pumpAuthApp(tester, backend: backend, tokens: tokens);

      await signIn(tester, app.router);
      expect(location(app.router), '/dashboard');

      await app.container.read(authControllerProvider.notifier).logout();
      await settleFor(tester);

      expect(location(app.router), startsWith('/login'));
      expect(tokens.access, isNull);
      expect(app.container.read(authControllerProvider).valueOrNull, isNull);

      await signIn(tester, app.router);
      expect(location(app.router), '/dashboard');
    });
  });

  group('session restore', () {
    testWidgets('a valid stored session shows the splash then the dashboard', (
      tester,
    ) async {
      final backend = FakeBackend(access: 'stored-access');
      final tokens = FakeTokenStore(
        access: 'stored-access',
        refresh: 'stored-refresh',
      );
      final app = await pumpAuthApp(
        tester,
        backend: backend,
        tokens: tokens,
        settle: false,
      );

      await tester.pump();
      expect(find.byType(SplashPage), findsOneWidget);

      await settleFor(tester);

      expect(location(app.router), '/dashboard');
      expect(backend.calls, contains('GET /auth/me/'));
    });

    testWidgets('an expired access token is refreshed transparently', (
      tester,
    ) async {
      final backend = FakeBackend(access: 'fresh-access');
      final tokens = FakeTokenStore(
        access: 'expired-access',
        refresh: 'stored-refresh',
      );
      final app = await pumpAuthApp(tester, backend: backend, tokens: tokens);

      expect(location(app.router), '/dashboard');
      expect(backend.calls, contains('POST /auth/refresh/'));
      expect(tokens.access, backend.access);
      expect(tokens.access, isNot('expired-access'));
    });

    testWidgets('a rejected refresh token returns to the login page', (
      tester,
    ) async {
      final backend = FakeBackend(access: 'server-access')..refreshStatus = 401;
      final tokens = FakeTokenStore(
        access: 'expired-access',
        refresh: 'rejected-refresh',
      );
      final app = await pumpAuthApp(tester, backend: backend, tokens: tokens);

      expect(location(app.router), '/login');
      expect(tokens.access, isNull);
      expect(tokens.refresh, isNull);
      expect(app.container.read(authControllerProvider).valueOrNull, isNull);
    });

    testWidgets('a slow restore cannot overwrite a session that signed in '
        'while it was running', (tester) async {
      final backend = FakeBackend(access: 'stored-access')
        ..meDelay = const Duration(milliseconds: 700)
        ..meProfile = {
          ...FakeBackend.defaultProfile,
          'id': 99,
          'username': 'stale-user',
          'display_name': 'Stale User',
        };
      final tokens = FakeTokenStore(
        access: 'stored-access',
        refresh: 'stored-refresh',
      );
      final app = await pumpAuthApp(
        tester,
        backend: backend,
        tokens: tokens,
        settle: false,
      );

      // The restore is still in flight; the user signs in.
      await tester.pump(const Duration(milliseconds: 50));
      final login = app.container
          .read(authControllerProvider.notifier)
          .login('admin', 'secret');

      await settleFor(tester);
      final user = await login;

      expect(user.username, 'admin');
      final current = app.container.read(authControllerProvider).valueOrNull;
      expect(current?.username, 'admin');
      expect(current?.id, 7);
    });
  });

  group('public access', () {
    testWidgets('an unauthenticated visitor can use the public reservation '
        'homepage', (tester) async {
      final backend = FakeBackend();
      final tokens = FakeTokenStore();
      final app = await pumpAuthApp(tester, backend: backend, tokens: tokens);

      // A fresh launch lands on the sign-in screen, but the public site stays
      // reachable without a session.
      app.router.go('/');
      await settleFor(tester);

      expect(find.byType(PublicHomePage), findsOneWidget);
      expect(location(app.router), '/');

      app.router.go('/reserve');
      await settleFor(tester);

      expect(location(app.router), '/reserve');
      expect(
        backend.calls.any((call) => call.contains('/auth/login/')),
        isFalse,
      );
    });
  });
}
