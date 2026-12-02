import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/time/app_time.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/ui.dart';
import '../../../shared/models/notification.dart';
import '../../../shared/providers.dart';
import 'unread_controller.dart';

class NotificationsPage extends ConsumerStatefulWidget {
  const NotificationsPage({super.key});

  @override
  ConsumerState<NotificationsPage> createState() => _NotificationsPageState();
}

class _NotificationsPageState extends ConsumerState<NotificationsPage> {
  bool _markingAll = false;

  Future<void> _open(AppNotification notification) async {
    if (!notification.read) {
      try {
        await ref
            .read(notificationRepositoryProvider)
            .markRead(notification.id);
        ref.invalidate(notificationsProvider);
        await ref.read(unreadCountProvider.notifier).refresh();
      } catch (_) {
        // Opening the reservation is still useful if read-state update fails.
      }
    }
    final route = notification.mobileRoute;
    if (!mounted) return;
    if (route != null) {
      context.push(route);
    } else {
      showInfoSnack(context, notification.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final notifications = ref.watch(notificationsProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Notifications'),
        actions: [
          TextButton(
            onPressed: _markingAll
                ? null
                : () async {
                    setState(() => _markingAll = true);
                    await ref.read(unreadCountProvider.notifier).markAllRead();
                    if (mounted) {
                      ref.invalidate(notificationsProvider);
                      setState(() => _markingAll = false);
                    }
                  },
            child: const Text('Mark all read'),
          ),
        ],
      ),
      body: SafeArea(
        child: AsyncView(
          value: notifications,
          onRefresh: () async {
            ref.invalidate(notificationsProvider);
            await ref.read(notificationsProvider.future);
            await ref.read(unreadCountProvider.notifier).refresh();
          },
          emptyCheck: (page) => page.results.isEmpty,
          empty: const EmptyState(
            icon: Icons.notifications_none,
            title: 'No notifications',
            message: 'Reservation updates and reminders will appear here.',
          ),
          builder: (page) => RefreshIndicator(
            onRefresh: () async {
              ref.invalidate(notificationsProvider);
              await ref.read(notificationsProvider.future);
            },
            child: ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              itemCount: page.results.length,
              separatorBuilder: (_, __) => const SizedBox(height: 10),
              itemBuilder: (context, index) {
                final item = page.results[index];
                return Card(
                  color: item.read ? AppTheme.surface : const Color(0xFFF1ECF8),
                  child: ListTile(
                    onTap: () => _open(item),
                    leading: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: item.read
                            ? AppTheme.secondaryBackground
                            : AppTheme.lavender,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        item.type == 'MAINTENANCE' || item.type == 'EQUIPMENT'
                            ? Icons.build_outlined
                            : Icons.event_note_outlined,
                        size: 20,
                      ),
                    ),
                    title: Row(
                      children: [
                        Expanded(
                          child: Text(
                            item.title,
                            style: TextStyle(
                              fontWeight: item.read
                                  ? FontWeight.w600
                                  : FontWeight.w800,
                              fontSize: 13.5,
                            ),
                          ),
                        ),
                        if (!item.read)
                          Container(
                            width: 7,
                            height: 7,
                            decoration: const BoxDecoration(
                              color: Color(0xFF1D6FB8),
                              shape: BoxShape.circle,
                            ),
                          ),
                      ],
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 3),
                        Text(
                          item.message,
                          style: const TextStyle(fontSize: 12.5),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          item.timeAgo.isNotEmpty
                              ? item.timeAgo
                              : AppTime.timeAgo(item.createdAt),
                          style: TextStyle(
                            fontSize: 11,
                            color: AppTheme.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
