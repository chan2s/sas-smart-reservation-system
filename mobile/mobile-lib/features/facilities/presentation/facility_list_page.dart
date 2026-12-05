import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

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
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 90),
              itemCount: list.length,
              separatorBuilder: (_, __) => const SizedBox(height: 10),
              itemBuilder: (context, index) {
                final facility = list[index];
                return Card(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () => context.push('/facilities/${facility.id}'),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: SizedBox(
                              width: 58,
                              height: 58,
                              child: facility.primaryImageUrl == null
                                  ? Container(
                                      color: Colors.grey.shade100,
                                      child: const Icon(
                                        Icons.apartment,
                                        color: Colors.grey,
                                      ),
                                    )
                                  : Image.network(
                                      facility.primaryImageUrl!,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) => Container(
                                        color: Colors.grey.shade100,
                                        child: const Icon(
                                          Icons.apartment,
                                          color: Colors.grey,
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
                                    fontSize: 12,
                                    color: Colors.grey.shade600,
                                  ),
                                ),
                                Text(
                                  'Capacity ${facility.capacity} • ${facility.hoursSummary}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: Colors.grey.shade600,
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
