import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/router/app_router.dart';
import 'core/theme/app_theme.dart';
import 'features/auth/presentation/auth_controller.dart';
import 'features/notifications/presentation/unread_controller.dart';
import 'features/offline/domain/sync_controller.dart';
import 'features/offline/presentation/offline_status_bar.dart';

class GsoReserveApp extends ConsumerStatefulWidget {
  const GsoReserveApp({super.key});

  @override
  ConsumerState<GsoReserveApp> createState() => _GsoReserveAppState();
}

class _GsoReserveAppState extends ConsumerState<GsoReserveApp>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    final user = ref.read(authControllerProvider).valueOrNull;
    if (user == null) return;
    ref.read(authControllerProvider.notifier).refreshUser();
    ref.read(unreadCountProvider.notifier).refresh();
    ref.read(syncControllerProvider.notifier).syncNow();
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(routerProvider);
    return MaterialApp.router(
      title: 'GSO Reserve',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      routerConfig: router,
      builder: (context, child) => Column(
        children: [
          const OfflineStatusBar(),
          Expanded(
            // The status bar above owns the top inset.
            child: MediaQuery.removePadding(
              context: context,
              removeTop: true,
              child: child ?? const SizedBox.shrink(),
            ),
          ),
        ],
      ),
    );
  }
}
