import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_theme.dart';
import '../../auth/presentation/auth_controller.dart';
import '../domain/sync_controller.dart';

/// App-wide, non-blocking synchronization status.
///
/// Hidden when everything is idle and online. Tapping opens the full sync
/// screen. The bar never claims an offline draft is a confirmed booking.
class OfflineStatusBar extends ConsumerWidget {
  const OfflineStatusBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authControllerProvider).valueOrNull;
    final topInset = MediaQuery.paddingOf(context).top;
    if (user == null) return SizedBox(height: topInset);
    final sync = ref.watch(syncControllerProvider);

    final (message, icon, color) = _describe(sync);
    if (message == null) return SizedBox(height: topInset);

    final router = GoRouter.maybeOf(context);
    return Material(
      color: color.withValues(alpha: 0.12),
      child: InkWell(
        onTap: router == null ? null : () => router.push('/offline'),
        child: Padding(
          // The bar owns the status-bar inset; the router content below removes
          // it so an AppBar never applies it a second time.
          padding: EdgeInsets.only(top: topInset),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            child: Row(
              children: [
                if (sync.syncing)
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: color,
                    ),
                  )
                else
                  Icon(icon, size: 16, color: color),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    message,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: color,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (router != null)
                  Icon(Icons.chevron_right, size: 17, color: color),
              ],
            ),
          ),
        ),
      ),
    );
  }

  (String?, IconData, Color) _describe(SyncState sync) {
    if (sync.syncing) {
      return ('Synchronizing saved reservations…', Icons.sync, AppTheme.brand);
    }
    if (!sync.online) {
      return (
        'Offline — showing data saved on this device. '
            '${_pendingLabel(sync)}',
        Icons.cloud_off,
        AppTheme.warning,
      );
    }
    if (!sync.backendReachable) {
      return (
        'GSU Reserve server unreachable — saved drafts will sync later. '
            '${_pendingLabel(sync)}',
        Icons.dns_outlined,
        AppTheme.warning,
      );
    }
    if (sync.failedCount > 0) {
      return (
        '${sync.failedCount} saved reservation '
            '${sync.failedCount == 1 ? 'draft needs' : 'drafts need'} attention. '
            'Tap to review.',
        Icons.error_outline,
        AppTheme.error,
      );
    }
    if (sync.pendingCount > 0) {
      return (
        '${sync.pendingCount} reservation '
            '${sync.pendingCount == 1 ? 'draft is' : 'drafts are'} waiting to '
            'sync.',
        Icons.sync_problem_rounded,
        AppTheme.brand,
      );
    }
    return (null, Icons.cloud_done_outlined, AppTheme.brand);
  }

  String _pendingLabel(SyncState sync) {
    if (sync.pendingCount == 0) return 'No pending changes.';
    return '${sync.pendingCount} draft(s) pending.';
  }
}
