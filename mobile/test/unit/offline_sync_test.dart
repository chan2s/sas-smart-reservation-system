import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gso_reserve/core/network/api_client.dart';
import 'package:gso_reserve/core/network/api_exception.dart';
import 'package:gso_reserve/core/network/connectivity_service.dart';
import 'package:gso_reserve/core/storage/token_store.dart';
import 'package:gso_reserve/features/auth/presentation/auth_controller.dart';
import 'package:gso_reserve/features/catalog/data/catalog_repository.dart';
import 'package:gso_reserve/features/offline/data/app_database.dart';
import 'package:gso_reserve/features/offline/data/cache_repository.dart';
import 'package:gso_reserve/features/offline/data/queue_repository.dart';
import 'package:gso_reserve/features/offline/domain/sync_backoff.dart';
import 'package:gso_reserve/features/offline/domain/sync_controller.dart';
import 'package:gso_reserve/features/reservations/data/reservation_repository.dart';
import 'package:gso_reserve/shared/providers.dart';

const _ownerId = 7;

const _profile = <String, dynamic>{
  'id': _ownerId,
  'username': 'requester',
  'first_name': 'Rita',
  'last_name': 'Requester',
  'email': 'rita@example.com',
  'role': 'REQUESTER',
  'organization': 'NORSU',
  'display_name': 'Rita Requester',
  'is_approved': true,
  'can_create_reservations': true,
};

class FakeTokenStore extends TokenStore {
  FakeTokenStore({this.access = 'test-access', this.refresh = 'test-refresh'});

  String? access;
  String? refresh;

  @override
  Future<String?> readAccess() async => access;

  @override
  Future<String?> readRefresh() async => refresh;

  @override
  Future<void> save({required String access, String? refresh}) async {
    this.access = access;
    if (refresh != null && refresh.isNotEmpty) this.refresh = refresh;
  }

  @override
  Future<void> clear() async {
    access = null;
    refresh = null;
  }
}

class FakeConnectivity implements ConnectivityService {
  FakeConnectivity({this.online = true});

  bool online;
  final _controller = StreamController<bool>.broadcast();

  @override
  Stream<bool> get onlineChanges => _controller.stream;

  @override
  Future<bool> isOnline() async => online;

  void setOnline(bool value) {
    online = value;
    _controller.add(value);
  }

  Future<void> dispose() => _controller.close();
}

class FakeReservationApi {
  bool offline = false;
  bool healthy = true;
  int createStatus = 201;
  int createCalls = 0;
  bool unauthorized = false;
  int refreshStatus = 401;
  final List<Map<String, dynamic>> createBodies = [];

  Future<ResponseBody> respond(RequestOptions options) async {
    if (options.path.contains('/auth/refresh/')) {
      if (refreshStatus >= 400) {
        return _json({'detail': 'Refresh token expired'}, refreshStatus);
      }
      return _json({'access': 'refreshed-access'}, 200);
    }
    if (options.path.contains('/auth/me/')) {
      return _json(_profile, 200);
    }
    if (options.path.contains('/health/')) {
      if (offline) throw _transport(options);
      return _json({'status': 'ok'}, healthy ? 200 : 503);
    }
    if (offline) throw _transport(options);
    if (unauthorized) {
      return _json({
        'detail': 'Authentication credentials were not provided.',
      }, 401);
    }
    if (options.path.endsWith('/reservations/') && options.method == 'POST') {
      createCalls++;
      createBodies.add(Map<String, dynamic>.from(options.data as Map));
      if (offline) throw _transport(options);
      if (createStatus >= 400) {
        return _json({
          'detail': 'The requested schedule is unavailable.',
        }, createStatus);
      }
      final payload = options.data as Map;
      return _json({
        'id': 55,
        'reservation_id': 'R-55',
        'event_name': payload['event_name'] ?? 'Event',
        'facility_id': payload['facility_id'] ?? 1,
        'facility': 'Gymnasium',
        'date': payload['date'] ?? '2026-12-20',
        'start_time': payload['start_time'] ?? '08:00',
        'end_time': payload['end_time'] ?? '10:00',
        'status': 'PENDING',
        'status_label': 'Pending',
      }, 201);
    }
    return _json({'detail': 'Not found'}, 404);
  }

  DioException _transport(RequestOptions options) => DioException(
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
  FakeAdapter(this.api);

  final FakeReservationApi api;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => api.respond(options);

  @override
  void close({bool force = false}) {}
}

Future<ProviderContainer> _container({
  required AppDatabase database,
  required FakeReservationApi api,
  required FakeTokenStore tokens,
  required FakeConnectivity connectivity,
  bool disposeOnTearDown = true,
}) async {
  final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api'))
    ..httpClientAdapter = FakeAdapter(api);
  final container = ProviderContainer(
    overrides: [
      tokenStoreProvider.overrideWithValue(tokens),
      appDatabaseProvider.overrideWithValue(database),
      connectivityServiceProvider.overrideWithValue(connectivity),
      apiClientProvider.overrideWith(
        (ref) => ApiClient(tokenStore: tokens, dio: dio),
      ),
    ],
  );
  if (disposeOnTearDown) addTearDown(container.dispose);
  await container.read(authControllerProvider.future);
  return container;
}

Future<void> _waitUntil(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for the expected state.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Map<String, dynamic> _payload({String? clientRequestId}) => {
  'facility_id': 1,
  'date': '2026-12-20',
  'start_time': '08:00',
  'end_time': '10:00',
  'event_name': 'Leadership Summit',
  'event_type': 'SEMINAR',
  'purpose': 'Student leadership training',
  'expected_participants': 40,
  if (clientRequestId != null) 'client_request_id': clientRequestId,
};

void main() {
  group('local database', () {
    late AppDatabase db;
    late CacheRepository cache;

    setUp(() {
      db = AppDatabase.memory();
      cache = CacheRepository(db);
    });

    tearDown(() => db.close());

    test('creates the v2 schema and stores typed entities', () async {
      expect(db.schemaVersion, 2);

      await cache.putFacilities([
        {'id': 1, 'name': 'Gymnasium', 'is_active': true},
      ]);
      await cache.putEquipment([
        {'id': 3, 'name': 'Projector', 'is_active': true},
      ]);
      await cache.putOrganizations(_ownerId, [
        {'id': 9, 'organization_name': 'GSO'},
      ]);

      final facilities = await cache.facilities();
      final equipment = await cache.equipment();
      final organizations = await cache.organizations(_ownerId);

      expect((facilities!.data as List).single['name'], 'Gymnasium');
      expect((equipment!.data as List).single['name'], 'Projector');
      expect((organizations!.data as List).single['organization_name'], 'GSO');
    });

    test('migrates a v1 database without losing cached snapshots', () async {
      final executor = NativeDatabase.memory(
        setup: (raw) {
          raw.execute(
            'CREATE TABLE cached_snapshots ('
            'owner_id INTEGER NOT NULL, cache_key TEXT NOT NULL, '
            'payload TEXT NOT NULL, fetched_at INTEGER NOT NULL, '
            'PRIMARY KEY (owner_id, cache_key))',
          );
          raw.execute(
            'CREATE TABLE cached_profiles ('
            'owner_id INTEGER NOT NULL PRIMARY KEY, payload TEXT NOT NULL, '
            'fetched_at INTEGER NOT NULL)',
          );
          raw.execute(
            'CREATE TABLE pending_operations ('
            'id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, '
            'owner_id INTEGER NOT NULL, kind TEXT NOT NULL, '
            'payload TEXT NOT NULL, client_request_id TEXT NOT NULL, '
            "status TEXT NOT NULL DEFAULT 'PENDING', "
            'attempts INTEGER NOT NULL DEFAULT 0, last_error TEXT NULL, '
            'created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)',
          );
          raw.execute(
            'CREATE TABLE sync_log_entries ('
            'id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, '
            'owner_id INTEGER NOT NULL, message TEXT NOT NULL, '
            "level TEXT NOT NULL DEFAULT 'info', created_at INTEGER NOT NULL)",
          );
          raw.execute(
            'CREATE TABLE app_metadata ('
            'key TEXT NOT NULL PRIMARY KEY, value TEXT NOT NULL)',
          );
          raw.execute(
            'INSERT INTO cached_snapshots VALUES '
            "(1, 'reservations', '{\"count\":1}', 1700000000)",
          );
          raw.execute('PRAGMA user_version = 1');
        },
      );
      final upgraded = AppDatabase(executor);
      addTearDown(upgraded.close);

      final preserved = await upgraded.readSnapshot(1, 'reservations');
      expect(preserved, isNotNull);
      expect(preserved!.payload, '{"count":1}');

      // The new typed tables and retry columns are usable after the upgrade.
      await upgraded.replaceFacilities([
        CachedEntityRow(
          id: 2,
          payload: '{"id":2,"name":"Covered Court"}',
          fetchedAt: DateTime.now(),
        ),
      ], DateTime.now());
      expect(await upgraded.readFacilities(), hasLength(1));

      final id = await upgraded.insertOperation(
        ownerId: 1,
        kind: QueueRepository.kindReservationCreate,
        payload: '{"event_name":"A"}',
        clientRequestId: 'v1-upgrade-key',
        now: DateTime.now(),
      );
      await upgraded.updateOperation(
        id,
        status: 'PENDING',
        nextAttemptAt: DateTime.now().add(const Duration(minutes: 1)),
        now: DateTime.now(),
      );
      final rows = await upgraded.pendingForOwner(1);
      expect(rows.single.nextAttemptAt, isNotNull);
    });

    test(
      'cache failures degrade to a network read instead of throwing',
      () async {
        final closed = AppDatabase.memory();
        await closed.close();
        final unavailable = CacheRepository(closed);

        expect(await unavailable.get(1, 'anything'), isNull);
        expect(await unavailable.facilities(), isNull);
        expect(await unavailable.reservations(1), isEmpty);
        // Writes are best-effort and must not fail a screen or a refresh.
        await unavailable.put(1, 'anything', {'a': 1});
        await unavailable.putFacilities([
          {'id': 1, 'name': 'Gym'},
        ]);
      },
    );

    test(
      'clearing one account preserves another account sync metadata',
      () async {
        final queue = QueueRepository(db);
        await queue.setLastSync(1, DateTime(2026, 12, 1));
        await queue.setLastSync(2, DateTime(2026, 12, 2));
        await queue.setLastError(2, 'account two error');

        await cache.clearOwner(1);

        expect(await queue.lastSync(1), isNull);
        expect(await queue.lastSync(2), isNotNull);
        expect(await queue.lastError(2), 'account two error');
      },
    );

    test('keeps reservations and queue rows isolated per account', () async {
      await cache.putReservations(1, [
        {'id': 10, 'status': 'APPROVED', 'date': '2026-12-01'},
      ]);
      await cache.putReservations(2, [
        {'id': 10, 'status': 'PENDING', 'date': '2026-12-02'},
      ]);

      expect((await cache.reservation(1, 10))!.data['status'], 'APPROVED');
      expect((await cache.reservation(2, 10))!.data['status'], 'PENDING');

      final queue = QueueRepository(db);
      await queue.enqueueCreate(
        ownerId: 1,
        payload: {'event_name': 'One', 'client_request_id': 'one'},
        clientRequestId: 'one',
      );
      await queue.enqueueCreate(
        ownerId: 2,
        payload: {'event_name': 'Two', 'client_request_id': 'two'},
        clientRequestId: 'two',
      );

      await cache.clearOwner(1);

      expect(await cache.reservation(1, 10), isNull);
      expect(await cache.reservation(2, 10), isNotNull);
      expect(await queue.pending(1), isEmpty);
      expect(await queue.pending(2), hasLength(1));
    });
  });

  group('cache-first repository', () {
    test('serves cached facilities when the backend is unreachable', () async {
      final db = AppDatabase.memory();
      addTearDown(db.close);
      final cache = CacheRepository(db);
      await cache.putFacilities([
        {'id': 1, 'name': 'Gymnasium', 'is_active': true, 'capacity': 500},
      ]);

      final api = FakeReservationApi()..offline = true;
      final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api'))
        ..httpClientAdapter = FakeAdapter(api);
      final repository = CatalogRepository(
        ApiClient(tokenStore: FakeTokenStore(), dio: dio),
        cache: cache,
      );

      final first = await repository.watchFacilities().first;
      expect(first.single.name, 'Gymnasium');

      final detail = await repository.watchFacility(1).first;
      expect(detail.name, 'Gymnasium');
    });

    test('serves the cached reservation page after a restart', () async {
      final db = AppDatabase.memory();
      addTearDown(db.close);
      final cache = CacheRepository(db);
      final key = 'reservations:1:::::';
      final reservation = {
        'id': 10,
        'reservation_id': 'R-10',
        'event_name': 'Cached event',
        'facility_id': 1,
        'facility': 'Gymnasium',
        'date': '2026-12-20',
        'start_time': '08:00',
        'end_time': '10:00',
        'status': 'PENDING',
        'status_label': 'Pending',
      };
      await cache.put(_ownerId, key, {
        'count': 1,
        'next': null,
        'previous': null,
        'results': [reservation],
      });
      await cache.putReservations(_ownerId, [reservation]);

      final api = FakeReservationApi()..offline = true;
      final dio = Dio(BaseOptions(baseUrl: 'http://localhost/api'))
        ..httpClientAdapter = FakeAdapter(api);
      final repository = ReservationRepository(
        ApiClient(tokenStore: FakeTokenStore(), dio: dio),
        cache: cache,
      );

      final page = await repository.listCached(ownerId: _ownerId);
      expect(page.fromCache, isTrue);
      expect(page.value.count, 1);
      expect(page.value.results.single.eventName, 'Cached event');

      final detail = await repository.detailCached(ownerId: _ownerId, id: 10);
      expect(detail.fromCache, isTrue);
      expect(detail.value.id, 10);
    });
  });

  group('synchronization', () {
    test('offline startup exposes pending drafts without a request', () async {
      final db = AppDatabase.memory();
      addTearDown(db.close);
      final queue = QueueRepository(db);
      await queue.enqueueCreate(
        ownerId: _ownerId,
        payload: _payload(clientRequestId: 'persisted'),
        clientRequestId: 'persisted',
      );

      final api = FakeReservationApi();
      final connectivity = FakeConnectivity(online: false);
      addTearDown(connectivity.dispose);
      final container = await _container(
        database: db,
        api: api,
        tokens: FakeTokenStore(),
        connectivity: connectivity,
      );

      final notifier = container.read(syncControllerProvider.notifier);
      await notifier.ready;

      final state = container.read(syncControllerProvider);
      expect(state.online, isFalse);
      expect(state.pendingCount, 1);
      expect(state.failedCount, 0);
      expect(api.createCalls, 0);
    });

    test('saves an eligible reservation draft with a stable UUID', () async {
      final db = AppDatabase.memory();
      addTearDown(db.close);
      final api = FakeReservationApi()..offline = true;
      final connectivity = FakeConnectivity(online: false);
      addTearDown(connectivity.dispose);
      final container = await _container(
        database: db,
        api: api,
        tokens: FakeTokenStore(),
        connectivity: connectivity,
      );
      final notifier = container.read(syncControllerProvider.notifier);
      await notifier.ready;

      final item = await notifier.queueReservation(_payload());

      expect(item.clientRequestId, isNotEmpty);
      expect(item.payload['client_request_id'], item.clientRequestId);
      expect(item.payload['offline_queued'], isTrue);
      expect(item.isLocalDraft, isTrue);
      expect(item.status, isNot('APPROVED'));
      expect(container.read(syncControllerProvider).pendingCount, 1);

      // Re-queueing the same key is idempotent.
      await notifier.queueReservation(
        _payload(clientRequestId: item.clientRequestId),
      );
      expect(container.read(syncControllerProvider).pendingCount, 1);
    });

    test('session expiry preserves the draft but clears cached data', () async {
      final db = AppDatabase.memory();
      addTearDown(db.close);
      final cache = CacheRepository(db);
      final queue = QueueRepository(db);
      await queue.enqueueCreate(
        ownerId: _ownerId,
        payload: _payload(clientRequestId: 'expiry-key'),
        clientRequestId: 'expiry-key',
      );
      await cache.putReservations(_ownerId, [
        {'id': 10, 'status': 'PENDING', 'date': '2026-12-20'},
      ]);

      final api = FakeReservationApi();
      final connectivity = FakeConnectivity();
      addTearDown(connectivity.dispose);
      final container = await _container(
        database: db,
        api: api,
        tokens: FakeTokenStore(),
        connectivity: connectivity,
      );
      expect(container.read(authControllerProvider).valueOrNull, isNotNull);

      api.unauthorized = true;
      await expectLater(
        container.read(apiClientProvider).get<dynamic>('/reservations/'),
        throwsA(isA<ApiException>()),
      );
      await _waitUntil(
        () => container.read(authControllerProvider).valueOrNull == null,
      );

      // The draft is not a server record, so it survives expiry; cached
      // server-owned data is cleared.
      expect(await queue.pending(_ownerId), hasLength(1));
      expect(await cache.reservation(_ownerId, 10), isNull);
    });

    test('a claim held elsewhere is deferred without sending twice', () async {
      final db = AppDatabase.memory();
      addTearDown(db.close);
      final api = FakeReservationApi()..offline = true;
      final connectivity = FakeConnectivity(online: false);
      addTearDown(connectivity.dispose);
      final container = await _container(
        database: db,
        api: api,
        tokens: FakeTokenStore(),
        connectivity: connectivity,
      );
      final notifier = container.read(syncControllerProvider.notifier);
      await notifier.ready;
      final item = await notifier.queueReservation(
        _payload(clientRequestId: 'other-worker-key'),
      );

      // Simulate a WorkManager isolate that atomically claimed the draft but
      // has not finished yet.
      expect(await db.claimOperation(item.id, DateTime.now()), isTrue);
      api.offline = false;
      connectivity.online = true;
      await notifier.syncNow();

      expect(api.createCalls, 0);
      expect((await db.operationCounts(_ownerId))['SYNCING'], 1);
      final state = container.read(syncControllerProvider);
      expect(state.pendingCount, 1);
      expect(state.nextRetryAt, isNotNull);
    });

    test('synchronizes a queued draft and records the success', () async {
      final db = AppDatabase.memory();
      addTearDown(db.close);
      final api = FakeReservationApi()..offline = true;
      final connectivity = FakeConnectivity(online: false);
      addTearDown(connectivity.dispose);
      final container = await _container(
        database: db,
        api: api,
        tokens: FakeTokenStore(),
        connectivity: connectivity,
      );
      final notifier = container.read(syncControllerProvider.notifier);
      await notifier.ready;
      await notifier.queueReservation(_payload(clientRequestId: 'sync-me'));

      api.offline = false;
      connectivity.setOnline(true);
      await notifier.syncNow();

      expect(api.createCalls, 1);
      expect(api.createBodies.single['client_request_id'], 'sync-me');
      expect(api.createBodies.single['offline_queued'], isTrue);
      final counts = await db.operationCounts(_ownerId);
      expect(counts['SYNCED'], 1);
      expect(container.read(syncControllerProvider).pendingCount, 0);
      expect(
        await container.read(queueRepositoryProvider).lastSync(_ownerId),
        isNotNull,
      );
    });

    test('concurrent sync triggers cannot send the same draft twice', () async {
      final db = AppDatabase.memory();
      addTearDown(db.close);
      final api = FakeReservationApi()..offline = true;
      final connectivity = FakeConnectivity(online: false);
      addTearDown(connectivity.dispose);
      final container = await _container(
        database: db,
        api: api,
        tokens: FakeTokenStore(),
        connectivity: connectivity,
      );
      final notifier = container.read(syncControllerProvider.notifier);
      await notifier.ready;
      await notifier.queueReservation(_payload(clientRequestId: 'once'));

      api.offline = false;
      connectivity.online = true;
      await Future.wait([notifier.syncNow(), notifier.syncNow()]);

      expect(api.createCalls, 1);
      expect((await db.operationCounts(_ownerId))['SYNCED'], 1);
    });

    test('retries after the backend recovers and keeps the same key', () async {
      final db = AppDatabase.memory();
      addTearDown(db.close);
      final api = FakeReservationApi()..healthy = false;
      final connectivity = FakeConnectivity();
      addTearDown(connectivity.dispose);
      final container = await _container(
        database: db,
        api: api,
        tokens: FakeTokenStore(),
        connectivity: connectivity,
      );
      final notifier = container.read(syncControllerProvider.notifier);
      await notifier.ready;
      await notifier.queueReservation(_payload(clientRequestId: 'retry-key'));

      await notifier.syncNow();
      expect(api.createCalls, 0);
      expect(container.read(syncControllerProvider).backendReachable, isFalse);
      expect(container.read(syncControllerProvider).pendingCount, 1);

      api
        ..healthy = true
        ..offline = false;
      await notifier.syncNow(force: true);

      expect(api.createCalls, 1);
      expect(api.createBodies.single['client_request_id'], 'retry-key');
      expect((await db.operationCounts(_ownerId))['SYNCED'], 1);
    });

    test('a permanent validation failure is kept and not retried', () async {
      final db = AppDatabase.memory();
      addTearDown(db.close);
      final api = FakeReservationApi()
        ..offline = true
        ..createStatus = 400;
      final connectivity = FakeConnectivity(online: false);
      addTearDown(connectivity.dispose);
      final container = await _container(
        database: db,
        api: api,
        tokens: FakeTokenStore(),
        connectivity: connectivity,
      );
      final notifier = container.read(syncControllerProvider.notifier);
      await notifier.ready;
      await notifier.queueReservation(_payload(clientRequestId: 'invalid'));

      api.offline = false;
      connectivity.online = true;
      await notifier.syncNow();

      expect((await db.operationCounts(_ownerId))['FAILED'], 1);
      final failed =
          (await container.read(queueRepositoryProvider).pending(_ownerId))
              .single;
      expect(failed.status, 'FAILED');
      expect(failed.payload['offline_queued'], isTrue);

      // Automatic sync never resends a permanently rejected operation.
      await notifier.syncNow(force: true);
      expect(api.createCalls, 1);
    });

    test('recovers a pending draft after an application restart', () async {
      final db = AppDatabase.memory();
      addTearDown(db.close);
      final api = FakeReservationApi()..offline = true;
      final firstConnectivity = FakeConnectivity(online: false);
      addTearDown(firstConnectivity.dispose);
      final tokens = FakeTokenStore();
      final first = await _container(
        database: db,
        api: api,
        tokens: tokens,
        connectivity: firstConnectivity,
        disposeOnTearDown: false,
      );
      final firstNotifier = first.read(syncControllerProvider.notifier);
      await firstNotifier.ready;
      await firstNotifier.queueReservation(
        _payload(clientRequestId: 'restart-key'),
      );
      first.dispose();

      final secondConnectivity = FakeConnectivity(online: false);
      addTearDown(secondConnectivity.dispose);
      final second = await _container(
        database: db,
        api: api,
        tokens: tokens,
        connectivity: secondConnectivity,
      );
      final secondNotifier = second.read(syncControllerProvider.notifier);
      await secondNotifier.ready;

      final state = second.read(syncControllerProvider);
      expect(state.pendingCount, 1);
      expect(state.items.single.clientRequestId, 'restart-key');
    });
  });

  test('retry delays grow exponentially and stay bounded', () {
    expect(retryDelayForAttempt(1), const Duration(seconds: 30));
    expect(retryDelayForAttempt(2), const Duration(seconds: 60));
    expect(retryDelayForAttempt(3), const Duration(seconds: 120));
    expect(retryDelayForAttempt(99), const Duration(hours: 1));
  });
}
