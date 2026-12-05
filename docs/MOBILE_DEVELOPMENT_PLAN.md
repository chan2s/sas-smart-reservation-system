# GSU RESERVE — Flutter Mobile Application Development Plan

**Status:** Planning only. No Flutter project has been initialized, no backend or
frontend code has been modified, and nothing has been deployed.

**Source of truth:** the existing Django REST API in `backend/` and the existing
React client in `frontend/`. This document was produced by reading the actual
implementation (models, serializers, views, URL configuration, services, tests,
and frontend API bindings), not by assuming behaviour from product names.

**Verified on:** 2026-11-30

**Repository state at inspection:** branch `master`; `backend/`, `frontend/`, and
`docs/` exist; **`mobile/` does not exist yet**.

---

## 0. How this document was verified

The following were inspected directly:

| Area | Files |
|---|---|
| URL surface | `backend/config/urls.py`, `backend/*/urls.py` |
| Authentication and permissions | `backend/accounts/{models,serializers,views,permissions,jwt,oauth_views,management_views,organization_views,throttling}.py` |
| Reservations | `backend/reservations/{models,serializers,views,urls,approval_letter_settings}.py`, `backend/reservations/services/*` |
| Facilities and equipment | `backend/facilities/*`, `backend/equipment/*` |
| Notifications and email | `backend/notifications/*`, `backend/notifications/email_service.py` |
| Dashboard and reports | `backend/analytics/*` |
| Chatbot | `backend/chatbot/*` |
| Settings and operations | `backend/config/{settings,health}.py`, `backend/*/management/commands/*`, `.github/workflows/deploy.yml`, `compose.prod.yaml`, Dockerfiles |
| Existing web client | `frontend/src/App.tsx`, `frontend/src/lib/{api,types}.ts`, `frontend/src/pages/**`, `frontend/src/hooks/queries.ts`, `frontend/src/lib/offline/**` |
| Existing offline design | `docs/OFFLINE_FIRST_ARCHITECTURE.md` |

Whenever this document says an endpoint exists, it was found in a URL
configuration or in a DRF viewset action. Whenever it says a behaviour is
enforced, the enforcement was found in backend code (serializer, service, model,
or view), not only in React.

---

## 1. System architecture

### 1.1 Current components

```mermaid
flowchart LR
  PWA[React 19 SPA<br/>frontend/] -->|HTTPS /api/*| API[Django 5.1 + DRF<br/>backend/]
  MOB[Planned Flutter app<br/>mobile/] -->|HTTPS /api/*| API
  API --> PG[(PostgreSQL 17<br/>production)]
  API --> FS[(media volume<br/>documents, images)]
  API --> SMTP[(SMTP email)]
  API --> PUSH[Web Push<br/>VAPID]
  API --> CHAT[Chatbot knowledge base]
  API --> SCHED[In-process reminder scheduler<br/>+ management commands]
```

The mobile application is a **third client of the same API and database**, not a
second backend. There is no mobile-specific server, no separate reservation
store, and no duplicated pricing/availability engine.

### 1.2 Backend applications (Django)

| App | Responsibility (verified) |
|---|---|
| `config` | Settings, root URL configuration, health probe, client IP helper, frontend-origin helpers |
| `accounts` | `User`, `Organization`, `AuditLog`, `LoginActivity`; JWT login/refresh; registration; Google OAuth; affiliations; organization registry; administrator user management; permissions and throttling |
| `facilities` | `Facility`, `FacilityImage`, `OperatingHour`; facility CRUD and gallery |
| `equipment` | `EquipmentCategory`, `Equipment`, `FacilityResource`, `EquipmentImage`, `MaintenanceRecord`, `SoundSystemOperator`, `EquipmentPackage`, `EquipmentPackageComponent`; facility-resource assignment, maintenance, package/operator availability |
| `reservations` | Reservation lifecycle, pricing rules and fee snapshots, availability engine, recommendations, approval documents, routing letters, public tracking and OTP edit flows, reschedule requests, expiration, reminders, confirmations |
| `notifications` | In-app `Notification`, Web Push `PushSubscription`, possible no-show alerts, email service |
| `analytics` | Dashboard summary, trends, utilization, requester breakdown, insights, report definitions/preview/export |
| `chatbot` | Public/role-scoped question answering over a knowledge base |

### 1.3 Runtime and infrastructure facts

- **Django** 5.1.5, **DRF** 3.15.2, **PostgreSQL** in production (`psycopg[binary]` 3.3.4); SQLite remains a local development fallback.
- **Timezone:** `Asia/Manila` (`TIME_ZONE`). Reservation dates/times are stored as naive `date` + `time` and interpreted in that timezone. This is critical for "today", expiry, check-in and cancellation rules.
- **JWT:** access token 60 minutes, refresh token 7 days, refresh rotation enabled.
- **Media:** uploaded documents/images are served from a Django media volume. Requester approval-letter images are deliberately private and are streamed only through authenticated API views; the development URL helper explicitly blocks `/media/approval_letters/...`.
- **Email:** SMTP, configured through `EMAIL_*` environment variables.
- **Push:** Web Push with VAPID. **No Firebase/FCM integration exists** in backend or frontend.
- **Background work:** reservation reminders run from an in-process, database-lease-elected scheduler, with management commands available as an alternative. No Celery/Redis requirement.
- **Production packaging:** `compose.prod.yaml` runs PostgreSQL, Gunicorn/Django, and an Nginx-served frontend. The frontend image proxies `/api`, `/media`, `/admin`, and `/static` to Django.
- **CI:** GitHub Actions runs frontend lint/typecheck/tests/build and Django `check`, full `manage.py test`, and a missing-migration check. A push to `master` deploys to a single host over SSH.

### 1.4 API conventions relevant to Flutter

- Base prefix: `/api/`.
- Authentication: `Authorization: Bearer <access>` (simplejwt), except explicitly
  public endpoints.
- List endpoints are DRF-paginated (`PAGE_SIZE = 20`) unless the view sets
  `pagination_class = None`.
- JSON date format `YYYY-MM-DD`; time format `HH:MM`; datetimes ISO-8601 with
  offset (`DATETIME_FORMAT = "%Y-%m-%dT%H:%M:%S%z"`).
- Validation errors follow DRF's shape:
  - field errors: `{"field": ["message", ...]}`
  - non-field/detail: `{"detail": "message"}`
  - machine-readable permission code where applicable: `{"detail": "...", "code": "account_not_approved"}`
- A resource conflict returns **HTTP 409** with a structured `availability`
  report; this is a first-class UI state, not a generic error.
- No API versioning prefix exists. Mobile must pin to the current contract and
  be released in lockstep with backend changes.

---

## 2. Verified API endpoint inventory

Legend for access:

- **Public** — no authentication.
- **Authenticated** — valid JWT; unapproved accounts may read but not write.
- **Approved** — authenticated and `is_active` (the account-approval flag) for writes.
- **Staff** — `role` is `ADMIN` or `STAFF` (`is_gso_staff`).
- **Admin** — `role == ADMIN`.

All routes below were verified in `backend/*/urls.py` or in a viewset action.

### 2.1 Health

| Method | Path | Access | Notes |
|---|---|---|---|
| GET | `/api/health/` | Public | No DB access; returns `{"status":"ok"}`. Used as a reachability probe. |

### 2.2 Authentication, account and organization

| Method | Path | Access | Notes |
|---|---|---|---|
| POST | `/api/auth/login/` | Public (throttled) | `{username, password}` → `{access, refresh, user}`. Inactive accounts can still sign in for view-only access. Login is **username-based**; it is not an email-login endpoint. |
| POST | `/api/auth/refresh/` | Public (throttled) | `{refresh}` → new `{access, refresh}`; refresh rotation is enabled. |
| POST | `/api/auth/register/` | Public (throttled) | Creates an **inactive** account and optional organization. Returns a user object, **no tokens**. |
| GET, PATCH | `/api/auth/me/` | Authenticated | Profile; PATCH is a write and is refused for unapproved accounts. |
| GET | `/api/auth/google/` | Public | Google client configuration (`configured`, `client_id`, `authorize_url`, `redirect_uri`, scopes). |
| GET | `/api/auth/google/start/` | Public (throttled) | Returns a Google consent URL; state is signed and short-lived. |
| GET | `/api/auth/google/callback/` | Public | Server-side code exchange; redirects the **browser** to the SPA `/auth/callback#access=…&refresh=…`. Not a JSON token endpoint. |
| GET, POST | `/api/auth/affiliation/` | Authenticated; POST requires approval | Own affiliation summary; POST sets affiliation and registers/updates an external organization. |
| GET | `/api/auth/internal-organizations/` | Public | Active managed internal organizations (identity fields only). Used by the public reservation form. |
| GET | `/api/auth/organizations/` | Staff | Registry list; filters `status`, `type`, `is_active`, `search`. Internal organizations are excluded unless `?type=INTERNAL`. |
| GET | `/api/auth/organizations/duplicates/` | Staff | Same-name/different-type ambiguity groups. |
| GET | `/api/auth/organizations/<pk>/` | Staff | Detail plus members and recent reservation history. |
| GET | `/api/auth/organizations/<pk>/reservations/` | Staff | Paginated reservation history for one organization. |
| PATCH | `/api/auth/organizations/<pk>/edit/` | Staff | Edits registry descriptive fields; audited. |
| POST | `/api/auth/organizations/<pk>/verify/` | Staff | `action`: `approve`, `reject`, `suspend`, `reactivate`; notes. Internal organizations are activated/deactivated by this action rather than "verified". |
| GET | `/api/auth/audit-log/` | Staff | Read-only, filters `action`, `actor`, `search`, `page`; 50 per page. |
| GET, POST | `/api/auth/users/` | Admin | List/filter and create accounts. Created accounts may receive a one-time temporary password. |
| GET, PATCH, DELETE | `/api/auth/users/<pk>/` | Admin | Detail/edit/delete; protected-account guards; deletion anonymizes reservation ownership. |
| POST | `/api/auth/users/<pk>/status/` | Admin | `{is_active: bool}`; this is account approval/deactivation. |
| POST | `/api/auth/users/<pk>/password/` | Admin | Sets a password or generates a temporary one. |
| GET | `/api/auth/login-activity/` | Admin | Successful sign-ins; filters `search`, `user`, `method`, `date_from`, `date_to`, `page`. |

### 2.3 Reservations — authenticated

| Method | Path | Access | Notes |
|---|---|---|---|
| GET | `/api/reservations/` | Authenticated | Own reservations for requesters; all reservations for staff. Filters: `status`, `requester_type`, `organization`, `date`, `from`, `to`, `facility`, `requester`, `equipment`, `search`, `ordering`, `page`. |
| POST | `/api/reservations/` | Approved | Creates a reservation through the shared validation engine. Optional `client_request_id` makes retries idempotent for authenticated callers. |
| GET | `/api/reservations/<id>/` | Authenticated (owner or staff) | Full detail including items, events, inspection, availability snapshot, eligibility flags and staff-only payment diagnostics. |
| PUT, PATCH | `/api/reservations/<id>/` | — | **Always 405.** Generic editing is intentionally disabled. |
| DELETE | `/api/reservations/<id>/` | Authenticated owner or staff | Generic delete; refuses only `EXPIRED`. The React UI exposes no delete action. Mobile must **not** expose it for parity. |
| GET | `/api/reservations/counts/` | Authenticated | Per-status counts, scoped to the caller. |
| GET | `/api/reservations/users/` | Staff | Campus-user directory for "reserve on behalf of"; `?search=` or `?id=`; max 20. |
| POST | `/api/reservations/<id>/approve/` | Staff | Approves pending. Outstanding external payment requires `acknowledge_payment_warning: true` or returns 409 `PAYMENT_WARNING`. |
| POST | `/api/reservations/<id>/reject/` | Staff | Requires `reason`. |
| POST | `/api/reservations/<id>/request_changes/` | Staff | `message` required, optional `subject`; sets status to `PENDING` and emails the requester. Returns `revision_email_sent`/`revision_email_detail`. |
| POST | `/api/reservations/<id>/resubmit/` | Staff only | Direct revision of a `PENDING` reservation with full revalidation. Requesters use the OTP edit endpoints. |
| POST | `/api/reservations/<id>/request-edit-otp/` | Owner | Validates proposed changes and emails a 6-digit code. Owner only, `PENDING` only. |
| POST | `/api/reservations/<id>/resend-edit-otp/` | Owner | New code; 60-second cooldown. |
| POST | `/api/reservations/<id>/verify-edit-otp/` | Owner | Applies the encrypted pending edit; resubmits as `PENDING`. |
| POST | `/api/reservations/<id>/cancel/` | Owner or staff | Enforces cancellation policy. Requester within 2 days → 403 `cancellation_window`; event already ended → refused for everyone. |
| POST | `/api/reservations/<id>/check_in/` | Owner or staff | Opens 3 hours before start. `override: true` only works for an **admin**. Closed after the event date. |
| POST | `/api/reservations/<id>/mark-no-show/` | Staff | Only `APPROVED`, never checked in, event date strictly before today. |
| POST | `/api/reservations/<id>/check_out/` | Staff | Only `ACTIVE`; records inspection fields; sets `COMPLETED`. |
| GET | `/api/reservations/<id>/payments/` | Staff | Derived payment position for an external reservation. |
| POST, PATCH | `/api/reservations/<id>/payments/` | Staff | `{payment_type, amount_paid}`; backend derives the required amount. Rejected for internal reservations. |
| POST | `/api/reservations/<id>/approval-letter-image/` | Owner or staff | Attach optional event approval letter; `PENDING` and internal only; only when none exists. |
| GET | `/api/reservations/<id>/approval-letter-image/file/` | Staff | Streams the requester-uploaded private image. |
| POST | `/api/reservations/<id>/retry_approval_email/` | Staff | Retries approval email for an approved reservation. |
| POST | `/api/reservations/<id>/retry_approval_document/` | Staff | Regenerates an external approval PDF/DOCX without changing status. |
| POST | `/api/reservations/<id>/resend_approval_email/` | Staff | Explicit resend for an approved external reservation; each attempt is recorded. |
| GET | `/api/reservations/<id>/approval-document/` | Owner or staff | Generated external approval PDF; `?preview=1` only makes it inline for staff. |
| GET | `/api/reservations/<id>/approval-document-docx/` | Staff | DOCX source of the external approval letter. |
| GET | `/api/reservations/<id>/routing-letter/` | Owner or staff | `?kind=gso|cas&preview=1`. Staff may trigger generation; an owner can read only an already generated/emailed CAS letter. |
| POST | `/api/reservations/<id>/approve-reschedule/` | Staff | Applies a pending reschedule request; 409 with `availability` if the slot is now unavailable. |
| POST | `/api/reservations/<id>/reject-reschedule/` | Staff | Requires `reason`. |
| POST | `/api/reservations/<id>/request-reschedule-info/` | Staff | Sends a requester-visible `message`. |
| GET | `/api/reservations/checkin/<uuid>/` | Staff | Resolves a reservation from the QR check-in code. |

### 2.4 Public reservation endpoints

| Method | Path | Access | Notes |
|---|---|---|---|
| GET | `/api/public/reservations/catalog/` | Public | Active facilities with a deliberately limited field set (identity, capacity, rules, built-ins, operating hours, availability). |
| GET | `/api/public/reservations/organizations/` | Public | External organization search; identity fields only, excludes internal organizations, max 20. |
| POST | `/api/public/reservations/submit/` | Public (throttled) | Creates a **guest** reservation (no account ownership, even if a staff cookie is present). No idempotency key is stored. |
| POST | `/api/public/reservations/track/` | Public (throttled) | Resolves a guest reservation by `reservation_id` or legacy `token`; limited tracking payload. |
| POST | `/api/public/reservations/edit-details/` | Public (throttled) | Editable form values for a guest `PENDING` reservation. |
| POST | `/api/public/reservations/request-edit-otp/` | Public (throttled) | Validates and holds changes; emails an OTP to the contact email on file. |
| POST | `/api/public/reservations/resend-edit-otp/` | Public (throttled) | New code for an existing verification session. |
| POST | `/api/public/reservations/verify-edit-otp/` | Public (throttled) | Applies the edit and keeps the reservation `PENDING`. |
| POST | `/api/public/reservations/approval-letter/` | Public (throttled) | Attach an optional approval-letter image to a guest internal `PENDING` reservation. |
| POST | `/api/public/reservations/request-reschedule-otp/` | Public (throttled) | Guest `APPROVED`, not started; validates requested slot and emails OTP. |
| POST | `/api/public/reservations/verify-reschedule-otp/` | Public (throttled) | Creates a `PENDING` reschedule request for staff review. |
| POST | `/api/public/reservations/booker-lookup/` | Public (throttled) | Phone → OTP challenge to the email on file. |
| POST | `/api/public/reservations/booker-resend/` | Public (throttled) | New lookup code. |
| POST | `/api/public/reservations/booker-verify/` | Public (throttled) | Returns saved booker details plus a single-use `booker_session`. |
| POST | `/api/public/reservations/availability/` | Public | Facility/resource conflict check and fee estimate. Refuses `exclude_id`; removes conflict identity details from the response. |
| GET | `/api/public/reservations/booked-dates/` | Public (throttled) | Facility schedule visibility; range ≤ 30 days; includes `PENDING`, `APPROVED`, `ACTIVE`; no identity, notes, or references. |
| POST | `/api/public/reservations/recommendations/` | Public | Recommendation + pricing bundle. |
| GET | `/api/public/reservations/pricing/` | Public | Active pricing rules. |
| GET | `/api/public/reservations/facilities/<facility_id>/resources/` | Public | Only selectable resources assigned to that active facility, with window availability when `date/start/end` are supplied. |
| POST | `/api/public/reservations/packages/availability/` | Public (throttled) | Equipment package availability (bottleneck across components). |
| POST | `/api/public/reservations/operators/availability/` | Public (throttled) | Available sound-system operators for a window. |

### 2.5 Availability, calendar, pricing (authenticated)

| Method | Path | Access | Notes |
|---|---|---|---|
| POST | `/api/availability/check/` | Authenticated | Full conflict report, pricing quote, alternatives. Supports `exclude_id` only for the owner/staff. |
| POST | `/api/availability/resources/` | Authenticated | Recommendations, with external pricing determined from the trusted profile/role. |
| GET | `/api/calendar/events/` | Authenticated | Requires `start` and `end`; own events for requesters, all for staff; filters `facility`, `status`, `equipment`. |
| GET | `/api/pricing/rates/` | Authenticated | Active rate list. |

### 2.6 Facilities and equipment

| Method | Path | Access | Notes |
|---|---|---|---|
| GET, POST | `/api/facilities/` | Read authenticated; write staff | Create/update facility. |
| GET, PATCH, DELETE | `/api/facilities/<id>/` | Read authenticated; write staff | DELETE archives (`is_active=false`, 200) when reservation history exists, otherwise hard-deletes (204). |
| GET | `/api/facilities/<id>/resources/` | Authenticated | Facility-scoped resources with optional `date/start/end`. |
| GET, POST | `/api/facilities/<id>/images/` | Read authenticated; write staff | Multipart `images` repeated per file. |
| DELETE | `/api/facilities/<id>/images/<image_id>/` | Staff | Removes one gallery image. |
| POST | `/api/facilities/<id>/images/<image_id>/primary/` | Staff | Sets primary image. |
| POST | `/api/facilities/<id>/images/order/` | Staff | `{order: [image_id, ...]}` must contain every image exactly once. |
| GET, POST | `/api/equipment/` | Read authenticated; write staff | Inventory list/create. Archived items are hidden unless staff uses `include_inactive=true`. |
| GET, PATCH, DELETE | `/api/equipment/<id>/` | Read authenticated; write staff | Detail/update/archive-or-delete. |
| GET | `/api/equipment/stats/` | Staff | Inventory statistics. |
| GET | `/api/equipment/<id>/history/` | Staff | Usage history. |
| GET | `/api/equipment/<id>/reservation_breakdown/` | Staff | Reservation usage breakdown. |
| GET, POST | `/api/equipment/<id>/maintenance/` | Read authenticated; write staff | Maintenance records / place an item under maintenance. |
| POST | `/api/equipment/<id>/report_issue/` | Approved | Any approved account may report an issue; one OPEN report per reporter/item. |
| GET, POST | `/api/equipment/<id>/images/` | Read authenticated; write staff | Gallery. |
| DELETE / POST | `/api/equipment/<id>/images/<image_id>/` and `/primary/` | Staff | Gallery management. |
| GET | `/api/equipment-categories/` | Public | Active categories (reference data). |
| GET, POST | `/api/facility-resources/` | Read authenticated; write staff | Facility↔equipment assignments. |
| GET, PATCH, DELETE | `/api/facility-resources/<id>/` | Read authenticated; write staff | Assignment detail. |
| GET | `/api/maintenance/` | Authenticated | Maintenance records (read-only viewset). |
| POST | `/api/maintenance/<id>/resolve/` | Staff | Resolve a record. |
| PATCH | `/api/maintenance/<id>/edit/` | Approved | Reporter edits their own OPEN report. |

### 2.7 Notifications

| Method | Path | Access | Notes |
|---|---|---|---|
| GET | `/api/notifications/` | Authenticated | Own notifications. Staff also receive merged possible-no-show alert rows (`source: "possible_no_show"`). Supports `unread=true`, pagination. |
| GET | `/api/notifications/unread_count/` | Authenticated | `{count, notifications, alerts}`. Staff alerts are refreshed on read. |
| POST | `/api/notifications/mark_all_read/` | Authenticated | Marks notifications and (staff) alerts read. |
| POST | `/api/notifications/<id>/mark_read/` | Authenticated (own) | Marks one notification read. |
| GET | `/api/notifications/no-show-alerts/` | Staff | Active alerts plus overdue reservations awaiting review. |
| POST | `/api/notifications/no-show-alerts/<id>/acknowledge/` | Staff | Acknowledge one alert. |
| POST | `/api/notifications/no-show-alerts/acknowledge-all/` | Staff | Acknowledge all. |
| GET | `/api/push/public-key/` | Authenticated | VAPID public key. |
| GET, POST | `/api/push/subscriptions/` | Authenticated; POST requires approval | Register a **browser Web Push** subscription (HTTPS endpoint from a supported browser push service plus `p256dh`/`auth` keys). |
| PATCH, DELETE | `/api/push/subscriptions/<id>/` | Authenticated; write requires approval | Toggle/remove a subscription. |

### 2.8 Analytics, reports and chatbot

| Method | Path | Access | Notes |
|---|---|---|---|
| GET | `/api/analytics/summary/` | Authenticated | Staff-wide or own requester aggregates. Includes server-computed `today`, `upcoming`, `pending`, `recent`, and `equipment_attention`. |
| GET | `/api/analytics/trends/` | Staff | `?months=` |
| GET | `/api/analytics/utilization/` | Staff | `?days=` (facility + equipment) |
| GET | `/api/analytics/requester-breakdown/` | Staff | `?days=` |
| GET | `/api/analytics/insights/` | Staff | Cancellation/no-show rates, peak periods, most requested. |
| GET | `/api/reports/` | Staff | Report definitions. |
| GET | `/api/reports/<slug>/` | Staff | Preview with optional `from`/`to`. |
| GET | `/api/reports/<slug>/export/<fmt>/` | Staff | `csv`, `xlsx`, or `json`; binary/streamed response. |
| POST | `/api/chatbot/` | Public (throttled) | `{message}` → grounded answer; anonymous users get public facts only. |

### 2.9 Administrative approval-letter configuration

| Method | Path | Access | Notes |
|---|---|---|---|
| GET, PATCH | `/api/admin/settings/approval-letter/` | Admin | Signatory/content/rich-text body configuration. |
| GET | `/api/admin/settings/approval-letter/versions/` | Admin | Template version history. |
| POST | `/api/admin/settings/approval-letter/versions/<version>/restore/` | Admin | Restore a version. |
| POST | `/api/admin/settings/approval-letter/preview/` | Admin | Preview with sample data. |

---

## 3. Authentication and authorization

### 3.1 Roles

| Role value | `is_admin` | `is_gso_staff` | Intended access |
|---|---|---|---|
| `ADMIN` | yes | yes | Full administrative surface, user management, approval-letter configuration |
| `STAFF` | no | yes | GSU operations: reservations, approvals, facilities, equipment, organizations, check-in/out, analytics, reports |
| `REQUESTER` | no | no | Own profile, own reservations, own notifications |
| `ASSISTANT_CAMPUS_DIRECTOR_ADMIN_FINANCE` | no | no | Distinct non-staff role; enforced unique when active and forced `is_staff = False` |

Role is server-side. A client-supplied role or status is never trusted.

### 3.2 Account approval ("view-only" policy)

- The authoritative approval flag is Django's `is_active`. There is **no
  separate `is_approved` column**.
- An inactive account can still authenticate (custom backend + JWT rule), so it
  can read allowed data and see a pending-approval state.
- `IsAccountApprovedOrReadOnly` allows `GET`/`HEAD`/`OPTIONS` and refuses
  `POST`/`PUT`/`PATCH`/`DELETE` with HTTP 403 and
  `{"code": "account_not_approved"}`.
- Approval is checked on **every request**. A token issued before deactivation
  cannot be used to write.
- Registration (`/register/`) and Google registration create inactive accounts.
  Email/password registration does **not** issue tokens.

### 3.3 Organization gating (separate from account approval)

- External organizations start `PENDING`; their members cannot create
  reservations until `verification_status == APPROVED` and the organization is
  active.
- A deactivated/suspended/rejected organization blocks new reservations with a
  human-readable reason from `User.reservation_block_reason`.
- Internal managed organizations (CAS, CTED, CRIM, CIT, CBA, CAF, CARE, GHAD,
  CSSG) are seeded `APPROVED` and are never priced as external.
- Client-submitted organization names/types are **not trusted**:
  - public internal requests must reference an active `INTERNAL` organization id;
  - authenticated campus users get their organization from their profile;
  - authenticated external members get the organization from
    `user.organization_ref`;
  - only staff may select an organization on someone else's behalf.

### 3.4 Trusted requester type (pricing context)

Pricing context is derived server-side:

- Staff may explicitly create an external reservation.
- An external-organization member whose organization is approved/active is
  `EXTERNAL`.
- Everyone else is `CAMPUS` (free; fees are shown as waived).
- A forged `requester_type=EXTERNAL` from an ordinary requester cannot enable
  external fees.

### 3.5 JWT handling the Flutter client must reproduce

- Send `Authorization: Bearer <access>`.
- On 401, perform **one** refresh attempt using the stored refresh token, then
  replay the original request once.
- Persist the rotated refresh token returned by `/api/auth/refresh/`.
- Only clear the session on refresh 401/403; a network failure must not log the
  user out.
- Avoid concurrent refreshes: use a single-flight lock in the Dio interceptor.

### 3.6 Google OAuth limitation (verified gap)

The existing Google flow is browser-only:

1. SPA calls `GET /api/auth/google/start/`, receives a Google URL.
2. The browser is redirected to Google.
3. Django's callback exchanges the code and redirects to the **configured
   frontend origin** at `/auth/callback#access=...&refresh=...`.

There is no JSON "exchange Google id_token for GSU JWT" endpoint and no mobile
deep-link/custom-scheme support. Therefore:

- Phase 1 mobile authentication uses **username + password** only.
- Google sign-in on mobile requires backend work (a mobile token-exchange
  endpoint or an approved deep-link callback flow) and must be scheduled as a
  separate, reviewed enhancement. It must not be faked with a WebView that
  passes tokens through the SPA, because that changes the security model.

---

## 4. Public requester workflows (unauthenticated)

The public web flow is **account-free**. It is reached at `/reserve` → choose
Internal or External → `/reserve/{internal|external}`. The same wizard is used
for both; only the requester/organization step differs.

### 4.1 Public internal organization request

1. Load active facilities from `/api/public/reservations/catalog/`.
2. Select facility; load its resources from
   `/api/public/reservations/facilities/<id>/resources/`.
3. Pick date and start/end time.
4. Load the active internal organization list from
   `/api/auth/internal-organizations/`.
5. Enter contact person, contact email and a Philippine mobile number.
6. Enter event name, event type, purpose, expected participants, notes.
7. Optionally select resources and operator services; request
   `/api/public/reservations/recommendations/` with facility, event profile and
   schedule.
8. Check availability with `/api/public/reservations/availability/`; render
   alternatives.
9. Submit with `/api/public/reservations/submit/`.
10. The backend creates a **guest** reservation (`requester = NULL`,
    `created_by = NULL`) in `PENDING`.
11. The confirmation includes the reservation reference. The public response
    deliberately does **not** include the check-in code; the requester tracks
    the reservation at `/track-reservation` using the reference.
12. The requester may later edit while `PENDING` via email OTP, upload an
    optional internal approval letter, or request a reschedule after approval.

**Public internal submission validation (verified):**

- `facility_id` must be an active facility.
- `organization_id` must be an active `INTERNAL` organization.
- `organization` is resolved from that record; a client-supplied display name is
  not trusted for internal requests.
- `contact_person`, `contact_email` required.
- `contact_phone` is required on the public path and must match `09\d{9}`, `+639\d{9}`, or `639\d{9}` (the server normalizes the latter to `+639…`).
- Participant count must not exceed the facility's capacity **on the public
  path only**.
- Event name, event type, purpose, participants ≥ 1 required.
- Schedule rules below apply.
- External approval letter uploads are ignored; the field is not used for
  external reservations.

### 4.2 Public external organization request

1. Choose External. Step 1 becomes "Organization".
2. Search existing external organizations with
   `/api/public/reservations/organizations/?search=`. The registry record is
   optional convenience; a new typed name is allowed and is created on
   submission as `PENDING`.
3. Enter organization name, organization type (SCHOOL, GOVERNMENT, PRIVATE,
   COMMUNITY, NGO, SPORTS, COMPANY, INDIVIDUAL, OTHER in the reservation
   vocabulary), contact person, contact email, phone.
4. Continue through facility, schedule, details/resources and review.
5. Submit via the same public endpoint. The server resolves/creates the
   organization record, snapshots its official name, and computes external fees.
6. A booking confirmation email is scheduled after commit.
7. The requester tracks by reference and, once approved, may request a
   reschedule via email OTP.

**Public external validation (verified):**

- Organization name, organization type, contact person and contact email are
  required.
- Contact phone is required and must be a valid Philippine mobile number (`09…`, `+639…`, or `639…`).
- The organization record is **not required to be approved** for a public
  request; the requester is not an account and the public flow is the documented
  account-free path. A pre-existing active external record may be reused.
- No event approval letter is collected or accepted.
- External fees are calculated and snapshotted; the client's amount is never
  accepted.

### 4.3 Returning booker lookup (optional convenience)

- `POST /api/public/reservations/booker-lookup/` with a phone number.
- Nothing is returned until the email on file verifies a 6-digit OTP.
- Lookup TTL: 10 minutes; resend cooldown: 60 seconds; max 5 attempts.
- On success, the response contains saved organization/contact details,
  reservation summary/history, and a **single-use** `booker_session` valid for 30
  minutes.
- The `booker_session` is sent with the public submission; after a successful
  save, the backend refreshes the organization/contact records. It is not an
  authentication credential and does not change reservation ownership.

### 4.4 Public tracking

`POST /api/public/reservations/track/` with either:

- `reservation_id` (case-insensitive reference), or
- legacy signed `token`.

Tracking only resolves **guest** reservations (`requester IS NULL` and
`created_by IS NULL`). It returns:

- reference, status/status label, approval-document status/label
- event name, organization, facility
- date, start/end, created_at
- `can_edit` (guest, `PENDING`, contact email present)
- `reschedule` state (`can_request` plus the latest request's status, requested
  schedule, reason, rejection/admin message)

It never returns contact details, notes, fees, check-in code, or internal
diagnostics.

### 4.5 Public edit (email OTP)

Eligibility: guest reservation, status `PENDING`, contact email present.

1. `POST .../edit-details/` returns only the editable values.
2. `POST .../request-edit-otp/` validates the full proposed payload using the
   same resubmit validation (including availability, excluding the reservation
   itself), encrypts it, and emails a 6-digit code.
3. OTP TTL 5 minutes; resend cooldown 60 seconds; 5 attempts.
4. `POST .../verify-edit-otp/` decrypts and revalidates the payload. On success:
   the reservation is updated, remains `PENDING`, an `UPDATED` event is recorded,
   staff are notified, and a modification email is queued.
5. A 409 at either step returns the structured availability report.

### 4.6 Public reschedule (email OTP, after approval)

Eligibility: guest reservation, status `APPROVED`, contact email present, event
has not started.

1. `POST .../request-reschedule-otp/` with `requested_date`,
   `requested_start_time`, `requested_end_time`, `reason`.
2. The requested slot must differ from the current slot, be available, and there
   must be no pending reschedule request.
3. OTP is emailed (TTL 5 minutes, 60-second cooldown, 5 attempts).
4. `POST .../verify-reschedule-otp/` creates a `PENDING` `RescheduleRequest` and
   notifies staff. The reservation itself remains `APPROVED` and unchanged until
   a staff member approves the request.
5. The reservation owner may not edit date/time directly through the
   authenticated reservation endpoints; only staff direct editing or a
   reschedule request is available.

### 4.7 Public approval-letter upload

- Guest only, internal only, status `PENDING`.
- Only when no document exists.
- JPG/JPEG/PNG/WEBP, ≤ 5 MB, verified image bytes, ≤ 40 megapixels.
- Optional by policy: it never blocks approval.
- Staff are notified when it is submitted.

---

## 5. Internal requester workflows (authenticated, non-staff)

### 5.1 Sign-in and onboarding

1. Username/password login.
2. Read `/api/auth/me/` for `role`, `affiliation`, `organization_ref`,
   `can_create_reservations`, `reservation_block_reason`, `is_view_only`.
3. If affiliation is missing, complete `/api/auth/affiliation/` (or the older
   profile free-text organization).
4. If external, the organization must be approved before reserving.

### 5.2 Dashboard and reservations

- `GET /api/analytics/summary/` returns own counts and server-computed lists.
- `GET /api/reservations/` lists own reservations with filters.
- `GET /api/reservations/counts/` supplies tab badges.
- Detail shows eligibility flags from the backend (`can_cancel`, `can_edit`,
  `can_mark_no_show`, `changes_requested`, check-in window).

### 5.3 Create reservation (authenticated wizard)

Steps in the web app:

- Non-admin: Facility → Schedule → Details & Resources → Review.
- Admin: Requester → Facility → Schedule → Details & Resources → Review.
- Public: Organization → Facility → Schedule → Details & Resources → Review.
- Editing (`PENDING`): Facility → Schedule → Details & Resources → Review (no
  requester step; identity is not editable).

The Details & Resources step combines event fields with the facility's suggested
resources, so nothing is asked twice. Review shows a read-only summary and links
back to earlier steps.

**Server-side create rules (authenticated):**

- Status is never accepted from the client; new reservations start `PENDING`,
  except the explicit administrator auto-approval path described in §7.
- A campus requester defaults to the caller; staff may choose an individual or a
  registered organization.
- An external member always books for their own organization.
- Generic PUT/PATCH is forbidden; editing is either staff `resubmit` or
  requester OTP verification.
- All schedule/availability/resource validation below applies identically.

### 5.4 Self-service actions

| Action | Rule |
|---|---|
| Edit pending reservation | `request-edit-otp` → verify; owner only; `PENDING` only |
| Cancel | Owner or staff; terminal statuses refused; event-ended refused; owner within today/tomorrow refused |
| Check in | Owner or staff; opens 3 hours before start; closed after event date; admin-only early override |
| Rebook expired | Create a new reservation with `rebooked_from_id`; original stays `EXPIRED`; new one is `PENDING` |
| Notifications | Own notification feed and read state |
| Approval letter | Optional internal upload while `PENDING` |
| Payments | Never visible; internal reservations have no payment obligation |

### 5.5 Edit flow the mobile app must use

- Never call `PATCH /api/reservations/<id>/`.
- Show the edit UI only when the API's `can_edit` is true **and** the user is the
  owner.
- Submit the full resubmit payload to `request-edit-otp`.
- Keep the verification session only in memory; never persist the OTP.
- On success, the reservation stays `PENDING` and staff receive a resubmission
  notification.
- A 409 means the slot changed; return to Schedule with the availability report.

---

## 6. Administrator and GSU staff workflows

### 6.1 Reservation queue

- Staff list sees all reservations; filters mirror the web UI (status,
  requester type, organization, date range, facility, equipment, search).
- A pending request exposes: approve, reject, request changes, cancel,
  mark no-show (when eligible), resubmit/edit, payments (external), and document
  actions.
- Approving an external reservation may return 409 `PAYMENT_WARNING`; the UI must
  explicitly acknowledge before retrying with
  `acknowledge_payment_warning: true`.
- Rejecting requires a reason.
- Request changes requires a message; it moves the reservation to `PENDING` and
  emails the requester. Email delivery failure does not undo the recorded
  request.

### 6.2 Administrator-created reservations

Verified behaviour in `ReservationViewSet.create`:

- An **admin** creating an **external** reservation gets automatic approval,
  unless:
  - the reservation is a rebook (`rebooked_from_id` present), or
  - it was queued offline (`offline_queued: true`).
- Staff (non-admin) and all internal creations remain `PENDING`.
- The client cannot request auto-approval explicitly; it is inferred from the
  authenticated role and reservation type.
- A `client_request_id` makes authenticated creation idempotent for the creating
  user.

### 6.3 Reschedule review

Staff can approve, reject, or ask for more information on a `RescheduleRequest`:

- Approve applies the requested schedule to the reservation, revalidates
  availability, may regenerate/email the approval letter, and records timeline
  events.
- Reject requires a reason and notifies the requester.
- Request info asks the requester to respond; the request becomes
  `INFO_REQUIRED`.
- Only one `PENDING` request per reservation is allowed (database constraint).

### 6.4 Check-in and check-out

- Check-in: owner or staff; 3-hour window; status becomes `ACTIVE`; QR code is a
  UUID resolved by staff at `GET /api/reservations/checkin/<uuid>/`.
- Early override: only an `ADMIN` (not STAFF) and only with `override: true`;
  recorded as `early_check_in_override`.
- Check-in is refused when the reservation date has passed or the status is
  cancelled/no-show/rejected/completed/expired.
- Check-out: staff only, `ACTIVE` only. Records facility condition, equipment
  returned, missing items, notes and optional photo; sets `COMPLETED` and marks
  items returned.

### 6.5 No-show

- Staff only and never automatic.
- Eligible only when `APPROVED`, never checked in, and the event date is at least
  one day in the past (local timezone).
- A possible-no-show warning system exists (`PossibleNoShowAlert`) but never
  changes status; acknowledgement is separate from marking a no-show.

### 6.6 Documents

- External approval letter: generated PDF + DOCX after approval; staff can
  preview/download, retry generation, and resend the email.
- Internal routing letters: GSU (sound system) and CAS (LED wall) PDFs generated
  for approved internal reservations. The CAS letter is emailed once to the
  requester; staff may generate/preview both.
- Requester image: private; streamed only to staff.

### 6.7 Organizations

- Registry list/detail/history, duplicate groups, edit, and verification
  decisions (approve/reject/suspend/reactivate).
- Internal organizations are activated/deactivated through the same verification
  endpoint rather than "verified".
- Organization membership is visible to staff only.

### 6.8 Facilities, equipment and maintenance

- Facility CRUD, gallery, operating hours.
- Equipment CRUD, gallery, categories, maintenance, issue reports, history,
  stats, reservation breakdown.
- Facility-resource assignments configure which resources are selectable per
  facility, quantities, status, additional fees, operator service, and
  recommendation rules.
- Deleting a facility/equipment with history archives it; fresh records may be
  hard-deleted.

### 6.9 Administration (ADMIN only)

- User management: list/search/filter, create, edit, change role, activate/
  deactivate (account approval), reset password, delete.
- Login activity history.
- Audit log (staff-readable, admin included).
- Approval-letter settings and version restore/preview.
- Dashboard, analytics, reports and exports (staff, with analytics surfaces
  restricted to staff).

### 6.10 Permissions matrix (mobile screens)

| Capability | Requester | Staff | Admin |
|---|---|---|---|
| Public reservation wizard | yes | yes | yes |
| Own reservation list/detail | yes | yes (all) | yes (all) |
| Create authenticated reservation | if approved | yes | yes |
| Edit own pending via OTP | yes | yes (can also direct resubmit) | yes |
| Direct staff resubmit | no | yes | yes |
| Approve/reject/request changes | no | yes | yes |
| Payments | no | yes | yes |
| Check in/out | own check-in | yes | yes |
| Early check-in override | no | no | yes |
| Mark no-show | no | yes | yes |
| Facility/equipment CRUD | no | yes | yes |
| Organization verification | no | yes | yes |
| User management | no | no | yes |
| Audit log | no | read | read |
| Analytics/reports | own summary only | yes | yes |
| Approval-letter settings | no | no | yes |

---

## 7. Reservation lifecycle and status transitions

### 7.1 Statuses

| Status | Meaning | Holds facility/resources? |
|---|---|---|
| `PENDING` | Awaiting review | No (visible in schedules, does not block availability) |
| `APPROVED` | Approved and scheduled | Yes |
| `ACTIVE` | Checked in, event in progress | Yes |
| `COMPLETED` | Checked out and inspected | Final |
| `REJECTED` | Staff decision before event | Final |
| `CANCELLED` | Withdrawn by requester or staff | Final |
| `EXPIRED` | Never approved before event start | Final |
| `NO_SHOW` | Approved, event ended, no check-in; explicit admin decision | Final |

**Availability policy:** only `APPROVED` blocks availability
(`AVAILABILITY_BLOCKING_STATUSES`). The Booked Dates view intentionally includes
`PENDING`, `APPROVED`, and `ACTIVE` for visibility, but that is not the
availability rule.

### 7.2 Transition table (verified)

| From | To | Trigger | Who |
|---|---|---|---|
| (new) | `PENDING` | public submit / authenticated create / rebook | public, approved requester, staff |
| (new) | `APPROVED` | admin creates external reservation (not rebook, not offline) | admin |
| `PENDING` | `APPROVED` | `approve` | staff |
| `PENDING` | `REJECTED` | `reject` | staff |
| `PENDING` | `PENDING` | `request_changes` (records event) | staff |
| `PENDING` | `PENDING` | requester OTP edit or staff resubmit (records `UPDATED`) | owner/staff |
| `PENDING` | `EXPIRED` | event start reached without approval (system) | system |
| `PENDING` | `CANCELLED` | `cancel` | owner or staff |
| `APPROVED` | `ACTIVE` | `check_in` | owner or staff |
| `APPROVED` | `CANCELLED` | `cancel` | owner or staff (policy) |
| `APPROVED` | `NO_SHOW` | `mark-no-show` | staff |
| `ACTIVE` | `COMPLETED` | `check_out` | staff |
| `APPROVED` | `APPROVED` | approved reschedule request | staff |
| terminal | anything | — | refused |

### 7.3 Rules enforced in services/models

- **Expiration**: a `PENDING` reservation becomes `EXPIRED` once its scheduled
  start time is reached. This is run before reservation reads and before
  approve/check-in. It is not a client timer.
- **Cancellation**:
  - terminal statuses cannot be cancelled;
  - an event whose scheduled end has passed cannot be cancelled by anyone;
  - a non-staff owner cannot cancel when the event date is today or tomorrow;
  - staff are exempt from the 2-day window only.
- **No-show**:
  - approved, never checked in, event date strictly before today;
  - staff only;
  - concurrent check-in vs no-show resolves under a row lock.
- **Check-in**:
  - opens 3 hours before start;
  - admin early override only;
  - closed after the event date;
  - only approved/active.
- **Approval**: only `PENDING`; expired cannot be approved. Payment does not
  block approval, but an outstanding balance requires explicit acknowledgement.
- **Payments are independent of status**; an approved reservation can still read
  unpaid/partially paid.
- **No-show vs expired vs rejected vs cancelled** are deliberately distinct in
  UI and reporting; mobile must not collapse them.

---

## 8. Facility and equipment management

### 8.1 Facility model facts

- `Facility`: name, type, description, capacity, location, images, JSON `rules`,
  seating type, built-in seats, built-in amenities tokens, status
  (`OPERATIONAL`/`MAINTENANCE`), active flag, operating hours.
- Gallery images are authoritative; the legacy single `image` field is a
  fallback.
- `OperatingHour`: one row per weekday; blank open/close means closed.
- A facility with reservation history is archived rather than deleted.

### 8.2 Equipment and facility resources

- `Equipment`: category, total quantity, unit, condition, status, prices
  (per-unit, duration, package, operator, legacy), image, active flag.
- `FacilityResource` is the join that makes an item selectable at a facility. It
  also carries:
  - quantity available at that facility (`0` = inherit equipment inventory);
  - status (`AVAILABLE`, `UNAVAILABLE`, `MAINTENANCE`, `DAMAGED`);
  - `additional_fee` (external only; non-zero overrides category pricing);
  - operator service (`operator_available`, `operator_required`, `operator_fee`);
  - recommendation configuration (event types, calculation, tiers, limits,
    explanation);
  - display order and active flag.
- A facility with configured resource assignments **caps** availability to that
  facility's assigned inventory and rejects equipment not assigned to it.
- Built-in amenities derived from facility configuration cannot also be requested
  as extra equipment.

### 8.3 Maintenance

- `MaintenanceRecord`: quantity, issue type, description, photo, reporter,
  status `OPEN`/`RESOLVED`.
- One OPEN report per reporter per equipment item (database constraint).
- Open maintenance quantities reduce availability.
- Staff can place equipment under maintenance and resolve records.

### 8.4 Packages and operators

- `EquipmentPackage` + components define a bundle; availability is the minimum
  complete-package count across all required components, respecting reservations,
  maintenance, equipment status and facility limits.
- `SoundSystemOperator` has availability status and can be assigned to a
  reservation; operator availability checks time overlap against approved
  reservations.
- These endpoints exist, but no mobile screen is required for parity unless the
  web flow exposes package selection. The current web wizard consumes facility
  resources and operator options rather than a separate package catalog; verify
  against the exact web release before adding extra screens.

### 8.5 Mobile handling

- Treat facility/equipment records as **server-owned reference data**. Cache for
  display only; never cache availability as authoritative.
- Images require network (or an image cache), and are not part of the offline
  backup contract.
- Staff CRUD screens should be added only after requester flows are stable; they
  are large forms with multipart images and audit semantics.

---

## 9. Calendar and scheduling rules

All times are interpreted in `Asia/Manila` by the backend.

### 9.1 Creation/validation rules

- `end_time > start_time`.
- `start_time >= 08:00` system-wide, regardless of facility opening time.
- Date cannot be in the past.
- Same-day reservation start must be in the future.
- Event name, event type, purpose, participants ≥ 1 required.
- Facility must be active and `OPERATIONAL`.
- Requested window must be within the facility's operating hours for that
  weekday.
- No overlapping **APPROVED** reservation for the facility.
- Equipment quantities must not exceed available stock; open maintenance is
  subtracted.
- Requested resources must be assigned to the selected facility when that
  facility has assignments configured.
- Quantities must be positive integers; equipment must be active.
- Public submissions additionally enforce facility capacity.
- A conflict returns HTTP 409 with a structured report; the client must show it
  and send the user back to Schedule.

### 9.2 Availability response

`check_availability` returns:

- facility block: id, name, status, available, operating hours, conflicts;
- per-item requested/available/total/status/message;
- `problems` list;
- `overall.ok` and message;
- requested date/time;
- callers add `pricing` and `alternatives`.

Public availability strips conflict requester/event identity and refuses
`exclude_id`.

### 9.3 Alternatives

- Generated for up to 14 days, at most 3 fully available slots.
- Candidates start at `max(opening_time, 08:00)` and 30 minutes after each
  approved reservation ends.
- Duration is preserved; slots must fit before closing.
- Each alternative is re-checked and priced.

### 9.4 Booked dates and calendar

- `booked-dates` is public, requires `facility_id`, `start`, `end`, range
  ≤ 30 days. It returns event name, facility, schedule, status label, and
  requested resource names; no requester identity, contacts, reference, or notes.
- `calendar/events` is authenticated; requesters see only their own events;
  staff see all and receive richer fields.
- Calendar views should use the server's local date, not the device date, for
  "today".

### 9.5 Pricing and fee snapshots (verified)

Pricing is computed only by `services/pricing.py` from trusted reservation
fields. The mobile client may display a quote, but never computes or submits an
authoritative total.

- **Who pays:** external reservations pay the official total. Internal campus
  reservations receive the same itemized reference quote with every line marked
  waived (`waiver_reason`: "Internal Reservation — No Payment Required") and a
  payable total of `0.00`; waived lines are not persisted as fee obligations.
- **Facility:** the active `FACILITY` `PricingRule` for the facility type. The
  scheduled duration selects whole day (≥ 8 h), half day (≥ 4 h), or per hour;
  a matching period-specific rule wins when configured. Per-hour lines multiply
  the rate by duration hours; flat periods use quantity 1. `included_hours` is
  stored for reference but is **not deducted** from the quote, and the service
  does not currently add a separate `OVERTIME` line even though that rule type
  exists.
- **Equipment:** a non-zero `FacilityResource.additional_fee` overrides the
  item rate. Otherwise the item's configured pricing wins: per-unit unit price,
  duration whole-day/half-day/additional-hour rate, or package price per
  package (packaged components are not charged separately). Legacy per-unit
  `Equipment.price` is a fallback, then the per-category `PricingRule`
  (period-specific first; a short booking without an hourly rate falls back to
  the half-day rate).
- **Environmental fee:** one active `ENVIRONMENTAL` rule if configured;
  otherwise the default ₱500.00. It is appended to every quote, including
  internal reference quotes.
- **Operator service:** external only, and only when the event is on a weekend
  or ends after 17:00 (with no date supplied, legacy estimates charge it).
  A facility resource's `operator_fee` wins over the item's operator fee; it is
  charged once per equipment line and only when required or explicitly
  requested. A legacy category operator rule applies only when a triggering
  item is present and no item-level operator fee was already used.
- **Snapshot:** external fee lines are copied to `ReservationFee` at submission
  time, with `estimated_total`; later `PricingRule` edits do not rewrite
  history. Internal reservations persist no fee rows and a zero total.
- **Payments (external, staff-managed):** `payment_type` is `DOWN_PAYMENT`
  (50% of the official total) or `FULL_PAYMENT` (100%); `amount_paid` is
  recorded, and payment status is derived (`UNPAID`, `PARTIALLY_PAID`,
  `FULLY_PAID`). Approval never blocks on payment, but an outstanding position
  requires the 409 acknowledgement described in §6.1.

### 9.6 Check-in, cancellation and reminders

- Check-in opens 3 hours before start; closes once the calendar date has passed.
- Requester cancellation is blocked within 2 days of the event date; staff exempt.
- Reminder: approved reservations are reminded once, 3 calendar days before the
  event (or immediately if approved inside that window), through in-app
  notification and email. The backend owns this; mobile must only display the
  resulting notification.

---

## 10. Equipment recommendations

Recommendations are configuration-driven from the selected facility's
`FacilityResource` rows. There is no hardcoded equipment catalog in the engine.

### 10.1 Eligibility

A resource is considered only when:

- assignment is active and `status = AVAILABLE`;
- equipment is active and `status = AVAILABLE`;
- `is_recommendable = true`;
- the event type matches (empty list = all event types);
- participant count is within the configured min/max.

No facility or zero participants → no recommendations.

### 10.2 Quantity calculations

| Calculation | Formula |
|---|---|
| `FIXED` | configured quantity |
| `PER_PARTICIPANT` | participants × configured quantity |
| `PER_GROUP` | `ceil(participants / participants_per_unit)`, minimum 1 |
| `THRESHOLD` | first tier where participants ≤ tier; otherwise the configured fallback quantity |

After calculation, `min_quantity`/`max_quantity` clamp the result.

### 10.3 Availability and response

Each recommendation contains:

- `equipment_id`, `name`, `category`;
- `quantity` (configured need, uncapped);
- `available` (during the proposed window);
- `recommended` = `min(quantity, available)`;
- `status` (`AVAILABLE`, `PARTIAL`, `UNAVAILABLE`);
- `can_fulfill`, `reason`, `calculation`, optional `warning`;
- with pricing: `unit_price`, `estimated_cost`, `reference_cost`,
  `fee_applies`.

Availability never overrides the recommendation; it caps the safe prefill and
adds a warning.

### 10.4 Pricing context

The recommendation endpoint chooses resources first, then prices them using the
**trusted** requester type. Internal users see a zero-payable, waived reference
quote. External users see the official total.

### 10.5 Mobile presentation

- Run recommendations after facility + event profile + schedule are known.
- Treat the response as a suggestion; never auto-add items the requester has not
  confirmed.
- Preserve user-edited quantities when event details change.
- Show `warning`/`can_fulfill` clearly; never submit a quantity above
  `available`.
- A server 409 on submit is authoritative even if the prefill looked valid.

---

## 11. Approval letter management

There are three distinct document concepts. Mobile must not conflate them.

### 11.1 Requester-submitted event approval letter

- Optional for every reservation; never blocks approval.
- Internal reservations only; external reservations ignore the field.
- Uploadable while `PENDING`, only when none exists.
- Image only: JPG/JPEG/PNG/WEBP, ≤ 5 MB, valid image, ≤ 40 MP.
- Stored in a private namespace; only staff can stream it.
- Public guests can upload via the public endpoint; account owners via the
  authenticated action.

### 11.2 Generated external approval letter

- Created after an external reservation is approved.
- PDF + DOCX stored on the reservation; PDF is the requester-facing document.
- Delivery state is tracked (`approval_email_status`, attempts, last error,
  sent_at); generation state is tracked separately.
- Approval is never rolled back by generation/email failure.
- Staff actions: retry generation, retry email, resend email, preview/download;
  DOCX is staff-only.
- Owner can download the generated PDF when available.

### 11.3 Internal routing letters

- GSU routing letter: permission to use the sound system.
- CAS routing letter: permission to use the LED wall.
- Generated automatically after approval where eligible; stored as PDFs.
- CAS is emailed once to the requester at approval; reprinting never re-sends.
- Staff may generate/preview both; an owner may read only the already
  generated/emailed CAS letter.
- No separate status; availability fields are derived.

### 11.4 Template settings (admin)

- Admin-only singleton configuration: signatory, designation, labels, title,
  message, introductory/instruction/additional/footer content, and a bounded
  rich-text JSON body.
- Version history with restore and preview.
- Mobile parity for this screen is optional and high-complexity (rich-text
  editor). It can be deferred behind a "manage on web" notice without affecting
  reservation parity; record the decision.

---

## 12. Email OTP verification

OTP is used for guest edit, authenticated edit, reschedule, and returning-booker
lookup. It is **not** used for login.

### 12.1 Common mechanics

- 6 numeric digits generated with a cryptographic RNG.
- Stored only as a Django password hash; session tokens stored as SHA-256 hashes.
- TTL 5 minutes for edit/reschedule; 10 minutes for booker lookup.
- Resend cooldown 60 seconds.
- Maximum 5 incorrect attempts.
- A new code invalidates earlier unconsumed codes for the same flow.
- Tokens are single-use and consumed on success.
- Payloads for edit/reschedule are encrypted at rest with Fernet derived from
  `SECRET_KEY` and a purpose string.
- Email failure returns 503 and invalidates the verification.

### 12.2 Endpoint flows

| Flow | Start | Resend | Verify |
|---|---|---|---|
| Guest edit | `POST /api/public/reservations/request-edit-otp/` | `.../resend-edit-otp/` | `.../verify-edit-otp/` |
| Account edit | `POST /api/reservations/<id>/request-edit-otp/` | `.../resend-edit-otp/` | `.../verify-edit-otp/` |
| Guest reschedule | `POST /api/public/reservations/request-reschedule-otp/` | not exposed separately; re-request the start endpoint after cooldown | `.../verify-reschedule-otp/` |
| Returning booker | `POST /api/public/reservations/booker-lookup/` | `.../booker-resend/` | `.../booker-verify/` |

All start endpoints return `verification_session`, `expires_at`,
`resend_available_at`, and a masked `email_hint` (booker also returns a masked
phone).

### 12.3 Mobile UX requirements

- Never persist OTPs or verification sessions in Drift/logs.
- Use a six-box numeric input with paste support.
- Show the masked email, countdown, resend countdown and remaining attempts from
  the server's timestamps.
- Keep the verification session in memory only; a process death restarts the
  flow.
- Never allow the OTP screen to submit an unvalidated local payload; the server
  revalidates the encrypted proposal.
- Handle 409 by returning to Schedule with the availability report.

---

## 13. Notifications

### 13.1 In-app notifications (verified)

- Stored per user with type, title, message, link, read flag, timestamp, and an
  optional unique `event_key` for idempotency.
- Requesters read only their own; staff feed merges active possible-no-show
  alerts.
- Staff notification fan-out targets active `ADMIN` and `STAFF`.
- Endpoints: list, unread count, mark one read, mark all read.
- Notification links are **web paths** (for example `/reservations/12`); mobile
  must map them to its own route (reservation id) rather than opening a browser.

### 13.2 Email notifications (verified names in `email_service.py`)

- Booking confirmation
- Reservation submitted / approved / rejected / cancelled / modified
- Revision request
- Approval letter (external) with PDF
- CAS routing letter
- Three-day reminder
- Check-in reminder
- No-show notice
- Edit OTP, reschedule OTP, booker lookup OTP
- Reschedule submitted/approved/rejected/info requested

These are backend-owned. The mobile app does not send email and must not
duplicate templates.

### 13.3 Web Push (verified)

- Browser-only: VAPID keys, HTTPS endpoint, `p256dh` + `auth` encryption keys.
- Stored in `PushSubscription` with an `app_origin` check against the configured
  frontend origin.
- The subscription endpoint validator only accepts known browser push providers.
- This mechanism is **not usable by a Flutter app** and cannot deliver FCM
  messages.

### 13.4 FCM status and decision

**FCM is not implemented anywhere in the repository.** There is no device-token
model, no FCM credentials, no HTTP v1 sender, and no mobile push endpoint.

The requested stack says "Firebase Cloud Messaging where compatible with the
existing notification infrastructure." It is currently **not compatible without
backend changes**.

Recommended decision:

1. **Parity phase:** in-app notifications only, refreshed by polling / app
   resume. This reproduces every existing message and requires zero backend
   changes.
2. **Optional later enhancement:** add a backend-owned device registration and
   FCM HTTP v1 sender (`FCMDevice` model, register/unregister endpoints, service
   account env vars), then wire `firebase_messaging` in Flutter. This must be a
   separately reviewed backend change; it must not be simulated by registering an
   FCM endpoint as a Web Push subscription.
3. Do not claim push parity until that backend work is delivered and tested.

### 13.5 Mobile notification behavior

- Poll unread count on launch, resume, and while the app is foregrounded.
- Refresh the feed after any reservation action.
- Respect read state server-side.
- Deep-link notification `link` values to mobile screens.
- Show a local notification only for messages fetched while the app is running
  (optional, and clearly local; not a substitute for server push).
- Android 13+ notification permission is needed even for local notifications.

---

## 14. Offline storage and synchronization

### 14.1 What the web app actually does

Verified in `docs/OFFLINE_FIRST_ARCHITECTURE.md` and
`frontend/src/lib/offline/**`:

- Persists successful React Query data in IndexedDB (7-day retention).
- Caches a minimal profile; never tokens, passwords, or OTPs.
- Queues only `reservation.create` (authenticated wizard) and has an unused
  approval-letter upload helper.
- Queue items carry `client_request_id`, which the authenticated create endpoint
  uses for idempotency.
- Offline creates are marked `offline_queued: true`, so they can never use the
  administrator auto-approval shortcut.
- Availability is never checked locally; Django revalidates on sync.
- 4xx responses become `FAILED` and are preserved for user review; transport/5xx
  stays `PENDING` and retries later.
- Approvals, rejections, check-in/out, payments, resubmissions, account changes,
  and edits are **server-only**.
- A public reservation cannot be queued with idempotency because public
  submissions deliberately do not store `client_request_id`.

### 14.2 Flutter offline design

Use **Drift + SQLite** as a cache/queue, never as a source of truth.

Proposed tables:

| Table | Purpose |
|---|---|
| `cached_facilities` | Facility catalog/list JSON snapshot + `fetched_at` |
| `cached_facility_resources` | Resources per facility + window key + `fetched_at` |
| `cached_reservations` | Own reservation list/detail snapshots + `fetched_at` |
| `cached_organizations` | Internal/external choices for display |
| `cached_notifications` | Last notification feed + unread count |
| `cached_profile` | Minimal user/affiliation snapshot (no tokens) |
| `pending_operations` | Queue rows (kind, payload JSON, owner id, status, attempts, last error, timestamps, idempotency key) |
| `sync_log` | Append-only outcomes for diagnostics |
| `metadata` | Schema version, owner id, last sync, cache policy |

Rules:

- Scope every table by authenticated user id; clear all data on logout and
  account switch.
- Cache only successful responses. Never cache availability as authoritative.
- Display cached data with an explicit "saved on this device / may be out of
  date" banner.
- Store tokens only in platform secure storage (Keychain/Keystore), never Drift.
- Do not persist OTPs, verification sessions, approval-letter images, or payment
  diagnostics.

### 14.3 Write queue scope

Parity-safe queue:

- **Authenticated reservation create** with a client-generated UUID as
  `client_request_id`, marked `offline_queued: true`.
- Nothing else in phase 1.

Explicitly **not** queueable:

- public reservation create (no server idempotency),
- edits/resubmits (OTP required),
- approvals/rejections,
- check-in/check-out,
- payments,
- reschedules,
- document uploads,
- profile/account changes.

### 14.4 Duplicate prevention

- Generate one UUID per user submission intent and persist it with the queue row
  and the wizard draft.
- Reuse it across retries, app restarts, and HTTP retries.
- Server returns the already-created reservation for the same
  `(client_request_id, created_by)` or recovers from the unique-constraint race.
- Never generate a new key merely because a response was lost.

### 14.5 Conflict handling

- `409` → mark `FAILED` with the full availability report; require the user to
  edit the schedule and create a new submission only after explicit review.
- `400` validation → `FAILED`, show field messages.
- `401/403` → do not retry blindly; refresh once, then require sign-in or
  approval.
- `5xx`/timeout → keep `PENDING`, exponential backoff with jitter, retry on
  connectivity/app resume.
- Never auto-merge or force-submit.

### 14.6 Connectivity

- Treat `navigator.onLine` equivalent (`connectivity_plus`) plus a successful
  `/api/health/` probe as "backend reachable".
- A 502/503/504 or timeout means unreachable.
- Do not mark the user offline merely because one request fails.
- Sync on app start, connectivity regain, app resume, and manual retry.
- Background sync (`workmanager`) is optional; Android OEM restrictions make it
  unreliable. Do not claim guaranteed background delivery. Foreground/resume
  sync is the supported contract.

### 14.7 Cached data that must never be presented as confirmed

- Availability and pricing.
- Reservation status after any server-side action.
- Approval/payment/document state.
- Permission/role/approval changes.
- Check-in validity.

---

## 15. Error handling and API validation

### 15.1 Status-code contract

| Status | Meaning in this API | Mobile behavior |
|---|---|---|
| 200/201/202/204 | Success | Update cache; 202 means an OTP/async step started |
| 400 | Validation or business-rule refusal | Show field errors or `detail`; do not retry |
| 401 | Missing/expired token | One refresh attempt, then sign-in |
| 403 | Permission/account/organization policy | Show the server `detail`/`code`; no retry |
| 404 | Not found / not visible to this caller | Show not-found; do not infer existence |
| 405 | Reserved for disabled edit endpoints | Change the client flow; never PATCH reservations |
| 409 | Conflict (availability, duplicate pending reschedule, payment warning) | Structured handling; return to the relevant step |
| 429 | Throttled | Respect cooldown; show wait message |
| 500/502/503/504 | Server/network failure | Retry only idempotent/safe requests; preserve queue |

### 15.2 Special response shapes

**Availability conflict (409):**

```json
{
  "detail": "Resource conflict detected",
  "availability": {
    "facility": {...},
    "items": [...],
    "problems": [{"type": "facility|hours|equipment", "message": "..."}],
    "overall": {"ok": false, "message": "Resource conflict detected"},
    "requested": {"date": "...", "start_time": "...", "end_time": "..."}
  }
}
```

**Payment warning (409 on approve):**

```json
{
  "detail": "…outstanding balance…",
  "code": "PAYMENT_WARNING",
  "payment": {...}
}
```

**Account not approved (403):**

```json
{
  "detail": "Your account is pending administrator approval…",
  "code": "account_not_approved"
}
```

**Cancellation window (403):**

```json
{"detail": "...", "code": "cancellation_window"}
```

**Check-in not open (403):**

```json
{
  "detail": "Check-in is not available yet…",
  "code": "check_in_not_open",
  "check_in_open_time": "…",
  "requires_override": true
}
```

### 15.3 Field-level validation to mirror

Client-side validation should mirror these messages/rules for UX, but the server
remains authoritative:

- Start time ≥ 08:00; end after start; no past date; same-day start in future.
- Required event name/type/purpose/participants.
- Positive integer quantities.
- Philippine mobile format on public submissions (`09XXXXXXXXX` or
  `+639XXXXXXXXX`).
- Capacity limit on public submissions.
- Items must be facility-assigned.
- Approval letter image type/size.
- Resubmit cannot change requester, organization, requester type, or contact
  email.
- Payment amount cannot exceed total; internal reservations cannot have payments.

### 15.4 Dio error mapping

Create a typed exception hierarchy:

- `ApiValidationException` (400/409 with decoded body)
- `AuthException` (401 after refresh)
- `PermissionException` (403; expose `code`)
- `NotFoundException` (404)
- `ThrottledException` (429; expose retry-after/cooldowns)
- `NetworkException` / `ServerException`

Never log request bodies containing OTPs, tokens, contact details, or payment
amounts. Redact `Authorization` headers.

### 15.5 Time and clock

- Use the server's timestamps for countdowns (OTP, check-in window).
- Do not rely on the device clock for eligibility. If the device clock is wrong,
  the server still decides.
- Convert server datetimes to `Asia/Manila` for display, or display the server's
  offset as provided. Do not silently reinterpret a naive reservation time in the
  device's local zone.

### 15.6 File uploads and downloads

- Use multipart with the exact backend field names:
  - `approval_letter_image` for the letter image;
  - repeated `images` for galleries.
- Authenticated downloads require an `Authorization` header; use Dio bytes and
  write to a temporary file/open a viewer. Do not use a bare URL in an external
  browser.
- Handle 401 refresh for downloads and exports.

---

## 16. Mobile application navigation

### 16.1 Public routes

| Route | Screen |
|---|---|
| `/` | Landing / entry |
| `/reserve` | Choose Internal or External |
| `/reserve/organization` | Public requester step (internal organization picker or external org form) |
| `/reserve/facility` | Facility selection |
| `/reserve/schedule` | Date/time + availability |
| `/reserve/details` | Event details + recommended resources |
| `/reserve/review` | Review and submit |
| `/reserve/otp` | Edit/reschedule OTP verification (modal or page) |
| `/track` | Track by reservation reference |
| `/track?reservation_id=…` | Web-compatible tracking entry (the web app uses this query form) |
| `/track/:reference` | Tracking detail, edit eligibility, reschedule state |
| `/track/:reference/edit` | Public edit flow (OTP) |
| `/track/:reference/reschedule` | Public reschedule request |

The wizard can be implemented as a nested GoRouter shell with a persistent
progress indicator. Do not put sensitive values in route paths; use state or a
short-lived in-memory draft.

### 16.2 Authenticated routes

| Route | Access | Screen |
|---|---|---|
| `/login` | Public | Username/password |
| `/register` | Public | Registration (inactive after success) |
| `/dashboard` | Authenticated | Role-aware summary |
| `/reservations` | Authenticated | List with status tabs/counts |
| `/reservations/:id` | Owner/staff | Detail and actions |
| `/reservations/new` | Approved | Wizard (same steps as public minus organization for non-admin) |
| `/reservations/:id/edit` | Approved owner / staff | Edit flow (OTP for owner; direct resubmit for staff) |
| `/reservations/:id/check-in` | Owner/staff | QR + check-in |
| `/reservations/:id/check-out` | Staff | Inspection form |
| `/facilities` | Authenticated | Facility list |
| `/facilities/:id` | Authenticated | Facility detail |
| `/facilities/:id/resources` | Staff | Resource assignment management |
| `/calendar` | Authenticated | Calendar |
| `/equipment` | Authenticated | Equipment list |
| `/equipment/:id` | Authenticated (staff actions) | Detail, maintenance, history |
| `/notifications` | Authenticated | Notification feed |
| `/organizations` | Staff | Registry and verification |
| `/analytics` | Staff | Dashboard analytics |
| `/reports` | Staff | Reports and exports |
| `/admin/users` | Admin | User management |
| `/admin/login-activity` | Admin | Login history |
| `/admin/audit-log` | Staff | Audit trail |
| `/admin/approval-letter` | Admin | Template settings (optional phase) |
| `/profile` | Authenticated | Profile/affiliation |
| `/offline` | Authenticated | Local cache/queue status |

### 16.3 Guards

- `AuthGuard`: redirect to `/login` when unauthenticated.
- `ApprovedGuard`: allow read-only routes but block create/edit/check-in
  actions when `is_view_only`.
- `StaffGuard`: staff-only routes; also checked by the backend.
- `AdminGuard`: admin-only routes.
- `OrganizationApprovedGuard`: wizard entry/submit blocked with the server's
  `reservation_block_reason`.
- Never rely on hidden UI as authorization; every action calls the API and
  handles 403.

### 16.4 Navigation behavior

- Deep links from notifications map web paths (`/reservations/<id>`) to mobile
  routes.
- Back from the wizard confirms discarding a draft (unless it has been saved
  locally).
- After submit, replace the wizard stack with a confirmation route so back does
  not resubmit.
- After login, preserve the intended deep link.
- After account switch/logout, clear the navigation stack and offline data.

---

## 17. Flutter architecture

### 17.1 Required stack

- Flutter + Dart
- Riverpod (state management)
- GoRouter (navigation)
- Dio (HTTP)
- Drift + SQLite (local cache/queue)
- Firebase Cloud Messaging **only if/when the backend supports it**

### 17.2 Project location and structure

Create the app in the existing repository at:

```
mobile/
```

Do not move or restructure `backend/`, `frontend/`, or `docs/`.

Proposed feature-oriented layout:

```
mobile/
  lib/
    main.dart
    app.dart
    core/
      config/            # API base URL, build flavors
      network/           # Dio client, auth interceptor, error mapping
      storage/           # secure storage, preferences
      time/              # Asia/Manila formatting
      router/            # GoRouter + guards
      theme/             # design tokens
      widgets/           # shared UI
      errors/            # typed failures
    features/
      auth/
        data/ domain/ presentation/
      public_reservation/
        data/ domain/ presentation/
      reservations/
        data/ domain/ presentation/
      facilities/
      equipment/
      calendar/
      notifications/
      organizations/
      analytics/
      admin/
      offline/
        data/ (Drift database, DAOs)
        domain/ (queue, sync)
        presentation/
    shared/
      models/            # JSON DTOs
      providers/
  test/
  integration_test/
  android/
  ios/
```

Each feature uses:

- `data/` — remote data source (Dio) and local data source (Drift), DTOs.
- `domain/` — entities and use cases where logic is non-trivial.
- `presentation/` — screens, widgets, Riverpod controllers/notifiers.

### 17.3 State management rules

- One `ApiClient` provider; one `AuthController`; one `SyncController`.
- Use `AsyncNotifier`/`Notifier` for screens with server state.
- Cache DTOs in providers keyed by request parameters.
- Do not put business rules in widgets. Availability, eligibility, pricing, and
  status rules come from the server; local logic is limited to form validation
  and presentation.
- Do not duplicate backend constants (statuses, fee rules, recommendation
  formulas). Use enum mapping for display only.

### 17.4 Networking

- `Dio` with a base URL from `--dart-define`/flavor
  (`API_BASE_URL`), defaulting to the staging/production API.
- `AuthInterceptor`:
  - attach access token;
  - single-flight refresh on 401;
  - retry once;
  - logout on refresh 401/403;
  - never attach tokens to public endpoints unnecessarily.
- Add `Idempotency`-like `client_request_id` only for authenticated create.
- Timeouts: connect 15s, receive 30s (longer for uploads/exports).
- Certificate validation stays enabled. No cleartext HTTP in release.
- Logging interceptor redacts `Authorization`, OTP, and contact fields.

### 17.5 Local database

- Drift schema versioning with migrations; tests for migrations.
- Owner-scoped queries.
- A single-writer sync coordinator with an in-memory lock (no overlapping sync
  runs).
- Rows include `fetched_at` and a TTL; expired snapshots are deleted or shown as
  stale.
- Do not cache generated PDFs or private requester images by default.

### 17.6 Auth storage

- `flutter_secure_storage` for access/refresh tokens.
- Biometric/device-lock protection optional; do not fake it with shared
  preferences.
- No tokens in Drift, logs, crash reports, or analytics.
- Clear secure storage and all Drift data on logout/account switch.

### 17.7 Forms and files

- `image_picker` / `file_picker` for approval letters and inspection photos.
- Compress only when it preserves legibility; enforce the server's 5 MB and
  dimension limits before upload.
- Validate MIME/extension client-side, but rely on the server's image verification.
- Use multipart field names exactly as documented.

### 17.8 QR and check-in

- `mobile_scanner` for QR scanning.
- The QR value is the reservation `checkin_code` UUID.
- Lookup requires a live server (`GET /api/reservations/checkin/<uuid>/`).
- After lookup, open the reservation detail; check-in itself is a separate
  action.
- Handle camera permission denial with manual UUID entry (staff only).

### 17.9 Documents

- Use `open_filex` or the platform viewer for downloaded PDFs.
- Fetch bytes with Dio and an auth header.
- Show the same availability rules as web:
  - external approval PDF: approved external, generated;
  - DOCX: staff only;
  - routing letters: staff both; owner only generated CAS.

### 17.10 Accessibility and UX

- Minimum 48dp touch targets, semantic labels, dynamic text scaling.
- Do not encode status by color alone; use labels/icons.
- Support Android back gestures and predictive back where available.
- Keyboard-safe forms and scrollable content.
- Empty/loading/error states for every server-backed screen.
- Offline banner persistent but non-blocking.

### 17.11 Localization and time

- English initially (matching the web app).
- All dates/times displayed in `Asia/Manila`.
- 12-hour clock for user-facing times, matching web copy.
- Currency `PHP` with two decimals; never compute totals locally as
  authoritative.

---

## 18. Business-process parity map

| Existing web behaviour | Mobile implementation | Source of truth |
|---|---|---|
| Account-free public reservation | Public wizard; guest reservation; tracking by reference | Public endpoints |
| Internal vs external organization selection | Same wizard, different requester step | `Reservation.RequesterType` / internal org list |
| Facility-scoped resources | Load resources by facility | `FacilityResource` |
| Suggested resources | Render recommendation response; user confirms | Recommendation engine |
| Availability + alternatives | Call availability endpoint; show conflicts and alternatives | Availability engine |
| External pricing | Show server quote; never calculate locally | Pricing service |
| Internal zero-fee waiver | Show waived reference quote | Pricing service |
| Submission validation | Mirror UX rules; always handle 400/409 | Create serializer |
| Public tracking | Reference lookup; limited fields | Public tracking serializer |
| Public edit via OTP | OTP flow; full resubmit payload | Edit verification |
| Public reschedule via OTP | OTP flow; request for staff review | Reschedule service |
| Returning booker autofill | Optional phone + OTP + `booker_session` | Booker service |
| Account dashboard | Summary + own reservations | Analytics summary / list |
| Pending edit via OTP | OTP flow | Edit verification |
| Staff direct edit | Resubmit action | Resubmit serializer |
| Approve/reject/request changes | Action buttons with reason/message | Workflow service |
| Payments | Staff-only external payment panel | Payment service |
| Check-in/out | QR + action; inspection form | Workflow service |
| No-show | Staff action with eligibility flag | No-show service |
| Approval letters | Optional upload; PDF/DOCX downloads | Approval document service |
| Routing letters | Staff preview/download; owner CAS only | Routing letter service |
| Notifications | In-app feed + unread badge | Notification model/API |
| Organization verification | Staff registry/actions | Organization views |
| Facility/equipment management | Staff CRUD, gallery, maintenance | Facilities/equipment APIs |
| Analytics/reports | Staff dashboard/report screens | Analytics APIs |
| Admin user management | Admin screens | Management views |
| Offline create | Authenticated queue only | Create idempotency |

---

## 19. Data consistency rules

1. **One backend, one database.** Mobile never creates reservations, users,
   organizations, payments, or documents locally and calls them official.
2. **Never send authoritative values the server owns:**
   - status, approved_by, approved_at;
   - estimated_total, fees, payment_required_amount;
   - requester identity/organization for non-staff;
   - availability result.
3. **Always re-read after a mutation.** Server responses are authoritative;
   update cache from the response, then refresh the list/detail.
4. **Idempotent retries only where the API supports them.** Authenticated create
   has `client_request_id`; public create does not. Do not retry public submits
   automatically.
5. **Optimistic UI is limited to navigation and read state.** Do not optimistically
   mark a reservation approved, checked in, cancelled, or paid.
6. **Race conditions are server-resolved.** Approval/check-in/no-show use row
   locks. Mobile handles the resulting 400/403/409 without retrying a different
   action silently.
7. **Stale cache is labeled.** Never present an old status as live.
8. **Account isolation.** All local data is scoped to the current user; switching
   accounts wipes the database.
9. **No local availability.** Even when offline, the UI must say availability
   cannot be confirmed.
10. **No local fee calculation.** Show the last server quote clearly marked as an
    estimate; external totals are confirmed by GSU.

---

## 20. Testing strategy

### 20.1 Backend contract protection (must not regress)

Before mobile work, protect the contracts mobile depends on with focused tests:

- Public submit: guest ownership, internal organization requirement, external
  organization resolution, capacity, phone format, pricing snapshot.
- Public tracking: guest-only, limited fields, `can_edit`.
- Public edit OTP: validation before OTP, attempt limit, 409 availability,
  resubmission stays `PENDING`.
- Public reschedule OTP: only approved/not-started, one pending, availability.
- Authenticated create: idempotency, auto-approval rules, trusted requester type.
- Approve: payment warning acknowledgement.
- Cancel/check-in/no-show eligibility boundaries.
- Availability: approved-only blocking, operating hours, 08:00 minimum,
  facility resource caps, maintenance subtraction.
- Recommendation calculations and pricing totals.
- Notification read/unread and staff merge.
- Approval-letter access control (owner vs staff; private image).

The existing suite already covers many of these; add tests only where the mobile
contract is not covered. Run:

```bash
cd backend
python manage.py check
python manage.py test
python manage.py makemigrations --check --dry-run
```

Do not weaken or skip failing tests to make mobile work pass.

### 20.2 Flutter unit tests

- DTO parsing for every endpoint used (including nullable fields and enums).
- Availability conflict parsing.
- Error mapping (400/401/403/404/409/429/5xx).
- Auth single-flight refresh and logout rules.
- Price/date/time formatting.
- Recommendation quantity display logic (presentation only).
- Drift DAO operations, owner scoping, migrations.
- Queue state machine: pending/syncing/synced/failed, retry/backoff, no duplicate
  submissions with the same key.
- Notification deep-link mapping.

### 20.3 Widget tests

- Public wizard step gates and validation messages.
- Availability unavailable/conflict state.
- Review screen read-only values.
- OTP countdown/resend/attempts.
- Reservation detail action visibility by role and backend flags.
- View-only banner and blocked writes.
- Offline banner and queued state.
- Empty/loading/error states.

### 20.4 Integration tests (live backend)

Use a disposable test database and a seeded fixture set:

- Public internal and external happy paths.
- Public tracking and edit OTP.
- Public reschedule request (guest, approved).
- Authenticated create + edit OTP + cancel.
- Staff approve/reject/request changes.
- Check-in window/override and check-out.
- No-show eligibility.
- Payment warning acknowledgement.
- External approval document generation and PDF access control.
- Offline queue sync and duplicate prevention.

Run against a local Django instance, never production.

### 20.5 Manual test matrix

- Android versions supported by the project (choose a minimum at project init).
- Small phone, large phone, tablet.
- Portrait/landscape where forms allow.
- Slow network, offline, backend down, DNS failure, 500/502.
- Expired access token during a form submission.
- Account deactivated while the app is open.
- Organization suspended while the app is open.
- Slot becomes unavailable between check and submit.
- App killed during OTP and during queue sync.
- Device clock changed.
- Camera permission denied.
- Large image upload near 5 MB.
- Notification deep links.

### 20.6 CI for mobile

Add a separate workflow (or job) once the project exists:

```bash
cd mobile
flutter pub get
flutter analyze
flutter test
flutter build apk --debug   # compile gate
```

Do not add mobile to the production deploy workflow until release signing and
store/distribution decisions are made.

---

## 21. Deployment and APK/AAB generation

### 21.1 Configuration

- `API_BASE_URL` via `--dart-define` or flavor:
  - development: local Django (emulator `10.0.2.2` or LAN IP);
  - staging: staging API origin;
  - production: production HTTPS origin.
- No secrets in the repository.
- Android network security config allows cleartext only in debug; release is
  HTTPS-only.
- Google OAuth (if added later) needs its own client IDs and redirect scheme;
  do not reuse the web client secret.

### 21.2 Android signing

- Create a release keystore outside version control.
- Store credentials in CI secrets or a local `key.properties` excluded from git.
- Verify `applicationId`, version code/name, min/target SDK.
- Never commit keystores or passwords.

### 21.3 Build commands

```bash
cd mobile
flutter pub get
flutter analyze
flutter test
flutter build apk --release --flavor prod --dart-define=API_BASE_URL=https://<production-api>
flutter build appbundle --release --flavor prod --dart-define=API_BASE_URL=https://<production-api>
```

Artifacts:

- `build/app/outputs/flutter-apk/app-prod-release.apk`
- `build/app/outputs/bundle/prodRelease/app-prod-release.aab`

Verify the built app points at the intended API and that release signing is
used (`apksigner verify` / Play Console upload check).

### 21.4 Distribution

- Internal testing: direct APK or Play internal testing track.
- Production: AAB via Play Console.
- Versioning: semantic version + monotonically increasing version code.
- Keep a release checklist: API base URL, signing, permissions, privacy policy,
  data-safety form, notification permission copy, and rollback plan.
- Mobile release is independent of backend deployment; however, API contract
  changes must be coordinated because there is no API versioning.

### 21.5 What must not change

- `compose.prod.yaml`, Dockerfiles, Nginx config, Django settings, and the
  production deploy workflow are out of scope for the mobile client.
- No new backend host, database, or mobile-specific server.

---

## 22. Gap register: existing capabilities vs mobile needs

### 22.1 Confirmed capabilities (no backend change needed)

- Public account-free reservation intake and tracking.
- Public edit and reschedule OTP flows.
- Returning booker lookup.
- JWT username/password auth and refresh.
- Full reservation lifecycle and staff actions.
- Availability, alternatives, pricing, recommendations.
- Facility-scoped resources and operator services.
- Internal/external approval documents and routing letters.
- In-app notifications and unread state.
- Organization registry/verification.
- Facility/equipment/maintenance management.
- Analytics and reports.
- Health probe.

### 22.2 Gaps and required decisions

| # | Gap | Impact | Required change | Recommendation |
|---|---|---|---|---|
| G1 | No FCM backend support | No remote push on mobile | Backend device-token model + FCM sender + endpoints; Flutter `firebase_messaging` | Defer; use in-app polling for parity |
| G2 | Google OAuth is browser-redirect + SPA fragment only | No native Google sign-in | Backend mobile token-exchange or deep-link callback | Defer; username/password first |
| G3 | Public create has no stored idempotency key | Offline public submission could duplicate | Backend accept/store a public idempotency key with a safe scope | Do not queue public submissions until delivered |
| G4 | No mobile push registration endpoint | Web Push subscriptions cannot serve Flutter | Same as G1 | Do not register FCM as Web Push |
| G5 | Availability strictly server-side | Fully offline booking is impossible | None; keep online-only | Queue only authenticated create after a successful online check |
| G6 | No API versioning | Client/backend drift risk | Process/contract tests; coordinated releases | Pin API contract; add tests |
| G7 | Generic reservation DELETE exists but web UI does not expose it | Exposing it would not be parity | None | Hide delete in mobile |
| G8 | Rich-text approval-letter admin editor | Large, low-frequency admin screen | None | Defer; manage on web |
| G9 | Public booking is guest-only; account-owned reservations cannot use public edit/reschedule | Mobile must separate guest and account flows | None | Enforce by flow and backend eligibility |
| G10 | Report exports require auth header | Bare URL download fails | None | Use authenticated byte download |
| G11 | Web Push origin validation rejects arbitrary endpoints | Cannot repurpose for mobile | Backend change for FCM | Separate feature |
| G12 | Rate limits are global/IP-based | Mobile retries can hit 429 | None | Respect cooldowns/backoff |
| G13 | No notification preferences | All in-app notifications delivered | None | Display all; no settings screen |
| G14 | No endpoint to list all facility operating hours separately | Must read from facility payload | None | Use facility detail/catalog fields |
| G15 | Campus-user lookup is capped at 20 | Staff on-behalf search may need refinement | None | Search by name; avoid paging assumptions |
| G16 | No reservation attachment list endpoint beyond approval letters | Mobile cannot show arbitrary attachments (web doesn't either) | None | Match web document surfaces only |
| G17 | Check-in QR scanning is browser `BarcodeDetector` on web | Mobile uses native scanner | None | Use `mobile_scanner`; UUID lookup endpoint unchanged |

### 22.3 Implementation dependencies

- A reachable Django API over HTTPS with CORS not relevant to native clients
  (CORS is browser-only; native HTTP is not subject to it).
- Stable media URLs/streaming endpoints for documents/images.
- SMTP configured for OTP and notifications.
- Test accounts and seeded facilities/resources/pricing.
- A decision on FCM and Google OAuth before claiming those features.
- A decision on the minimum Android version and store distribution.

---

## 23. Recommended implementation sequence

### Phase 0 — Contract baseline (no mobile code)

- Freeze the API contract used by mobile in a machine-readable OpenAPI schema if
  possible; otherwise maintain the endpoint inventory in this document.
- Add focused backend tests for any mobile-critical contract not already covered
  (see §20.1).
- Prepare seed data: internal/external organizations, facilities, operating
  hours, resources, pricing rules, staff/admin accounts.
- Record environment URLs and test credentials outside the repository.

**Exit:** the contracts are tested; no production config changed.

### Phase 1 — Flutter foundation

- Create `mobile/` with Flutter, Riverpod, GoRouter, Dio, Drift, secure storage.
- Implement app shell, theme, environment flavors, API client, typed errors,
  auth interceptor, secure token storage.
- Implement login, logout, session restore, view-only state, profile.
- Implement Drift base schema, owner scoping, and cache metadata.
- Add unit/widget tests and CI analysis/test job.

**Exit:** sign-in, session refresh, logout, and a cached dashboard shell work.

### Phase 2 — Public reservation flow (highest value, no account)

- Organization selection (internal/external).
- Facility catalog and resources.
- Schedule + availability + alternatives.
- Details + recommendations.
- Review + submit.
- Confirmation + tracking by reference.
- Public edit OTP.
- Public reschedule OTP (guest approved).
- Optional approval-letter upload for guest internal pending.
- Returning booker lookup (optional).

**Exit:** a first-time external and internal requester can book, track, edit,
and request a reschedule exactly as on web.

### Phase 3 — Internal requester

- Dashboard, reservation list with filters/counts, detail.
- Authenticated create wizard.
- Edit pending via OTP.
- Cancel, check-in, rebook expired.
- Notifications and unread badge.
- Organization approval blocking UX.

**Exit:** a campus/external member can perform every self-service action the web
app offers, with server eligibility flags driving the UI.

### Phase 4 — Staff operations

- Reservation queue and filters.
- Approve/reject/request changes.
- Reschedule review.
- Payments (external).
- Check-in QR lookup/scan, early override, check-out inspection.
- No-show.
- Approval/routing document access.
- Organization registry/verification.
- Facility/equipment read screens and core staff edits.
- Analytics summary and reports (read/export).

**Exit:** GSU staff can run the day-to-day workflow without the web app.

### Phase 5 — Offline queue

- Drift cache for facilities/resources/reservations/notifications/profile.
- Authenticated create queue with `client_request_id` and `offline_queued`.
- Connectivity/health probe, retry/backoff, sync log, conflict UI.
- Account isolation and wipe on logout.

**Exit:** a reservation created after an online availability check survives
backend downtime, syncs once, and never duplicates.

### Phase 6 — Administrative and optional surfaces

- Admin user management, login activity, audit log.
- Approval-letter settings only if explicitly prioritized (otherwise link to
  web).
- FCM only after the backend device/push work is approved and implemented.
- Google OAuth only after a reviewed mobile auth design exists.

**Exit:** admin parity is decided explicitly, not assumed.

### Phase 7 — Hardening and release

- Full accessibility pass.
- Error/empty/loading state audit.
- Network conditioning and process-death tests.
- Security review: token storage, logging, screenshots of sensitive data,
  clipboard, deep links.
- Release signing, AAB, internal testing, store listing, privacy/data-safety.
- Backend/mobile compatibility matrix.

**Exit:** a signed release candidate is tested against staging and production-like
data.

---

## 24. Definition of parity for this project

The mobile app is at parity when, for each role:

- every reservation can be created, viewed, edited (where allowed), approved/
  rejected, cancelled, checked in/out, rescheduled, and marked no-show through
  the same backend rules;
- guest requesters remain account-free and can track/edit/reschedule with email
  OTP;
- internal and external organization rules, pricing, capacity, facility-resource
  assignments, operating hours, and availability behave identically;
- approval letters and routing letters have the same visibility and generation
  rules;
- notifications reflect the same events and read state;
- staff/admin permissions match the web and are enforced by the backend, not by
  hidden buttons;
- offline behavior never creates an unconfirmed official reservation and never
  bypasses availability, authorization, or idempotency.

Anything not covered above (FCM, native Google sign-in, offline public booking,
rich-text template editing) is an explicit enhancement, not parity, and must be
tracked separately.

---

## Appendix A — Endpoint count summary (verified)

| Domain | Inventory rows (a row may cover several HTTP methods) |
|---|---|
| Health | 1 |
| Auth/account/organization/users | 21 |
| Reservations (authenticated + actions) | 31 |
| Public reservations | 21 |
| Availability/calendar/pricing | 4 |
| Facilities/equipment/maintenance | 22 |
| Notifications/push | 10 |
| Analytics/reports/chatbot | 9 |
| Approval-letter settings | 4 |
| **Total inventory rows** | **123** |

The tables in §2 are the authoritative inventory. This count is of documented
paths, not an OpenAPI operation count, and it excludes Django admin/static
routes.

## Appendix B — Key field names mobile must use

- Create/resubmit: `facility_id`, `date`, `start_time`, `end_time`,
  `event_name`, `event_type`, `purpose`, `description`,
  `expected_participants`, `contact_person`, `contact_email`, `contact_phone`,
  `notes`, `items[{equipment_id, quantity, operator}]`, `organization_id`,
  `organization`, `organization_type`, `client_request_id`, `offline_queued`.
- Public submit additionally: `requester_type`, `booker_session`.
- OTP start: `reservation_id` (public) / path id (authenticated),
  `verification_session`, `otp`.
- Approval letter: `approval_letter_image`.
- Check-out: `facility_condition`, `equipment_returned`, `missing_items`,
  `notes`, `photo`.
- Payment: `payment_type`, `amount_paid`.
- Availability: `facility_id`, `date`, `start_time`, `end_time`,
  `items`, `exclude_id`.
- Recommendations: `event_type`, `expected_participants`, `facility_id`,
  `purpose`, `special_requirements`, `date`, `start_time`, `end_time`,
  `requester_type`.
- Booked dates: `facility_id`, `start`, `end`, `exclude_id`.

## Appendix C — Commands used by the existing project

```bash
# Backend
cd backend
python manage.py check
python manage.py test
python manage.py makemigrations --check --dry-run
python manage.py runserver

# Frontend (existing web app, for reference only)
cd frontend
npm ci
npm run lint
npm run typecheck
npm test
npm run build
```

Flutter commands are intentionally not listed as executed; the app has not been
created yet.
