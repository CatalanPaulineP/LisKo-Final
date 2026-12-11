import 'dart:async';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/parent_fcm_service.dart';
import '../services/parent_linking_service.dart';
import '../services/parent_profile_service.dart';
import '../theme/app_theme.dart';
import 'parent_home_screen.dart';
import 'parent_qr_scanner_screen.dart';

const String kParentSetupCompletedKey = 'parent_setup_completed_v1';

/// LisKo Brand Vector Header Widget rendering the security shield brand icon
/// in LisKo Coral (`AppColors.primary`) with Mint Green (`AppColors.successBackground`) container accents.
class LiskoBrandHeader extends StatelessWidget {
  const LiskoBrandHeader({
    super.key,
    this.size = 72,
  });

  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: AppColors.successBackground,
        shape: BoxShape.circle,
        border: Border.all(
          color: AppColors.success.withValues(alpha: 0.3),
          width: 2,
        ),
      ),
      child: Center(
        child: Icon(
          Icons.shield_rounded,
          size: size * 0.55,
          color: AppColors.primary,
        ),
      ),
    );
  }
}

/// Generic Onboarding Scaffold enforcing consistent LisKo Parent design tokens,
/// mint/light green success accents, rounded cards, and step indicators.
class ParentOnboardingScaffold extends StatelessWidget {
  const ParentOnboardingScaffold({
    required this.step,
    required this.totalSteps,
    required this.title,
    required this.subtitle,
    required this.child,
    required this.bottom,
    super.key,
  });

  final int step;
  final int totalSteps;
  final String title;
  final String subtitle;
  final Widget child;
  final Widget bottom;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        child: Column(
          children: [
            // Top Bar & Progress Stepper
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Row(
                children: [
                  const LiskoBrandHeader(size: 36),
                  const SizedBox(width: 10),
                  Text(
                    'LisKo Parent',
                    style: textTheme.titleMedium?.copyWith(
                      color: AppColors.header,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppColors.successBackground,
                      borderRadius: BorderRadius.circular(AppRadii.pill),
                    ),
                    child: Text(
                      'Step $step of $totalSteps',
                      style: textTheme.labelSmall?.copyWith(
                        color: AppColors.successText,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),

            // Scrollable Content Body
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: textTheme.headlineSmall),
                    const SizedBox(height: 6),
                    Text(
                      subtitle,
                      style: textTheme.bodyMedium?.copyWith(
                        color: AppColors.body,
                      ),
                    ),
                    const SizedBox(height: 20),
                    child,
                  ],
                ),
              ),
            ),

            // Fixed Bottom Actions
            Container(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
              decoration: const BoxDecoration(
                color: AppColors.card,
                border: Border(top: BorderSide(color: AppColors.border)),
              ),
              child: bottom,
            ),
          ],
        ),
      ),
    );
  }
}

// =============================================================================
// STEP 1: PARENT WELCOME SCREEN
// =============================================================================

class ParentWelcomeScreen extends StatelessWidget {
  const ParentWelcomeScreen({
    required this.onNext,
    super.key,
  });

  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            children: [
              const Spacer(),
              const LiskoBrandHeader(size: 88),
              const SizedBox(height: 20),
              Text(
                'Welcome to LisKo Parent',
                style: textTheme.headlineMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 10),
              Text(
                "Stay connected with your student's daily commute, receive safe arrival confirmations, and respond instantly during emergency alerts.",
                style: textTheme.bodyMedium?.copyWith(
                  color: AppColors.body,
                  height: 1.4,
                ),
                textAlign: TextAlign.center,
              ),
              const Spacer(),
              const Card(
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: Column(
                    children: [
                      _FeatureRow(
                        icon: Icons.notifications_active_rounded,
                        title: 'High-Priority Emergency Alerts',
                        subtitle: 'Receive instant SOS notifications on your lock screen.',
                      ),
                      SizedBox(height: 12),
                      _FeatureRow(
                        icon: Icons.check_circle_rounded,
                        title: 'Safe Arrival Confirmations',
                        subtitle: "Know when your student arrives at school or home.",
                      ),
                    ],
                  ),
                ),
              ),
              const Spacer(),
              FilledButton(
                onPressed: onNext,
                child: const Text('Get Started'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FeatureRow extends StatelessWidget {
  const _FeatureRow({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        CircleAvatar(
          radius: 18,
          backgroundColor: AppColors.successBackground,
          child: Icon(icon, size: 20, color: AppColors.successText),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13.5,
                  color: AppColors.header,
                ),
              ),
              Text(
                subtitle,
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.body,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// =============================================================================
// STEP 2: NOTIFICATION PERMISSION ONBOARDING SCREEN
// =============================================================================

class ParentNotificationPermissionScreen extends StatefulWidget {
  const ParentNotificationPermissionScreen({
    required this.onNext,
    this.fcmService,
    super.key,
  });

  final VoidCallback onNext;
  final ParentFcmService? fcmService;

  @override
  State<ParentNotificationPermissionScreen> createState() =>
      _ParentNotificationPermissionScreenState();
}

class _ParentNotificationPermissionScreenState
    extends State<ParentNotificationPermissionScreen> {
  late final ParentFcmService _fcmService =
      widget.fcmService ?? ParentFcmService();
  bool _isRequesting = false;

  Future<void> _handleEnableNotifications() async {
    if (_isRequesting) return;
    setState(() => _isRequesting = true);

    try {
      await _fcmService.initializeSafely();
      await FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );
    } catch (_) {
      // Graceful fallback on permission error
    } finally {
      if (mounted) {
        setState(() => _isRequesting = false);
        widget.onNext();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ParentOnboardingScaffold(
      step: 2,
      totalSteps: 4,
      title: 'Enable Safety Alerts',
      subtitle:
          'LisKo Parent sends high-priority notifications when your linked student departs, arrives, or triggers an emergency SOS.',
      bottom: Column(
        children: [
          FilledButton(
            onPressed: _isRequesting ? null : _handleEnableNotifications,
            child: Text(
              _isRequesting ? 'Requesting Permission...' : 'Enable Notifications',
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: widget.onNext,
            child: const Text('Maybe Later'),
          ),
        ],
      ),
      child: Column(
        children: [
          const Center(
            child: LiskoBrandHeader(size: 80),
          ),
          const SizedBox(height: 20),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.shield, color: AppColors.primary, size: 22),
                      const SizedBox(width: 8),
                      Text(
                        'Why Safety Alerts Matter',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Emergency alerts bypass silent mode on supported Android devices so you never miss an urgent update from your student.',
                    style: TextStyle(fontSize: 13, color: AppColors.body, height: 1.4),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// =============================================================================
// STEP 3: PARENT PROFILE SETUP ONBOARDING SCREEN
// =============================================================================

class ParentProfileOnboardingScreen extends StatefulWidget {
  const ParentProfileOnboardingScreen({
    required this.onNext,
    this.profileService,
    super.key,
  });

  final VoidCallback onNext;
  final ParentProfileService? profileService;

  @override
  State<ParentProfileOnboardingScreen> createState() =>
      _ParentProfileOnboardingScreenState();
}

class _ParentProfileOnboardingScreenState
    extends State<ParentProfileOnboardingScreen> {
  late final ParentProfileService _profileService =
      widget.profileService ?? ParentProfileService();

  final TextEditingController _nameController = TextEditingController();
  String? _selectedRelationship;
  bool _isLoading = true;
  bool _isSaving = false;
  String? _errorMessage;
  bool _isNetworkError = false;

  @override
  void initState() {
    super.initState();
    _checkAndLoadProfile();
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _checkAndLoadProfile() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _isNetworkError = false;
    });

    final result = await _profileService.loadProfile();
    if (!mounted) return;

    if (result.isServerConfirmed &&
        result.profile != null &&
        ParentProfileService.canProceedToConnectStudent(result.profile)) {
      // Profile is server-confirmed complete -> Auto-skip!
      widget.onNext();
      return;
    }

    if (!result.isServerConfirmed && result.errorCode != null) {
      setState(() {
        _isLoading = false;
        _isNetworkError = true;
        _errorMessage = result.errorMessage ??
            'Internet connection required to verify your profile.';
      });
      return;
    }

    if (result.profile?.fullName != null && result.profile!.fullName.isNotEmpty) {
      _nameController.text = result.profile!.fullName;
      _selectedRelationship = result.profile!.relationship;
    }

    setState(() => _isLoading = false);
  }

  Future<void> _handleSaveAndContinue() async {
    if (_isSaving) return;

    final nameErr = ParentProfileService.validateFullName(_nameController.text);
    if (nameErr != null) {
      setState(() => _errorMessage = nameErr);
      return;
    }

    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });

    final result = await _profileService.saveProfile(
      fullName: _nameController.text,
      relationship: _selectedRelationship,
      clearRelationship: _selectedRelationship == null,
    );

    if (!mounted) return;

    setState(() => _isSaving = false);

    if (result.isSuccess &&
        result.profile != null &&
        ParentProfileService.canProceedToConnectStudent(result.profile)) {
      widget.onNext();
    } else {
      setState(() {
        _errorMessage =
            result.errorMessage ?? 'Could not save profile. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return Scaffold(
        backgroundColor: AppColors.canvas,
        body: const Center(
          child: CircularProgressIndicator(),
        ),
      );
    }

    return ParentOnboardingScaffold(
      step: 3,
      totalSteps: 4,
      title: 'Parent Profile Setup',
      subtitle:
          'Enter your name so your student can identify your account when connecting.',
      bottom: Column(
        children: [
          FilledButton(
            onPressed: _isSaving ? null : _handleSaveAndContinue,
            child: Text(_isSaving ? 'Saving Profile...' : 'Save & Continue'),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_isNetworkError) ...[
            Card(
              color: AppColors.warningBackground,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    const Icon(Icons.wifi_off_rounded, color: AppColors.warning),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _errorMessage ?? 'Network error.',
                        style: const TextStyle(fontSize: 12.5, color: AppColors.warning),
                      ),
                    ),
                    TextButton(
                      onPressed: _checkAndLoadProfile,
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
          ],
          const Text(
            'Full Name',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: AppColors.header,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _nameController,
            enabled: !_isSaving,
            decoration: const InputDecoration(
              hintText: 'Juan Dela Cruz',
            ),
          ),
          const SizedBox(height: 18),
          const Text(
            'Relationship (Optional)',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: AppColors.header,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              ChoiceChip(
                label: const Text('Parent'),
                selected: _selectedRelationship == 'Parent',
                onSelected: (selected) {
                  setState(() {
                    _selectedRelationship = selected ? 'Parent' : null;
                  });
                },
              ),
              const SizedBox(width: 10),
              ChoiceChip(
                label: const Text('Guardian'),
                selected: _selectedRelationship == 'Guardian',
                onSelected: (selected) {
                  setState(() {
                    _selectedRelationship = selected ? 'Guardian' : null;
                  });
                },
              ),
            ],
          ),
          if (_errorMessage != null && !_isNetworkError) ...[
            const SizedBox(height: 12),
            Text(
              _errorMessage!,
              style: const TextStyle(fontSize: 12.5, color: AppColors.primary),
            ),
          ],
        ],
      ),
    );
  }
}

// =============================================================================
// STEP 4: CONNECT TO YOUR STUDENT ONBOARDING SCREEN (OPTIONAL)
// =============================================================================

class ParentConnectStudentOnboardingScreen extends StatefulWidget {
  const ParentConnectStudentOnboardingScreen({
    required this.onNext,
    this.linkingService,
    super.key,
  });

  final VoidCallback onNext;
  final ParentLinkingService? linkingService;

  @override
  State<ParentConnectStudentOnboardingScreen> createState() =>
      _ParentConnectStudentOnboardingScreenState();
}

class _ParentConnectStudentOnboardingScreenState
    extends State<ParentConnectStudentOnboardingScreen> {
  late final ParentLinkingService _linkingService =
      widget.linkingService ?? ParentLinkingService();

  bool _isSubmitting = false;
  bool _isPendingApproval = false;
  String? _errorMessage;
  String? _scannedStudentUid;

  Future<void> _openQrScanner() async {
    final scannedUid = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => const ParentQrScannerScreen(),
      ),
    );

    if (scannedUid != null && scannedUid.isNotEmpty) {
      setState(() {
        _scannedStudentUid = scannedUid;
        _errorMessage = null;
      });
      await _sendDirectRequest(scannedUid);
    }
  }

  Future<void> _sendDirectRequest(String studentUid) async {
    if (_isSubmitting) return;

    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
    });

    final result = await _linkingService.createDirectLinkRequest(
      studentUid: studentUid,
    );

    if (!mounted) return;

    setState(() => _isSubmitting = false);

    if (result.isSuccess) {
      setState(() {
        _isPendingApproval = true;
        _errorMessage = null;
      });
    } else {
      setState(() {
        _errorMessage =
            result.errorMessage ?? 'Could not send connection request. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return ParentOnboardingScaffold(
      step: 4,
      totalSteps: 4,
      title: 'Connect to Your Student',
      subtitle:
          'Scan your student\'s LisKo QR code from their app (Settings -> Parent / Guardian Account). Your student will need to approve your connection request.',
      bottom: Column(
        children: [
          if (_isPendingApproval)
            FilledButton(
              onPressed: widget.onNext,
              child: const Text('Continue'),
            )
          else
            OutlinedButton(
              onPressed: widget.onNext,
              child: const Text('Skip for Now'),
            ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_isPendingApproval) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Row(
                      children: [
                        Icon(
                          Icons.hourglass_top_rounded,
                          color: AppColors.info,
                          size: 24,
                        ),
                        SizedBox(width: 10),
                        Text(
                          'Waiting for Student Approval',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: AppColors.header,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Your connection request has been sent to your student. Once they approve, your accounts will be linked automatically.',
                      style: TextStyle(fontSize: 13, color: AppColors.body),
                    ),
                    if (_scannedStudentUid != null) ...[
                      const SizedBox(height: 8),
                      SelectableText(
                        'Student ID: $_scannedStudentUid',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          fontFamily: 'monospace',
                          color: AppColors.body,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
          ] else ...[
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _isSubmitting ? null : _openQrScanner,
                icon: _isSubmitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.qr_code_scanner_rounded),
                label: Text(_isSubmitting ? 'Sending Request...' : 'Scan Student QR Code'),
              ),
            ),
            if (_errorMessage != null) ...[
              const SizedBox(height: 12),
              Text(
                _errorMessage!,
                style: const TextStyle(
                  fontSize: 12.5,
                  color: AppColors.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
          const SizedBox(height: 16),
          const Card(
            child: Padding(
              padding: EdgeInsets.all(14),
              child: Row(
                children: [
                  Icon(Icons.info_outline_rounded, color: AppColors.info, size: 20),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'You can also connect with your student anytime later from the Dashboard settings.',
                      style: TextStyle(fontSize: 12.5, color: AppColors.body),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// =============================================================================
// STEP 5: PARENT SETUP COMPLETE SCREEN
// =============================================================================

class ParentSetupCompleteScreen extends StatelessWidget {
  const ParentSetupCompleteScreen({
    required this.onComplete,
    super.key,
  });

  final VoidCallback onComplete;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            children: [
              const Spacer(),
              const CircleAvatar(
                radius: 40,
                backgroundColor: AppColors.successBackground,
                child: Icon(Icons.check_rounded, size: 48, color: AppColors.successText),
              ),
              const SizedBox(height: 20),
              Text(
                "You're All Set!",
                style: textTheme.headlineMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 10),
              Text(
                'Your Parent setup is complete. You can now view student travel updates and emergency alerts.',
                style: textTheme.bodyMedium?.copyWith(color: AppColors.body),
                textAlign: TextAlign.center,
              ),
              const Spacer(),
              FilledButton(
                onPressed: onComplete,
                child: const Text('Go to Dashboard'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// =============================================================================
// MAIN PARENT ONBOARDING FLOW CONTROLLER
// =============================================================================

class ParentOnboardingFlow extends StatefulWidget {
  const ParentOnboardingFlow({
    required this.uid,
    this.profileService,
    this.linkingService,
    this.fcmService,
    super.key,
  });

  final String uid;
  final ParentProfileService? profileService;
  final ParentLinkingService? linkingService;
  final ParentFcmService? fcmService;

  @override
  State<ParentOnboardingFlow> createState() => _ParentOnboardingFlowState();
}

class _ParentOnboardingFlowState extends State<ParentOnboardingFlow> {
  int _currentStep = 0;

  void _nextStep() {
    setState(() {
      _currentStep++;
    });
  }

  Future<void> _finishOnboarding() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(kParentSetupCompletedKey, true);
    if (!mounted) return;

    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => ParentHomeScreen(uid: widget.uid),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    switch (_currentStep) {
      case 0:
        return ParentWelcomeScreen(onNext: _nextStep);
      case 1:
        return ParentNotificationPermissionScreen(
          onNext: _nextStep,
          fcmService: widget.fcmService,
        );
      case 2:
        return ParentProfileOnboardingScreen(
          onNext: _nextStep,
          profileService: widget.profileService,
        );
      case 3:
        return ParentConnectStudentOnboardingScreen(
          onNext: _nextStep,
          linkingService: widget.linkingService,
        );
      case 4:
      default:
        return ParentSetupCompleteScreen(onComplete: _finishOnboarding);
    }
  }
}
