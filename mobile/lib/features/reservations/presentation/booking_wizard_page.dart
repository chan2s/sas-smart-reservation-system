import 'dart:async';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/time/app_time.dart';
import '../../../core/widgets/ui.dart';
import '../../../shared/models/availability.dart';
import '../../../shared/models/dashboard.dart';
import '../../../shared/models/facility.dart';
import '../../../shared/models/json.dart';
import '../../../shared/models/organization.dart';
import '../../../shared/models/reservation.dart';
import '../../../shared/providers.dart';
import '../../auth/domain/user.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../offline/domain/sync_controller.dart';
import '../../public_reservation/data/public_repository.dart';
import '../domain/equipment_advisor.dart';
import '../domain/reservation_draft.dart';

class BookingWizardPage extends ConsumerStatefulWidget {
  const BookingWizardPage({
    super.key,
    this.publicFlow = false,
    this.initialRequesterType = 'CAMPUS',
    this.rebookId,
  });

  final bool publicFlow;
  final String initialRequesterType;
  final int? rebookId;

  @override
  ConsumerState<BookingWizardPage> createState() => _BookingWizardPageState();
}

class _BookingWizardPageState extends ConsumerState<BookingWizardPage>
    with WidgetsBindingObserver {
  late ReservationDraft _draft;
  int _step = 0;
  bool _checking = false;
  bool _submitting = false;
  bool _prefilling = false;
  AvailabilityCheck? _availability;
  RecommendationBundle? _recommendations;

  /// Debounces typing and stepper taps so only the settled input reaches the
  /// server. The sequencers drop responses that a newer input superseded.
  final _recommendDebouncer = Debouncer();
  final _availabilityDebouncer = Debouncer();
  final _recommendRequests = RequestSequencer();
  final _availabilityRequests = RequestSequencer();

  bool _recommendationsLoading = false;
  String? _recommendationError;

  /// Equipment the requester changed by hand. A recalculated recommendation
  /// never overwrites these quantities.
  final Set<int> _manualEquipmentIds = {};

  /// Equipment whose quantity came from the last recommendation.
  final Set<int> _autoAppliedEquipmentIds = {};

  bool _availabilityLoading = false;
  String? _availabilityError;
  DateTime? _availabilityVerifiedAt;
  bool _availabilityUnverified = true;
  StreamSubscription<bool>? _connectivitySubscription;

  PublicSubmission? _publicSuccess;
  Reservation? _created;
  bool _queued = false;

  /// Set when the last availability check failed because the server could not
  /// be reached (as opposed to a validation or conflict rejection).
  bool _networkUnavailable = false;

  /// Only authenticated staff/requester bookings may be queued. Public
  /// submissions always require the server and are never stored as drafts.
  bool get _canQueueOffline => !widget.publicFlow && _networkUnavailable;

  List<PublicOrganization> _orgResults = const [];
  bool _searchingOrg = false;
  String? _orgError;
  List<BookedDateEvent> _booked = const [];
  bool _loadingBooked = false;

  String _staffMode = 'myself';
  List<CampusUserOption> _campusResults = const [];
  bool _searchingCampus = false;
  CampusUserOption? _selectedCampusUser;

  File? _approvalLetter;

  final _eventName = TextEditingController();
  final _purpose = TextEditingController();
  final _description = TextEditingController();
  final _notes = TextEditingController();
  final _participants = TextEditingController();
  final _contactPerson = TextEditingController();
  final _contactEmail = TextEditingController();
  final _contactPhone = TextEditingController();
  final _organizationName = TextEditingController();
  final _orgSearch = TextEditingController();
  final _campusSearch = TextEditingController();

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

  static const _organizationTypes = <String, String>{
    'SCHOOL': 'School / university',
    'GOVERNMENT': 'Government agency',
    'PRIVATE': 'Private organization',
    'NGO': 'NGO',
    'COMMUNITY': 'Community organization',
    'SPORTS': 'Sports organization',
    'COMPANY': 'Company',
    'INDIVIDUAL': 'Individual',
    'OTHER': 'Other',
  };

  AppUser? get _user => ref.read(authControllerProvider).valueOrNull;
  bool get _staffFlow => !widget.publicFlow && (_user?.isStaff ?? false);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _participants.addListener(_onParticipantsChanged);
    _connectivitySubscription = ref
        .read(connectivityServiceProvider)
        .onlineChanges
        .listen(_onConnectivityChanged);
    _draft = ReservationDraft(
      publicFlow: widget.publicFlow,
      staffFlow: _staffFlow,
    );
    _draft.requesterType = widget.publicFlow
        ? widget.initialRequesterType
        : 'CAMPUS';
    _draft.clientRequestId = const Uuid().v4();
    final user = _user;
    if (user != null && !widget.publicFlow) {
      _draft.requesterType = user.isExternal ? 'EXTERNAL' : 'CAMPUS';
      _draft.organizationName = user.organization;
      _draft.contactPerson = user.displayName;
      _draft.contactEmail = user.email;
      _contactPerson.text = user.displayName;
      _contactEmail.text = user.email;
    }
    if (widget.rebookId != null) {
      _prefillRebook(widget.rebookId!);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _participants.removeListener(_onParticipantsChanged);
    _connectivitySubscription?.cancel();
    _recommendDebouncer.dispose();
    _availabilityDebouncer.dispose();
    _recommendRequests.cancel();
    _availabilityRequests.cancel();
    for (final controller in [
      _eventName,
      _purpose,
      _description,
      _notes,
      _participants,
      _contactPerson,
      _contactEmail,
      _contactPhone,
      _organizationName,
      _orgSearch,
      _campusSearch,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _prefillRebook(int id) async {
    setState(() => _prefilling = true);
    try {
      final reservation = await ref
          .read(reservationRepositoryProvider)
          .detail(id);
      final facility = await ref
          .read(catalogRepositoryProvider)
          .facility(reservation.facilityId);
      if (!mounted) return;
      setState(() {
        _draft
          ..rebookedFromId = reservation.id
          ..facility = facility
          ..eventName = reservation.eventName
          ..eventType = reservation.eventType
          ..purpose = reservation.purpose
          ..description = reservation.description
          ..notes = reservation.notes
          ..expectedParticipants = reservation.expectedParticipants
          ..contactPerson = reservation.contactPerson
          ..contactEmail = reservation.contactEmail
          ..contactPhone = reservation.contactPhone ?? ''
          ..requesterType = reservation.requesterType
          ..organizationName = reservation.organization;
        for (final item in reservation.items) {
          _draft.items[item.equipmentId] = DraftItem(
            equipmentId: item.equipmentId,
            name: item.equipmentName,
            unit: 'unit',
            quantity: item.quantity,
            operator: item.operatorRequested ?? true,
          );
        }
        _eventName.text = reservation.eventName;
        _purpose.text = reservation.purpose;
        _description.text = reservation.description;
        _notes.text = reservation.notes;
        _participants.text = '${reservation.expectedParticipants}';
        _contactPerson.text = reservation.contactPerson;
        _contactEmail.text = reservation.contactEmail;
        _contactPhone.text = reservation.contactPhone ?? '';
        _organizationName.text = reservation.organization;
        _prefilling = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _prefilling = false);
      showErrorSnack(context, error);
    }
  }

  List<String> get _steps {
    if (widget.publicFlow) {
      return ['Requester', 'Facility', 'Schedule', 'Details', 'Review'];
    }
    if (_staffFlow) {
      return ['Requester', 'Facility', 'Schedule', 'Details', 'Review'];
    }
    return ['Facility', 'Schedule', 'Details', 'Review'];
  }

  String get _currentStep => _steps[_step];

  void _syncControllersToDraft() {
    _draft
      ..eventName = _eventName.text.trim()
      ..purpose = _purpose.text.trim()
      ..description = _description.text.trim()
      ..notes = _notes.text.trim()
      ..expectedParticipants = int.tryParse(_participants.text.trim()) ?? 0
      ..contactPerson = _contactPerson.text.trim()
      ..contactEmail = _contactEmail.text.trim()
      ..contactPhone = _contactPhone.text.trim()
      ..organizationName = _organizationName.text.trim();
  }

  void _syncDraftToControllers() {
    _eventName.text = _draft.eventName;
    _purpose.text = _draft.purpose;
    _description.text = _draft.description;
    _notes.text = _draft.notes;
    _participants.text = _draft.expectedParticipants == 0
        ? ''
        : '${_draft.expectedParticipants}';
    _contactPerson.text = _draft.contactPerson;
    _contactEmail.text = _draft.contactEmail;
    _contactPhone.text = _draft.contactPhone;
    _organizationName.text = _draft.organizationName;
  }

  // --- Live recommendation and availability --------------------------------

  bool get _scheduleComplete {
    if (_draft.facility == null || _draft.date == null) return false;
    final start = AppTime.parseTime(_draft.startTime);
    final end = AppTime.parseTime(_draft.endTime);
    return start != null &&
        end != null &&
        end.$1 * 60 + end.$2 > start.$1 * 60 + start.$2;
  }

  /// Participant text is the source of truth for recommendations, so the
  /// recommendation follows every keystroke instead of waiting for Continue.
  void _onParticipantsChanged() {
    final value = int.tryParse(_participants.text.trim()) ?? 0;
    if (value == _draft.expectedParticipants) return;
    _draft.expectedParticipants = value;
    _scheduleRecommendation();
  }

  void _onConnectivityChanged(bool online) {
    if (!mounted) return;
    if (online) {
      // Connectivity returned: cached availability is no longer the best
      // answer, so verify again.
      _scheduleAvailabilityRefresh(immediate: true);
      _scheduleRecommendation(immediate: true);
    } else {
      setState(() {
        _availabilityUnverified = true;
        _availabilityError = null;
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _scheduleComplete) {
      // The form may have been in the background while stock changed.
      _scheduleAvailabilityRefresh(immediate: true);
    }
  }

  bool get _recommendationReady =>
      _draft.facility != null &&
      _draft.eventType.isNotEmpty &&
      _draft.expectedParticipants > 0;

  String get _recommendationSignature => [
    _draft.facility?.id ?? '',
    _draft.eventType,
    _draft.expectedParticipants,
    _draft.dateValue,
    _draft.startTime,
    _draft.endTime,
    _draft.requesterType,
  ].join('|');

  String get _itemSignature {
    final entries = _draft.items.values
        .where((item) => item.quantity > 0)
        .map((item) => '${item.equipmentId}:${item.quantity}:${item.operator}')
        .toList()
      ..sort();
    return entries.join(',');
  }

  String get _availabilitySignature => [
    _draft.facility?.id ?? '',
    _draft.dateValue,
    _draft.startTime,
    _draft.endTime,
    _itemSignature,
  ].join('|');

  void _scheduleRecommendation({bool immediate = false}) {
    _recommendDebouncer.cancel();
    if (!_recommendationReady) {
      _recommendRequests.cancel();
      if (_recommendations != null ||
          _autoAppliedEquipmentIds.isNotEmpty ||
          _recommendationError != null) {
        setState(() {
          _recommendations = null;
          _recommendationError = null;
          _recommendationsLoading = false;
          // Participant count is gone or the facility changed, so a quantity
          // this form added automatically is no longer justified.
          for (final id in _autoAppliedEquipmentIds) {
            _draft.items.remove(id);
          }
          _autoAppliedEquipmentIds.clear();
        });
      }
      return;
    }
    if (immediate) {
      unawaited(_recommend());
      return;
    }
    _recommendDebouncer.schedule(() => _recommend());
  }

  /// Merges a new recommendation into the draft without overwriting values
  /// the requester typed.
  void _applyRecommendations(RecommendationBundle bundle) {
    final recommendedIds = <int>{};
    for (final recommendation in bundle.recommendations) {
      recommendedIds.add(recommendation.equipmentId);
      if (recommendation.recommended <= 0) continue;
      if (_manualEquipmentIds.contains(recommendation.equipmentId)) continue;
      final existing = _draft.items[recommendation.equipmentId];
      if (existing != null &&
          !_autoAppliedEquipmentIds.contains(recommendation.equipmentId)) {
        continue; // The requester added this item themselves.
      }
      _draft.items[recommendation.equipmentId] = DraftItem(
        equipmentId: recommendation.equipmentId,
        name: recommendation.name,
        unit: existing?.unit ?? 'unit',
        quantity: recommendation.recommended,
        operator: existing?.operator ?? false,
      );
      _autoAppliedEquipmentIds.add(recommendation.equipmentId);
    }
    for (final id in _autoAppliedEquipmentIds.toList()) {
      if (recommendedIds.contains(id)) continue;
      _draft.items.remove(id);
      _autoAppliedEquipmentIds.remove(id);
    }
  }

  void _scheduleAvailabilityRefresh({bool immediate = false}) {
    _availabilityDebouncer.cancel();
    _availabilityRequests.cancel();
    if (!_scheduleComplete) {
      if (_availability != null || !_availabilityUnverified) {
        setState(() {
          _availability = null;
          _availabilityError = null;
          _availabilityLoading = false;
          _availabilityUnverified = true;
        });
      }
      return;
    }
    // Until the new answer arrives, the previous one is no longer confirmed.
    if (!_availabilityUnverified) {
      setState(() {
        _availabilityUnverified = true;
        _availabilityError = null;
      });
    }
    if (immediate) {
      unawaited(_checkAvailability());
      return;
    }
    _availabilityDebouncer.schedule(() => _checkAvailability());
  }

  /// A fresh server value for one resource from the latest check, if the
  /// check covers the current schedule.
  AvailabilityItem? _liveItemFor(int equipmentId) {
    final report = _availability;
    if (report == null) return null;
    return report.items
        .where((item) => item.equipmentId == equipmentId)
        .firstOrNull;
  }

  AvailabilityStatus get _availabilityStatus => describeAvailability(
    scheduleComplete: _scheduleComplete,
    checking: _checking || _availabilityLoading,
    // An unverified answer stays unverified until a check succeeds, even when
    // an older report is still in memory.
    offline: _networkUnavailable || _availabilityUnverified,
    error: _availabilityError,
    report: _availability,
    verifiedAt: _availabilityVerifiedAt,
  );

  bool _validPhone(String raw) {
    final phone = raw.replaceAll(RegExp(r'[\s\-()]'), '');
    return RegExp(r'^(09\d{9}|\+639\d{9}|639\d{9})$').hasMatch(phone);
  }

  bool _validateRequesterStep() {
    _syncControllersToDraft();
    if (widget.publicFlow) {
      if (_draft.requesterType == 'CAMPUS' && _draft.organizationId == null) {
        _snackError('Select your college, office or unit.');
        return false;
      }
      if (_draft.requesterType == 'EXTERNAL') {
        if (_draft.organizationName.isEmpty) {
          _snackError('Enter the organization name.');
          return false;
        }
        if (_draft.organizationType.isEmpty) {
          _snackError('Select the organization type.');
          return false;
        }
      }
      if (_draft.contactPerson.isEmpty) {
        _snackError('Enter the contact person.');
        return false;
      }
      if (!_draft.contactEmail.contains('@') ||
          !_draft.contactEmail.contains('.')) {
        _snackError('Enter a valid contact email.');
        return false;
      }
      if (!_validPhone(_draft.contactPhone)) {
        _snackError('Enter a valid Philippine mobile number (09… or +639…).');
        return false;
      }
    }
    if (_staffFlow) {
      if (_staffMode == 'campus' && _draft.requesterId == null) {
        _snackError('Select the campus user to reserve for.');
        return false;
      }
      if (_staffMode == 'external') {
        if (_draft.organizationName.isEmpty ||
            _draft.organizationType.isEmpty ||
            _draft.contactPerson.isEmpty) {
          _snackError(
            'Organization name, type and contact person are required.',
          );
          return false;
        }
      }
    }
    return true;
  }

  bool _validateFacilityStep() {
    if (_draft.facility == null) {
      _snackError('Select a facility.');
      return false;
    }
    return true;
  }

  bool _validateScheduleStep() {
    if (_draft.date == null) {
      _snackError('Select an event date.');
      return false;
    }
    if (_draft.startTime.isEmpty || _draft.endTime.isEmpty) {
      _snackError('Select a start and end time.');
      return false;
    }
    final start = AppTime.parseTime(_draft.startTime);
    final end = AppTime.parseTime(_draft.endTime);
    if (start == null || end == null) {
      _snackError('Select valid start and end times.');
      return false;
    }
    if (end.$1 * 60 + end.$2 <= start.$1 * 60 + start.$2) {
      _snackError('End time must be after the start time.');
      return false;
    }
    if (start.$1 < 8) {
      _snackError('Reservations cannot start before 8:00 AM.');
      return false;
    }
    final today = DateTime.now();
    final picked = _draft.date!;
    final dateOnly = DateTime(picked.year, picked.month, picked.day);
    final todayOnly = DateTime(today.year, today.month, today.day);
    if (dateOnly.isBefore(todayOnly)) {
      _snackError('The event date cannot be in the past.');
      return false;
    }
    if (dateOnly == todayOnly) {
      final startAt = DateTime(
        picked.year,
        picked.month,
        picked.day,
        start.$1,
        start.$2,
      );
      if (!startAt.isAfter(today)) {
        _snackError('For a same-day reservation, choose a future start time.');
        return false;
      }
    }
    return true;
  }

  bool _validateDetailsStep() {
    _syncControllersToDraft();
    if (_draft.eventName.isEmpty) {
      _snackError('Enter the event name.');
      return false;
    }
    if (_draft.eventType.isEmpty) {
      _snackError('Select an event type.');
      return false;
    }
    if (_draft.purpose.isEmpty) {
      _snackError('Enter the event purpose.');
      return false;
    }
    if (_draft.expectedParticipants < 1) {
      _snackError('Expected participants must be at least 1.');
      return false;
    }
    if (_draft.contactPerson.isEmpty || _draft.contactEmail.isEmpty) {
      _snackError('Contact person and contact email are required.');
      return false;
    }
    if (_draft.contactEmail.contains('@') == false) {
      _snackError('Enter a valid contact email.');
      return false;
    }
    if (_draft.contactPhone.isNotEmpty && !_validPhone(_draft.contactPhone)) {
      _snackError('Enter a valid Philippine mobile number or leave it blank.');
      return false;
    }
    final facility = _draft.facility;
    if (facility != null &&
        widget.publicFlow &&
        _draft.expectedParticipants > facility.capacity &&
        facility.capacity > 0) {
      _snackError(
        'Participants exceed the facility capacity of ${facility.capacity}.',
      );
      return false;
    }
    for (final item in _draft.items.values) {
      if (item.quantity > 0 && item.quantity > 9999) {
        _snackError('Check the requested quantities.');
        return false;
      }
    }
    return true;
  }

  void _snackError(String message) {
    if (mounted) showInfoSnack(context, message, error: true);
  }

  Future<void> _next() async {
    FocusScope.of(context).unfocus();
    if (_submitting || _checking) return;
    final step = _currentStep;
    if (step == 'Requester' && !_validateRequesterStep()) return;
    if (step == 'Facility' && !_validateFacilityStep()) return;
    if (step == 'Schedule') {
      if (!_validateScheduleStep()) return;
      final ok = await _checkAvailability(showDialogOnConflict: true);
      if (!ok && !_canQueueOffline) return;
      setState(() => _step++);
      await _loadBookedDates();
      return;
    }
    if (step == 'Details') {
      if (!_validateDetailsStep()) return;
      final ok = await _checkAvailability(showDialogOnConflict: true);
      if (!ok && !_canQueueOffline) return;
      setState(() => _step++);
      return;
    }
    if (step == 'Review') {
      await _submit();
      return;
    }
    setState(() => _step++);
    if (_currentStep == 'Facility') {
      // Default contact values are already synced from the account.
    }
    if (_currentStep == 'Schedule') {
      _loadBookedDates();
    }
    if (_currentStep == 'Details') {
      _syncDraftToControllers();
      _scheduleRecommendation(immediate: true);
    }
  }

  void _back() {
    if (_step == 0) {
      context.pop();
      return;
    }
    setState(() => _step--);
    if (_currentStep == 'Details' || _currentStep == 'Schedule') {
      // Returning to the form may bring back stock that changed meanwhile.
      _scheduleAvailabilityRefresh(immediate: true);
      _scheduleRecommendation(immediate: true);
    }
  }

  Future<bool> _checkAvailability({bool showDialogOnConflict = false}) async {
    if (!_scheduleComplete) {
      if (mounted) {
        setState(() {
          _availability = null;
          _availabilityError = null;
          _availabilityUnverified = true;
        });
      }
      return false;
    }
    final signature = _availabilitySignature;
    final token = _availabilityRequests.begin();
    setState(() {
      _checking = true;
      _availabilityLoading = true;
      _availabilityError = null;
    });
    try {
      final payload = _draft.toAvailabilityPayload();
      final check = widget.publicFlow
          ? await ref.read(publicRepositoryProvider).checkAvailability(payload)
          : await ref
                .read(reservationRepositoryProvider)
                .checkAvailability(payload);
      if (!mounted || !_availabilityRequests.isCurrent(token)) return false;
      // A newer schedule or selection already exists, so this answer is old.
      if (signature != _availabilitySignature) return false;
      setState(() {
        _availability = check;
        _availabilityVerifiedAt = DateTime.now();
        _availabilityUnverified = false;
        _networkUnavailable = false;
      });
      if (!check.ok) {
        if (showDialogOnConflict) await _showConflict(check);
        return false;
      }
      return true;
    } on ApiException catch (error) {
      if (!mounted || !_availabilityRequests.isCurrent(token)) return false;
      if (error.isConflict && error.data != null) {
        final report = AvailabilityCheck.fromConflict(error.data!);
        setState(() {
          _availability = report;
          _availabilityVerifiedAt = DateTime.now();
          _availabilityUnverified = false;
          _networkUnavailable = false;
        });
        if (showDialogOnConflict) await _showConflict(report);
      } else {
        setState(() {
          _networkUnavailable = error.isNetwork || error.status >= 500;
          _availabilityUnverified = true;
          _availabilityError = error.message;
        });
        if (_canQueueOffline) {
          showInfoSnack(
            context,
            'You are offline. Availability cannot be verified now. This '
            'request will be saved on this device and checked by the server '
            'when it syncs.',
          );
        } else if (showDialogOnConflict) {
          showInfoSnack(context, error.message, error: true);
        }
      }
      return false;
    } catch (error) {
      if (!mounted || !_availabilityRequests.isCurrent(token)) return false;
      setState(() {
        _availabilityError = '$error';
        _availabilityUnverified = true;
      });
      if (mounted) showErrorSnack(context, error);
      return false;
    } finally {
      if (mounted && _availabilityRequests.isCurrent(token)) {
        setState(() {
          _checking = false;
          _availabilityLoading = false;
        });
      }
    }
  }

  Future<void> _showConflict(AvailabilityCheck report) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Schedule unavailable'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                report.message.isNotEmpty
                    ? report.message
                    : 'The facility or resources are not available for this schedule.',
              ),
              const SizedBox(height: 12),
              for (final problem in report.problems)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.error_outline,
                        size: 16,
                        color: Colors.red,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          problem.message,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ),
              if (report.alternatives.isNotEmpty) ...[
                const SizedBox(height: 12),
                const Text(
                  'Available alternatives',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 6),
                for (final slot in report.alternatives)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: OutlinedButton(
                      onPressed: () {
                        setState(() {
                          _draft
                            ..date = AppTime.parseDate(slot.date)
                            ..startTime = slot.startTime
                            ..endTime = slot.endTime;
                          _availability = null;
                          _availabilityUnverified = true;
                        });
                        _scheduleRecommendation(immediate: true);
                        _scheduleAvailabilityRefresh(immediate: true);
                        Navigator.pop(dialogContext);
                      },
                      child: Text(
                        '${AppTime.dateLong(slot.date)} • '
                        '${AppTime.time12(slot.startTime)} – '
                        '${AppTime.time12(slot.endTime)}',
                        style: const TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Change schedule'),
          ),
        ],
      ),
    );
  }

  Future<void> _loadBookedDates() async {
    final facility = _draft.facility;
    if (facility == null) return;
    setState(() => _loadingBooked = true);
    try {
      final now = DateTime.now();
      final list = await ref
          .read(publicRepositoryProvider)
          .bookedDates(
            facilityId: facility.id,
            start: AppTime.apiDate(now),
            end: AppTime.apiDate(now.add(const Duration(days: 29))),
          );
      if (mounted) setState(() => _booked = list);
    } catch (_) {
      // Booked-date visibility is informational; availability remains the
      // authority at the next step.
    } finally {
      if (mounted) setState(() => _loadingBooked = false);
    }
  }

  Future<void> _recommend() async {
    _syncControllersToDraft();
    if (!_recommendationReady) {
      _snackError('Choose an event type and participant count first.');
      return;
    }
    final signature = _recommendationSignature;
    final quantitySignature = _itemSignature;
    final token = _recommendRequests.begin();
    setState(() {
      _recommendationsLoading = true;
      _recommendationError = null;
    });
    try {
      final bundle = widget.publicFlow
          ? await ref
                .read(publicRepositoryProvider)
                .recommendations(_draft.toRecommendationPayload())
          : await ref
                .read(reservationRepositoryProvider)
                .recommendations(_draft.toRecommendationPayload());
      if (!mounted || !_recommendRequests.isCurrent(token)) return;
      if (signature != _recommendationSignature) return;
      setState(() {
        _recommendations = bundle;
        _recommendationsLoading = false;
        _applyRecommendations(bundle);
      });
      // Only changed quantities need the availability endpoint to run again.
      if (_itemSignature != quantitySignature) {
        _scheduleAvailabilityRefresh();
      }
    } on ApiException catch (error) {
      if (!mounted || !_recommendRequests.isCurrent(token)) return;
      setState(() {
        _recommendations = null;
        _recommendationError = error.message;
        _recommendationsLoading = false;
      });
    } catch (error) {
      if (!mounted || !_recommendRequests.isCurrent(token)) return;
      setState(() {
        _recommendations = null;
        _recommendationError = '$error';
        _recommendationsLoading = false;
      });
    }
  }

  /// Manual quantity change: stop auto-applying for this item and refresh the
  /// availability that the new request needs.
  void _onQuantityChanged(
    FacilityResource resource,
    int quantity,
    bool operator,
  ) {
    setState(() {
      _manualEquipmentIds.add(resource.equipmentId);
      _autoAppliedEquipmentIds.remove(resource.equipmentId);
      if (quantity <= 0) {
        _draft.items.remove(resource.equipmentId);
      } else {
        _draft.items[resource.equipmentId] = DraftItem(
          equipmentId: resource.equipmentId,
          name: resource.name,
          unit: resource.unit,
          quantity: quantity,
          operator: operator,
        );
      }
    });
    _scheduleAvailabilityRefresh();
  }

  Future<void> _pickApprovalLetter() async {
    final picked = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      imageQuality: 88,
      maxWidth: 2400,
    );
    if (picked == null) return;
    final file = File(picked.path);
    if (await file.length() > 5 * 1024 * 1024) {
      _snackError('The approval letter image must be 5 MB or smaller.');
      return;
    }
    final extension = picked.path.split('.').last.toLowerCase();
    if (!const ['jpg', 'jpeg', 'png', 'webp'].contains(extension)) {
      _snackError('Use a JPG, PNG or WEBP image.');
      return;
    }
    setState(() => _approvalLetter = file);
  }

  Future<void> _submit() async {
    if (!_validateDetailsStep()) return;
    if (!_networkUnavailable) {
      final ok = await _checkAvailability(showDialogOnConflict: true);
      if (!ok && !_canQueueOffline) {
        // Equipment conflicts are fixed on the details step (quantities);
        // schedule conflicts on the schedule step.
        final equipmentConflict = _availability?.problems.any(
              (problem) => problem.type == 'equipment',
            ) ??
            false;
        setState(() {
          _step = _steps.indexOf(
            equipmentConflict ? 'Details' : 'Schedule',
          );
        });
        return;
      }
    }
    setState(() => _submitting = true);
    try {
      if (widget.publicFlow) {
        final result = await ref
            .read(publicRepositoryProvider)
            .submit(
              _draft.toCreatePayload(),
              approvalLetter: _draft.requesterType == 'EXTERNAL'
                  ? null
                  : _approvalLetter,
            );
        if (!mounted) return;
        setState(() {
          _publicSuccess = result;
          _submitting = false;
        });
        return;
      }

      if (_canQueueOffline) {
        await _queueOffline();
        return;
      }

      final payload = _draft.toCreatePayload();
      try {
        final created = await ref
            .read(reservationRepositoryProvider)
            .createReservation(payload, approvalLetter: _approvalLetter);
        if (!mounted) return;
        ref.invalidate(reservationsProvider);
        ref.invalidate(dashboardProvider);
        setState(() {
          _created = created;
          _submitting = false;
        });
      } on ApiException catch (error) {
        final offline = error.isNetwork || error.status >= 500;
        if (!offline) {
          // The server is the final authority: a 400/409 conflict means the
          // earlier availability changed. Show the new numbers and let the
          // requester adjust instead of pretending the request succeeded.
          if (error.isConflict && error.data != null) {
            final report = AvailabilityCheck.fromConflict(error.data!);
            if (!mounted) return;
            setState(() {
              _availability = report;
              _availabilityVerifiedAt = DateTime.now();
              _availabilityUnverified = false;
              _step = _steps.indexOf('Details');
            });
            await _showConflict(report);
            return;
          }
          rethrow;
        }
        await _queueOffline();
      }
    } on ApiException catch (error) {
      if (!mounted) return;
      if (error.availability.isNotEmpty) {
        final report = AvailabilityCheck.fromConflict(error.data!);
        setState(() {
          _availability = report;
          _availabilityVerifiedAt = DateTime.now();
          _availabilityUnverified = false;
          _step = _steps.indexOf('Details');
        });
        await _showConflict(report);
        return;
      }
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

  Future<void> _queueOffline() async {
    if (_approvalLetter != null) {
      throw ApiException(
        status: 0,
        message:
            'The approval letter cannot be queued offline. Reconnect and '
            'submit again, or remove the attachment.',
      );
    }
    await ref
        .read(syncControllerProvider.notifier)
        .queueReservation(_draft.toCreatePayload(offlineQueued: true));
    if (!mounted) return;
    ref.invalidate(reservationsProvider);
    setState(() {
      _queued = true;
      _submitting = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_prefilling) {
      return const Scaffold(body: LoadingView(label: 'Loading reservation…'));
    }
    if (_publicSuccess != null) {
      return _Confirmation(
        title: 'Reservation submitted',
        reference: _publicSuccess!.reference,
        message:
            'Your request is pending GSU review. Keep the reference number to '
            'track, edit or request a new schedule.',
        onTrack: () => context.go('/track/${_publicSuccess!.reference}'),
        onDone: () => context.go('/'),
      );
    }
    if (_created != null) {
      return _Confirmation(
        title: 'Reservation submitted',
        reference: _created!.reference,
        message:
            'Your request is pending GSU review. You can follow its status in '
            'your reservation list.',
        onTrack: () => context.go('/reservations/${_created!.id}'),
        onDone: () => context.go('/reservations'),
      );
    }
    if (_queued) {
      return _Confirmation(
        title: 'Saved offline',
        reference: 'Queued',
        message:
            'The reservation is saved on this device and will be submitted '
            'automatically when the server is reachable. It cannot be approved '
            'until it is synchronized and revalidated.',
        onTrack: () => context.go('/offline'),
        onDone: () => context.go('/dashboard'),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.rebookId != null ? 'Request new schedule' : 'New reservation',
        ),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: _back,
        ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            _StepHeader(steps: _steps, current: _step),
            if (_checking) const LinearProgressIndicator(minHeight: 2),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 24),
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  child: KeyedSubtree(
                    key: ValueKey(_currentStep),
                    child: _buildStep(),
                  ),
                ),
              ),
            ),
            if (!_checking)
              Container(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
                decoration: BoxDecoration(
                  color: Colors.white,
                  border: Border(
                    top: BorderSide(
                      color: Colors.black.withValues(alpha: 0.06),
                    ),
                  ),
                ),
                child: Row(
                  children: [
                    if (_step > 0)
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _submitting ? null : _back,
                          child: const Text('Back'),
                        ),
                      ),
                    if (_step > 0) const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: FilledButton(
                        onPressed: _submitting ? null : _next,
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
                                _currentStep == 'Review'
                                    ? (_canQueueOffline
                                          ? 'Save on this device'
                                          : 'Submit reservation')
                                    : 'Continue',
                              ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildStep() {
    switch (_currentStep) {
      case 'Requester':
        return _requesterStep();
      case 'Facility':
        return _facilityStep();
      case 'Schedule':
        return _scheduleStep();
      case 'Details':
        return _detailsStep();
      case 'Review':
        return _reviewStep();
      default:
        return const SizedBox.shrink();
    }
  }

  // --- Requirement step ----------------------------------------------------

  Widget _requesterStep() {
    if (widget.publicFlow) return _publicRequesterStep();
    return _staffRequesterStep();
  }

  Widget _publicRequesterStep() {
    final internalOrganizations = ref.watch(
      defaultInternalOrganizationsProvider,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(
              value: 'CAMPUS',
              label: Text('NORSU office'),
              icon: Icon(Icons.school_outlined),
            ),
            ButtonSegment(
              value: 'EXTERNAL',
              label: Text('External org'),
              icon: Icon(Icons.apartment_outlined),
            ),
          ],
          selected: {_draft.requesterType},
          onSelectionChanged: (selection) {
            setState(() {
              _draft.requesterType = selection.first;
              _draft.organizationId = null;
              _draft.organizationName = '';
              _draft.organizationType = '';
              _organizationName.text = '';
            });
          },
        ),
        const SizedBox(height: 14),
        SectionCard(
          title: _draft.requesterType == 'CAMPUS'
              ? 'NORSU college / office'
              : 'External organization',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_draft.requesterType == 'CAMPUS')
                internalOrganizations.when(
                  loading: () => const LinearProgressIndicator(),
                  error: (error, _) => ErrorView(
                    message: '$error',
                    onRetry: () =>
                        ref.invalidate(defaultInternalOrganizationsProvider),
                  ),
                  data: (organizations) => DropdownButtonFormField<int>(
                    initialValue: _draft.organizationId,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'College / office / unit',
                    ),
                    items: organizations
                        .map(
                          (org) => DropdownMenuItem(
                            value: org.id,
                            child: Text(
                              org.displayName,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (value) => setState(() {
                      _draft.organizationId = value;
                      final match = organizations
                          .where((org) => org.id == value)
                          .firstOrNull;
                      _draft.organizationName = match?.name ?? '';
                      _organizationName.text = match?.name ?? '';
                    }),
                  ),
                )
              else ...[
                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _orgSearch,
                        decoration: const InputDecoration(
                          labelText: 'Search existing organizations',
                          hintText: 'Type a name',
                        ),
                        onFieldSubmitted: (_) => _searchExternalOrganizations(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      onPressed: _searchingOrg
                          ? null
                          : _searchExternalOrganizations,
                      icon: _searchingOrg
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.search),
                    ),
                  ],
                ),
                if (_orgError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      _orgError!,
                      style: const TextStyle(color: Colors.red, fontSize: 12),
                    ),
                  ),
                if (_orgResults.isNotEmpty)
                  Container(
                    margin: const EdgeInsets.only(top: 8),
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.black12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      children: [
                        for (final org in _orgResults)
                          ListTile(
                            dense: true,
                            title: Text(org.name),
                            subtitle: Text(org.organizationTypeLabel),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => _selectPublicOrganization(org),
                          ),
                      ],
                    ),
                  ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _organizationName,
                  decoration: const InputDecoration(
                    labelText: 'Organization name',
                  ),
                  onChanged: (value) => _draft.organizationName = value.trim(),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _draft.organizationType.isEmpty
                      ? null
                      : _draft.organizationType,
                  decoration: const InputDecoration(
                    labelText: 'Organization type',
                  ),
                  items: _organizationTypes.entries
                      .map(
                        (entry) => DropdownMenuItem(
                          value: entry.key,
                          child: Text(entry.value),
                        ),
                      )
                      .toList(),
                  onChanged: (value) =>
                      setState(() => _draft.organizationType = value ?? ''),
                ),
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text(
                    'Selecting an existing record fills its name; a new name is '
                    'registered automatically for review.',
                    style: TextStyle(fontSize: 11.5, color: Colors.grey),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        SectionCard(
          title: 'Contact person',
          child: Column(
            children: [
              TextFormField(
                controller: _contactPerson,
                decoration: const InputDecoration(labelText: 'Full name'),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _contactEmail,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(
                  labelText: 'Email address',
                  helperText: 'Used for OTP verification and updates.',
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _contactPhone,
                keyboardType: TextInputType.phone,
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9+\s\-()]')),
                ],
                decoration: const InputDecoration(
                  labelText: 'Mobile number',
                  hintText: '09XXXXXXXXX',
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        TextButton.icon(
          onPressed: _lookupBooker,
          icon: const Icon(Icons.history),
          label: const Text('Returning booker? Look up your saved details'),
        ),
      ],
    );
  }

  Future<void> _lookupBooker() async {
    final details = await context.push<Map<String, dynamic>>('/booker-lookup');
    if (details == null || !mounted) return;
    setState(() {
      _draft.bookerSession = details['session']?.toString();
      final values = jsonMap(details['details']);
      _draft.organizationId = jsonIntOrNull(values['organization_id']);
      _draft.organizationName = jsonString(values['organization_name']);
      _organizationName.text = _draft.organizationName;
      _draft.requesterType = 'EXTERNAL';
      _draft.organizationType = _reservationOrgType(
        jsonString(values['organization_type']),
      );
      _draft.contactPerson = jsonString(values['contact_person']);
      _draft.contactEmail = jsonString(values['contact_email']);
      _draft.contactPhone = jsonString(values['contact_phone']);
      _contactPerson.text = _draft.contactPerson;
      _contactEmail.text = _draft.contactEmail;
      _contactPhone.text = _draft.contactPhone;
    });
    showInfoSnack(context, 'Saved booker details loaded.');
  }

  Future<void> _searchExternalOrganizations() async {
    final search = _orgSearch.text.trim();
    if (search.length < 2) {
      _snackError('Type at least 2 characters to search.');
      return;
    }
    setState(() {
      _searchingOrg = true;
      _orgError = null;
    });
    try {
      final results = await ref
          .read(publicRepositoryProvider)
          .searchOrganizations(search);
      if (mounted) setState(() => _orgResults = results);
    } on ApiException catch (error) {
      if (mounted) setState(() => _orgError = error.message);
    } finally {
      if (mounted) setState(() => _searchingOrg = false);
    }
  }

  void _selectPublicOrganization(PublicOrganization org) {
    setState(() {
      _draft.organizationId = org.id;
      _draft.organizationName = org.name;
      _draft.organizationType = _reservationOrgType(org.organizationType);
      _organizationName.text = org.name;
      _orgResults = const [];
      _orgSearch.text = org.name;
    });
  }

  String _reservationOrgType(String externalType) {
    return switch (externalType) {
      'GOVERNMENT_AGENCY' => 'GOVERNMENT',
      'PRIVATE_ORGANIZATION' => 'PRIVATE',
      'COMMUNITY_ORGANIZATION' => 'COMMUNITY',
      'SCHOOL_UNIVERSITY' => 'SCHOOL',
      'NGO' => 'NGO',
      _ => 'OTHER',
    };
  }

  Widget _staffRequesterStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'myself', label: Text('Myself')),
            ButtonSegment(value: 'campus', label: Text('Campus user')),
            ButtonSegment(value: 'external', label: Text('External org')),
          ],
          selected: {_staffMode},
          onSelectionChanged: (selection) {
            setState(() {
              _staffMode = selection.first;
              _draft.requesterId = null;
              _selectedCampusUser = null;
              _draft.requesterType = _staffMode == 'external'
                  ? 'EXTERNAL'
                  : 'CAMPUS';
              if (_staffMode == 'myself') {
                final user = _user;
                _draft.organizationName = user?.organization ?? '';
                _draft.contactPerson = user?.displayName ?? '';
                _draft.contactEmail = user?.email ?? '';
                _contactPerson.text = _draft.contactPerson;
                _contactEmail.text = _draft.contactEmail;
              }
            });
          },
        ),
        const SizedBox(height: 14),
        if (_staffMode == 'myself')
          SectionCard(
            child: InfoRow(
              label: 'Requester',
              value:
                  '${_user?.displayName ?? ''}${_draft.organizationName.isEmpty ? '' : ' • ${_draft.organizationName}'}',
              emphasis: true,
            ),
          ),
        if (_staffMode == 'campus') ...[
          SectionCard(
            title: 'Reserve for a campus user',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _campusSearch,
                        decoration: const InputDecoration(
                          labelText: 'Search name or username',
                        ),
                        onSubmitted: (_) => _searchCampusUsers(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      onPressed: _searchingCampus ? null : _searchCampusUsers,
                      icon: _searchingCampus
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.search),
                    ),
                  ],
                ),
                if (_selectedCampusUser != null)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.person),
                    title: Text(_selectedCampusUser!.displayName),
                    subtitle: Text(
                      '${_selectedCampusUser!.organization} • ${_selectedCampusUser!.username}',
                    ),
                    trailing: const Icon(
                      Icons.check_circle,
                      color: AppTheme.brand,
                    ),
                  ),
                for (final option in _campusResults)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(option.displayName),
                    subtitle: Text('${option.organization} • ${option.email}'),
                    onTap: () => setState(() {
                      _selectedCampusUser = option;
                      _draft.requesterId = option.id;
                      _draft.requesterLabel = option.displayName;
                      _draft.organizationName = option.organization;
                      _draft.contactPerson = option.displayName;
                      _draft.contactEmail = option.email;
                      _contactPerson.text = option.displayName;
                      _contactEmail.text = option.email;
                      _campusResults = const [];
                    }),
                  ),
              ],
            ),
          ),
        ],
        if (_staffMode == 'external')
          SectionCard(
            title: 'External organization',
            child: Column(
              children: [
                TextFormField(
                  controller: _organizationName,
                  decoration: const InputDecoration(
                    labelText: 'Organization name',
                  ),
                  onChanged: (value) => _draft.organizationName = value.trim(),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _draft.organizationType.isEmpty
                      ? null
                      : _draft.organizationType,
                  decoration: const InputDecoration(
                    labelText: 'Organization type',
                  ),
                  items: _organizationTypes.entries
                      .map(
                        (entry) => DropdownMenuItem(
                          value: entry.key,
                          child: Text(entry.value),
                        ),
                      )
                      .toList(),
                  onChanged: (value) =>
                      setState(() => _draft.organizationType = value ?? ''),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _contactPerson,
                  decoration: const InputDecoration(
                    labelText: 'Contact person',
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _contactEmail,
                  decoration: const InputDecoration(labelText: 'Contact email'),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _contactPhone,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'Contact mobile',
                  ),
                ),
              ],
            ),
          ),
        if (_staffMode != 'external')
          const Padding(
            padding: EdgeInsets.only(top: 10),
            child: Text(
              'The requester organization and contact details are resolved by the '
              'server from the selected account.',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ),
      ],
    );
  }

  Future<void> _searchCampusUsers() async {
    final search = _campusSearch.text.trim();
    if (search.length < 2) {
      _snackError('Type at least 2 characters to search.');
      return;
    }
    setState(() => _searchingCampus = true);
    try {
      final results = await ref
          .read(reservationRepositoryProvider)
          .campusUsers(search);
      if (mounted) setState(() => _campusResults = results);
    } catch (error) {
      if (mounted) showErrorSnack(context, error);
    } finally {
      if (mounted) setState(() => _searchingCampus = false);
    }
  }

  // --- Facility step -------------------------------------------------------

  Widget _facilityStep() {
    final provider = widget.publicFlow
        ? availablePublicCatalogProvider
        : facilitiesProvider;
    final facilities = ref.watch(provider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Choose the venue for your event. Only operational, active facilities '
          'are listed.',
          style: TextStyle(fontSize: 13),
        ),
        const SizedBox(height: 12),
        facilities.when(
          loading: () => const Padding(
            padding: EdgeInsets.symmetric(vertical: 50),
            child: LoadingView(label: 'Loading facilities…'),
          ),
          error: (error, _) => ErrorView(
            message: '$error',
            onRetry: () => ref.invalidate(provider),
          ),
          data: (list) => Column(
            children: [
              for (final facility in list)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _FacilityTile(
                    facility: facility,
                    selected: _draft.facility?.id == facility.id,
                    onTap: () {
                      setState(() {
                        _draft.facility = facility;
                        _draft.items.clear();
                        _availability = null;
                        _availabilityError = null;
                        _availabilityUnverified = true;
                        _recommendations = null;
                                      _recommendationError = null;
                        _manualEquipmentIds.clear();
                        _autoAppliedEquipmentIds.clear();
                      });
                      _scheduleRecommendation();
                      _scheduleAvailabilityRefresh();
                    },
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  // --- Schedule step -------------------------------------------------------

  Widget _scheduleStep() {
    final facility = _draft.facility;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionCard(
          title: facility?.name ?? 'Schedule',
          child: Column(
            children: [
              if (facility != null)
                InfoRow(
                  label: 'Capacity',
                  value: '${facility.capacity} people',
                ),
              if (facility != null && _draft.date != null)
                InfoRow(
                  label: 'Operating hours',
                  value: facility.hoursFor(_draft.date!) ?? 'Not published',
                ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _pickDate,
                icon: const Icon(Icons.calendar_month),
                label: Text(
                  _draft.date == null
                      ? 'Select event date'
                      : AppTime.dateLong(_draft.dateValue),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _pickTime(start: true),
                      icon: const Icon(Icons.schedule),
                      label: Text(
                        _draft.startTime.isEmpty
                            ? 'Start time'
                            : AppTime.time12(_draft.startTime),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _pickTime(start: false),
                      icon: const Icon(Icons.schedule_outlined),
                      label: Text(
                        _draft.endTime.isEmpty
                            ? 'End time'
                            : AppTime.time12(_draft.endTime),
                      ),
                    ),
                  ),
                ],
              ),
              if (_draft.startTime.isNotEmpty && _draft.endTime.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    'Duration: ${AppTime.durationLabel(_draft.startTime, _draft.endTime)}',
                    style: const TextStyle(fontSize: 12.5),
                  ),
                ),
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'Reservations start no earlier than 8:00 AM. Same-day requests '
                  'must start in the future.',
                  style: TextStyle(fontSize: 11.5, color: Colors.grey),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SectionCard(
          title: 'Upcoming scheduled events',
          trailing: _loadingBooked
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : null,
          child: _booked.isEmpty
              ? const Text(
                  'No scheduled events in the next 30 days. This list is for '
                  'visibility; confirmed availability is checked by the server.',
                  style: TextStyle(fontSize: 12.5, color: Colors.grey),
                )
              : Column(
                  children: [
                    for (final event in _booked.take(8))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    event.eventName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 13,
                                    ),
                                  ),
                                  Text(
                                    '${AppTime.dateShort(event.date)} • '
                                    '${AppTime.time12(event.startTime)} – '
                                    '${AppTime.time12(event.endTime)}',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: Colors.grey.shade600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            StatusChip(
                              status: event.status,
                              label: event.statusLabel,
                            ),
                          ],
                        ),
                      ),
                    if (_booked.length > 8)
                      Text(
                        '+${_booked.length - 8} more events',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: Colors.grey,
                        ),
                      ),
                  ],
                ),
        ),
        if (_scheduleComplete) ...[
          const SizedBox(height: 12),
          _AvailabilityCard(
            report: _availability,
            status: _availabilityStatus,
          ),
        ],
      ],
    );
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final selected = await showDatePicker(
      context: context,
      initialDate: _draft.date ?? now,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: now.add(const Duration(days: 730)),
      helpText: 'Select event date',
    );
    if (selected == null) return;
    setState(() {
      _draft.date = selected;
      _availability = null;
      _availabilityUnverified = true;
      _booked = const [];
    });
    _scheduleRecommendation();
    _scheduleAvailabilityRefresh();
    await _loadBookedDates();
  }

  Future<void> _pickTime({required bool start}) async {
    final parsed = AppTime.parseTime(start ? _draft.startTime : _draft.endTime);
    final initial = TimeOfDay(
      hour: parsed == null ? (start ? 8 : 10) : parsed.$1,
      minute: parsed == null ? 0 : parsed.$2,
    );
    final picked = await showTimePicker(
      context: context,
      initialTime: initial,
      helpText: start ? 'Start time' : 'End time',
    );
    if (picked == null) return;
    if (start && picked.hour < 8) {
      _snackError('Start time cannot be earlier than 8:00 AM.');
      return;
    }
    setState(() {
      final value = AppTime.apiTime(picked.hour, picked.minute);
      if (start) {
        _draft.startTime = value;
        final end = AppTime.parseTime(_draft.endTime);
        if (end == null ||
            end.$1 * 60 + end.$2 <= picked.hour * 60 + picked.minute) {
          final endHour = (picked.hour + 2).clamp(0, 23);
          _draft.endTime = AppTime.apiTime(endHour, picked.minute);
        }
      } else {
        _draft.endTime = value;
      }
      _availability = null;
      _availabilityUnverified = true;
    });
    _scheduleRecommendation();
    _scheduleAvailabilityRefresh();
  }

  // --- Details step --------------------------------------------------------

  Widget _detailsStep() {
    final facility = _draft.facility;
    final resources = facility == null
        ? const AsyncValue<List<FacilityResource>>.loading()
        : ref.watch(
            facilityResourcesProvider(
              ResourceQuery(
                facilityId: facility.id,
                date: _draft.dateValue,
                start: _draft.startTime,
                end: _draft.endTime,
                publicFlow: widget.publicFlow,
              ),
            ),
          );
    final internalRequest = _draft.requesterType == 'CAMPUS';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionCard(
          title: 'Event details',
          child: Column(
            children: [
              TextField(
                controller: _eventName,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Event name'),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _draft.eventType.isEmpty
                    ? null
                    : _draft.eventType,
                decoration: const InputDecoration(labelText: 'Event type'),
                items: _eventTypes.entries
                    .map(
                      (entry) => DropdownMenuItem(
                        value: entry.key,
                        child: Text(entry.value),
                      ),
                    )
                    .toList(),
                onChanged: (value) {
                  setState(() {
                    _draft.eventType = value ?? '';
                    _recommendations = null;
                    _recommendationError = null;
                  });
                  _scheduleRecommendation();
                },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _participants,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                // The listener recalculates the recommendation on every edit;
                // the request is debounced, so typing 200 sends one request.
                decoration: const InputDecoration(
                  labelText: 'Expected participants',
                  helperText: 'Chair recommendations follow this number.',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _purpose,
                maxLines: 2,
                decoration: const InputDecoration(labelText: 'Purpose'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _description,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Description (optional)',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _notes,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Notes (optional)',
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SectionCard(
          title: 'Contact for this reservation',
          child: Column(
            children: [
              TextField(
                controller: _contactPerson,
                decoration: const InputDecoration(labelText: 'Contact person'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _contactEmail,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Contact email'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _contactPhone,
                keyboardType: TextInputType.phone,
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9+\s\-()]')),
                ],
                decoration: const InputDecoration(
                  labelText: 'Contact mobile',
                  hintText: '09XXXXXXXXX',
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SectionCard(
          title: 'Resources',
          trailing: TextButton.icon(
            onPressed: _recommend,
            icon: const Icon(Icons.auto_awesome, size: 17),
            label: const Text('Recommend'),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _RecommendationPanel(
                ready: _recommendationReady,
                loading: _recommendationsLoading,
                error: _recommendationError,
                participants: _draft.expectedParticipants,
                recommendations:
                    _recommendations?.recommendations ?? const [],
                selectedQuantity: (id) => _draft.items[id]?.quantity ?? 0,
                availableQuantity: (id) {
                  final live = _liveItemFor(id);
                  if (live != null) return live.available;
                  return _recommendations?.recommendations
                          .firstWhereOrNull(
                            (item) => item.equipmentId == id,
                          )
                          ?.available ??
                      0;
                },
                onQuantity: (recommendation, quantity) {
                  final resource = resources.valueOrNull
                      ?.where((item) => item.equipmentId == recommendation.equipmentId)
                      .firstOrNull;
                  if (resource == null) return;
                  _onQuantityChanged(
                    resource,
                    quantity,
                    _draft.items[recommendation.equipmentId]?.operator ?? false,
                  );
                },
                onRetry: _recommend,
              ),
              const SizedBox(height: 10),
              resources.when(
                loading: () => const LinearProgressIndicator(),
                error: (error, _) => ErrorView(message: '$error'),
                data: (list) {
                  final facilityId = facility?.id;
                  final scopedResources = facilityId == null
                      ? const <FacilityResource>[]
                      : FacilityResource.forFacility(list, facilityId);
                  if (scopedResources.isEmpty) {
                    return const Text(
                      'This facility has no additional resources configured.',
                      style: TextStyle(fontSize: 12.5, color: Colors.grey),
                    );
                  }
                  final recommendedIds = {
                    for (final item
                        in _recommendations?.recommendations ?? const [])
                      item.equipmentId,
                  };
                  final otherResources = scopedResources
                      .where((resource) =>
                          !recommendedIds.contains(resource.equipmentId))
                      .toList();
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (otherResources.isNotEmpty) ...[
                        const Text(
                          'Other equipment at this facility',
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 12.5,
                          ),
                        ),
                        const SizedBox(height: 6),
                        for (final resource in otherResources)
                          _ResourceTile(
                            resource: resource,
                            item: _draft.items[resource.equipmentId],
                            liveAvailable: _liveItemFor(
                              resource.equipmentId,
                            )?.available,
                            cached: _availabilityUnverified,
                            onChanged: (quantity, operator) =>
                                _onQuantityChanged(resource, quantity, operator),
                          ),
                      ],
                    ],
                  );
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SectionCard(
          title: 'Pricing & availability',
          trailing: _AvailabilityChip(status: _availabilityStatus),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _AvailabilityNotice(status: _availabilityStatus),
              if (_availabilityStatus.phase ==
                      AvailabilityPhase.unverified ||
                  _availabilityStatus.phase == AvailabilityPhase.failed)
                const OfflineBanner(
                  icon: Icons.help_outline_rounded,
                  message:
                      'Unverified: cached values are not confirmed for this '
                      'schedule. The server checks again at submission.',
                ),
              const SizedBox(height: 8),
              if (_availability?.pricing != null)
                _PricingQuoteView(quote: _availability!.pricing!)
              else
                const Text(
                  'Availability is checked automatically when the schedule or '
                  'equipment changes. Fees are always computed by the server.',
                  style: TextStyle(fontSize: 12.5, color: Colors.grey),
                ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: _checking || !_scheduleComplete
                    ? null
                    : () async {
                        final ok = await _checkAvailability(
                          showDialogOnConflict: true,
                        );
                        if (ok && mounted) {
                          showInfoSnack(
                            context,
                            'Facility and resources are available.',
                          );
                        }
                      },
                icon: const Icon(Icons.fact_check_outlined),
                label: const Text('Refresh availability'),
              ),
            ],
          ),
        ),
        if (internalRequest) ...[
          const SizedBox(height: 12),
          SectionCard(
            title: 'Approval letter (optional)',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Attach an image of your signed event approval letter. It is '
                  'optional and never blocks approval. JPG, PNG or WEBP, max 5 MB.',
                  style: TextStyle(fontSize: 12.5),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _pickApprovalLetter,
                  icon: const Icon(Icons.upload_file),
                  label: Text(
                    _approvalLetter == null
                        ? 'Choose image'
                        : 'Image selected — change',
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  // --- Review step ---------------------------------------------------------

  Widget _reviewStep() {
    final facility = _draft.facility;
    final quote = _availability?.pricing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_canQueueOffline) ...[
          const OfflineBanner(
            icon: Icons.cloud_off_rounded,
            message:
                'The server is unreachable. This request will be saved on this '
                'device and submitted when the connection returns. It is not a '
                'confirmed reservation until the server accepts it.',
          ),
          const SizedBox(height: 12),
        ],
        SectionCard(
          title: 'Requester',
          trailing: TextButton(
            onPressed: () {
              final index = _steps.indexOf('Requester');
              if (index >= 0) setState(() => _step = index);
            },
            child: const Text('Edit'),
          ),
          child: Column(
            children: [
              InfoRow(
                label: 'Type',
                value: _draft.requesterType == 'EXTERNAL'
                    ? 'External organization'
                    : 'Internal / campus',
              ),
              InfoRow(
                label: 'Organization',
                value: _draft.organizationName.isEmpty
                    ? (_user?.organization ?? '')
                    : _draft.organizationName,
              ),
              InfoRow(label: 'Contact', value: _draft.contactPerson),
              InfoRow(label: 'Email', value: _draft.contactEmail),
              InfoRow(label: 'Mobile', value: _draft.contactPhone),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SectionCard(
          title: 'Schedule & venue',
          trailing: TextButton(
            onPressed: () => setState(() => _step = _steps.indexOf('Facility')),
            child: const Text('Edit'),
          ),
          child: Column(
            children: [
              InfoRow(label: 'Facility', value: facility?.name ?? ''),
              InfoRow(label: 'Location', value: facility?.location ?? ''),
              InfoRow(label: 'Date', value: AppTime.dateLong(_draft.dateValue)),
              InfoRow(
                label: 'Time',
                value:
                    '${AppTime.time12(_draft.startTime)} – ${AppTime.time12(_draft.endTime)}',
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SectionCard(
          title: 'Event',
          trailing: TextButton(
            onPressed: () {
              setState(() => _step = _steps.indexOf('Details'));
              _scheduleAvailabilityRefresh(immediate: true);
            },
            child: const Text('Edit'),
          ),
          child: Column(
            children: [
              InfoRow(label: 'Event name', value: _draft.eventName),
              InfoRow(
                label: 'Event type',
                value: _eventTypes[_draft.eventType] ?? _draft.eventType,
              ),
              InfoRow(
                label: 'Participants',
                value: '${_draft.expectedParticipants}',
              ),
              InfoRow(label: 'Purpose', value: _draft.purpose),
              if (_draft.description.isNotEmpty)
                InfoRow(label: 'Description', value: _draft.description),
              if (_draft.notes.isNotEmpty)
                InfoRow(label: 'Notes', value: _draft.notes),
              if (_draft.items.isNotEmpty) ...[
                const Divider(height: 18),
                for (final item in _draft.items.values)
                  InfoRow(
                    label: 'Resource',
                    value:
                        '${item.quantity} × ${item.name}${item.operator ? ' • operator' : ''}',
                  ),
              ],
              if (_approvalLetter != null)
                const InfoRow(
                  label: 'Approval letter',
                  value: 'Image attached',
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SectionCard(
          title: 'Availability & fees',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _AvailabilityNotice(status: _availabilityStatus),
              if (_availabilityStatus.phase ==
                      AvailabilityPhase.unverified ||
                  _availabilityStatus.phase == AvailabilityPhase.failed) ...[
                const SizedBox(height: 8),
                const OfflineBanner(
                  icon: Icons.help_outline_rounded,
                  message:
                      'Availability is unverified. The server checks it again '
                      'when this reservation is submitted and may reject it.',
                ),
              ],
              const SizedBox(height: 8),
              if (quote != null)
                _PricingQuoteView(quote: quote)
              else
                const Text(
                  'The official quote is confirmed by the server on submit.',
                  style: TextStyle(fontSize: 12.5, color: Colors.grey),
                ),
            ],
          ),
        ),
        if (widget.rebookId != null) ...[
          const SizedBox(height: 12),
          const OfflineBanner(
            icon: Icons.event_repeat,
            message:
                'This creates a new pending reservation. The expired reservation '
                'remains expired for the record.',
          ),
        ],
        const SizedBox(height: 14),
        const Text(
          'By submitting, you confirm the details are correct and agree that the '
          'GSU Office will review the request under existing reservation policies. '
          'Submission does not guarantee approval.',
          style: TextStyle(fontSize: 11.5, color: Colors.grey, height: 1.4),
        ),
      ],
    );
  }
}

class _StepHeader extends StatelessWidget {
  const _StepHeader({required this.steps, required this.current});

  final List<String> steps;
  final int current;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'Step ${current + 1} of ${steps.length}',
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.brand,
                ),
              ),
              const Spacer(),
              Text(
                steps[current],
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 7),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: (current + 1) / steps.length,
              minHeight: 5,
              backgroundColor: Colors.grey.shade200,
            ),
          ),
        ],
      ),
    );
  }
}

class _FacilityTile extends StatelessWidget {
  const _FacilityTile({
    required this.facility,
    required this.selected,
    required this.onTap,
  });

  final Facility facility;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: selected
              ? AppTheme.brand
              : Colors.black.withValues(alpha: 0.06),
          width: selected ? 2 : 1,
        ),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: AppTheme.brand.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Icons.apartment, color: AppTheme.brand),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            facility.name,
                            style: const TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        if (selected)
                          const Icon(
                            Icons.check_circle,
                            color: AppTheme.brand,
                            size: 20,
                          ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${facility.facilityTypeLabel} • ${facility.location}',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey.shade600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'Capacity ${facility.capacity} • ${facility.hoursSummary}',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Colors.grey.shade600,
                      ),
                    ),
                    if (facility.builtIns.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 5),
                        child: Wrap(
                          spacing: 5,
                          children: [
                            for (final token in facility.builtIns.take(4))
                              Chip(
                                visualDensity: VisualDensity.compact,
                                label: Text(
                                  token,
                                  style: const TextStyle(fontSize: 10.5),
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
      ),
    );
  }
}

class _ResourceTile extends StatelessWidget {
  const _ResourceTile({
    required this.resource,
    required this.item,
    required this.onChanged,
    this.liveAvailable,
    this.cached = false,
  });

  final FacilityResource resource;
  final DraftItem? item;
  final void Function(int quantity, bool operator) onChanged;

  /// Fresher quantity from the latest availability response, when present.
  final int? liveAvailable;

  /// The displayed quantities came from the local cache, not the server.
  final bool cached;

  @override
  Widget build(BuildContext context) {
    final quantity = item?.quantity ?? 0;
    final operator = item?.operator ?? resource.operatorRequired;
    final available = liveAvailable ?? resource.availability.available;
    final max = resource.maxQuantityFor(available);
    final unavailableReason = !resource.isOperational
        ? resource.unavailableReason
        : available <= 0
        ? 'Unavailable for this schedule'
        : '';
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        border: Border.all(color: Colors.black.withValues(alpha: 0.07)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      resource.name,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13.5,
                      ),
                    ),
                    if (resource.isFixed)
                      const Padding(
                        padding: EdgeInsets.only(top: 3),
                        child: Text(
                          'Fixed facility equipment',
                          style: TextStyle(
                            color: AppTheme.brand,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    Text(
                      '${resource.category.name} • $available available of '
                      '${resource.totalQuantity}${cached ? ' (cached)' : ''}',
                      style: TextStyle(
                        fontSize: 11,
                        color: cached ? AppTheme.warning : Colors.grey.shade600,
                      ),
                    ),
                    if (unavailableReason.isNotEmpty)
                      Text(
                        unavailableReason,
                        style: TextStyle(
                          fontSize: 11,
                          color: Colors.red.shade700,
                        ),
                      ),
                    if (quantity > available && available >= 0)
                      Text(
                        'Selected $quantity, but only $available available. '
                        'Reduce the quantity before submitting.',
                        style: TextStyle(
                          fontSize: 11,
                          color: AppTheme.warning,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    if (resource.additionalFee != '0.00' &&
                        resource.additionalFee.isNotEmpty)
                      Text(
                        'Facility fee ${money(resource.additionalFee)}',
                        style: const TextStyle(fontSize: 11),
                      ),
                  ],
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: quantity <= 0
                    ? null
                    : () => onChanged(quantity - 1, operator),
                icon: const Icon(Icons.remove_circle_outline),
              ),
              SizedBox(
                width: 28,
                child: Text(
                  '$quantity',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: quantity >= max || max <= 0
                    ? null
                    : () => onChanged(quantity + 1, operator),
                icon: const Icon(Icons.add_circle_outline),
              ),
            ],
          ),
          if (resource.operatorAvailable && quantity > 0)
            Row(
              children: [
                Checkbox(
                  value: operator,
                  onChanged: resource.operatorRequired
                      ? null
                      : (value) => onChanged(quantity, value ?? false),
                ),
                Expanded(
                  child: Text(
                    resource.operatorRequired
                        ? 'Operator service required'
                        : 'Add operator service (${money(resource.operatorFee)})',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _RecommendationPanel extends StatelessWidget {
  const _RecommendationPanel({
    required this.ready,
    required this.loading,
    required this.error,
    required this.participants,
    required this.recommendations,
    required this.selectedQuantity,
    required this.availableQuantity,
    required this.onQuantity,
    required this.onRetry,
  });

  final bool ready;
  final bool loading;
  final String? error;
  final int participants;
  final List<ResourceRecommendation> recommendations;
  final int Function(int equipmentId) selectedQuantity;
  final int Function(int equipmentId) availableQuantity;
  final void Function(ResourceRecommendation, int) onQuantity;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    if (!ready) {
      return const Text(
        'Enter the event type and expected participants. The suggested chair '
        'quantity appears here automatically.',
        style: TextStyle(fontSize: 12.5, color: Colors.grey),
      );
    }
    if (loading) {
      return Row(
        children: [
          const SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Calculating the recommendation for $participants '
              'participants…',
              style: const TextStyle(fontSize: 12.5),
            ),
          ),
        ],
      );
    }
    if (error != null) {
      return Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: AppTheme.warning.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'The recommendation could not be checked. Availability is still '
              'verified separately.',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 4),
            Text(
              error!,
              style: const TextStyle(fontSize: 11, color: Colors.grey),
            ),
            TextButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('Try again'),
            ),
          ],
        ),
      );
    }
    if (recommendations.isEmpty) {
      return Text(
        'No equipment recommendation is configured for this event type and '
        'participant count.',
        style: const TextStyle(fontSize: 12.5, color: Colors.grey),
      );
    }
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppTheme.brand.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.auto_awesome, size: 16, color: AppTheme.brand),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Recommended for $participants participants',
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 12.5,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final recommendation in recommendations)
            _RecommendationTile(
              feedback: RecommendationFeedback(
                recommendation: recommendation,
                selected: selectedQuantity(recommendation.equipmentId),
                available: availableQuantity(recommendation.equipmentId),
              ),
              onQuantity: (quantity) =>
                  onQuantity(recommendation, quantity),
            ),
        ],
      ),
    );
  }
}

class _RecommendationTile extends StatelessWidget {
  const _RecommendationTile({required this.feedback, required this.onQuantity});

  final RecommendationFeedback feedback;
  final ValueChanged<int> onQuantity;

  Color get _matchColor => switch (feedback.match) {
    RecommendationMatch.meets => AppTheme.success,
    RecommendationMatch.above => AppTheme.information,
    RecommendationMatch.below => AppTheme.warning,
    RecommendationMatch.exceedsStock => AppTheme.error,
    RecommendationMatch.notSelected => Colors.grey,
  };

  @override
  Widget build(BuildContext context) {
    final recommendation = feedback.recommendation;
    final selected = feedback.selected;
    final available = feedback.available;
    final canIncrease = available > 0 && selected < available;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(9),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: Colors.black.withValues(alpha: 0.06)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  recommendation.name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: _matchColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  feedback.matchLabel,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: _matchColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            'Recommended: ${recommendation.recommended} · '
            'Selected: $selected · Available: $available',
            style: TextStyle(fontSize: 11.5, color: Colors.grey.shade700),
          ),
          if (feedback.reason.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                feedback.reason,
                style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(
              feedback.comparisonMessage,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: _matchColor,
              ),
            ),
          ),
          if (feedback.stockShortage)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                recommendation.warning ??
                    'The configured rule needs ${recommendation.quantity}, '
                        'but only $available are available for this schedule.',
                style: TextStyle(fontSize: 11, color: AppTheme.warning),
              ),
            ),
          Row(
            children: [
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: selected <= 0 ? null : () => onQuantity(selected - 1),
                icon: const Icon(Icons.remove_circle_outline),
              ),
              Text(
                '$selected',
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: canIncrease ? () => onQuantity(selected + 1) : null,
                icon: const Icon(Icons.add_circle_outline),
              ),
              const Spacer(),
              if (recommendation.recommended > 0 &&
                  selected != recommendation.recommended)
                TextButton(
                  onPressed: () => onQuantity(
                    recommendation.recommended > available
                        ? available
                        : recommendation.recommended,
                  ),
                  child: Text('Use ${recommendation.recommended}'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AvailabilityChip extends StatelessWidget {
  const _AvailabilityChip({required this.status});

  final AvailabilityStatus status;

  @override
  Widget build(BuildContext context) {
    final code = switch (status.tone) {
      StatusTone.positive => 'AVAILABLE',
      StatusTone.negative => 'UNAVAILABLE',
      StatusTone.warning => 'PARTIAL',
      StatusTone.neutral => 'ACTIVE',
    };
    return StatusChip(status: code, label: status.label);
  }
}

class _AvailabilityNotice extends StatelessWidget {
  const _AvailabilityNotice({required this.status});

  final AvailabilityStatus status;

  @override
  Widget build(BuildContext context) {
    final color = switch (status.tone) {
      StatusTone.positive => AppTheme.success,
      StatusTone.negative => AppTheme.error,
      StatusTone.warning => AppTheme.warning,
      StatusTone.neutral => Colors.grey.shade600,
    };
    final verified = status.verifiedAt;
    final verifiedLabel = verified == null
        ? ''
        : ' Last checked at '
              '${verified.hour.toString().padLeft(2, '0')}:'
              '${verified.minute.toString().padLeft(2, '0')}.';
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.info_outline, size: 16, color: color),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            '${status.detail}$verifiedLabel',
            style: TextStyle(fontSize: 12, color: color),
          ),
        ),
      ],
    );
  }
}

class _AvailabilityCard extends StatelessWidget {
  const _AvailabilityCard({required this.report, required this.status});

  final AvailabilityCheck? report;
  final AvailabilityStatus status;

  @override
  Widget build(BuildContext context) {
    return SectionCard(
      title: 'Availability',
      trailing: _AvailabilityChip(status: status),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _AvailabilityNotice(status: status),
          if (status.phase == AvailabilityPhase.unverified ||
              status.phase == AvailabilityPhase.failed) ...[
            const SizedBox(height: 8),
            const OfflineBanner(
              icon: Icons.help_outline_rounded,
              message:
                  'Cached availability is shown for reference only. It is not '
                  'confirmed for this schedule.',
            ),
          ],
          if (report != null && report!.problems.isNotEmpty) ...[
            const SizedBox(height: 8),
            for (final problem in report!.problems)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  '• ${problem.message}',
                  style: const TextStyle(fontSize: 12, color: Colors.red),
                ),
              ),
          ],
          if (report?.pricing != null) ...[
            const SizedBox(height: 10),
            _PricingQuoteView(quote: report!.pricing!),
          ],
        ],
      ),
    );
  }
}

class _PricingQuoteView extends StatelessWidget {
  const _PricingQuoteView({required this.quote});

  final PricingQuote quote;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final fee in quote.fees)
          Padding(
            padding: const EdgeInsets.only(bottom: 5),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    fee.description,
                    style: TextStyle(
                      fontSize: 12,
                      decoration: fee.waived
                          ? TextDecoration.lineThrough
                          : null,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  fee.waived ? 'Waived' : money(fee.subtotal),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: fee.waived ? Colors.grey : null,
                  ),
                ),
              ],
            ),
          ),
        if (quote.fees.isEmpty)
          const Text(
            'No chargeable items.',
            style: TextStyle(fontSize: 12, color: Colors.grey),
          ),
        const Divider(height: 18),
        Row(
          children: [
            Expanded(
              child: Text(
                quote.external ? 'Estimated total' : 'Payable total',
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 13,
                ),
              ),
            ),
            Text(
              money(quote.total),
              style: const TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: 16,
                color: AppTheme.brand,
              ),
            ),
          ],
        ),
        if (!quote.external)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text(
              'Internal reservation — no payment required. Reference rates are '
              'shown for transparency.',
              style: TextStyle(fontSize: 11, color: Colors.grey),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              quote.note.isEmpty
                  ? 'Estimate only. The GSU Office confirms the final amount.'
                  : quote.note,
              style: const TextStyle(fontSize: 11, color: Colors.grey),
            ),
          ),
      ],
    );
  }
}

class _Confirmation extends StatelessWidget {
  const _Confirmation({
    required this.title,
    required this.reference,
    required this.message,
    required this.onTrack,
    required this.onDone,
  });

  final String title;
  final String reference;
  final String message;
  final VoidCallback onTrack;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(26),
            child: Column(
              children: [
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: AppTheme.brand.withValues(alpha: 0.10),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.check_circle_rounded,
                    size: 58,
                    color: AppTheme.brand,
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 23,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 10),
                if (reference != 'Queued') ...[
                  const Text(
                    'Reservation reference',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  const SizedBox(height: 4),
                  SelectableText(
                    reference,
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1,
                      color: AppTheme.brand,
                    ),
                  ),
                  const SizedBox(height: 14),
                ],
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey.shade700, height: 1.45),
                ),
                const SizedBox(height: 24),
                FilledButton(onPressed: onTrack, child: const Text('Continue')),
                const SizedBox(height: 8),
                TextButton(onPressed: onDone, child: const Text('Close')),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
