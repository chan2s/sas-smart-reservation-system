import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/widgets/ui.dart';
import '../../../shared/providers.dart';

class FacilityFormPage extends ConsumerStatefulWidget {
  const FacilityFormPage({super.key, this.id});

  final int? id;

  @override
  ConsumerState<FacilityFormPage> createState() => _FacilityFormPageState();
}

class _FacilityFormPageState extends ConsumerState<FacilityFormPage> {
  final _name = TextEditingController();
  final _description = TextEditingController();
  final _capacity = TextEditingController(text: '0');
  final _location = TextEditingController();
  final _builtIns = TextEditingController();
  String _type = 'MULTI_PURPOSE';
  String _status = 'OPERATIONAL';
  bool _active = true;
  File? _image;
  bool _loading = false;
  bool _saving = false;

  static const _types = <String, String>{
    'GYMNASIUM': 'Gymnasium',
    'CAFETERIA': 'Cafeteria',
    'AVR': 'Audio-visual room',
    'MULTI_PURPOSE': 'Multi-purpose hall',
    'OUTDOOR': 'Outdoor space',
    'OTHER': 'Other',
  };

  @override
  void initState() {
    super.initState();
    if (widget.id != null) _load();
  }

  @override
  void dispose() {
    for (final controller in [
      _name,
      _description,
      _capacity,
      _location,
      _builtIns,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final facility = await ref
          .read(catalogRepositoryProvider)
          .facility(widget.id!);
      if (!mounted) return;
      setState(() {
        _name.text = facility.name;
        _description.text = facility.description;
        _capacity.text = '${facility.capacity}';
        _location.text = facility.location;
        _builtIns.text = facility.builtIns.join(', ');
        _type = facility.facilityType;
        _status = facility.status;
        _active = facility.isActive;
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
      maxWidth: 2200,
    );
    if (image != null) setState(() => _image = File(image.path));
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) {
      showInfoSnack(context, 'Enter the facility name.', error: true);
      return;
    }
    if (_location.text.trim().isEmpty) {
      showInfoSnack(context, 'Enter the location.', error: true);
      return;
    }
    setState(() => _saving = true);
    try {
      final payload = <String, dynamic>{
        'name': _name.text.trim(),
        'facility_type': _type,
        'description': _description.text.trim(),
        'capacity': int.tryParse(_capacity.text.trim()) ?? 0,
        'location': _location.text.trim(),
        'status': _status,
        'is_active': _active,
        'built_ins': _builtIns.text
            .split(',')
            .map((token) => token.trim())
            .where((token) => token.isNotEmpty)
            .toList(),
      };
      final saved = await ref
          .read(catalogRepositoryProvider)
          .saveFacility(payload, id: widget.id, image: _image);
      ref.invalidate(facilitiesProvider);
      ref.invalidate(facilityProvider(saved.id));
      if (!mounted) return;
      showInfoSnack(
        context,
        widget.id == null ? 'Facility created.' : 'Facility updated.',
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
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.id == null ? 'New facility' : 'Edit facility'),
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
                      title: 'Facility details',
                      child: Column(
                        children: [
                          TextField(
                            controller: _name,
                            decoration: const InputDecoration(
                              labelText: 'Name',
                            ),
                          ),
                          const SizedBox(height: 12),
                          DropdownButtonFormField<String>(
                            initialValue: _type,
                            decoration: const InputDecoration(
                              labelText: 'Type',
                            ),
                            items: _types.entries
                                .map(
                                  (entry) => DropdownMenuItem(
                                    value: entry.key,
                                    child: Text(entry.value),
                                  ),
                                )
                                .toList(),
                            onChanged: (value) =>
                                setState(() => _type = value ?? _type),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _location,
                            decoration: const InputDecoration(
                              labelText: 'Location',
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _capacity,
                            keyboardType: TextInputType.number,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                            ],
                            decoration: const InputDecoration(
                              labelText: 'Capacity',
                            ),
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
                          TextField(
                            controller: _builtIns,
                            decoration: const InputDecoration(
                              labelText: 'Built-in amenities',
                              helperText:
                                  'Comma-separated tokens, e.g. tables, chairs, projector',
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
                          DropdownButtonFormField<String>(
                            initialValue: _status,
                            decoration: const InputDecoration(
                              labelText: 'Operational status',
                            ),
                            items: const [
                              DropdownMenuItem(
                                value: 'OPERATIONAL',
                                child: Text('Operational'),
                              ),
                              DropdownMenuItem(
                                value: 'MAINTENANCE',
                                child: Text('Under maintenance'),
                              ),
                            ],
                            onChanged: (value) =>
                                setState(() => _status = value ?? _status),
                          ),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            value: _active,
                            title: const Text('Active / published'),
                            onChanged: (value) =>
                                setState(() => _active = value),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: _pickImage,
                      icon: const Icon(Icons.image_outlined),
                      label: Text(
                        _image == null
                            ? 'Attach primary image'
                            : 'Image selected',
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
                          : const Text('Save facility'),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}
