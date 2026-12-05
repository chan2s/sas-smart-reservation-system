# GSU Reserve API environment setup

The mobile app reads `API_BASE_URL` at compile time with Dart's
`String.fromEnvironment`. The value is an API server origin. The shared
`AppEnv` configuration adds the existing `/api` prefix, and the single Dio
`ApiClient` uses that result for requests and token refresh. Endpoints,
authentication interceptors, timeouts, and error handling are unchanged.

If no value is supplied, the app uses `http://10.0.2.2:8000`, which is the
Android Emulator's special address for reaching the development computer's
localhost. For other environments, pass the desired origin when running or
building the app. A new app build is required after changing the value.

## Android emulator

Run the Django development server on the development computer and launch the
app with:

```powershell
flutter run --dart-define=API_BASE_URL=http://10.0.2.2:8000
```

The app sends requests to `http://10.0.2.2:8000/api/...`.

## Physical Android device

Connect the phone and laptop to the same local network. Start Django so it
listens on all interfaces, not only loopback:

```powershell
python manage.py runserver 0.0.0.0:8000
```

Run Flutter with the laptop's current LAN address (the configured address for
this setup is `192.168.1.5`):

```powershell
flutter run --dart-define=API_BASE_URL=http://192.168.1.5:8000
```

If the laptop's address changes, use its current IPv4 address in the command.
Do not put the LAN address permanently in application source code. Configure
Django's local `ALLOWED_HOSTS` to accept `192.168.1.5` (and any current LAN
address in use). If the phone cannot reach Django, check that Windows Firewall
allows inbound TCP port 8000 on the private network. Keep the development
server private to the trusted LAN; do not expose it publicly.

## Production releases

Build a production APK:

```powershell
flutter build apk --release --dart-define=API_BASE_URL=https://sasreserve.pgsytems.asia
```

Build a production Android App Bundle:

```powershell
flutter build appbundle --release --dart-define=API_BASE_URL=https://sasreserve.pgsytems.asia
```

Production requests use `https://sasreserve.pgsytems.asia/api/...`. Always
provide the production URL when creating a release. The compile-time default
is intended for local emulator development.

## Changing environments

Pass a different `API_BASE_URL` to `flutter run`, `flutter build apk`, or
`flutter build appbundle`. Use the server origin without `/api`; the app adds
that prefix centrally. The configuration also accepts an origin that already
ends in `/api`. Changing the build value does not clear or migrate local
SQLite data, secure tokens, cached backend data, or pending offline work.

The app continues to use its existing offline-first cache and synchronization
queue. Cached data remains available when the backend is unreachable, pending
operations remain stored until synchronization succeeds, and connectivity or
backend recovery triggers the existing sync flow. API environment selection
does not change that storage or authentication behavior.

## Network requirements

- The phone and laptop must be on the same reachable local network for
  physical-device development.
- Django must bind to `0.0.0.0:8000`; `127.0.0.1:8000` only accepts local
  computer connections.
- Django `ALLOWED_HOSTS` must include the laptop's LAN IP for local testing.
- Windows Firewall may need an inbound TCP 8000 rule for the private network.
- Android cleartext HTTP is allowed by this project's debug manifest only;
  release builds keep cleartext disabled. Production uses HTTPS.
- Do not expose Django's development server publicly.
