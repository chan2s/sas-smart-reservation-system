import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/app_env.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/ui.dart';
import '../../offline/domain/sync_controller.dart';
import 'auth_controller.dart';

class ProfilePage extends ConsumerWidget {
  const ProfilePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authControllerProvider).valueOrNull;
    final sync = ref.watch(syncControllerProvider);
    if (user == null) {
      return const Scaffold(body: LoadingView());
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Profile')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(14),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 28,
                      backgroundColor: AppTheme.brand,
                      child: Text(
                        user.displayName.isEmpty
                            ? 'U'
                            : user.displayName.substring(0, 1).toUpperCase(),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            user.displayName,
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          Text(
                            '@${user.username} • ${user.role}',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey.shade600,
                            ),
                          ),
                          if (user.organization.isNotEmpty)
                            Text(
                              user.organization,
                              style: const TextStyle(fontSize: 12.5),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (user.isViewOnly) ...[
              const SizedBox(height: 10),
              const OfflineBanner(
                icon: Icons.hourglass_top,
                message:
                    'Account pending approval. Read-only until an administrator '
                    'approves the account.',
                color: Color(0xFF9A5B13),
              ),
            ],
            if (!user.canCreateReservations &&
                user.reservationBlockReason.isNotEmpty) ...[
              const SizedBox(height: 10),
              OfflineBanner(
                icon: Icons.block,
                message: user.reservationBlockReason,
                color: const Color(0xFFB3261E),
              ),
            ],
            const SizedBox(height: 12),
            SectionCard(
              title: 'Account',
              child: Column(
                children: [
                  InfoRow(label: 'Email', value: user.email),
                  InfoRow(label: 'Affiliation', value: user.affiliationLabel),
                  if (user.organizationVerificationStatus.isNotEmpty)
                    InfoRow(
                      label: 'Organization status',
                      value: user.organizationVerificationStatus,
                    ),
                  InfoRow(
                    label: 'Account status',
                    value: user.isApproved ? 'Approved' : 'Pending approval',
                  ),
                  InfoRow(label: 'Backend', value: AppEnv.apiBaseUrl),
                ],
              ),
            ),
            const SizedBox(height: 12),
            SectionCard(
              title: 'Offline & sync',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  InfoRow(
                    label: 'Pending writes',
                    value: '${sync.pendingCount}',
                  ),
                  InfoRow(
                    label: 'Connectivity',
                    value: sync.online ? 'Online' : 'Offline',
                  ),
                  const SizedBox(height: 6),
                  OutlinedButton.icon(
                    onPressed: () => context.push('/offline'),
                    icon: const Icon(Icons.sync),
                    label: const Text('Open sync status'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            SectionCard(
              title: 'Tools',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _link(
                    context,
                    Icons.apartment_outlined,
                    'Facilities',
                    '/facilities',
                  ),
                  _link(
                    context,
                    Icons.inventory_2_outlined,
                    'Equipment',
                    '/equipment',
                  ),
                  _link(
                    context,
                    Icons.calendar_month_outlined,
                    'Calendar',
                    '/calendar',
                  ),
                  if (user.isStaff) ...[
                    _link(
                      context,
                      Icons.verified_outlined,
                      'Organizations',
                      '/organizations',
                    ),
                    _link(
                      context,
                      Icons.insights_outlined,
                      'Analytics',
                      '/analytics',
                    ),
                    _link(
                      context,
                      Icons.description_outlined,
                      'Reports',
                      '/reports',
                    ),
                    _link(
                      context,
                      Icons.receipt_long_outlined,
                      'Audit log',
                      '/audit-log',
                    ),
                  ],
                  if (user.isAdmin) ...[
                    _link(
                      context,
                      Icons.manage_accounts_outlined,
                      'User management',
                      '/admin/users',
                    ),
                    _link(
                      context,
                      Icons.login_outlined,
                      'Login activity',
                      '/admin/login-activity',
                    ),
                    _link(
                      context,
                      Icons.article_outlined,
                      'Approval letter settings',
                      '/admin/approval-letter',
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: () async {
                final confirmed = await confirmAction(
                  context,
                  title: 'Sign out?',
                  message:
                      'Cached reservations and queued writes for this account '
                      'will be cleared from this device.',
                  confirmLabel: 'Sign out',
                  destructive: true,
                );
                if (!confirmed) return;
                await ref.read(authControllerProvider.notifier).logout();
                if (context.mounted) context.go('/login');
              },
              icon: const Icon(Icons.logout, color: Colors.red),
              label: const Text(
                'Sign out',
                style: TextStyle(color: Colors.red),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _link(BuildContext context, IconData icon, String label, String path) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon),
      title: Text(label, style: const TextStyle(fontSize: 14)),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => context.push(path),
    );
  }
}
