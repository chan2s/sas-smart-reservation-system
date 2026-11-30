import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/time/app_time.dart';
import '../../../core/widgets/ui.dart';
import '../../../shared/providers.dart';
import '../data/public_repository.dart';

class PublicTrackDetailPage extends ConsumerStatefulWidget {
  const PublicTrackDetailPage({super.key, required this.reference});

  final String reference;

  @override
  ConsumerState<PublicTrackDetailPage> createState() =>
      _PublicTrackDetailPageState();
}

class _PublicTrackDetailPageState extends ConsumerState<PublicTrackDetailPage> {
  PublicTracking? _tracking;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final tracking = await ref
          .read(publicRepositoryProvider)
          .track(widget.reference);
      if (!mounted) return;
      setState(() {
        _tracking = tracking;
        _loading = false;
        _error = null;
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  Future<void> _uploadLetter() async {
    final picked = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      imageQuality: 88,
      maxWidth: 2400,
    );
    if (picked == null) return;
    final file = File(picked.path);
    if (await file.length() > 5 * 1024 * 1024) {
      if (mounted) {
        showInfoSnack(
          context,
          'The image must be 5 MB or smaller.',
          error: true,
        );
      }
      return;
    }
    setState(() => _busy = true);
    try {
      await ref
          .read(publicRepositoryProvider)
          .uploadApprovalLetter(widget.reference, file);
      if (!mounted) return;
      showInfoSnack(context, 'Approval letter attached.');
      await _load();
    } on ApiException catch (error) {
      if (mounted) showInfoSnack(context, error.message, error: true);
    } catch (error) {
      if (mounted) showErrorSnack(context, error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tracking = _tracking;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Reservation status'),
        actions: [
          IconButton(
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: _loading && tracking == null
            ? const LoadingView()
            : _error != null && tracking == null
            ? ErrorView(message: _error!, onRetry: _load)
            : tracking == null
            ? const EmptyState(title: 'Reservation not found')
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    if (_busy) const LinearProgressIndicator(),
                    Container(
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [AppTheme.brandDark, AppTheme.brand],
                        ),
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  tracking.reference,
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                              StatusChip(
                                status: tracking.status,
                                label: tracking.statusLabel,
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            tracking.eventName,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 21,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '${tracking.organization}\n'
                            '${tracking.facility} • '
                            '${AppTime.dateLong(tracking.date)}\n'
                            '${AppTime.time12(tracking.startTime)} – '
                            '${AppTime.time12(tracking.endTime)}',
                            style: const TextStyle(
                              color: Colors.white70,
                              height: 1.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    SectionCard(
                      title: 'Status',
                      child: Column(
                        children: [
                          InfoRow(
                            label: 'Reservation',
                            value: tracking.statusLabel,
                            emphasis: true,
                          ),
                          InfoRow(
                            label: 'Approval letter',
                            value: tracking.approvalDocumentStatusLabel,
                          ),
                          InfoRow(
                            label: 'Submitted',
                            value: AppTime.dateTime(tracking.createdAt),
                          ),
                        ],
                      ),
                    ),
                    if (tracking.rescheduleStatus != null) ...[
                      const SizedBox(height: 12),
                      SectionCard(
                        title: 'Reschedule request',
                        trailing: StatusChip(
                          status: tracking.rescheduleStatus!,
                        ),
                        child: Column(
                          children: [
                            InfoRow(
                              label: 'Reason',
                              value: tracking.rescheduleReason,
                            ),
                            if (tracking.rescheduleMessage.isNotEmpty)
                              InfoRow(
                                label: 'GSO message',
                                value: tracking.rescheduleMessage,
                              ),
                          ],
                        ),
                      ),
                    ],
                    if (tracking.canEdit ||
                        tracking.canRequestReschedule ||
                        tracking.approvalDocumentStatus == 'AWAITING') ...[
                      const SizedBox(height: 12),
                      SectionCard(
                        title: 'Available actions',
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (tracking.canEdit)
                              OutlinedButton.icon(
                                onPressed: _busy
                                    ? null
                                    : () async {
                                        final changed = await context.push<bool>(
                                          '/track/${Uri.encodeComponent(widget.reference)}/edit',
                                        );
                                        if (changed == true) _load();
                                      },
                                icon: const Icon(Icons.edit_outlined),
                                label: const Text('Edit pending details'),
                              ),
                            if (tracking.canEdit) const SizedBox(height: 8),
                            if (tracking.canRequestReschedule)
                              OutlinedButton.icon(
                                onPressed: _busy
                                    ? null
                                    : () async {
                                        final changed = await context.push<bool>(
                                          '/track/${Uri.encodeComponent(widget.reference)}/reschedule',
                                        );
                                        if (changed == true) _load();
                                      },
                                icon: const Icon(Icons.event_repeat),
                                label: const Text('Request a new schedule'),
                              ),
                            if (tracking.approvalDocumentStatus == 'AWAITING' &&
                                tracking.status == 'PENDING') ...[
                              const SizedBox(height: 8),
                              OutlinedButton.icon(
                                onPressed: _busy ? null : _uploadLetter,
                                icon: const Icon(Icons.upload_file),
                                label: const Text(
                                  'Attach approval letter (optional)',
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    TextButton.icon(
                      onPressed: () => context.go('/'),
                      icon: const Icon(Icons.home_outlined),
                      label: const Text('Back to home'),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}
