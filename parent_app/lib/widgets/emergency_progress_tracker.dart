import 'package:flutter/material.dart';

import '../models/parent_demo_data.dart';
import '../theme/app_theme.dart';
import 'emergency_status_style.dart';

class EmergencyProgressTracker extends StatelessWidget {
  const EmergencyProgressTracker({
    required this.emergency,
    this.initialStepLabel = 'Pending',
    super.key,
  });

  final EmergencyRecord emergency;
  final String initialStepLabel;

  @override
  Widget build(BuildContext context) {
    final steps = [
      (label: initialStepLabel, status: EmergencyStatus.newAlert),
      (label: 'Seen', status: EmergencyStatus.seen),
      (label: 'Acknowledged', status: EmergencyStatus.acknowledged),
      (label: 'Resolved', status: EmergencyStatus.resolved),
    ];
    final currentIndex = steps.indexWhere(
      (step) => step.status == emergency.status,
    );
    final activeIndex = currentIndex < 0 ? 0 : currentIndex;
    final timestamps = [
      emergency.triggeredAt,
      emergency.seenAt,
      emergency.acknowledgedAt,
      emergency.resolvedAt,
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        const indicatorSize = 26.0;
        return SizedBox(
          height: 66,
          child: Stack(
            children: [
              Positioned(
                left: constraints.maxWidth / 8,
                right: constraints.maxWidth / 8,
                top: indicatorSize / 2 - 1,
                child: Row(
                  children: [
                    for (var index = 0; index < steps.length - 1; index++)
                      Expanded(
                        child: Container(
                          height: 2,
                          color: index < activeIndex
                              ? AppColors.success
                              : AppColors.border,
                        ),
                      ),
                  ],
                ),
              ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var index = 0; index < steps.length; index++)
                    Expanded(
                      child: _ProgressStep(
                        label: steps[index].label,
                        index: index,
                        activeIndex: activeIndex,
                        statusColor: emergencyStatusColor(steps[index].status),
                        timestamp: timestamps[index],
                      ),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ProgressStep extends StatelessWidget {
  const _ProgressStep({
    required this.label,
    required this.index,
    required this.activeIndex,
    required this.statusColor,
    required this.timestamp,
  });

  final String label;
  final int index;
  final int activeIndex;
  final Color statusColor;
  final DateTime? timestamp;

  @override
  Widget build(BuildContext context) {
    final isComplete = index < activeIndex;
    final isCurrent = index == activeIndex;
    final indicatorColor = isComplete
        ? AppColors.successText
        : isCurrent
        ? statusColor
        : AppColors.white;
    final borderColor = isComplete || isCurrent
        ? indicatorColor
        : AppColors.subtleBorder;

    return Semantics(
      label: '$label${isCurrent ? ', current status' : ''}',
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 26,
            height: 26,
            decoration: BoxDecoration(
              color: indicatorColor,
              shape: BoxShape.circle,
              border: Border.all(color: borderColor, width: 1.5),
            ),
            alignment: Alignment.center,
            child: isComplete || (isCurrent && label == 'Resolved')
                ? const Icon(
                    Icons.check_rounded,
                    size: 15,
                    color: AppColors.white,
                  )
                : isCurrent
                ? const Icon(Icons.circle, size: 8, color: AppColors.white)
                : null,
          ),
          const SizedBox(height: 4),
          SizedBox(
            height: 13,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                maxLines: 1,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: isCurrent ? AppColors.header : AppColors.body,
                  fontSize: 10,
                  fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
          ),
          if (timestamp != null)
            SizedBox(
              height: 12,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  MaterialLocalizations.of(
                    context,
                  ).formatTimeOfDay(TimeOfDay.fromDateTime(timestamp!)),
                  maxLines: 1,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: AppColors.body,
                    fontSize: 9,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
