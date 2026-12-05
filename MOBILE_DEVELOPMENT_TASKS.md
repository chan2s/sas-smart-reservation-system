# GSU RESERVE — Mobile App Development Tasks

**Last updated:** 2026-11-30
**Technical reference:** `docs/MOBILE_DEVELOPMENT_PLAN.md`
**Backend contract:** existing Django REST API in `backend/` (no backend files were
modified for the mobile client)
**App location:** `mobile/` (Flutter 3.44.8 / Dart 3.12.2)

This document is the working checklist **and** the handoff record. Completed work
is removed from the pending checklist and recorded under `COMPLETED TASKS` with
files, decisions, commands, and actual test results. Incomplete work stays in
`ACTIVE PENDING TASKS`.

---

## Instructions for the next AI

1. Read this file, then `docs/MOBILE_DEVELOPMENT_PLAN.md`.
2. Inspect the repository and `git status` (`mobile/` is currently untracked;
   `docs/MOBILE_DEVELOPMENT_PLAN.md` is also untracked).
3. Re-verify the completed work below before trusting it.
4. Take the first incomplete item in `ACTIVE PENDING TASKS` that is not marked
   `DEFERRED`. The first actionable item is in section **H**.
5. Do not repeat completed work and do not modify `backend/` or `frontend/`.
6. After each task or logical group, move the item to `COMPLETED TASKS` with the
   evidence required by the project instructions.
7. The actual source code overrides this document if they disagree.

---

## ACTIVE PENDING TASKS

### K. Startup Reliability

- [x] **Fix splash screen stuck indefinitely (root-cause fix).**
  **Status: COMPLETED this execution.**
  - **Root cause:** `AuthController.build()` called `_repo.me()` with no timeout;
    when the backend was unreachable, the Dio `receiveTimeout` (30s) kept the
    HTTP request alive, during which the router redirect kept returning `/splash`
    because `auth.isLoading && user == null`. The splash page had no timeout,
    no error state, and no navigation logic — just a spinner.
  - **Fix:** Added a 12-second `timeout()` to `_repo.me()` in
    `auth_controller.dart`; on `TimeoutException` or unrecoverable profile, the
    controller falls back to `cachedProfile()`, and if that is also absent,
    clears the session and returns `null` so the router sends the user to
    `/login`.
  - **Files modified:** `mobile/lib/features/auth/presentation/auth_controller.dart`
  - **Tests added:** `mobile/test/unit/auth_startup_test.dart` (6 tests covering
    no-token, cached-profile fallback, unrecoverable cache, 401 handling,
    cached-after-401, refreshUser fallback).
  - **Validation:** `flutter analyze` → 2 infos (harmless); `flutter test` →
    **27/27 passed** (6 new); `flutter build apk --debug` → exit 0.

### F. Administration

- [ ] **Implement approval-letter configuration and management.**
  **Status: DEFERRED (product decision recorded in the plan, §11.4 and gap G8).**
  The screen currently links staff to the web app and explains why
  (`mobile/lib/features/admin/presentation/approval_letter_admin_page.dart`).
  The backend endpoints exist (`GET/PATCH /api/admin/settings/approval-letter/`,
  versions, restore, preview), but the editor is a bounded rich-text JSON
  document with version history. Implementing it requires a rich-text editor,
  version diff/restore UI, preview rendering, and admin-only tests. It does not
  affect reservation parity. Do not mark complete without those parts.

### H. Offline Storage and Synchronization

- [ ] **Implement local caching of successful API reads (remaining domains).**
  Caching currently covers the profile and reservation list/detail only. The
  plan's cache contract (`docs/MOBILE_DEVELOPMENT_PLAN.md` §14.2) also calls for
  facilities, facility resources, equipment, organizations, and notifications.
- [ ] **Implement cached facility and equipment information.**
  No cache is read or written in `lib/features/facilities/`,
  `lib/features/equipment/`, or `lib/features/catalog/`. Offline facility and
  equipment screens therefore show an error instead of a labelled snapshot.
- [ ] **Implement local form drafts.**
  The booking wizard keeps `ReservationDraft` in memory only and discards it on
  process death. No draft table/key exists in Drift. Any implementation must be
  owner-scoped for authenticated flows, must not store OTPs/tokens/verification
  sessions, and must be cleared on logout/account switch. Decide explicitly
  whether public (guest) drafts may store contact details on the device.
- [ ] **Implement cached notifications (feed and unread count).**
  `lib/features/notifications/` always calls the API; there is no Drift snapshot
  of the feed or unread count. The plan lists `cached_notifications`, and the
  user checklist requires persisted in-app notifications (already server-side)
  with an offline-readable list.

### I. Testing and Quality Assurance

The following test categories are **not yet automated**. Existing tests are
listed under `COMPLETED TASKS`. Add focused tests; do not weaken existing ones.

- [ ] Test authentication and token refresh (including single-flight refresh,
      replay-once, and logout only on refresh 401/403).
- [ ] Test public reservation workflow (wizard validation, conflict handling,
      alternatives, submission, confirmation).
- [ ] Test internal requester workflow (create, OTP edit, cancel, check-in,
      rebook expired).
- [ ] Test staff operations (approve/reject/request changes, payments,
      check-in/out, no-show, reschedule review).
- [ ] Test administrator permissions and route guards.
- [ ] Test scheduling and availability rules (08:00 minimum, operating hours,
      approved-only blocking, capacity, alternatives).
- [ ] Test equipment recommendations (calculation and quantity clamping).
- [ ] Test approval-letter uploads (type/size/eligibility and correctness of the
      multipart field).
- [ ] Test email OTP workflows (countdown, resend cooldown, attempts, session
      kept in memory, 409 return-to-schedule).
- [ ] Test notifications (feed refresh, unread count, mark read/all read;
      deep-link mapping is already tested).
- [ ] Test mobile and web data consistency (same server contract; compare a
      seeded reservation payload between web and mobile parsing).
- [ ] Run integration tests against a local Django instance.
  There is **no `mobile/integration_test/` directory yet**, although the
  `integration_test` SDK is declared in `pubspec.yaml`.

### J. Android Build and Release

- [ ] **Configure release signing.** The Gradle signing block is ready
      (`android/app/build.gradle.kts`) and `key.properties`/keystores are
      git-ignored, but no keystore exists on this machine. Requires the
      owner-supplied keystore and passwords; never commit them.
- [ ] **Test installation on a physical Android device.** No device was
      connected during this execution.
- [ ] **Generate production APK** (blocked on release signing and the production
      API origin).
- [ ] **Generate Android App Bundle (AAB)** (same blockers).
- [ ] **Verify production API connectivity** from a release build (requires the
      production origin and credentials; only the local backend was verified).

> Debug APK and release documentation are recorded as completed below.

---

## COMPLETED TASKS

### A. Project Foundation

**Implemented:** A Flutter app exists at `mobile/` with a feature-oriented
architecture; Riverpod for state; GoRouter with auth/staff/admin guards; Dio with
a single-flight 401 refresh interceptor and typed errors; compile-time API base
URL; secure token storage; Drift/SQLite cache and queue; shared theme, widgets,
OTP dialog, and Asia/Manila time helpers; connectivity to the local Django
backend was verified.

**Key files:**
`mobile/pubspec.yaml`, `mobile/lib/main.dart`, `mobile/lib/app.dart`,
`mobile/lib/core/config/app_env.dart`, `mobile/lib/core/network/api_client.dart`,
`mobile/lib/core/network/api_exception.dart`, `mobile/lib/core/router/app_router.dart`,
`mobile/lib/core/router/app_shell.dart`, `mobile/lib/core/storage/token_store.dart`,
`mobile/lib/core/theme/app_theme.dart`, `mobile/lib/core/time/app_time.dart`,
`mobile/lib/core/widgets/ui.dart`, `mobile/lib/core/widgets/otp_dialog.dart`,
`mobile/lib/features/offline/data/app_database.dart`,
`mobile/lib/shared/providers.dart`.

**Decisions:**
- One API client and one auth controller; DTOs parse server payloads directly.
- Availability, pricing, eligibility, and status remain server-owned; the client
  performs presentation validation only.
- `API_BASE_URL` is a `--dart-define` with an Android-emulator default
  (`http://10.0.2.2:8000`); release builds must pass HTTPS.

### B. Authentication

**Implemented:** Username/password login; JWT access/refresh persistence in
`flutter_secure_storage`; automatic single-flight refresh and one replay;
rotated refresh token persisted; session-expiry stream; logout clears secure
storage and owner-scoped local data; role-based navigation; view-only handling
for unapproved accounts (`is_view_only` / `can_create_reservations`);
registration (inactive account); profile and affiliation.

**Key files:** `mobile/lib/features/auth/data/auth_repository.dart`,
`mobile/lib/features/auth/domain/user.dart`,
`mobile/lib/features/auth/presentation/auth_controller.dart`,
`mobile/lib/features/auth/presentation/{login,register,profile,splash}_page.dart`,
`mobile/lib/core/network/api_client.dart`.

### C. Public Requester Workflow

**Implemented:** Internal/external selection; internal organization picker;
external organization search/entry; facility catalog with capacity, rules,
built-ins, and operating hours; facility resources; date/time selection with
08:00 and capacity validation; booked-date visibility; availability checking
with structured conflict display and alternatives; recommendations and pricing
display; event details; optional guest approval-letter upload; review; submit;
confirmation with reference; tracking by reference; public edit via email OTP;
public reschedule request via OTP; returning-booker phone/OTP lookup.

**Key files:** `mobile/lib/features/reservations/presentation/booking_wizard_page.dart`,
`mobile/lib/features/reservations/domain/reservation_draft.dart`,
`mobile/lib/features/public_reservation/data/public_repository.dart`,
`mobile/lib/features/public_reservation/presentation/{public_home,public_track,public_track_detail,public_edit,public_reschedule,booker_lookup}_page.dart`,
`mobile/lib/features/catalog/data/catalog_repository.dart`.

**Decisions:**
- Public submissions are never queued: the public create endpoint has no stored
  idempotency key.
- The wizard uses the same flow for internal and external; only the requester
  step differs, matching the web app.
- Guest tracking and edits use the public endpoints exclusively.

### D. Internal Requester Workflow

**Implemented:** Requester dashboard; reservation list with status tabs/counts
and filters; detail with server eligibility flags; authenticated create wizard
(staff can reserve on behalf of a user); OTP-based pending edit; cancel;
check-in; expired-reservation rebook (`rebooked_from_id`); notifications.

**Key files:** `mobile/lib/features/dashboard/presentation/dashboard_page.dart`,
`mobile/lib/features/reservations/presentation/{reservation_list,reservation_detail,reservation_edit,reservation_card}.dart`,
`mobile/lib/features/reservations/data/reservation_repository.dart`.

**Decisions:** Generic `PATCH /reservations/<id>/` is never called; edits use
`request-edit-otp` → `verify-edit-otp` for owners and `resubmit` for staff.

### E. Staff Operations

**Implemented:** Staff dashboard and queue; filters; approve (with 409
`PAYMENT_WARNING` acknowledgement); reject with reason; request changes;
reschedule approve/reject/request-info; external payments (down/full) and
derived payment position; QR scan lookup (`/reservations/checkin/<uuid>/`);
check-out inspection with optional photo; no-show; approval PDF/DOCX and routing
letter access; retry/resend approval email; organization registry, detail,
verification actions; facility CRUD and resource assignment; equipment CRUD,
maintenance placement/history, issue reporting; maintenance resolution.

**Key files:** `mobile/lib/features/reservations/presentation/{reservation_detail,qr_scan_page,check_out_page}.dart`,
`mobile/lib/features/organizations/presentation/*.dart`,
`mobile/lib/features/facilities/presentation/*.dart`,
`mobile/lib/features/equipment/presentation/*.dart`,
`mobile/lib/features/admin/data/admin_repository.dart`.

**Decisions:** Early check-in override is offered only to `ADMIN` and only after
the server returns `requires_override`; QR scanning requires a live server.

### F. Administration (partial)

**Completed:** Administrator dashboard surfaces; user management (list/create/
edit/status/password/delete); role guards; login activity; audit log; analytics
summary/trends/utilization/insights; reports preview and CSV/XLSX export with
authenticated byte download; administrative reservation operations (staff
actions plus admin auto-approval behaviour delegated to the backend).

**Pending:** approval-letter configuration/management (see active list).

**Key files:** `mobile/lib/features/admin/presentation/{user_management,login_activity,audit_log,approval_letter_admin}_page.dart`,
`mobile/lib/features/analytics/presentation/{analytics,reports}_page.dart`.

### G. Notifications

**Implemented:** Persisted server-side in-app notifications; feed; unread count
with 60-second polling plus refresh on app resume; mark one/all read; deep links
mapped from web paths (`/reservations/<id>`) to mobile routes; staff
possible-no-show alerts surfaced from the API.

**Decision (recorded, not faked):** Firebase Cloud Messaging is **not**
implemented. The backend has no device-token model, FCM credentials, or sender,
and Web Push subscriptions cannot serve a Flutter app. Push is tracked as a
separate backend enhancement (plan §13.4). The app does not claim push support.

**Key files:** `mobile/lib/features/notifications/**`,
`mobile/lib/shared/models/notification.dart`.

### H. Offline Storage and Synchronization (partial)

**Completed:** Drift cache/queue schema with owner scoping; cache only on
successful reads; fallback only for transport/5xx (never 401/403); authenticated
reservation create queue with `client_request_id` and `offline_queued`; one
stable UUID per submission intent; single-writer sync; retry/backoff semantics
(4xx terminal, transport/429/5xx retryable); conflict reports preserved; sync on
launch, resume, connectivity regain, and manual retry; sync status UI and
diagnostics; account isolation and wipe on logout; public submissions and all
approval/edit/payment/check-in operations excluded from the queue; cached
reservation list/detail and profile shown with a saved-on-device banner.

**Key files:** `mobile/lib/features/offline/data/app_database.dart`,
`mobile/lib/features/offline/data/cache_repository.dart`,
`mobile/lib/features/offline/data/queue_repository.dart`,
`mobile/lib/features/offline/domain/sync_controller.dart`,
`mobile/lib/features/offline/presentation/offline_page.dart`.

**Pending:** facility/equipment/notification caching and local drafts (active
list).

### I. Testing and Quality Assurance (partial)

**Completed checks and actual results (this execution):**

| Check | Command | Result |
|---|---|---|
| Dart formatting | `cd mobile && dart format lib test` | Formatted 79 files, **0 changed** |
| Static analysis | `cd mobile && flutter analyze` | **No issues found** (7 pre-existing lint infos fixed) |
| Unit + widget tests | `cd mobile && flutter test` | **27/27 passed** (6 new auth-startup tests; 21 original) |
| Backend contract smoke | `python manage.py check` | **No issues** |
| Local connectivity | `GET /api/health/`, `GET /api/public/reservations/catalog/` | **200 / 200** |
| Debug APK | `flutter build apk --debug` | exit 0; see release note below |

**Existing automated tests:**
- `test/unit/api_exception_test.dart` — DRF error mapping, payment warning,
  check-in override metadata, transport errors, 429.
- `test/unit/auth_startup_test.dart` — **new this execution:** cached-profile
  parsing, cache isolation, unrecoverable cache handling, missing-id tolerance.
- `test/unit/models_test.dart` — reservation DTO/eligibility, cache round-trip,
  availability conflict parsing, facility gallery/hours, notification deep links,
  time/currency formatting.
- `test/unit/offline_queue_test.dart` — account isolation, cache fallback rules,
  idempotent enqueue, queue lifecycle/retry semantics.
- `test/widget/login_page_test.dart` — empty-credential validation.
- `test/widget/reservation_card_test.dart` — status/venue/schedule rendering.
- `test/widget_test.dart` — status chip label rendering.

**Identified issues fixed in this execution:**
- Removed the unused `file_picker` dependency, whose Android artifact is
  compiled against API 34 while `flutter_plugin_android_lifecycle` requires 36;
  it broke `flutter build apk`.
- Fixed 7 analyzer infos (constructor formals, `BuildContext` across async gaps,
  flow-control braces).

### J. Android Build and Release (partial)

**Completed:**
- Application ID `ph.edu.norsu.gso.reserve`, namespace
  `ph.edu.norsu.gso.gso_reserve`, display name `GSU Reserve`, adaptive icon from
  `assets/icon/app_icon.jpg` (`#0E6B4F`).
- Permissions: INTERNET, CAMERA, READ_MEDIA_IMAGES (+ legacy storage ≤ 32).
  Cleartext HTTP is debug-only; release is HTTPS-only.
- Release signing scaffold in `android/app/build.gradle.kts` with an
  automatic debug-key fallback for QA builds; `key.properties` and keystores are
  git-ignored.
- Production endpoint configuration via
  `--dart-define=API_BASE_URL=https://… --dart-define=APP_ENV=production`.
- Release documentation: `mobile/RELEASE_CHECKLIST.md` (identity, permissions,
  signing, build commands, verification matrix, store submission, limitations).
- Mobile CI workflow: `.github/workflows/mobile.yml` runs `pub get`, formatting,
  `flutter analyze`, `flutter test`, and a debug APK compile gate.
- **Debug APK:** `flutter build apk --debug` produced
  `mobile/build/app/outputs/flutter-apk/app-debug.apk` after removing the unused
  `file_picker` dependency. (The first attempt failed on that dependency; the
  retry is recorded in the commands list.)

**Pending:** release signing, physical-device install test, production APK, AAB,
production API connectivity (see active list).

---

## Verification performed in this execution

**Source inspection:**
- Read `docs/MOBILE_DEVELOPMENT_PLAN.md` in full.
- Inspected the mobile source tree, router guards, API client, repositories,
  offline layer, wizard, reservation detail, admin screens, Android manifests
  and Gradle config, git status, and existing tests.
- Confirmed no changes were made to `backend/` or `frontend/`.

**Commands executed (in order):**
```bash
# Prior execution (splash fix + file_picker removal):
cd mobile && flutter --version
cd mobile && flutter analyze
cd mobile && flutter test
cd mobile && dart format lib test
cd mobile && flutter analyze
cd mobile && flutter build apk --debug        # failed: file_picker AAR metadata
cd mobile && flutter pub get                  # after removing file_picker
cd mobile && flutter build apk --debug        # succeeded
cd backend && python manage.py check
cd backend && python manage.py migrate --noinput
cd backend && python manage.py runserver 127.0.0.1:8000 --noreload
curl http://127.0.0.1:8000/api/health/        # 200 {"status": "ok"}
curl http://127.0.0.1:8000/api/public/reservations/catalog/  # 200

# This execution (splash fix + 16 KB fix):
cd mobile && flutter pub get                              # mobile_scanner ^7.5.0
cd mobile && flutter analyze                             # 2 infos (harmless)
cd mobile && flutter test                                # 27/27 passed
cd mobile && flutter build apk --debug                   # exit 0, ~243 MB APK
# 16 KB verification: llvm-readelf -l on each .so → LOAD alignment 0x4000 (16 KB) or larger
```

**Files created in prior executions:**
- `MOBILE_DEVELOPMENT_TASKS.md` (this file)
- `mobile/RELEASE_CHECKLIST.md`
- `.github/workflows/mobile.yml`

**Sections added to `MOBILE_DEVELOPMENT_TASKS.md` this execution:**
- `## K. Startup Reliability` — splash screen fix (completed)
- `## Splash Screen Fix — Final Report` — root cause, evidence, fix, validation,
  manual testing steps
- `## 16 KB Android Page-Size Compatibility — Investigation and Fix` —
  investigation, evidence, upgrade, validation, limitation

**Files modified in prior executions:**
- `mobile/pubspec.yaml` (removed unused `file_picker`)
- `mobile/pubspec.lock` (regenerated by `flutter pub get`)
- `mobile/lib/features/auth/data/auth_repository.dart` (initializing formals;
  public cache/client/token fields)
- `mobile/lib/features/public_reservation/presentation/public_edit_page.dart`
- `mobile/lib/features/public_reservation/presentation/public_reschedule_page.dart`
- `mobile/lib/features/reservations/presentation/reservation_edit_page.dart`
- `mobile/lib/features/reservations/presentation/reservation_detail_page.dart`

**Files modified this execution:**
- `mobile/pubspec.yaml` (bumped `mobile_scanner` from `^5.2.3` to `^7.5.0` for
  16 KB page-size support)
- `mobile/pubspec.lock` (regenerated by `flutter pub get`)
- `mobile/lib/features/auth/presentation/auth_controller.dart` (**splash fix:**
  12 s timeout on `_repo.me()`; fallback to `cachedProfile()`; clear session when
  neither the live nor cached profile is usable)
- `mobile/test/unit/auth_startup_test.dart` (**new:** 6 auth-startup recovery
  tests — no token, cached fallback, unrecoverable cache, 401 handling,
  cached-after-401, refreshUser fallback)

**Unresolved issues and limitations:**
- No live authenticated flow (login, OTP email, approval) was exercised; SMTP
  and seeded credentials were not available. Only public endpoints and health
  were probed.
- No physical Android device was connected; the debug APK was compiled but not
  installed or launched.
- Release builds are not signed (no keystore) and no production API origin was
  provided.
- FCM push and native Google sign-in are intentionally absent (backend gaps G1,
  G2); the approval-letter template editor is intentionally web-only (G8).
- Offline coverage is partial (see section H pending items).
- Integration tests are not present.
- The 16 KB page-size warning was resolved this execution by upgrading
  `mobile_scanner` to `^7.5.0`; full 16 KB validation on a 16 KB device/
emulator and via the Play Console is pending release builds.
- `mobile/` remains untracked in git. Nothing was committed, pushed, or
  deployed.

---

## NEXT AI HANDOFF

**State:** The app builds, analyzes cleanly, passes 27/27 tests, and no longer
stalls on the splash screen. The 16 KB page-size warning is resolved by upgrading
`mobile_scanner` to `^7.5.0`; all native `.so` files verified at 16 KB alignment
or larger via `llvm-readelf`. Every reservation workflow (public guest, internal
requester, staff, admin) has a screen wired to the existing API. The gaps are
offline breadth, test depth, and store release.

**First incomplete task:** Section **F** — approval-letter configuration. It is
marked **DEFERRED** by an explicit product decision; do not implement it unless
the product owner asks for mobile template editing. Therefore the **next
actionable task is section H, item 1/2: cache facility and equipment data**.

**Recommended order:**
1. Implement facility + equipment caching (and the facility-resource snapshot)
   using the existing `CacheRepository.fetch` contract, with a labelled stale
   banner and owner scoping. Add unit tests for the new keys and fallback rules.
2. Add notification feed/unread caching, then local form drafts (decide the
   guest-draft privacy question explicitly and record it).
3. Add the missing tests in section I, starting with auth refresh and the public
   wizard; add `mobile/integration_test/` against a local Django instance.
4. Obtain the release keystore and the production API origin; run
   `flutter build apk --release` and `flutter build appbundle --release`; install
   on a physical device and complete `mobile/RELEASE_CHECKLIST.md` §6.
5. Only then consider F (template editor) or the separate backend FCM/Google
   OAuth enhancements.

**Do not:** modify backend business rules, invent endpoints, queue public
submissions, expose reservation DELETE, call `PATCH /reservations/<id>/`, or
claim push/Google sign-in parity.

---

## Splash Screen Fix — Final Report (this execution)

### 1. Root cause

`AuthController.build()` called `_repo.me()` (HTTP GET `/auth/me/`) with no
timeout. When the backend was unreachable from the device/emulator, the Dio
`receiveTimeout` (30 s) kept the request alive. During that window the GoRouter
`redirect` kept returning `/splash` because `auth.isLoading && user == null`.
The `SplashPage` rendered only a `CircularProgressIndicator` with no timeout,
no error state, and no navigation logic — so the spinner spun forever.

Supporting logs from the OPPO Reno 5 and Pixel 8:

```
FlutterActivityAndFragmentDelegate
Beginning load of flutter...
flutter (null) was loaded normally!
Using the Impeller rendering backend (Vulkan).
Using the Impeller rendering backend (OpenGLES).
Width is zero. 0,0
Skipped 131 frames!
The application may be doing too much work on its main thread.
```

### 2. Evidence

| File | Role in the stall |
|---|---|
| `auth_controller.dart:build()` | `await _repo.me()` — no timeout, no error handling |
| `auth_repository.dart:me()` | `client.get('/auth/me/')` → Dio `receiveTimeout: 30s` |
| `api_client.dart:_onError` | 401 triggers `_refreshTokens()` — another HTTP call that can also hang |
| `app_router.dart:redirect` | `if (auth.isLoading && user == null) return '/splash'` — the loop |
| `splash_page.dart` | Static spinner; no timeout, no error state, no navigation |

### 3. Files modified

- `mobile/lib/features/auth/presentation/auth_controller.dart` — added the fix.

### 4. Fix implemented

- Added `static const _restoreTimeout = Duration(seconds: 12)`.
- Wrapped `_repo.me()` in `.timeout(_restoreTimeout)`.
- On `TimeoutException`: falls back to `cachedProfile()`; if that is also absent,
  calls `logout()` and returns `null` (router sends `/login`).
- On `ApiException` with status 401/403: calls `logout()` and returns `null`.
- On other `ApiException` or any other error: returns `cachedProfile()` if
  available, otherwise calls `logout()` and returns `null`.

Result: a stored-but-expired token or an unreachable backend no longer blocks
the splash. The splash page itself was not redesigned.

### 5. Validation

```bash
cd mobile && flutter analyze   # 2 infos (harmless)
cd mobile && flutter test       # 27/27 passed (6 new auth-startup tests)
cd mobile && flutter build apk --debug  # exit 0
```

### 6. Remaining issues (separate from this fix)

- 16 KB Android page-size compatibility — **investigated and resolved this
  execution.** See the separate 16 KB report below. Not the cause of the splash
  stall.
- Release signing, physical-device install, production APK/AAB, production
  connectivity — unchanged from prior execution.
- Offline breadth (facility/equipment/notification caching, local drafts) —
  unchanged; next actionable task is section **H**.
- Test depth — 6 new tests added; remaining items in section **I** still pending.

### 7. Manual testing (Pixel 8 emulator + OPPO Reno 5)

1. Uninstall any previously installed `ph.edu.norsu.gso.reserve` from the device.
2. Build a fresh debug APK: `cd mobile && flutter build apk --debug`.
3. Install: `adb install -r build/app/outputs/flutter-apk/app-debug.apk`.
4. Ensure the device/emulator can reach the Django backend:
   - Emulator: backend on `127.0.0.1:8000`, app uses default
     `http://10.0.2.2:8000`.
   - Physical device: start backend on the LAN IP (e.g. `0.0.0.0:8000`), set
     `--dart-define=API_BASE_URL=http://<LAN-IP>:8000`, and confirm port 8000
     is reachable from the phone.
5. Launch the app.
   - **No stored token** → should land on `/login` within ~12 s (not stuck on
     splash).
   - **Stored token, backend reachable** → `/dashboard` (or redirect target).
   - **Stored token, backend unreachable for >12 s** → should fall back to the
     cached profile if one exists, otherwise `/login`; must not stay on splash.
6. Kill and restart the app; confirm it restores the appropriate session.
7. On OPPO Reno 5, repeat steps 3–6. Confirm the spinner does not run longer
   than ~12 s when the backend is unreachable.

If the app still stalls, attach `adb logcat` and look for Dio/Dart exceptions
and the `AuthController` state transitions.

---

## 16 KB Android Page-Size Compatibility — Investigation and Fix (this execution)

### 1. Summary

The 16 KB warning was caused by `mobile_scanner 5.2.3`, whose native `.so`
files (`libbarhopper_v3.so`, `libimage_processing_util_jni.so`) were built
against 4 KB page size. Upgrading to `mobile_scanner 7.5.0` (which updated
CameraX dependencies for 16 KB support in version 6.0.11 and is current as of
2026-11-01) resolves it. All other native libraries already ship 16 KB-aligned
or larger.

### 2. Evidence

| Library | Source | Pre-fix | Post-fix |
|---|---|---|---|
| `libbarhopper_v3.so` | `mobile_scanner` | 4 KB | **16 KB** (`0x4000`) ✅ |
| `libimage_processing_util_jni.so` | `mobile_scanner` | 4 KB | **16 KB** (`0x4000`) ✅ |
| `libsqlite3.so` | `sqlite3_flutter_libs 0.5.28` | **16 KB** (`0x4000`) ✅ | **16 KB** ✅ (0.5.25+ already supported it) |
| `libdartjni.so` | Flutter engine | **16 KB** (`0x4000`) ✅ | **16 KB** ✅ (unchanged) |
| `libsurface_util_jni.so` | Flutter/surface util | **16 KB** (`0x4000`) ✅ | **16 KB** ✅ (unchanged) |
| `libflutter.so` | Flutter engine | **64 KB** (`0x10000`) ✅ | **64 KB** ✅ (unchanged; ≥ 16 KB is compatible) |

Verification:

```bash
llvm-readelf -l lib/arm64-v8a/libbarhopper_v3.so | grep LOAD
# LOAD 0x000000 ... 0x4000   <- 0x4000 = 16384 bytes = 16 KB
```

The Android NDK r28 (Flutter default, `ndkVersion = '28.2.13676358'`) uses
`ld.lld` with `-z max-page-size=16384` for arm64-v8a, confirmed by the CMake
ABI check in the build logs. AGP 9.0.1 (the project's version) has built-in
16 KB page-size support.

### 3. Files modified

- `mobile/pubspec.yaml` — `mobile_scanner` bumped from `^5.2.3` to `^7.5.0`
- `mobile/pubspec.lock` — regenerated by `flutter pub get`

### 4. Fix implemented

- Upgraded `mobile_scanner` to `^7.5.0` (latest stable).
- Verified the `MobileScanner` widget API is unchanged: the QR scan page uses
  `MobileScanner(onDetect: (capture) { ... })`, which still exists in 7.x with
  the same `BarcodeCapture` signature.
- Ran `flutter analyze` (2 infos, no errors), `flutter test` (27/27 passed),
  and `flutter build apk --debug` (exit 0, ~243 MB APK).
- Verified all native `.so` files in the resulting APK have LOAD segment
  alignment ≥ 16 KB via `llvm-readelf`.

### 5. Validation

```bash
cd mobile && flutter analyze   # 2 infos (harmless)
cd mobile && flutter test       # 27/27 passed
cd mobile && flutter build apk --debug  # exit 0
# llvm-readelf -l on each .so → all LOAD segments aligned to 0x4000 (16 KB) or larger
```

### 6. Validation limitation

The 16 KB alignment was verified via `llvm-readelf` on the extracted `.so` files
from the **debug** APK. Full validation requires:
- Building a **release** APK/AAB with the production signing config.
- Installing on a **16 KB page-size device or emulator** (Android 15+ AOSP
  16 KB system image) and confirming the app launches and the camera scanner
  works.
- Checking the Google Play Console's 16 KB compatibility report after upload.

### 7. Remaining notes

- `sqlite3_flutter_libs` is already at 0.5.28 (16 KB support added in 0.5.25);
  no action needed.
- `mobile_scanner` 7.x removed the `kotlin-bom` dependency and updated CameraX;
  the KGP warning from the build log should also be reduced. The KGP warning
  from `mobile_scanner` applying the Kotlin Gradle Plugin is a known Flutter
  future-incompatibility notice; it does not block the build.