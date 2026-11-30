# GSO RESERVE — Offline-First Architecture

This document is the authoritative reference for the offline-first layer added
around the existing GSO RESERVE application. It describes **what is actually
implemented**, where it lives, and which behaviours are deliberately not
supported.

Django remains the single source of truth. Offline support is a read cache plus
a small, explicit write queue — never a second backend.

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
