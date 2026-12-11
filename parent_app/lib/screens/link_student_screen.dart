import 'dart:async';

import 'package:flutter/material.dart';

import '../services/parent_linking_service.dart';
import '../services/parent_profile_service.dart';
import '../theme/app_theme.dart';
import '../widgets/inverted_header_scaffold.dart';
import '../widgets/ui_helpers.dart';
import 'parent_qr_scanner_screen.dart';

String _formatRemaining(Duration remaining) {
  final totalSeconds = remaining.inSeconds < 0 ? 0 : remaining.inSeconds;
  final minutes = totalSeconds ~/ 60;
  final seconds = totalSeconds % 60;
  return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
}

class LinkStudentScreen extends StatefulWidget {
  const LinkStudentScreen({
    this.parentProfile,
    this.onEditProfile,
    this.linkingService,
    this.initialPendingLink,
    this.isOffline = false,
    super.key,
  });

  final ParentProfileData? parentProfile;
  final VoidCallback? onEditProfile;
  final ParentLinkingService? linkingService;
  final ParentAccountLinkRecord? initialPendingLink;
  final bool isOffline;

  @override
  State<LinkStudentScreen> createState() => _LinkStudentScreenState();
}

class _LinkStudentScreenState extends State<LinkStudentScreen> {
  late final ParentLinkingService _linkingService =
      widget.linkingService ?? ParentLinkingService();

  String? _errorText;
  bool _isLoading = false;
  String? _scannedStudentUid;

  String? _trackedPairId;
  String? _trackedStudentUid;
  DateTime? _trackedExpiresAt;
  ParentAccountLinkRecord? _liveLink;
  LinkedStudentProfile? _activeStudent;
  bool _streamFromCache = false;

  StreamSubscription<ParentLinksSnapshot>? _linksSub;
  StreamSubscription<LinkedStudentsSnapshot>? _studentsSub;
  Timer? _countdownTimer;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialPendingLink;
    if (initial != null) {
      _trackedPairId = initial.pairId;
      _trackedStudentUid = initial.studentUid;
      _trackedExpiresAt = initial.expiresAt;
      _liveLink = initial;
      _startTrackingListeners();
    }
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _linksSub?.cancel();
    _studentsSub?.cancel();
    super.dispose();
  }

  bool get _isOffline => widget.isOffline || _streamFromCache;

  void _startTrackingListeners() {
    _linksSub?.cancel();
    _linksSub = _linkingService.watchAccountLinks().listen((snapshot) {
      if (!mounted) return;
      final pairId = _trackedPairId;
      final matched = pairId != null ? snapshot.findByPairId(pairId) : null;
      setState(() {
        _streamFromCache = snapshot.isFromCache;
        if (matched != null) {
          _liveLink = matched;
          _trackedStudentUid = matched.studentUid;
          _trackedExpiresAt = matched.expiresAt ?? _trackedExpiresAt;
        }
      });
    });

    _studentsSub?.cancel();
    _studentsSub = _linkingService.watchLinkedStudents().listen((snapshot) {
      if (!mounted) return;
      final studentUid = _trackedStudentUid;
      final matched = studentUid != null
          ? snapshot.findByUid(studentUid)
          : null;
      setState(() {
        if (matched != null) {
          _activeStudent = matched;
        }
      });
    });

    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_currentDisplayStatus == ParentLinkStatus.pending) {
        setState(() {});
      }
    });
  }

  ParentLinkStatus get _currentDisplayStatus {
    final now = _linkingService.now();
    if (_liveLink != null) {
      return _liveLink!.displayStatusAt(now);
    }
    if (_trackedPairId != null) {
      if (_trackedExpiresAt != null && !now.isBefore(_trackedExpiresAt!)) {
        return ParentLinkStatus.expired;
      }
      return ParentLinkStatus.pending;
    }
    return ParentLinkStatus.unknown;
  }

  Future<void> _submitQrRequest() async {
    if (_isLoading ||
        _scannedStudentUid == null ||
        _scannedStudentUid!.isEmpty) {
      return;
    }
    if (_isOffline) {
      setState(() {
        _errorText =
            'Internet access is required to send a connection request. Please reconnect and try again.';
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _errorText = null;
    });

    final result = await _linkingService.createDirectLinkRequest(
      studentUid: _scannedStudentUid!,
      parentFullName: widget.parentProfile?.fullName,
      parentRelationship: widget.parentProfile?.relationship,
    );
    if (!mounted) return;

    setState(() => _isLoading = false);

    if (result.isSuccess && result.data != null) {
      final data = result.data!;
      setState(() {
        _trackedPairId = data.pairId;
        _trackedStudentUid = data.studentUid;
        _trackedExpiresAt = data.expiresAt;
        _liveLink = ParentAccountLinkRecord(
          pairId: data.pairId,
          studentUid: data.studentUid,
          parentUid: data.parentUid,
          status: data.status,
          attemptId: data.attemptId,
          requestedAt: _linkingService.now(),
          expiresAt: data.expiresAt,
          updatedAt: _linkingService.now(),
        );
        _errorText = null;
      });
      _startTrackingListeners();
      return;
    }

    setState(() {
      _errorText =
          result.errorMessage ??
          'Unable to send connection request. Please try again.';
    });
  }

  void _resetToCodeEntry() {
    _countdownTimer?.cancel();
    _linksSub?.cancel();
    _studentsSub?.cancel();
    setState(() {
      _trackedPairId = null;
      _trackedStudentUid = null;
      _trackedExpiresAt = null;
      _liveLink = null;
      _activeStudent = null;
      _errorText = null;
      _scannedStudentUid = null;
    });
  }

  Future<void> _openQrScanner() async {
    final scannedUid = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const ParentQrScannerScreen()),
    );

    if (scannedUid != null && scannedUid.isNotEmpty) {
      setState(() {
        _scannedStudentUid = scannedUid;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isTracking = _trackedPairId != null;
    return InvertedHeaderScaffold(
      headerHeight: 88,
      header: PageHeader(
        title: isTracking ? 'Connection Request' : 'Link Student Account',
        onBack: _isLoading
            ? null
            : () => Navigator.of(
                context,
              ).maybePop(_currentDisplayStatus == ParentLinkStatus.active),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (!isTracking)
            _buildCodeEntry(context)
          else
            _buildLiveRequestStatus(context),
        ],
      ),
    );
  }

  Widget _buildCodeEntry(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _LinkIllustration(icon: Icons.qr_code_scanner_rounded),
        const SizedBox(height: 24),
        Text(
          'Connect with your student',
          style: theme.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'Scan your student’s LisKo QR code to send a connection request. Your student must approve the request before accounts are connected.',
          style: theme.textTheme.bodyMedium,
        ),
        if (_isOffline) ...[
          const SizedBox(height: 16),
          SurfaceCard(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.wifi_off_rounded, color: AppColors.warning),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'You appear to be offline. Internet access is required to send a connection request.',
                  ),
                ),
              ],
            ),
          ),
        ],
        if (widget.parentProfile != null) ...[
          const SizedBox(height: 16),
          SurfaceCard(
            child: Row(
              children: [
                CircleAvatar(
                  radius: 18,
                  backgroundColor: theme.colorScheme.primaryContainer,
                  child: Text(
                    widget.parentProfile!.initials,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onPrimaryContainer,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.parentProfile!.fullName,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        widget.parentProfile!.relationship ??
                            'Parent / Guardian',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.onEditProfile != null)
                  TextButton(
                    onPressed: widget.onEditProfile,
                    child: const Text('Edit'),
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 20),
        AppActionButton(
          label: 'Scan Student QR Code',
          tone: ActionButtonTone.info,
          icon: Icons.qr_code_scanner_rounded,
          onPressed: _isLoading || _isOffline ? null : _openQrScanner,
        ),
        if (_scannedStudentUid != null) ...[
          const SizedBox(height: 16),
          SurfaceCard(
            child: Row(
              children: [
                const Icon(
                  Icons.qr_code_2_rounded,
                  color: AppColors.successText,
                  size: 28,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Scanned Student ID',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: AppColors.successText,
                        ),
                      ),
                      const SizedBox(height: 2),
                      SelectableText(
                        _scannedStudentUid!,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                          fontFamily: 'monospace',
                        ),
                      ),
                      const SizedBox(height: 2),
                      const Text(
                        'ID verified. Tap below to send connection request.',
                        style: TextStyle(fontSize: 11.5, color: AppColors.body),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded, size: 20),
                  onPressed: () {
                    setState(() {
                      _scannedStudentUid = null;
                    });
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          AppActionButton(
            label: 'Send Connection Request',
            tone: ActionButtonTone.info,
            isLoading: _isLoading,
            onPressed: _isLoading || _isOffline ? null : _submitQrRequest,
          ),
        ],
        if (_errorText != null) ...[
          const SizedBox(height: 10),
          Text(
            _errorText!,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.error,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildLiveRequestStatus(BuildContext context) {
    final theme = Theme.of(context);
    final status = _currentDisplayStatus;
    final now = _linkingService.now();
    final expiresAt = _liveLink?.expiresAt ?? _trackedExpiresAt;
    final remaining = expiresAt?.difference(now);

    if (status == ParentLinkStatus.active) {
      final student = _activeStudent;
      return Column(
        children: [
          const _LinkIllustration(
            icon: Icons.verified_user_rounded,
            color: AppColors.successText,
          ),
          const SizedBox(height: 20),
          Text(
            'Student Connected',
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            student != null
                ? 'Your connection with ${student.fullName} has been approved.'
                : 'Your connection request has been approved by your student.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (student != null) ...[
            const SizedBox(height: 20),
            SurfaceCard(
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: CircleAvatar(
                  backgroundColor: theme.colorScheme.primaryContainer,
                  child: Text(student.initials),
                ),
                title: Text(student.fullName),
                subtitle: Text(student.campus),
                trailing: const StatusPill(
                  label: 'ACTIVE',
                  color: AppColors.successText,
                  backgroundColor: AppColors.successBackground,
                ),
              ),
            ),
          ],
          const SizedBox(height: 20),
          AppActionButton(
            onPressed: () => Navigator.of(context).pop(true),
            label: 'Go to Home',
            tone: ActionButtonTone.info,
          ),
        ],
      );
    }

    if (status == ParentLinkStatus.rejected) {
      return Column(
        children: [
          _LinkIllustration(
            icon: Icons.cancel_outlined,
            color: theme.colorScheme.error,
          ),
          const SizedBox(height: 20),
          Text(
            'Request Rejected',
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Your student declined this connection request. Ask them to generate a new QR code if you want to try again.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 20),
          AppActionButton(
            onPressed: _resetToCodeEntry,
            label: 'Scan Student QR Code',
            tone: ActionButtonTone.info,
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Back to Home'),
          ),
        ],
      );
    }

    if (status == ParentLinkStatus.expired ||
        status == ParentLinkStatus.unlinked) {
      final isExpired = status == ParentLinkStatus.expired;
      return Column(
        children: [
          const _LinkIllustration(
            icon: Icons.timer_off_rounded,
            color: AppColors.warning,
          ),
          const SizedBox(height: 20),
          Text(
            isExpired ? 'Request Expired' : 'Connection Ended',
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            isExpired
                ? 'This connection request expired before it was approved. Ask your student for a new QR code.'
                : 'This connection is no longer active.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 20),
          AppActionButton(
            onPressed: _resetToCodeEntry,
            label: 'Scan Student QR Code',
            tone: ActionButtonTone.info,
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Back to Home'),
          ),
        ],
      );
    }

    // Pending state — NEVER expose student fullName or private info before approval.
    return Column(
      children: [
        _LinkIllustration(
          icon: Icons.hourglass_top_rounded,
          color: theme.colorScheme.primary,
        ),
        const SizedBox(height: 20),
        Text(
          'Waiting for Student Approval',
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'Your connection request has been sent. Waiting for the Student to approve.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 24),
        SurfaceCard(
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: CircleAvatar(
              backgroundColor: theme.colorScheme.surfaceContainerHighest,
              child: const Icon(Icons.person_outline_rounded),
            ),
            title: const Text('Student Account'),
            subtitle: Text(
              remaining != null && !remaining.isNegative
                  ? 'Pending approval · Expires in ${_formatRemaining(remaining)}'
                  : 'Pending student approval',
            ),
            trailing: const StatusPill(
              label: 'PENDING',
              color: AppColors.warning,
              backgroundColor: AppColors.warningBackground,
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          'Student profile details will appear automatically after your student approves this request.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 20),
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Back to Home'),
        ),
      ],
    );
  }
}

class _LinkIllustration extends StatelessWidget {
  const _LinkIllustration({required this.icon, this.color});

  final IconData icon;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final tint = color ?? Theme.of(context).colorScheme.primary;
    return Center(
      child: Container(
        width: 88,
        height: 88,
        decoration: BoxDecoration(
          color: tint.withValues(alpha: 0.1),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 38, color: tint),
      ),
    );
  }
}
