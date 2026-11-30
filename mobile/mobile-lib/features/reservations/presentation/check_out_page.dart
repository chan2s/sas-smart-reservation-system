import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/widgets/ui.dart';
import '../../../shared/providers.dart';

class CheckOutPage extends ConsumerStatefulWidget {
  const CheckOutPage({super.key, required this.id});

  final int id;

  @override
  ConsumerState<CheckOutPage> createState() => _CheckOutPageState();
}

class _CheckOutPageState extends ConsumerState<CheckOutPage> {
  final _formKey = GlobalKey<FormState>();
  final _missing = TextEditingController();
  final _notes = TextEditingController();
  String _condition = 'GOOD';
  bool _equipmentReturned = true;
  File? _photo;
  bool _submitting = false;

  static const _conditions = {
    'EXCELLENT': 'Excellent',
    'GOOD': 'Good',
    'FAIR': 'Fair',
    'POOR': 'Poor',
    'DAMAGED': 'Damaged',
  };

  @override
  void dispose() {
    _missing.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _pickPhoto() async {
    final image = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      imageQuality: 80,
      maxWidth: 2000,
    );
    if (image != null) setState(() => _photo = File(image.path));
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() => _submitting = true);
    try {
      await ref
          .read(reservationRepositoryProvider)
          .checkOut(
            widget.id,
            facilityCondition: _condition,
            equipmentReturned: _equipmentReturned,
            missingItems: _missing.text.trim(),
            notes: _notes.text.trim(),
            photo: _photo,
          );
      if (!mounted) return;
      showInfoSnack(context, 'Check-out recorded. Reservation completed.');
      context.pop();
    } catch (error) {
      if (mounted) showErrorSnack(context, error);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Check out')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Record the condition of the facility and equipment at the end '
                  'of the event. This completes the reservation.',
                  style: TextStyle(fontSize: 13.5),
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  initialValue: _condition,
                  decoration: const InputDecoration(
                    labelText: 'Facility condition',
                  ),
                  items: _conditions.entries
                      .map(
                        (entry) => DropdownMenuItem(
                          value: entry.key,
                          child: Text(entry.value),
                        ),
                      )
                      .toList(),
                  onChanged: (value) =>
                      setState(() => _condition = value ?? _condition),
                ),
                const SizedBox(height: 12),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _equipmentReturned,
                  title: const Text('All equipment returned'),
                  onChanged: (value) =>
                      setState(() => _equipmentReturned = value),
                ),
                TextFormField(
                  controller: _missing,
                  decoration: const InputDecoration(
                    labelText: 'Missing items (if any)',
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _notes,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Inspection notes',
                  ),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _pickPhoto,
                  icon: const Icon(Icons.camera_alt_outlined),
                  label: Text(
                    _photo == null
                        ? 'Attach inspection photo (optional)'
                        : 'Photo attached — change',
                  ),
                ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: _submitting ? null : _submit,
                  child: _submitting
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('Complete check-out'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
