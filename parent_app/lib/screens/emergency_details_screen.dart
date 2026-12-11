import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/parent_demo_data.dart';
import '../services/parent_emergency_lifecycle_service.dart';
import '../services/parent_quick_response_service.dart';
import '../services/parent_student_data_service.dart';
import '../theme/app_theme.dart';
import '../widgets/emergency_progress_tracker.dart';
import '../widgets/emergency_status_style.dart';
import '../widgets/inverted_header_scaffold.dart';
import '../widgets/ui_helpers.dart';

class EmergencyDetailsScreen extends StatefulWidget {
  const EmergencyDetailsScreen({
    required this.emergency,
    required this.school,
    required this.course,
    required this.onEmergencyChanged,
    super.key,
  }) : liveRecord = null,
       liveStudentName = null,
       liveIsFromCache = false,
       liveCaseRecord = null,
       liveCasesListenable = null,
       lifecycleService = null,
       quickResponseService = null,
       onPermissionDeniedRevocation = null;

  /// Live constructor for Firestore emergency records.
  ///
  /// When [liveCaseRecord] and [lifecycleService] are provided, displays
  /// backend-authoritative lifecycle progress and status-gated actions backed
  /// by `emergency_cases` and Cloud Functions callables.
  /// When [liveCaseRecord] is null (unmapped legacy `emergency_events` record),
  /// remains strictly read-only.
  EmergencyDetailsScreen.live({
    required StudentEmergencyRecord this.liveRecord,
    required String studentName,
    required this.school,
    this.liveIsFromCache = false,
    this.liveCaseRecord,
    this.liveCasesListenable,
    this.lifecycleService,
    this.quickResponseService,
    this.onPermissionDeniedRevocation,
    super.key,
  }) : liveStudentName = studentName,
       course = '',
       onEmergencyChanged = _noopEmergencyChanged,
       emergency = EmergencyRecord(
         id: liveRecord.id,
         type: liveRecord.displayTypeLabel,
         studentName: studentName,
         triggeredAt: liveRecord.triggeredAt,
         location: liveRecord.locationDisplayText,
         status: EmergencyStatus.newAlert,
         latitude: liveRecord.latitude,
         longitude: liveRecord.longitude,
       );

  static void _noopEmergencyChanged(EmergencyRecord _) {}

  final EmergencyRecord emergency;
  final String school;
  final String course;
  final ValueChanged<EmergencyRecord> onEmergencyChanged;
  final StudentEmergencyRecord? liveRecord;
  final String? liveStudentName;
  final bool liveIsFromCache;
  final ParentEmergencyCaseRecord? liveCaseRecord;
  final ValueListenable<StudentDataSnapshot<ParentEmergencyCaseRecord>?>?
  liveCasesListenable;
  final ParentEmergencyLifecycleService? lifecycleService;
  final ParentQuickResponseService? quickResponseService;
  final VoidCallback? onPermissionDeniedRevocation;

  bool get isLiveReadOnly => liveRecord != null;

  @override
  State<EmergencyDetailsScreen> createState() => _EmergencyDetailsScreenState();
}

class _EmergencyDetailsScreenState extends State<EmergencyDetailsScreen> {
  static const _customMessageLabel = 'Write a Custom Message';
  static const _maxCustomMessageLength = 280;
  static const _quickResponses =
      <({
        String message,
        IconData icon,
        Color accent,
        bool isCustom,
        ParentQuickResponsePreset? preset,
      })>[
        (
          message: 'I have seen your SOS.',
          icon: Icons.visibility_outlined,
          accent: AppColors.info,
          isCustom: false,
          preset: ParentQuickResponsePreset.seenSos,
        ),
        (
          message: 'I am contacting someone.',
          icon: Icons.call_outlined,
          accent: AppColors.warning,
          isCustom: false,
          preset: ParentQuickResponsePreset.contactingSomeone,
        ),
        (
          message: 'I am coming to help.',
          icon: Icons.directions_run_rounded,
          accent: AppColors.primaryGradientEnd,
          isCustom: false,
          preset: ParentQuickResponsePreset.comingToHelp,
        ),
        (
          message: 'I have contacted someone nearby.',
          icon: Icons.people_outline_rounded,
          accent: AppColors.responseSuccess,
          isCustom: false,
          preset: ParentQuickResponsePreset.contactedNearby,
        ),
        (
          message: _customMessageLabel,
          icon: Icons.edit_note_rounded,
          accent: AppColors.info,
          isCustom: true,
          preset: null,
        ),
      ];

  late EmergencyRecord _emergency = widget.emergency;
  final TextEditingController _customMessageController =
      TextEditingController();
  String? _selectedMessage;
  String? _customMessageError;
  bool _responseRecorded = false;
  bool _isSubmittingLifecycleAction = false;
  bool _isSendingQuickResponse = false;
  String? _pendingClientRequestId;
  ParentQuickResponseReceipt? _lastConfirmedQuickResponse;
  String? _quickResponseError;
  ParentEmergencyCaseRecord? _lastConfirmedCase;
  final Set<String> _autoMarkedSeenCaseIds = <String>{};

  @override
  void initState() {
    super.initState();
    _lastConfirmedCase = widget.liveCaseRecord;
    if (widget.liveCasesListenable != null) {
      _syncConfirmedCaseFromSnapshot(widget.liveCasesListenable!.value);
      widget.liveCasesListenable!.addListener(_onLiveCasesChanged);
    } else {
      _triggerAutoMarkSeenIfNeeded(widget.liveCaseRecord);
    }
  }

  @override
  void didUpdateWidget(covariant EmergencyDetailsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.liveCasesListenable != widget.liveCasesListenable) {
      oldWidget.liveCasesListenable?.removeListener(_onLiveCasesChanged);
      widget.liveCasesListenable?.addListener(_onLiveCasesChanged);
    }
    if (oldWidget.liveCaseRecord?.caseId != widget.liveCaseRecord?.caseId ||
        oldWidget.liveCaseRecord?.studentUid !=
            widget.liveCaseRecord?.studentUid) {
      _lastConfirmedCase = widget.liveCaseRecord;
      _pendingClientRequestId = null;
      _lastConfirmedQuickResponse = null;
      _quickResponseError = null;
      _selectedMessage = null;
      _customMessageError = null;
      _customMessageController.clear();
    }
    if (widget.liveCasesListenable != null) {
      _syncConfirmedCaseFromSnapshot(widget.liveCasesListenable!.value);
    } else {
      _triggerAutoMarkSeenIfNeeded(widget.liveCaseRecord);
    }
  }

  @override
  void dispose() {
    widget.liveCasesListenable?.removeListener(_onLiveCasesChanged);
    _customMessageController.dispose();
    super.dispose();
  }

  void _onLiveCasesChanged() {
    _syncConfirmedCaseFromSnapshot(widget.liveCasesListenable?.value);
  }

  ParentEmergencyCaseRecord? _findMatchingCaseInSnapshot(
    StudentDataSnapshot<ParentEmergencyCaseRecord>? snapshot,
    ParentEmergencyCaseRecord initialCase,
  ) {
    if (snapshot == null ||
        !snapshot.isLoaded ||
        snapshot.studentUid != initialCase.studentUid) {
      return null;
    }
    for (final item in snapshot.items) {
      if ((item.caseId == initialCase.caseId || item.eventId == initialCase.eventId) &&
          item.studentUid == initialCase.studentUid) {
        return item;
      }
    }
    return null;
  }

  void _triggerAutoMarkSeenIfNeeded(ParentEmergencyCaseRecord? caseRecord) {
    if (caseRecord == null ||
        caseRecord.caseId.trim().isEmpty ||
        caseRecord.status != ParentEmergencyCaseStatus.newCase ||
        _autoMarkedSeenCaseIds.contains(caseRecord.caseId) ||
        _isSubmittingLifecycleAction ||
        widget.lifecycleService == null) {
      return;
    }
    final listenable = widget.liveCasesListenable;
    if (listenable != null) {
      final snapshot = listenable.value;
      if (snapshot == null ||
          !snapshot.isLoaded ||
          snapshot.studentUid != caseRecord.studentUid) {
        return;
      }
    }
    _autoMarkedSeenCaseIds.add(caseRecord.caseId);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          widget.lifecycleService == null ||
          _isSubmittingLifecycleAction) {
        return;
      }
      final currentListenable = widget.liveCasesListenable;
      if (currentListenable != null) {
        final liveMatch = _findMatchingCaseInSnapshot(
          currentListenable.value,
          caseRecord,
        );
        if (liveMatch == null ||
            liveMatch.status != ParentEmergencyCaseStatus.newCase) {
          return;
        }
      }
      _executeLifecycleAction(
        caseRecord: caseRecord,
        action: () => widget.lifecycleService!.markEmergencySeen(
          caseId: caseRecord.caseId,
        ),
        successMessage: 'Emergency marked as seen.',
      );
    });
  }

  void _syncConfirmedCaseFromSnapshot(
    StudentDataSnapshot<ParentEmergencyCaseRecord>? snapshot,
  ) {
    final initialCase = widget.liveCaseRecord;
    if (initialCase == null) return;
    final matched = _findMatchingCaseInSnapshot(snapshot, initialCase);
    if (matched != null) {
      _lastConfirmedCase = matched;
      _triggerAutoMarkSeenIfNeeded(matched);
    }
  }

  String? get _messageToSend {
    if (_selectedMessage == _customMessageLabel) {
      final message = _customMessageController.text.trim();
      return message.isEmpty ? null : message;
    }
    return _selectedMessage;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.isLiveReadOnly) {
      return _buildLiveReadOnlyView(context, widget.liveRecord!);
    }

    final theme = Theme.of(context);
    final statusColor = emergencyStatusColor(_emergency.status);
    final isCustomSelected = _selectedMessage == _customMessageLabel;

    return InvertedHeaderScaffold(
      headerHeight: 88,
      header: PageHeader(
        title: 'Emergency Details',
        onBack: () => Navigator.of(context).maybePop(),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SurfaceCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.warning_amber_rounded, color: statusColor),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _emergency.type,
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                    StatusPill(
                      label: emergencyStatusLabel(
                        _emergency.status,
                      ).toUpperCase(),
                      color: statusColor,
                      backgroundColor: emergencyStatusBackground(
                        _emergency.status,
                      ),
                    ),
                  ],
                ),
                const Divider(height: 24),
                InfoRow(label: 'Student', value: _emergency.studentName),
                if (!_emergency.isDemo) ...[
                  InfoRow(label: 'School', value: widget.school),
                  InfoRow(label: 'Program', value: widget.course),
                ],
                InfoRow(
                  label: 'Triggered',
                  value: formatDateTime(context, _emergency.triggeredAt),
                ),
                InfoRow(label: 'Location', value: _emergency.location),
                if (_emergency.isDemo) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.infoBackground,
                      borderRadius: BorderRadius.circular(AppRadii.input),
                    ),
                    child: const Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.info_outline_rounded,
                          size: 18,
                          color: AppColors.info,
                        ),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'DEMO LOCATION — These sample coordinates do not represent a student’s location.',
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _openInMaps,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.info,
                    side: const BorderSide(color: AppColors.info),
                  ),
                  icon: const Icon(Icons.map_outlined),
                  label: const Text('Open in Maps'),
                ),
                if (!_emergency.hasValidCoordinates)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      'Map coordinates are currently unavailable.',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Text('Emergency Progress', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          SurfaceCard(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
            child: EmergencyProgressTracker(emergency: _emergency),
          ),
          const SizedBox(height: 20),
          Text('Quick Response', style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Choose a message, then send it explicitly.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              crossAxisSpacing: 8,
              mainAxisSpacing: 8,
              mainAxisExtent: 80,
            ),
            itemCount: _quickResponses.length,
            itemBuilder: (context, index) {
              final response = _quickResponses[index];
              final selected = _selectedMessage == response.message;
              final enabled = _emergency.status != EmergencyStatus.resolved;
              return Semantics(
                button: true,
                selected: selected,
                child: Material(
                  color: selected
                      ? response.accent.withValues(alpha: 0.1)
                      : AppColors.card,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadii.input),
                    side: BorderSide(
                      color: selected ? response.accent : AppColors.border,
                      width: selected ? 2 : 1,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: enabled
                        ? () => setState(() {
                            _selectedMessage = response.message;
                            _customMessageError = null;
                            _responseRecorded = false;
                          })
                        : null,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Row(
                        children: [
                          Icon(response.icon, size: 18, color: response.accent),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              response.message,
                              maxLines: 4,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(
                                    color: selected
                                        ? AppColors.header
                                        : AppColors.body,
                                  ),
                            ),
                          ),
                          if (selected) ...[
                            const SizedBox(width: 3),
                            Icon(
                              Icons.check_rounded,
                              size: 17,
                              color: response.accent,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
          if (_selectedMessage != null) ...[
            const SizedBox(height: 12),
            if (isCustomSelected) ...[
              TextField(
                controller: _customMessageController,
                enabled: _emergency.status != EmergencyStatus.resolved,
                minLines: 3,
                maxLines: 4,
                maxLength: _maxCustomMessageLength,
                maxLengthEnforcement: MaxLengthEnforcement.enforced,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                  labelText: 'Custom message',
                  hintText: 'Write your message',
                  alignLabelWithHint: true,
                  helperText: 'Required before sending.',
                  errorText: _customMessageError,
                ),
                onChanged: (_) {
                  setState(() {
                    _customMessageError = null;
                    _responseRecorded = false;
                  });
                },
              ),
              const SizedBox(height: 8),
            ],
            SurfaceCard(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'MESSAGE PREVIEW',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: AppColors.body,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.6,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _messageToSend ??
                        (isCustomSelected
                            ? 'Your custom message will appear here.'
                            : _selectedMessage!),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: AppColors.header,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            AppActionButton(
              onPressed:
                  _emergency.status == EmergencyStatus.resolved ||
                      _responseRecorded
                  ? null
                  : _sendResponse,
              icon: Icons.send_rounded,
              label: 'Send Selected Message',
              tone: ActionButtonTone.primary,
            ),
          ],
          if (_responseRecorded)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                'Demo only: this response was not sent to the student.',
                textAlign: TextAlign.center,
              ),
            ),
          const SizedBox(height: 20),
          if (_emergency.status == EmergencyStatus.seen)
            AppActionButton(
              onPressed: () => _setStatus(EmergencyStatus.acknowledged),
              icon: Icons.verified_user_outlined,
              label: 'Acknowledge Emergency',
              tone: ActionButtonTone.info,
            ),
          if (_emergency.status == EmergencyStatus.acknowledged) ...[
            const SizedBox(height: 10),
            AppActionButton(
              onPressed: () => _setStatus(EmergencyStatus.resolved),
              icon: Icons.check_circle_outline,
              label: 'Resolve Emergency',
              tone: ActionButtonTone.success,
            ),
          ],
          if (_emergency.status == EmergencyStatus.resolved)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  'This emergency has been marked resolved.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: AppColors.successText,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          const SizedBox(height: 12),
          Text(
            'Actions and messages are temporary demo state only.',
            textAlign: TextAlign.center,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLiveReadOnlyView(
    BuildContext context,
    StudentEmergencyRecord record,
  ) {
    final initialCase = widget.liveCaseRecord;
    if (initialCase == null) {
      return _buildLiveBodyContent(
        context,
        record: record,
        caseRecord: null,
        casesSnapshot: null,
        caseMissingFromStream: false,
      );
    }

    final listenable = widget.liveCasesListenable;
    if (listenable == null) {
      return _buildLiveBodyContent(
        context,
        record: record,
        caseRecord: initialCase,
        casesSnapshot: null,
        caseMissingFromStream: false,
      );
    }

    return ValueListenableBuilder<
      StudentDataSnapshot<ParentEmergencyCaseRecord>?
    >(
      valueListenable: listenable,
      builder: (context, casesSnapshot, _) {
        final bool caseUnavailable;
        ParentEmergencyCaseRecord? resolvedCase;

        if (casesSnapshot == null ||
            casesSnapshot.studentUid != initialCase.studentUid) {
          caseUnavailable = true;
          resolvedCase = null;
        } else if (casesSnapshot.isLoaded) {
          final liveMatch = _findMatchingCaseInSnapshot(
            casesSnapshot,
            initialCase,
          );
          if (liveMatch != null) {
            _lastConfirmedCase = liveMatch;
            resolvedCase = liveMatch;
            caseUnavailable = false;
          } else {
            resolvedCase = null;
            caseUnavailable = true;
          }
        } else {
          // Temporary loading or error state for the same Student:
          // preserve the latest backend-confirmed status while keeping
          // lifecycle actions disabled until authoritatively verified.
          resolvedCase = _lastConfirmedCase ?? initialCase;
          caseUnavailable = false;
        }

        return _buildLiveBodyContent(
          context,
          record: record,
          caseRecord: resolvedCase,
          casesSnapshot: casesSnapshot,
          caseMissingFromStream: caseUnavailable,
        );
      },
    );
  }

  Widget _buildLiveBodyContent(
    BuildContext context, {
    required StudentEmergencyRecord record,
    required ParentEmergencyCaseRecord? caseRecord,
    required StudentDataSnapshot<ParentEmergencyCaseRecord>? casesSnapshot,
    required bool caseMissingFromStream,
  }) {
    final theme = Theme.of(context);
    final studentName = (widget.liveStudentName ?? '').trim().isNotEmpty
        ? widget.liveStudentName!.trim()
        : 'Student';

    final isFromCache =
        widget.liveIsFromCache || (casesSnapshot?.isFromCache ?? false);
    final hasStreamError = casesSnapshot?.isError ?? false;
    final isPermissionDenied = casesSnapshot?.isPermissionDenied ?? false;
    final isStreamLoading = casesSnapshot?.isLoading ?? false;

    final (pillLabel, pillColor, pillBackground) = caseRecord != null
        ? _liveCasePillStyle(caseRecord.status)
        : (
            record.rawStatus.toUpperCase(),
            AppColors.primary,
            AppColors.primaryContainer,
          );

    return InvertedHeaderScaffold(
      headerHeight: 88,
      header: PageHeader(
        title: 'Emergency Details',
        onBack: () => Navigator.of(context).maybePop(),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (isFromCache) ...[
            SurfaceCard(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.wifi_off_rounded, color: AppColors.warning),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Showing cached emergency record. Live updates will resume when online.',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (hasStreamError) ...[
            SurfaceCard(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    isPermissionDenied
                        ? Icons.lock_outline_rounded
                        : Icons.error_outline_rounded,
                    color: theme.colorScheme.error,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      casesSnapshot?.errorMessage ??
                          'Unable to sync emergency lifecycle status right now.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          SurfaceCard(
            borderColor: pillColor,
            borderWidth: 1.5,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.warning_amber_rounded, color: pillColor),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        record.displayTypeLabel,
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                    StatusPill(
                      label: pillLabel,
                      color: pillColor,
                      backgroundColor: pillBackground,
                    ),
                  ],
                ),
                const Divider(height: 24),
                InfoRow(label: 'Student', value: studentName),
                if (widget.school.trim().isNotEmpty)
                  InfoRow(label: 'School', value: widget.school.trim()),
                if (record.emergencyType == StudentEmergencyType.unknown)
                  InfoRow(
                    label: 'Recorded Type',
                    value: record.rawEmergencyType,
                  ),
                InfoRow(
                  label: 'Triggered',
                  value: formatDateTime(context, record.triggeredAt),
                ),
                if (caseRecord != null && caseRecord.isRepeated) ...[
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.primaryContainer,
                      borderRadius: BorderRadius.circular(AppRadii.input),
                      border: Border.all(color: AppColors.primary),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.replay_rounded,
                          size: 16,
                          color: AppColors.primary,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'SOS REPEATED ×${caseRecord.repeatCount} — Latest Location Updated',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: AppColors.primary,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                ],
                if (record.tripId.isNotEmpty)
                  InfoRow(label: 'Trip Reference', value: record.tripId),
                InfoRow(
                  label: 'Location',
                  value: caseRecord?.locationDisplayText ??
                      record.locationDisplayText,
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _openInMaps,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.info,
                    side: const BorderSide(color: AppColors.info),
                  ),
                  icon: const Icon(Icons.map_outlined),
                  label: const Text('Open in Maps'),
                ),
                if (!record.hasValidCoordinates)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      'Map coordinates are currently unavailable.',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
              ],
            ),
          ),
          if (caseRecord != null && !caseMissingFromStream) ...[
            const SizedBox(height: 16),
            Text('Emergency Progress', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            if (caseRecord.status == ParentEmergencyCaseStatus.unknown)
              SurfaceCard(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.info_outline_rounded,
                      size: 18,
                      color: AppColors.body,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Emergency status (${caseRecord.rawStatus}) cannot be updated from this version of the app.',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  ],
                ),
              )
            else ...[
              SurfaceCard(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 12,
                ),
                child: EmergencyProgressTracker(
                  emergency: _toTrackerRecord(
                    caseRecord,
                    studentName: studentName,
                  ),
                  initialStepLabel: 'New',
                ),
              ),
              const SizedBox(height: 16),
              _buildLiveLifecycleActionSection(
                context,
                caseRecord: caseRecord,
                actionsDisabled:
                    hasStreamError || isPermissionDenied || isStreamLoading,
              ),
              if (widget.quickResponseService != null &&
                  !caseRecord.status.isResolved) ...[
                const SizedBox(height: 20),
                _buildLiveQuickResponseSection(
                  context,
                  caseRecord: caseRecord,
                  service: widget.quickResponseService!,
                  actionsDisabled:
                      hasStreamError || isPermissionDenied || isStreamLoading,
                ),
              ],
            ],
          ] else if (caseMissingFromStream) ...[
            const SizedBox(height: 14),
            SurfaceCard(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.lock_outline_rounded,
                    size: 18,
                    color: AppColors.body,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'This emergency case is no longer available for status updates.',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
          ] else ...[
            const SizedBox(height: 14),
            SurfaceCard(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.lock_outline_rounded,
                    size: 18,
                    color: AppColors.info,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Emergency records are read-only and synced directly from your student’s safety log.',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildLiveLifecycleActionSection(
    BuildContext context, {
    required ParentEmergencyCaseRecord caseRecord,
    required bool actionsDisabled,
  }) {
    final theme = Theme.of(context);
    final service = widget.lifecycleService;
    final isInFlight =
        _isSubmittingLifecycleAction ||
        (service?.isCaseActionInFlight(caseRecord.caseId) ?? false);
    final disableButton = actionsDisabled || isInFlight || service == null;

    switch (caseRecord.status) {
      case ParentEmergencyCaseStatus.newCase:
        return AppActionButton(
          key: const ValueKey('mark-emergency-seen-button'),
          onPressed: disableButton
              ? null
              : () => _executeLifecycleAction(
                  caseRecord: caseRecord,
                  action: () =>
                      service.markEmergencySeen(caseId: caseRecord.caseId),
                  successMessage: 'Emergency marked as seen.',
                ),
          icon: Icons.visibility_outlined,
          label: isInFlight ? 'Updating...' : 'Mark as Seen',
          tone: ActionButtonTone.primary,
        );
      case ParentEmergencyCaseStatus.seen:
        return AppActionButton(
          key: const ValueKey('acknowledge-emergency-button'),
          onPressed: disableButton
              ? null
              : () => _confirmAndAcknowledge(caseRecord, service),
          icon: Icons.verified_user_outlined,
          label: isInFlight ? 'Updating...' : 'Acknowledge Emergency',
          tone: ActionButtonTone.info,
        );
      case ParentEmergencyCaseStatus.acknowledged:
        return AppActionButton(
          key: const ValueKey('resolve-emergency-button'),
          onPressed: disableButton
              ? null
              : () => _confirmAndResolve(caseRecord, service),
          icon: Icons.check_circle_outline,
          label: isInFlight ? 'Updating...' : 'Resolve Emergency',
          tone: ActionButtonTone.success,
        );
      case ParentEmergencyCaseStatus.resolved:
        return SurfaceCard(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(
                Icons.check_circle_rounded,
                size: 20,
                color: AppColors.successText,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'This emergency has been resolved.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: AppColors.successText,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        );
      case ParentEmergencyCaseStatus.unknown:
        return const SizedBox.shrink();
    }
  }

  Future<void> _confirmAndAcknowledge(
    ParentEmergencyCaseRecord caseRecord,
    ParentEmergencyLifecycleService service,
  ) async {
    if (_isSubmittingLifecycleAction ||
        service.isCaseActionInFlight(caseRecord.caseId)) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Acknowledge Emergency?'),
        content: const Text(
          'Confirm that you are actively responding to this emergency. '
          'The emergency will remain open until you explicitly resolve it.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Yes, Acknowledge'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final invalidReason = _verifyCaseActionStillValid(
      caseRecord,
      requiredStatus: ParentEmergencyCaseStatus.seen,
    );
    if (invalidReason != null) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(invalidReason)));
      return;
    }

    await _executeLifecycleAction(
      caseRecord: caseRecord,
      action: () => service.acknowledgeEmergencyCase(caseId: caseRecord.caseId),
      successMessage: 'Emergency acknowledged.',
    );
  }

  Future<void> _confirmAndResolve(
    ParentEmergencyCaseRecord caseRecord,
    ParentEmergencyLifecycleService service,
  ) async {
    if (_isSubmittingLifecycleAction ||
        service.isCaseActionInFlight(caseRecord.caseId)) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Resolve Emergency?'),
        content: const Text(
          'Resolving completes this emergency lifecycle and marks the case as '
          'resolved. If a Student trip lock applies to this emergency, it will '
          'be released only after backend resolution succeeds.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Yes, Resolve Emergency'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final invalidReason = _verifyCaseActionStillValid(
      caseRecord,
      requiredStatus: ParentEmergencyCaseStatus.acknowledged,
    );
    if (invalidReason != null) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(invalidReason)));
      return;
    }

    await _executeLifecycleAction(
      caseRecord: caseRecord,
      action: () => service.resolveEmergencyCase(caseId: caseRecord.caseId),
      successMessage: 'Emergency resolved.',
    );
  }

  String? _verifyCaseActionStillValid(
    ParentEmergencyCaseRecord expectedCase, {
    required ParentEmergencyCaseStatus requiredStatus,
  }) {
    final listenable = widget.liveCasesListenable;
    if (listenable == null) {
      return expectedCase.status == requiredStatus
          ? null
          : 'Emergency status changed. No update was sent.';
    }
    final snapshot = listenable.value;
    if (snapshot == null ||
        !snapshot.isLoaded ||
        snapshot.studentUid != expectedCase.studentUid) {
      return 'This emergency case is no longer available for status updates.';
    }
    final current = _findMatchingCaseInSnapshot(snapshot, expectedCase);
    if (current == null) {
      return 'This emergency case is no longer available for status updates.';
    }
    if (current.status != requiredStatus) {
      return 'Emergency status changed to ${current.status.displayLabel}. No update was sent.';
    }
    return null;
  }

  Future<void> _executeLifecycleAction({
    required ParentEmergencyCaseRecord caseRecord,
    required Future<EmergencyCaseTransitionResult> Function() action,
    required String successMessage,
  }) async {
    final service = widget.lifecycleService;
    if (_isSubmittingLifecycleAction ||
        service == null ||
        service.isCaseActionInFlight(caseRecord.caseId)) {
      return;
    }
    final invalidReason = _verifyCaseActionStillValid(
      caseRecord,
      requiredStatus: caseRecord.status,
    );
    if (invalidReason != null) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(invalidReason)));
      return;
    }

    setState(() => _isSubmittingLifecycleAction = true);
    try {
      final result = await action();
      if (!mounted) return;

      if (result.isSuccess) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(successMessage)),
        );
      } else {
        if (result.errorCode ==
            ParentEmergencyLifecycleErrorCode.permissionDenied) {
          widget.onPermissionDeniedRevocation?.call();
        }
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              result.errorMessage ??
                  'Unable to update emergency status right now.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmittingLifecycleAction = false);
      }
    }
  }

  Widget _buildLiveQuickResponseSection(
    BuildContext context, {
    required ParentEmergencyCaseRecord caseRecord,
    required ParentQuickResponseService service,
    required bool actionsDisabled,
  }) {
    final theme = Theme.of(context);
    final isInFlight =
        _isSendingQuickResponse || service.isSendInFlight(caseRecord.caseId);
    final controlsEnabled = !actionsDisabled && !isInFlight;
    final isCustomSelected = _selectedMessage == _customMessageLabel;
    final normalizedCustom = ParentQuickResponseService.normalizeCustomMessage(
      _customMessageController.text,
    );
    final previewText = isCustomSelected
        ? (normalizedCustom.isNotEmpty
              ? normalizedCustom
              : 'Your custom message will appear here.')
        : _selectedMessage;
    final lastConfirmed =
        _lastConfirmedQuickResponse != null &&
            _lastConfirmedQuickResponse!.caseId == caseRecord.caseId &&
            _lastConfirmedQuickResponse!.studentUid == caseRecord.studentUid
        ? _lastConfirmedQuickResponse
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Quick Response', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          'Choose a message, then send it explicitly. Sending a message does not change emergency status.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 12),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            crossAxisSpacing: 8,
            mainAxisSpacing: 8,
            mainAxisExtent: 80,
          ),
          itemCount: _quickResponses.length,
          itemBuilder: (context, index) {
            final response = _quickResponses[index];
            final selected = _selectedMessage == response.message;
            return Semantics(
              button: true,
              selected: selected,
              child: Material(
                color: selected
                    ? response.accent.withValues(alpha: 0.1)
                    : AppColors.card,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadii.input),
                  side: BorderSide(
                    color: selected ? response.accent : AppColors.border,
                    width: selected ? 2 : 1,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: controlsEnabled
                      ? () => setState(() {
                          if (_selectedMessage != response.message) {
                            _pendingClientRequestId = null;
                          }
                          _selectedMessage = response.message;
                          _customMessageError = null;
                          _quickResponseError = null;
                        })
                      : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(
                      children: [
                        Icon(response.icon, size: 18, color: response.accent),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            response.message,
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: selected
                                  ? AppColors.header
                                  : AppColors.body,
                            ),
                          ),
                        ),
                        if (selected) ...[
                          const SizedBox(width: 3),
                          Icon(
                            Icons.check_rounded,
                            size: 17,
                            color: response.accent,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
        if (_selectedMessage != null) ...[
          const SizedBox(height: 12),
          if (isCustomSelected) ...[
            TextField(
              key: const ValueKey('live-custom-quick-response-field'),
              controller: _customMessageController,
              enabled: controlsEnabled,
              minLines: 3,
              maxLines: 4,
              maxLength: _maxCustomMessageLength,
              maxLengthEnforcement: MaxLengthEnforcement.none,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                labelText: 'Custom message',
                hintText: 'Write your message',
                alignLabelWithHint: true,
                helperText: 'Required before sending (up to 280 characters).',
                errorText: _customMessageError,
              ),
              onChanged: (_) {
                setState(() {
                  _pendingClientRequestId = null;
                  _customMessageError = null;
                  _quickResponseError = null;
                });
              },
            ),
            const SizedBox(height: 8),
          ],
          SurfaceCard(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'MESSAGE PREVIEW',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: AppColors.body,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.6,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  previewText ?? '',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: AppColors.header,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          AppActionButton(
            key: const ValueKey('send-quick-response-button'),
            onPressed: controlsEnabled
                ? () => _sendLiveQuickResponse(caseRecord, service)
                : null,
            icon: Icons.send_rounded,
            label: isInFlight ? 'Sending...' : 'Send Selected Message',
            tone: ActionButtonTone.primary,
          ),
        ],
        if (_quickResponseError != null) ...[
          const SizedBox(height: 10),
          SurfaceCard(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.error_outline_rounded,
                  size: 18,
                  color: theme.colorScheme.error,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _quickResponseError!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (lastConfirmed != null) ...[
          const SizedBox(height: 10),
          SurfaceCard(
            key: const ValueKey('confirmed-quick-response-card'),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.check_circle_rounded,
                  size: 18,
                  color: AppColors.successText,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        lastConfirmed.isAlreadyRecorded
                            ? 'Quick response already recorded'
                            : 'Last sent quick response',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: AppColors.successText,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        lastConfirmed.body,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: AppColors.header,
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
    );
  }

  String? _verifyLiveQuickResponseAllowed(
    ParentEmergencyCaseRecord expectedCase,
  ) {
    final listenable = widget.liveCasesListenable;
    if (listenable == null) {
      if (expectedCase.status.isResolved ||
          expectedCase.status == ParentEmergencyCaseStatus.unknown) {
        return 'Quick responses cannot be sent for this emergency.';
      }
      return null;
    }
    final snapshot = listenable.value;
    if (snapshot == null ||
        !snapshot.isLoaded ||
        snapshot.studentUid != expectedCase.studentUid) {
      return 'This emergency case is no longer available for quick responses.';
    }
    final current = _findMatchingCaseInSnapshot(snapshot, expectedCase);
    if (current == null) {
      return 'This emergency case is no longer available for quick responses.';
    }
    if (current.status.isResolved ||
        current.status == ParentEmergencyCaseStatus.unknown) {
      return 'Quick responses cannot be sent for a resolved emergency.';
    }
    return null;
  }

  bool _isSameActiveCaseStillDisplayed({
    required String targetCaseId,
    required String targetStudentUid,
  }) {
    final initial = widget.liveCaseRecord;
    if (initial == null ||
        initial.caseId != targetCaseId ||
        initial.studentUid != targetStudentUid) {
      return false;
    }
    final listenable = widget.liveCasesListenable;
    if (listenable == null) {
      return _lastConfirmedCase?.caseId == targetCaseId &&
          _lastConfirmedCase?.studentUid == targetStudentUid &&
          !(_lastConfirmedCase?.status.isResolved ?? true);
    }
    final snapshot = listenable.value;
    if (snapshot == null ||
        !snapshot.isLoaded ||
        snapshot.studentUid != targetStudentUid) {
      return false;
    }
    final current = _findMatchingCaseInSnapshot(snapshot, initial);
    return current != null &&
        current.caseId == targetCaseId &&
        current.studentUid == targetStudentUid &&
        !current.status.isResolved;
  }

  Future<void> _sendLiveQuickResponse(
    ParentEmergencyCaseRecord caseRecord,
    ParentQuickResponseService service,
  ) async {
    if (_isSendingQuickResponse ||
        service.isSendInFlight(caseRecord.caseId) ||
        _selectedMessage == null) {
      return;
    }

    final invalidReason = _verifyLiveQuickResponseAllowed(caseRecord);
    if (invalidReason != null) {
      setState(() => _quickResponseError = invalidReason);
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(invalidReason)));
      return;
    }

    final isCustomSelected = _selectedMessage == _customMessageLabel;
    ParentQuickResponsePreset? selectedPreset;
    String? normalizedCustom;

    if (isCustomSelected) {
      normalizedCustom = ParentQuickResponseService.normalizeCustomMessage(
        _customMessageController.text,
      );
      final customError =
          ParentQuickResponseService.validateNormalizedCustomMessage(
            normalizedCustom,
          );
      if (customError != null) {
        setState(() => _customMessageError = customError);
        return;
      }
    } else {
      for (final item in _quickResponses) {
        if (item.message == _selectedMessage) {
          selectedPreset = item.preset;
          break;
        }
      }
      if (selectedPreset == null) return;
    }

    final targetCaseId = caseRecord.caseId;
    final targetStudentUid = caseRecord.studentUid;
    final clientRequestId = _pendingClientRequestId ??=
        ParentQuickResponseService.generateClientRequestId();

    setState(() {
      _isSendingQuickResponse = true;
      _customMessageError = null;
      _quickResponseError = null;
    });

    try {
      final result = isCustomSelected
          ? await service.sendCustomResponse(
              caseId: targetCaseId,
              body: normalizedCustom!,
              clientRequestId: clientRequestId,
            )
          : await service.sendPresetResponse(
              caseId: targetCaseId,
              preset: selectedPreset!,
              clientRequestId: clientRequestId,
            );

      if (!mounted) return;

      if (result.isPermissionDenied) {
        widget.onPermissionDeniedRevocation?.call();
      }

      // Guard against stale UI updates if the displayed case or Student
      // changed, became unavailable, or resolved while the send was in flight.
      if (!_isSameActiveCaseStillDisplayed(
        targetCaseId: targetCaseId,
        targetStudentUid: targetStudentUid,
      )) {
        return;
      }

      if (result.isSuccess && result.receipt != null) {
        final receipt = result.receipt!;
        setState(() {
          _pendingClientRequestId = null;
          _lastConfirmedQuickResponse = receipt;
          _quickResponseError = null;
          _selectedMessage = null;
          _customMessageError = null;
          _customMessageController.clear();
        });
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              receipt.isAlreadyRecorded
                  ? 'Quick response already recorded.'
                  : 'Quick response sent.',
            ),
          ),
        );
      } else {
        // Keep _pendingClientRequestId and draft intact so retry reuses the
        // exact same idempotency key.
        final msg =
            result.errorMessage ??
            'Unable to send your message right now. Please try again.';
        setState(() => _quickResponseError = msg);
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
      }
    } finally {
      if (mounted) {
        setState(() => _isSendingQuickResponse = false);
      }
    }
  }

  static EmergencyRecord _toTrackerRecord(
    ParentEmergencyCaseRecord caseRecord, {
    required String studentName,
  }) {
    final mappedStatus = switch (caseRecord.status) {
      ParentEmergencyCaseStatus.newCase => EmergencyStatus.newAlert,
      ParentEmergencyCaseStatus.seen => EmergencyStatus.seen,
      ParentEmergencyCaseStatus.acknowledged => EmergencyStatus.acknowledged,
      ParentEmergencyCaseStatus.resolved => EmergencyStatus.resolved,
      ParentEmergencyCaseStatus.unknown => EmergencyStatus.newAlert,
    };

    return EmergencyRecord(
      id: caseRecord.caseId,
      type: caseRecord.displayTypeLabel,
      studentName: studentName,
      triggeredAt: caseRecord.triggeredAt,
      location: caseRecord.locationDisplayText,
      status: mappedStatus,
      seenAt: caseRecord.seenAt,
      acknowledgedAt: caseRecord.acknowledgedAt,
      resolvedAt: caseRecord.resolvedAt,
      latitude: caseRecord.latitude,
      longitude: caseRecord.longitude,
    );
  }

  static (String, Color, Color) _liveCasePillStyle(
    ParentEmergencyCaseStatus status,
  ) {
    return switch (status) {
      ParentEmergencyCaseStatus.newCase => (
        'NEW',
        emergencyStatusColor(EmergencyStatus.newAlert),
        emergencyStatusBackground(EmergencyStatus.newAlert),
      ),
      ParentEmergencyCaseStatus.seen => (
        'SEEN',
        emergencyStatusColor(EmergencyStatus.seen),
        emergencyStatusBackground(EmergencyStatus.seen),
      ),
      ParentEmergencyCaseStatus.acknowledged => (
        'ACKNOWLEDGED',
        emergencyStatusColor(EmergencyStatus.acknowledged),
        emergencyStatusBackground(EmergencyStatus.acknowledged),
      ),
      ParentEmergencyCaseStatus.resolved => (
        'RESOLVED',
        emergencyStatusColor(EmergencyStatus.resolved),
        emergencyStatusBackground(EmergencyStatus.resolved),
      ),
      ParentEmergencyCaseStatus.unknown => (
        'UNKNOWN',
        AppColors.body,
        AppColors.subtleBorder,
      ),
    };
  }

  Future<void> _openInMaps() async {
    final latitude = _emergency.latitude;
    final longitude = _emergency.longitude;
    if (!_emergency.hasValidCoordinates ||
        latitude == null ||
        longitude == null) {
      _showMapUnavailableMessage();
      return;
    }

    final uri = Uri.https('www.google.com', '/maps/search/', {
      'api': '1',
      'query': '$latitude,$longitude',
    });

    try {
      final openedExternally = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      if (openedExternally) return;
    } on PlatformException {
      // Fall back to url_launcher's in-app browser mode below.
    } on MissingPluginException {
      if (mounted) _showMapUnavailableMessage();
      return;
    }

    try {
      final openedInBrowser = await launchUrl(
        uri,
        mode: LaunchMode.platformDefault,
      );
      if (!openedInBrowser && mounted) {
        _showMapUnavailableMessage();
      }
    } on PlatformException {
      if (mounted) _showMapUnavailableMessage();
    } on MissingPluginException {
      if (mounted) _showMapUnavailableMessage();
    }
  }

  void _showMapUnavailableMessage() {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Location is unavailable or Maps could not be opened.'),
      ),
    );
  }

  void _setStatus(EmergencyStatus status) {
    final now = DateTime.now();
    final updatedEmergency = switch (status) {
      EmergencyStatus.acknowledged => _emergency.copyWith(
        status: status,
        acknowledgedAt: now,
      ),
      EmergencyStatus.resolved => _emergency.copyWith(
        status: status,
        resolvedAt: now,
      ),
      EmergencyStatus.newAlert ||
      EmergencyStatus.seen => _emergency.copyWith(status: status),
    };

    setState(() => _emergency = updatedEmergency);
    widget.onEmergencyChanged(updatedEmergency);
  }

  void _sendResponse() {
    if (_selectedMessage == null || _responseRecorded) return;
    if (_messageToSend == null) {
      setState(() {
        _customMessageError = 'Enter a message before sending.';
      });
      return;
    }
    setState(() => _responseRecorded = true);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Demo only — no message was sent to the student.'),
      ),
    );
  }
}
