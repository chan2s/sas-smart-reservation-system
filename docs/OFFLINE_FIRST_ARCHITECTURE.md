# GSO RESERVE — Offline-First Architecture

This document is the authoritative reference for the offline-first layers added
around the existing GSO RESERVE application. It describes **what is actually
implemented**, where it lives, and which behaviours are deliberately not
supported.

Django remains the single source of truth. Offline support is a read cache plus
a small, explicit write queue — never a second backend.

**Client coverage**

- **Part A — Web frontend** (sections 1–8): React + TanStack Query + IndexedDB.
- **Part B — Flutter mobile client** (section 9): Riverpod + Drift/SQLite +
  `connectivity_plus` + Dio. Section 9 is self-contained; mobile work does not
  depend on the web implementation and does not change any API contract.

---

## 1. Architecture Overview

The application keeps its existing stack:

| Layer | Technology | Role offline |
|---|---|---|
| UI | React 19 + Vite + React Router | Renders restored data from React Query |
| Data fetching | TanStack Query v5 | Its dehydrated cache is persisted to IndexedDB |
| Offline database | IndexedDB via `idb` (one database: `sas-reserve-offline`) | Query snapshot, read-only backup, operation queue, sync log, cached profile |
| App shell | `vite-plugin-pwa` + Workbox | Precache of JS/CSS/HTML; SPA navigation fallback |
| API | Django REST Framework | Source of truth; revalidates every synchronized write |
| Database | PostgreSQL | Durable server records |

### Diagram — runtime data flow

```mermaid
flowchart LR
  UI[React pages] -->|useQuery / useMutation| RQ[TanStack Query]
  RQ -->|fetch| API[Django REST API]
  API --> PG[(PostgreSQL)]
  RQ -->|dehydrate on success| PERSIST[src/lib/offline/query-cache.ts]
  PERSIST --> IDB[(IndexedDB sas-reserve-offline)]
  IDB -->|hydrate before first render| RQ
  UI -->|offline write| QUEUE[src/lib/offline/operations.ts]
  QUEUE --> IDB
  PROVIDER[src/hooks/useOffline.tsx] -->|health probe /api/health/| API
  PROVIDER -->|syncPendingOperations| QUEUE
  PROVIDER -->|syncOfflineBackup| BACKUP[src/lib/offline/sync.ts]
  BACKUP --> IDB
  SW[Service worker] -->|precache shell only| CACHE[(Cache Storage)]
  SW -.->|never caches /api| API
```

### Diagram — boot while offline

```mermaid
sequenceDiagram
  participant B as Browser
  participant M as main.tsx
  participant Q as React Query
  participant A as AuthProvider
  participant P as OfflineProvider
  B->>M: refresh
  M->>Q: restorePersistedQueryCache()
  Q-->>M: hydrated cached queries
  M->>A: render app
  A->>A: api.me() fails (network)
  A->>A: readCachedUser() + owner check
  A-->>P: user restored from IndexedDB profile
  P->>P: probe /api/health/ fails
  P-->>B: offline banner, cached pages usable
```

### Existing pieces that were reused (not duplicated)

- Query client/provider: `frontend/src/main.tsx`
- API client and token handling: `frontend/src/lib/api.ts`
- Health endpoint: `frontend/src/lib/offline/health.ts` → `GET /api/health/`
  (`backend/config/health.py`, `backend/config/urls.py`)
- IndexedDB database: `frontend/src/lib/offline/db.ts`
- Read-only backup projections/sync: `frontend/src/lib/offline/projections.ts`,
  `frontend/src/lib/offline/sync.ts`
- PWA/service worker: `frontend/vite.config.ts`
- Reservation create API/idempotency: `backend/reservations/views.py`,
  `backend/reservations/serializers.py`

---

## 2. Offline Data Caching

### 2.1 Persistent React Query cache

Implemented in `frontend/src/lib/offline/query-cache.ts`.

- The whole successful query cache is dehydrated with
  `dehydrate(client, { shouldDehydrateQuery })`.
- Only queries with `status === 'success'` and data are persisted. Failed,
  pending, and partial requests are never written.
- Writes are debounced by 1.2 s after a query-cache event; a flush happens
  before logout and when `flushPersistedQueryCache()` is called.
- The snapshot is restored synchronously before the first React render
  (`frontend/src/main.tsx`), then hydrated with `hydrate(client, state)`.
- Query keys and response shapes are unchanged — pages keep using the same
  hooks in `frontend/src/hooks/queries.ts`.

Storage record (`queryCache` object store):

```ts
{
  key: 'current',
  ownerId: number,      // authenticated user id
  savedAt: string,      // ISO timestamp
  state: unknown        // DehydratedState from TanStack Query
}
```

### 2.2 Datasets available offline

Because the persistence is query-level, every page that uses React Query gets
its last successful response restored:

| Module | Query key (examples) | Page |
|---|---|---|
| Dashboard statistics | `['summary']`, `['trends', …]`, `['utilization', …]` | `frontend/src/pages/dashboard/DashboardPage.tsx` |
| Reservations list/detail | `['reservations', filters]`, `['reservation', id]` | `frontend/src/pages/reservations/ReservationsPage.tsx`, `ReservationDetailPage.tsx` |
| Facilities | `['facilities', params]`, `['facility', id]` | `frontend/src/pages/facilities/*` |
| Equipment | `['equipment', params]`, `['equipment-item', id]`, `['equipment-stats']` | `frontend/src/pages/equipment/*` |
| Calendar | `['calendar-events', params]`, `['booked-dates', …]` | `frontend/src/pages/calendar/CalendarPage.tsx` |
| Organizations | `['organizations', params]`, `['organization', id]` | `frontend/src/pages/admin/OrganizationsPage.tsx` |
| Settings/affiliation | `['affiliation']`, internal organizations | `frontend/src/pages/settings/SettingsPage.tsx` |

The existing minimal read-only backup (`facilities`, `equipment`, `reservations`
stores) is retained for the dedicated `/offline` page and is written by
`syncOfflineBackup` (`frontend/src/lib/offline/sync.ts`). It intentionally
strips availability, fees, contact details, and approval diagnostics
(`projections.ts`).

### 2.3 Retention and invalidation

- Snapshot retention: **7 days** (`QUERY_CACHE_MAX_AGE_MS` in
  `query-cache.ts`). Older or corrupt snapshots are deleted at boot.
- In-memory garbage collection: `gcTime` is set to 7 days in `main.tsx` so
  restored data is not dropped between navigations while offline.
- Freshness: existing `staleTime` values still apply. On reconnection React
  Query refetches stale queries normally, and the provider invalidates
  reservation-related keys after a successful operation sync.
- Logout / account switch: `clearAllOfflineData()` plus `queryClient.clear()`
  remove every store (`clearAllOfflineData` in `db.ts`).

### 2.4 Offline display behaviour

- Pages render restored `data` even when the refetch fails; React Query keeps
  the previous data on error.
- `ReservationsPage` no longer replaces a populated table with a full-page error:
  the error card is shown only when `error && !data`
  (`frontend/src/pages/reservations/ReservationsPage.tsx`).
- Facilities, Calendar, Organizations and Dashboard keep cached content and show
  a "saved from your last connection" notice/error copy instead of hiding it.
- If **nothing** is cached for a module, the existing empty/error state is shown.
- The global `OfflineBanner` (`frontend/src/components/offline/OfflineBanner.tsx`)
  is the consistent, app-wide signal that displayed information comes from a
  saved cache and may be outdated.

---

## 3. Connection Monitoring

Implemented in:

- `frontend/src/lib/offline/connectivity.ts` — shared, non-React state read by
  `api.ts`.
- `frontend/src/lib/offline/health.ts` — the actual probe.
- `frontend/src/hooks/useOffline.tsx` — orchestration and status derivation.

### 3.1 Internet vs backend

`navigator.onLine` is only one input. The app treats connectivity as:

```
effectiveOnline = navigator.onLine !== false AND lastProbe !== false
```

`GET /api/health/` is the backend probe. It is unauthenticated, cached with
`cache: 'no-store'`, and aborted after 6 seconds. HTTP `502/503/504` count as
"backend unreachable"; any other answer (including 404/500 from the
application) proves the service answered.

### 3.2 States

`ConnectionStatus` in `useOffline.tsx`:

| Status | Meaning |
|---|---|
| `online` | Backend reachable, no queued work |
| `offline` | Backend unreachable (may still have internet) |
| `reconnecting` | A health probe is in flight while offline |
| `synchronizing` | Queue is being submitted |
| `sync-failed` | At least one queued operation was rejected |
| `pending` | Operations waiting for backend confirmation |
| `synchronized` | Last operation sync succeeded |

### 3.3 Intervals and backoff

- Probe on mount.
- Immediate forced probe on browser `online` event and on user "Retry".
- While offline: probe every **20 s** (`OFFLINE_POLL_MS`).
- Scheduled probes are rate-limited to at most one per **5 s**
  (`MIN_PROBE_INTERVAL_MS`); probes never overlap.
- No polling while online and idle.
- The service worker never processes `/api/` requests (network-only), so a
  cached API response can never masquerade as a live answer.

---

## 4. Data Synchronization

### 4.1 Triggers

`OfflineProvider` attempts queue synchronization:

1. when the application starts (if authenticated and online);
2. when the browser fires `online`;
3. when the health probe reports the Django backend is reachable;
4. when the tab becomes visible again (`visibilitychange`);
5. every **60 s** while the app is open and operations are pending;
6. manually from the banner ("Sync now") or the `/offline` page.

Background Sync (service-worker `sync` event) is **not implemented**. It is a
documented future enhancement; trigger 4/5 covers the same need while a tab is
open.

### 4.2 Flow

`syncPendingOperations(ownerId)` in
`frontend/src/lib/offline/operations.ts`:

1. Loads pending operations for that account, oldest first.
2. Resets a stale `SYNCING` row (e.g. tab closed mid-request) to `PENDING`.
3. Submits each through the existing `endpoints` functions.
4. Marks `SYNCED` only after the backend response resolves.
5. On transport/5xx failure: keeps the operation `PENDING`, records
   `lastError`, stops the run (backend is down).
6. On 4xx rejection: marks `FAILED`, records the error and a sync-log entry,
   keeps the row so nothing is silently discarded.
7. Refreshes operation counts, invalidates reservation/calendar/summary queries,
   and refreshes the read-only backup.

Concurrent triggers are coalesced (a module-level in-flight promise).

### 4.3 Error handling and retries

- Pending rows retry indefinitely on later triggers.
- Failed rows are retried only through the user's "Retry failed" action
  (`retryFailedOperations`).
- Users can explicitly discard a row; nothing is discarded automatically.
- Every attempt that reaches a definitive outcome is recorded in `syncLog`.

---

## 5. Offline Operations

### 5.1 Queue storage

Object stores in `frontend/src/lib/offline/db.ts`:

| Store | Key | Contents |
|---|---|---|
| `operations` | `id` | Pending/queued/synced operations (`OfflineOperation`) |
| `syncLog` | auto-increment | Synchronization history (`OfflineSyncLogEntry`) |
| `facilities`, `equipment`, `reservations` | record id | Read-only page backup |
| `queryCache` | `'current'` | Persisted TanStack Query snapshot |
| `session` | `'user'` | Minimal cached profile (no tokens/passwords) |
| `meta` | `'owner'`/`'sync'` | Backup owner + last backup timestamp |

An operation record includes: `id`, `ownerId`, `kind`, target id, payload,
created/updated timestamps, retry count, status (`PENDING`/`SYNCING`/`SYNCED`/
`FAILED`), last error, compact result and synchronization timestamp.

### 5.2 Implemented operation types

| Kind | Trigger | Endpoint |
|---|---|---|
| `reservation.create` | Reservation wizard "Save for later" while the backend is unreachable and the request already passed local validation | `POST /api/reservations/` via `endpoints.createReservation` |
| `reservation.upload_approval_letter` | Helper is implemented (`enqueueApprovalLetterUpload`), **not yet wired into a UI flow** | `POST /api/reservations/{id}/approval-letter-image/` |

Reservation **drafts** are the pre-existing wizard feature
(`frontend/src/lib/reservationDraft.ts`, stored in `localStorage`); they were
left unchanged and are separate from the IndexedDB queue.

The queue deliberately does **not** support approvals, rejections, check-in,
check-out, payments, resubmissions, or account changes offline. Those actions
remain server-only and are still blocked by `isMutationAllowed()` in
`frontend/src/lib/api.ts`.

### 5.3 Offline reservation rules

- The wizard queues a new reservation only when it is not the public flow, not
  an edit, and the local form is complete.
- The queued payload is marked `offline_queued: true`; Django refuses the
  administrator auto-approval shortcut for it
  (`backend/reservations/views.py`).
- The reservation is created in the normal `PENDING` state when synchronized.
- Availability is **not** checked locally. Django revalidates it on creation;
  a `409` conflict marks the operation `FAILED` and preserves the error for the
  user.
- No local status is presented as an official reservation: the UI says "Saved
  on this device" and `/offline` shows the local queue only.

### 5.4 Idempotency and duplicate prevention

- The operation id is sent as `client_request_id`.
- `Reservation.client_request_id` has a unique constraint
  (`backend/reservations/models.py`, migration `0044_...`).
- `ReservationViewSet.create` returns the already-created reservation for the
  same `(client_request_id, created_by)` pair, including the concurrent
  `IntegrityError` path. This now applies to **any authenticated caller**, not
  only administrators (`backend/reservations/serializers.py`,
  `backend/reservations/views.py`).
- Public submissions still never store a client key.
- Tests: `backend/reservations/tests_offline_idempotency.py`.

### 5.5 Conflict resolution

A rejected operation keeps its server error (for example the structured
availability report on `409`) in `lastError`. The user reviews it on `/offline`,
then retries or discards. There is no automatic merge or force-resubmit — the
GSO staff workflow must be used to resolve a genuine conflict.

---

## 6. Security and Data Integrity

### 6.1 What is cached

- React Query responses already authorized for the signed-in account.
- A minimal user profile needed to render the shell offline: id, username,
  name, email, role, organization, view-only/approval flags. **No tokens,
  passwords, OTPs, or refresh credentials.**
- Only queries are dehydrated; mutation variables and results (which may
  contain files or contact details) are never persisted.
- A stripped facility/equipment/reservation projection for `/offline` that
  excludes availability, fees, contact details, and approval diagnostics.

### 6.2 Account isolation

- The snapshot stores `ownerId`; on boot the restored user must match it. A
  mismatch clears the in-memory cache and the persisted snapshot
  (`frontend/src/hooks/useAuth.tsx`).
- The read-only backup already refused reads for a different owner
  (`readOwned` in `db.ts`).
- `logout()`, auth expiry, and account switches call `queryClient.clear()`,
  `clearAllOfflineData()` and `clearPersistedQueryCache()`.
- Pending operations are filtered by `ownerId`; there is no cross-account read.

### 6.3 Browser storage caveats

IndexedDB is **not encrypted** and must be treated as browser storage.
`navigator.storage.persist()` is requested where supported to reduce eviction,
but users can still clear it. The `/offline` page warns that signing out or
clearing site data permanently removes unsynchronized changes.

### 6.4 Server-side validation

- `offline_queued` reservations always start `PENDING`; they are never
  automatically approved and never reserve a slot locally.
- Django revalidates facility/resource availability at creation time.
- Cached availability is never trusted, and client-cached status is never
  treated as a server confirmation.

---

## 7. Developer Reference

### 7.1 Source files added for the offline layer

```
frontend/src/lib/offline/db.ts                # IndexedDB schema/stores (v2)
frontend/src/lib/offline/query-cache.ts       # TanStack Query persistence
frontend/src/lib/offline/operations.ts        # Queue + sync dispatcher
frontend/src/lib/offline/db.ts                # extended to schema v2
frontend/src/hooks/useOffline.tsx             # extended orchestration/status
frontend/src/components/offline/OfflineSyncPanel.tsx
backend/reservations/tests_offline_idempotency.py
docs/OFFLINE_FIRST_ARCHITECTURE.md
```

Pre-existing offline files that were reused/extended:
`frontend/src/lib/offline/connectivity.ts`, `health.ts`, `sync.ts`,
`projections.ts`, `frontend/src/hooks/useOffline.tsx`,
`frontend/src/components/offline/OfflineBanner.tsx`,
`frontend/src/pages/offline/OfflinePage.tsx`.

Modified: `frontend/src/main.tsx`, `frontend/src/hooks/useAuth.tsx`,
`frontend/src/lib/api.ts`, `frontend/src/pages/reservations/ReservationWizardPage.tsx`,
`frontend/src/pages/reservations/ReservationsPage.tsx`,
`frontend/src/pages/facilities/FacilitiesPage.tsx`,
`frontend/src/pages/calendar/CalendarPage.tsx`,
`frontend/src/pages/dashboard/DashboardPage.tsx`,
`frontend/src/pages/admin/OrganizationsPage.tsx`,
`backend/reservations/serializers.py`, `backend/reservations/views.py`.

### 7.2 Adding a cached API query

Nothing extra is required: any `useQuery` from
`frontend/src/hooks/queries.ts` is persisted automatically once it succeeds.
Keep the query key stable and JSON-serializable. If the data must not be stored
offline (secrets, tokens, one-time codes), add a predicate in
`shouldDehydrateQuery` in `query-cache.ts` or use a query that never succeeds
with sensitive data.

### 7.3 Invalidating/refreshing cached data

- Standard React Query invalidation still works (`queryClient.invalidateQueries`).
- After an operation sync the provider invalidates `reservations`,
  `reservation`, `reservation-counts`, `calendar-events`, and `summary`.
- To force a snapshot write immediately, call `flushPersistedQueryCache()`.
- To clear everything (e.g. a new security-sensitive flow), call
  `clearPersistedQueryCache()` and `clearAllOfflineData()`.

### 7.4 Configuration / environment

No new environment variables. The layer uses existing relative API paths
(`/api/...`), so the Vite dev proxy and production reverse proxy behave as
before. `vite-plugin-pwa` continues to generate the service worker at build
time.

### 7.5 Service worker policy

`frontend/vite.config.ts` and `frontend/src/lib/pwa/cache-rules.ts`:

- Precache: app shell (JS/CSS/HTML/icons/fonts) in production.
- SPA navigation fallback: `/index.html`, excluding `/api/`, `/media/`,
  `/admin/`, `/static/`.
- `/api/` remains **NetworkOnly** — TanStack Query + IndexedDB own API
  persistence.
- Updates use `registerType: 'prompt'`, so a new worker never reloads a user in
  the middle of a reservation. Updating the worker does not clear IndexedDB.

---

## 8. Testing and Deployment

### 8.1 Automated tests

Frontend:

```bash
cd frontend
npx vitest run src/lib/offline src/hooks/useOffline.test.tsx src/components/offline
```

Covers queue persistence/idempotency key/account isolation
(`src/lib/offline/operations.test.ts`), snapshot restore/expiry/clearing
(`src/lib/offline/query-cache.test.ts`), existing backup/probe/provider/banner
tests.

Backend:

```bash
cd backend
python manage.py test reservations.tests_offline_idempotency
python manage.py test reservations.tests_external_organization_approval_email
```

### 8.2 Manual offline scenarios

**Scenario A — populate the cache (online):** sign in, then visit Dashboard,
Reservations, Facilities, Equipment, Calendar, Organizations, Settings. Each
successful fetch is written to IndexedDB after the debounce.

**Scenario B — backend downtime:** stop Django (`Ctrl+C` / stop the container)
while the frontend stays up. Navigate between visited pages: restored data is
shown, the banner reports the outage and the last backup time.

**Scenario C — refresh while offline:** with Django stopped, hard-refresh the
browser. The service worker serves the shell, `restorePersistedQueryCache`
hydrates data, and `AuthProvider` restores the cached profile instead of logging
out. Navigate cached routes.

**Scenario D — offline reservation:** reach the wizard review step online, then
disconnect. The primary button becomes "Save for later"; the request is stored
in `operations` and survives a refresh. It is **not** shown as an official
reservation.

**Scenario E — recovery:** restart Django. The health probe reports reachable,
the provider synchronizes automatically, the reservation is created `PENDING`,
counts drop, caches refresh, and a duplicate trigger does not create a second
reservation (unique `client_request_id`).

**Scenario F — account isolation:** cache data as user A, sign out, sign in as
user B. Logout clears the whole offline database; even if a snapshot survived,
the owner mismatch in `AuthProvider` clears it before rendering.

### 8.3 Simulating backend downtime

- Local: stop the Django dev server; keep Vite running. `navigator.onLine`
  stays `true`, which exercises the "internet up, backend down" state.
- Container: `docker compose stop backend`.
- Browser devtools → Network → "Offline" exercises the fully offline path.

### 8.4 Browser storage / production notes

- Serve the built `dist/` with a service worker scope at `/`.
- Do not add a CDN cache rule for `/api/`; API responses are deliberately not
  cached by the worker.
- Users may clear site data at any time. Warn before logout if the queue is not
  empty (the UI does). Do not implement "clear storage" actions without the same
  warning.
- Deploying a new frontend build does **not** remove IndexedDB. A new worker
  waits for the user's update prompt.

### 8.5 Known limitations

1. Background Sync (service-worker background replay) is not implemented.
2. Offline reservation editing/resubmission and approval-letter upload are not
   wired to the UI; only `reservation.create` and the upload helper exist.
3. The wizard requires an online availability check to advance past the schedule
   step. Queueing is available when connectivity is lost after reaching review;
   a completely offline user cannot start and queue a brand-new request.
4. Cached data can be stale until the backend revalidates it. Availability,
   fees, approval state, and permissions must always be treated as unconfirmed.
5. IndexedDB is not encrypted; a shared device relies on logout clearing data.
6. The read-only backup stores at most 50 of the user's own reservations
   (`MAX_BACKUP_RESERVATIONS`), while the full query snapshot may hold the
   currently loaded page.
7. Media images are available offline only if Workbox already cached the public
   `/media/` response.

### 8.6 Troubleshooting

| Symptom | Check |
|---|---|
| Pages empty after refresh offline | Was the page visited online long enough for the 1.2 s persist debounce? Is IndexedDB available (private mode)? |
| Redirected to login while offline | Tokens are absent/expired; `AuthProvider` only restores a cached profile when the token is still present and the failure is not 401/403. |
| Banner says backend unreachable but site loads | `/api/health/` returns 502/503/504 or times out; Django/proxy is down. |
| Queued item stuck `PENDING` | Backend still unreachable; use "Retry" or inspect IndexedDB `operations.lastError`. |
| Item `FAILED` | Django rejected it (validation/conflict/permission). Read `lastError`, resolve or discard. |
| Operation sync retries forever | Transport/5xx failures are retried by design; 4xx failures become `FAILED`. |
| Old data appears | Snapshot retention is 7 days; check `savedAt` in `queryCache` and the banner's backup time. |

---

# Part B — Flutter mobile client (offline-first)

This section documents the implementation in `mobile/`. It is independent of
the web/PWA layer above. The Django API (including `client_request_id` and
`offline_queued`) is reused unchanged; no endpoint or field was invented.

## 9.1 Architecture overview

```
Widgets / screens
      │  watch AsyncValue (same API as before)
      ▼
Riverpod providers (lib/shared/providers.dart, feature-level providers)
      │  local-first StreamProvider / FutureProvider
      ▼
Repositories (Catalog, Reservation, Notification, Auth)
      │   cache-first, then network, then write-through
      ├──────────────► Dio ApiClient ──► Django REST API ──► PostgreSQL
      ▼
CacheRepository / QueueRepository
      │
      ▼
Drift (SQLite, background isolate)  ◄── SyncController ◄── connectivity +
                                           │                resume + timer +
                                           └── /health/ probe   manual
```

Key decisions:

- **Entity cache plus query snapshots.** Facilities, equipment and the signed-in
  account's reservations are stored as typed rows keyed by server ID. Filtered,
  paginated or composite responses (reservation lists, dashboard summary,
  notifications, organization pages) are stored as JSON snapshots under an
  owner-scoped key.
- **Cache first, refresh second.** Read providers are streams that emit the
  cached value immediately and then emit the fresh server value. A screen never
  waits for the network before it can paint saved data.
- **Only one queueable write.** Authenticated reservation creation is the only
  operation stored for later. Everything else stays server-only.
- **No optimistic confirmation.** A queued draft is labelled "NOT SUBMITTED" and
  can never be shown as approved, paid, checked in, or holding a slot.

## 9.2 Local database schema (Drift, schema version 2)

File: `mobile/lib/features/offline/data/app_database.dart` (generated code:
`app_database.g.dart`). The database uses `NativeDatabase.createInBackground`,
so writes never block the UI isolate.

| Table | Primary key | Purpose |
|---|---|---|
| `cached_facilities` | `id` (server ID) | Shared reference data. Index on `fetched_at`. |
| `cached_equipment` | `id` | Shared reference data. Index on `fetched_at`. |
| `cached_organizations` | `(owner_id, id)` | Staff-only organization data, scoped per account. Index on `(owner_id, fetched_at)`. |
| `cached_reservations` | `(owner_id, id)` | Authorized reservation rows. Indexes on `(owner_id, status)` and `(owner_id, date)`. |
| `cached_snapshots` | `(owner_id, cache_key)` | Filtered/paginated responses (reservation pages, dashboard, notifications, organization pages). |
| `cached_profiles` | `owner_id` | Minimal profile used to restore the shell offline (never tokens). |
| `pending_operations` | `id` (autoincrement) | Local drafts and their retry state. Unique index on `(owner_id, client_request_id)`; index on `(owner_id, status)`. |
| `sync_log_entries` | `id` | Human-readable sync activity per account. |
| `app_metadata` | `key` | Last successful sync / last error per account. |

`pending_operations` stores: `owner_id`, `kind`, `payload` (JSON), `status`
(`PENDING` / `SYNCING` / `SYNCED` / `FAILED`), `attempts`, `next_attempt_at`,
`last_attempt_at`, `last_error`, `created_at`, `updated_at`.

Migration: opening a v1 database runs `onUpgrade`: the four entity tables and
the two retry columns are added, duplicate idempotency keys are removed (oldest
kept), and the unique/index definitions are created. Existing snapshots,
profiles, logs and queued rows are preserved. A migration test builds a real v1
file in memory and asserts this.

Nothing sensitive is stored: no passwords, access/refresh tokens, OTPs or
verification sessions. Tokens remain only in Android Keystore-backed
`flutter_secure_storage`.

## 9.3 Repository responsibilities

| Repository | Offline behaviour |
|---|---|
| `CatalogRepository` | `watchFacilities`, `watchFacility`, `watchEquipment`, `watchEquipmentItem`, `watchSummary`, `watchOrganizations`, `watchOrganization` emit cache first, then refresh and write through. Successful responses replace the shared reference cache. |
| `ReservationRepository` | `listCached` and `detailCached` return the last authorized response when the network or server fails. Detail caching stores the full response, so items, fees and timeline remain readable offline. |
| `NotificationRepository` | `watch` emits the cached notification page, then the server page. |
| `AuthRepository` | Unchanged session handling, plus owner preparation and cached-profile recovery. Organization/account caches are cleared on account change. |
| `CacheRepository` | Thin owner-scoped wrapper over Drift; JSON entities, snapshots, reservations, profiles and lifecycle clearing. |
| `QueueRepository` | Enqueue (idempotent), claim, mark synced/failed, edit/discard drafts, requeue failures, recover interrupted rows, persist last sync/error. |
| `SyncController` | Single writer for the queue; connectivity + `/health/` probe + resume + timer triggers; backoff; state exposed through Riverpod. |

Screens no longer combine Dio and Drift themselves. Reservation screens call the
repository's cached methods; the other list/detail screens keep watching the
existing providers, whose implementations became cache-first streams.

## 9.4 Offline CRUD behaviour

**READ**

1. Read the owner-scoped cache and emit it immediately.
2. Fetch the same data from Django.
3. Write the successful response to SQLite.
4. Emit the refreshed value (only if it differs, to avoid needless rebuilds).
5. On a transport/5xx failure, keep showing the cached value. On a 401/403/4xx,
   surface the error (an expired session is never hidden by stale data).

**CREATE**

- The booking wizard offers "Save on this device" when an availability check
  fails because the server is unreachable (never for the public flow).
- A UUID is generated (`uuid`) when the payload has none. It is sent as
  `client_request_id` and reused for every retry.
- `offline_queued: true` is sent so the backend never applies the administrator
  auto-approval shortcut to a submission captured without a live availability
  check.
- Queued rows are drafts, not reservations. The UI says so explicitly.

**UPDATE**

- Only local drafts can be edited (event name, purpose, description, notes). The
  edit writes to `pending_operations.payload` and resets the retry state; the
  idempotency key is preserved.
- Server-owned reservations are edited through their existing endpoints and
  authorization rules; edits are never queued.

**DELETE**

- A local draft can be discarded after confirmation. Its queue row is removed.
- A server-owned reservation is never deleted or cancelled offline. The existing
  cancel/approval endpoints remain authoritative.

**Never queued:** public submissions, approvals/rejections, edits to
server-owned reservations, check-ins/check-outs, payments, and any action that
requires real-time availability confirmation.

## 9.5 Synchronization workflow

Triggers:

1. App startup after authentication (`_bootstrap`).
2. `connectivity_plus` reports connectivity restored.
3. App resumed from the background (`app.dart`, `didChangeAppLifecycleState`).
4. Periodic retry timer scheduled from persisted `next_attempt_at`.
5. Android WorkManager periodic task (15 minutes, network-constrained,
   best-effort) while the app process is not running.
6. Manual "Sync now" / "Retry drafts" on the offline screen.

Flow (`SyncController._sync`):

1. Load the account's queue.
2. Verify internet connectivity, then probe `GET /health/`. Connectivity alone
   is never treated as server availability.
3. For each draft (oldest first): skip if its backoff has not elapsed, then
   atomically claim it (`PENDING` → `SYNCING`). The claim prevents concurrent
   triggers from sending the same row.
4. POST `/reservations/` with the stored payload, the same `client_request_id`
   and `offline_queued: true`.
5. Mark `SYNCED` only after the backend returns the reservation.
6. Persist the last successful sync time and clear the last error.
7. Refresh on-screen providers through `syncRevisionProvider` (not by mounting
   providers that are not displayed).
8. Schedule the next retry from the earliest `next_attempt_at`.

Duplicate prevention has three layers: a single in-flight future in the
controller, the atomic database claim, and the backend's unique
`client_request_id` (which returns the already-created reservation).

### Background synchronization (Android)

`lib/features/offline/background_sync.dart` registers a WorkManager periodic
task (`gso-offline-sync`, 15-minute OS minimum) on Android. No native setup is
needed with `workmanager` 0.10.x. The headless entry point:

1. registers plugins with `DartPluginRegistrant.ensureInitialized()`;
2. reads the access token from secure storage and the last owner/profile from
   SQLite — it never guesses an account;
3. exits successfully when there is no session or no queued draft;
4. builds a background `ProviderContainer` with the cached profile seeding the
   auth state, an always-connected connectivity stub (the `/health/` probe is
   the real gate) and the same `SyncController`;
5. returns `false` only on an unexpected failure, letting WorkManager retry.

Registration happens after the first frame (`unawaited` in `main`) and never
blocks startup. The in-app triggers remain primary; the OS job is a safety net
for drafts that outlive the process. iOS background tasks are not configured
because this client currently ships Android only.

## 9.6 Retry and error handling

| Failure | Stored state | Retried automatically? |
|---|---|---|
| No internet | `PENDING`, last error, no attempt consumed | Yes, on connectivity/health/resume/timer |
| Server unreachable / timeout | `PENDING`, attempt incremented | Yes, with backoff |
| HTTP 429 / 5xx | `PENDING`, attempt incremented | Yes, with backoff |
| HTTP 400 / 409 / 422 validation or conflict | `FAILED`, server message kept | No; user reviews and can retry manually |
| HTTP 401 | `PENDING` (session is re-established) | Yes, after the session is valid again |
| HTTP 403 (authorization) | `FAILED`, message kept | No |
| Process killed mid-request | `SYNCING` row reset to `PENDING` on next startup if older than 5 minutes | Yes |

Backoff: 30 s, 60 s, 2 min, 4 min … capped at 1 hour (`retryDelayForAttempt`).
Attempts and `next_attempt_at` are persisted, so an app restart continues the
schedule. A permanent failure is never retried without the user's "Retry"
action.

Database errors during startup are swallowed only where a later trigger can
recover; a failed read never fabricates data. Corrupt cached JSON is ignored and
replaced by the next successful response.

## 9.7 Conflict resolution

The server is authoritative. An offline draft may be rejected because the slot
was taken while the device was offline (`409`) or because validation rules
changed (`400`). The draft stays on the device with the server error, and the
user can edit, retry, or discard it. The client never force-resubmits a
conflict, never merges fields automatically, and never marks a rejected draft
as approved.

## 9.8 Data security and account isolation

- Every account-specific table has `owner_id` in its key. A query without the
  current account's ID cannot return another account's rows.
- On logout or session expiry, `clearOwner(ownerId)` deletes that account's
  reservations, snapshots, organization cache, profile, drafts and sync log.
  Shared facilities/equipment caches are intentionally kept.
- On a different account signing in, the previous owner's data is cleared before
  the new session is cached.
- Only authenticated reservation creation can enter the queue; the sync engine
  re-reads the current account and refuses to run without a session.
- Cached data is SQLite (not encrypted). The cache contains only data the
  signed-in account was already authorized to read, and is cleared on logout.
  Tokens stay in secure storage; caches never contain them.

## 9.9 UI indicators

- A global bar (`OfflineStatusBar`) sits above the router content and shows:
  offline, server unreachable, synchronizing, pending drafts, or drafts needing
  attention. Tapping opens the sync screen. It is hidden when idle and online.
- Reservation list/detail keep the existing "Saved on this device" banner with
  the cache timestamp.
- The offline screen shows internet, backend reachability, pending count,
  failures, last successful sync, next retry, the draft list (each labelled
  **NOT SUBMITTED**), and the sync activity log.
- Draft actions: Edit, Discard, Sync now, Retry failed.

## 9.10 Installation and setup

```bash
cd mobile
flutter pub get
# Development on a physical Android phone (Django on the LAN):
flutter run --dart-define=APP_ENV=development
# Or select the API explicitly:
flutter run --dart-define=API_BASE_URL=http://192.168.1.5:8000/api
# Production:
flutter build apk --release --dart-define=APP_ENV=production
```

Offline storage dependencies added for this layer: `drift`,
`sqlite3_flutter_libs`, `path_provider`, `path`, `connectivity_plus`, `uuid`
and `workmanager`. Development-only: `drift_dev`, `build_runner`.

Regenerate Drift code after changing a table:

```bash
dart run build_runner build
```

No new environment variables are required. Existing `APP_ENV` /
`API_BASE_URL` handling is unchanged.

## 9.11 Testing

```bash
cd mobile
dart format lib test
flutter analyze
flutter test
flutter build apk --debug
```

`test/unit/offline_sync_test.dart` covers:

1. v2 database creation and typed cache writes.
2. v1 → v2 migration with preserved snapshots and new retry columns.
3. Cached entity retrieval and per-account reservation/queue isolation.
4. Offline startup with pending drafts and no network requests.
5. Cache-first facility reads while the backend is unreachable.
6. Eligible offline reservation creation with a stable UUID and
   `offline_queued: true`.
7. Pending-draft recovery after the container/app is restarted.
8. Successful synchronization and persisted last-sync time.
9. Concurrent sync triggers sending one request.
10. Retry after backend recovery with the same idempotency key.
11. Permanent validation failure kept as `FAILED` and not retried
    automatically.
12. Account isolation for cached reservations and queued drafts.
13. No draft is ever marked approved/confirmed.

`test/unit/offline_queue_test.dart` retains the original cache/queue tests, and
the auth/router widget tests still exercise the login, restore, refresh and
session-expiry flows.

Verification commands run for this change: `dart format lib test`,
`flutter analyze`, `flutter test`, `flutter build apk --debug`. The WorkManager
registration itself needs a real Android device/emulator to observe; unit tests
do not exercise the OS scheduler.

## 9.12 Known limitations

1. **Background execution is best-effort.** Android WorkManager is registered
   every 15 minutes (OS minimum) with a network constraint, but the system may
   delay or batch it. The in-app triggers remain primary. iOS background tasks
   are not configured. `workmanager_android` currently applies the Kotlin
   Gradle Plugin, which Flutter warns about for a future release; the debug APK
   builds successfully with the current toolchain.
2. Offline availability is never computed locally. An offline draft may be
   rejected when the server revalidates the slot.
3. Approval-letter attachments cannot be queued offline (files are not copied
   into SQLite); the wizard asks the user to reconnect or remove the attachment.
4. Server-owned edits, approvals, check-ins, check-outs, payments and public
   submissions remain online-only by design.
5. Cached reads can be stale until the next successful refresh. The relative
   timestamp is shown, and statuses/actions are always re-read from the server.
6. The local database is not encrypted; logout clears account-specific data.
7. Media images are only available offline if the image cache still holds them.
8. The global status bar's layout was not visually inspected on a device in this
   change; it is implemented as a thin strip above the router with the status
   bar inset accounted for.
