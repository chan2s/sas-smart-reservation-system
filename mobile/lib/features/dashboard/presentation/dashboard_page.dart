import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/time/app_time.dart';
import '../../../core/widgets/ui.dart';
import '../../../shared/models/dashboard.dart';
import '../../../shared/providers.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../offline/domain/sync_controller.dart';

class DashboardPage extends ConsumerWidget {
  const DashboardPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authControllerProvider).valueOrNull;
    final sync = ref.watch(syncControllerProvider);
    final summary = ref.watch(dashboardProvider);

    Future<void> refresh() async {
      ref.invalidate(dashboardProvider);
      await ref.read(dashboardProvider.future);
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('GSU Reserve'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
          IconButton(
            tooltip: 'Notifications',
            onPressed: () => context.go('/notifications'),
            icon: const Icon(Icons.notifications_none_rounded),
          ),
          IconButton(
            tooltip: 'Profile and settings',
            onPressed: () => context.go('/profile'),
            icon: const Icon(Icons.account_circle_outlined),
          ),
        ],
      ),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: refresh,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(
              AppTheme.pagePadding,
              16,
              AppTheme.pagePadding,
              28,
            ),
            children: [
              if (user != null) _GreetingCard(user: user),
              if (sync.pendingCount > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: InkWell(
                    onTap: () => context.push('/offline'),
                    child: OfflineBanner(
                      message:
                          '${sync.pendingCount} reservation${sync.pendingCount == 1 ? '' : 's'} '
                          'waiting to sync. Tap for status.',
                      icon: Icons.sync_problem_rounded,
                      color: AppTheme.brand,
                    ),
                  ),
                ),
              const SizedBox(height: 14),
              summary.when(
                loading: () => const Padding(
                  padding: EdgeInsets.symmetric(vertical: 60),
                  child: LoadingView(),
                ),
                error: (error, _) => ErrorView(
                  message: '$error',
                  onRetry: () => ref.invalidate(dashboardProvider),
                ),
                data: (data) =>
                    _DashboardBody(data: data, isStaff: user?.isStaff ?? false),
              ),
              const SizedBox(height: 18),
              SectionCard(
                title: 'Quick actions',
                child: Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    if (user?.canCreateReservations ?? false)
                      _QuickAction(
                        icon: Icons.add_circle_outline,
                        label: 'New reservation',
                        onTap: () => context.push('/reservations/new'),
                      ),
                    _QuickAction(
                      icon: Icons.event_note_outlined,
                      label: 'All reservations',
                      onTap: () => context.go('/reservations'),
                    ),
                    _QuickAction(
                      icon: Icons.apartment_outlined,
                      label: 'Facilities',
                      onTap: () => context.push('/facilities'),
                    ),
                    _QuickAction(
                      icon: Icons.calendar_month_outlined,
                      label: 'Calendar',
                      onTap: () => context.push('/calendar'),
                    ),
                    if (user?.isStaff ?? false) ...[
                      _QuickAction(
                        icon: Icons.qr_code_scanner,
                        label: 'Scan check-in',
                        onTap: () => context.push('/scan'),
                      ),
                      _QuickAction(
                        icon: Icons.verified_outlined,
                        label: 'Organizations',
                        onTap: () => context.push('/organizations'),
                      ),
                      _QuickAction(
                        icon: Icons.insights_outlined,
                        label: 'Analytics',
                        onTap: () => context.push('/analytics'),
                      ),
                      _QuickAction(
                        icon: Icons.description_outlined,
                        label: 'Reports',
                        onTap: () => context.push('/reports'),
                      ),
                    ],
                    if (user?.isAdmin ?? false)
                      _QuickAction(
                        icon: Icons.manage_accounts_outlined,
                        label: 'User management',
                        onTap: () => context.push('/admin/users'),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GreetingCard extends StatelessWidget {
  const _GreetingCard({required this.user});

  final dynamic user;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: AppTheme.featuredGradient,
        borderRadius: BorderRadius.circular(AppTheme.cardRadius),
        border: Border.all(color: const Color(0xFFDED2F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                backgroundColor: AppTheme.brand,
                foregroundColor: Colors.white,
                child: Text(
                  user.displayName.isEmpty
                      ? 'U'
                      : user.displayName.substring(0, 1).toUpperCase(),
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Hello, ${user.displayName}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppTheme.brandDark,
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      user.isStaff
                          ? 'GSU staff workspace'
                          : 'My reservation workspace',
                      style: TextStyle(
                        color: AppTheme.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.75),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  user.isAdmin
                      ? 'ADMIN'
                      : (user.isStaff ? 'STAFF' : 'REQUESTER'),
                  style: const TextStyle(
                    color: AppTheme.brandDark,
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.6,
                  ),
                ),
              ),
            ],
          ),
          if (user.isViewOnly) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.hourglass_top_rounded,
                    color: AppTheme.brandDark,
                    size: 18,
                  ),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Your account is pending approval. You can view information '
                      'but cannot create or change reservations yet.',
                      style: const TextStyle(
                        color: AppTheme.brandDark,
                        fontSize: 12.5,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (user.isStaff == false &&
              !user.canCreateReservations &&
              user.reservationBlockReason.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.block, color: AppTheme.brandDark, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      user.reservationBlockReason,
                      style: const TextStyle(
                        color: AppTheme.brandDark,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _DashboardBody extends StatelessWidget {
  const _DashboardBody({required this.data, required this.isStaff});

  final DashboardSummary data;
  final bool isStaff;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: _Metric(
                label: isStaff ? 'Total reservations' : 'My reservations',
                value: '${data.totalReservations}',
                icon: Icons.event_note_rounded,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _Metric(
                label: isStaff ? 'Pending review' : 'Awaiting review',
                value: '${data.pendingRequests}',
                icon: Icons.pending_actions_rounded,
                color: AppTheme.warning,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _Metric(
                label: 'Today',
                value: '${data.activeToday}',
                icon: Icons.today_rounded,
                color: AppTheme.information,
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (data.today.isNotEmpty)
          _ReservationSection(title: "Today's schedule", rows: data.today),
        if (data.pending.isNotEmpty) ...[
          const SizedBox(height: 12),
          _ReservationSection(
            title: isStaff ? 'Awaiting review' : 'Pending requests',
            rows: data.pending,
          ),
        ],
        if (data.upcoming.isNotEmpty) ...[
          const SizedBox(height: 12),
          _ReservationSection(title: 'Upcoming', rows: data.upcoming),
        ],
        if (data.recent.isNotEmpty) ...[
          const SizedBox(height: 12),
          _ReservationSection(title: 'Recent', rows: data.recent),
        ],
        if (isStaff && data.equipmentAttention.isNotEmpty) ...[
          const SizedBox(height: 12),
          SectionCard(
            title: 'Equipment attention',
            child: Column(
              children: [
                for (final item in data.equipmentAttention)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.build_circle_outlined),
                    title: Text(item.name),
                    subtitle: Text(
                      '${item.category} • ${item.available} of ${item.totalQuantity} available',
                    ),
                    trailing: StatusChip(
                      status: item.available > 0 ? 'AVAILABLE' : 'UNAVAILABLE',
                      label: item.available > 0 ? 'Ready' : 'Low stock',
                    ),
                    onTap: () => context.push('/equipment/${item.id}'),
                  ),
              ],
            ),
          ),
        ],
        if (data.today.isEmpty &&
            data.pending.isEmpty &&
            data.upcoming.isEmpty &&
            data.recent.isEmpty)
          const SectionCard(
            child: EmptyState(
              icon: Icons.event_available_outlined,
              title: 'No reservations yet',
              message:
                  'Submitted reservations and their status will appear here.',
            ),
          ),
      ],
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({
    required this.label,
    required this.value,
    required this.icon,
    this.color = AppTheme.brand,
  });

  final String label;
  final String value;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: color, size: 21),
            const SizedBox(height: 8),
            Text(
              value,
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w900,
                color: color,
              ),
            ),
            Text(
              label,
              style: const TextStyle(
                fontSize: 11,
                color: AppTheme.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ReservationSection extends StatelessWidget {
  const _ReservationSection({required this.title, required this.rows});

  final String title;
  final List<DashboardReservationRow> rows;

  @override
  Widget build(BuildContext context) {
    return SectionCard(
      title: title,
      child: Column(
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const Divider(height: 18),
            InkWell(
              onTap: () => context.push('/reservations/${rows[i].id}'),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          rows[i].eventName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${rows[i].facility} • ${AppTime.dateShort(rows[i].date)} • '
                          '${AppTime.time12(rows[i].startTime)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  StatusChip(
                    status: rows[i].status,
                    label: rows[i].statusLabel,
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _QuickAction extends StatelessWidget {
  const _QuickAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: 132,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
        decoration: BoxDecoration(
          color: AppTheme.secondaryBackground,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppTheme.border),
        ),
        child: Column(
          children: [
            Icon(icon, color: AppTheme.brand, size: 22),
            const SizedBox(height: 7),
            Text(
              label,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
