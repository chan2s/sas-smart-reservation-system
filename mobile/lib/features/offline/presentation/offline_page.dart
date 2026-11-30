import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/time/app_time.dart';
import '../../../core/widgets/ui.dart';
import '../../../shared/providers.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../offline/domain/sync_controller.dart';

class OfflinePage extends ConsumerStatefulWidget {
  const OfflinePage({super.key});

  @override
  ConsumerState<OfflinePage> createState() => _OfflinePageState();
}

class _OfflinePageState extends ConsumerState<OfflinePage> {
  Future<List<dynamic>>? _logs;

  @override
  void initState() {
    super.initState();
    _refreshLogs();
  }

  void _refreshLogs() {
    final user = ref.read(authControllerProvider).valueOrNull;
    if (user == null) return;
    setState(() {
      _logs = ref.read(queueRepositoryProvider).logs(user.id);
    });
  }

  @override
  Widget build(BuildContext context) {
    final sync = ref.watch(syncControllerProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Offline & sync'),
        actions: [
          IconButton(
            onPressed: sync.syncing
                ? null
                : () async {
                    await ref.read(syncControllerProvider.notifier).syncNow();
                    _refreshLogs();
                  },
            icon: const Icon(Icons.sync),
            tooltip: 'Sync now',
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(14),
          children: [
            SectionCard(
              title: 'Status',
              trailing: sync.syncing
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : StatusChip(
                      status: sync.online ? 'AVAILABLE' : 'UNAVAILABLE',
                      label: sync.online ? 'Online' : 'Offline',
                    ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  InfoRow(
                    label: 'Pending writes',
                    value: '${sync.pendingCount}',
                  ),
                  InfoRow(
                    label: 'Last sync',
                    value: sync.lastSync == null
                        ? '—'
                        : AppTime.dateTime(sync.lastSync!.toIso8601String()),
                  ),
                  if (sync.message != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        sync.message!,
                        style: const TextStyle(fontSize: 12.5),
                      ),
                    ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: sync.syncing
                        ? null
                        : () async {
                            await ref
                                .read(syncControllerProvider.notifier)
                                .syncNow();
                            _refreshLogs();
                          },
                    icon: const Icon(Icons.sync),
                    label: const Text('Sync now'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            SectionCard(
              title: 'Queued reservations',
              child: sync.items.isEmpty
                  ? const Text(
                      'No queued reservations. Only authenticated reservation '
                      'creation is queued offline; approvals, edits, payments and '
                      'check-ins always require the server.',
                      style: TextStyle(fontSize: 12.5, color: Colors.grey),
                    )
                  : Column(
                      children: [
                        for (final item in sync.items)
                          Container(
                            margin: const EdgeInsets.only(bottom: 10),
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF7F9F8),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        item.payload['event_name']
                                                ?.toString() ??
                                            'Reservation',
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 13.5,
                                        ),
                                      ),
                                    ),
                                    StatusChip(status: item.status),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '${item.payload['date']} • '
                                  '${AppTime.time12(item.payload['start_time']?.toString())} – '
                                  '${AppTime.time12(item.payload['end_time']?.toString())}',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: Colors.grey.shade600,
                                  ),
                                ),
                                if (item.lastError != null)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Text(
                                      item.lastError!,
                                      style: const TextStyle(
                                        fontSize: 11.5,
                                        color: Colors.red,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                      ],
                    ),
            ),
            const SizedBox(height: 12),
            SectionCard(
              title: 'Activity log',
              child: FutureBuilder<List<dynamic>>(
                future: _logs,
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return const LinearProgressIndicator();
                  }
                  final logs = snapshot.data ?? const [];
                  if (logs.isEmpty) {
                    return const Text(
                      'No sync activity yet.',
                      style: TextStyle(fontSize: 12.5, color: Colors.grey),
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final entry in logs)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 7),
                          child: Text(
                            '${entry.createdAt is DateTime ? AppTime.dateTime((entry.createdAt as DateTime).toIso8601String()) : ''} — ${entry.message}',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: entry.level == 'error'
                                  ? Colors.red
                                  : Colors.grey.shade700,
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'Cached reads are shown with a saved-on-device banner. Availability, '
              'pricing, statuses and permissions are always re-read from the '
              'server; offline data is never treated as confirmed.',
              style: TextStyle(fontSize: 11.5, color: Colors.grey, height: 1.4),
            ),
          ],
        ),
      ),
    );
  }
}
