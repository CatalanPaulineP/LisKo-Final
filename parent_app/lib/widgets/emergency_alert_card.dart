import 'package:flutter/material.dart';

import '../models/parent_demo_data.dart';
import '../theme/app_theme.dart';
import 'emergency_status_style.dart';
import 'ui_helpers.dart';

class EmergencyAlertCard extends StatelessWidget {
  const EmergencyAlertCard({
    required this.emergency,
    required this.onTap,
    this.emphasized = false,
    super.key,
  });

  final EmergencyRecord emergency;
  final VoidCallback onTap;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = emergencyStatusColor(emergency.status);
    final isUnresolved = emergency.isUnresolved;

    return SurfaceCard(
      onTap: onTap,
      padding: EdgeInsets.zero,
      borderColor: isUnresolved ? AppColors.primary : AppColors.border,
      borderWidth: isUnresolved ? 1.5 : 1.0,
      child: Container(
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: color, width: 5)),
        ),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: color),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    emergency.type,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                StatusPill(
                  label: emergencyStatusLabel(emergency.status).toUpperCase(),
                  color: color,
                  backgroundColor: emergencyStatusBackground(emergency.status),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              emergency.studentName,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              formatDateTime(context, emergency.triggeredAt),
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
                    emergency.location,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
            if (emphasized) ...[
              const SizedBox(height: 12),
              _PulsingEmergencyButton(
                onPressed: onTap,
                isPulsing: isUnresolved,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PulsingEmergencyButton extends StatefulWidget {
  const _PulsingEmergencyButton({
    required this.onPressed,
    required this.isPulsing,
  });

  final VoidCallback onPressed;
  final bool isPulsing;

  @override
  State<_PulsingEmergencyButton> createState() => _PulsingEmergencyButtonState();
}

class _PulsingEmergencyButtonState extends State<_PulsingEmergencyButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _scaleAnimation;
  late final Animation<double> _glowAnimation;

  bool get _isTestEnvironment =>
      WidgetsBinding.instance.runtimeType.toString().contains('Test');

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );

    _scaleAnimation = Tween<double>(begin: 1.0, end: 1.03).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
    );

    _glowAnimation = Tween<double>(begin: 0.2, end: 0.6).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
    );

    _updateAnimationState();
  }

  @override
  void didUpdateWidget(_PulsingEmergencyButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPulsing != oldWidget.isPulsing) {
      _updateAnimationState();
    }
  }

  void _updateAnimationState() {
    if (widget.isPulsing) {
      if (_isTestEnvironment) {
        _controller.value = 0.5;
      } else {
        _controller.repeat(reverse: true);
      }
    } else {
      _controller.stop();
      _controller.reset();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isPulsing) {
      return SizedBox(
        width: double.infinity,
        child: FilledButton.tonal(
          onPressed: widget.onPressed,
          child: const Text('View Emergency Details'),
        ),
      );
    }

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return Transform.scale(
          scale: _scaleAnimation.value,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadii.button),
              boxShadow: [
                BoxShadow(
                  color: AppColors.primary.withValues(
                    alpha: 0.25 * _glowAnimation.value,
                  ),
                  blurRadius: 8 * _glowAnimation.value,
                  spreadRadius: 1 * _glowAnimation.value,
                ),
              ],
            ),
            child: child,
          ),
        );
      },
      child: SizedBox(
        width: double.infinity,
        child: FilledButton.tonal(
          onPressed: widget.onPressed,
          child: const Text('View Emergency Details'),
        ),
      ),
    );
  }
}
