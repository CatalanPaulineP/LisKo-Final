import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../constants/app_colors.dart';

/// Floating modal displayed when a Student taps Set Up Trip / Start Trip
/// without an active Parent/Guardian connection.
///
/// Distinct from an emergency trip lock: this dialog never creates an emergency
/// case or lock. Its primary action navigates directly to the existing
/// Parent/Guardian linking screen.
class ParentConnectionRequiredDialog extends StatelessWidget {
  const ParentConnectionRequiredDialog({
    super.key,
    required this.onConnectParent,
  });

  final VoidCallback onConnectParent;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: AppColors.border),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 24, 22, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(
                alignment: Alignment.center,
                child: Container(
                  width: 54,
                  height: 54,
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.10),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.family_restroom_rounded,
                    color: AppColors.primary,
                    size: 28,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Parent/Guardian Connection Required',
                textAlign: TextAlign.center,
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: AppColors.header,
                  height: 1.25,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'You do not have an active Parent or Guardian connection right now.',
                textAlign: TextAlign.center,
                style: GoogleFonts.inter(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: AppColors.header,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Connecting a Parent or Guardian is required for trip monitoring so they can follow your trip status and receive safety alerts if you need help.',
                textAlign: TextAlign.center,
                style: GoogleFonts.inter(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w400,
                  color: AppColors.body,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 22),
              SizedBox(
                height: 48,
                child: ElevatedButton(
                  key: const ValueKey('connect-parent-guardian-button'),
                  onPressed: () {
                    Navigator.of(context).pop(true);
                    onConnectParent();
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(
                    'Connect Parent/Guardian',
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 44,
                child: TextButton(
                  key: const ValueKey('dismiss-parent-connection-modal-button'),
                  onPressed: () => Navigator.of(context).pop(false),
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.body,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(
                    'Not Now',
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Presents [ParentConnectionRequiredDialog] as a floating modal dialog.
Future<bool?> showParentConnectionRequiredModal(
  BuildContext context, {
  required VoidCallback onConnectParent,
}) {
  return showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (_) => ParentConnectionRequiredDialog(
      onConnectParent: onConnectParent,
    ),
  );
}
