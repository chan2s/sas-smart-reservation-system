import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/widgets/ui.dart';
import '../../../shared/models/equipment.dart';
import '../../../shared/providers.dart';
import '../../auth/presentation/auth_controller.dart';

class EquipmentListPage extends ConsumerStatefulWidget {
  const EquipmentListPage({super.key});

  @override
  ConsumerState<EquipmentListPage> createState() => _EquipmentListPageState();
}

class _EquipmentListPageState extends ConsumerState<EquipmentListPage> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).valueOrNull;
    final equipment = ref.watch(equipmentListProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Equipment'),
        actions: [
          IconButton(
            onPressed: () => ref.invalidate(equipmentListProvider),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      floatingActionButton: (user?.isStaff ?? false)
          ? FloatingActionButton.extended(
              onPressed: () => context.push('/equipment/new'),
              icon: const Icon(Icons.add),
              label: const Text('Equipment'),
            )
          : null,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
              child: TextField(
                controller: _search,
                decoration: const InputDecoration(
                  hintText: 'Search equipment…',
                  prefixIcon: Icon(Icons.search),
                ),
                onChanged: (_) => setState(() {}),
              ),
            ),
            Expanded(
              child: equipment.when(
                loading: () => const LoadingView(),
                error: (error, _) => ErrorView(
                  message: '$error',
                  onRetry: () => ref.invalidate(equipmentListProvider),
                ),
                data: (list) {
                  final term = _search.text.trim().toLowerCase();
                  final filtered = term.isEmpty
                      ? list
                      : list
                            .where(
                              (item) =>
                                  item.name.toLowerCase().contains(term) ||
                                  item.category.name.toLowerCase().contains(
                                    term,
                                  ) ||
                                  item.assetCode.toLowerCase().contains(term),
                            )
                            .toList();
                  if (filtered.isEmpty) {
                    return const EmptyState(
                      icon: Icons.inventory_2_outlined,
                      title: 'No equipment found',
                    );
                  }
                  return RefreshIndicator(
                    onRefresh: () async {
                      ref.invalidate(equipmentListProvider);
                      await ref.read(equipmentListProvider.future);
                    },
                    child: ListView.separated(
                      padding: const EdgeInsets.fromLTRB(12, 6, 12, 90),
                      itemCount: filtered.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (context, index) =>
                          _EquipmentCard(item: filtered[index]),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EquipmentCard extends StatelessWidget {
  const _EquipmentCard({required this.item});

  final Equipment item;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => context.push('/equipment/${item.id}'),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 50,
                  height: 50,
                  child: item.image == null
                      ? Container(
                          color: Colors.grey.shade100,
                          child: const Icon(
                            Icons.inventory_2,
                            color: Colors.grey,
                          ),
                        )
                      : Image.network(
                          item.image!,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => Container(
                            color: Colors.grey.shade100,
                            child: const Icon(
                              Icons.inventory_2,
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
                    Text(
                      item.name,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 14.5,
                      ),
                    ),
                    Text(
                      '${item.category.name} • ${item.totalQuantity} ${item.unit}',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Colors.grey.shade600,
                      ),
                    ),
                    Text(
                      '${item.availability.available} available'
                      '${item.openMaintenance > 0 ? ' • ${item.openMaintenance} under maintenance' : ''}',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: item.availability.available > 0
                            ? Colors.grey.shade600
                            : Colors.red,
                      ),
                    ),
                  ],
                ),
              ),
              StatusChip(status: item.status, label: item.statusLabel),
            ],
          ),
        ),
      ),
    );
  }
}
