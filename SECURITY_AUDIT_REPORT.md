# GSU RESERVE — End-to-End Security Audit Report

Date: 2026-12-30
Scope: React frontend, Django/DRF backend, auth, API, PostgreSQL access layer, Docker/production configuration, file uploads and document generation, dependencies.
Mode: Read-only static review. No application file, configuration, dependency, database, or deployment was changed. No live/staging server was available, so all dynamic behaviour is marked **NOT VERIFIED** where it could not be proven from source.

---

## A. Executive Summary

The application has a strong application-layer baseline:
- Django ORM only (no raw SQL found), no SQL injection sink seen.
- No `eval`, `pickle`, `yaml.load`, or shell=True found.
- Images are verified by Pillow and by extension/MIME; approval-letter images are limited to 5 MB and checked image formats.
- Private approval letters are stored under `media/approval_letters/` and denied by nginx (`^~ /media/approval_letters/ { deny all; }`) and by the Django DEBUG URL rule.
- Object ownership checks exist in reservation actions (owner/staff), maintenance-report edit, push subscriptions, notifications.
- JWT access lifetime 60 minutes, refresh 7 days, rotation enabled, short-lived encrypted OTP edit flow with attempt limits.
- Frontend has no `dangerouslySetInnerHTML` and the built `dist/` has no source maps.
- No secrets were found hard-coded in source; `.env` is not tracked in git history.

The most important weaknesses are:
1. **Database backups with user password hashes and personal data are committed to the git repository** (`backend/dbbackups/sqlite_data_dump.json`, `backend/dbbackups/pg_backup_pre_data_transfer_20261022.dump`, `backend/db.sqlite3.backup-pre-pg-migration`). The repo has a GitHub remote. The 22+ password hashes and PII are reachable by anyone who can read the repo. Severity: **CRITICAL if the repo is public, HIGH otherwise**.
2. **Account revocation does not revoke access.** Deactivated accounts can still authenticate and refresh tokens indefinitely (`CHECK_USER_IS_ACTIVE=False`, custom `user_authentication_rule`, `ROTATE_REFRESH_TOKENS` with no blacklist). They keep read access to sensitive admin data (user list, audit log, login activity, approval-letter images). No logout/revocation endpoint exists. Severity: **HIGH**.
3. **Production container and proxy hardening is incomplete.** Backend container runs as root, no `USER`, no `read_only`, no `cap_drop`; nginx config has no CSP/HSTS/X-Frame-Options/Referrer-Policy; TLS/Caddy/firewall/SSH/Ubuntu config is not in the repository and could not be inspected. Severity: **HIGH (partly NOT VERIFIED)**.
4. **Dependency state.** `npm audit` reports 6 production-scope advisories (1 critical Vite, 3 high, 2 moderate) and 24 total (4 critical, 8 high, 11 moderate, 1 low). Backend CVEs were not scanned (`pip-audit` absent) and Django 5.1.5 / Pillow 10.4.0 are outdated. Severity: **HIGH (dev tooling), MEDIUM (runtime packages)**.
5. **Several unauthenticated public endpoints are weak or leaky.** Guest reservation edit-details lookup needs only the predictable reference `SAS-YYYY-NNNNN`; guest approval-letter upload needs only the same reference (no OTP). Routing-letter PDFs are stored under the publicly served `/media/` tree. Severity: **MEDIUM**.
6. **Production settings are reused from a dev `.env`.** `compose.prod.yaml` uses `backend/.env`; the checked-in working copy has `DJANGO_DEBUG=true`, `PUBLIC_FRONTEND_URL=http://localhost:5173`, a 5-character DB password, and `ALLOWED_HOSTS` with a LAN IP. If production uses the same file, debug, CORS and weak DB credentials apply. Severity: **HIGH if present in production, NOT VERIFIED**.

Overall security score: **52 / 100** (see section J).

---

## B. Architecture Security Assessment

### Request flow (as built)
```
Browser / PWA (React 19, Vite, localStorage JWT "sas_access"/"sas_refresh")
   |  HTTPS via Caddy (not in repo)  ->  nginx:alpine container (frontend, 127.0.0.1:4817)
   |        - /api/*, /admin/*  -> proxy_pass backend:8000
   |        - /media/approval_letters/*  -> deny all
   |        - /media/*  -> alias /srv/django-media (public)
   |        - /static/* -> alias /srv/django-static
   v
Django + DRF (gunicorn, 3 workers, backend container :8000, not host-published)
   |  Authentication: GsoJWTAuthentication (simplejwt, JWT in Authorization header)
   |  Permission defaults: IsAuthenticated + IsAccountApprovedOrReadOnly
   |  Throttling: DRF cache throttles (locmem unless CACHE_URL is set)
   |  File uploads: Pillow-validated images into MEDIA_ROOT
   |  Documents: python-docx + LibreOffice headless (subprocess list args, temp profile)
   |  Email: Gmail SMTP from env; Web Push VAPID (Docker secret)
   v
PostgreSQL 17 (database container, internal network only, no published port)
```
Positive: Postgres is not published by `compose.prod.yaml`; the backend is not published; the frontend port is bound to 127.0.0.1; DB credentials come from env, not code; `.env` is docker-ignored; frontend PWA worker keeps `/api/` NetworkOnly.

Negative: the production reverse proxy/TLS layer (Caddy, firewall, SSH, OS) is not in the repo, so TLS/HSTS/firewall/SSH/updates cannot be verified. The backend image still receives `backend/dbbackups/*` and `db.sqlite3.backup-pre-pg-migration` because `.dockerignore` does not exclude them (`*.sqlite3` does not match `db.sqlite3.backup-pre-pg-migration`).

---

## C. Vulnerability Register

Severity scale: CRITICAL = direct compromise; HIGH = significant unauthorized access/privilege/data exposure; MEDIUM = conditional weakness; LOW = minor/hardening; INFO = observation.

### CRITICAL / HIGH

**H-01 — Database backups with password hashes and PII committed to git**
- Location: `backend/dbbackups/sqlite_data_dump.json` (22 `pbkdf2_sha256` hashes, user/org PII), `backend/dbbackups/pg_backup_pre_data_transfer_20261022.dump`, `backend/db.sqlite3.backup-pre-pg-migration` (34 `pbkdf2_sha256` strings).
- Evidence: `git ls-files` lists all three; `git remote -v` shows `https://github.com/chan2s/sas-smart-reservation-system.git`.
- Exploit: clone/read the repository, extract hashes, emails, phone numbers, reservation history; offline hash cracking possible.
- Impact: mass credential disclosure (password reuse), personal-data breach, organization contact disclosure.
- Status: **CONFIRMED** (repo copies exist). Public visibility of the GitHub repo: **NOT VERIFIED**.
- Fix: purge the files from the working tree and from full git history (BFG/filter-repo), add `dbbackups/`, `*.dump`, `*.backup*` to `.gitignore`, rotate all affected credentials, force-push only after owner approval, and add a pre-commit secret scanner.

**H-02 — Deactivated accounts keep authentication, refresh, and sensitive read access**
- Location: `backend/config/settings.py` (`SIMPLE_JWT.CHECK_USER_IS_ACTIVE=False`, `ROTATE_REFRESH_TOKENS=True`, no `token_blacklist` app), `backend/accounts/jwt.py` (`user_authentication_rule` returns `user is not None`), `backend/accounts/views.py` (`RefreshView` no check), `backend/accounts/urls.py` (`AuditLogView` only `IsGsoStaff`), `backend/accounts/management_views.py` (`_AdminOnlyMixin` allows all safe methods for inactive admins).
- Exploit: an administrator deactivates a staff/admin account; that account still logs in, still refreshes (each rotation issues a new 7-day refresh token), and can `GET /api/auth/users/`, `/api/auth/audit-log/`, `/api/auth/login-activity/`, `/api/auth/organizations/`, and approval-letter images.
- Impact: revoked insiders or a stolen refresh token of a disabled account retain long-term read access to personal and audit data.
- Status: **CONFIRMED by code**. Live token behaviour: **NOT VERIFIED**.
- Fix: reject inactive users in JWT authentication and refresh (`user_authentication_rule` should require `is_active` for refresh/rotate, or enable simplejwt token blacklist and check `is_active` on refresh); add a logout endpoint that blacklists the refresh token; separate "pending approval" (new account, view-only) from "deactivated" (no access).

**H-03 — Weak container/proxy hardening**
- Location: `backend/Dockerfile.prod` (no `USER`, runs gunicorn as root), `frontend/Dockerfile.prod` (nginx master root, unpinned `nginx:alpine`), `frontend/nginx.prod.conf` (no CSP, HSTS, X-Frame-Options, Referrer-Policy, Permissions-Policy), `compose.prod.yaml` (no `read_only`, `cap_drop`, `security_opt`, `user`).
- Impact: container escape or application RCE becomes root-in-container; missing browser security headers increase XSS/clickjacking impact; no visible HSTS/CSP at the proxy.
- Status: **CONFIRMED for repo files**; Caddy/TLS/firewall/SSH/Ubuntu: **NOT VERIFIED** (no config in repo).
- Fix: add non-root `USER` in the backend image, `cap_drop: [ALL]`, `security_opt: [no-new-privileges:true]`, `read_only: true` with tmpfs for `/tmp`, pin image digests, add security headers in nginx (or verify Caddy adds them), document Caddy TLS config.

**H-04 — Production settings may inherit development `.env`**
- Location: `compose.prod.yaml` uses `env_file: ./backend/.env` for both `db` and `backend`; `backend/.env` currently has `DJANGO_DEBUG=true`, `PUBLIC_FRONTEND_URL=http://localhost:5173`, `CORS_ALLOWED_ORIGINS=http://localhost:5173,...`, `DJANGO_ALLOWED_HOSTS=localhost,127.0.0.1,backend,192.168.1.5`, and a 5-character `DB_PASSWORD` (value not reproduced).
- Impact: if the production server uses this file, debug errors, CORS, email links and weak DB credentials apply. `DEBUG` default in `settings.py` is also `true` when env is missing.
- Status: local file **CONFIRMED**; production `.env` **NOT VERIFIED**.
- Fix: fail closed — require `DJANGO_DEBUG=false` in production, validate `PUBLIC_FRONTEND_URL` is not localhost, use a strong DB password, split dev/prod env files, and add a startup settings check.

### MEDIUM

**M-01 — Public guest endpoints use only a predictable reservation reference**
- Location: `backend/reservations/views.py` `public_reservation_edit_details` (returns event details and `contact_phone` for any guest PENDING reservation by reference), `public_reservation_upload_approval_letter` (accepts an image upload by reference, no OTP), `public_reservation_track` (guest reservations by reference), `_public_edit_reservation`.
- Reference format is sequential (`SAS-2026-00032`). Throttle is 5/min per IP.
- Impact: privacy leak of guest booking details and unsolicited document uploads to pending guest reservations. Destination email phone/email is not returned except masked.
- Status: **CONFIRMED by code**. Exploitation depends on knowing/enumerating an active reference.
- Fix: require an OTP or signed token for edit-details and upload; add per-reservation attempt counters; remove `contact_phone` from unauthenticated response.

**M-02 — Routing-letter PDFs are stored under the publicly served media tree**
- Location: `backend/reservations/models.py` `routing_letter_upload_path` → `media/routing_letters/<reservation_id>/<uuid>.pdf`; `frontend/nginx.prod.conf` only denies `/media/approval_letters/`; `backend/config/urls.py` DEBUG `static()` only blocks `/media/approval_letters/`.
- Impact: internal approval/routing PDFs are served unauthenticated at `/media/routing_letters/...` if the UUID filename is known or leaked (referrers, logs, browser history). `media/inspections/` photos are likewise public.
- Status: **CONFIRMED for serving path**. Filename is random UUID, so brute enumeration is impractical.
- Fix: move routing letters and inspection photos into the denied private namespace (or a dedicated private storage), deny `^~ /media/routing_letters/` in nginx and Django URLs, serve only through authenticated API actions.

**M-03 — Rate limits collapse behind the reverse proxy**
- Location: `backend/accounts/throttling.py` uses DRF `AnonRateThrottle`/`UserRateThrottle` (keyed by `REMOTE_ADDR`); production requests arrive from nginx/Caddy, so all anonymous users share one key. `TRUSTED_PROXY_IPS` is not used for throttling.
- Impact: `auth_login` 5/min, OTP and booker-lookup 5/min, global anon 60/min become global limits. One client can lock out login/OTP for everyone (availability), and IP-based brute-force attribution is wrong.
- Status: **CONFIRMED by code** (deployment topology assumed from compose/nginx).
- Fix: use a custom throttle that derives client IP from the trusted proxy chain (`config/client_ip.get_client_ip`) or configure a real-IP middleware; set `CACHE_URL` Redis in production so limits are shared.

**M-04 — No token revocation / logout / refresh replay protection**
- Location: `backend/config/settings.py` (no `token_blacklist`; `ROTATE_REFRESH_TOKENS=True`, no `BLACKLIST_AFTER_ROTATION`), `frontend/src/lib/api.ts` (`tokenStore.clear()` is client-side only), no logout endpoint in `accounts/urls.py`.
- Impact: a stolen refresh token remains valid for its full lifetime; rotated-out refresh tokens stay valid; logout does not invalidate anything server-side.
- Status: **CONFIRMED by code**.
- Fix: add `rest_framework_simplejwt.token_blacklist`, set `BLACKLIST_AFTER_ROTATION=True`, add `POST /api/auth/logout/` that blacklists the refresh token, and bind refresh to rotation family.

**M-05 — Requester can delete own approved/active/completed reservations**
- Location: `backend/reservations/views.py` `ReservationViewSet.destroy` (only `EXPIRED` is blocked); queryset limits non-staff to own reservations.
- Impact: a requester can erase their own approved booking history, breaking audit and facility utilization records.
- Status: **CONFIRMED by code**.
- Fix: restrict delete to staff or to PENDING/REJECTED/CANCELLED states; otherwise use cancel.

**M-06 — Sensitive backups are baked into the backend image**
- Location: `backend/.dockerignore` excludes `.env`, `*.sqlite3`, `media/`, but not `dbbackups/`, `*.dump`, or `db.sqlite3.backup-pre-pg-migration`; `backend/Dockerfile.prod` does `COPY . .`.
- Impact: anyone with the image can read DB dumps and password hashes.
- Status: **CONFIRMED by file inspection**.
- Fix: extend `.dockerignore` to exclude `dbbackups/`, `*.dump`, `*.backup*`, `*.sqlite3*`, `render-test/`, tests, and docs.

**M-07 — Outdated / vulnerable dependencies**
- Backend: `Django==5.1.5` (5.1 is past end of life), `Pillow==10.4.0`, `requests==2.32.3`, `django-allauth==65.9.0`, `gunicorn==23.0.0`. `pip-audit` is not installed; CVE list **NOT VERIFIED**.
- Frontend (`npm audit`): production scope reports 6 (1 critical — Vite dev server; 3 high — react-router, es-toolkit, source-map-js; 2 moderate). Full audit: 24 (4 critical, 8 high, 11 moderate, 1 low).
- Impact: known XSS/DoS/prototype-pollution advisories in react-router, and dev-server RCE in Vite if the dev server is exposed (compose dev maps 5173 on 0.0.0.0).
- Status: `npm audit` **CONFIRMED**; backend **NOT VERIFIED**.
- Fix: run `pip-audit` and `bandit`; upgrade within the same major line; do not expose the Vite dev server; update React Router to a patched 7.x; only upgrade after compatibility tests.

**M-08 — Public reservation submission has no endpoint-specific throttle**
- Location: `backend/reservations/views.py` `public_reservation_submit` (only global anon 60/min, no `PublicReservationThrottle`).
- Impact: spam reservation creation, staff notifications and confirmation emails (email bombing of contacts/staff) from one IP.
- Status: **CONFIRMED by code**.
- Fix: add a dedicated low-rate throttle and per-IP/per-email daily cap; require captcha or email verification before notification fan-out.

**M-09 — PASSWORD-hash / token exposure and secret hygiene in local workspace**
- `backend/.env` holds real-looking Gmail app password, Google client secret, DB password (length 5), Django secret; none tracked. Root `private_key.pem` (VAPID) is present in the workspace but not tracked.
- Impact: if the working directory, a zip, or a screen share leaks, secrets are exposed; the 5-character DB password is weak.
- Status: **CONFIRMED locally**; rotation/ownership **NOT VERIFIED**.
- Fix: rotate Gmail app password, Google OAuth secret, DB password if shared; keep secrets in a password manager; never share the workspace folder.

**M-10 — Google OAuth JWT handoff in URL fragment**
- Location: `backend/accounts/oauth_views.py` → redirect to `…/auth/callback#access=…&refresh=…`; `frontend/src/lib/api.ts` `consumeOAuthFragment`.
- Status: fragment is not sent to servers and is scrubbed immediately; risk is local-history/extension access to the URL fragment. **LOW/MEDIUM**.
- Fix: use a one-time authorization code exchanged server-side, or a secure HttpOnly cookie.

### LOW / INFORMATIONAL

- **L-01** Missing HSTS and explicit cookie flags in `settings.py` (`SECURE_HSTS_SECONDS`, `SECURE_HSTS_INCLUDE_SUBDOMAINS`, `SECURE_HSTS_PRELOAD` absent; `SECURE_SSL_REDIRECT` defaults to false).
- **L-02** `SECURE_PROXY_SSL_HEADER` trusts `X-Forwarded-Proto`; nginx forwards `$http_x_forwarded_proto` from the client, so a direct client can spoof `https`.
- **L-03** JWT tokens are stored in `localStorage` (`sas_access`/`sas_refresh`), so any XSS steals both tokens. No XSS sink found (`dangerouslySetInnerHTML`/`innerHTML` absent), but storage remains a hardening gap.
- **L-04** Django admin at `/admin/` is publicly reachable through nginx; relies on Django auth + session. Consider IP allowlist or MFA.
- **L-05** No account lockout beyond per-IP throttle; `ACCOUNT_RATE_LIMITS` in allauth does not cover the custom JWT login view.
- **L-06** `register` can create accounts and reveals duplicate-email behavior only in admin serializer; no email verification (`ACCOUNT_EMAIL_VERIFICATION="none"`), so disposable emails can register, though accounts start inactive.
- **L-07** Error detail exposure if `DEBUG` is ever true in production (Django technical pages and settings).
- **L-08** nginx `client_max_body_size 25m` but upload serializers cap images at 5 MB; no request timeout tuning.
- **L-09** `media/` served with only `X-Content-Type-Options: nosniff`; no `Content-Disposition` hardening and no cache-control for public user-uploaded images.
- **L-10** Chatbot is public (10/min anon) and deterministic; no external LLM call found, so no SSRF/prompt-injection vector. **NOT VERIFIED in depth.**
- **L-11** The `backend/tmp_debug_manage.py` debug helper exists in the source tree; ensure it is removed from production images.
- **L-12** `compose.yaml` (development) publishes backend `8000:8000` and frontend `5173:5173` on all interfaces and mounts the repo; acceptable only for local development.
- **I-01** Positive controls observed: no raw SQL, no unsafe deserialization, no shell=True, uploads validated by Pillow, approval letters denied at both nginx and Django layers, ownership checks on reservation/maintenance/notification/push endpoints, `IsAdmin` and `IsGsoStaff` used on admin/organization/analytics endpoints, OTP flow has 5-attempt limit and 5-minute expiry, encrypted pending-edit payload, server-side pricing context (`trusted_requester_type`) ignores client role flags, `check_in` override validated against `actor.is_admin`, nginx pins `Host` and TLS termination is expected at Caddy.

---

## D. Endpoint Security Matrix

Auth legend: Public = AllowAny; Auth = JWT required; Approved = `IsAccountApprovedOrReadOnly` (safe methods allowed for unapproved, writes denied); Staff = ADMIN or STAFF; Admin = role ADMIN.

| Endpoint | Method | Auth / Permission | Notes / Weakness |
|---|---|---|---|
| `/api/health/` | GET | Public | Reachability only. |
| `/api/auth/login/` | POST | Public | JWT pair; throttle 5/min per IP (collapses behind proxy, M-03); inactive accounts allowed (H-02). |
| `/api/auth/refresh/` | POST | Public (token) | Rotation without blacklist (M-04); no `is_active` check (H-02). |
| `/api/auth/register/` | POST | Public | Creates inactive account; throttle 5/min. |
| `/api/auth/me/` | GET/PATCH | Auth | PATCH uses `UserSerializer`; `role` read-only, approval fields read-only. OK. |
| `/api/auth/google/`, `/google/start/`, `/google/callback/` | GET | Public | Signed state, origin allowlist, server-side code exchange. Tokens in fragment (M-10). |
| `/api/auth/affiliation/` | GET/POST | Auth + Approved? | See `organization_views`; user can only set own affiliation; approval gating present. |
| `/api/auth/internal-organizations/` | GET | Public | Seeded internal org briefs; minimal. OK. |
| `/api/auth/organizations/` | GET | Staff | Org registry, contact data. Deactivated staff can still read (H-02). |
| `/api/auth/organizations/<pk>/` | GET | Staff | Includes members (email) and history. H-02. |
| `/api/auth/organizations/<pk>/edit/`, `/verify/` | PATCH/POST | Staff + Approved | Verify uses IsGsoStaff; check whether verify should be Admin-only (INFO). |
| `/api/auth/organizations/duplicates/` | GET | Staff | H-02 read exposure. |
| `/api/auth/organizations/<pk>/reservations/` | GET | Staff | H-02. |
| `/api/auth/audit-log/` | GET | Staff | Only `IsGsoStaff`, no Approved check (H-02). |
| `/api/auth/users/` (list/create) | GET/POST | Admin + Approved | Create cannot set `is_superuser`; role can be ADMIN by admin only. Deactivated admin can GET (H-02). |
| `/api/auth/users/<pk>/` | GET/PATCH/DELETE | Admin + Approved | Blocks deleting self/superuser; role change guards. |
| `/api/auth/users/<pk>/status/`, `/password/` | POST | Admin + Approved | Password returned once; not logged. |
| `/api/auth/login-activity/` | GET | Admin + Approved | Safe GET allowed for deactivated admin (H-02). |
| `/api/facilities/` | GET | Public (active only) | Writes Staff + Approved. Gallery/other actions protected. |
| `/api/equipment/`, `/equipment-categories/` | GET | Public (active) | Writes Staff + Approved; image uploads validated. |
| `/api/facility-resources/` | GET | Auth + Approved | Writes Staff. |
| `/api/maintenance/` | GET | Auth + Approved (default) | Reporter can edit own OPEN report; resolve Staff. |
| `/api/reservations/` | GET | Auth | Non-staff filtered to `requester=user`; staff sees all. |
| `/api/reservations/` | POST | Auth + Approved | Server-side pricing/type; idempotency key; ownership set from request. |
| `/api/reservations/<pk>/` | GET | Auth | Ownership via queryset; detail serializer returns contact data only to owner/staff. |
| `/api/reservations/<pk>/` | PUT/PATCH | — | Returns 405 by design. |
| `/api/reservations/<pk>/` | DELETE | Auth + Approved | Owner can delete APPROVED/ACTIVE (M-05). |
| `/api/reservations/<pk>/approve/`, `/reject/`, `/request-changes/`, `/payments/`, `/check-out/`, reschedule actions, retry/resend | POST/PATCH | Staff + Approved | Ownership queryset; payment amount server-derived. |
| `/api/reservations/<pk>/check_in/` | POST | Auth + Approved | Owner or staff; early override validated `actor.is_admin`. |
| `/api/reservations/<pk>/cancel/` | POST | Auth + Approved | Owner or staff; cancel window enforced. |
| `/api/reservations/<pk>/resubmit/` | POST | Auth + Approved | Staff-only enforced in action; row lock. |
| `/api/reservations/<pk>/request-edit-otp/`, resend, verify | POST | Auth + Approved | Owner-only, PENDING-only, 5 attempts, 5 min, encrypted payload. |
| `/api/reservations/<pk>/approval-letter-image/` | POST | Auth + Approved | Owner/internal/PENDING/pending-doc checks; Pillow-validated image. |
| `/api/reservations/<pk>/approval-letter-image/file/` | GET | Staff | Streams requester image; deactivated staff retains access (H-02). |
| `/api/reservations/<pk>/approval-document/` | GET | Auth + Approved | Ownership via queryset; PDF only when generated. |
| `/api/reservations/<pk>/approval-document-docx/` | GET | Auth + Approved | Explicit staff-only check. |
| `/api/reservations/<pk>/routing-letter/` | GET | Auth + Approved | Staff sees both; requester own CAS only. Files publicly stored (M-02). |
| `/api/reservations/users/` | GET | Staff + Approved | Directory search (email, username). H-02 on GET. |
| `/api/reservations/counts/` | GET | Auth + Approved | Owner-scoped. |
| `/api/reservations/checkin/<uuid>/` | GET | Staff | UUID code. H-02 read exposure. |
| `/api/availability/check/`, `/availability/resources/`, `/pricing/rates/`, `/calendar/events/` | POST/GET | Auth | Auth-only reads; calendar excludes private context? **NOT VERIFIED in depth**. |
| `/api/public/reservations/track/` | POST | Public 5/min | Guest-only by reference; minimal serializer. |
| `/api/public/reservations/edit-details/` | POST | Public 5/min | Leaks guest contact phone/details by reference (M-01). |
| `/api/public/reservations/request-edit-otp/`, resend, verify | POST | Public 5/min | OTP to email on file; 5 attempts; encrypted payload. |
| `/api/public/reservations/request-reschedule-otp/`, verify | POST | Public 5/min | Guest APPROVED only; OTP. |
| `/api/public/reservations/approval-letter/` | POST | Public 5/min | Upload by reference, no OTP (M-01); image validated. |
| `/api/public/reservations/booker-lookup/`, resend, verify | POST | Public 5/min | Phone -> masked email OTP; lookup throttled. |
| `/api/public/reservations/catalog/`, `/facilities/<id>/resources/`, `/organizations/`, `/pricing/`, `/availability/`, `/booked-dates/`, `/recommendations/`, `/packages/availability/`, `/operators/availability/` | GET/POST | Public | Minimal public serializers; public availability strips conflict rows; submission spam (M-08). |
| `/api/notifications/`, push subscriptions | GET/POST/DELETE | Auth + Approved | Queryset/user-scoped; delete filters by user. |
| `/api/analytics/summary/` | GET | Auth | Staff org-wide, requester own. |
| `/api/analytics/trends|utilization|requester-breakdown|insights/`, `/reports/*` | GET | Staff | H-02 read exposure; export format allowlisted. |
| `/api/chatbot/` | POST | Public 10/min | Deterministic KB; personal-data intents gated by auth in pipeline (**NOT VERIFIED in depth**). |
| `/api/admin/settings/approval-letter/` and versions/preview | GET/PATCH/POST | Admin + Approved | Rich body validated (`_validate_body_content`). |
| `/admin/` | any | Django admin | Publicly reachable; session/CSRF; no MFA/IP allowlist. |

---

## E. Database Security Assessment

- Engine: PostgreSQL 17 (production compose), SQLite fallback in settings.
- Access: Django ORM only. No raw SQL, `cursor.execute`, `extra()`, or `RawSQL` found in non-test code. Injection risk: low.
- Privileges: single DB user from env (`DB_USERNAME`); no evidence of a least-privilege role split (app user vs migration/owner). **NOT VERIFIED on server.**
- Network: Postgres has no `ports:` mapping in `compose.prod.yaml`; it is only on the internal `app` bridge network. Good. Host firewall/`listen_addresses`/`pg_hba.conf`: **NOT VERIFIED**.
- Credentials: local `DB_PASSWORD` is 5 characters (weak, value not printed). Password rotation: **NOT VERIFIED**.
- TLS to DB: connection does not set `sslmode`; inside the Compose bridge this is usually acceptable, but should be explicit if DB ever moves off-host. **NOT VERIFIED**.
- Data at rest: passwords use Django default PBKDF2 (hashes present in backups); OTPs use `make_password`; edit payloads encrypted with Fernet key derived from `SECRET_KEY`; session tokens hashed with SHA-256. Good. Contact PII (email, phone) stored in plaintext in reservations — expected for operations, but the tracked backups expose them (H-01).
- Backups: `backend/dbbackups/*` and `backend/db.sqlite3.backup-pre-pg-migration` are tracked in git and copied into the backend image (H-01, M-06). Backup file permissions/restore procedure: **NOT VERIFIED**.
- Error leakage: Django `DEBUG` must be false; local env has true (H-04).
- Constraints: unique constraints and role constraints exist in models/migrations (e.g., unique ACD role, client_request_id idempotency); duplicate checks also in serializers. Integrity coverage: reasonable.

---

## F. Infrastructure Security Assessment

| Item | Finding | Status |
|---|---|---|
| Backend container user | Runs gunicorn as root (no `USER` in `Dockerfile.prod`) | CONFIRMED |
| Container privileges | No `cap_drop`, `read_only`, `no-new-privileges` in prod compose | CONFIRMED |
| Image tags | `python:3.12-slim`, `postgres:17-alpine`, `node:22-alpine`, `nginx:alpine` not digest-pinned | CONFIRMED |
| Exposed ports | Prod: only frontend `127.0.0.1:4817:80`; backend/db not published | CONFIRMED (good) |
| Volumes | `postgres_data`, `static_data`, `media_data` named volumes; media readable by frontend container | CONFIRMED |
| Secrets | `VAPID_PRIVATE_KEY` via Docker secret; DB/email/Google via `backend/.env` | CONFIRMED |
| `.dockerignore` | `.env` excluded; DB dumps/backups not excluded (M-06) | CONFIRMED |
| nginx headers | Only `X-Content-Type-Options` on `/media/`; no CSP/HSTS/XFO/Referrer-Policy | CONFIRMED |
| nginx `/media/approval_letters/` | Denied (`deny all`) | CONFIRMED (good) |
| nginx `/media/` | Serves `routing_letters/` and other uploads publicly (M-02) | CONFIRMED |
| Caddy TLS/HTTPS | Config not in repository | NOT VERIFIED |
| Firewall / SSH / Ubuntu updates | No config or server access | NOT VERIFIED |
| CI deploy workflow | Least-privilege `permissions: contents: read`; SSH host key pinned; health checks; rollback; uses repo secrets | CONFIRMED (good) |
| CI env | `ALLOW_DEV_TUNNELS: "true"` in backend CI only (DEBUG=false) — harmless in tests | CONFIRMED |
| Production DB access | Expected internal-only; no host port | NOT VERIFIED on host |

---

## G. Dependency Security Assessment

Frontend (`npm audit`, run against `frontend/package-lock.json`):
- `--omit=dev`: 6 vulnerabilities — 1 critical (Vite 8.2.0–8.2.4: dev-server RCE/launch-editor issues), 3 high (React Router 7.0.0–7.18.4: XSS via `escapeHtml` meta refresh, prototype pollution via turbo-stream, SSR DoS; es-toolkit compat/template injection; source-map-js DoS), 2 moderate (Terser sourcemap sourcesContent leak).
- Full audit: 24 vulnerabilities (4 critical, 8 high, 11 moderate, 1 low).
- Applicability: Vite/Terser are build/dev tools and are not in the static nginx runtime, but the dev server is published on `0.0.0.0:5173` in `compose.yaml`. React Router advisories are partly SSR-specific; the XSS is relevant to any app where user input reaches route metadata/meta refresh. Upgrade to patched releases after regression tests.
- No source maps in `frontend/dist`; no `dangerouslySetInnerHTML`; no secrets in frontend bundles (only `import.meta.env.DEV` used).

Backend (`backend/requirements.txt`):
- Pinned versions: Django 5.1.5, DRF 3.15.2, django-cors-headers 4.6.0, django-allauth 65.9.0, simplejwt 5.5.1, python-dotenv 1.0.1, psycopg 3.3.4, gunicorn 23.0.0, whitenoise 6.8.2, Pillow 10.4.0, openpyxl 3.1.5, requests 2.32.3, cryptography 46.0.3, pywebpush 2.3.0, python-docx 1.1.2.
- `pip-audit` / `bandit` / `semgrep` / `trivy` not installed in the workspace; no CVE scan was performed → **NOT VERIFIED**.
- Django 5.1 is past its support window; Pillow 10.4.0 is old; upgrade to a supported Django line (5.2 LTS/current) with tests.

Mobile (Flutter in `mobile/`): not audited in this pass. The default API base is `http://10.0.2.2:8000` (emulator dev); ensure release builds use HTTPS and no secrets are embedded. **NOT VERIFIED**.

---

## H. Remediation Roadmap (priority order)

1. **Immediately (owner action):** remove DB dumps/backups from the repository and from git history; if the GitHub repo is public, treat all user passwords as compromised and rotate credentials; restrict repository access.
2. **Immediately:** confirm production `backend/.env` has `DJANGO_DEBUG=false`, a strong DB password, a production `PUBLIC_FRONTEND_URL`/CORS allowlist, and `ALLOW_DEV_TUNNELS=false`; rotate any secret ever shared.
3. **High:** fix account revocation — enforce `is_active` in JWT auth and refresh, add token blacklist + logout endpoint, stop granting deactivated admin/staff read access to user/audit/login-activity/approval-letter data.
4. **High:** harden containers/proxy — non-root backend user, `cap_drop`, `no-new-privileges`, read-only root filesystem where possible, security headers, pinned image digests, verified Caddy TLS/HSTS configuration.
5. **High:** extend `.dockerignore` and rebuild images without backups/tests/debug helpers; run `pip-audit`, `bandit`, `trivy`, and update Django, Pillow, React Router, and Vite to patched versions.
6. **Medium:** move routing letters/inspection photos to a denied private media namespace; require OTP or signed token for public guest edit-details and approval-letter upload; add per-reservation limits.
7. **Medium:** fix throttling behind proxy (trusted client IP) and set Redis `CACHE_URL`; add dedicated throttle to public reservation submission.
8. **Medium:** restrict reservation deletion to staff or non-final statuses; add confirmation and audit.
9. **Low:** add HSTS/secure cookie settings, revisit JWT storage (HttpOnly cookie or short-lived access token + rotation), consider admin IP allowlist/MFA, remove `tmp_debug_manage.py` from images, review chatbot data scoping.

Each fix must include regression tests for the affected permission path, preserve existing API contracts, and be verified in an isolated staging environment before production.

---

## I. Verification Results

Commands/tests executed (read-only):
- `find` / `ls` project structure, backend apps, frontend `src`, `dist`, `media`.
- `git ls-files` for sensitive files; `git log --all -- <sensitive paths>`; `git remote -v`.
- `grep` for raw SQL, `subprocess`, `eval/exec`, unsafe deserialization, upload validation, permission classes, storage, `dangerouslySetInnerHTML`, console logs, `VITE_`.
- Read of `settings.py`, `urls.py`, `accounts/jwt.py`, `permissions.py`, `serializers.py`, `views.py`, `management_views.py`, `organization_views.py`, `oauth_views.py`, `throttling.py`, `client_ip.py`, `frontend.py`, `edit_verification.py`, `reservations/views.py`, `reservations/serializers.py` (upload validator), `reservations/models.py` (upload paths), `reservations/services/approval_documents.py` (subprocess section), `analytics/views.py`, `chatbot/views.py`, `notifications/views.py`, `facilities|equipment/views.py` and serializers, `frontend/nginx.prod.conf`, `frontend/vite.config.ts`, `frontend/src/lib/api.ts`, `useAuth.tsx`, Dockerfiles and compose files, deploy workflow, `.env` variable names and non-secret flags, `.env.example`.
- `npm audit --omit=dev` and `npm audit` in `frontend/`.
- Checked `dist/` for source maps (none) and `media/` layout.
- Checked `pip-audit` presence (not installed).
- Checked tracked dumps for `pbkdf2_sha256` strings (22 in JSON, 34 in SQLite backup).

Confirmed: H-01 (repo backups), H-02 (revocation logic), H-03 (repo Docker/nginx), M-02 (routing letter path), M-03 (throttling key), M-04 (no blacklist/logout), M-05 (destroy), M-06 (dockerignore), M-07 frontend (npm audit), M-08, M-10, L-items derived from code.

Not verified: production `.env`, GitHub repo visibility, Caddy TLS/HSTS, firewall/SSH/Ubuntu hardening, production Postgres `pg_hba.conf`/credentials/backup permissions, backend CVEs (no `pip-audit`), live exploitation of any endpoint, dynamic rate-limit behaviour, runtime behaviour of deactivated tokens, chatbot scoping depth, mobile release configuration.

---

## J. Overall Security Score

**52 / 100**

Methodology:
- Application code controls (SQL injection, XSS sinks, upload validation, object ownership, OTP flow, server-side pricing): partial credit, evidence from source only. (-)
- Secrets: no secrets in tracked source or frontend bundle (+), but committed DB backups with hashes/PII are a severe failure (substantial -).
- Authentication lifecycle: JWT lifetime/rotation present (+), but revocation/logout/refresh replay and deactivated-account read access are broken (substantial -).
- Authorization: role permission classes and queryset scoping are used broadly (+), several read-only endpoints lack approved-account gating and deactivation semantics are conflated with pending approval (-).
- Database: no raw SQL and internal-only Postgres (+), backups/credentials/priviliges partly unverified and weak local DB password (-).
- Infrastructure: non-published DB/backend (+), root containers, missing headers, unpinned images, no Caddy/firewall/SSH evidence (-).
- Dependencies: pinned backend requirements (+), known frontend advisories and outdated backend stack (-).
- Dynamic verification: none possible in this environment (no production/staging access) — score does not award points for unverified claims.
