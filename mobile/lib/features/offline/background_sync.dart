import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:workmanager/workmanager.dart';

import '../../core/logging/debug_log.dart';
import '../../core/network/connectivity_service.dart';
import '../../core/storage/token_store.dart';
import '../../shared/models/json.dart';
import '../../shared/providers.dart';
import '../auth/domain/user.dart';
import '../auth/presentation/auth_controller.dart';
import 'data/app_database.dart';
import 'data/cache_repository.dart';
import 'data/queue_repository.dart';
import 'domain/sync_controller.dart';

/// Best-effort periodic synchronization while the app is not in the
/// foreground. The in-app triggers (startup, resume, connectivity) remain the
/// primary path; this is a safety net for drafts that outlive the process.
const backgroundSyncTask = 'gso-offline-sync';

@pragma('vm:entry-point')
void backgroundSyncDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    if (task != backgroundSyncTask) return true;
    // A background isolate does not automatically register Flutter plugins.
    DartPluginRegistrant.ensureInitialized();
    return runBackgroundSync();
  });
}

/// Registers the OS job on Android. Never blocks the first frame: the caller
/// fires this without awaiting it.
Future<void> initializeBackgroundSync() async {
  if (!Platform.isAndroid) return;
  try {
    await Workmanager().initialize(backgroundSyncDispatcher);
    await Workmanager().registerPeriodicTask(
      backgroundSyncTask,
      backgroundSyncTask,
      frequency: const Duration(minutes: 15),
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
    );
  } catch (error, stackTrace) {
    // Registration is optional: the app still synchronizes on every foreground
    // trigger. Never let a scheduler problem crash startup.
    httpLog(
      'Background sync registration failed',
      error: error,
      stackTrace: stackTrace,
    );
  }
}

/// Headless entry point. Returns true when there was nothing to do or the
/// attempt completed; false lets WorkManager apply its own retry policy.
Future<bool> runBackgroundSync() async {
  AppDatabase? database;
  ProviderContainer? container;
  try {
    final tokens = TokenStore();
    final access = await tokens.readAccess().timeout(
      const Duration(seconds: 5),
    );
    if (access == null || access.isEmpty) return true;

    database = AppDatabase(openAppDatabase());
    final cache = CacheRepository(database);
    final ownerId = await cache.lastOwnerId();
    if (ownerId == null) return true;

    final cachedProfile = await cache.getProfile(ownerId);
    if (cachedProfile == null || cachedProfile.data is! Map) return true;
    final user = AppUser.fromJson(jsonMap(cachedProfile.data));
    if (user.id <= 0) return true;

    final queue = QueueRepository(database);
    if ((await queue.pending(ownerId)).isEmpty) return true;

    container = ProviderContainer(
      overrides: [
        tokenStoreProvider.overrideWithValue(tokens),
        appDatabaseProvider.overrideWithValue(database),
        connectivityServiceProvider.overrideWithValue(
          const _BackgroundConnectivity(),
        ),
        // The cached profile is only used to seed the session; the API client
        // still sends the stored access token and the server remains the only
        // authority on what may be written.
        authControllerProvider.overrideWith(() => _SeededAuthController(user)),
      ],
    );
    // SyncController only boots for an authenticated account. Wait for the
    // seeded session before reading it, otherwise the background run can
    // observe the initial loading state and return without syncing.
    await container.read(authControllerProvider.future);
    final sync = container.read(syncControllerProvider.notifier);
    await sync.ready;
    await sync.syncNow();
    return true;
  } catch (error, stackTrace) {
    httpLog(
      'Background synchronization failed',
      error: error,
      stackTrace: stackTrace,
    );
    return false;
  } finally {
    container?.dispose();
    if (database != null) {
      try {
        await database.close();
      } catch (_) {
        // The task outcome is already decided; a close failure must not turn a
        // successful sync into a scheduler-level failure.
      }
    }
  }
}

/// Background tasks do not need connectivity events: the `/health/` probe is
/// the authoritative gate for this single run.
class _BackgroundConnectivity implements ConnectivityService {
  const _BackgroundConnectivity();

  @override
  Stream<bool> get onlineChanges => const Stream.empty();

  @override
  Future<bool> isOnline() async => true;
}

class _SeededAuthController extends AuthController {
  _SeededAuthController(this._user);

  final AppUser _user;

  @override
  Future<AppUser?> build() async => _user;
}
