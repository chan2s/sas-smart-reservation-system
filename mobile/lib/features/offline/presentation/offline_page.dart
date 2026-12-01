import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/time/app_time.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/ui.dart';
import '../../../shared/providers.dart';
import '../../auth/presentation/auth_controller.dart';
import '../data/app_database.dart';
import '../data/queue_repository.dart';
import '../domain/sync_controller.dart';

class OfflinePage extends ConsumerStatefulWidget {
  const OfflinePage({super.key});

  @override
  ConsumerState<OfflinePage> createState() => _OfflinePageState();
}

class _OfflinePageState extends ConsumerState<OfflinePage> {
  Future<List<SyncLogEntry>>? _logs;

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

  Future<void> _sync() async {
    await ref.read(syncControllerProvider.notifier).syncNow();
    _refreshLogs();
  }

  Future<void> _retryFailed() async {
    await ref.read(syncControllerProvider.notifier).retryFailed();
    _refreshLogs();
  }

  Future<void> _discard(QueueItem item) async {
    final confirmed = await confirmAction(
      context,
      title: 'Discard this draft?',
      message:
          'The draft only exists on this device and has not been submitted. '
          'Discarding it cannot be undone.',
      confirmLabel: 'Discard draft',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await ref.read(syncControllerProvider.notifier).discardDraft(item.id);
    _refreshLogs();
  }

  Future<void> _edit(QueueItem item) async {
    final eventName = TextEditingController(
      text: item.payload['event_name']?.toString() ?? '',
    );
    final purpose = TextEditingController(
      text: item.payload['purpose']?.toString() ?? '',
    );
    final description = TextEditingController(
      text: item.payload['description']?.toString() ?? '',
    );
    final notes = TextEditingController(
      text: item.payload['notes']?.toString() ?? '',
    );
    final formKey = GlobalKey<FormState>();
    final result = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 16,
          bottom: MediaQuery.of(sheetContext).viewInsets.bottom + 16,
        ),
        child: Form(
          key: formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Edit local draft',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Only this device is updated. The reservation is not '
                  'submitted until it synchronizes.',
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: eventName,
                  decoration: const InputDecoration(labelText: 'Event name'),
                  validator: (value) => (value ?? '').trim().isEmpty
                      ? 'An event name is required.'
                      : null,
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: purpose,
                  decoration: const InputDecoration(labelText: 'Purpose'),
                  maxLines: 2,
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: description,
                  decoration: const InputDecoration(labelText: 'Description'),
                  maxLines: 2,
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: notes,
                  decoration: const InputDecoration(labelText: 'Notes'),
                  maxLines: 2,
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(sheetContext, false),
                        child: const Text('Cancel'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton(
                        onPressed: () {
                          if (formKey.currentState?.validate() ?? false) {
                            Navigator.pop(sheetContext, true);
                          }
                        },
                        child: const Text('Save draft'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (result == true && mounted) {
      await ref.read(syncControllerProvider.notifier).updateDraft(item.id, {
        ...item.payload,
        'event_name': eventName.text.trim(),
        'purpose': purpose.text.trim(),
        'description': description.text.trim(),
        'notes': notes.text.trim(),
      });
      _refreshLogs();
    }
    eventName.dispose();
    purpose.dispose();
    description.dispose();
    notes.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sync = ref.watch(syncControllerProvider);
    final busy = sync.syncing;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Offline & sync'),
        actions: [
          IconButton(
            onPressed: busy ? null : _sync,
            icon: const Icon(Icons.sync),
            tooltip: 'Sync now',
          ),
        ],
      ),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: () async {
            await ref.read(syncControllerProvider.notifier).refreshPending();
            _refreshLogs();
          },
          child: ListView(
            padding: const EdgeInsets.all(14),
            children: [
              SectionCard(
                title: 'Status',
                trailing: busy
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
                      label: 'Internet',
                      value: sync.online ? 'Connected' : 'No connection',
                    ),
                    InfoRow(
                      label: 'Backend server',
                      value: !sync.online
                          ? 'Unknown (offline)'
                          : sync.backendReachable
                          ? 'Reachable'
                          : 'Unreachable',
                    ),
                    InfoRow(
                      label: 'Waiting to sync',
                      value: '${sync.pendingCount}',
                    ),
                    InfoRow(
                      label: 'Needs attention',
                      value: '${sync.failedCount}',
                    ),
                    InfoRow(
                      label: 'Last successful sync',
                      value: sync.lastSync == null
                          ? '—'
                          : AppTime.dateTime(sync.lastSync!.toIso8601String()),
                    ),
                    if (sync.nextRetryAt != null)
                      InfoRow(
                        label: 'Next automatic retry',
                        value: AppTime.timeAgo(
                          sync.nextRetryAt!.toIso8601String(),
                        ),
                      ),
                    if (sync.message != null || sync.lastError != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          sync.message ?? sync.lastError!,
                          style: const TextStyle(fontSize: 12.5, height: 1.4),
                        ),
                      ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: busy ? null : _sync,
                      icon: const Icon(Icons.sync),
                      label: const Text('Sync now'),
                    ),
                    if (sync.failedCount > 0) ...[
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: busy ? null : _retryFailed,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Retry drafts that need attention'),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              SectionCard(
                title: 'Saved drafts',
                child: sync.items.isEmpty
                    ? const Text(
                        'No drafts saved on this device. Only authenticated '
                        'reservation creation can be queued offline; approvals, '
                        'edits, payments, check-ins and public submissions '
                        'always require the server.',
                        style: TextStyle(fontSize: 12.5, color: Colors.grey),
                      )
                    : Column(
                        children: [
                          for (final item in sync.items)
                            _DraftCard(
                              item: item,
                              busy: busy,
                              onEdit: () => _edit(item),
                              onDiscard: () => _discard(item),
                            ),
                        ],
                      ),
              ),
              const SizedBox(height: 12),
              SectionCard(
                title: 'Activity log',
                child: FutureBuilder<List<SyncLogEntry>>(
                  future: _logs,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState == ConnectionState.waiting) {
                      return const LinearProgressIndicator();
                    }
                    final logs = snapshot.data ?? const <SyncLogEntry>[];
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
                              '${AppTime.dateTime(entry.createdAt.toIso8601String())} — '
                              '${entry.message}',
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
                'Cached reads are shown with a saved-on-device banner. '
                'Availability, pricing, statuses and permissions are always '
                're-read from the server; offline data is never treated as '
                'confirmed.',
                style: TextStyle(
                  fontSize: 11.5,
                  color: Colors.grey,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DraftCard extends StatelessWidget {
  const _DraftCard({
    required this.item,
    required this.busy,
    required this.onEdit,
    required this.onDiscard,
  });

  final QueueItem item;
  final bool busy;
  final VoidCallback onEdit;
  final VoidCallback onDiscard;

  @override
  Widget build(BuildContext context) {
    final payload = item.payload;
    final failed = item.isFailed;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFF0EDF8),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  payload['event_name']?.toString().isNotEmpty == true
                      ? payload['event_name'].toString()
                      : 'Reservation draft',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                  ),
                ),
              ),
              _NotSubmittedChip(failed: failed),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${payload['date']} • '
            '${AppTime.time12(payload['start_time']?.toString())} – '
            '${AppTime.time12(payload['end_time']?.toString())}',
            style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
          ),
          const SizedBox(height: 2),
          Text(
            failed
                ? 'Not submitted. The server rejected this draft; review the '
                      'message below and retry or discard it.'
                : 'Saved on this device. Not submitted, not approved, and not '
                      'reserving the venue yet.',
            style: TextStyle(fontSize: 11.5, color: Colors.grey.shade700),
          ),
          if (item.lastError != null)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Text(
                item.lastError!,
                style: const TextStyle(fontSize: 11.5, color: Colors.red),
              ),
            ),
          const SizedBox(height: 6),
          Row(
            children: [
              TextButton.icon(
                onPressed: busy ? null : onEdit,
                icon: const Icon(Icons.edit_outlined, size: 18),
                label: const Text('Edit'),
              ),
              TextButton.icon(
                onPressed: busy ? null : onDiscard,
                icon: const Icon(Icons.delete_outline, size: 18),
                label: const Text('Discard'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _NotSubmittedChip extends StatelessWidget {
  const _NotSubmittedChip({required this.failed});

  final bool failed;

  @override
  Widget build(BuildContext context) {
    final color = failed ? AppTheme.error : AppTheme.warning;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        failed ? 'NEEDS ATTENTION' : 'NOT SUBMITTED',
        style: TextStyle(
          color: color,
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}
