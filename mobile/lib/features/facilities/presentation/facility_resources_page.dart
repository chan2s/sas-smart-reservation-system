import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/widgets/ui.dart';
import '../../../shared/models/equipment.dart';
import '../../../shared/models/facility.dart';
import '../../../shared/providers.dart';

class FacilityResourcesPage extends ConsumerStatefulWidget {
  const FacilityResourcesPage({super.key, required this.facilityId});

  final int facilityId;

  @override
  ConsumerState<FacilityResourcesPage> createState() =>
      _FacilityResourcesPageState();
}

class _FacilityResourcesPageState extends ConsumerState<FacilityResourcesPage> {
  List<FacilityResource> _resources = const [];
  List<Equipment> _equipment = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final repo = ref.read(catalogRepositoryProvider);
      final results = await Future.wait([
        repo.resourceAssignments(facilityId: widget.facilityId),
        repo.equipment(),
      ]);
      if (!mounted) return;
      setState(() {
        _resources = results[0] as List<FacilityResource>;
        _equipment = results[1] as List<Equipment>;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  Future<void> _edit(FacilityResource resource) async {
    final quantity = TextEditingController(text: '${resource.quantity}');
    final fee = TextEditingController(text: resource.additionalFee);
    final operatorFee = TextEditingController(text: resource.operatorFee);
    var status = resource.status;
    var active = resource.isActive;
    var operatorAvailable = resource.operatorAvailable;
    var operatorRequired = resource.operatorRequired;
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(resource.name),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: quantity,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(
                    labelText: 'Units assigned (0 inherits inventory)',
                  ),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: status,
                  decoration: const InputDecoration(labelText: 'Status'),
                  items: const [
                    DropdownMenuItem(
                      value: 'AVAILABLE',
                      child: Text('Available'),
                    ),
                    DropdownMenuItem(
                      value: 'UNAVAILABLE',
                      child: Text('Unavailable'),
                    ),
                    DropdownMenuItem(
                      value: 'MAINTENANCE',
                      child: Text('Maintenance'),
                    ),
                    DropdownMenuItem(value: 'DAMAGED', child: Text('Damaged')),
                  ],
                  onChanged: (value) =>
                      setDialogState(() => status = value ?? status),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: fee,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Additional facility fee',
                    prefixText: '₱ ',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: operatorFee,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Operator fee',
                    prefixText: '₱ ',
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: operatorAvailable,
                  title: const Text('Operator service offered'),
                  onChanged: (value) => setDialogState(() {
                    operatorAvailable = value;
                    if (!value) operatorRequired = false;
                  }),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: operatorRequired,
                  title: const Text('Operator service required'),
                  onChanged: operatorAvailable
                      ? (value) =>
                            setDialogState(() => operatorRequired = value)
                      : null,
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: active,
                  title: const Text('Selectable in the reservation form'),
                  onChanged: (value) => setDialogState(() => active = value),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (saved == true) {
      try {
        await ref
            .read(catalogRepositoryProvider)
            .updateResourceAssignment(resource.id, {
              'quantity': int.tryParse(quantity.text) ?? 0,
              'status': status,
              'additional_fee': fee.text.trim().isEmpty
                  ? '0.00'
                  : fee.text.trim(),
              'operator_fee': operatorFee.text.trim().isEmpty
                  ? '0.00'
                  : operatorFee.text.trim(),
              'operator_available': operatorAvailable,
              'operator_required': operatorRequired,
              'is_active': active,
            });
        if (mounted) showInfoSnack(context, 'Resource assignment updated.');
        await _load();
      } catch (error) {
        if (mounted) showErrorSnack(context, error);
      }
    }
    quantity.dispose();
    fee.dispose();
    operatorFee.dispose();
  }

  Future<void> _add() async {
    final available = _equipment
        .where((item) => !_resources.any((res) => res.equipmentId == item.id))
        .toList();
    if (available.isEmpty) {
      showInfoSnack(
        context,
        'All equipment items are already assigned to this facility.',
      );
      return;
    }
    int? equipmentId = available.first.id;
    final quantity = TextEditingController(text: '0');
    final fee = TextEditingController(text: '0.00');
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('Assign equipment'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<int>(
                  initialValue: equipmentId,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Equipment'),
                  items: available
                      .map(
                        (item) => DropdownMenuItem(
                          value: item.id,
                          child: Text(item.name),
                        ),
                      )
                      .toList(),
                  onChanged: (value) =>
                      setDialogState(() => equipmentId = value),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: quantity,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(
                    labelText: 'Units at this facility (0 inherits)',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: fee,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Additional facility fee',
                    prefixText: '₱ ',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Assign'),
            ),
          ],
        ),
      ),
    );
    if (saved == true && equipmentId != null) {
      try {
        await ref.read(catalogRepositoryProvider).createResourceAssignment({
          'facility': widget.facilityId,
          'equipment': equipmentId,
          'quantity': int.tryParse(quantity.text) ?? 0,
          'additional_fee': fee.text.trim().isEmpty ? '0.00' : fee.text.trim(),
          'status': 'AVAILABLE',
          'is_active': true,
        });
        if (mounted) showInfoSnack(context, 'Equipment assigned to facility.');
        await _load();
      } catch (error) {
        if (mounted) showErrorSnack(context, error);
      }
    }
    quantity.dispose();
    fee.dispose();
  }

  Future<void> _delete(FacilityResource resource) async {
    final confirmed = await confirmAction(
      context,
      title: 'Remove assignment?',
      message:
          '${resource.name} will no longer be selectable for this facility.',
      confirmLabel: 'Remove',
      destructive: true,
    );
    if (!confirmed) return;
    try {
      await ref
          .read(catalogRepositoryProvider)
          .deleteResourceAssignment(resource.id);
      await _load();
    } catch (error) {
      if (mounted) showErrorSnack(context, error);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Facility resources'),
        actions: [
          IconButton(
            onPressed: _add,
            icon: const Icon(Icons.add),
            tooltip: 'Assign equipment',
          ),
        ],
      ),
      body: SafeArea(
        child: _loading
            ? const LoadingView()
            : _error != null
            ? ErrorView(message: _error!, onRetry: _load)
            : _resources.isEmpty
            ? EmptyState(
                icon: Icons.inventory_2_outlined,
                title: 'No resources assigned',
                message:
                    'Equipment assigned here becomes selectable in the '
                    'reservation form for this facility.',
                action: FilledButton.icon(
                  onPressed: _add,
                  icon: const Icon(Icons.add),
                  label: const Text('Assign equipment'),
                ),
              )
            : ListView(
                padding: const EdgeInsets.all(14),
                children: [
                  for (final resource in _resources)
                    Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    resource.name,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 14.5,
                                    ),
                                  ),
                                ),
                                StatusChip(
                                  status: resource.status,
                                  label: resource.statusLabel,
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '${resource.category.name} • '
                              '${resource.totalQuantity} total • '
                              'facility units ${resource.quantity == 0 ? 'inherit' : resource.quantity}'
                              '${resource.isActive ? '' : ' • inactive'}',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: Colors.grey.shade600,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                TextButton.icon(
                                  onPressed: () => _edit(resource),
                                  icon: const Icon(
                                    Icons.edit_outlined,
                                    size: 17,
                                  ),
                                  label: const Text('Edit'),
                                ),
                                TextButton.icon(
                                  onPressed: () => _delete(resource),
                                  icon: const Icon(
                                    Icons.delete_outline,
                                    size: 17,
                                    color: Colors.red,
                                  ),
                                  label: const Text(
                                    'Remove',
                                    style: TextStyle(color: Colors.red),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
      ),
    );
  }
}
