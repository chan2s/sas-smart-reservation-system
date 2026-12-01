import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/widgets/ui.dart';
import '../../../shared/models/organization.dart';
import '../../../shared/providers.dart';
import '../../auth/presentation/auth_controller.dart';

final _organizationProvider = StreamProvider.autoDispose
    .family<Organization, int>((ref, id) {
      final user = ref.watch(authControllerProvider).valueOrNull;
      if (user == null) return const Stream<Organization>.empty();
      return ref
          .watch(catalogRepositoryProvider)
          .watchOrganization(user.id, id);
    });

class OrganizationDetailPage extends ConsumerStatefulWidget {
  const OrganizationDetailPage({super.key, required this.id});

  final int id;

  @override
  ConsumerState<OrganizationDetailPage> createState() =>
      _OrganizationDetailPageState();
}

class _OrganizationDetailPageState
    extends ConsumerState<OrganizationDetailPage> {
  bool _busy = false;

  Future<void> _verify(String action) async {
    final labels = {
      'approve': 'approve',
      'reject': 'reject',
      'suspend': 'suspend',
      'reactivate': 'reactivate',
    };
    final notes = await promptText(
      context,
      title: '${labels[action]!.toUpperCase()} organization',
      hint: 'Notes (optional)',
      confirmLabel: 'Confirm',
      required: false,
      maxLines: 2,
    );
    if (notes == null || !mounted) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(catalogRepositoryProvider)
          .verifyOrganization(widget.id, action, notes: notes);
      ref.invalidate(_organizationProvider(widget.id));
      if (mounted) showInfoSnack(context, 'Organization updated.');
    } catch (error) {
      if (mounted) showErrorSnack(context, error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final organization = ref.watch(_organizationProvider(widget.id));
    return Scaffold(
      appBar: AppBar(
        title: const Text('Organization'),
        actions: [
          IconButton(
            onPressed: () => ref.invalidate(_organizationProvider(widget.id)),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: AsyncView(
          value: organization,
          onRefresh: () async {
            ref.invalidate(_organizationProvider(widget.id));
            await ref.read(_organizationProvider(widget.id).future);
          },
          builder: (org) => ListView(
            padding: const EdgeInsets.all(14),
            children: [
              if (_busy) const LinearProgressIndicator(),
              SectionCard(
                title: org.displayName,
                trailing: StatusChip(
                  status: org.verificationStatus,
                  label: org.verificationStatusLabel,
                ),
                child: Column(
                  children: [
                    InfoRow(label: 'Code', value: org.code),
                    InfoRow(
                      label: 'Type',
                      value: org.isInternal
                          ? 'Internal campus organization'
                          : org.organizationTypeLabel,
                    ),
                    InfoRow(
                      label: 'Active',
                      value: org.isActive ? 'Yes' : 'No',
                    ),
                    InfoRow(label: 'Members', value: '${org.memberCount}'),
                    InfoRow(
                      label: 'Reservations',
                      value: '${org.totalReservations}',
                    ),
                    if (org.contactPerson.isNotEmpty)
                      InfoRow(label: 'Contact', value: org.contactPerson),
                    if (org.contactEmail.isNotEmpty)
                      InfoRow(label: 'Email', value: org.contactEmail),
                    if (org.contactNumber.isNotEmpty)
                      InfoRow(label: 'Phone', value: org.contactNumber),
                    if (org.address.isNotEmpty)
                      InfoRow(label: 'Address', value: org.address),
                    if (org.purpose.isNotEmpty)
                      InfoRow(label: 'Purpose', value: org.purpose),
                    if (org.reviewNotes.isNotEmpty)
                      InfoRow(label: 'Review notes', value: org.reviewNotes),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              SectionCard(
                title: org.isInternal ? 'Activation' : 'Verification',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (org.isInternal) ...[
                      OutlinedButton.icon(
                        onPressed: _busy ? null : () => _verify('reactivate'),
                        icon: const Icon(Icons.play_circle_outline),
                        label: const Text('Activate organization'),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : () => _verify('suspend'),
                        icon: const Icon(Icons.pause_circle_outline),
                        label: const Text('Deactivate organization'),
                      ),
                    ] else ...[
                      OutlinedButton.icon(
                        onPressed: _busy ? null : () => _verify('approve'),
                        icon: const Icon(Icons.verified_outlined),
                        label: const Text('Approve'),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : () => _verify('reject'),
                        icon: const Icon(Icons.cancel_outlined),
                        label: const Text('Reject'),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : () => _verify('suspend'),
                        icon: const Icon(Icons.pause_circle_outline),
                        label: const Text('Suspend'),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : () => _verify('reactivate'),
                        icon: const Icon(Icons.play_circle_outline),
                        label: const Text('Reactivate'),
                      ),
                    ],
                    const SizedBox(height: 8),
                    const Text(
                      'Verification decisions are recorded in the audit log. '
                      'Suspended or rejected organizations cannot create new '
                      'reservations.',
                      style: TextStyle(fontSize: 11.5, color: Colors.grey),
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
