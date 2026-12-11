import 'package:flutter/material.dart';

import '../models/parent_demo_data.dart';
import '../theme/app_theme.dart';
import 'ui_helpers.dart';

class TripStatusCard extends StatelessWidget {
  const TripStatusCard({required this.status, required this.trip, super.key});

  final TripStatus status;
  final TripRecord trip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final statusColor = switch (status) {
      TripStatus.noActiveTrip => theme.colorScheme.onSurfaceVariant,
      TripStatus.inProgress => theme.colorScheme.primary,
      TripStatus.safeArrival => AppColors.successText,
    };

    return SurfaceCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'CURRENT TRIP',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    letterSpacing: 0.7,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Icon(Icons.route_rounded, color: statusColor),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            tripStatusLabel(status),
            style: theme.textTheme.titleMedium?.copyWith(
              color: statusColor,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          if (status == TripStatus.noActiveTrip)
            Text(
              'Your student’s next trip will appear here.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            )
          else ...[
            InfoRow(label: 'Destination', value: trip.destination),
            InfoRow(
              label: 'Started',
              value: formatDateTime(context, trip.startedAt),
            ),
            if (status == TripStatus.inProgress)
              InfoRow(
                label: 'Estimated arrival',
                value: formatDateTime(context, trip.expectedArrival),
              ),
            if (status == TripStatus.safeArrival)
              InfoRow(
                label: 'Arrived safely',
                value: formatDateTime(
                  context,
                  trip.arrivedAt ?? DateTime.now(),
                ),
              ),
            if (status == TripStatus.inProgress)
              InfoRow(label: 'Last location', value: trip.lastLocation),
          ],
        ],
      ),
    );
  }
}
