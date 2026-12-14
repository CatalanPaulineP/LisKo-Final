import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../constants/app_colors.dart';
import '../services/student_emergency_lock_service.dart';

/// Dedicated full-screen page displaying authoritative Emergency Details for
/// the Student app.
///
/// Observes the single live [lockStateListenable] owned by HomeScreenState so
/// no duplicate Firestore listeners are created and back navigation always
/// preserves authoritative state.
class StudentEmergencyDetailsScreen extends StatefulWidget {
  const StudentEmergencyDetailsScreen({
    super.key,
    required this.lockStateListenable,
    required this.onSelfResolveCase,
  });

  final ValueListenable<StudentEmergencyLockState> lockStateListenable;
  final Future<StudentSelfResolutionResult> Function(String caseId)
      onSelfResolveCase;

  @override
  State<StudentEmergencyDetailsScreen> createState() =>
      _StudentEmergencyDetailsScreenState();
}

class _StudentEmergencyDetailsScreenState
    extends State<StudentEmergencyDetailsScreen> {
  static const Color _successGreen = Color(0xFF10B981);

  bool _isResolving = false;
  String? _resolutionError;

  String _formatDateTime(DateTime dt) {
    const months = <String>[
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final local = dt.toLocal();
    final month = months[local.month - 1];
    final hour12 = local.hour == 0
        ? 12
        : (local.hour > 12 ? local.hour - 12 : local.hour);
    final minute = local.minute.toString().padLeft(2, '0');
    final period = local.hour >= 12 ? 'PM' : 'AM';
    return '$month ${local.day}, ${local.year} • $hour12:$minute $period';
  }

  String _formatEmergencyType(String rawType) {
    switch (rawType.trim().toUpperCase()) {
      case 'SOS':
        return 'Manual SOS';
      case 'TIMEOUT_ESCALATION':
        return 'Safety Check Timeout';
      default:
        return rawType.trim();
    }
  }

  (String label, Color color, Color bg) _statusBadge(
    StudentEmergencyLockState state,
  ) {
    if (!state.isLocked) {
      return ('RESOLVED', _successGreen, _successGreen.withValues(alpha: 0.12));
    }
    final status = (state.primaryActiveCase?.status ?? '').trim().toLowerCase();
    switch (status) {
      case 'seen':
        return (
          'SEEN',
          const Color(0xFFD97706),
          const Color(0xFFFEF3C7),
        );
      case 'acknowledged':
        return (
          'ACKNOWLEDGED',
          const Color(0xFF1D4ED8),
          const Color(0xFFDBEAFE),
        );
      case 'new':
        return (
          'NEW',
          AppColors.primary,
          AppColors.primary.withValues(alpha: 0.12),
        );
      default:
        return (
          'ACTIVE',
          AppColors.primary,
          AppColors.primary.withValues(alpha: 0.12),
        );
    }
  }

  String _statusLabel(StudentEmergencyLockState state) {
    if (!state.isLocked) return 'Resolved';
    final status = (state.primaryActiveCase?.status ?? '').trim().toLowerCase();
    switch (status) {
      case 'new':
        return 'New (Active)';
      case 'seen':
        return 'Seen by Parent/Guardian';
      case 'acknowledged':
        return 'Acknowledged by Parent/Guardian';
      case 'resolved':
        return 'Resolved';
      default:
        return 'Active';
    }
  }

  String _parentConnectionLabel(StudentEmergencyLockState state) {
    if (state.hasActiveParentLink == true) return 'Connected';
    if (state.hasActiveParentLink == false) return 'Not connected';
    return 'Verifying / unavailable';
  }

  String _selfResolutionEligibilityLabel(StudentEmergencyLockState state) {
    if (!state.isLocked) return 'Not needed (resolved)';
    if (state.canStudentSelfResolve) {
      return 'Eligible (no active Parent connected)';
    }
    if (state.hasActiveParentLink == true) {
      return 'Not eligible (Parent/Guardian connected)';
    }
    return 'Unavailable (awaiting server verification)';
  }

  Future<void> _handleResolvePressed(StudentEmergencyLockState state) async {
    if (_isResolving || !state.canStudentSelfResolve) return;

    final targetCaseId =
        state.primaryActiveCase?.caseId ??
        (state.lockingCaseIds.isNotEmpty ? state.lockingCaseIds.first : '');
    if (targetCaseId.isEmpty) return;

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Text(
          'Confirm You Are Safe',
          style: GoogleFonts.plusJakartaSans(
            fontSize: 18,
            fontWeight: FontWeight.w800,
            color: AppColors.header,
          ),
        ),
        content: Text(
          'No active Parent or Guardian is currently linked to your account. '
          'Confirm that you are safe to resolve this emergency and restore trip setup.',
          style: GoogleFonts.inter(
            fontSize: 14,
            color: AppColors.body,
            height: 1.45,
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('cancel-self-resolve-dialog-button'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(
              'Cancel',
              style: GoogleFonts.plusJakartaSans(
                fontWeight: FontWeight.w600,
                color: AppColors.body,
              ),
            ),
          ),
          ElevatedButton(
            key: const ValueKey('confirm-self-resolve-dialog-button'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: ElevatedButton.styleFrom(
              backgroundColor: _successGreen,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            child: Text(
              "Yes, I'm Safe — Resolve",
              style: GoogleFonts.plusJakartaSans(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() {
      _isResolving = true;
      _resolutionError = null;
    });

    try {
      final result = await widget.onSelfResolveCase(targetCaseId);
      if (!mounted) return;
      if (!result.isSuccess) {
        setState(() {
          _resolutionError =
              result.errorMessage ??
              'Unable to resolve emergency right now. Please try again.';
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _resolutionError =
            'Unable to resolve emergency right now. Please check your connection and try again.';
      });
    } finally {
      if (mounted) {
        setState(() => _isResolving = false);
      }
    }
  }

  Widget _buildInfoRow(String label, String value, {Color? valueColor}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 4,
            child: Text(
              label,
              style: GoogleFonts.inter(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: AppColors.body,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 6,
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: GoogleFonts.inter(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: valueColor ?? AppColors.header,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<StudentEmergencyLockState>(
      valueListenable: widget.lockStateListenable,
      builder: (context, state, _) {
        final (badgeLabel, badgeColor, badgeBg) = _statusBadge(state);
        final primaryCase = state.primaryActiveCase;
        final isLocked = state.isLocked;

        return Scaffold(
          backgroundColor: AppColors.canvas,
          appBar: AppBar(
            backgroundColor: Colors.white,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0.5,
            leading: IconButton(
              key: const ValueKey('emergency-details-back-button'),
              icon: const Icon(
                Icons.arrow_back_rounded,
                color: AppColors.header,
              ),
              tooltip: 'Back',
              onPressed: () => Navigator.of(context).pop(),
            ),
            title: Text(
              'Emergency Details',
              style: GoogleFonts.plusJakartaSans(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: AppColors.header,
              ),
            ),
            actions: [
              Padding(
                padding: const EdgeInsets.only(right: 16),
                child: Center(
                  child: Container(
                    key: const ValueKey('emergency-details-status-badge'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: badgeBg,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: badgeColor.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Text(
                      badgeLabel,
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: badgeColor,
                        letterSpacing: 0.4,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (isLocked)
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: AppColors.primary.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: AppColors.primary.withValues(alpha: 0.10),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.warning_amber_rounded,
                              color: AppColors.primary,
                              size: 22,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Active Emergency Alert',
                                  style: GoogleFonts.plusJakartaSans(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w800,
                                    color: AppColors.primary,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  'Your emergency alert is still active. Starting a new trip is temporarily restricted until this emergency is resolved.',
                                  style: GoogleFonts.inter(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w500,
                                    color: AppColors.header,
                                    height: 1.45,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    )
                  else
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: _successGreen.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: _successGreen.withValues(alpha: 0.12),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.check_circle_rounded,
                              color: _successGreen,
                              size: 22,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Emergency Resolved',
                                  style: GoogleFonts.plusJakartaSans(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w800,
                                    color: _successGreen,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  'This emergency has been resolved. Your emergency trip restriction has been cleared.',
                                  style: GoogleFonts.inter(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w500,
                                    color: AppColors.header,
                                    height: 1.45,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Emergency Information',
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w800,
                            color: AppColors.header,
                          ),
                        ),
                        const SizedBox(height: 8),
                        const Divider(height: 1, color: AppColors.border),
                        _buildInfoRow(
                          'Status',
                          _statusLabel(state),
                          valueColor: isLocked
                              ? AppColors.primary
                              : _successGreen,
                        ),
                        if (isLocked && primaryCase?.emergencyType != null) ...[
                          const Divider(height: 1, color: AppColors.border),
                          _buildInfoRow(
                            'Emergency Type',
                            _formatEmergencyType(primaryCase!.emergencyType!),
                          ),
                        ],
                        if (isLocked && primaryCase?.triggeredAt != null) ...[
                          const Divider(height: 1, color: AppColors.border),
                          _buildInfoRow(
                            'Created',
                            _formatDateTime(primaryCase!.triggeredAt!),
                          ),
                        ],
                        const Divider(height: 1, color: AppColors.border),
                        _buildInfoRow(
                          'Resolution State',
                          isLocked
                              ? (state.lockingCaseCount > 1
                                    ? 'Unresolved (${state.lockingCaseCount} active)'
                                    : 'Unresolved')
                              : 'Resolved',
                        ),
                        const Divider(height: 1, color: AppColors.border),
                        _buildInfoRow(
                          'Parent/Guardian',
                          _parentConnectionLabel(state),
                        ),
                        const Divider(height: 1, color: AppColors.border),
                        _buildInfoRow(
                          'Self-Resolution',
                          _selfResolutionEligibilityLabel(state),
                        ),
                      ],
                    ),
                  ),
                  if (_resolutionError != null) ...[
                    const SizedBox(height: 14),
                    Container(
                      key: const ValueKey('emergency-details-error-banner'),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: AppColors.primary.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(
                            Icons.error_outline_rounded,
                            color: AppColors.primary,
                            size: 20,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              _resolutionError!,
                              style: GoogleFonts.inter(
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                                color: AppColors.header,
                                height: 1.4,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  if (isLocked && state.canStudentSelfResolve) ...[
                    SizedBox(
                      height: 52,
                      child: ElevatedButton.icon(
                        key: const ValueKey(
                          'emergency-details-self-resolve-button',
                        ),
                        onPressed: _isResolving
                            ? null
                            : () => _handleResolvePressed(state),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.primary,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor: AppColors.primary.withValues(
                            alpha: 0.55,
                          ),
                          disabledForegroundColor: Colors.white,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        icon: _isResolving
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(
                                Icons.verified_user_rounded,
                                size: 20,
                              ),
                        label: Text(
                          _isResolving
                              ? 'Resolving Emergency...'
                              : "I'm Safe — Resolve SOS",
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'Because no active Parent or Guardian is connected, you can confirm that you are safe to resolve this emergency.',
                      textAlign: TextAlign.center,
                      style: GoogleFonts.inter(
                        fontSize: 12.5,
                        color: AppColors.body,
                        height: 1.4,
                      ),
                    ),
                  ] else if (isLocked && state.hasActiveParentLink == true) ...[
                    Container(
                      key: const ValueKey(
                        'emergency-details-parent-required-card',
                      ),
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: AppColors.border),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(
                            Icons.shield_outlined,
                            color: AppColors.header,
                            size: 20,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Your Parent or Guardian is actively connected. This emergency remains active and must be resolved by your Parent or Guardian before you can start a new trip.',
                              style: GoogleFonts.inter(
                                fontSize: 13.5,
                                color: AppColors.body,
                                height: 1.45,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ] else if (isLocked) ...[
                    Container(
                      key: const ValueKey(
                        'emergency-details-unverified-card',
                      ),
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: AppColors.border),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(
                            Icons.cloud_off_rounded,
                            color: AppColors.body,
                            size: 20,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Server verification is currently unavailable. Self-resolution cannot be authorized while offline or until your emergency status is confirmed by the server.',
                              style: GoogleFonts.inter(
                                fontSize: 13.5,
                                color: AppColors.body,
                                height: 1.45,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ] else ...[
                    SizedBox(
                      height: 50,
                      child: ElevatedButton(
                        key: const ValueKey(
                          'emergency-details-return-home-button',
                        ),
                        onPressed: () => Navigator.of(context).pop(),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _successGreen,
                          foregroundColor: Colors.white,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        child: Text(
                          'Return to Home',
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
