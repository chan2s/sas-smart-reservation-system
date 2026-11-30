import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/widgets/ui.dart';
import '../../../shared/models/facility.dart';
import '../../../shared/providers.dart';
import '../../auth/presentation/auth_controller.dart';

class FacilityDetailPage extends ConsumerWidget {
  const FacilityDetailPage({super.key, required this.id});

  final int id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final facilityAsync = ref.watch(facilityProvider(id));
    final user = ref.watch(authControllerProvider).valueOrNull;
    final isStaff = user?.isStaff ?? false;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Facility'),
        actions: [
          IconButton(
            onPressed: () => ref.invalidate(facilityProvider(id)),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: AsyncView(
          value: facilityAsync,
          onRefresh: () async {
            ref.invalidate(facilityProvider(id));
            await ref.read(facilityProvider(id).future);
          },
          builder: (facility) => RefreshIndicator(
            onRefresh: () async {
              ref.invalidate(facilityProvider(id));
              await ref.read(facilityProvider(id).future);
            },
            child: ListView(
              padding: const EdgeInsets.all(14),
              children: [
                if (facility.primaryImageUrl != null)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: Image.network(
                      facility.primaryImageUrl!,
                      height: 190,
                      width: double.infinity,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                    ),
                  ),
                if (facility.primaryImageUrl != null)
                  const SizedBox(height: 12),
                SectionCard(
                  title: facility.name,
                  trailing: StatusChip(
                    status: facility.status,
                    label: facility.statusLabel,
                  ),
                  child: Column(
                    children: [
                      InfoRow(label: 'Type', value: facility.facilityTypeLabel),
                      InfoRow(label: 'Location', value: facility.location),
                      InfoRow(
                        label: 'Capacity',
                        value: '${facility.capacity} people',
                      ),
                      if (facility.seatingTypeLabel.isNotEmpty)
                        InfoRow(
                          label: 'Seating',
                          value: facility.seatingTypeLabel,
                        ),
                      InfoRow(
                        label: 'Active',
                        value: facility.isActive ? 'Yes' : 'No (archived)',
                      ),
                      if (facility.description.isNotEmpty)
                        InfoRow(
                          label: 'Description',
                          value: facility.description,
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                if (facility.operatingHours.isNotEmpty)
                  SectionCard(
                    title: 'Operating hours',
                    child: Column(
                      children: [
                        for (final hour in facility.operatingHours)
                          InfoRow(label: hour.dayLabel, value: hour.summary),
                      ],
                    ),
                  ),
                if (facility.builtIns.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  SectionCard(
                    title: 'Built-in amenities',
                    child: Wrap(
                      spacing: 7,
                      runSpacing: 7,
                      children: [
                        for (final token in facility.builtIns)
                          Chip(label: Text(token)),
                      ],
                    ),
                  ),
                ],
                if (facility.rules.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  SectionCard(
                    title: 'Facility rules',
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final rule in facility.rules)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 5),
                            child: Text('• $rule'),
                          ),
                      ],
                    ),
                  ),
                ],
                if (isStaff) ...[
                  const SizedBox(height: 14),
                  SectionCard(
                    title: 'Staff actions',
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        OutlinedButton.icon(
                          onPressed: () => context
                              .push('/facilities/$id/edit')
                              .then(
                                (_) => ref.invalidate(facilityProvider(id)),
                              ),
                          icon: const Icon(Icons.edit_outlined),
                          label: const Text('Edit facility'),
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: () =>
                              context.push('/facilities/$id/resources'),
                          icon: const Icon(Icons.inventory_2_outlined),
                          label: const Text('Manage resources'),
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: () => _delete(context, ref, facility),
                          icon: const Icon(Icons.archive_outlined),
                          label: Text(
                            facility.hasHistory
                                ? 'Archive facility'
                                : 'Delete facility',
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _delete(
    BuildContext context,
    WidgetRef ref,
    Facility facility,
  ) async {
    final confirmed = await confirmAction(
      context,
      title: 'Remove facility?',
      message:
          'A facility with reservation history is archived instead of deleted.',
      confirmLabel: 'Remove',
      destructive: true,
    );
    if (!confirmed) return;
    try {
      await ref.read(catalogRepositoryProvider).deleteFacility(facility.id);
      ref.invalidate(facilitiesProvider);
      if (context.mounted) {
        showInfoSnack(context, 'Facility removed.');
        context.pop();
      }
    } catch (error) {
      if (context.mounted) showErrorSnack(context, error);
    }
  }
}
