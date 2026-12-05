import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/ui.dart';
import '../../../shared/providers.dart';
import '../../auth/presentation/auth_controller.dart';

class FacilityListPage extends ConsumerWidget {
  const FacilityListPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final facilities = ref.watch(facilitiesProvider);
    final user = ref.watch(authControllerProvider).valueOrNull;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Facilities'),
        actions: [
          IconButton(
            onPressed: () => ref.invalidate(facilitiesProvider),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      floatingActionButton: (user?.isStaff ?? false)
          ? FloatingActionButton.extended(
              onPressed: () => context.push('/facilities/new'),
              icon: const Icon(Icons.add),
              label: const Text('Facility'),
            )
          : null,
      body: SafeArea(
        child: AsyncView(
          value: facilities,
          onRefresh: () async {
            ref.invalidate(facilitiesProvider);
            await ref.read(facilitiesProvider.future);
          },
          emptyCheck: (list) => list.isEmpty,
          empty: const EmptyState(
            icon: Icons.apartment_outlined,
            title: 'No facilities published',
            message: 'Facilities configured by GSU will appear here.',
          ),
          builder: (list) => RefreshIndicator(
            onRefresh: () async {
              ref.invalidate(facilitiesProvider);
              await ref.read(facilitiesProvider.future);
            },
            child: ListView.separated(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 100),
              itemCount: list.length,
              separatorBuilder: (_, __) => const SizedBox(height: 12),
              itemBuilder: (context, index) {
                final facility = list[index];
                return Card(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () => context.push('/facilities/${facility.id}'),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(14),
                            child: SizedBox(
                              width: 68,
                              height: 68,
                              child: facility.primaryImageUrl == null
                                  ? Container(
                                      color: AppTheme.secondaryBackground,
                                      child: const Icon(
                                        Icons.apartment,
                                        color: AppTheme.accent,
                                      ),
                                    )
                                  : Image.network(
                                      facility.primaryImageUrl!,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) => Container(
                                        color: AppTheme.secondaryBackground,
                                        child: const Icon(
                                          Icons.apartment,
                                          color: AppTheme.accent,
                                        ),
                                      ),
                                    ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        facility.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                                    StatusChip(
                                      status: facility.status,
                                      label: facility.statusLabel,
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  '${facility.facilityTypeLabel} • ${facility.location}',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: AppTheme.textSecondary,
                                  ),
                                ),
                                Text(
                                  'Capacity ${facility.capacity} • ${facility.hoursSummary}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: AppTheme.textMuted,
                                  ),
                                ),
                                if (!facility.isActive)
                                  const Padding(
                                    padding: EdgeInsets.only(top: 4),
                                    child: Text(
                                      'Inactive / archived',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: Colors.red,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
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
