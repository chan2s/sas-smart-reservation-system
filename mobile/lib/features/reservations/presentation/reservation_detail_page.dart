import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:open_filex/open_filex.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/time/app_time.dart';
import '../../../core/widgets/ui.dart';
import '../../../shared/models/reservation.dart';
import '../../../shared/providers.dart';
import '../../auth/domain/user.dart';
import '../../auth/presentation/auth_controller.dart';
import '../data/reservation_repository.dart';

class ReservationDetailPage extends ConsumerStatefulWidget {
  const ReservationDetailPage({super.key, required this.id});

  final int id;

  @override
  ConsumerState<ReservationDetailPage> createState() =>
      _ReservationDetailPageState();
}

class _ReservationDetailPageState extends ConsumerState<ReservationDetailPage> {
  Reservation? _reservation;
  bool _loading = true;
  bool _busy = false;
  String? _error;
  bool _fromCache = false;
  DateTime? _fetchedAt;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final user = ref.read(authControllerProvider).valueOrNull;
    if (user == null) return;
    if (_reservation == null) setState(() => _loading = true);
    try {
      final cached = await ref
          .read(reservationRepositoryProvider)
          .detailCached(ownerId: user.id, id: widget.id);
      if (!mounted) return;
      setState(() {
        _reservation = cached.value;
        _fromCache = cached.fromCache;
        _fetchedAt = cached.fetchedAt;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error is ApiException ? error.message : '$error';
        _loading = false;
      });
    }
  }

  Future<void> _run(Future<void> Function() action, {String? success}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      if (!mounted) return;
      if (success != null) showInfoSnack(context, success);
      await _load();
      ref.invalidate(reservationsProvider);
      ref.invalidate(dashboardProvider);
    } on ApiException catch (error) {
      if (!mounted) return;
      showInfoSnack(context, error.message, error: true);
    } catch (error) {
      if (!mounted) return;
      showErrorSnack(context, error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  ReservationRepository get _repo => ref.read(reservationRepositoryProvider);

  Future<void> _approve() async {
    final confirmed = await confirmAction(
      context,
      title: 'Approve reservation?',
      message:
          'The requester will be notified and the scheduled slot will be held.',
      confirmLabel: 'Approve',
    );
    if (!confirmed || !mounted) return;
    if (_busy) return;
    setState(() => _busy = true);
    try {
      try {
        await _repo.action(widget.id, 'approve');
      } on ApiException catch (error) {
        if (!error.isPaymentWarning) rethrow;
        if (!mounted) return;
        final proceed = await confirmAction(
          context,
          title: 'Outstanding balance',
          message: error.message,
          confirmLabel: 'Approve anyway',
          destructive: true,
        );
        if (!proceed) return;
        await _repo.action(widget.id, 'approve', {
          'acknowledge_payment_warning': true,
        });
      }
      if (!mounted) return;
      showInfoSnack(context, 'Reservation approved.');
      await _load();
      ref.invalidate(reservationsProvider);
      ref.invalidate(dashboardProvider);
    } on ApiException catch (error) {
      if (mounted) showInfoSnack(context, error.message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reject() async {
    final reason = await promptText(
      context,
      title: 'Reject reservation',
      hint: 'Reason sent to the requester',
      confirmLabel: 'Reject',
      maxLines: 3,
    );
    if (reason == null || !mounted) return;
    await _run(
      () => _repo.action(widget.id, 'reject', {'reason': reason}),
      success: 'Reservation rejected.',
    );
  }

  Future<void> _requestChanges() async {
    final message = await promptText(
      context,
      title: 'Request changes',
      hint: 'Explain what the requester must change',
      confirmLabel: 'Send request',
      maxLines: 4,
    );
    if (message == null || !mounted) return;
    await _run(
      () => _repo.action(widget.id, 'request_changes', {'message': message}),
      success: 'Change request sent to the requester.',
    );
  }

  Future<void> _cancel() async {
    final confirmed = await confirmAction(
      context,
      title: 'Cancel reservation?',
      message: 'This cannot be undone. The slot will be released.',
      confirmLabel: 'Cancel reservation',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await _run(
      () => _repo.action(widget.id, 'cancel'),
      success: 'Reservation cancelled.',
    );
  }

  Future<void> _checkIn({bool override = false}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _repo.checkIn(widget.id, override: override);
      if (!mounted) return;
      showInfoSnack(context, 'Checked in.');
      await _load();
    } on ApiException catch (error) {
      if (!mounted) return;
      final currentUser = ref.read(authControllerProvider).valueOrNull;
      if (error.requiresEarlyOverride && (currentUser?.isAdmin ?? false)) {
        final proceed = await confirmAction(
          context,
          title: 'Early check-in',
          message:
              '${error.message}\n\nAs an administrator you may override the '
              '3-hour check-in window. This is recorded in the audit trail.',
          confirmLabel: 'Override and check in',
          destructive: true,
        );
        if (proceed) {
          await _checkIn(override: true);
          return;
        }
      } else {
        showInfoSnack(context, error.message, error: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _markNoShow() async {
    final confirmed = await confirmAction(
      context,
      title: 'Mark as no-show?',
      message:
          'The reservation is approved but was not checked in after the event '
          'date. This status is final.',
      confirmLabel: 'Mark no-show',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await _run(
      () => _repo.action(widget.id, 'mark-no-show'),
      success: 'Reservation marked as no-show.',
    );
  }

  Future<void> _uploadApprovalLetter() async {
    final image = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      imageQuality: 88,
      maxWidth: 2400,
    );
    if (image == null) return;
    final file = File(image.path);
    final size = await file.length();
    if (size > 5 * 1024 * 1024) {
      if (mounted) {
        showInfoSnack(
          context,
          'The image must be 5 MB or smaller.',
          error: true,
        );
      }
      return;
    }
    final extension = image.path.split('.').last.toLowerCase();
    if (!const ['jpg', 'jpeg', 'png', 'webp'].contains(extension)) {
      if (mounted) {
        showInfoSnack(context, 'Use a JPG, PNG or WEBP image.', error: true);
      }
      return;
    }
    await _run(
      () => _repo.uploadApprovalLetter(widget.id, file),
      success: 'Approval letter attached.',
    );
  }

  Future<void> _openDocument(String path, String filename) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final file = await _repo.downloadDocument(
        widget.id,
        path,
        filename: filename,
      );
      final result = await OpenFilex.open(file.path);
      if (result.type != ResultType.done && mounted) {
        showInfoSnack(context, 'Saved to ${file.path}');
      }
    } on ApiException catch (error) {
      if (mounted) showInfoSnack(context, error.message, error: true);
    } catch (error) {
      if (mounted) showErrorSnack(context, error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _paymentDialog() async {
    final payment = _reservation?.payment;
    if (payment == null) return;
    var paymentType = payment.paymentType.isEmpty
        ? 'DOWN_PAYMENT'
        : payment.paymentType;
    final amountController = TextEditingController(text: payment.amountPaid);
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('Record payment'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                InfoRow(
                  label: 'Official total',
                  value: money(payment.totalAmount),
                ),
                InfoRow(
                  label: 'Required amount',
                  value: money(payment.requiredAmount),
                ),
                InfoRow(
                  label: 'Already paid',
                  value: money(payment.amountPaid),
                ),
                InfoRow(
                  label: 'Remaining',
                  value: money(payment.remainingBalance),
                  emphasis: true,
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: paymentType,
                  decoration: const InputDecoration(labelText: 'Payment type'),
                  items: const [
                    DropdownMenuItem(
                      value: 'DOWN_PAYMENT',
                      child: Text('Down payment (50%)'),
                    ),
                    DropdownMenuItem(
                      value: 'FULL_PAYMENT',
                      child: Text('Full payment (100%)'),
                    ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      setDialogState(() => paymentType = value);
                    }
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: amountController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Amount paid',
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
              child: const Text('Save payment'),
            ),
          ],
        ),
      ),
    );
    if (result != true || !mounted) {
      amountController.dispose();
      return;
    }
    final amount = amountController.text.trim();
    amountController.dispose();
    await _run(() async {
      final response = await _repo.recordPayment(
        widget.id,
        paymentType: paymentType,
        amountPaid: amount,
      );
      if (!mounted) return;
      final detail = response['detail']?.toString();
      showInfoSnack(context, detail ?? 'Payment recorded.');
    });
  }

  Future<void> _approveReschedule() async {
    final confirmed = await confirmAction(
      context,
      title: 'Approve new schedule?',
      message:
          'The requested slot is revalidated against current availability '
          'before it is applied.',
      confirmLabel: 'Approve schedule',
    );
    if (!confirmed || !mounted) return;
    await _run(
      () => _repo.action(widget.id, 'approve-reschedule'),
      success: 'Reschedule approved.',
    );
  }

  Future<void> _rejectReschedule() async {
    final reason = await promptText(
      context,
      title: 'Reject reschedule',
      hint: 'Reason sent to the requester',
      confirmLabel: 'Reject',
      maxLines: 3,
    );
    if (reason == null || !mounted) return;
    await _run(
      () => _repo.action(widget.id, 'reject-reschedule', {'reason': reason}),
      success: 'Reschedule rejected.',
    );
  }

  Future<void> _requestRescheduleInfo() async {
    final message = await promptText(
      context,
      title: 'Ask for more information',
      hint: 'Message visible to the requester',
      confirmLabel: 'Send',
      maxLines: 3,
    );
    if (message == null || !mounted) return;
    await _run(
      () => _repo.action(widget.id, 'request-reschedule-info', {
        'message': message,
      }),
      success: 'Message sent.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).valueOrNull;
    final reservation = _reservation;
    final reference = reservation?.reference.trim() ?? '';
    return Scaffold(
      appBar: AppBar(
        leading: const BackButton(),
        leadingWidth: 56,
        titleSpacing: 0,
        toolbarHeight: 60,
        title: Text(
          reference.isNotEmpty ? reference : 'Reservation',
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
          semanticsLabel: reference.isNotEmpty
              ? 'Reservation reference $reference'
              : 'Reservation',
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh, size: AppTheme.iconSize),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: _loading && reservation == null
            ? const LoadingView()
            : _error != null && reservation == null
            ? ErrorView(message: _error!, onRetry: _load)
            : reservation == null
            ? const EmptyState(title: 'Reservation not found')
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(
                    AppTheme.pagePadding,
                    14,
                    AppTheme.pagePadding,
                    AppTheme.space6,
                  ),
                  children: [
                    if (_fromCache) CachedBanner(fetchedAt: _fetchedAt),
                    if (_busy) const LinearProgressIndicator(),
                    _Header(reservation: reservation),
                    if (reservation.statusReason.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: OfflineBanner(
                          message: reservation.statusReason,
                          icon: Icons.info_outline,
                          color: const Color(0xFF9A5B13),
                        ),
                      ),
                    if (reservation.rejectionReason.isNotEmpty)
                      _Notice(
                        color: Colors.red,
                        icon: Icons.cancel_outlined,
                        title: 'Rejected',
                        message: reservation.rejectionReason,
                      ),
                    if (reservation.cancellationReason != null &&
                        reservation.cancellationReason!.isNotEmpty)
                      _Notice(
                        color: Colors.orange,
                        icon: Icons.info_outline,
                        title: 'Cancellation unavailable',
                        message: reservation.cancellationReason!,
                      ),
                    if (reservation.changesRequested)
                      const _Notice(
                        color: Colors.orange,
                        icon: Icons.edit_note,
                        title: 'Changes requested',
                        message:
                            'GSO requested changes. Edit and resubmit this '
                            'reservation for review.',
                      ),
                    const SizedBox(height: 12),
                    SectionCard(
                      title: 'Schedule & venue',
                      child: Column(
                        children: [
                          InfoRow(
                            label: 'Facility',
                            value: reservation.facility,
                            vertical: true,
                          ),
                          InfoRow(
                            label: 'Date',
                            value: AppTime.dateLong(reservation.date),
                          ),
                          InfoRow(
                            label: 'Time',
                            value:
                                '${AppTime.time12(reservation.startTime)} – '
                                '${AppTime.time12(reservation.endTime)} '
                                '(${AppTime.durationLabel(reservation.startTime, reservation.endTime)})',
                          ),
                          InfoRow(
                            label: 'Organization',
                            value: reservation.organization,
                            vertical: true,
                          ),
                          InfoRow(
                            label: 'Requester type',
                            value: reservation.requesterType == 'EXTERNAL'
                                ? 'External organization'
                                : 'Internal / campus',
                          ),
                          if (reservation.requester.isNotEmpty)
                            InfoRow(
                              label: 'Requester',
                              value: reservation.requester,
                            ),
                          if (reservation.createdByName.isNotEmpty)
                            InfoRow(
                              label: 'Created by',
                              value: reservation.createdByName,
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    SectionCard(
                      title: 'Event details',
                      child: Column(
                        children: [
                          InfoRow(
                            label: 'Event',
                            value: reservation.eventName,
                            vertical: true,
                          ),
                          InfoRow(
                            label: 'Type',
                            value: reservation.eventTypeLabel,
                          ),
                          InfoRow(
                            label: 'Expected participants',
                            value: '${reservation.expectedParticipants}',
                          ),
                          InfoRow(
                            label: 'Purpose',
                            value: reservation.purpose,
                            vertical: true,
                          ),
                          if (reservation.description.isNotEmpty)
                            InfoRow(
                              label: 'Description',
                              value: reservation.description,
                              vertical: true,
                            ),
                          if (reservation.specialRequirements.isNotEmpty)
                            InfoRow(
                              label: 'Special requirements',
                              value: reservation.specialRequirements,
                              vertical: true,
                            ),
                          if (reservation.notes.isNotEmpty)
                            InfoRow(
                              label: 'Notes',
                              value: reservation.notes,
                              vertical: true,
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    SectionCard(
                      title: 'Contact',
                      child: Column(
                        children: [
                          InfoRow(
                            label: 'Contact person',
                            value: reservation.contactPerson,
                            vertical: true,
                          ),
                          InfoRow(
                            label: 'Email',
                            value: reservation.contactEmail,
                            vertical: true,
                          ),
                          InfoRow(
                            label: 'Mobile',
                            value: reservation.contactPhone ?? '—',
                          ),
                        ],
                      ),
                    ),
                    if (reservation.items.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      SectionCard(
                        title: 'Resources',
                        child: Column(
                          children: [
                            for (final item in reservation.items)
                              InfoRow(
                                label: item.category.isEmpty
                                    ? 'Equipment'
                                    : item.category,
                                value:
                                    '${item.quantity} × ${item.equipmentName}'
                                    '${item.operatorRequested == true ? ' • operator service' : ''}'
                                    '${item.returned ? ' • returned' : ''}',
                              ),
                          ],
                        ),
                      ),
                    ],
                    if (reservation.fees.isNotEmpty ||
                        reservation.requesterType == 'EXTERNAL') ...[
                      const SizedBox(height: 12),
                      SectionCard(
                        title: 'Fees',
                        child: Column(
                          children: [
                            for (final fee in reservation.fees)
                              InfoRow(
                                label: fee.description,
                                value:
                                    '${fee.quantity} × ${money(fee.unitPrice)} = ${money(fee.subtotal)}',
                              ),
                            const Divider(height: 18),
                            InfoRow(
                              label: 'Estimated total',
                              value: money(reservation.estimatedTotal),
                              emphasis: true,
                            ),
                            const Padding(
                              padding: EdgeInsets.only(top: 6),
                              child: Text(
                                'Fees are computed by the GSO Office. '
                                'The final amount is confirmed on approval.',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: Colors.grey,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (reservation.payment != null &&
                        (user?.isStaff ?? false)) ...[
                      const SizedBox(height: 12),
                      SectionCard(
                        title: 'Payment',
                        trailing: StatusChip(
                          status: reservation.payment!.status,
                          label: reservation.payment!.statusLabel,
                        ),
                        child: Column(
                          children: [
                            InfoRow(
                              label: 'Total',
                              value: money(reservation.payment!.totalAmount),
                            ),
                            InfoRow(
                              label: 'Paid',
                              value: money(reservation.payment!.amountPaid),
                            ),
                            InfoRow(
                              label: 'Remaining',
                              value: money(
                                reservation.payment!.remainingBalance,
                              ),
                              emphasis: true,
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (reservation.approvalDocumentStatus !=
                        'NOT_REQUIRED') ...[
                      const SizedBox(height: 12),
                      SectionCard(
                        title: 'Approval letter',
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            InfoRow(
                              label: 'Document status',
                              value: reservation.approvalDocumentStatusLabel,
                            ),
                            if (reservation.approvalDocumentStatus ==
                                'AWAITING')
                              const Padding(
                                padding: EdgeInsets.only(top: 6, bottom: 8),
                                child: Text(
                                  'Optional. Attach an image of your event '
                                  'approval letter (JPG, PNG or WEBP, max 5 MB).',
                                  style: TextStyle(fontSize: 12),
                                ),
                              ),
                            if (reservation.approvalDocumentStatus ==
                                'AWAITING')
                              OutlinedButton.icon(
                                onPressed: _busy ? null : _uploadApprovalLetter,
                                icon: const Icon(Icons.upload_file),
                                label: const Text('Attach approval letter'),
                              ),
                            if (reservation.approvalPdfAvailable) ...[
                              const SizedBox(height: 6),
                              OutlinedButton.icon(
                                onPressed: _busy
                                    ? null
                                    : () => _openDocument(
                                        _repo.approvalDocumentPath(widget.id),
                                        'approval_${reservation.reference}.pdf',
                                      ),
                                icon: const Icon(Icons.picture_as_pdf),
                                label: const Text('Open approval PDF'),
                              ),
                            ],
                            if ((user?.isStaff ?? false) &&
                                reservation.approvalDocxAvailable) ...[
                              const SizedBox(height: 6),
                              OutlinedButton.icon(
                                onPressed: _busy
                                    ? null
                                    : () => _openDocument(
                                        _repo.approvalDocxPath(widget.id),
                                        'approval_${reservation.reference}.docx',
                                      ),
                                icon: const Icon(Icons.description),
                                label: const Text('Open DOCX'),
                              ),
                            ],
                            if (user?.isStaff ?? false) ...[
                              if (reservation.gsoLetterAvailable)
                                TextButton.icon(
                                  onPressed: _busy
                                      ? null
                                      : () => _openDocument(
                                          _repo.routingLetterPath(
                                            widget.id,
                                            'gso',
                                          ),
                                          'gso_letter_${reservation.reference}.pdf',
                                        ),
                                  icon: const Icon(Icons.volume_up),
                                  label: const Text('GSO routing letter'),
                                ),
                              if (reservation.casLetterAvailable)
                                TextButton.icon(
                                  onPressed: _busy
                                      ? null
                                      : () => _openDocument(
                                          _repo.routingLetterPath(
                                            widget.id,
                                            'cas',
                                          ),
                                          'cas_letter_${reservation.reference}.pdf',
                                        ),
                                  icon: const Icon(Icons.tv),
                                  label: const Text('CAS routing letter'),
                                ),
                            ] else if (reservation.casLetterAvailable)
                              TextButton.icon(
                                onPressed: _busy
                                    ? null
                                    : () => _openDocument(
                                        _repo.routingLetterPath(
                                          widget.id,
                                          'cas',
                                        ),
                                        'cas_letter_${reservation.reference}.pdf',
                                      ),
                                icon: const Icon(Icons.tv),
                                label: const Text('CAS routing letter'),
                              ),
                          ],
                        ),
                      ),
                    ],
                    if (reservation.checkinCode.isNotEmpty &&
                        reservation.status == 'APPROVED') ...[
                      const SizedBox(height: 12),
                      SectionCard(
                        title: 'Check-in code',
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SelectableText(
                              reservation.checkinCode,
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 6),
                            const Text(
                              'Present this code to GSO staff at the venue. '
                              'Check-in opens 3 hours before the start time.',
                              style: TextStyle(fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (reservation.rescheduleRequest != null &&
                        (user?.isStaff ?? false)) ...[
                      const SizedBox(height: 12),
                      SectionCard(
                        title: 'Reschedule request',
                        trailing: StatusChip(
                          status: reservation.rescheduleRequest!.status,
                          label: reservation.rescheduleRequest!.statusLabel,
                        ),
                        child: Column(
                          children: [
                            InfoRow(
                              label: 'Requested date',
                              value: AppTime.dateLong(
                                reservation.rescheduleRequest!.requestedDate,
                              ),
                            ),
                            InfoRow(
                              label: 'Requested time',
                              value:
                                  '${AppTime.time12(reservation.rescheduleRequest!.requestedStartTime)} – '
                                  '${AppTime.time12(reservation.rescheduleRequest!.requestedEndTime)}',
                            ),
                            InfoRow(
                              label: 'Reason',
                              value: reservation.rescheduleRequest!.reason,
                            ),
                            if (reservation
                                .rescheduleRequest!
                                .adminMessage
                                .isNotEmpty)
                              InfoRow(
                                label: 'Message',
                                value:
                                    reservation.rescheduleRequest!.adminMessage,
                              ),
                          ],
                        ),
                      ),
                    ],
                    if (reservation.inspection != null) ...[
                      const SizedBox(height: 12),
                      SectionCard(
                        title: 'Check-out inspection',
                        child: Column(
                          children: [
                            InfoRow(
                              label: 'Facility condition',
                              value: reservation
                                  .inspection!
                                  .facilityConditionLabel,
                            ),
                            InfoRow(
                              label: 'Equipment returned',
                              value: reservation.inspection!.equipmentReturned
                                  ? 'Yes'
                                  : 'No',
                            ),
                            if (reservation.inspection!.missingItems.isNotEmpty)
                              InfoRow(
                                label: 'Missing items',
                                value: reservation.inspection!.missingItems,
                              ),
                            InfoRow(
                              label: 'Notes',
                              value: reservation.inspection!.notes,
                            ),
                            InfoRow(
                              label: 'Recorded by',
                              value: reservation.inspection!.reportedByName,
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    _Actions(
                      reservation: reservation,
                      user: user,
                      busy: _busy,
                      onApprove: _approve,
                      onReject: _reject,
                      onRequestChanges: _requestChanges,
                      onCancel: _cancel,
                      onCheckIn: () => _checkIn(),
                      onCheckOut: () async {
                        await context.push(
                          '/reservations/${widget.id}/checkout',
                        );
                        await _load();
                      },
                      onNoShow: _markNoShow,
                      onPayment: _paymentDialog,
                      onEdit: () => context
                          .push('/reservations/${widget.id}/edit')
                          .then((_) => _load()),
                      onRebook: () => context
                          .push('/reservations/new?rebook=${widget.id}')
                          .then((_) => _load()),
                      onApproveReschedule: _approveReschedule,
                      onRejectReschedule: _rejectReschedule,
                      onRescheduleInfo: _requestRescheduleInfo,
                      onRetryApprovalEmail: () => _run(() async {
                        await _repo.action(widget.id, 'resend_approval_email');
                      }, success: 'Approval email resent.'),
                      onRetryDocument: () => _run(
                        () =>
                            _repo.action(widget.id, 'retry_approval_document'),
                        success: 'Approval document regenerated.',
                      ),
                    ),
                    if (reservation.events.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      SectionCard(
                        title: 'Timeline',
                        child: Column(
                          children: [
                            for (var i = 0; i < reservation.events.length; i++)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 12),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Column(
                                      children: [
                                        const Icon(
                                          Icons.circle,
                                          size: 9,
                                          color: AppTheme.brand,
                                        ),
                                        if (i < reservation.events.length - 1)
                                          Container(
                                            width: 1.5,
                                            height: 34,
                                            color: Colors.grey.shade300,
                                          ),
                                      ],
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            reservation
                                                .events[i]
                                                .eventTypeLabel,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w700,
                                              fontSize: 13,
                                            ),
                                          ),
                                          if (reservation
                                              .events[i]
                                              .message
                                              .isNotEmpty)
                                            Text(
                                              reservation.events[i].message,
                                              style: const TextStyle(
                                                fontSize: 12.5,
                                              ),
                                            ),
                                          Text(
                                            '${reservation.events[i].actorName} • '
                                            '${AppTime.dateTime(reservation.events[i].createdAt)}',
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: Colors.grey.shade600,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.reservation});

  final Reservation reservation;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(AppTheme.cardRadius),
        border: Border.all(color: AppTheme.border),
        boxShadow: AppTheme.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  reservation.reference,
                  style: const TextStyle(
                    color: AppTheme.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    height: 1.35,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              StatusChip(
                status: reservation.status,
                label: reservation.statusLabel,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            reservation.eventName,
            style: const TextStyle(
              color: AppTheme.textPrimary,
              fontSize: 20,
              fontWeight: FontWeight.w700,
              height: 1.3,
            ),
          ),
        ],
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({
    required this.color,
    required this.icon,
    required this.title,
    required this.message,
  });

  final Color color;
  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.2)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: color,
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 2),
                Text(message, style: const TextStyle(fontSize: 12.5)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Actions extends StatelessWidget {
  const _Actions({
    required this.reservation,
    required this.user,
    required this.busy,
    required this.onApprove,
    required this.onReject,
    required this.onRequestChanges,
    required this.onCancel,
    required this.onCheckIn,
    required this.onCheckOut,
    required this.onNoShow,
    required this.onPayment,
    required this.onEdit,
    required this.onRebook,
    required this.onApproveReschedule,
    required this.onRejectReschedule,
    required this.onRescheduleInfo,
    required this.onRetryApprovalEmail,
    required this.onRetryDocument,
  });

  final Reservation reservation;
  final AppUser? user;
  final bool busy;
  final VoidCallback onApprove;
  final VoidCallback onReject;
  final VoidCallback onRequestChanges;
  final VoidCallback onCancel;
  final VoidCallback onCheckIn;
  final VoidCallback onCheckOut;
  final VoidCallback onNoShow;
  final VoidCallback onPayment;
  final VoidCallback onEdit;
  final VoidCallback onRebook;
  final VoidCallback onApproveReschedule;
  final VoidCallback onRejectReschedule;
  final VoidCallback onRescheduleInfo;
  final VoidCallback onRetryApprovalEmail;
  final VoidCallback onRetryDocument;

  @override
  Widget build(BuildContext context) {
    final isStaff = user?.isStaff ?? false;
    final isAdmin = user?.isAdmin ?? false;
    final canCheckIn =
        reservation.status == 'APPROVED' &&
        (reservation.checkInWindowOpen || isAdmin);
    final reschedulePending =
        reservation.rescheduleRequest?.status == 'PENDING';
    final buttons = <Widget>[];

    if (isStaff && reservation.status == 'PENDING') {
      buttons.add(_button('Approve', Icons.check_circle_outline, onApprove));
      buttons.add(_button('Reject', Icons.cancel_outlined, onReject));
      buttons.add(
        _button('Request changes', Icons.edit_note, onRequestChanges),
      );
    }
    if (reservation.canEdit && !busy) {
      buttons.add(_button('Edit reservation', Icons.edit_outlined, onEdit));
    }
    if (canCheckIn && reservation.status != 'ACTIVE') {
      buttons.add(_button('Check in', Icons.login_rounded, onCheckIn));
    }
    if (isStaff && reservation.status == 'ACTIVE') {
      buttons.add(_button('Check out', Icons.logout_rounded, onCheckOut));
    }
    if (reservation.canCancel) {
      buttons.add(_button('Cancel', Icons.close, onCancel));
    }
    if (isStaff && reservation.canMarkNoShow) {
      buttons.add(_button('Mark no-show', Icons.person_off_outlined, onNoShow));
    }
    if (isStaff &&
        reservation.requesterType == 'EXTERNAL' &&
        reservation.payment != null) {
      buttons.add(
        _button('Record payment', Icons.payments_outlined, onPayment),
      );
    }
    if (isStaff && reschedulePending) {
      buttons.add(
        _button(
          'Approve reschedule',
          Icons.event_available,
          onApproveReschedule,
        ),
      );
      buttons.add(
        _button('Reject reschedule', Icons.event_busy, onRejectReschedule),
      );
      buttons.add(
        _button('Ask for info', Icons.help_outline, onRescheduleInfo),
      );
    }
    if (isStaff &&
        reservation.status == 'APPROVED' &&
        reservation.requesterType == 'EXTERNAL') {
      buttons.add(
        _button(
          'Resend approval email',
          Icons.email_outlined,
          onRetryApprovalEmail,
        ),
      );
      buttons.add(
        _button('Regenerate document', Icons.refresh, onRetryDocument),
      );
    }
    if (reservation.status == 'EXPIRED') {
      buttons.add(
        _button('Request new schedule', Icons.event_repeat, onRebook),
      );
    }

    if (buttons.isEmpty) {
      return const SizedBox.shrink();
    }
    return SectionCard(
      title: 'Actions',
      child: Column(children: buttons),
    );
  }

  Widget _button(String label, IconData icon, VoidCallback onPressed) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: OutlinedButton.icon(
        onPressed: busy ? null : onPressed,
        icon: Icon(icon),
        label: Text(label),
      ),
    );
  }
}
