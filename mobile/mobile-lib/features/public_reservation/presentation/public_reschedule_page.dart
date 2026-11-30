import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/time/app_time.dart';
import '../../../core/widgets/otp_dialog.dart';
import '../../../core/widgets/ui.dart';
import '../../../shared/providers.dart';
import '../data/public_repository.dart';

class PublicReschedulePage extends ConsumerStatefulWidget {
  const PublicReschedulePage({super.key, required this.reference});

  final String reference;

  @override
  ConsumerState<PublicReschedulePage> createState() =>
      _PublicReschedulePageState();
}

class _PublicReschedulePageState extends ConsumerState<PublicReschedulePage> {
  PublicTracking? _tracking;
  DateTime? _date;
  String _start = '';
  String _end = '';
  final _reason = TextEditingController();
  bool _loading = true;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final tracking = await ref
          .read(publicRepositoryProvider)
          .track(widget.reference);
      if (!mounted) return;
      setState(() {
        _tracking = tracking;
        _date = AppTime.parseDate(tracking.date);
        _start = tracking.startTime;
        _end = tracking.endTime;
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
      initialDate: _date ?? now.add(const Duration(days: 1)),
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
    if (_date == null || _start.isEmpty || _end.isEmpty) {
      showInfoSnack(
        context,
        'Choose the requested date and time.',
        error: true,
      );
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
    if (_reason.text.trim().isEmpty) {
      showInfoSnack(context, 'Enter a reason for the reschedule.', error: true);
      return;
    }
    if (_start == _tracking?.startTime &&
        _end == _tracking?.endTime &&
        AppTime.apiDate(_date!) == _tracking?.date) {
      showInfoSnack(context, 'Choose a different date or time.', error: true);
      return;
    }

    setState(() => _submitting = true);
    try {
      final repo = ref.read(publicRepositoryProvider);
      final payload = {
        'requested_date': AppTime.apiDate(_date!),
        'requested_start_time': _start,
        'requested_end_time': _end,
        'reason': _reason.text.trim(),
      };
      final challenge = await repo.requestRescheduleOTP(
        widget.reference,
        payload,
      );
      if (!mounted) return;
      final verified = await showOtpDialog(
        context,
        title: 'Verify reschedule',
        challenge: OtpChallenge(
          session: challenge.session,
          expiresAt: challenge.expiresAt,
          resendAvailableAt: challenge.resendAvailableAt,
          emailHint: challenge.emailHint,
        ),
        onResend: () async {
          final next = await repo.requestRescheduleOTP(
            widget.reference,
            payload,
          );
          return OtpChallenge(
            session: next.session,
            expiresAt: next.expiresAt,
            resendAvailableAt: next.resendAvailableAt,
            emailHint: next.emailHint,
          );
        },
        onVerify: (otp, session) async {
          await repo.verifyRescheduleOTP(widget.reference, session, otp);
        },
      );
      if (!mounted) return;
      if (verified) {
        showInfoSnack(context, 'Reschedule request submitted for GSO review.');
        context.pop(true);
      }
    } on ApiException catch (error) {
      if (mounted) showInfoSnack(context, error.message, error: true);
    } catch (error) {
      if (mounted) showErrorSnack(context, error);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Request new schedule')),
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
                      title: 'Current schedule',
                      child: Column(
                        children: [
                          InfoRow(
                            label: 'Date',
                            value: AppTime.dateLong(_tracking?.date),
                          ),
                          InfoRow(
                            label: 'Time',
                            value:
                                '${AppTime.time12(_tracking?.startTime)} – ${AppTime.time12(_tracking?.endTime)}',
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    SectionCard(
                      title: 'Requested schedule',
                      child: Column(
                        children: [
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
                    TextField(
                      controller: _reason,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        labelText: 'Reason for the change',
                      ),
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'The reservation remains approved on its current '
                      'schedule until GSO staff approve this request. A '
                      '6-digit code will be emailed to the contact address.',
                      style: TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                    const SizedBox(height: 18),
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
