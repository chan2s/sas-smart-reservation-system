import 'package:flutter_test/flutter_test.dart';
import 'package:gso_reserve/core/network/api_exception.dart';
import 'package:gso_reserve/features/offline/data/app_database.dart';
import 'package:gso_reserve/features/offline/data/cache_repository.dart';
import 'package:gso_reserve/features/offline/data/queue_repository.dart';

void main() {
  late AppDatabase db;
  late CacheRepository cache;
  late QueueRepository queue;

  setUp(() {
    db = AppDatabase.memory();
    cache = CacheRepository(db);
    queue = QueueRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  test('cache snapshots are isolated per account', () async {
    await cache.put(1, 'facilities', {'name': 'Owner one'});
    await cache.put(2, 'facilities', {'name': 'Owner two'});

    final first = await cache.get(1, 'facilities');
    final second = await cache.get(2, 'facilities');

    expect((first!.data as Map)['name'], 'Owner one');
    expect((second!.data as Map)['name'], 'Owner two');

    await cache.clearOwner(1);
    expect(await cache.get(1, 'facilities'), isNull);
    expect(await cache.get(2, 'facilities'), isNotNull);
  });

  test('cache fetch falls back only for transport failures', () async {
    await cache.put(1, 'reservations', {'count': 1});
    final offline = await cache.fetch<Map<String, dynamic>>(
      ownerId: 1,
      key: 'reservations',
      fetch: () async => throw _network(),
      encode: (value) => value,
      decode: (data) => data as Map<String, dynamic>,
    );
    expect(offline.fromCache, isTrue);

    expect(
      () => cache.fetch<Map<String, dynamic>>(
        ownerId: 1,
        key: 'reservations',
        fetch: () async => throw _forbidden(),
        encode: (value) => value,
        decode: (data) => data as Map<String, dynamic>,
      ),
      throwsA(isA<Exception>()),
    );
  });

  test('authenticated create is queued once per client request id', () async {
    final payload = {'event_name': 'Seminar', 'client_request_id': 'fixed-key'};
    await queue.enqueueCreate(
      ownerId: 1,
      payload: payload,
      clientRequestId: 'fixed-key',
    );
    await queue.enqueueCreate(
      ownerId: 1,
      payload: payload,
      clientRequestId: 'fixed-key',
    );

    final pending = await queue.pending(1);
    expect(pending, hasLength(1));
    expect(pending.single.clientRequestId, 'fixed-key');
    expect(pending.single.status, 'PENDING');
  });

  test('queue lifecycle marks retryable and terminal failures', () async {
    await queue.enqueueCreate(
      ownerId: 1,
      payload: {'event_name': 'A', 'client_request_id': 'k1'},
      clientRequestId: 'k1',
    );
    final first = (await queue.pending(1)).single;
    await queue.markFailure(
      first.id,
      1,
      retryable: true,
      error: 'network',
      attempts: 1,
    );
    expect((await queue.pending(1)).single.status, 'PENDING');
    expect((await queue.pending(1)).single.lastError, 'network');

    await queue.markFailure(
      first.id,
      1,
      retryable: false,
      error: 'validation',
      attempts: 2,
    );
    expect((await queue.pending(1)).single.status, 'FAILED');

    await queue.markSynced(first.id, 1, reference: 'R-1');
    final logs = await queue.logs(1);
    expect(logs.any((entry) => entry.message.contains('R-1')), isTrue);
  });
}

ApiException _network() => ApiException(status: 0, message: 'offline');
ApiException _forbidden() => ApiException(status: 403, message: 'forbidden');
