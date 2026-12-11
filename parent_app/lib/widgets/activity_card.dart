import 'package:flutter/material.dart';

import '../models/parent_demo_data.dart';
import '../theme/app_theme.dart';
import 'ui_helpers.dart';

class ActivityCard extends StatelessWidget {
  const ActivityCard({required this.update, required this.onTap, super.key});

  final ParentUpdate update;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isArrival = update.title == 'Safe Arrival Confirmed';
    final accent = isArrival ? AppColors.successText : AppColors.info;

    return SurfaceCard(
      onTap: onTap,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            backgroundColor: isArrival
                ? AppColors.successBackground
                : AppColors.infoBackground,
            child: Icon(
              isArrival ? Icons.check_rounded : Icons.directions_walk_rounded,
              color: accent,
            ),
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
                    if (!update.isSeen)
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
