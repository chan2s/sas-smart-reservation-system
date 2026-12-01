import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../features/admin/presentation/approval_letter_admin_page.dart';
import '../../features/admin/presentation/audit_log_page.dart';
import '../../features/admin/presentation/login_activity_page.dart';
import '../../features/admin/presentation/user_management_page.dart';
import '../../features/analytics/presentation/analytics_page.dart';
import '../../features/analytics/presentation/reports_page.dart';
import '../../features/auth/domain/user.dart';
import '../../features/auth/presentation/auth_controller.dart';
import '../../features/auth/presentation/login_page.dart';
import '../../features/auth/presentation/profile_page.dart';
import '../../features/auth/presentation/register_page.dart';
import '../../features/auth/presentation/splash_page.dart';
import '../../features/calendar/presentation/calendar_page.dart';
import '../../features/dashboard/presentation/dashboard_page.dart';
import '../../features/equipment/presentation/equipment_detail_page.dart';
import '../../features/equipment/presentation/equipment_form_page.dart';
import '../../features/equipment/presentation/equipment_list_page.dart';
import '../../features/facilities/presentation/facility_detail_page.dart';
import '../../features/facilities/presentation/facility_form_page.dart';
import '../../features/facilities/presentation/facility_list_page.dart';
import '../../features/facilities/presentation/facility_resources_page.dart';
import '../../features/notifications/presentation/notifications_page.dart';
import '../../features/offline/presentation/offline_page.dart';
import '../../features/organizations/presentation/organization_detail_page.dart';
import '../../features/organizations/presentation/organization_list_page.dart';
import '../../features/public_reservation/presentation/booker_lookup_page.dart';
import '../../features/public_reservation/presentation/public_edit_page.dart';
import '../../features/public_reservation/presentation/public_home_page.dart';
import '../../features/public_reservation/presentation/public_reschedule_page.dart';
import '../../features/public_reservation/presentation/public_track_detail_page.dart';
import '../../features/public_reservation/presentation/public_track_page.dart';
import '../../features/reservations/presentation/booking_wizard_page.dart';
import '../../features/reservations/presentation/check_out_page.dart';
import '../../features/reservations/presentation/qr_scan_page.dart';
import '../../features/reservations/presentation/reservation_detail_page.dart';
import '../../features/reservations/presentation/reservation_edit_page.dart';
import '../../features/reservations/presentation/reservation_list_page.dart';
import '../logging/debug_log.dart';
import 'app_shell.dart';

final routerProvider = Provider<GoRouter>((ref) {
  final refresh = _RouterRefresh();
  ref.listen(authControllerProvider, (_, __) => refresh.notify());
  ref.onDispose(refresh.dispose);

  return GoRouter(
    initialLocation: '/',
    refreshListenable: refresh,
    redirect: (context, state) {
      final auth = ref.read(authControllerProvider);
      final user = auth.valueOrNull;
      final path = state.uri.path;
      final isPublic = _isPublicPath(path);
      // A sign-in submission is a loading state too, but it is not a session
      // restore: replacing the login form with the splash screen there would
      // hide the outcome of the attempt (including its error).
      final signingIn = ref.read(authControllerProvider.notifier).isSigningIn;

      if (auth.isLoading && user == null && !signingIn) {
        return _redirect(path, auth, path == '/splash' ? null : '/splash');
      }
      if (user == null) {
        if (path == '/splash') return _redirect(path, auth, '/login');
        if (isPublic) return null;
        final from = Uri.encodeComponent(state.uri.toString());
        return _redirect(path, auth, '/login?from=$from');
      }
      if (path == '/login' || path == '/register' || path == '/splash') {
        return _redirect(path, auth, '/dashboard');
      }
      if (path.startsWith('/admin') && !user.isAdmin) {
        return _redirect(path, auth, '/dashboard');
      }
      if ((path.startsWith('/organizations') ||
              path.startsWith('/analytics') ||
              path.startsWith('/reports') ||
              path == '/audit-log') &&
          !user.isStaff) {
        return _redirect(path, auth, '/dashboard');
      }
      if (path == '/scan' && !user.isStaff) {
        return _redirect(path, auth, '/dashboard');
      }
      if ((path == '/facilities/new' ||
              path == '/equipment/new' ||
              (path.startsWith('/facilities/') &&
                  path.endsWith('/resources')) ||
              (path.startsWith('/facilities/') && path.endsWith('/edit')) ||
              (path.startsWith('/equipment/') && path.endsWith('/edit'))) &&
          !user.isStaff) {
        return _redirect(path, auth, '/dashboard');
      }
      if (path == '/reservations/new' && !user.canCreateReservations) {
        return _redirect(path, auth, '/dashboard');
      }
      return null;
    },
    routes: [
      GoRoute(path: '/', builder: (_, __) => const PublicHomePage()),
      GoRoute(
        path: '/reserve',
        builder: (context, state) => BookingWizardPage(
          publicFlow: true,
          initialRequesterType: state.uri.queryParameters['type'] == 'external'
              ? 'EXTERNAL'
              : 'CAMPUS',
        ),
      ),
      GoRoute(path: '/track', builder: (_, __) => const PublicTrackPage()),
      GoRoute(
        path: '/track/:reference',
        builder: (context, state) => PublicTrackDetailPage(
          reference: state.pathParameters['reference']!,
        ),
        routes: [
          GoRoute(
            path: 'edit',
            builder: (context, state) =>
                PublicEditPage(reference: state.pathParameters['reference']!),
          ),
          GoRoute(
            path: 'reschedule',
            builder: (context, state) => PublicReschedulePage(
              reference: state.pathParameters['reference']!,
            ),
          ),
        ],
      ),
      GoRoute(
        path: '/booker-lookup',
        builder: (_, __) => const BookerLookupPage(),
      ),
      GoRoute(
        path: '/login',
        builder: (context, state) =>
            LoginPage(redirectTo: state.uri.queryParameters['from']),
      ),
      GoRoute(path: '/register', builder: (_, __) => const RegisterPage()),
      GoRoute(path: '/splash', builder: (_, __) => const SplashPage()),
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) =>
            AppShell(navigationShell: navigationShell),
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/dashboard',
                builder: (_, __) => const DashboardPage(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/reservations',
                builder: (context, state) => ReservationListPage(
                  initialStatus: state.uri.queryParameters['status'],
                ),
                routes: [
                  GoRoute(
                    path: 'new',
                    builder: (context, state) => BookingWizardPage(
                      rebookId: int.tryParse(
                        state.uri.queryParameters['rebook'] ?? '',
                      ),
                    ),
                  ),
                  GoRoute(
                    path: ':id',
                    builder: (context, state) => ReservationDetailPage(
                      id: int.parse(state.pathParameters['id']!),
                    ),
                    routes: [
                      GoRoute(
                        path: 'edit',
                        builder: (context, state) => ReservationEditPage(
                          id: int.parse(state.pathParameters['id']!),
                        ),
                      ),
                      GoRoute(
                        path: 'checkout',
                        builder: (context, state) => CheckOutPage(
                          id: int.parse(state.pathParameters['id']!),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/notifications',
                builder: (_, __) => const NotificationsPage(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/profile',
                builder: (_, __) => const ProfilePage(),
              ),
            ],
          ),
        ],
      ),
      GoRoute(
        path: '/facilities',
        builder: (_, __) => const FacilityListPage(),
      ),
      GoRoute(
        path: '/facilities/new',
        builder: (_, __) => const FacilityFormPage(),
      ),
      GoRoute(
        path: '/facilities/:id',
        builder: (context, state) =>
            FacilityDetailPage(id: int.parse(state.pathParameters['id']!)),
      ),
      GoRoute(
        path: '/facilities/:id/edit',
        builder: (context, state) =>
            FacilityFormPage(id: int.parse(state.pathParameters['id']!)),
      ),
      GoRoute(
        path: '/facilities/:id/resources',
        builder: (context, state) => FacilityResourcesPage(
          facilityId: int.parse(state.pathParameters['id']!),
        ),
      ),
      GoRoute(
        path: '/equipment',
        builder: (_, __) => const EquipmentListPage(),
      ),
      GoRoute(
        path: '/equipment/new',
        builder: (_, __) => const EquipmentFormPage(),
      ),
      GoRoute(
        path: '/equipment/:id',
        builder: (context, state) =>
            EquipmentDetailPage(id: int.parse(state.pathParameters['id']!)),
      ),
      GoRoute(
        path: '/equipment/:id/edit',
        builder: (context, state) =>
            EquipmentFormPage(id: int.parse(state.pathParameters['id']!)),
      ),
      GoRoute(path: '/calendar', builder: (_, __) => const CalendarPage()),
      GoRoute(
        path: '/organizations',
        builder: (_, __) => const OrganizationListPage(),
      ),
      GoRoute(
        path: '/organizations/:id',
        builder: (context, state) =>
            OrganizationDetailPage(id: int.parse(state.pathParameters['id']!)),
      ),
      GoRoute(path: '/analytics', builder: (_, __) => const AnalyticsPage()),
      GoRoute(path: '/reports', builder: (_, __) => const ReportsPage()),
      GoRoute(
        path: '/reports/:slug',
        builder: (context, state) =>
            ReportDetailPage(slug: state.pathParameters['slug']!),
      ),
      GoRoute(path: '/scan', builder: (_, __) => const QrScanPage()),
      GoRoute(path: '/offline', builder: (_, __) => const OfflinePage()),
      GoRoute(path: '/audit-log', builder: (_, __) => const AuditLogPage()),
      GoRoute(
        path: '/admin/users',
        builder: (_, __) => const UserManagementPage(),
      ),
      GoRoute(
        path: '/admin/login-activity',
        builder: (_, __) => const LoginActivityPage(),
      ),
      GoRoute(
        path: '/admin/approval-letter',
        builder: (_, __) => const ApprovalLetterAdminPage(),
      ),
    ],
    errorBuilder: (context, state) => Scaffold(
      appBar: AppBar(title: const Text('Not found')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.explore_off_outlined, size: 54),
              const SizedBox(height: 12),
              const Text('This screen does not exist.'),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => context.go('/'),
                child: const Text('Go home'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
});

/// Applies [target] and logs the decision (debug builds only).
String? _redirect(String path, AsyncValue<Object?> auth, String? target) {
  if (target != null) {
    routerLog('$path -> $target (auth=${_describeAuth(auth)})');
  }
  return target;
}

String _describeAuth(AsyncValue<Object?> auth) {
  final user = auth.valueOrNull;
  if (user is AppUser) return 'authenticated:${user.role}';
  return auth.isLoading ? 'restoring' : 'unauthenticated';
}

bool _isPublicPath(String path) {
  if (path == '/' ||
      path == '/login' ||
      path == '/register' ||
      path == '/splash' ||
      path == '/booker-lookup') {
    return true;
  }
  return path.startsWith('/reserve') || path.startsWith('/track');
}

class _RouterRefresh extends ChangeNotifier {
  void notify() => notifyListeners();
}
