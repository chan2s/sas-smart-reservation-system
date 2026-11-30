# GSO Reserve — Android Release Checklist

The mobile app is a client of the existing Django REST API. Releasing it does
not require a backend deployment, but API contract changes must be coordinated
because the API is not versioned.

## 1. Application identity

| Setting | Value | Where |
|---|---|---|
| Application ID | `ph.edu.norsu.gso.reserve` | `android/app/build.gradle.kts` |
| Namespace | `ph.edu.norsu.gso.gso_reserve` | `android/app/build.gradle.kts` |
| Display name | `GSO Reserve` | `android/app/src/main/AndroidManifest.xml` |
| Version | `1.0.0+1` | `pubspec.yaml` |
| Icon | `assets/icon/app_icon.jpg` (adaptive, `#0E6B4F`) | `pubspec.yaml` → `flutter_launcher_icons` |

Regenerate launcher icons after changing the source image:

```bash
cd mobile
dart run flutter_launcher_icons
```

## 2. Permissions

Declared in `android/app/src/main/AndroidManifest.xml`:

- `INTERNET` — all API traffic.
- `CAMERA` — QR check-in scanning (`mobile_scanner`). The scanner requests
  permission at runtime; denial falls back to manual code entry.
- `READ_MEDIA_IMAGES` (Android 13+) / `READ_EXTERNAL_STORAGE` (≤ 32) — picking
  an approval-letter image or inspection photo.

There is no location, contacts, or background-service permission. Offline sync
runs only while the app is foregrounded/resumed.

## 3. API endpoint

The base URL is compile-time configuration, not a secret:

```bash
# Android emulator → local Django
flutter build apk --debug

# Any explicit backend
flutter build apk --release --dart-define=API_BASE_URL=https://api.example.org
```

`API_BASE_URL` must be the API origin **without** `/api`; the client appends
`/api`. Release builds must use HTTPS: Android blocks cleartext by default for
the configured target SDK, and no cleartext exception is declared.

Confirm the target backend in-app: **Profile → Environment** shows the API host,
environment label (`--dart-define=APP_ENV=production`) and build mode.

## 4. Release signing

Signing material must never be committed. `android/.gitignore` excludes
`key.properties` and keystores.

1. Create a keystore outside version control (or in `android/`, which is
   ignored):

   ```bash
   keytool -genkey -v -keystore gso-release.jks -keyalg RSA \
     -keysize 2048 -validity 10000 -alias gso
   ```

2. Create `mobile/android/key.properties`:

   ```properties
   storePassword=<password>
   keyPassword=<password>
   keyAlias=gso
   storeFile=<absolute-or-relative path to gso-release.jks>
   ```

3. `build.gradle.kts` automatically uses the `release` signing config when
   `key.properties` exists. **Without it, release builds fall back to the debug
   key** so QA builds still work. A store upload must be signed with the real
   keystore.

4. Back up the keystore and passwords. Losing them prevents app updates.

In CI, write `key.properties` and the keystore from encrypted secrets before
building; never print their values.

## 5. Build commands

```bash
cd mobile
flutter pub get
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test

# Debug APK (installable on a device)
flutter build apk --debug

# Production APK
flutter build apk --release \
  --dart-define=API_BASE_URL=https://<production-api-origin> \
  --dart-define=APP_ENV=production

# Android App Bundle for Play Console
flutter build appbundle --release \
  --dart-define=API_BASE_URL=https://<production-api-origin> \
  --dart-define=APP_ENV=production
```

Artifacts:

- `build/app/outputs/flutter-apk/app-debug.apk`
- `build/app/outputs/flutter-apk/app-release.apk`
- `build/app/outputs/bundle/release/app-release.aab`

Verify the signing certificate before distribution:

```bash
apksigner verify --verbose build/app/outputs/flutter-apk/app-release.apk
```

## 6. Pre-release verification

Run through this against the intended backend (never production data for tests):

- [ ] Sign in with an approved account; sign out and confirm local data is
      wiped and secure storage is cleared.
- [ ] Unapproved account shows the view-only state and writes are blocked.
- [ ] Public internal and external reservation submitted; reference returned.
- [ ] Tracking by reference works without an account.
- [ ] Public edit and reschedule OTP arrive by email and apply correctly.
- [ ] Authenticated reservation create, OTP edit, cancel, check-in.
- [ ] Staff approve / reject / request changes; payment warning acknowledgement.
- [ ] QR scan resolves a reservation; check-out inspection submits.
- [ ] External approval PDF downloads and opens; routing letters respect role.
- [ ] Notifications list, unread badge, mark read / mark all read.
- [ ] Airplane mode: cached data labelled as saved; authenticated create queues;
      public submit is blocked; sync completes once and does not duplicate.
- [ ] Rotate/restart during an OTP flow; the flow restarts rather than reusing
      a stale session.
- [ ] Install the release APK on a physical device and confirm the API host.

## 7. Store submission

- Privacy policy covering account data, uploaded images, and contact details.
- Data-safety form: app collects name/email/phone for reservations; no
  advertising or third-party analytics SDK is present.
- Notification permission copy (Android 13+) if local notifications are enabled.
- Internal testing track first, then staged rollout.
- Keep `versionCode` monotonically increasing and `versionName` semver.
- Rollback plan: halt the rollout; the backend remains backward compatible for
  the released client.

## 8. Known limitations at this release

- No remote push notifications: FCM requires a backend device-token model and
  sender, which does not exist. In-app notifications are polled.
- No native Google sign-in: the existing OAuth flow is browser-redirect only.
- Public (guest) submissions cannot be queued offline because the public create
  endpoint has no stored idempotency key.
- Approval-letter template editing (rich text + versions) remains web-only by
  product decision; staff document actions are available in the app.
- Integration tests that require a live Django instance are not automated in CI.
