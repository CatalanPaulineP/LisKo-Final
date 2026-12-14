import 'package:flutter/material.dart';

import '../models/parent_demo_data.dart';
import '../services/parent_emergency_lifecycle_service.dart';
import '../services/parent_student_data_service.dart';
import '../theme/app_theme.dart';
import '../widgets/emergency_alert_card.dart';
import '../widgets/emergency_status_style.dart';
import '../widgets/inverted_header_scaffold.dart';
import '../widgets/ui_helpers.dart';

enum _HistoryFilter { all, trips, emergencies }

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({
    required this.trips,
    required this.emergencies,
    required this.onOpenEmergency,
    this.studentName = '',
    this.liveTripsSnapshot,
    this.liveEmergenciesSnapshot,
    this.onOpenLiveEmergency,
    this.liveEmergencyCasesSnapshot,
    this.onOpenLiveEmergencyCase,
    this.isStudentLinked = true,
    this.isOffline = false,
    super.key,
  });

  final List<TripRecord> trips;
  final List<EmergencyRecord> emergencies;
  final ValueChanged<EmergencyRecord> onOpenEmergency;
  final String studentName;
  final StudentDataSnapshot<StudentTripRecord>? liveTripsSnapshot;
  final StudentDataSnapshot<StudentEmergencyRecord>? liveEmergenciesSnapshot;
  final ValueChanged<StudentEmergencyRecord>? onOpenLiveEmergency;
  final StudentDataSnapshot<ParentEmergencyCaseRecord>?
  liveEmergencyCasesSnapshot;
  final ValueChanged<ParentEmergencyCaseRecord>? onOpenLiveEmergencyCase;
  final bool isStudentLinked;
  final bool isOffline;

  bool get isLiveMode =>
      liveTripsSnapshot != null || liveEmergenciesSnapshot != null;

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  _HistoryFilter _filter = _HistoryFilter.all;

  @override
  Widget build(BuildContext context) {
    final subtitle = widget.studentName.trim().isNotEmpty
        ? 'Trips and emergency records for ${widget.studentName}.'
        : 'Review previous trips and emergency records.';

    return InvertedHeaderScaffold(
      headerHeight: 104,
      header: PageHeader(title: 'History', subtitle: subtitle),
      body: widget.isLiveMode
          ? _buildLiveBody(context)
          : _buildLegacyBody(context),
    );
  }

  Widget _buildFilterBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
      child: SegmentedButton<_HistoryFilter>(
        showSelectedIcon: false,
        style: ButtonStyle(
          visualDensity: VisualDensity.compact,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          textStyle: WidgetStateProperty.all(
            const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        segments: const [
          ButtonSegment(
            value: _HistoryFilter.all,
            label: Text('All', maxLines: 1, softWrap: false),
          ),
          ButtonSegment(
            value: _HistoryFilter.trips,
            label: Text('Trips', maxLines: 1, softWrap: false),
          ),
          ButtonSegment(
            value: _HistoryFilter.emergencies,
            label: Text('Emergencies', maxLines: 1, softWrap: false),
          ),
        ],
        selected: {_filter},
        onSelectionChanged: (selection) {
          setState(() => _filter = selection.first);
        },
      ),
    );
  }

  Widget _buildLegacyBody(BuildContext context) {
    final showTrips = _filter != _HistoryFilter.emergencies;
    final showEmergencies = _filter != _HistoryFilter.trips;
    final hasContent =
        (showTrips && widget.trips.isNotEmpty) ||
        (showEmergencies && widget.emergencies.isNotEmpty);

    return Column(
      children: [
        _buildFilterBar(),
        Expanded(
          child: !hasContent
              ? const _HistoryEmptyState()
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  children: [
                    if (showTrips && widget.trips.isNotEmpty) ...[
                      const SectionHeader(title: 'Trips'),
                      const SizedBox(height: 8),
                      for (final trip in widget.trips) ...[
                        _TripHistoryCard(trip: trip),
                        const SizedBox(height: 10),
                      ],
                    ],
                    if (showEmergencies && widget.emergencies.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      const SectionHeader(title: 'Emergencies'),
                      const SizedBox(height: 8),
                      for (final emergency in widget.emergencies) ...[
                        EmergencyAlertCard(
                          emergency: emergency,
                          onTap: () => widget.onOpenEmergency(emergency),
                        ),
                        const SizedBox(height: 10),
                      ],
                    ],
                  ],
                ),
        ),
      ],
    );
  }

  Widget _buildLiveBody(BuildContext context) {
    final theme = Theme.of(context);
    final tSnap = widget.liveTripsSnapshot;
    final eSnap = widget.liveEmergenciesSnapshot;
    final showTrips = _filter != _HistoryFilter.emergencies;
    final showEmergencies = _filter != _HistoryFilter.trips;

    if (!widget.isStudentLinked) {
      return Column(
        children: [
          _buildFilterBar(),
          const Expanded(
            child: _HistoryEmptyState(
              message:
                  'Link a student account to view trip and emergency history.',
            ),
          ),
        ],
      );
    }

    final tripsLoading = tSnap == null || tSnap.isLoading;
    final emergenciesLoading = eSnap == null || eSnap.isLoading;
    final isLoading =
        (showTrips && showEmergencies && tripsLoading && emergenciesLoading) ||
        (showTrips && !showEmergencies && tripsLoading) ||
        (!showTrips && showEmergencies && emergenciesLoading);

    if (isLoading) {
      return Column(
        children: [
          _buildFilterBar(),
          const Expanded(
            child: Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 12),
                    Text('Loading history...'),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    }

    final isPermissionDenied =
        (tSnap?.isPermissionDenied ?? false) ||
        (eSnap?.isPermissionDenied ?? false);
    final tripsError = tSnap?.isError ?? false;
    final emergenciesError = eSnap?.isError ?? false;
    final allVisibleErrored =
        (showTrips && showEmergencies && tripsError && emergenciesError) ||
        (showTrips && !showEmergencies && tripsError) ||
        (!showTrips && showEmergencies && emergenciesError);

    if (isPermissionDenied || allVisibleErrored) {
      final errorMessage = isPermissionDenied
          ? (tSnap?.isPermissionDenied == true
                ? tSnap?.errorMessage
                : eSnap?.errorMessage)
          : (showTrips && tripsError
                ? tSnap?.errorMessage
                : eSnap?.errorMessage);
      return Column(
        children: [
          _buildFilterBar(),
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: SurfaceCard(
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
                          errorMessage ?? 'Unable to load history right now.',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.error,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    final sortedTrips = (tSnap != null && tSnap.isLoaded
        ? List<StudentTripRecord>.from(tSnap.items)
        : <StudentTripRecord>[])
      ..sort((a, b) => b.startedAt.compareTo(a.startedAt));

    final sortedEmergencies = (eSnap != null && eSnap.isLoaded
        ? List<StudentEmergencyRecord>.from(eSnap.items)
        : <StudentEmergencyRecord>[])
      ..sort((a, b) => b.triggeredAt.compareTo(a.triggeredAt));

    final hasContent =
        (showTrips && sortedTrips.isNotEmpty) ||
        (showEmergencies && sortedEmergencies.isNotEmpty);

    final showCacheBanner =
        widget.isOffline ||
        (tSnap?.isFromCache ?? false) ||
        (eSnap?.isFromCache ?? false);
    final partialErrorMessage = (showTrips && tripsError)
        ? tSnap?.errorMessage
        : (showEmergencies && emergenciesError)
        ? eSnap?.errorMessage
        : null;

    final studentDisplayName = widget.studentName.trim().isNotEmpty
        ? widget.studentName.trim()
        : 'Student';

    return Column(
      children: [
        _buildFilterBar(),
        if (showCacheBanner)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: SurfaceCard(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.wifi_off_rounded, color: AppColors.warning),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Showing cached history records. Live updates will resume when online.',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (partialErrorMessage != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: SurfaceCard(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.error_outline_rounded,
                    color: theme.colorScheme.error,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      partialErrorMessage,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        Expanded(
          child: !hasContent
              ? _HistoryEmptyState(
                  message: switch (_filter) {
                    _HistoryFilter.all =>
                      'Trip and emergency records will appear here.',
                    _HistoryFilter.trips => 'No trip records yet.',
                    _HistoryFilter.emergencies => 'No emergency records yet.',
                  },
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  children: [
                    if (showTrips && sortedTrips.isNotEmpty) ...[
                      SectionHeader(title: 'Trips', count: sortedTrips.length),
                      const SizedBox(height: 8),
                      for (final trip in sortedTrips) ...[
                        _LiveTripHistoryCard(
                          trip: trip,
                          onTap: () => _openTripDetailSheet(
                            context,
                            trip: trip,
                            studentName: studentDisplayName,
                          ),
                        ),
                        const SizedBox(height: 10),
                      ],
                    ],
                    if (showEmergencies && sortedEmergencies.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      SectionHeader(
                        title: 'Emergencies',
                        count: sortedEmergencies.length,
                      ),
                      const SizedBox(height: 8),
                      for (final emergency in sortedEmergencies) ...[
                        _LiveEmergencyHistoryCard(
                          record: emergency,
                          caseRecord: _findMatchingCase(emergency),
                          studentName: studentDisplayName,
                          onTap: () {
                            final matched = _findMatchingCase(emergency);
                            if (matched != null &&
                                widget.onOpenLiveEmergencyCase != null) {
                              widget.onOpenLiveEmergencyCase!(matched);
                            } else {
                              widget.onOpenLiveEmergency?.call(emergency);
                            }
                          },
                        ),
                        const SizedBox(height: 10),
                      ],
                    ],
                  ],
                ),
        ),
      ],
    );
  }

  ParentEmergencyCaseRecord? _findMatchingCase(
    StudentEmergencyRecord record,
  ) {
    final snap = widget.liveEmergencyCasesSnapshot;
    if (snap == null || !snap.isLoaded) return null;
    for (final c in snap.items) {
      if (c.studentUid == record.userId &&
          (c.eventId == record.id ||
              c.caseId == record.id ||
              (record.caseId != null && c.caseId == record.caseId) ||
              (c.lastEventId != null && c.lastEventId == record.id))) {
        return c;
      }
    }
    return null;
  }

  void _openTripDetailSheet(
    BuildContext context, {
    required StudentTripRecord trip,
    required String studentName,
  }) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: AppColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppRadii.header),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          child: _LiveTripDetailSheet(trip: trip, studentName: studentName),
        ),
      ),
    );
  }
}

class _LiveTripHistoryCard extends StatefulWidget {
  const _LiveTripHistoryCard({required this.trip, required this.onTap});

  final StudentTripRecord trip;
  final VoidCallback onTap;

  @override
  State<_LiveTripHistoryCard> createState() => _LiveTripHistoryCardState();
}

class _LiveTripHistoryCardState extends State<_LiveTripHistoryCard> {
  bool _isExpanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final trip = widget.trip;
    final statusColor = switch (trip.status) {
      StudentTripStatus.arrived => AppColors.successText,
      StudentTripStatus.helpRequested => AppColors.primary,
      StudentTripStatus.timeoutWarning ||
      StudentTripStatus.expired => AppColors.warning,
      StudentTripStatus.active ||
      StudentTripStatus.extended => AppColors.info,
      StudentTripStatus.cancelled ||
      StudentTripStatus.unknown => theme.colorScheme.onSurfaceVariant,
    };

    return SurfaceCard(
      onTap: widget.onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.route_rounded, color: statusColor),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      trip.destination,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${formatDateTime(context, trip.startedAt)} · Started',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              StatusPill(
                label: trip.status.displayLabel.toUpperCase(),
                color: statusColor,
                backgroundColor: AppColors.canvas,
              ),
              const SizedBox(width: 2),
              IconButton(
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                icon: Icon(
                  _isExpanded
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                  color: theme.colorScheme.onSurfaceVariant,
                  size: 20,
                ),
                onPressed: () {
                  setState(() => _isExpanded = !_isExpanded);
                },
              ),
            ],
          ),
          const Divider(height: 20),
          _TripEvent(
            icon: Icons.play_circle_outline_rounded,
            title: 'Trip Started',
            time: trip.startedAt,
          ),
          if (trip.status == StudentTripStatus.cancelled) ...[
            const SizedBox(height: 10),
            _TripEvent(
              icon: Icons.cancel_outlined,
              title: 'Trip Cancelled',
              time: trip.completedAt ?? trip.startedAt,
              color: AppColors.primary,
            ),
          ] else if (trip.completedAt != null) ...[
            const SizedBox(height: 10),
            _TripEvent(
              icon: Icons.flag_outlined,
              title: trip.status == StudentTripStatus.arrived
                  ? 'Safe Arrival Confirmed'
                  : 'Trip Completed',
              time: trip.completedAt!,
              color: statusColor,
            ),
          ],
          if (_isExpanded) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.canvas,
                borderRadius: BorderRadius.circular(AppRadii.input),
                border: Border.all(color: AppColors.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (trip.derivedExpectedArrivalAt != null)
                    InfoRow(
                      label: trip.isExpectedArrivalDerived
                          ? 'Estimated arrival'
                          : 'Expected arrival',
                      value: formatDateTime(context, trip.derivedExpectedArrivalAt!),
                    ),
                  InfoRow(
                    label: 'Estimated duration',
                    value: '${trip.estimatedTravelMinutes} min',
                  ),
                  if (trip.wasExtended)
                    const InfoRow(
                      label: 'Trip extended',
                      value: 'Yes (+15 min)',
                    ),
                  InfoRow(
                    label: 'Start location',
                    value: trip.startLocationDisplayText,
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _LiveTripDetailSheet extends StatelessWidget {
  const _LiveTripDetailSheet({required this.trip, required this.studentName});

  final StudentTripRecord trip;
  final String studentName;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(trip.destination, style: theme.textTheme.titleLarge),
        const SizedBox(height: 4),
        Text(
          'Read-only trip record',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const Divider(height: 24),
        InfoRow(label: 'Student', value: studentName),
        InfoRow(label: 'Status', value: trip.status.displayLabel),
        if (trip.status == StudentTripStatus.unknown)
          InfoRow(label: 'Recorded Status', value: trip.rawStatus),
        InfoRow(
          label: 'Started',
          value: formatDateTime(context, trip.startedAt),
        ),
        if (trip.derivedExpectedArrivalAt != null)
          InfoRow(
            label: trip.isExpectedArrivalDerived
                ? 'Estimated arrival (calculated)'
                : 'Estimated arrival',
            value: formatDateTime(context, trip.derivedExpectedArrivalAt!),
          ),
        if (trip.completedAt != null)
          InfoRow(
            label: 'Completed',
            value: formatDateTime(context, trip.completedAt!),
          ),
        InfoRow(
          label: 'Estimated duration',
          value: '${trip.estimatedTravelMinutes} min',
        ),
        if (trip.wasExtended)
          const InfoRow(label: 'Trip extended', value: 'Yes'),
        InfoRow(label: 'Start location', value: trip.startLocationDisplayText),
        const SizedBox(height: 14),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            onPressed: () => Navigator.of(context).pop(),
            style: TextButton.styleFrom(foregroundColor: AppColors.body),
            child: const Text('Close'),
          ),
        ),
      ],
    );
  }
}

class _LiveEmergencyHistoryCard extends StatelessWidget {
  const _LiveEmergencyHistoryCard({
    required this.record,
    this.caseRecord,
    required this.studentName,
    required this.onTap,
  });

  final StudentEmergencyRecord record;
  final ParentEmergencyCaseRecord? caseRecord;
  final String studentName;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (pillLabel, accentColor, badgeBackground) = caseRecord != null
        ? _casePillStyle(caseRecord!.status)
        : (
            record.rawStatus.toUpperCase(),
            AppColors.primary,
            AppColors.primaryContainer,
          );

    return SurfaceCard(
      onTap: onTap,
      padding: EdgeInsets.zero,
      borderColor: accentColor,
      borderWidth: 1.5,
      child: Container(
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: accentColor, width: 5)),
        ),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.warning_amber_rounded,
                  color: accentColor,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    caseRecord?.displayTypeLabel ?? record.displayTypeLabel,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                StatusPill(
                  label: pillLabel,
                  color: accentColor,
                  backgroundColor: badgeBackground,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              studentName,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              formatDateTime(
                context,
                caseRecord?.triggeredAt ?? record.triggeredAt,
              ),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              caseRecord?.locationDisplayText ?? record.locationDisplayText,
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }

  static (String, Color, Color) _casePillStyle(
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
}

class _TripHistoryCard extends StatelessWidget {
  const _TripHistoryCard({required this.trip});

  final TripRecord trip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SurfaceCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.route_rounded, color: theme.colorScheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  trip.destination,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                MaterialLocalizations.of(
                  context,
                ).formatShortDate(trip.startedAt),
                style: theme.textTheme.labelSmall,
              ),
            ],
          ),
          const Divider(height: 22),
          _TripEvent(
            icon: Icons.play_circle_outline_rounded,
            title: 'Trip Started',
            time: trip.startedAt,
          ),
          if (trip.arrivedAt != null) ...[
            const SizedBox(height: 12),
            _TripEvent(
              icon: Icons.check_circle_outline_rounded,
              title: 'Safe Arrival',
              time: trip.arrivedAt!,
              color: AppColors.successText,
            ),
          ],
        ],
      ),
    );
  }
}

class _TripEvent extends StatelessWidget {
  const _TripEvent({
    required this.icon,
    required this.title,
    required this.time,
    this.color,
  });

  final IconData icon;
  final String title;
  final DateTime time;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final eventColor = color ?? theme.colorScheme.primary;
    return Row(
      children: [
        Icon(icon, size: 19, color: eventColor),
        const SizedBox(width: 8),
        Expanded(child: Text(title, style: theme.textTheme.bodyMedium)),
        Text(
          MaterialLocalizations.of(
            context,
          ).formatTimeOfDay(TimeOfDay.fromDateTime(time)),
          style: theme.textTheme.bodySmall,
        ),
      ],
    );
  }
}

class _HistoryEmptyState extends StatelessWidget {
  const _HistoryEmptyState({
    this.message = 'Completed trips and resolved emergencies will appear here.',
  });

  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.history_rounded,
              size: 46,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 12),
            Text('No History Yet', style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
