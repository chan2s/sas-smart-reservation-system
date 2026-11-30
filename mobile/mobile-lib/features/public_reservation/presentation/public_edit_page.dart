import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/time/app_time.dart';
import '../../../core/widgets/otp_dialog.dart';
import '../../../core/widgets/ui.dart';
import '../../../shared/models/facility.dart';
import '../../../shared/models/json.dart';
import '../../../shared/providers.dart';
import '../../reservations/domain/reservation_draft.dart';

class PublicEditPage extends ConsumerStatefulWidget {
  const PublicEditPage({super.key, required this.reference});

  final String reference;

  @override
  ConsumerState<PublicEditPage> createState() => _PublicEditPageState();
}

class _PublicEditPageState extends ConsumerState<PublicEditPage> {
  final _eventName = TextEditingController();
  final _purpose = TextEditingController();
  final _notes = TextEditingController();
  final _participants = TextEditingController();
  final _contactPerson = TextEditingController();
  final _contactPhone = TextEditingController();

  Facility? _facility;
  List<FacilityResource> _resources = const [];
  final Map<int, DraftItem> _items = {};
  DateTime? _date;
  String _start = '';
  String _end = '';
  String _eventType = '';
  bool _loading = true;
  bool _submitting = false;
  String? _error;

  static const _eventTypes = <String, String>{
    'SEMINAR': 'Seminar',
    'MEETING': 'Meeting',
    'WORKSHOP': 'Workshop',
    'TRAINING': 'Training',
    'SPORTS': 'Sports',
    'CONFERENCE': 'Conference',
    'RECOGNITION': 'Recognition',
    'ORIENTATION': 'Orientation',
    'CULTURAL': 'Cultural',
    'ACADEMIC': 'Academic',
    'OTHER': 'Other',
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final controller in [
      _eventName,
      _purpose,
      _notes,
      _participants,
      _contactPerson,
      _contactPhone,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final repo = ref.read(publicRepositoryProvider);
      final details = (await repo.editDetails(widget.reference)).values;
      final tracking = await repo.track(widget.reference);
      Facility? facility;
      try {
        final catalog = await repo.catalog();
        facility = catalog
            .where((item) => item.id == jsonInt(details['facility_id']))
            .firstOrNull;
      } catch (_) {
        facility = null;
      }
      final date = jsonString(details['date']);
      final start = jsonString(details['start_time']);
      final end = jsonString(details['end_time']);
      List<FacilityResource> resources = const [];
      if (facility != null) {
        try {
          resources = await repo.facilityResources(
            facility.id,
            date: date,
            start: start,
            end: end,
          );
        } catch (_) {
          resources = const [];
        }
      }
      final items = <int, DraftItem>{};
      for (final raw in jsonList(details['items'])) {
        final item = jsonMap(raw);
        final equipmentId = jsonInt(item['equipment_id']);
        final resource = resources
            .where((entry) => entry.equipmentId == equipmentId)
            .firstOrNull;
        items[equipmentId] = DraftItem(
          equipmentId: equipmentId,
          name: resource?.name ?? 'Equipment #$equipmentId',
          unit: resource?.unit ?? 'unit',
          quantity: jsonInt(item['quantity']),
          operator: jsonBool(item['operator_requested']),
        );
      }
      if (!mounted) return;
      setState(() {
        _facility = facility;
        _resources = resources;
        _items
          ..clear()
          ..addAll(items);
        _date = AppTime.parseDate(date);
        _start = start;
        _end = end;
        _eventType = jsonString(details['event_type']);
        _eventName.text = jsonString(details['event_name']);
        _purpose.text = jsonString(details['purpose']);
        _notes.text = jsonString(details['notes']);
        _participants.text = '${jsonInt(details['expected_participants'])}';
        _contactPerson.text = jsonString(details['contact_person']);
        _contactPhone.text = jsonString(details['contact_phone']);
        _loading = false;
        _error = null;
        if (tracking.reference.isEmpty) {
          _error = 'This reservation is no longer available for editing.';
        }
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _date ?? now,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: now.add(const Duration(days: 730)),
    );
    if (picked != null) setState(() => _date = picked);
  }

  Future<void> _pickTime({required bool start}) async {
    final parsed = AppTime.parseTime(start ? _start : _end);
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: parsed?.$1 ?? (start ? 8 : 10),
        minute: parsed?.$2 ?? 0,
      ),
    );
    if (picked == null) return;
    if (!mounted) return;
    if (start && picked.hour < 8) {
      showInfoSnack(
        context,
        'Start time cannot be earlier than 8:00 AM.',
        error: true,
      );
      return;
    }
    setState(() {
      if (start) {
        _start = AppTime.apiTime(picked.hour, picked.minute);
        final end = AppTime.parseTime(_end);
        if (end == null ||
            end.$1 * 60 + end.$2 <= picked.hour * 60 + picked.minute) {
          _end = AppTime.apiTime((picked.hour + 2).clamp(0, 23), picked.minute);
        }
      } else {
        _end = AppTime.apiTime(picked.hour, picked.minute);
      }
    });
  }

  Future<void> _submit() async {
    if (_facility == null) {
      showInfoSnack(
        context,
        'The facility is no longer available.',
        error: true,
      );
      return;
    }
    if (_date == null || _start.isEmpty || _end.isEmpty) {
      showInfoSnack(context, 'Choose the event date and time.', error: true);
      return;
    }
    final start = AppTime.parseTime(_start);
    final end = AppTime.parseTime(_end);
    if (start == null || end == null || start.$1 < 8) {
      showInfoSnack(
        context,
        'Choose a valid schedule from 8:00 AM onward.',
        error: true,
      );
      return;
    }
    if (end.$1 * 60 + end.$2 <= start.$1 * 60 + start.$2) {
      showInfoSnack(
        context,
        'End time must be after the start time.',
        error: true,
      );
      return;
    }
    if (_eventName.text.trim().isEmpty ||
        _purpose.text.trim().isEmpty ||
        _eventType.isEmpty) {
      showInfoSnack(
        context,
        'Event name, type and purpose are required.',
        error: true,
      );
      return;
    }
    final participants = int.tryParse(_participants.text.trim()) ?? 0;
    if (participants < 1) {
      showInfoSnack(
        context,
        'Expected participants must be at least 1.',
        error: true,
      );
      return;
    }
    if (_contactPerson.text.trim().isEmpty) {
      showInfoSnack(context, 'Contact person is required.', error: true);
      return;
    }

    final draft = ReservationDraft(publicFlow: true, staffFlow: false)
      ..facility = _facility
      ..date = _date
      ..startTime = _start
      ..endTime = _end
      ..eventName = _eventName.text.trim()
      ..eventType = _eventType
      ..purpose = _purpose.text.trim()
      ..notes = _notes.text.trim()
      ..expectedParticipants = participants
      ..contactPerson = _contactPerson.text.trim()
      ..contactPhone = _contactPhone.text.trim();
    draft.items.addAll(_items);

    setState(() => _submitting = true);
    try {
      final repo = ref.read(publicRepositoryProvider);
      final challenge = await repo.requestEditOTP(
        widget.reference,
        draft.toResubmitPayload(),
      );
      if (!mounted) return;
      final verified = await showOtpDialog(
        context,
        title: 'Verify changes',
        challenge: OtpChallenge(
          session: challenge.session,
          expiresAt: challenge.expiresAt,
          resendAvailableAt: challenge.resendAvailableAt,
          emailHint: challenge.emailHint,
        ),
        onResend: () async {
          final next = await repo.resendEditOTP(
            widget.reference,
            challenge.session,
          );
          return OtpChallenge(
            session: next.session,
            expiresAt: next.expiresAt,
            resendAvailableAt: next.resendAvailableAt,
            emailHint: next.emailHint,
          );
        },
        onVerify: (otp, session) async {
          await repo.verifyEditOTP(widget.reference, session, otp);
        },
      );
      if (!mounted) return;
      if (verified) {
        showInfoSnack(context, 'Reservation updated and resubmitted.');
        context.pop(true);
      }
    } on ApiException catch (error) {
      if (!mounted) return;
      final fields = error.fieldErrors;
      showInfoSnack(
        context,
        fields.isEmpty
            ? error.message
            : fields.entries.map((e) => '${e.key}: ${e.value}').join('\n'),
        error: true,
      );
    } catch (error) {
      if (mounted) showErrorSnack(context, error);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Edit reservation')),
      body: SafeArea(
        child: _loading
            ? const LoadingView()
            : _error != null
            ? ErrorView(message: _error!, onRetry: _load)
            : SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SectionCard(
                      title: 'Schedule & venue',
                      child: Column(
                        children: [
                          InfoRow(
                            label: 'Facility',
                            value: _facility?.name ?? 'Unavailable',
                          ),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            onPressed: _pickDate,
                            icon: const Icon(Icons.calendar_month),
                            label: Text(
                              _date == null
                                  ? 'Select date'
                                  : AppTime.dateLong(AppTime.apiDate(_date!)),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton(
                                  onPressed: () => _pickTime(start: true),
                                  child: Text(
                                    _start.isEmpty
                                        ? 'Start'
                                        : AppTime.time12(_start),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: OutlinedButton(
                                  onPressed: () => _pickTime(start: false),
                                  child: Text(
                                    _end.isEmpty ? 'End' : AppTime.time12(_end),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    SectionCard(
                      title: 'Event',
                      child: Column(
                        children: [
                          TextField(
                            controller: _eventName,
                            decoration: const InputDecoration(
                              labelText: 'Event name',
                            ),
                          ),
                          const SizedBox(height: 12),
                          DropdownButtonFormField<String>(
                            initialValue: _eventType.isEmpty
                                ? null
                                : _eventType,
                            decoration: const InputDecoration(
                              labelText: 'Event type',
                            ),
                            items: _eventTypes.entries
                                .map(
                                  (entry) => DropdownMenuItem(
                                    value: entry.key,
                                    child: Text(entry.value),
                                  ),
                                )
                                .toList(),
                            onChanged: (value) =>
                                setState(() => _eventType = value ?? ''),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _participants,
                            keyboardType: TextInputType.number,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                            ],
                            decoration: const InputDecoration(
                              labelText: 'Expected participants',
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _purpose,
                            maxLines: 2,
                            decoration: const InputDecoration(
                              labelText: 'Purpose',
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
                      title: 'Contact',
                      child: Column(
                        children: [
                          TextField(
                            controller: _contactPerson,
                            decoration: const InputDecoration(
                              labelText: 'Contact person',
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _contactPhone,
                            keyboardType: TextInputType.phone,
                            decoration: const InputDecoration(
                              labelText: 'Contact mobile',
                            ),
                          ),
                          const Padding(
                            padding: EdgeInsets.only(top: 8),
                            child: Text(
                              'The contact email is fixed for security and is '
                              'used for verification codes.',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: Colors.grey,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    SectionCard(
                      title: 'Resources',
                      child: _resources.isEmpty && _items.isEmpty
                          ? const Text(
                              'No resources were requested.',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: Colors.grey,
                              ),
                            )
                          : Column(
                              children: [
                                for (final resource in _resources)
                                  _EditResourceRow(
                                    name: resource.name,
                                    available: resource.availability.available,
                                    quantity:
                                        _items[resource.equipmentId]
                                            ?.quantity ??
                                        0,
                                    onChanged: (value) {
                                      setState(() {
                                        if (value <= 0) {
                                          _items.remove(resource.equipmentId);
                                        } else {
                                          _items[resource
                                              .equipmentId] = DraftItem(
                                            equipmentId: resource.equipmentId,
                                            name: resource.name,
                                            unit: resource.unit,
                                            quantity: value,
                                            operator:
                                                _items[resource.equipmentId]
                                                    ?.operator ??
                                                false,
                                          );
                                        }
                                      });
                                    },
                                  ),
                              ],
                            ),
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'Saving sends a 6-digit code to the contact email on '
                      'file. The reservation stays pending after verification.',
                      style: TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                    const SizedBox(height: 16),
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
                          : const Text('Send verification code'),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}

class _EditResourceRow extends StatelessWidget {
  const _EditResourceRow({
    required this.name,
    required this.available,
    required this.quantity,
    required this.onChanged,
  });

  final String name;
  final int available;
  final int quantity;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  '$available available',
                  style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: quantity <= 0 ? null : () => onChanged(quantity - 1),
            icon: const Icon(Icons.remove_circle_outline),
          ),
          Text(
            '$quantity',
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
          IconButton(
            onPressed: quantity >= available
                ? null
                : () => onChanged(quantity + 1),
            icon: const Icon(Icons.add_circle_outline),
          ),
        ],
      ),
    );
  }
}
