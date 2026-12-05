import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/time/app_time.dart';
import '../../../core/widgets/ui.dart';
import '../../../shared/models/equipment.dart';
import '../../../shared/providers.dart';
import '../../auth/presentation/auth_controller.dart';

class EquipmentDetailPage extends ConsumerStatefulWidget {
  const EquipmentDetailPage({super.key, required this.id});

  final int id;

  @override
  ConsumerState<EquipmentDetailPage> createState() =>
      _EquipmentDetailPageState();
}

class _EquipmentDetailPageState extends ConsumerState<EquipmentDetailPage> {
  List<MaintenanceRecord>? _maintenance;
  bool _loadingMaintenance = false;

  @override
  void initState() {
    super.initState();
    _loadMaintenance();
  }

  Future<void> _loadMaintenance() async {
    setState(() => _loadingMaintenance = true);
    try {
      final records = await ref
          .read(catalogRepositoryProvider)
          .maintenanceFor(widget.id);
      if (mounted) setState(() => _maintenance = records);
    } catch (_) {
      if (mounted) setState(() => _maintenance = const []);
    } finally {
      if (mounted) setState(() => _loadingMaintenance = false);
    }
  }

  Future<void> _reportIssue() async {
    var issueType = 'DAMAGE';
    final quantity = TextEditingController(text: '1');
    final description = TextEditingController();
    File? photo;
    final submitted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('Report an issue'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  initialValue: issueType,
                  decoration: const InputDecoration(labelText: 'Issue type'),
                  items: const [
                    DropdownMenuItem(value: 'DAMAGE', child: Text('Damage')),
                    DropdownMenuItem(value: 'MISSING', child: Text('Missing')),
                    DropdownMenuItem(
                      value: 'MALFUNCTION',
                      child: Text('Malfunction'),
                    ),
                    DropdownMenuItem(
                      value: 'MAINTENANCE',
                      child: Text('Needs maintenance'),
                    ),
                  ],
                  onChanged: (value) =>
                      setDialogState(() => issueType = value ?? issueType),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: quantity,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(labelText: 'Quantity'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: description,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Describe the issue',
                  ),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () async {
                    final image = await ImagePicker().pickImage(
                      source: ImageSource.gallery,
                      imageQuality: 80,
                      maxWidth: 2000,
                    );
                    if (image != null) {
                      setDialogState(() => photo = File(image.path));
                    }
                  },
                  icon: const Icon(Icons.photo_camera_outlined),
                  label: Text(
                    photo == null
                        ? 'Attach photo (optional)'
                        : 'Photo attached',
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
              onPressed: () {
                if (description.text.trim().isEmpty) return;
                Navigator.pop(dialogContext, true);
              },
              child: const Text('Submit report'),
            ),
          ],
        ),
      ),
    );
    if (submitted == true) {
      try {
        await ref
            .read(catalogRepositoryProvider)
            .reportIssue(
              widget.id,
              issueType: issueType,
              description: description.text.trim(),
              quantity: int.tryParse(quantity.text) ?? 1,
              photo: photo,
            );
        if (mounted) {
          showInfoSnack(context, 'Issue reported to GSU.');
          ref.invalidate(equipmentProvider(widget.id));
          await _loadMaintenance();
        }
      } catch (error) {
        if (mounted) showErrorSnack(context, error);
      }
    }
    quantity.dispose();
    description.dispose();
  }

  Future<void> _setMaintenance() async {
    final quantity = TextEditingController(text: '1');
    final reason = TextEditingController();
    final submitted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Place under maintenance'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: quantity,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(labelText: 'Quantity'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: reason,
              maxLines: 2,
              decoration: const InputDecoration(labelText: 'Reason'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Confirm'),
          ),
        ],
      ),
    );
    if (submitted == true) {
      try {
        await ref
            .read(catalogRepositoryProvider)
            .setMaintenance(
              widget.id,
              quantity: int.tryParse(quantity.text) ?? 1,
              reason: reason.text.trim(),
            );
        ref.invalidate(equipmentProvider(widget.id));
        if (mounted) showInfoSnack(context, 'Maintenance recorded.');
        await _loadMaintenance();
      } catch (error) {
        if (mounted) showErrorSnack(context, error);
      }
    }
    quantity.dispose();
    reason.dispose();
  }

  Future<void> _resolve(MaintenanceRecord record) async {
    try {
      await ref.read(catalogRepositoryProvider).resolveMaintenance(record.id);
      ref.invalidate(equipmentProvider(widget.id));
      if (mounted) showInfoSnack(context, 'Maintenance record resolved.');
      await _loadMaintenance();
    } catch (error) {
      if (mounted) showErrorSnack(context, error);
    }
  }

  Future<void> _delete(Equipment item) async {
    final confirmed = await confirmAction(
      context,
      title: 'Remove equipment?',
      message:
          'Equipment with reservation history is archived instead of deleted.',
      confirmLabel: 'Remove',
      destructive: true,
    );
    if (!confirmed) return;
    try {
      await ref.read(catalogRepositoryProvider).deleteEquipment(item.id);
      ref.invalidate(equipmentListProvider);
      if (mounted) {
        showInfoSnack(context, 'Equipment removed.');
        context.pop();
      }
    } catch (error) {
      if (mounted) showErrorSnack(context, error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).valueOrNull;
    final isStaff = user?.isStaff ?? false;
    final equipmentAsync = ref.watch(equipmentProvider(widget.id));
    return Scaffold(
      appBar: AppBar(
        title: const Text('Equipment'),
        actions: [
          IconButton(
            onPressed: () {
              ref.invalidate(equipmentProvider(widget.id));
              _loadMaintenance();
            },
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: AsyncView(
          value: equipmentAsync,
          onRefresh: () async {
            ref.invalidate(equipmentProvider(widget.id));
            await ref.read(equipmentProvider(widget.id).future);
          },
          builder: (item) => ListView(
            padding: const EdgeInsets.all(14),
            children: [
              SectionCard(
                title: item.name,
                trailing: StatusChip(
                  status: item.status,
                  label: item.statusLabel,
                ),
                child: Column(
                  children: [
                    InfoRow(label: 'Category', value: item.category.name),
                    InfoRow(
                      label: 'Inventory',
                      value: '${item.totalQuantity} ${item.unit}',
                    ),
                    InfoRow(
                      label: 'Available',
                      value: '${item.availability.available}',
                    ),
                    InfoRow(label: 'Condition', value: item.conditionLabel),
                    InfoRow(label: 'Storage', value: item.storageLocation),
                    InfoRow(label: 'Asset code', value: item.assetCode),
                    InfoRow(
                      label: 'Pricing',
                      value: '${money(item.unitPrice)} / ${item.unit}',
                    ),
                    if (item.description.isNotEmpty)
                      InfoRow(label: 'Description', value: item.description),
                    if (item.notes.isNotEmpty)
                      InfoRow(label: 'Notes', value: item.notes),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              SectionCard(
                title: 'Maintenance',
                trailing: _loadingMaintenance
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : null,
                child: _maintenance == null || _maintenance!.isEmpty
                    ? const Text(
                        'No maintenance records.',
                        style: TextStyle(fontSize: 12.5, color: Colors.grey),
                      )
                    : Column(
                        children: [
                          for (final record in _maintenance!)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '${record.issueTypeLabel} • ${record.quantity} ${item.unit}',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w700,
                                            fontSize: 13,
                                          ),
                                        ),
                                        Text(
                                          record.description,
                                          style: const TextStyle(fontSize: 12),
                                        ),
                                        Text(
                                          '${record.reportedByName} • ${record.statusLabel}',
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: Colors.grey.shade600,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (isStaff && record.status == 'OPEN')
                                    TextButton(
                                      onPressed: () => _resolve(record),
                                      child: const Text('Resolve'),
                                    ),
                                ],
                              ),
                            ),
                        ],
                      ),
              ),
              const SizedBox(height: 12),
              SectionCard(
                title: 'Actions',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _reportIssue,
                      icon: const Icon(Icons.report_problem_outlined),
                      label: const Text('Report an issue'),
                    ),
                    if (isStaff) ...[
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: () => context
                            .push('/equipment/${item.id}/edit')
                            .then(
                              (_) => ref.invalidate(equipmentProvider(item.id)),
                            ),
                        icon: const Icon(Icons.edit_outlined),
                        label: const Text('Edit equipment'),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: _setMaintenance,
                        icon: const Icon(Icons.build_outlined),
                        label: const Text('Place under maintenance'),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: () => _delete(item),
                        icon: const Icon(Icons.archive_outlined),
                        label: Text(
                          item.hasHistory
                              ? 'Archive equipment'
                              : 'Delete equipment',
                        ),
                      ),
                    ],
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
