import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/widgets/ui.dart';
import '../../../shared/providers.dart';

class EquipmentFormPage extends ConsumerStatefulWidget {
  const EquipmentFormPage({super.key, this.id});

  final int? id;

  @override
  ConsumerState<EquipmentFormPage> createState() => _EquipmentFormPageState();
}

class _EquipmentFormPageState extends ConsumerState<EquipmentFormPage> {
  final _name = TextEditingController();
  final _description = TextEditingController();
  final _quantity = TextEditingController(text: '1');
  final _unit = TextEditingController(text: 'unit');
  final _storage = TextEditingController();
  final _assetCode = TextEditingController();
  final _notes = TextEditingController();
  final _unitPrice = TextEditingController(text: '0.00');
  final _wholeDay = TextEditingController(text: '0.00');
  final _halfDay = TextEditingController(text: '0.00');
  final _hourly = TextEditingController(text: '0.00');
  final _package = TextEditingController(text: '0.00');

  int? _categoryId;
  String _condition = 'GOOD';
  String _status = 'AVAILABLE';
  String _pricingMethod = 'PER_UNIT';
  bool _active = true;
  File? _image;
  bool _loading = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    if (widget.id != null) _load();
    _loadDefaults();
  }

  @override
  void dispose() {
    for (final controller in [
      _name,
      _description,
      _quantity,
      _unit,
      _storage,
      _assetCode,
      _notes,
      _unitPrice,
      _wholeDay,
      _halfDay,
      _hourly,
      _package,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _loadDefaults() async {
    try {
      final categories = await ref
          .read(catalogRepositoryProvider)
          .equipmentCategories();
      if (!mounted || categories.isEmpty) return;
      setState(() => _categoryId ??= categories.first.id);
    } catch (_) {
      // The form still reports this when saving.
    }
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final item = await ref
          .read(catalogRepositoryProvider)
          .equipmentItem(widget.id!);
      if (!mounted) return;
      setState(() {
        _name.text = item.name;
        _description.text = item.description;
        _quantity.text = '${item.totalQuantity}';
        _unit.text = item.unit;
        _storage.text = item.storageLocation;
        _assetCode.text = item.assetCode;
        _notes.text = item.notes;
        _unitPrice.text = item.unitPrice;
        _wholeDay.text = item.wholeDayPrice;
        _package.text = item.price;
        _categoryId = item.category.id;
        _condition = item.condition;
        _status = item.status;
        _active = item.isActive;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      showErrorSnack(context, error);
    }
  }

  Future<void> _pickImage() async {
    final image = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      imageQuality: 85,
      maxWidth: 2000,
    );
    if (image != null) setState(() => _image = File(image.path));
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty || _categoryId == null) {
      showInfoSnack(context, 'Name and category are required.', error: true);
      return;
    }
    setState(() => _saving = true);
    try {
      final payload = <String, dynamic>{
        'name': _name.text.trim(),
        'category_id': _categoryId,
        'description': _description.text.trim(),
        'total_quantity': int.tryParse(_quantity.text.trim()) ?? 1,
        'unit': _unit.text.trim().isEmpty ? 'unit' : _unit.text.trim(),
        'condition': _condition,
        'status': _status,
        'storage_location': _storage.text.trim(),
        'asset_code': _assetCode.text.trim(),
        'notes': _notes.text.trim(),
        'pricing_method': _pricingMethod,
        'unit_price': _unitPrice.text.trim().isEmpty
            ? '0.00'
            : _unitPrice.text.trim(),
        'whole_day_price': _wholeDay.text.trim().isEmpty
            ? '0.00'
            : _wholeDay.text.trim(),
        'half_day_price': _halfDay.text.trim().isEmpty
            ? '0.00'
            : _halfDay.text.trim(),
        'hourly_rate': _hourly.text.trim().isEmpty
            ? '0.00'
            : _hourly.text.trim(),
        'package_price': _package.text.trim().isEmpty
            ? '0.00'
            : _package.text.trim(),
        'is_active': _active,
      };
      final saved = await ref
          .read(catalogRepositoryProvider)
          .saveEquipment(payload, id: widget.id, image: _image);
      ref.invalidate(equipmentListProvider);
      ref.invalidate(equipmentProvider(saved.id));
      if (!mounted) return;
      showInfoSnack(
        context,
        widget.id == null ? 'Equipment created.' : 'Equipment updated.',
      );
      context.pop();
    } on ApiException catch (error) {
      if (mounted) {
        final fields = error.fieldErrors;
        showInfoSnack(
          context,
          fields.isEmpty
              ? error.message
              : fields.entries.map((e) => '${e.key}: ${e.value}').join('\n'),
          error: true,
        );
      }
    } catch (error) {
      if (mounted) showErrorSnack(context, error);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final categories = ref.watch(equipmentCategoriesProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.id == null ? 'New equipment' : 'Edit equipment'),
      ),
      body: SafeArea(
        child: _loading
            ? const LoadingView()
            : SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SectionCard(
                      title: 'Item details',
                      child: Column(
                        children: [
                          TextField(
                            controller: _name,
                            decoration: const InputDecoration(
                              labelText: 'Name',
                            ),
                          ),
                          const SizedBox(height: 12),
                          categories.when(
                            loading: () => const LinearProgressIndicator(),
                            error: (error, _) => Text('$error'),
                            data: (list) => DropdownButtonFormField<int>(
                              initialValue: _categoryId,
                              decoration: const InputDecoration(
                                labelText: 'Category',
                              ),
                              items: list
                                  .map(
                                    (category) => DropdownMenuItem(
                                      value: category.id,
                                      child: Text(category.name),
                                    ),
                                  )
                                  .toList(),
                              onChanged: (value) =>
                                  setState(() => _categoryId = value),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _quantity,
                                  keyboardType: TextInputType.number,
                                  inputFormatters: [
                                    FilteringTextInputFormatter.digitsOnly,
                                  ],
                                  decoration: const InputDecoration(
                                    labelText: 'Total quantity',
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: TextField(
                                  controller: _unit,
                                  decoration: const InputDecoration(
                                    labelText: 'Unit',
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _description,
                            maxLines: 3,
                            decoration: const InputDecoration(
                              labelText: 'Description',
                            ),
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                child: DropdownButtonFormField<String>(
                                  initialValue: _condition,
                                  decoration: const InputDecoration(
                                    labelText: 'Condition',
                                  ),
                                  items: const [
                                    DropdownMenuItem(
                                      value: 'EXCELLENT',
                                      child: Text('Excellent'),
                                    ),
                                    DropdownMenuItem(
                                      value: 'GOOD',
                                      child: Text('Good'),
                                    ),
                                    DropdownMenuItem(
                                      value: 'FAIR',
                                      child: Text('Fair'),
                                    ),
                                    DropdownMenuItem(
                                      value: 'POOR',
                                      child: Text('Poor'),
                                    ),
                                    DropdownMenuItem(
                                      value: 'DAMAGED',
                                      child: Text('Damaged'),
                                    ),
                                  ],
                                  onChanged: (value) => setState(
                                    () => _condition = value ?? _condition,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: DropdownButtonFormField<String>(
                                  initialValue: _status,
                                  decoration: const InputDecoration(
                                    labelText: 'Status',
                                  ),
                                  items: const [
                                    DropdownMenuItem(
                                      value: 'AVAILABLE',
                                      child: Text('Available'),
                                    ),
                                    DropdownMenuItem(
                                      value: 'MAINTENANCE',
                                      child: Text('Maintenance'),
                                    ),
                                    DropdownMenuItem(
                                      value: 'UNAVAILABLE',
                                      child: Text('Unavailable'),
                                    ),
                                    DropdownMenuItem(
                                      value: 'RETIRED',
                                      child: Text('Retired'),
                                    ),
                                  ],
                                  onChanged: (value) => setState(
                                    () => _status = value ?? _status,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _storage,
                            decoration: const InputDecoration(
                              labelText: 'Storage location',
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _assetCode,
                            decoration: const InputDecoration(
                              labelText: 'Asset code',
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _notes,
                            maxLines: 2,
                            decoration: const InputDecoration(
                              labelText: 'Notes',
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    SectionCard(
                      title: 'Pricing',
                      child: Column(
                        children: [
                          DropdownButtonFormField<String>(
                            initialValue: _pricingMethod,
                            decoration: const InputDecoration(
                              labelText: 'Pricing method',
                            ),
                            items: const [
                              DropdownMenuItem(
                                value: 'PER_UNIT',
                                child: Text('Per unit'),
                              ),
                              DropdownMenuItem(
                                value: 'DURATION',
                                child: Text('Duration-based'),
                              ),
                              DropdownMenuItem(
                                value: 'PACKAGE',
                                child: Text('Package'),
                              ),
                            ],
                            onChanged: (value) => setState(
                              () => _pricingMethod = value ?? _pricingMethod,
                            ),
                          ),
                          const SizedBox(height: 12),
                          _moneyField(_unitPrice, 'Unit price'),
                          const SizedBox(height: 10),
                          _moneyField(_wholeDay, 'Whole-day price'),
                          const SizedBox(height: 10),
                          _moneyField(_halfDay, 'Half-day price'),
                          const SizedBox(height: 10),
                          _moneyField(_hourly, 'Hourly rate'),
                          const SizedBox(height: 10),
                          _moneyField(_package, 'Package price'),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: _active,
                      title: const Text('Active / available for reservation'),
                      onChanged: (value) => setState(() => _active = value),
                    ),
                    OutlinedButton.icon(
                      onPressed: _pickImage,
                      icon: const Icon(Icons.image_outlined),
                      label: Text(
                        _image == null ? 'Attach item image' : 'Image selected',
                      ),
                    ),
                    const SizedBox(height: 18),
                    FilledButton(
                      onPressed: _saving ? null : _save,
                      child: _saving
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Text('Save equipment'),
                    ),
                  ],
                ),
              ),
      ),
    );
  }

  Widget _moneyField(TextEditingController controller, String label) {
    return TextField(
      controller: controller,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(labelText: label, prefixText: '₱ '),
    );
  }
}
