import 'package:flutter/material.dart';

import '../models/parent_demo_data.dart';
import '../theme/app_theme.dart';
import 'ui_helpers.dart';

Future<void> showActivityDetailSheet(
  BuildContext context, {
  required ParentUpdate update,
  required String studentName,
  TripRecord? trip,
}) {
  return showModalBottomSheet<void>(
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
    builder: (context) => SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.82,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          child: ActivityDetailSheet(
            update: update,
            studentName: studentName,
            trip: trip,
          ),
        ),
      ),
    ),
  );
}

class ActivityDetailSheet extends StatelessWidget {
  const ActivityDetailSheet({
    required this.update,
    required this.studentName,
    this.trip,
    super.key,
  });

  final ParentUpdate update;
  final String studentName;
  final TripRecord? trip;

  @override
  Widget build(BuildContext context) {
    final isArrival = update.title == 'Safe Arrival Confirmed';
    final accent = isArrival ? AppColors.successText : AppColors.info;
    final accentBackground = isArrival
        ? AppColors.successBackground
        : AppColors.infoBackground;
    final textTheme = Theme.of(context).textTheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CircleAvatar(
              radius: 24,
              backgroundColor: accentBackground,
              child: Icon(
                isArrival ? Icons.check_rounded : Icons.route_rounded,
                color: accent,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(update.title, style: textTheme.titleLarge),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        StatusPill(
                          label: isArrival ? 'SAFE ARRIVAL' : 'TRIP STARTED',
                          color: accent,
                          backgroundColor: accentBackground,
                        ),
                        StatusPill(
                          label: update.isSeen ? 'SEEN' : 'NEW',
                          color: update.isSeen
                              ? AppColors.body
                              : AppColors.warning,
                          backgroundColor: update.isSeen
                              ? AppColors.canvas
                              : AppColors.warningBackground,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        Text(update.description, style: textTheme.bodyMedium),
        const SizedBox(height: 12),
        InfoRow(label: 'Student', value: studentName),
        if (trip != null) ...[
          InfoRow(label: 'Destination', value: trip!.destination),
          if (isArrival)
            InfoRow(
              label: 'Arrived',
              value: formatDateTime(
                context,
                trip!.arrivedAt ?? update.occurredAt,
              ),
            )
          else ...[
            InfoRow(
              label: 'Started',
              value: formatDateTime(context, update.occurredAt),
            ),
            InfoRow(
              label: 'Estimated arrival',
              value: formatDateTime(context, trip!.expectedArrival),
            ),
            if (trip!.lastLocation.isNotEmpty)
              InfoRow(label: 'Last location', value: trip!.lastLocation),
          ],
        ] else
          InfoRow(
            label: isArrival ? 'Arrived' : 'Time',
            value: formatDateTime(context, update.occurredAt),
          ),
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
