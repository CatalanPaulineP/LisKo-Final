import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../constants/app_colors.dart';

/// Reusable Inverted Header Scaffold for LisKo Student App matching the Parent App
/// reference design.
///
/// Geometry Architecture:
/// - Navy `#1E2634` header background spans `topInset + headerHeight + sheetRadius`.
/// - Header content sits in `topInset` to `topInset + headerHeight`, ensuring 100% clearance.
/// - White/Canvas body sheet starts at `topInset + headerHeight` with top rounded corners
///   (`Radius.circular(24.0)`) overlapping the extra navy background below `headerHeight`.
class InvertedHeaderScaffold extends StatelessWidget {
  const InvertedHeaderScaffold({
    required this.header,
    required this.body,
    required this.headerHeight,
    this.backgroundColor = AppColors.canvas,
    this.headerBackgroundColor = AppColors.header,
    super.key,
  });

  final Widget header;
  final Widget body;
  final double headerHeight;
  final Color backgroundColor;
  final Color headerBackgroundColor;

  static const double sheetRadius = 24.0;

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;
    final sheetTop = topInset + headerHeight;

    return Scaffold(
      backgroundColor: headerBackgroundColor,
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value: const SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: Brightness.light,
          statusBarBrightness: Brightness.dark,
          systemNavigationBarColor: AppColors.canvas,
          systemNavigationBarIconBrightness: Brightness.dark,
        ),
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            // Layer 1: Solid navy background extending behind header content + sheet transition area
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: topInset + headerHeight + sheetRadius,
              child: ColoredBox(color: headerBackgroundColor),
            ),

            // Layer 2: Header content positioned strictly above sheetTop for 100% safe clearance
            Positioned(
              top: topInset,
              left: 0,
              right: 0,
              height: headerHeight,
              child: header,
            ),

            // Layer 3: White body sheet starting at sheetTop with 24px top rounded corners
            Positioned(
              top: sheetTop,
              left: 0,
              right: 0,
              bottom: 0,
              child: ClipRRect(
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(sheetRadius),
                ),
                child: ColoredBox(
                  color: backgroundColor,
                  child: Column(
                    children: [
                      const SizedBox(height: 16),
                      Expanded(child: SafeArea(top: false, child: body)),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Standardized Page Header widget for secondary screens.
class StudentPageHeader extends StatelessWidget {
  const StudentPageHeader({
    required this.title,
    this.subtitle,
    this.onBack,
    this.trailing,
    super.key,
  });

  final String title;
  final String? subtitle;
  final VoidCallback? onBack;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (onBack != null) ...[
            IconButton(
              onPressed: onBack,
              tooltip: 'Back',
              style: IconButton.styleFrom(
                foregroundColor: Colors.white,
                minimumSize: const Size(44, 44),
              ),
              icon: const Icon(Icons.arrow_back_rounded),
            ),
            const SizedBox(width: 4),
          ],
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.titleLarge?.copyWith(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodySmall?.copyWith(
                      color: Colors.white.withValues(alpha: 0.78),
                      fontSize: 12.5,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 8), trailing!],
        ],
      ),
    );
  }
}
