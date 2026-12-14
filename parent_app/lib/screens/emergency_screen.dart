import 'package:flutter/material.dart';

import '../models/parent_demo_data.dart';
import '../services/parent_emergency_lifecycle_service.dart';
import '../services/parent_student_data_service.dart';
import '../theme/app_theme.dart';
import '../widgets/emergency_alert_card.dart';
import '../widgets/emergency_status_style.dart';
import '../widgets/inverted_header_scaffold.dart';
import '../widgets/ui_helpers.dart';

class EmergencyScreen extends StatelessWidget {
  const EmergencyScreen({
    required this.emergencies,
    required this.onOpenEmergency,
    this.studentName = '',
    this.liveEmergenciesSnapshot,
    this.onOpenLiveEmergency,
    this.liveEmergencyCasesSnapshot,
    this.onOpenLiveEmergencyCase,
    this.isStudentLinked = true,
    this.isOffline = false,
    super.key,
  });

  final List<EmergencyRecord> emergencies;
  final ValueChanged<EmergencyRecord> onOpenEmergency;
  final String studentName;
  final StudentDataSnapshot<StudentEmergencyRecord>? liveEmergenciesSnapshot;
  final ValueChanged<StudentEmergencyRecord>? onOpenLiveEmergency;
  final StudentDataSnapshot<ParentEmergencyCaseRecord>?
  liveEmergencyCasesSnapshot;
  final ValueChanged<ParentEmergencyCaseRecord>? onOpenLiveEmergencyCase;
  final bool isStudentLinked;
  final bool isOffline;

  @override
  Widget build(BuildContext context) {
    final subtitle = studentName.trim().isNotEmpty
        ? 'Emergency alerts for $studentName.'
        : 'Review emergency alerts for your linked student.';

    return InvertedHeaderScaffold(
      headerHeight: 104,
      header: PageHeader(title: 'Emergency', subtitle: subtitle),
      body:
          (liveEmergenciesSnapshot != null ||
              liveEmergencyCasesSnapshot != null)
          ? _buildLiveBody(
              context,
              eventsSnapshot: liveEmergenciesSnapshot,
              casesSnapshot: liveEmergencyCasesSnapshot,
            )
          : (emergencies.isEmpty
                ? const _EmergencyEmptyState()
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                    itemCount: emergencies.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 12),
                    itemBuilder: (context, index) {
                      final emergency = emergencies[index];
                      return EmergencyAlertCard(
                        emergency: emergency,
                        onTap: () => onOpenEmergency(emergency),
                      );
                    },
                  )),
    );
  }

  Widget _buildLiveBody(
    BuildContext context, {
    required StudentDataSnapshot<StudentEmergencyRecord>? eventsSnapshot,
    required StudentDataSnapshot<ParentEmergencyCaseRecord>? casesSnapshot,
  }) {
    final theme = Theme.of(context);

    if (!isStudentLinked) {
      return const _EmergencyEmptyState(
        message: 'Link a student account to view emergency alerts.',
      );
    }

    final eventsLoading = eventsSnapshot?.isLoading ?? false;
    final casesLoading = casesSnapshot?.isLoading ?? false;
    final hasLoadedCases =
        (casesSnapshot?.isLoaded ?? false) && casesSnapshot!.items.isNotEmpty;
    final hasLoadedEvents =
        (eventsSnapshot?.isLoaded ?? false) && eventsSnapshot!.items.isNotEmpty;

    if ((eventsLoading || casesLoading) &&
        !hasLoadedCases &&
        !hasLoadedEvents) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 12),
              Text('Loading emergency alerts...'),
            ],
          ),
        ),
      );
    }

    final eventsError = eventsSnapshot?.isError ?? false;
    final casesError = casesSnapshot?.isError ?? false;

    if ((eventsError && !hasLoadedCases) ||
        (casesError && !hasLoadedEvents && !hasLoadedCases)) {
      final isPermDenied =
          (casesSnapshot?.isPermissionDenied ?? false) ||
          (eventsSnapshot?.isPermissionDenied ?? false);
      final errorMsg =
          casesSnapshot?.errorMessage ??
          eventsSnapshot?.errorMessage ??
          'Unable to load emergency alerts right now.';
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: SurfaceCard(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  isPermDenied
                      ? Icons.lock_outline_rounded
                      : Icons.error_outline_rounded,
                  color: theme.colorScheme.error,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    errorMsg,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final showCacheBanner =
        isOffline ||
        (casesSnapshot?.isFromCache ?? false) ||
        (eventsSnapshot?.isFromCache ?? false);

    final cases = (casesSnapshot?.isLoaded ?? false)
        ? casesSnapshot!.items
        : const <ParentEmergencyCaseRecord>[];
    final matchedEventKeys = <(String, String)>{
      for (final c in cases) ...[
        (c.studentUid, c.eventId),
        (c.studentUid, c.caseId),
        if (c.lastEventId != null) (c.studentUid, c.lastEventId!),
      ],
    };
    final matchedCaseKeys = <(String, String)>{
      for (final c in cases) (c.studentUid, c.caseId),
    };
    final unmatchedEvents = (eventsSnapshot?.isLoaded ?? false)
        ? eventsSnapshot!.items
              .where(
                (e) =>
                    !matchedEventKeys.contains((e.userId, e.id)) &&
                    !(e.caseId != null &&
                        matchedCaseKeys.contains((e.userId, e.caseId!))),
              )
              .toList(growable: false)
        : const <StudentEmergencyRecord>[];

    if (cases.isEmpty && unmatchedEvents.isEmpty) {
      return Column(
        children: [
          if (showCacheBanner) _buildCacheBanner(theme),
          const Expanded(child: _EmergencyEmptyState()),
        ],
      );
    }

    final resolvedName = studentName.trim().isNotEmpty
        ? studentName.trim()
        : 'Student';

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        if (showCacheBanner) ...[
          _buildCacheBanner(theme, padding: EdgeInsets.zero),
          const SizedBox(height: 12),
        ],
        if (casesError && casesSnapshot?.errorMessage != null) ...[
          SurfaceCard(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  casesSnapshot!.isPermissionDenied
                      ? Icons.lock_outline_rounded
                      : Icons.error_outline_rounded,
                  color: theme.colorScheme.error,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    casesSnapshot.errorMessage!,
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
        for (final caseRecord in cases) ...[
          _LiveEmergencyCaseCard(
            caseRecord: caseRecord,
            studentName: resolvedName,
            onTap: () => onOpenLiveEmergencyCase?.call(caseRecord),
          ),
          const SizedBox(height: 12),
        ],
        for (final record in unmatchedEvents) ...[
          _LiveEmergencyListCard(
            record: record,
            studentName: resolvedName,
            onTap: () => onOpenLiveEmergency?.call(record),
          ),
          const SizedBox(height: 12),
        ],
      ],
    );
  }

  Widget _buildCacheBanner(
    ThemeData theme, {
    EdgeInsetsGeometry padding = const EdgeInsets.fromLTRB(16, 12, 16, 0),
  }) {
    return Padding(
      padding: padding,
      child: SurfaceCard(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.wifi_off_rounded, color: AppColors.warning),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Showing cached emergency records. Live updates will resume when online.',
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LiveEmergencyCaseCard extends StatelessWidget {
  const _LiveEmergencyCaseCard({
    required this.caseRecord,
    required this.studentName,
    required this.onTap,
  });

  final ParentEmergencyCaseRecord caseRecord;
  final String studentName;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (accentColor, badgeBackground) = _caseStatusColors(caseRecord.status);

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
                Icon(Icons.warning_amber_rounded, color: accentColor),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    caseRecord.displayTypeLabel,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                StatusPill(
                  label: caseRecord.status.displayLabel.toUpperCase(),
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
              formatDateTime(context, caseRecord.triggeredAt),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.location_on_outlined,
                  size: 17,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    caseRecord.locationDisplayText,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static (Color, Color) _caseStatusColors(ParentEmergencyCaseStatus status) {
    return switch (status) {
      ParentEmergencyCaseStatus.newCase => (
        emergencyStatusColor(EmergencyStatus.newAlert),
        emergencyStatusBackground(EmergencyStatus.newAlert),
      ),
      ParentEmergencyCaseStatus.seen => (
        emergencyStatusColor(EmergencyStatus.seen),
        emergencyStatusBackground(EmergencyStatus.seen),
      ),
      ParentEmergencyCaseStatus.acknowledged => (
        emergencyStatusColor(EmergencyStatus.acknowledged),
        emergencyStatusBackground(EmergencyStatus.acknowledged),
      ),
      ParentEmergencyCaseStatus.resolved => (
        emergencyStatusColor(EmergencyStatus.resolved),
        emergencyStatusBackground(EmergencyStatus.resolved),
      ),
      ParentEmergencyCaseStatus.unknown => (
        AppColors.body,
        AppColors.subtleBorder,
      ),
    };
  }
}

class _LiveEmergencyListCard extends StatelessWidget {
  const _LiveEmergencyListCard({
    required this.record,
    required this.studentName,
    required this.onTap,
  });

  final StudentEmergencyRecord record;
  final String studentName;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return SurfaceCard(
      onTap: onTap,
      padding: EdgeInsets.zero,
      borderColor: AppColors.primary,
      borderWidth: 1.5,
      child: Container(
        decoration: const BoxDecoration(
          border: Border(left: BorderSide(color: AppColors.primary, width: 5)),
        ),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.warning_amber_rounded,
                  color: AppColors.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    record.displayTypeLabel,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                StatusPill(
                  label: record.rawStatus.toUpperCase(),
                  color: AppColors.primary,
                  backgroundColor: AppColors.primaryContainer,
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
              formatDateTime(context, record.triggeredAt),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.location_on_outlined,
                  size: 17,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    record.locationDisplayText,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _EmergencyEmptyState extends StatelessWidget {
  const _EmergencyEmptyState({
    this.message = 'Alerts from your linked student will appear here.',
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
              Icons.health_and_safety_outlined,
              size: 46,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 12),
            Text('No Emergency Alerts', style: theme.textTheme.titleMedium),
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
