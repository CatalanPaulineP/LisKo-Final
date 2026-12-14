// ==============================================================================
// Lisko Mobile Safety Application - Widget SOS Emergency Screen
// File: lib/screens/widget_sos_emergency_screen.dart
//
// Role & Architectural Context:
// Root Flutter screen mounted when [SosEmergencyActivity] launches via Home Screen widget tap.
// Manages strict setup verification (checking, verifiedIncomplete, verificationError, readyForSos),
// initializes widget-engine dependencies, and displays the 5-second countdown overlay.
// ==============================================================================

import 'package:firebase_core/firebase_core.dart' show Firebase;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

import '../constants/app_colors.dart';
import '../firebase_options.dart';
import '../services/emergency_dispatch_service.dart';
import '../services/firebase_service.dart';
import '../services/local_storage_service.dart';
import '../services/notification_service.dart';
import '../services/permission_service.dart';
import '../services/student_linking_service.dart';
import 'emergency_alert_screen.dart';

enum WidgetSetupState {
  checking,
  verifiedIncomplete,
  verificationError,
  readyForSos,
}

/// Hydrates any persisted active trip from [storage] and executes the shared
/// Manual SOS dispatch pipeline for the Home Screen SOS Widget.
///
/// Extracted so the exact widget dispatch path (active-trip hydration,
/// `help_requested` sync, and cross-entry repeat-SOS association) can be
/// verified deterministically in automated tests.
@visibleForTesting
Future<ManualSosDispatchResult> executeWidgetSosDispatch({
  EmergencyDispatchService? dispatchService,
  LocalStorageService storage = const LocalStorageService(),
}) async {
  final activeTrip = await storage.readActiveTrip();
  final bool hasActiveTrip =
      activeTrip != null && activeTrip['isActive'] == true;
  final String? activeTripId = hasActiveTrip
      ? (activeTrip['tripId'] as String?)
      : null;
  final String? activeDestination = hasActiveTrip
      ? (activeTrip['destination'] as String?)
      : null;
  final int? totalSecs = hasActiveTrip
      ? (activeTrip['totalDurationSeconds'] as int?)
      : null;
  final int? startedMs = hasActiveTrip
      ? (activeTrip['startedAtMs'] as int?)
      : null;
  final int? expectedMs = hasActiveTrip
      ? (activeTrip['expectedArrivalAtMs'] as int?)
      : null;

  final dispatcher = dispatchService ?? EmergencyDispatchService();
  return dispatcher.executeManualSosDispatch(
    tripId: activeTripId,
    destination: activeDestination,
    totalDuration: totalSecs != null ? Duration(seconds: totalSecs) : null,
    startedAt: startedMs != null
        ? DateTime.fromMillisecondsSinceEpoch(startedMs)
        : null,
    expectedArrivalAt: expectedMs != null
        ? DateTime.fromMillisecondsSinceEpoch(expectedMs)
        : null,
    triggerSource: EmergencyTriggerSource.sosWidget,
  );
}

/// Screen mounted by dedicated [SosEmergencyActivity] when SOS widget is tapped.
class WidgetSosEmergencyScreen extends StatefulWidget {
  const WidgetSosEmergencyScreen({
    super.key,
    this.permissionService,
    this.linkingService,
    this.dispatchService,
  });

  final PermissionService? permissionService;
  final StudentLinkingService? linkingService;
  final EmergencyDispatchService? dispatchService;

  @override
  State<WidgetSosEmergencyScreen> createState() => _WidgetSosEmergencyScreenState();
}

class _WidgetSosEmergencyScreenState extends State<WidgetSosEmergencyScreen> {
  static const MethodChannel _activityChannel =
      MethodChannel('com.lisko.safety/sos_emergency_activity');

  WidgetSetupState _state = WidgetSetupState.checking;
  String? _parentLinkNotice;

  @override
  void initState() {
    super.initState();
    _checkSetupAndRun();
  }

  Future<void> _checkSetupAndRun() async {
    if (mounted && _state != WidgetSetupState.checking) {
      setState(() {
        _state = WidgetSetupState.checking;
      });
    }

    try {
      const storage = LocalStorageService();
      final bool setupCompleted = await storage.readSetupCompletedStrict();

      debugPrint('[WidgetSosEmergencyScreen-TRACE] step 1: setupCompleted=$setupCompleted');
      if (!setupCompleted) {
        debugPrint('[WidgetSosEmergencyScreen] Verified setup_completed is FALSE.');
        await storage.saveEmergencyActive(false);
        if (mounted) {
          setState(() {
            _state = WidgetSetupState.verifiedIncomplete;
          });
        }
        return;
      }

      // Check BOTH Location Permission AND Location Services Enabled
      final permService = widget.permissionService ?? PermissionService();
      final bool hasLoc = await permService.checkLocationPermission();
      final bool serviceEnabled = await permService.isLocationServiceEnabled();
      debugPrint('[WidgetSosEmergencyScreen-TRACE] step 2: hasLoc=$hasLoc, serviceEnabled=$serviceEnabled');

      if (!hasLoc || !serviceEnabled) {
        debugPrint(
          '[WidgetSosEmergencyScreen] Location permission ($hasLoc) or service ($serviceEnabled) is disabled.',
        );
        await storage.saveEmergencyActive(false);
        if (mounted) {
          setState(() {
            _state = WidgetSetupState.verificationError;
          });
        }
        return;
      }

      // Best-effort initialization of widget-engine dependencies BEFORE checking
      // active Parent link state so cold-start SosEmergencyActivity launches
      // do not fail link verification with [core/no-app].
      final bool isTestBinding = WidgetsBinding.instance.runtimeType
          .toString()
          .contains('TestWidgetsFlutterBinding');
      try {
        if (Firebase.apps.isEmpty && !isTestBinding) {
          try {
            final options = DefaultFirebaseOptions.currentPlatform;
            await Firebase.initializeApp(
              options: options,
            ).timeout(const Duration(seconds: 3));
            debugPrint(
              '[WidgetSosEmergencyScreen] Best-effort Firebase init succeeded.',
            );
          } catch (e) {
            debugPrint('[WidgetSosEmergencyScreen] Firebase init note: $e');
          }
        }
        FirebaseService().configureAuthPolicy(allowSignIn: true);
      } catch (e) {
        debugPrint(
          '[WidgetSosEmergencyScreen] Best-effort Firebase init note: $e',
        );
      }

      // Check Active Parent Connection state without blocking SOS:
      // Unlinked or offline students MUST still be able to trigger SOS
      // (notifying trusted contacts via SMS and recording/queuing in Firestore).
      final linkingService = widget.linkingService ?? StudentLinkingService();
      final ParentLinkVerificationState linkState =
          await linkingService.checkActiveParentLinkState();
      debugPrint(
        '[WidgetSosEmergencyScreen-TRACE] step 3: linkState=$linkState',
      );
      if (linkState == ParentLinkVerificationState.noActiveParentConfirmed) {
        _parentLinkNotice =
            'No active Parent is connected. Your SOS alert will notify your trusted contacts via SMS.';
      } else if (linkState ==
          ParentLinkVerificationState.verificationUnavailable) {
        _parentLinkNotice =
            'Unable to verify Parent connection right now. Proceeding with SOS alert via trusted contacts; cloud sync will retry when online.';
      } else {
        _parentLinkNotice = null;
      }

      try {
        await NotificationService().initialize().timeout(const Duration(milliseconds: 100));
        debugPrint('[WidgetSosEmergencyScreen] Best-effort NotificationService init succeeded.');
      } catch (e) {
        debugPrint('[WidgetSosEmergencyScreen] Best-effort NotificationService init note: $e');
      }

      debugPrint('[WidgetSosEmergencyScreen-TRACE] step 4: setting readyForSos');
      if (mounted) {
        setState(() {
          _state = WidgetSetupState.readyForSos;
        });
        await const LocalStorageService().saveEmergencyActive(true);
      }
    } catch (e, st) {
      debugPrint('[WidgetSosEmergencyScreen-ERR] $e\n$st');
      await const LocalStorageService().saveEmergencyActive(false);
      if (mounted) {
        setState(() {
          _state = WidgetSetupState.verificationError;
        });
      }
    }
  }

  Future<void> _finishActivity() async {
    await const LocalStorageService().saveEmergencyActive(false);
    try {
      await _activityChannel.invokeMethod('finishSosActivity');
    } catch (_) {}
  }

  Future<void> _openOnboardingAndFinish() async {
    await const LocalStorageService().saveEmergencyActive(false);
    try {
      await _activityChannel.invokeMethod('openOnboardingAndFinish');
    } catch (_) {
      await _finishActivity();
    }
  }

  @override
  Widget build(BuildContext context) {
    debugPrint('[WidgetSosEmergencyScreen-BUILD] state=$_state');
    switch (_state) {
      case WidgetSetupState.checking:
        return const Scaffold(
          backgroundColor: Colors.transparent,
          body: Center(
            child: CircularProgressIndicator(color: Colors.white),
          ),
        );

      case WidgetSetupState.verifiedIncomplete:
        return Scaffold(
          backgroundColor: AppColors.canvas,
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 32.0),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Spacer(),
                  Container(
                    width: 80,
                    height: 80,
                    decoration: const BoxDecoration(
                      color: Color(0xFFFFDAD8),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.shield_outlined,
                      color: AppColors.primary,
                      size: 40,
                    ),
                  ),
                  const SizedBox(height: 24),
                  Text(
                    'Complete LisKo Setup',
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 24,
                      fontWeight: FontWeight.w800,
                      color: AppColors.header,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Please complete LisKo safety setup before using the Home Screen SOS widget.',
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: AppColors.body,
                      height: 1.45,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const Spacer(),
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: FilledButton(
                      onPressed: _openOnboardingAndFinish,
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: Text(
                        'Open LisKo Setup',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: OutlinedButton(
                      onPressed: _finishActivity,
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: AppColors.border),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: Text(
                        'Close',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: AppColors.header,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

      case WidgetSetupState.verificationError:
        return Scaffold(
          backgroundColor: AppColors.canvas,
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 32.0),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Spacer(),
                  Container(
                    width: 80,
                    height: 80,
                    decoration: BoxDecoration(
                      color: AppColors.header.withValues(alpha: 0.1),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.error_outline_rounded,
                      color: AppColors.header,
                      size: 40,
                    ),
                  ),
                  const SizedBox(height: 24),
                  Text(
                    'Unable to Verify Setup',
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 24,
                      fontWeight: FontWeight.w800,
                      color: AppColors.header,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'LisKo couldn\'t verify your setup. Please try again.',
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: AppColors.body,
                      height: 1.45,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const Spacer(),
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: FilledButton(
                      onPressed: _checkSetupAndRun,
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.header,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: Text(
                        'Retry',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: OutlinedButton(
                      onPressed: _finishActivity,
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: AppColors.border),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: Text(
                        'Close',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: AppColors.header,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

      case WidgetSetupState.readyForSos:
        final scaffoldMessenger = ScaffoldMessenger.of(context);
        return Scaffold(
          backgroundColor: Colors.transparent,
          body: EmergencyAlertScreen(
            isManualSos: true,
            immediateExecute: false,
            skipCompletionDelay: true,
            parentLinkNotice: _parentLinkNotice,
            onExecute: () async {
              final result = await executeWidgetSosDispatch(
                dispatchService: widget.dispatchService,
              );
              if (!result.isRecorded) {
                debugPrint(
                  '[SosWidget] Manual SOS Firestore recording failed '
                  '(${result.recordingStatus.name}): '
                  '${result.recordingError}',
                );
                scaffoldMessenger.showSnackBar(
                  const SnackBar(
                    duration: Duration(seconds: 5),
                    content: Text(
                      'Emergency alert was NOT saved to Firebase. Check your connection.',
                    ),
                  ),
                );
              }
              await _finishActivity();
            },
            onCancel: () async {
              await _finishActivity();
            },
          ),
        );
    }
  }
}
