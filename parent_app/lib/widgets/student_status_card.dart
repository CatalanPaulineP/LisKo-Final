import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'ui_helpers.dart';

class StudentStatusCard extends StatelessWidget {
  const StudentStatusCard({
    required this.isLinked,
    required this.studentName,
    required this.school,
    required this.onLinkStudent,
    super.key,
  });

  final bool isLinked;
  final String studentName;
  final String school;
  final VoidCallback onLinkStudent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (!isLinked) {
      return SurfaceCard(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Icon(
              Icons.link_rounded,
              size: 36,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 10),
            Text(
              'No Student Account Linked Yet',
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Connect your student’s LisKo account to receive trip updates and emergency alerts.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            AppActionButton(
              onPressed: onLinkStudent,
              icon: Icons.link_rounded,
              label: 'Link Student Account',
              tone: ActionButtonTone.info,
            ),
          ],
        ),
      );
    }

    return SurfaceCard(
      child: Row(
        children: [
          CircleAvatar(
            radius: 25,
            backgroundColor: theme.colorScheme.primaryContainer,
            child: Text(
              studentName
                  .split(' ')
                  .take(2)
                  .map((part) => part.characters.first)
                  .join(),
              style: TextStyle(
                color: theme.colorScheme.onPrimaryContainer,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'LINKED STUDENT',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.primary,
                    letterSpacing: 0.7,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  studentName,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(school, style: theme.textTheme.bodySmall),
              ],
            ),
          ),
          const StatusPill(
            label: 'LINKED',
            color: AppColors.successText,
            backgroundColor: AppColors.successBackground,
          ),
        ],
      ),
    );
  }
}
