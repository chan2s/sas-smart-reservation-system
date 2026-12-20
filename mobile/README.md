# GSU Reserve — Flutter mobile client

Android-first client for the NORSU GSU facility and resource reservation
system. It talks to the existing Django REST API and keeps working through
internet loss and backend outages using a local SQLite cache and a small,
explicit synchronization queue.

## Stack

- Flutter / Dart
- Riverpod (`flutter_riverpod`) for state and dependency injection
- GoRouter for navigation
- Dio for HTTP (shared client, token refresh, session expiry)
- Drift + SQLite (`drift`, `sqlite3_flutter_libs`, `path_provider`) for offline
  storage, run on a background isolate
- `connectivity_plus` for connectivity changes
- `flutter_secure_storage` for access/refresh tokens (never SQLite)
- `uuid` for the reservation idempotency key (`client_request_id`)
- `workmanager` for a best-effort Android background sync every 15 minutes

## Run

```bash
flutter pub get

# Debug build: defaults to the Android Emulator development API.
flutter run

# Explicit local backend on a physical phone:
flutter run --dart-define=API_BASE_URL=http://192.168.1.5:8000

# Production APK:
flutter build apk --release --dart-define=API_BASE_URL=https://sasreserve.pgsytems.asia
```

Environment selection is centralized in `lib/core/config/app_env.dart`.
`API_BASE_URL` is the server origin; the app adds `/api`. See
[`ENVIRONMENT_SETUP.md`](ENVIRONMENT_SETUP.md) for emulator, LAN, release,
firewall, and Django `ALLOWED_HOSTS` setup.

## Offline-first behaviour

- **Reads** come from the local cache first; a fresh server response is written
  back and emitted when available. Facilities, equipment, reservations,
  dashboard summary and notifications all work offline after one successful
  load.
- **Creates** of authenticated reservations can be saved on the device when the
  server is unreachable. Each draft has a stable UUID sent as
  `client_request_id` plus `offline_queued: true`, so retries cannot create
  duplicates.
- **Updates/deletes** are limited to local drafts. Server-owned reservations,
  approvals, check-ins, payments and public submissions remain online-only.
- **Sync** runs on startup, app resume, connectivity recovery, backoff timers
  and manual request. It probes `GET /health/` (connectivity alone is not
  enough), uses atomic queue claims and exponential backoff, and persists the
  last successful sync and error.
- **Drafts are never confirmations.** They are labelled "NOT SUBMITTED" until
  Django accepts them; offline data never fabricates approval, payment,
  availability or a booked slot.
- **Equipment allocation follows Django.** The reservation form reads
  facility-scoped assignments and schedule-specific availability, including
  allocation type, equipment status and maintenance. Fixed facility equipment
  stays tied to its assigned facility; the client does not calculate overlap
  availability or treat it as shared stock.
- **Smart recommendations are calculated by Django.** The form sends the event
  type, facility, schedule and expected participants to
  `/availability/resources/` (or the public recommendation endpoint). Chair
  quantity follows the facility's configured rule (`FIXED`, `PER_PARTICIPANT`,
  `PER_GROUP`, `THRESHOLD`); the app only displays and applies the result. The
  panel shows the recommended quantity, the selected quantity, the server's
  reason and whether the selection meets the recommendation. Editing a
  quantity by hand stops automatic changes for that item.
- **Availability is re-verified live.** Selecting a facility, changing the
  date or times, or changing a quantity triggers a debounced (350 ms) check
  against `/availability/check/`; stale responses are discarded. Cached values
  are labelled unverified, and submission always re-checks availability.
- **Account isolation**: account-specific caches and drafts are keyed by user
  ID and cleared on logout / session expiry. Shared facility and equipment
  reference data is kept.

Full design, schema, retry table and limitations:
[`../docs/OFFLINE_FIRST_ARCHITECTURE.md`](../docs/OFFLINE_FIRST_ARCHITECTURE.md)
(Part B).

### Local storage dependencies

`drift`, `sqlite3_flutter_libs`, `path_provider`, `path`, `connectivity_plus`,
`uuid` and `workmanager` are production dependencies; `drift_dev` and
`build_runner` are development dependencies. Drift code lives in
`lib/features/offline/data/app_database.dart`; regenerate it after changing a
table:

```bash
dart run build_runner build
```

The database file remains `gso_reserve.sqlite` in the application documents
directory so existing installs keep cached records and pending drafts (current
schema version: 2). Facility resource responses are JSON snapshots, so new API
fields sync into the existing cache without a table migration.

## Tests and checks

```bash
dart format lib test
flutter analyze
flutter test
flutter build apk --debug
```

Offline coverage lives in `test/unit/offline_sync_test.dart` and
`test/unit/offline_queue_test.dart`; authentication/router coverage lives in
`test/unit/auth_flow_test.dart`, `auth_startup_test.dart` and the widget tests.

## Project layout

```
lib/
  app.dart                 app shell + global offline status bar
  core/                    config, Dio client, secure storage, router, theme
  features/
    auth/                  login, restore, token refresh integration
    reservations/          list/detail/wizard, cached repository calls
    catalog/               facilities/equipment/orgs + cache-first reads
    notifications/         cached notification page
    offline/               Drift database, cache/queue repositories,
                           sync controller, status bar, offline screen
  shared/                  models and Riverpod providers
```

## Known limitations

- Background sync is best-effort: Android WorkManager runs about every 15
  minutes, and the OS may delay it. In-app triggers (startup, resume,
  connectivity, timers) remain primary. iOS background tasks are not
  configured.
- `workmanager_android` currently applies the Kotlin Gradle Plugin; Flutter
  prints a forward-compatibility warning, but the debug APK builds with the
  current toolchain.
- Offline drafts cannot carry approval-letter files.
- Availability, fees and permissions are always revalidated by Django.
- The SQLite cache is not encrypted; sensitive data is limited to what the
  signed-in account was already authorized to read and is cleared on logout.
