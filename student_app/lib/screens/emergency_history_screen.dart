// ==============================================================================
// Lisko Mobile Safety Application - Student Emergency History Screen
// File: lib/screens/emergency_history_screen.dart
//
// Role & Architectural Context:
// Read-only audit log view (`EmergencyHistoryScreen`) displaying the authenticated
// student's historical emergency cases from the `emergency_cases` Firestore collection.
//
// Features & Design Rules:
// - Read-Only: Viewing or opening case details performs zero Firestore writes or state mutations.
// - Status Badging: Color-coded badges for 'new', 'seen', 'acknowledged', and 'resolved'.
// - Detail Modal: Bottom sheet presenting timestamps, repeat counts, coordinates, and responder UID.
// - Concurrency & Null Safety: Safely handles missing/null optional fields, timestamps, and coordinates.
// ==============================================================================

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';

import '../constants/app_colors.dart';
import '../services/firebase_service.dart';
import '../widgets/inverted_header_scaffold.dart';

/// Screen displaying the student's historical emergency cases in a read-only list.
class EmergencyHistoryScreen extends StatelessWidget {
  const EmergencyHistoryScreen({
    super.key,
    this.emergencyCasesStreamOverride,
  });

  /// Optional stream override for unit/widget testing.
  final Stream<List<Map<String, dynamic>>>? emergencyCasesStreamOverride;

  @override
  Widget build(BuildContext context) {
    final stream = emergencyCasesStreamOverride ??
        FirebaseService().getStudentEmergencyCasesStream();

    return InvertedHeaderScaffold(
      headerHeight: 64,
      header: StudentPageHeader(
        title: 'Emergency History',
        subtitle: 'Audit record of past SOS alerts and responses.',
        onBack: () => Navigator.of(context).pop(),
      ),
      body: StreamBuilder<List<Map<String, dynamic>>>(
        stream: stream,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(color: AppColors.primary),
                    SizedBox(height: 12),
                    Text('Loading emergency records...'),
                  ],
                ),
              ),
            );
          }

          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.error_outline_rounded,
                      size: 40,
                      color: AppColors.primary,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Unable to load emergency history.',
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: AppColors.header,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${snapshot.error}',
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 12,
                        color: AppColors.body,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            );
          }

          final cases = snapshot.data ?? <Map<String, dynamic>>[];

          if (cases.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: const BoxDecoration(
                        color: Color(0xFFF1F5F9),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.shield_outlined,
                        size: 40,
                        color: AppColors.body,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'No Emergency History',
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: AppColors.header,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Past SOS alerts and emergency cases will be recorded here.',
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 13,
                        color: AppColors.body,
                        height: 1.4,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            );
          }

          return ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            itemCount: cases.length,
            separatorBuilder: (_, __) => const SizedBox(height: 12),
            itemBuilder: (context, index) {
              final caseData = cases[index];
              return _EmergencyCaseHistoryTile(
                caseData: caseData,
                onTap: () => _openDetailModal(context, caseData),
              );
            },
          );
        },
      ),
    );
  }

  void _openDetailModal(BuildContext context, Map<String, dynamic> caseData) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _EmergencyCaseDetailModal(caseData: caseData),
    );
  }
}

class _EmergencyCaseHistoryTile extends StatelessWidget {
  const _EmergencyCaseHistoryTile({
    required this.caseData,
    required this.onTap,
  });

  final Map<String, dynamic> caseData;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final rawType = (caseData['emergencyType'] as String?)?.trim() ?? 'SOS';
    final typeDisplay = rawType == 'TIMEOUT_ESCALATION'
        ? 'Safety Check Timeout'
        : (rawType.toUpperCase() == 'SOS' ? 'Manual SOS' : rawType);

    final statusRaw = (caseData['status'] as String?)?.trim() ?? 'new';
    final badgeStyle = _getStatusBadgeStyle(statusRaw);

    final createdAt = _parseDateTime(caseData['createdAt'] ?? caseData['triggeredAt']);
    final dateStr = createdAt != null
        ? DateFormat('MMM d, y • h:mm a').format(createdAt)
        : 'Date unavailable';

    final repeatCount = caseData['repeatCount'] is int
        ? caseData['repeatCount'] as int
        : 1;

    final lat = caseData['latitude'] as double?;
    final lng = caseData['longitude'] as double?;
    final hasCoords = lat != null && lng != null;

    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      elevation: 0,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          typeDisplay,
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: AppColors.header,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          dateStr,
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: AppColors.body,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: badgeStyle.backgroundColor,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      badgeStyle.label,
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: badgeStyle.textColor,
                      ),
                    ),
                  ),
                ],
              ),
              if (repeatCount > 1 || hasCoords) ...[
                const SizedBox(height: 12),
                const Divider(height: 1, color: AppColors.border),
                const SizedBox(height: 10),
                Row(
                  children: [
                    if (repeatCount > 1) ...[
                      const Icon(Icons.repeat_rounded, size: 14, color: AppColors.body),
                      const SizedBox(width: 4),
                      Text(
                        'Triggered $repeatCount times',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: AppColors.body,
                        ),
                      ),
                      if (hasCoords) const SizedBox(width: 12),
                    ],
                    if (hasCoords) ...[
                      const Icon(Icons.location_on_outlined, size: 14, color: AppColors.body),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          '${lat.toStringAsFixed(4)}°, ${lng.toStringAsFixed(4)}°',
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: AppColors.body,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _EmergencyCaseDetailModal extends StatelessWidget {
  const _EmergencyCaseDetailModal({required this.caseData});

  final Map<String, dynamic> caseData;

  @override
  Widget build(BuildContext context) {
    final rawType = (caseData['emergencyType'] as String?)?.trim() ?? 'SOS';
    final typeDisplay = rawType == 'TIMEOUT_ESCALATION'
        ? 'Safety Check Timeout'
        : (rawType.toUpperCase() == 'SOS' ? 'Manual SOS' : rawType);

    final statusRaw = (caseData['status'] as String?)?.trim() ?? 'new';
    final badgeStyle = _getStatusBadgeStyle(statusRaw);

    final createdAt = _parseDateTime(caseData['createdAt'] ?? caseData['triggeredAt']);
    final createdStr = createdAt != null
        ? DateFormat('MMMM d, y • h:mm:ss a').format(createdAt)
        : 'Date unavailable';

    final lastRepeatedAt = _parseDateTime(caseData['lastRepeatedAt']);
    final lastRepeatedStr = lastRepeatedAt != null
        ? DateFormat('MMMM d, y • h:mm:ss a').format(lastRepeatedAt)
        : null;

    final seenAt = _parseDateTime(caseData['seenAt']);
    final seenStr = seenAt != null
        ? DateFormat('MMMM d, y • h:mm:ss a').format(seenAt)
        : null;

    final acknowledgedAt = _parseDateTime(caseData['acknowledgedAt']);
    final acknowledgedStr = acknowledgedAt != null
        ? DateFormat('MMMM d, y • h:mm:ss a').format(acknowledgedAt)
        : null;

    final resolvedAt = _parseDateTime(caseData['resolvedAt']);
    final resolvedStr = resolvedAt != null
        ? DateFormat('MMMM d, y • h:mm:ss a').format(resolvedAt)
        : null;

    final repeatCount = caseData['repeatCount'] is int
        ? caseData['repeatCount'] as int
        : 1;

    final lat = caseData['latitude'] as double?;
    final lng = caseData['longitude'] as double?;
    final hasCoords = lat != null && lng != null;

    final resolverUid = caseData['resolvedByParentUid'] as String?;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      'Incident Details',
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: AppColors.header,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded, color: AppColors.body),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppColors.canvas,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.border),
                ),
                child: Column(
                  children: [
                    _buildDetailRow(
                      icon: Icons.shield_rounded,
                      label: 'Emergency Type',
                      value: typeDisplay,
                    ),
                    const Divider(height: 16, color: AppColors.border),
                    _buildDetailRow(
                      icon: Icons.info_outline_rounded,
                      label: 'Lifecycle Status',
                      valueWidget: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: badgeStyle.backgroundColor,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          badgeStyle.label,
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: badgeStyle.textColor,
                          ),
                        ),
                      ),
                    ),
                    const Divider(height: 16, color: AppColors.border),
                    _buildDetailRow(
                      icon: Icons.access_time_rounded,
                      label: 'First Triggered',
                      value: createdStr,
                    ),
                    if (lastRepeatedStr != null) ...[
                      const Divider(height: 16, color: AppColors.border),
                      _buildDetailRow(
                        icon: Icons.update_rounded,
                        label: 'Last Activity',
                        value: lastRepeatedStr,
                      ),
                    ],
                    if (repeatCount > 1) ...[
                      const Divider(height: 16, color: AppColors.border),
                      _buildDetailRow(
                        icon: Icons.repeat_rounded,
                        label: 'Total Triggers',
                        value: '$repeatCount times',
                      ),
                    ],
                    if (seenStr != null) ...[
                      const Divider(height: 16, color: AppColors.border),
                      _buildDetailRow(
                        icon: Icons.visibility_outlined,
                        label: 'Seen by Guardian',
                        value: seenStr,
                      ),
                    ],
                    if (acknowledgedStr != null) ...[
                      const Divider(height: 16, color: AppColors.border),
                      _buildDetailRow(
                        icon: Icons.check_circle_outline_rounded,
                        label: 'Acknowledged',
                        value: acknowledgedStr,
                      ),
                    ],
                    if (resolvedStr != null) ...[
                      const Divider(height: 16, color: AppColors.border),
                      _buildDetailRow(
                        icon: Icons.verified_user_rounded,
                        label: 'Resolved',
                        value: resolvedStr,
                      ),
                    ],
                    if (resolverUid != null && resolverUid.isNotEmpty) ...[
                      const Divider(height: 16, color: AppColors.border),
                      _buildDetailRow(
                        icon: Icons.person_outline_rounded,
                        label: 'Resolved By',
                        value: 'Parent / Guardian',
                      ),
                    ],
                    if (hasCoords) ...[
                      const Divider(height: 16, color: AppColors.border),
                      _buildDetailRow(
                        icon: Icons.my_location_rounded,
                        label: 'Coordinates',
                        value: 'Lat: ${lat.toStringAsFixed(6)}°\nLng: ${lng.toStringAsFixed(6)}°',
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => Navigator.pop(context),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.header,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(
                    'Close Audit Log',
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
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

  static Widget _buildDetailRow({
    required IconData icon,
    required String label,
    String? value,
    Widget? valueWidget,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: AppColors.body, size: 18),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppColors.body,
                ),
              ),
              const SizedBox(height: 2),
              if (valueWidget != null)
                valueWidget
              else if (value != null)
                Text(
                  value,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.header,
                    height: 1.3,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _StatusBadgeStyle {
  const _StatusBadgeStyle({
    required this.label,
    required this.backgroundColor,
    required this.textColor,
  });

  final String label;
  final Color backgroundColor;
  final Color textColor;
}

_StatusBadgeStyle _getStatusBadgeStyle(String rawStatus) {
  switch (rawStatus.toLowerCase()) {
    case 'resolved':
      return const _StatusBadgeStyle(
        label: 'Resolved',
        backgroundColor: Color(0xFFD1FAE5),
        textColor: Color(0xFF059669),
      );
    case 'acknowledged':
      return const _StatusBadgeStyle(
        label: 'Acknowledged',
        backgroundColor: Color(0xFFFEF3C7),
        textColor: Color(0xFFD97706),
      );
    case 'seen':
      return const _StatusBadgeStyle(
        label: 'Seen',
        backgroundColor: Color(0xFFDBEAFE),
        textColor: Color(0xFF2563EB),
      );
    case 'new':
      return const _StatusBadgeStyle(
        label: 'New',
        backgroundColor: Color(0xFFFEE2E2),
        textColor: Color(0xFFDC2626),
      );
    default:
      return const _StatusBadgeStyle(
        label: 'Unknown',
        backgroundColor: Color(0xFFF1F5F9),
        textColor: Color(0xFF64748B),
      );
  }
}

DateTime? _parseDateTime(dynamic val) {
  if (val == null) return null;
  if (val is Timestamp) return val.toDate();
  if (val is DateTime) return val;
  if (val is int) return DateTime.fromMillisecondsSinceEpoch(val);
  if (val is String) return DateTime.tryParse(val);
  return null;
}
