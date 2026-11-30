GSO Reserve Mobile API Environment Configuration
This document describes how to configure the Flutter mobile application
to use either the local Django backend during development or the
deployed Django backend in production.
1. Environment overview
The mobile application must use the correct API base URL for the
environment in which it is running.
  Environment             API base URL                             Intended use
  Local development       http://192.168.1.5:8000/api            Flutter running on a
physical Android phone
while Django runs on
the development PC
Production              https://sasreserve.pgsytems.asia/api   Release builds
connecting to the
deployed production
backend
The local address 192.168.1.5 is the development PC's LAN address
observed during testing. It may change when the PC reconnects to the
network. Check it with ipconfig and update the development
configuration if it changes.

Do not use localhost or 127.0.0.1 as the API host when the Flutter
app runs on a physical phone. Those addresses refer to the phone itself.
For an Android emulator, the host address is commonly 10.0.2.2, but
that is not the physical-phone configuration described here.
2. Centralize the Flutter API URL
Keep the API base URL in one configuration class. Do not hardcode
different URLs in individual repositories, services, or Dio clients.

Example:
class ApiConfig {
  static const String baseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'https://sasreserve.pgsytems.asia/api',
  );
}
Configure the shared Dio client using this value:
final dio = Dio(
  BaseOptions(
    baseUrl: ApiConfig.baseUrl,
  ),
);
Adapt the example to the project's existing dependency injection,
providers, and networking architecture. Reuse the existing shared Dio
instance and interceptors rather than creating duplicate clients.
Production-safe default
The default URL is the production API. This is intentional: if a release
build is created without an explicit API_BASE_URL, it should not
accidentally point to a developer's computer.
3. Run locally on a physical Android phone
Prerequisites
- The Windows development PC and Android phone can communicate over
  the same local network.
- Django is running on the PC and listening on all interfaces.
- Django allows the PC's LAN IP in ALLOWED_HOSTS.
- Windows Firewall permits inbound TCP traffic on port 8000 for the
  appropriate private network.
- Android permits HTTP cleartext traffic for the development build
  only, if required by the app's network security configuration.
Start Django
From the backend directory:
python manage.py runserver 0.0.0.0:8000
Verify the backend from the phone
Open this URL in the phone's browser:
http://192.168.1.5:8000/api/health/
The expected health response observed during setup is:
{"status": "ok"}
A successful response confirms that the phone can reach the local Django
health endpoint. It does not, by itself, verify login, token refresh, or
every API endpoint.
Run Flutter with the local API
From the mobile directory:
flutter run --dart-define=API_BASE_URL=http://192.168.1.5:8000/api
If the PC's LAN IP changes, update the URL in this command.
4. Build production releases
Production release builds must use the deployed HTTPS API.
Release APK
flutter build apk --release --dart-define=API_BASE_URL=https://sasreserve.pgsytems.asia/api
Android App Bundle
flutter build appbundle --release --dart-define=API_BASE_URL=https://sasreserve.pgsytems.asia/api
Before distributing a release, verify that the generated app is
configured for the production URL and test it against the deployed
backend.
5. Keep Android HTTP behavior environment-specific
The local development URL uses HTTP. The production URL uses HTTPS.
- Permit cleartext HTTP only in the development configuration, using
  an Android build variant or a narrowly scoped development
  network-security configuration.
- Do not enable cleartext traffic globally for production.
- Do not disable TLS certificate validation or use permissive
  certificate callbacks.
- Production API requests must use HTTPS.
Review the project's existing Android manifest, build variants, and
network security configuration before changing them. Avoid broad
manifest changes that weaken release security.
6. Keep Django settings environment-specific
The mobile API URL and Django server settings are separate concerns.
Configure each backend environment independently.
  Setting                  Local development         Production
  DEBUG                  Development value only    False

  ALLOWED_HOSTS          Include localhost,      Include sasreserve.pgsytems.asia
127.0.0.1, and the      and any other required production
development PC LAN IP     host
(192.168.1.5)           

  CSRF_TRUSTED_ORIGINS   Add local origins only if https://sasreserve.pgsytems.asia
required by the local     when required
web/admin workflow        
PUBLIC_FRONTEND_URL    http://localhost:5173   https://sasreserve.pgsytems.asia
for the local web
frontend
Use the environment variable names and parsing logic already implemented
in the Django settings. Do not assume that editing .env has an effect
unless the settings module actually loads that file.

Important: Do not add the development PC's LAN IP to the production
ALLOWED_HOSTS just to make local phone testing work. Add it only to
the local development environment. Never expose Django's development
server as a production service.
7. Authentication and offline behavior
Changing the API base URL must not change the existing authentication or
offline-first implementation.

Preserve and verify:
- Secure storage of access and refresh credentials.
- Bounded secure-storage and network waits.
- Access-token injection through the shared API client.
- Refresh-token handling and session expiration behavior.
- Cached-profile recovery only under the existing confirmed-token and
  server-unavailable rules.
- Offline cache access and synchronization when connectivity returns.
- Safe handling of timeout, DNS, socket, HTTP, and authentication
  errors.
Do not log passwords, access tokens, refresh tokens, OTPs, or other
sensitive values.
8. Verification checklist
Local physical-device test
- [ ] Confirm the PC LAN IP using ipconfig.
- [ ] Start Django with python manage.py runserver 0.0.0.0:8000.
- [ ] Confirm the phone can open
  http://192.168.1.5:8000/api/health/.
- [ ] Confirm the response is {"status": "ok"}.
- [ ] Run Flutter with the local --dart-define.
- [ ] Verify login against the local backend.
- [ ] Verify authenticated API requests.
- [ ] Verify token refresh.
- [ ] Verify offline behavior and recovery after the server/network
  returns.
Production release test
- [ ] Build with the production HTTPS API URL.
- [ ] Confirm the release does not point to a LAN IP, localhost, or
  127.0.0.1.
- [ ] Confirm production HTTPS certificate validation remains enabled.
- [ ] Install and test the release build.
- [ ] Verify login, authenticated requests, and token refresh against
  production.
- [ ] Verify offline behavior without weakening production network
  security.
9. Troubleshooting
Django reports DisallowedHost
Example:
Invalid HTTP_HOST header: '192.168.1.5:8000'
Add 192.168.1.5 to the local development ALLOWED_HOSTS
configuration, then restart Django. Do not make this change to
production settings unless that host is genuinely required there.
Phone browser cannot open the local health endpoint
Check that:
1. Django is running with 0.0.0.0:8000, not only 127.0.0.1:8000.
2. The phone and PC can communicate over the network.
3. The PC's current LAN IP is still 192.168.1.5.
4. Windows Firewall allows inbound TCP port 8000.
5. Django's local ALLOWED_HOSTS includes the PC's LAN IP.
Phone browser works, but Flutter requests fail
Check:
- Flutter's effective API_BASE_URL.
- Whether all API services use the shared configured Dio client.
- Android cleartext HTTP restrictions in the development build.
- Request paths and whether they duplicate or omit the /api prefix.
- Dio timeout and interceptor behavior.
- Backend logs for the actual request and response status.
A successful browser health check proves basic network reachability, not
successful Flutter authentication or all API operations.
10. Rules for future changes
1. Keep development and production API URLs separate.
2. Keep the production URL as the safe default.
3. Use --dart-define=API_BASE_URL=... to select the target at
   build/run time.
4. Keep URL configuration centralized.
5. Never hardcode environment-specific URLs in individual API services.
6. Never weaken production TLS validation to solve a local development
   problem.
7. Do not change production Django environment variables while
   configuring local testing.
8. Test the actual target environment before distributing a build.