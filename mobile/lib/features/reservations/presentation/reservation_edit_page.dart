import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/time/app_time.dart';
import '../../../core/widgets/otp_dialog.dart';
import '../../../core/widgets/ui.dart';
import '../../../shared/models/facility.dart';
import '../../../shared/models/json.dart';
import '../../../shared/models/reservation.dart';
import '../../../shared/providers.dart';
import '../../auth/presentation/auth_controller.dart';
import '../domain/reservation_draft.dart';

class ReservationEditPage extends ConsumerStatefulWidget {
  const ReservationEditPage({super.key, required this.id});

  final int id;

  @override
  ConsumerState<ReservationEditPage> createState() =>
      _ReservationEditPageState();
}

class _ReservationEditPageState extends ConsumerState<ReservationEditPage> {
  final _eventName = TextEditingController();
  final _purpose = TextEditingController();
  final _notes = TextEditingController();
  final _participants = TextEditingController();
  final _contactPerson = TextEditingController();
  final _contactPhone = TextEditingController();

  Reservation? _reservation;
  Facility? _facility;
  List<FacilityResource> _resources = const [];
  final Map<int, DraftItem> _items = {};
  DateTime? _date;
  String _start = '';
  String _end = '';
  String _eventType = '';
  bool _loading = true;
  bool _loadingResources = false;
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
      final reservation = await ref
          .read(reservationRepositoryProvider)
          .detail(widget.id);
      Facility? facility;
      try {
        facility = await ref
            .read(catalogRepositoryProvider)
            .facility(reservation.facilityId);
      } catch (_) {
        facility = null;
      }
      if (!mounted) return;
      setState(() {
        _reservation = reservation;
        _facility = facility;
        _date = AppTime.parseDate(reservation.date);
        _start = reservation.startTime;
        _end = reservation.endTime;
        _eventType = reservation.eventType;
        _eventName.text = reservation.eventName;
        _purpose.text = reservation.purpose;
        _notes.text = reservation.notes;
        _participants.text = '${reservation.expectedParticipants}';
        _contactPerson.text = reservation.contactPerson;
        _contactPhone.text = reservation.contactPhone ?? '';
        _items.clear();
        for (final item in reservation.items) {
          final resource = _resources
              .where((entry) => entry.equipmentId == item.equipmentId)
              .firstOrNull;
          _items[item.equipmentId] = DraftItem(
            equipmentId: item.equipmentId,
            name: item.equipmentName,
            unit: resource?.unit ?? 'unit',
            quantity: item.quantity,
            operator: item.operatorRequested ?? false,
          );
        }
        _loading = false;
        _error = null;
      });
      await _loadResources();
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

  Future<void> _loadResources() async {
    final facility = _facility;
    if (facility == null) return;
    setState(() => _loadingResources = true);
    try {
      final resources = await ref
          .read(reservationRepositoryProvider)
          .facilityResources(
            facility.id,
            date: _date == null ? null : AppTime.apiDate(_date!),
            start: _start.isEmpty ? null : _start,
            end: _end.isEmpty ? null : _end,
          );
      if (mounted) setState(() => _resources = resources);
    } catch (_) {
      // Availability is revalidated on submit regardless.
    } finally {
      if (mounted) setState(() => _loadingResources = false);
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
    if (picked != null) {
      setState(() => _date = picked);
      await _loadResources();
    }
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
    await _loadResources();
  }

  Future<void> _submit() async {
    final reservation = _reservation;
    if (reservation == null) return;
    if (_facility == null) {
      showInfoSnack(context, 'Select a facility.', error: true);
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
    final participants = int.tryParse(_participants.text.trim()) ?? 0;
    if (_eventName.text.trim().isEmpty ||
        _purpose.text.trim().isEmpty ||
        _eventType.isEmpty ||
        participants < 1) {
      showInfoSnack(
        context,
        'Event name, type, purpose and at least 1 participant are required.',
        error: true,
      );
      return;
    }

    final draft =
        ReservationDraft(
            publicFlow: false,
            staffFlow:
                ref.read(authControllerProvider).valueOrNull?.isStaff ?? false,
          )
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
      final repo = ref.read(reservationRepositoryProvider);
      if (ref.read(authControllerProvider).valueOrNull?.isStaff ?? false) {
        await repo.resubmit(widget.id, draft.toResubmitPayload());
        if (!mounted) return;
        showInfoSnack(context, 'Reservation updated.');
        ref.invalidate(reservationsProvider);
        context.pop();
        return;
      }

      final challenge = await repo.requestEditOTP(
        widget.id,
        draft.toResubmitPayload(),
      );
      if (!mounted) return;
      final verified = await showOtpDialog(
        context,
        title: 'Verify changes',
        challenge: OtpChallenge(
          session: jsonString(challenge['verification_session']),
          expiresAt: jsonString(challenge['expires_at']),
          resendAvailableAt: jsonString(challenge['resend_available_at']),
          emailHint: jsonString(challenge['email_hint']),
        ),
        onResend: () async {
          final next = await repo.resendEditOTP(
            widget.id,
            jsonString(challenge['verification_session']),
          );
          return OtpChallenge(
            session: jsonString(next['verification_session']),
            expiresAt: jsonString(next['expires_at']),
            resendAvailableAt: jsonString(next['resend_available_at']),
            emailHint: jsonString(next['email_hint']),
          );
        },
        onVerify: (otp, session) async {
          await repo.verifyEditOTP(widget.id, session, otp);
        },
      );
      if (!mounted) return;
      if (verified) {
        showInfoSnack(context, 'Reservation updated and resubmitted.');
        ref.invalidate(reservationsProvider);
        context.pop();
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
    final user = ref.watch(authControllerProvider).valueOrNull;
    final isStaff = user?.isStaff ?? false;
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
                    if (_reservation?.changesRequested ?? false)
                      const Padding(
                        padding: EdgeInsets.only(bottom: 10),
                        child: OfflineBanner(
                          message:
                              'GSU requested changes. Update the details and '
                              'resubmit for review.',
                          icon: Icons.edit_note,
                          color: AppTheme.warning,
                        ),
                      ),
                    SectionCard(
                      title: 'Schedule & venue',
                      child: Column(
                        children: [
                          Text(
                            _facility?.name ?? 'Facility unavailable',
                            style: const TextStyle(fontWeight: FontWeight.w700),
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
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    SectionCard(
                      title: 'Resources',
                      trailing: _loadingResources
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : null,
                      child: _resources.isEmpty
                          ? const Text(
                              'No facility resources are currently assigned.',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: Colors.grey,
                              ),
                            )
                          : Column(
                              children: [
                                for (final resource in _resources)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 8),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                resource.name,
                                                style: const TextStyle(
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                              if (resource.isFixed)
                                                const Text(
                                                  'Fixed facility equipment',
                                                  style: TextStyle(
                                                    color: AppTheme.brand,
                                                    fontSize: 10.5,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                              Text(
                                                resource.selectable
                                                    ? '${resource.availability.available} available'
                                                    : resource
                                                          .unavailableReason,
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  color: resource.selectable
                                                      ? Colors.grey.shade600
                                                      : Colors.red.shade700,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        IconButton(
                                          onPressed:
                                              (_items[resource.equipmentId]
                                                          ?.quantity ??
                                                      0) <=
                                                  0
                                              ? null
                                              : () => setState(() {
                                                  final current =
                                                      _items[resource
                                                              .equipmentId]
                                                          ?.quantity ??
                                                      1;
                                                  if (current <= 1) {
                                                    _items.remove(
                                                      resource.equipmentId,
                                                    );
                                                  } else {
                                                    _items[resource
                                                                .equipmentId]!
                                                            .quantity =
                                                        current - 1;
                                                  }
                                                }),
                                          icon: const Icon(
                                            Icons.remove_circle_outline,
                                          ),
                                        ),
                                        Text(
                                          '${_items[resource.equipmentId]?.quantity ?? 0}',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                        IconButton(
                                          onPressed:
                                              (_items[resource.equipmentId]
                                                          ?.quantity ??
                                                      0) >=
                                                  resource.maxQuantity
                                              ? null
                                              : () => setState(() {
                                                  final current =
                                                      _items[resource
                                                              .equipmentId]
                                                          ?.quantity ??
                                                      0;
                                                  _items[resource
                                                      .equipmentId] = DraftItem(
                                                    equipmentId:
                                                        resource.equipmentId,
                                                    name: resource.name,
                                                    unit: resource.unit,
                                                    quantity: current + 1,
                                                    operator:
                                                        _items[resource
                                                                .equipmentId]
                                                            ?.operator ??
                                                        false,
                                                  );
                                                }),
                                          icon: const Icon(
                                            Icons.add_circle_outline,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      isStaff
                          ? 'Staff changes are saved directly with full '
                                'revalidation.'
                          : 'Saving sends a 6-digit code to the contact email '
                                'on file. The reservation remains pending after '
                                'verification.',
                      style: const TextStyle(fontSize: 12, color: Colors.grey),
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
                          : Text(
                              isStaff
                                  ? 'Save changes'
                                  : 'Send verification code',
                            ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}
