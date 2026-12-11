import 'package:flutter/material.dart';

import '../models/parent_demo_data.dart';
import '../services/parent_student_data_service.dart';
import '../theme/app_theme.dart';
import '../widgets/activity_card.dart';
import '../widgets/activity_detail_sheet.dart';
import '../widgets/inverted_header_scaffold.dart';
import '../widgets/ui_helpers.dart';

class UpdatesScreen extends StatefulWidget {
  const UpdatesScreen({
    required this.updates,
    required this.studentName,
    required this.trips,
    required this.onOpenUpdate,
    this.liveTripsSnapshot,
    this.liveEmergenciesSnapshot,
    this.selectedStudentUid,
    this.isStudentLinked = true,
    this.isOffline = false,
    super.key,
  });

  final List<ParentUpdate> updates;
  final String studentName;
  final List<TripRecord> trips;
  final ValueChanged<ParentUpdate> onOpenUpdate;
  final StudentDataSnapshot<StudentTripRecord>? liveTripsSnapshot;
  final StudentDataSnapshot<StudentEmergencyRecord>? liveEmergenciesSnapshot;
  final String? selectedStudentUid;
  final bool isStudentLinked;
  final bool isOffline;

  bool get isLiveMode =>
      liveTripsSnapshot != null || liveEmergenciesSnapshot != null;

  @override
  State<UpdatesScreen> createState() => _UpdatesScreenState();
}

class _UpdatesScreenState extends State<UpdatesScreen> {
  bool _showOnlyNew = false;
  final Set<String> _seenUpdateIds = <String>{};

  @override
  void didUpdateWidget(covariant UpdatesScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Clear local seen state immediately on Student switch or unlink so state
    // never bleeds across Students.
    if (oldWidget.selectedStudentUid != widget.selectedStudentUid ||
        !widget.isStudentLinked) {
      _seenUpdateIds.clear();
    }
  }

  @override
  Widget build(BuildContext context) {
    final subtitle = widget.studentName.trim().isNotEmpty
        ? 'Trip updates for ${widget.studentName}.'
        : 'Stay informed about your student’s trips.';

    return InvertedHeaderScaffold(
      headerHeight: 104,
      header: PageHeader(title: 'Updates', subtitle: subtitle),
      body: widget.isLiveMode
          ? _buildLiveBody(context)
          : _buildLegacyBody(context),
    );
  }

  Widget _buildLegacyBody(BuildContext context) {
    final visibleUpdates = widget.updates
        .where((update) => !_showOnlyNew || !update.isSeen)
        .toList();

    return Column(
      children: [
        _buildFilterBar(),
        Expanded(
          child: visibleUpdates.isEmpty
              ? const _UpdatesEmptyState()
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  itemCount: visibleUpdates.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 12),
                  itemBuilder: (context, index) {
                    final update = visibleUpdates[index];
                    return ActivityCard(
                      update: update,
                      onTap: () => _openLegacyUpdate(context, update),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildLiveBody(BuildContext context) {
    final theme = Theme.of(context);
    final tSnap = widget.liveTripsSnapshot;
    final eSnap = widget.liveEmergenciesSnapshot;

    if (!widget.isStudentLinked) {
      return Column(
        children: [
          _buildFilterBar(),
          const Expanded(
            child: _UpdatesEmptyState(
              message: 'Link a student account to view trip and safety updates.',
            ),
          ),
        ],
      );
    }

    final isLoading =
        (tSnap == null || tSnap.isLoading) &&
        (eSnap == null || eSnap.isLoading);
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
                    Text('Loading updates...'),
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
    final bothErrored = (tSnap?.isError ?? false) && (eSnap?.isError ?? false);

    if (isPermissionDenied || bothErrored) {
      final errorMessage = isPermissionDenied
          ? (tSnap?.isPermissionDenied == true
                ? tSnap?.errorMessage
                : eSnap?.errorMessage)
          : (tSnap?.errorMessage ?? eSnap?.errorMessage);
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
                          errorMessage ?? 'Unable to load updates right now.',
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

    final liveTrips = tSnap != null && tSnap.isLoaded
        ? tSnap.items
        : const <StudentTripRecord>[];
    final liveEmergencies = eSnap != null && eSnap.isLoaded
        ? eSnap.items
        : const <StudentEmergencyRecord>[];

    final allDerived = buildDerivedParentUpdates(
      trips: liveTrips,
      emergencies: liveEmergencies,
      studentDisplayName: widget.studentName,
    );
    final visibleUpdates = allDerived
        .where((u) => !_showOnlyNew || !_seenUpdateIds.contains(u.id))
        .toList();

    final showCacheBanner =
        widget.isOffline ||
        (tSnap?.isFromCache ?? false) ||
        (eSnap?.isFromCache ?? false);
    final partialErrorMessage = (tSnap?.isError ?? false)
        ? tSnap?.errorMessage
        : (eSnap?.isError ?? false)
        ? eSnap?.errorMessage
        : null;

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
                      'Showing cached updates. Live updates will resume when online.',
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
          child: visibleUpdates.isEmpty
              ? _UpdatesEmptyState(
                  message: _showOnlyNew && allDerived.isNotEmpty
                      ? 'All current updates have been viewed.'
                      : 'Trip and emergency updates will appear here.',
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  itemCount: visibleUpdates.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 12),
                  itemBuilder: (context, index) {
                    final update = visibleUpdates[index];
                    final isSeen = _seenUpdateIds.contains(update.id);
                    return _LiveDerivedUpdateCard(
                      update: update,
                      isSeen: isSeen,
                      onTap: () => _openLiveUpdate(
                        context,
                        update: update,
                        trips: liveTrips,
                        emergencies: liveEmergencies,
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildFilterBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
      child: SegmentedButton<bool>(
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
            value: false,
            label: Text('All', maxLines: 1, softWrap: false),
          ),
          ButtonSegment(
            value: true,
            label: Text('New', maxLines: 1, softWrap: false),
          ),
        ],
        selected: {_showOnlyNew},
        onSelectionChanged: (selection) {
          setState(() => _showOnlyNew = selection.first);
        },
      ),
    );
  }

  void _openLegacyUpdate(BuildContext context, ParentUpdate update) {
    widget.onOpenUpdate(update);
    final visibleUpdate = update.copyWith(isSeen: true);
    showActivityDetailSheet(
      context,
      update: visibleUpdate,
      studentName: widget.studentName,
      trip: _tripForUpdate(update),
    );
  }

  TripRecord? _tripForUpdate(ParentUpdate update) {
    for (final trip in widget.trips) {
      if (trip.id == update.tripId) return trip;
    }
    return null;
  }

  void _openLiveUpdate(
    BuildContext context, {
    required ParentDerivedUpdate update,
    required List<StudentTripRecord> trips,
    required List<StudentEmergencyRecord> emergencies,
  }) {
    setState(() {
      _seenUpdateIds.add(update.id);
    });

    StudentTripRecord? matchedTrip;
    if (update.tripId != null) {
      for (final t in trips) {
        if (t.id == update.tripId) {
          matchedTrip = t;
          break;
        }
      }
    }

    StudentEmergencyRecord? matchedEmergency;
    if (update.isEmergency) {
      for (final e in emergencies) {
        if (e.id == update.sourceDocumentId) {
          matchedEmergency = e;
          break;
        }
      }
    }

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
          child: _LiveUpdateDetailSheet(
            update: update,
            studentName: widget.studentName.trim().isNotEmpty
                ? widget.studentName.trim()
                : 'Student',
            trip: matchedTrip,
            emergency: matchedEmergency,
          ),
        ),
      ),
    );
  }
}

class _LiveDerivedUpdateCard extends StatelessWidget {
  const _LiveDerivedUpdateCard({
    required this.update,
    required this.isSeen,
    required this.onTap,
  });

  final ParentDerivedUpdate update;
  final bool isSeen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (IconData icon, Color accent, Color bg) = switch (update.kind) {
      ParentDerivedUpdateKind.emergencySos ||
      ParentDerivedUpdateKind.emergencyTimeoutEscalation ||
      ParentDerivedUpdateKind.emergencyAlert ||
      ParentDerivedUpdateKind.helpRequested => (
        Icons.warning_amber_rounded,
        AppColors.primary,
        AppColors.primaryContainer,
      ),
      ParentDerivedUpdateKind.tripArrived => (
        Icons.check_rounded,
        AppColors.successText,
        AppColors.successBackground,
      ),
      ParentDerivedUpdateKind.timeoutWarning ||
      ParentDerivedUpdateKind.tripExpired => (
        Icons.schedule_rounded,
        AppColors.warning,
        AppColors.warningBackground,
      ),
      _ => (
        Icons.directions_walk_rounded,
        AppColors.info,
        AppColors.infoBackground,
      ),
    };

    return SurfaceCard(
      onTap: onTap,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            backgroundColor: bg,
            child: Icon(icon, color: accent),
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
                        update.title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (!isSeen)
                      const StatusPill(
                        label: 'NEW',
                        color: AppColors.primary,
                        backgroundColor: AppColors.primaryContainer,
                      )
                    else
                      Text(
                        'SEEN',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(update.description, style: theme.textTheme.bodySmall),
                const SizedBox(height: 6),
                Text(
                  formatDateTime(context, update.occurredAt),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _LiveUpdateDetailSheet extends StatelessWidget {
  const _LiveUpdateDetailSheet({
    required this.update,
    required this.studentName,
    this.trip,
    this.emergency,
  });

  final ParentDerivedUpdate update;
  final String studentName;
  final StudentTripRecord? trip;
  final StudentEmergencyRecord? emergency;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(update.title, style: theme.textTheme.titleLarge),
        const SizedBox(height: 8),
        Text(update.description, style: theme.textTheme.bodyMedium),
        const Divider(height: 24),
        InfoRow(label: 'Student', value: studentName),
        InfoRow(
          label: 'Recorded',
          value: formatDateTime(context, update.occurredAt),
        ),
        if (trip != null) ...[
          InfoRow(label: 'Destination', value: trip!.destination),
          InfoRow(label: 'Trip Status', value: trip!.status.displayLabel),
          if (trip!.derivedExpectedArrivalAt != null)
            InfoRow(
              label: trip!.isExpectedArrivalDerived
                  ? 'Estimated arrival (calculated)'
                  : 'Estimated arrival',
              value: formatDateTime(context, trip!.derivedExpectedArrivalAt!),
            ),
          if (trip!.completedAt != null)
            InfoRow(
              label: 'Completed',
              value: formatDateTime(context, trip!.completedAt!),
            ),
          InfoRow(
            label: 'Start location',
            value: trip!.startLocationDisplayText,
          ),
        ],
        if (emergency != null) ...[
          InfoRow(label: 'Emergency Type', value: emergency!.displayTypeLabel),
          InfoRow(
            label: 'Emergency Status',
            value: emergency!.rawStatus.toUpperCase(),
          ),
          InfoRow(label: 'Location', value: emergency!.locationDisplayText),
        ],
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

class _UpdatesEmptyState extends StatelessWidget {
  const _UpdatesEmptyState({
    this.message = 'Trip and safe-arrival updates will appear here.',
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
            const Icon(
              Icons.notifications_none_rounded,
              size: 44,
              color: AppColors.info,
            ),
            const SizedBox(height: 12),
            Text('No Updates Yet', style: theme.textTheme.titleMedium),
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
