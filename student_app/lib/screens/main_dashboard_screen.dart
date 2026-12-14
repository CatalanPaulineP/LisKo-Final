// ==============================================================================
// Lisko Mobile Safety Application - Main Dashboard & Tab Coordinator
// File: lib/screens/main_dashboard_screen.dart
//
// Role & Architectural Context:
// Root screen container (`HomeScreen`) coordinating the four bottom navigation tabs:
// - Tab 0: Home Dashboard (`HomeDashboardTab` when idle, `ActiveTripTab` when commuting)
// - Tab 1: Trips History & Metrics (`TripsTab`)
// - Tab 2: Trusted Contacts Directory (`ContactsTab`)
// - Tab 3: Security & Preferences (`SettingsTab`)
//
// Trip State Management & Countdown Lifecycle:
// Manages the active commute countdown (`tripActive`, `remaining`, `totalDuration`):
// - Starting a Trip: Cancels any lingering timers, sets active duration, and ticks every 1 second.
// - Auto-Completion: When countdown expires (`remaining <= Duration.zero`), timer cancels
//   and trip state automatically terminates.
// - Trip Extension (+15 min): Safely increments remaining duration without resetting the timer.
// - Modal & Dialog Guards (`_sheetOpen`, `_dialogOpen`): Enforces re-entrancy protection
//   preventing duplicate modals during rapid user interaction.
//
// ISO/IEC 25010 Software Quality Standards Alignment:
// - Reliability: Timers are strictly canceled inside `dispose()` and state updates
//   verify `mounted` prior to invoking `setState()`.
// - Usability (Smooth Transitions): Tab switches utilize `AnimatedSwitcher` (120ms easeOut)
//   retaining steady 60fps rendering without route navigation overhead.
// ==============================================================================

import 'dart:async';

import 'dart:developer' as developer;
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'times_up_screen.dart';
import 'package:geolocator/geolocator.dart';

import 'package:vibration/vibration.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import '../services/local_storage_service.dart';
import '../services/firebase_service.dart';
import '../services/notification_service.dart';
import '../constants/app_colors.dart';
import '../constants/app_icons.dart';
import '../services/geofence_service.dart';

import '../services/emergency_dispatch_service.dart';
import '../services/student_emergency_lock_service.dart';
import '../services/sms_alert_service.dart';
import '../services/permission_service.dart';
import '../services/student_linking_service.dart';
import '../services/offline_sync_service.dart';
import '../widgets/walkthrough_overlay.dart';
import '../services/location_service.dart';
import '../widgets/app_icon.dart';
import '../widgets/parent_connection_required_modal.dart';
import '../widgets/set_trip_timer_bottom_sheet.dart';
import 'active_trip_screen.dart';
import 'contacts_tab.dart';
import 'home_tab.dart';
import 'parent_account_screen.dart';
import 'settings_tab.dart';
import 'student_emergency_details_screen.dart';
import 'trips_tab.dart';
import 'emergency_alert_screen.dart';

/// Builds the user-facing status message and background color for a completed
/// [ManualSosDispatchResult].
@visibleForTesting
({String message, Color backgroundColor}) buildManualSosOutcomeFeedback(
  ManualSosDispatchResult result,
) {
  final sentList = result.sentList;
  if (!result.isRecorded && sentList.isEmpty) {
    return (
      message:
          'Emergency alert could not be recorded or sent to your trusted contacts. '
          'Please contact emergency services or trusted people directly.',
      backgroundColor: AppColors.primary,
    );
  }
  if (!result.isRecorded && sentList.isNotEmpty) {
    return (
      message:
          'Manual SOS SMS request sent to ${sentList.join(", ")}, '
          'but the emergency alert was NOT saved to Firebase. Check your connection.',
      backgroundColor: AppColors.primary,
    );
  }
  if (sentList.isEmpty) {
    return (
      message:
          'Emergency alert saved to Firebase, but no trusted contacts were notified via SMS.',
      backgroundColor: AppColors.body,
    );
  }
  return (
    message: 'Manual SOS SMS request sent to ${sentList.join(", ")}.',
    backgroundColor: AppColors.primary,
  );
}

/// Main container screen hosting the bottom navigation bar and active trip state.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    this.initialHomeLat,
    this.initialHomeLng,
    this.permissionService,
    this.linkingService,
    this.emergencyLockService,
    this.parentLinkingScreenBuilder,
  });

  final double? initialHomeLat;
  final double? initialHomeLng;
  final PermissionService? permissionService;
  final StudentLinkingService? linkingService;
  final StudentEmergencyLockService? emergencyLockService;
  final WidgetBuilder? parentLinkingScreenBuilder;

  @override
  HomeScreenState createState() => HomeScreenState();
}

class HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  final GeofenceService _geofenceService = GeofenceService();
  final SmsAlertService _smsAlertService = SmsAlertService();

  double? _homeLat;
  double? _homeLng;

  int selectedTab = 0;
  bool tripActive = false;
  bool tripStaged = false;
  String stagedDestination = '';
  Duration stagedDuration = Duration.zero;
  bool isArrived = false;
  int arrivalCountdown = 90;
  bool isTimeoutWarning = false;
  int timeoutCountdown = 90;
  bool _wasExtended = false;

  Duration remaining = Duration.zero;
  DateTime? expectedArrivalAt;
  DateTime? safetyCheckDeadline;
  Duration totalDuration = Duration.zero;
  String destination = '';
  String tripId = '';
  DateTime? tripStartedAt;
  Timer? tripTimer;
  Timer? _arrivalTimer;
  DateTime? _lastTimerLogTime;

  // Student Emergency Trip Lock: blocks trip creation/start while at least
  // one emergency case is unresolved. Restored from local persistence on
  // restart and kept live via the Firestore lock listener.
  late final StudentEmergencyLockService _emergencyLockService =
      widget.emergencyLockService ?? StudentEmergencyLockService();
  StreamSubscription<StudentEmergencyLockState>? _emergencyLockSub;
  StudentEmergencyLockState _emergencyLock = StudentEmergencyLockState.unlocked;
  final ValueNotifier<StudentEmergencyLockState> _emergencyLockNotifier =
      ValueNotifier<StudentEmergencyLockState>(
        StudentEmergencyLockState.unlocked,
      );
  bool _isSelfResolvingEmergency = false;

  // Walkthrough Target Key Anchors
  final GlobalKey _setUpTripKey = GlobalKey();
  final GlobalKey _sosKey = GlobalKey();
  final GlobalKey _tripsTabKey = GlobalKey();
  final GlobalKey _tripsSummaryKey = GlobalKey();
  final GlobalKey _tripsFilterChipsKey = GlobalKey();
  final GlobalKey _tripsCalendarIconKey = GlobalKey();
  final GlobalKey _tripsExportKey = GlobalKey();
  final GlobalKey _contactsTabKey = GlobalKey();
  final GlobalKey _addContactKey = GlobalKey();
  final GlobalKey _importContactsKey = GlobalKey();
  final GlobalKey _settingsTabKey = GlobalKey();
  final GlobalKey _homeLocationKey = GlobalKey();
  final GlobalKey _expiryAlertKey = GlobalKey();
  final GlobalKey _protectContactsKey = GlobalKey();
  final GlobalKey _sosWidgetKey = GlobalKey();

  // New Walkthrough Keys for Trip Modal
  final GlobalKey _tripModalDestinationKey = GlobalKey();
  final GlobalKey _tripModalTimerKey = GlobalKey();
  final GlobalKey _tripModalSaveButtonKey = GlobalKey();
  final GlobalKey _activeTripStartButtonKey = GlobalKey();

  bool showWalkthrough = false;
  int walkthroughStep = 0;
  int walkthroughEndStep = 18;
  OverlayEntry? _walkthroughOverlayEntry;

  void _removeWalkthroughOverlay({bool updateState = true}) {
    _walkthroughOverlayEntry?.remove();
    _walkthroughOverlayEntry = null;
    if (updateState && mounted) {
      setState(() {
        showWalkthrough = false;
      });
    } else {
      showWalkthrough = false;
    }
  }

  void _showWalkthroughOverlay() {
    _removeWalkthroughOverlay();

    _walkthroughOverlayEntry = OverlayEntry(
      builder: (context) => WalkthroughOverlay(
        initialStep: walkthroughStep,
        endStep: walkthroughEndStep,
        setUpTripKey: _setUpTripKey,
        sosKey: _sosKey,
        tripsTabKey: _tripsTabKey,
        tripsSummaryKey: _tripsSummaryKey,
        tripsFilterChipsKey: _tripsFilterChipsKey,
        tripsCalendarIconKey: _tripsCalendarIconKey,
        tripsExportKey: _tripsExportKey,
        contactsTabKey: _contactsTabKey,
        addContactKey: _addContactKey,
        importContactsKey: _importContactsKey,
        settingsTabKey: _settingsTabKey,
        homeLocationKey: _homeLocationKey,
        expiryAlertKey: _expiryAlertKey,
        protectContactsKey: _protectContactsKey,
        sosWidgetKey: _sosWidgetKey,
        tripModalDestinationKey: _tripModalDestinationKey,
        tripModalTimerKey: _tripModalTimerKey,
        tripModalSaveButtonKey: _tripModalSaveButtonKey,
        activeTripStartButtonKey: _activeTripStartButtonKey,
        onModalTriggerRequested: _openTripScheduler,
        onStepChanged: (step) {
          walkthroughStep = step;
          if (step == 5 && !tripStaged) {
            setState(() {
              tripStaged = true;
            });
          }
        },
        onTabChangeRequested: (tabIndex) {
          if (mounted) {
            setState(() {
              selectedTab = tabIndex;
            });
          }
        },
        onDismiss: _removeWalkthroughOverlay,
      ),
    );

    Overlay.of(context, rootOverlay: true).insert(_walkthroughOverlayEntry!);
    setState(() {
      showWalkthrough = true;
    });
  }

  bool get _isTestEnvironment {
    final binding = WidgetsBinding.instance.runtimeType.toString();
    return binding.contains('TestWidgetsFlutterBinding') ||
        binding.contains('AutomatedTestWidgetsFlutterBinding');
  }

  /// Seeds the emergency trip lock from local persistence (app restart) and
  /// keeps it live via the Firestore lock listener. Errors in the listener
  /// keep the last known state; Firestore resubscribes on reconnect.
  Future<void> _initEmergencyTripLock() async {
    final cached = await _emergencyLockService.cachedState();
    if (!mounted) return;
    if (cached.isLocked) {
      _emergencyLockNotifier.value = cached;
      setState(() => _emergencyLock = cached);
    }
    _emergencyLockSub = _emergencyLockService.watchLockForCurrentUser().listen(
      (state) {
        if (!mounted) return;
        final bool statusChanged =
            _emergencyLock.primaryActiveCase?.status !=
                state.primaryActiveCase?.status ||
            _emergencyLock.primaryActiveCase?.updatedAt !=
                state.primaryActiveCase?.updatedAt ||
            _emergencyLock.primaryActiveCase?.seenAt !=
                state.primaryActiveCase?.seenAt ||
            _emergencyLock.primaryActiveCase?.acknowledgedAt !=
                state.primaryActiveCase?.acknowledgedAt ||
            _emergencyLock.primaryActiveCase?.resolvedAt !=
                state.primaryActiveCase?.resolvedAt ||
            _emergencyLock.primaryActiveCase?.emergencyType !=
                state.primaryActiveCase?.emergencyType;
        final bool lockChanged =
            _emergencyLock.isLocked != state.isLocked ||
            _emergencyLock.lockingCaseCount != state.lockingCaseCount ||
            _emergencyLock.canStudentSelfResolve !=
                state.canStudentSelfResolve ||
            _emergencyLock.hasActiveParentLink != state.hasActiveParentLink ||
            _emergencyLock.isAuthoritativeServerRead !=
                state.isAuthoritativeServerRead;

        if (lockChanged || statusChanged) {
          final previousLock = _emergencyLock;
          _emergencyLockNotifier.value = state;
          setState(() => _emergencyLock = state);
          if (shouldShowEmergencyResolvedNotice(
            previous: previousLock,
            next: state,
            tripActive: tripActive,
          )) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                backgroundColor: AppColors.primary,
                duration: Duration(seconds: 5),
                content: Text(
                  'Your emergency has been resolved. You can now set up a new trip.',
                ),
              ),
            );
          }
        }
      },
      onError: (Object e) {
        debugPrint('[LisKo-UI] Emergency lock listener error: $e');
      },
    );
  }

  /// Explicit Student self-resolution flow when NO active Parent is linked.
  ///
  /// Requires explicit confirmation before invoking the atomic Firestore
  /// self-resolution transaction. Never unlocks locally on failure; unlocking
  /// remains owned by the authoritative Firestore listener.
  Future<void> _promptStudentSelfResolve() async {
    if (!mounted || _isSelfResolvingEmergency) return;
    if (!_emergencyLock.canStudentSelfResolve) return;

    final targetCaseId =
        _emergencyLock.primaryActiveCase?.caseId ??
        (_emergencyLock.lockingCaseIds.isNotEmpty
            ? _emergencyLock.lockingCaseIds.first
            : '');
    if (targetCaseId.isEmpty) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Confirm You Are Safe'),
        content: const Text(
          'No active Parent or Guardian is currently linked to your account. '
          'Confirm that you are safe to resolve this emergency and allow new trips.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF16A34A),
              foregroundColor: Colors.white,
            ),
            child: const Text("Yes, I'm Safe — Resolve"),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isSelfResolvingEmergency = true);
    try {
      final result = await _emergencyLockService.selfResolveEmergencyCase(
        caseId: targetCaseId,
      );
      if (!mounted) return;
      if (!result.isSuccess) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: AppColors.primary,
            behavior: SnackBarBehavior.floating,
            content: Text(
              result.errorMessage ??
                  'Unable to resolve emergency right now. Please try again.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSelfResolvingEmergency = false);
      }
    }
  }

  /// Navigates to the dedicated Emergency Details screen showing the live
  /// authoritative emergency lock state and (when authorized) self-resolution.
  Future<void> _openEmergencyDetailsScreen() async {
    if (!mounted) return;
    _emergencyLockNotifier.value = _emergencyLock;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => StudentEmergencyDetailsScreen(
          lockStateListenable: _emergencyLockNotifier,
          onSelfResolveCase: (caseId) =>
              _emergencyLockService.selfResolveEmergencyCase(caseId: caseId),
        ),
      ),
    );
  }

  /// Navigates directly to the existing Parent/Guardian linking screen.
  void _openParentLinkingScreen() {
    if (!mounted) return;
    final builder =
        widget.parentLinkingScreenBuilder ??
        (_) => ParentAccountScreen(linkingService: widget.linkingService);
    Navigator.of(context).push<void>(MaterialPageRoute(builder: builder));
  }

  /// Shows the floating modal explaining that an active Parent/Guardian
  /// connection is required for monitored trips, with direct navigation to the
  /// existing linking flow.
  Future<void> _showParentConnectionRequiredModal() async {
    if (!mounted) return;
    await showParentConnectionRequiredModal(
      context,
      onConnectParent: _openParentLinkingScreen,
    );
  }

  /// Student-friendly explanation when a trip is attempted while locked.
  Future<void> _showEmergencyLockNotice() async {
    await _openEmergencyDetailsScreen();
  }

  /// Hydrates the in-memory lock from the persisted cache when the app
  /// returns to the foreground. The background isolate persists lock ids
  /// via SharedPreferences (cross-isolate), and the live Firestore listener
  /// may not have emitted yet, so the cache is the authoritative resume
  /// source. Only upgrades/reinforces the lock; unlock transitions remain
  /// owned by the listener.
  Future<void> _refreshEmergencyLockFromCache() async {
    final cached = await _emergencyLockService.cachedState();
    if (!mounted || !cached.isLocked) return;
    if (!cached.fromCache) return;
    if (cached.isLocked &&
        (!_emergencyLock.isLocked ||
            cached.lockingCaseCount != _emergencyLock.lockingCaseCount)) {
      _emergencyLockNotifier.value = cached;
      setState(() => _emergencyLock = cached);
    }
  }

  Future<void> _checkWalkthroughStatus() async {
    final completed = await const LocalStorageService()
        .readWalkthroughCompleted();
    if (!completed && mounted) {
      _showWalkthroughOverlay();
    }
  }

  // Global cancellation flag for the vibration alarm loop.
  // Set true when the alarm fires; set false INSTANTLY by any action button so
  // every pending await in _runVibrateLoop aborts before its next vibration burst.
  // -------------------------------------------------------------------------
  // Lifecycle — register / unregister notification response callback.
  //
  // By setting NotificationService.onActionReceived here, the notification
  // response router (both foreground and killed-app) can call trip methods
  // directly on the live HomeScreenState without a GlobalKey.
  // -------------------------------------------------------------------------
  @override
  void dispose() {
    _removeWalkthroughOverlay(updateState: false);
    WidgetsBinding.instance.removeObserver(this);
    // Unregister so stale callbacks from a destroyed widget are never called.
    NotificationService.onActionReceived = null;
    Vibration.cancel();
    tripTimer?.cancel();
    _arrivalTimer?.cancel();
    _emergencyLockSub?.cancel();
    _emergencyLockNotifier.dispose();
    _geofenceService.stopMonitoring();
    OfflineSyncService().stopPeriodicQueueDrain();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _homeLat = widget.initialHomeLat;
    _homeLng = widget.initialHomeLng;
    WidgetsBinding.instance.addObserver(this);
    NotificationService.onActionReceived = _routeNotificationAction;
    _initEmergencyTripLock();
    if (!_isTestEnvironment) {
      FlutterBackgroundService().on('arrivalDetected').listen((event) {
        if (!mounted) return;
        final dest = event?['destination'] as String? ?? destination;
        _handleArrivalDetected(dest);
      });
      FlutterBackgroundService().on('timeoutDetected').listen((event) {
        if (!mounted) return;
        _handleTimeoutDetected();
      });
    }
    _restoreActiveTrip();
    _checkWalkthroughStatus();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    debugPrint('[LisKo-BG-Diag] App lifecycle state changed: ${state.name}');
    if (state == AppLifecycleState.resumed) {
      FirebaseService().refreshLocalTrips();
      _checkCompletionFeedback();
      _refreshEmergencyLockFromCache();
      OfflineSyncService().drainEmergencyQueue();

      if ((isTimeoutWarning || isArrived) && safetyCheckDeadline != null) {
        final now = DateTime.now();
        if (now.isAfter(safetyCheckDeadline!)) {
          if (!_isEscalating) {
            try {
              if (Navigator.of(context).canPop()) {
                Navigator.of(context).popUntil((route) => route.isFirst);
              }
            } catch (_) {}
            _escalateEmergencyAlert(isManualSos: false);
          }
        } else if (!_safetyScreenOpen && !_alertScreenOpen) {
          _presentSafetyScreen();
        }
      }
    }
  }

  Future<void> _checkCompletionFeedback() async {
    final showFeedback = await const LocalStorageService()
        .consumeTripCompletedFeedback();
    if (showFeedback && mounted) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Trip completed. Trip monitoring has stopped.',
            style: GoogleFonts.plusJakartaSans(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
          backgroundColor: const Color(0xFF10B981),
          duration: const Duration(seconds: 4),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      );
    }
  }

  bool _safetyScreenOpen = false;

  void _presentSafetyScreen() {
    if (!mounted ||
        _safetyScreenOpen ||
        _alertScreenOpen ||
        safetyCheckDeadline == null) {
      return;
    }
    final now = DateTime.now();
    if (now.isAfter(safetyCheckDeadline!)) return;

    _safetyScreenOpen = true;

    if (isTimeoutWarning) {
      timeoutCountdown = safetyCheckDeadline!.difference(now).inSeconds;
      _startTimeoutCountdownTimer();
    } else {
      arrivalCountdown = safetyCheckDeadline!.difference(now).inSeconds;
      _startArrivalCountdownTimer();
    }

    Navigator.push(
      context,
      PageRouteBuilder(
        opaque: false,
        fullscreenDialog: true,
        pageBuilder: (context, _, __) => TimesUpScreen(
          isTimeoutWarning: isTimeoutWarning,
          onSafe: () {
            Vibration.cancel();
            NotificationService().cancelArrivalAlarm();
            if (Navigator.of(context).canPop()) Navigator.of(context).pop();
            _endTrip(safe: true);
          },
          onExtend: () {
            Vibration.cancel();
            NotificationService().cancelArrivalAlarm();
            if (Navigator.of(context).canPop()) Navigator.of(context).pop();
            _extendTrip();
          },
          onHelp: () {
            Vibration.cancel();
            NotificationService().cancelArrivalAlarm();
            _triggerEmergencyFlow(immediate: false);
          },
          deadline: safetyCheckDeadline!,
        ),
      ),
    ).whenComplete(() {
      _safetyScreenOpen = false;
    });
  }

  Future<void> _restoreActiveTrip() async {
    debugPrint('[LisKo-BG-Diag] _restoreActiveTrip() started');
    const storage = LocalStorageService();
    final data = await storage.readActiveTrip();
    if (data == null || !mounted) {
      debugPrint(
        '[LisKo-BG-Diag] _restoreActiveTrip(): No active trip found in LocalStorageService',
      );
      _checkCompletionFeedback();
      return;
    }

    final dest = data['destination'] as String? ?? 'Campus';
    final totalSecs = data['totalDurationSeconds'] as int? ?? 45 * 60;
    final expMs = data['expectedArrivalAtMs'] as int?;
    final arrived = data['isArrived'] as bool? ?? false;
    final safetyMs = data['safetyCheckDeadlineMs'] as int?;
    final tId = data['tripId'] as String? ?? '';
    final startedMs = data['startedAtMs'] as int?;
    final isTimeout = data['isTimeoutWarning'] as bool? ?? false;
    final wasExt = data['wasExtended'] as bool? ?? false;

    debugPrint(
      '[LisKo-BG-Diag] _restoreActiveTrip(): Active trip found: '
      'destination=$dest, expMs=$expMs, arrived=$arrived, isTimeout=$isTimeout',
    );

    setState(() {
      tripActive = true;
      destination = dest;
      totalDuration = Duration(seconds: totalSecs);
      expectedArrivalAt = expMs != null
          ? DateTime.fromMillisecondsSinceEpoch(expMs)
          : null;
      isArrived = arrived;
      isTimeoutWarning = isTimeout;
      safetyCheckDeadline = safetyMs != null
          ? DateTime.fromMillisecondsSinceEpoch(safetyMs)
          : null;
      tripId = tId;
      tripStartedAt = startedMs != null
          ? DateTime.fromMillisecondsSinceEpoch(startedMs)
          : null;
      _wasExtended = wasExt;
      selectedTab = 0;

      if (isTimeout || isArrived) {
        remaining = Duration.zero;
      }
    });

    final now = DateTime.now();
    if ((isArrived || isTimeout) && safetyCheckDeadline != null) {
      if (now.isAfter(safetyCheckDeadline!)) {
        // Already expired while app was closed
        if (!_isEscalating) {
          _escalateEmergencyAlert(isManualSos: false);
        }
      } else {
        _presentSafetyScreen();
      }
    } else if (expectedArrivalAt != null) {
      if (now.isAfter(expectedArrivalAt!)) {
        debugPrint(
          '[LisKo-BG-Diag] _restoreActiveTrip(): Trip already expired upon restoration',
        );
        _handleArrivalDetected(destination);
      } else {
        remaining = expectedArrivalAt!.difference(now);
        debugPrint(
          '[LisKo-BG-Diag] _restoreActiveTrip(): Restoring ongoing trip. Invoking startService() and _startTravelTimer()',
        );
        if (!_isTestEnvironment) {
          FlutterBackgroundService().startService().then((_) {
            FlutterBackgroundService().invoke('startTripMonitoring');
          });
        }
        _startTravelTimer();
      }
    }
  }

  // -------------------------------------------------------------------------
  // Notification action router
  //
  // Called by NotificationService._handleNotificationResponse() (foreground /
  // background-resumed) and by _LaunchGate._dispatchPendingNotificationAction()
  // (killed-app restart path).
  // -------------------------------------------------------------------------
  void _routeNotificationAction(String actionId) {
    if (!mounted) return;
    debugPrint('[HomeScreenState] Routing notification action: "$actionId"');
    switch (actionId) {
      case kNotifActionSafe:
        handleSafeAction();
        break;
      case kNotifActionExtend:
        handleExtendAction();
        break;
      case kNotifActionSos:
        handleSosAction();
        break;
      default:
        debugPrint(
          '[HomeScreenState] Unknown notification actionId: "$actionId"',
        );
    }
  }

  // -------------------------------------------------------------------------
  // Public trip action handlers — callable from outside the widget tree via
  // NotificationService.onActionReceived.
  // -------------------------------------------------------------------------

  /// Handles safety confirmation. Completes trip if arrived/timed out; otherwise confirms safety while keeping trip active.
  void _handleSafePressed() {
    if (isArrived || isTimeoutWarning) {
      _endTrip(safe: true);
    } else {
      _handlePreArrivalSafeAction();
    }
  }

  void _handlePreArrivalSafeAction() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          "You're safe! Your trip to $destination remains active until you arrive.",
          style: GoogleFonts.plusJakartaSans(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: Colors.white,
          ),
        ),
        backgroundColor: const Color(0xFF10B981),
        duration: const Duration(seconds: 4),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  /// Public action handler callable from NotificationService when user taps "I'm Safe".
  void handleSafeAction() {
    if (!mounted) return;
    Vibration.cancel();
    NotificationService().cancelArrivalAlarm();
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).popUntil((route) => route.isFirst);
    }
    _handleSafePressed();
  }

  /// Extends the trip timer by 15 minutes. Cancels current vibration loop.
  void handleExtendAction() {
    if (!mounted) return;
    Vibration.cancel();
    NotificationService().cancelArrivalAlarm();
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).popUntil((route) => route.isFirst);
    }
    _extendTrip();
  }

  /// Immediately triggers the emergency SOS flow (bypasses 5-second countdown).
  void handleSosAction() async {
    if (!mounted) return;
    Vibration.cancel();
    NotificationService().cancelArrivalAlarm();
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).popUntil((route) => route.isFirst);
    }
    final isForeground =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

    if (isForeground) {
      _triggerEmergencyFlow(immediate: false);
    } else {
      if (_isPreparingSos) return;
      _isPreparingSos = true;

      await Future.delayed(const Duration(seconds: 5));

      if (!mounted) return;
      if (_isPreparingSos) {
        await _escalateEmergencyAlert(isManualSos: true);
        if (mounted) {
          setState(() {
            _isPreparingSos = false;
          });
        }
      }
    }
  }

  static Position? testPositionOverride;

  @visibleForTesting
  Future<bool> startTripForTesting(String destination, Duration duration) {
    return _startTrip(destination, duration);
  }

  Future<bool> _startTrip(String selectedDestination, Duration duration) async {
    // Emergency lock: never start a trip while an emergency case is unresolved.
    if (_emergencyLock.isLocked) {
      debugPrint(
        '[LisKo-UI] Trip start blocked by emergency lock '
        '(${_emergencyLock.lockingCaseCount} unresolved).',
      );
      await _showEmergencyLockNotice();
      return false;
    }

    // Verify Active Parent Connection Requirement at startTrip boundary
    final linkingService = widget.linkingService ?? StudentLinkingService();
    final bool hasActiveParent = await linkingService.verifyActiveParentLink();
    if (_emergencyLock.isLocked) {
      await _showEmergencyLockNotice();
      return false;
    }
    if (!hasActiveParent) {
      unawaited(_showParentConnectionRequiredModal());
      return false;
    }

    if (!mounted) return false;
    final canStart = await PermissionService().checkTripRequirements(context);
    if (!canStart) return false;

    // GPS Proximity Guard: Prevent same-location trip creation
    if (!_isTestEnvironment || testPositionOverride != null) {
      try {
        final service = GeofenceService();
        final target = await service.resolveTarget(selectedDestination);
        if (target != null) {
          Position? position = testPositionOverride;
          if (position == null) {
            try {
              position = await Geolocator.getCurrentPosition(
                desiredAccuracy: LocationAccuracy.high,
                timeLimit: const Duration(seconds: 5),
              );
            } catch (e) {
              debugPrint(
                'HomeScreenState: _startTrip GPS timeout, falling back: $e',
              );
              position = await Geolocator.getLastKnownPosition();
            }
          }

          if (position != null) {
            final dist = Geolocator.distanceBetween(
              position.latitude,
              position.longitude,
              target.latitude,
              target.longitude,
            );

            if (dist <= target.radiusMeters) {
              if (mounted) {
                ScaffoldMessenger.of(context).hideCurrentSnackBar();
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      'You are already at ${target.name}. Please select a different destination.',
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                    backgroundColor: AppColors.body,
                    behavior: SnackBarBehavior.floating,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                );
              }
              return false;
            }
          }
        }
      } catch (e) {
        debugPrint('Proximity guard check failed: $e');
      }
    }

    _executeStartTrip(selectedDestination, duration);
    return true;
  }

  void _startTravelTimer() {
    tripTimer?.cancel();
    _lastTimerLogTime = null;
    tripTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final currentTime = DateTime.now();
      if (expectedArrivalAt != null) {
        final diff = expectedArrivalAt!.difference(currentTime);
        setState(() => remaining = diff.isNegative ? Duration.zero : diff);

        final now = DateTime.now();
        if (_lastTimerLogTime == null ||
            now.difference(_lastTimerLogTime!) >= const Duration(seconds: 30)) {
          _lastTimerLogTime = now;
          final lifecycle =
              WidgetsBinding.instance.lifecycleState?.name ?? 'unknown';
          debugPrint(
            '[LisKo-BG-Diag] UI timer heartbeat: time=${now.toIso8601String()}, '
            'remaining=${remaining.inSeconds}s, expectedArrivalAt=${expectedArrivalAt?.toIso8601String()}, '
            'lifecycle=$lifecycle',
          );
        }
      }
    });
  }

  void _startArrivalCountdownTimer() {
    _arrivalTimer?.cancel();

    _arrivalTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (!mounted) return;
      final now = DateTime.now();
      if (safetyCheckDeadline != null && now.isAfter(safetyCheckDeadline!)) {
        _arrivalTimer?.cancel();
        if (!_isEscalating) {
          try {
            if (Navigator.of(context).canPop()) {
              Navigator.of(context).popUntil((route) => route.isFirst);
            }
          } catch (_) {}
          _escalateEmergencyAlert(isManualSos: false);
        }
      } else if (safetyCheckDeadline != null) {
        final rem = safetyCheckDeadline!.difference(now).inSeconds;
        setState(() => arrivalCountdown = rem);
      }
    });
  }

  Future<void> _executeStartTrip(
    String selectedDestination,
    Duration duration,
  ) async {
    // Defensive second gate: the lock state may have refreshed between the
    // caller's check and this execution.
    if (_emergencyLock.isLocked) {
      await _showEmergencyLockNotice();
      return;
    }
    tripTimer?.cancel();
    _arrivalTimer?.cancel();
    final now = DateTime.now();
    final newTripId = now.millisecondsSinceEpoch.toString();
    setState(() {
      tripActive = true;
      tripStaged = false;
      isArrived = false;

      _isEscalating = false;
      arrivalCountdown = 90;
      isTimeoutWarning = false;

      destination = selectedDestination;
      totalDuration = duration;
      expectedArrivalAt = now.add(duration);
      remaining = duration;
      tripId = newTripId;
      tripStartedAt = now;
      _wasExtended = false;
      selectedTab = 0;
    });

    await const LocalStorageService().saveActiveTrip(
      isActive: true,
      destination: destination,
      totalDurationSeconds: totalDuration.inSeconds,
      expectedArrivalAtMs: expectedArrivalAt?.millisecondsSinceEpoch,
      isArrived: false,
      tripId: tripId,
      startedAtMs: tripStartedAt?.millisecondsSinceEpoch,
      wasExtended: false,
    );
    debugPrint(
      '[LisKo-BG-Diag] saveActiveTrip() write COMPLETED for tripId: $tripId, destination: $destination, expectedArrivalAtMs: ${expectedArrivalAt?.millisecondsSinceEpoch}',
    );

    FirebaseService().refreshLocalTrips();
    OfflineSyncService().startPeriodicQueueDrain();

    if (!_isTestEnvironment) {
      await FlutterBackgroundService().startService();
      FlutterBackgroundService().invoke('startTripMonitoring');
    }

    // Sync to Firebase
    FirebaseService()
        .saveOrUpdateTrip(
          tripId: tripId,
          destination: destination,
          estimatedTravelMinutes: totalDuration.inMinutes,
          startedAt: tripStartedAt ?? now,
          expectedArrivalAt: expectedArrivalAt,
          status: 'active',
          wasExtended: false,
        )
        .then((status) {
          debugPrint(
            '[LisKo-UI] Start trip Firestore write outcome for $tripId: $status',
          );
          if (status == FirestoreWriteStatus.failed) {
            developer.log(
              'MainDashboardScreen: Active trip $tripId write failed; queued for background sync.',
            );
          }
        })
        .catchError((Object e, StackTrace st) {
          debugPrint(
            '[LisKo-UI] Start trip Firestore write error for $tripId: $e',
          );
        });

    // 2. Start Travel Countdown Timer using Timestamp Comparison
    _startTravelTimer();

    if (!_isTestEnvironment) {
      Geolocator.getCurrentPosition(
            desiredAccuracy: LocationAccuracy.best,
            timeLimit: const Duration(seconds: 10),
          )
          .then((pos) {
            if (mounted) {
              _cachedActiveTripPosition = pos;
              const LocalStorageService().updateCachedLocation(
                pos.latitude,
                pos.longitude,
              );
            }
          })
          .catchError((_) {});
    }
  }

  void _startTimeoutCountdownTimer() {
    _arrivalTimer?.cancel();

    _arrivalTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (!mounted) return;
      final now = DateTime.now();
      if (safetyCheckDeadline != null && now.isAfter(safetyCheckDeadline!)) {
        _arrivalTimer?.cancel();
        if (!_isEscalating) {
          try {
            if (Navigator.of(context).canPop()) {
              Navigator.of(context).popUntil((route) => route.isFirst);
            }
          } catch (_) {}
          _escalateEmergencyAlert(isManualSos: false);
        }
      } else if (safetyCheckDeadline != null) {
        final rem = safetyCheckDeadline!.difference(now).inSeconds;
        setState(() => timeoutCountdown = rem);
      }
    });
  }

  void _handleTimeoutDetected() async {
    if (isArrived || isTimeoutWarning) return;
    tripTimer?.cancel();
    final now = DateTime.now();

    setState(() {
      isTimeoutWarning = true;
      safetyCheckDeadline = now.add(const Duration(seconds: 90));
      timeoutCountdown = 90;
      selectedTab = 0;
    });

    await const LocalStorageService().saveActiveTrip(
      isActive: true,
      destination: destination,
      totalDurationSeconds: totalDuration.inSeconds,
      expectedArrivalAtMs: expectedArrivalAt?.millisecondsSinceEpoch,
      isArrived: false,
      isTimeoutWarning: true,
      safetyCheckDeadlineMs: safetyCheckDeadline?.millisecondsSinceEpoch,
      tripId: tripId,
      startedAtMs: tripStartedAt?.millisecondsSinceEpoch,
      wasExtended: _wasExtended,
    );

    if (tripId.isNotEmpty && tripStartedAt != null) {
      FirebaseService().saveOrUpdateTrip(
        tripId: tripId,
        destination: destination,
        estimatedTravelMinutes: totalDuration.inMinutes,
        startedAt: tripStartedAt!,
        expectedArrivalAt: expectedArrivalAt,
        status: 'timeout_warning',
        wasExtended: _wasExtended,
      );
    }

    _startTimeoutCountdownTimer();

    Geolocator.getCurrentPosition(
          desiredAccuracy: LocationAccuracy.best,
          timeLimit: const Duration(seconds: 5),
        )
        .then((pos) {
          if (mounted) {
            _cachedActiveTripPosition = pos;
            const LocalStorageService().updateCachedLocation(
              pos.latitude,
              pos.longitude,
            );
          }
        })
        .catchError((_) {});

    NotificationService().cancelPersistentTripNotification();
    NotificationService().showTimeoutAlarm(destination);

    _presentSafetyScreen();
  }

  /// Triggers arrival state and begins 90-second escalation countdown.
  void _handleArrivalDetected(String destinationName) async {
    if (isArrived) return;
    debugPrint(
      '[LisKo-Arrival-Trace] T+${DateTime.now().millisecondsSinceEpoch} ms: _handleArrivalDetected called for $destinationName',
    );
    tripTimer?.cancel();
    final now = DateTime.now();

    setState(() {
      isArrived = true;
      isTimeoutWarning = false;
      safetyCheckDeadline = now.add(const Duration(seconds: 90));
      arrivalCountdown = 90;
      selectedTab = 0;
    });
    debugPrint(
      '[LisKo-Arrival-Trace] T+${DateTime.now().millisecondsSinceEpoch} ms: setState(isArrived = true) executed -> ActiveTripScreen.buildArrivalView triggered',
    );

    await const LocalStorageService().saveActiveTrip(
      isActive: true,
      destination: destination,
      totalDurationSeconds: totalDuration.inSeconds,
      expectedArrivalAtMs: expectedArrivalAt?.millisecondsSinceEpoch,
      isArrived: true,
      safetyCheckDeadlineMs: safetyCheckDeadline?.millisecondsSinceEpoch,
      tripId: tripId,
      startedAtMs: tripStartedAt?.millisecondsSinceEpoch,
      wasExtended: _wasExtended,
    );

    if (tripId.isNotEmpty && tripStartedAt != null) {
      FirebaseService().saveOrUpdateTrip(
        tripId: tripId,
        destination: destination,
        estimatedTravelMinutes: totalDuration.inMinutes,
        startedAt: tripStartedAt!,
        expectedArrivalAt: expectedArrivalAt,
        status: 'arrived',
        wasExtended: _wasExtended,
      );
    }

    _startArrivalCountdownTimer();

    NotificationService().cancelPersistentTripNotification();
    if (!_alertScreenOpen) {
      NotificationService().showArrivalAlarm(destinationName);
      _presentSafetyScreen();
    }
  }

  /// Public test & demonstration helper allowing simulation of GPS arrival.
  void simulateGeofenceArrival() {
    _handleArrivalDetected(destination);
  }

  bool _isEscalating = false;
  Position? _cachedActiveTripPosition;

  /// Dispatches offline SMS emergency alerts when 90-second timer expires or manual SOS is triggered.
  Future<void> _escalateEmergencyAlert({bool isManualSos = false}) async {
    if (_isEscalating) return;
    if (!isManualSos && _isPreparingSos) {
      return; // Prevent timeouts from clashing with the 5-sec SOS countdown
    }
    if (!isManualSos) {
      final claimed = await const LocalStorageService()
          .claimAutomaticEscalation();
      if (!claimed) {
        debugPrint(
          '[LisKo-UI] Escalation already claimed by another handler. Syncing idle state.',
        );
        if (mounted) {
          _resetTripStateToIdle();
        }
        return;
      }
    }
    _isEscalating = true;
    Vibration.cancel();

    try {
      double? lat;
      double? lng;
      double? acc;
      String? locError;

      // Acquire emergency location using shared LocationService
      if (isManualSos) {
        // The dispatch service records the Firestore emergency event exactly
        // once with the acquired nullable coordinates; the dashboard only
        // reports the outcome. It must not build or record a second event.
        final result = await EmergencyDispatchService()
            .executeManualSosDispatch(
              cachedPosition: _cachedActiveTripPosition,
              tripId: tripId,
              destination: destination,
              totalDuration: totalDuration,
              startedAt: tripStartedAt,
              expectedArrivalAt: expectedArrivalAt,
              triggerSource: tripActive
                  ? EmergencyTriggerSource.needHelp
                  : EmergencyTriggerSource.distressSignal,
            );
        await _refreshEmergencyLockFromCache();
        if (!result.isRecorded) {
          debugPrint(
            '[MainDashboard] Manual SOS Firestore recording failed '
            '(${result.recordingStatus.name}): ${result.recordingError}',
          );
        }
        if (mounted) {
          final feedback = buildManualSosOutcomeFeedback(result);
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              backgroundColor: feedback.backgroundColor,
              duration: const Duration(seconds: 6),
              content: Text(feedback.message),
            ),
          );
        }
      } else {
        final locResult = await LocationService().acquireEmergencyLocation(
          cachedTripPosition: _cachedActiveTripPosition,
        );

        lat = locResult.latitude;
        lng = locResult.longitude;
        acc = locResult.accuracy;
        locError = locResult.locationError;

        List<String> sentList = [];
        bool permissionDenied = (locError == 'Permission Denied');
        try {
          final studentUid = await FirebaseService().ensureAnonymousAuth();
          debugPrint('Dispatching SMS alert (isManualSos: $isManualSos)...');
          sentList = await _smsAlertService.dispatchEmergencyAlert(
            destination: destination,
            studentUid: studentUid,
            latitude: lat,
            longitude: lng,
            accuracy: acc,
            locationError: locError,
            isArrived: isArrived,
          );
          debugPrint(
            'SMS successfully dispatched to ${sentList.length} contacts.',
          );
          await NotificationService().showEmergencySentNotification(
            sentList,
            permissionDenied: permissionDenied,
          );
        } catch (e) {
          if (e.toString().contains('SMS_PERMISSION_DENIED')) {
            permissionDenied = true;
            await NotificationService().showEmergencySentNotification(
              [],
              permissionDenied: true,
            );
          } else {
            await NotificationService().showEmergencySentNotification(
              [],
              permissionDenied: false,
            );
          }
        }

        await const LocalStorageService().saveActiveTrip(isActive: false);

        // Log the trip locally as Alert
        final storage = const LocalStorageService();
        final history = await storage.readTripHistory();

        String eventType = isArrived ? 'Arrival Unconfirmed' : 'Timer Expired';
        String eventDestination = destination;

        // The emergency event ID must use the verified evt_ format; the active
        // trip ID belongs in the request's tripId field, never as the event
        // ID. Local history keeps the trip ID for per-trip dedupe and falls
        // back to the emergency event ID when no active trip exists.
        final emergencyEventId = FirebaseService.generateEmergencyEventId();
        final recordId = tripId.isNotEmpty ? tripId : emergencyEventId;
        final newTrip = TripRecord(
          id: recordId,
          destination: eventDestination,
          durationMinutes: totalDuration.inMinutes,
          status: eventType,
          timestamp: DateTime.now(),
          wasExtended: _wasExtended,
        );

        final existingIndex = history.indexWhere((t) => t.id == recordId);
        List<TripRecord> updatedHistory;
        if (existingIndex >= 0) {
          updatedHistory = List<TripRecord>.from(history);
          updatedHistory[existingIndex] = newTrip;
        } else {
          updatedHistory = [...history, newTrip];
        }
        await storage.saveTripHistory(updatedHistory);
        await FirebaseService().refreshLocalTrips();

        if (tripId.isNotEmpty && tripStartedAt != null) {
          FirebaseService().saveOrUpdateTrip(
            tripId: tripId,
            destination: destination,
            estimatedTravelMinutes: totalDuration.inMinutes,
            startedAt: tripStartedAt!,
            expectedArrivalAt: expectedArrivalAt,
            completedAt: DateTime.now(),
            status: 'expired',
            wasExtended: _wasExtended,
          );
        }

        try {
          final firebaseService = FirebaseService();
          final request = await firebaseService.buildEmergencyEventRequest(
            eventId: emergencyEventId,
            deviceId: 'local_device',
            tripId: tripId,
            latitude: lat,
            longitude: lng,
            emergencyType: 'TIMEOUT_ESCALATION',
            triggeredAtMs: DateTime.now().millisecondsSinceEpoch,
          );
          final uid = await firebaseService.ensureAnonymousAuth();
          await _emergencyLockService.markEmergencyRecordingInFlight(
            emergencyEventId,
            studentUid: uid,
          );
          await _emergencyLockService.addLocalLockCaseId(emergencyEventId, studentUid: uid);
          await OfflineSyncService().enqueueEmergencyEvent(request, studentUid: uid);
          await _refreshEmergencyLockFromCache();
          final outcome = await firebaseService.recordEmergencyEvent(request);
          if (outcome.isRecorded) {
            final lockCaseId = outcome.receipt?.caseId ?? emergencyEventId;
            if (lockCaseId != emergencyEventId) {
              await _emergencyLockService.clearEmergencyRecordingInFlight(
                emergencyEventId,
                studentUid: uid,
              );
              await _emergencyLockService.markEmergencyRecordingInFlight(
                lockCaseId,
                studentUid: uid,
              );
            }
            await const LocalStorageService().saveActiveEmergencyCaseId(
              lockCaseId,
              studentUid: uid,
            );
            await _emergencyLockService.addLocalLockCaseId(lockCaseId, studentUid: uid);
            await OfflineSyncService().removeEmergencyQueueItem(
              emergencyEventId,
            );
            await _refreshEmergencyLockFromCache();
          } else {
            await _emergencyLockService.clearEmergencyRecordingInFlight(
              emergencyEventId,
              studentUid: uid,
            );
            if (isPermanentEmergencyRecordingError(outcome.error)) {
              await OfflineSyncService().removeEmergencyQueueItem(
                emergencyEventId,
              );
              await _emergencyLockService.removeLocalLockCaseId(
                emergencyEventId,
                studentUid: uid,
              );
            }
            debugPrint(
              '[MainDashboard] Emergency Firestore recording failed: ${outcome.error}',
            );
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text(
                    'Emergency alert was NOT saved to Firebase. Check your connection.',
                  ),
                ),
              );
            }
          }
        } catch (e) {
          debugPrint(
            '[MainDashboard] Emergency Firestore recording failed: $e',
          );
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Emergency alert was NOT saved to Firebase. Check your connection.',
                ),
              ),
            );
          }
        }

        if (mounted) {
          final statusMessage = permissionDenied
              ? "Failed to request Timer expiry SMS (Permission Denied)."
              : sentList.isEmpty
              ? "Failed to request Timer expiry SMS."
              : "Timer expiry SMS request sent to ${sentList.join(", ")}.";

          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              backgroundColor: permissionDenied || sentList.isEmpty
                  ? AppColors.body
                  : AppColors.primary,
              duration: const Duration(seconds: 5),
              content: Text(statusMessage),
            ),
          );
        }
      }

      // Cleanup all background location monitoring and timers to ensure zero-surveillance
      tripTimer?.cancel();
      _arrivalTimer?.cancel();
      Vibration.cancel();
      NotificationService().cancelArrivalAlarm();
      _geofenceService.stopMonitoring();

      debugPrint('[Cleanup] All location monitoring stopped after emergency.');
    } catch (e) {
      debugPrint('Unhandled error in _escalateEmergencyAlert: $e');
    } finally {
      _resetTripStateToIdle();
      if (!_isTestEnvironment) FlutterBackgroundService().invoke('stopService');
    }
  }

  void _resetTripStateToIdle() {
    _safetyScreenOpen = false;
    _alertScreenOpen = false;
    _isPreparingSos = false;
    _isEscalating = false;
    tripTimer?.cancel();
    _arrivalTimer?.cancel();
    Vibration.cancel();
    NotificationService().cancelArrivalAlarm();
    _geofenceService.stopMonitoring();

    if (mounted) {
      setState(() {
        tripActive = false;
        isArrived = false;
        isTimeoutWarning = false;
        remaining = Duration.zero;
        arrivalCountdown = 90;
        expectedArrivalAt = null;
        safetyCheckDeadline = null;
        tripId = '';
        tripStartedAt = null;
        selectedTab = 0;
      });

      FirebaseService().refreshLocalTrips();
      _refreshEmergencyLockFromCache();

      try {
        if (Navigator.of(context).canPop()) {
          Navigator.of(context).popUntil((route) => route.isFirst);
        }
      } catch (_) {}
    }
  }

  bool _isCancellingTrip = false;

  Future<void> _confirmAndCancelTrip() async {
    if (_isCancellingTrip || !tripActive) return;

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text(
          'Cancel this trip?',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        content: const Text(
          'Your trip monitoring will stop. Your Parent will see that this trip was cancelled.',
        ),
        actions: [
          TextButton(
            key: const ValueKey('keep-trip-button'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Keep Trip'),
          ),
          ElevatedButton(
            key: const ValueKey('confirm-cancel-trip-button'),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Cancel Trip'),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted && tripActive && !_isCancellingTrip) {
      _isCancellingTrip = true;
      try {
        await _endTrip(safe: false);
      } finally {
        _isCancellingTrip = false;
      }
    }
  }

  Future<void> _endTrip({bool safe = false}) async {
    tripTimer?.cancel();
    _arrivalTimer?.cancel();
    Vibration.cancel();
    NotificationService().cancelArrivalAlarm();
    OfflineSyncService().stopPeriodicQueueDrain();

    // Immediate GPS shutdown preserving Zero-Surveillance privacy
    _geofenceService.stopMonitoring();

    await const LocalStorageService().saveActiveTrip(isActive: false);

    // Log the trip locally
    final storage = const LocalStorageService();
    final history = await storage.readTripHistory();
    final String targetId = tripId.isNotEmpty
        ? tripId
        : DateTime.now().millisecondsSinceEpoch.toString();
    final newTrip = TripRecord(
      id: targetId,
      destination: destination,
      durationMinutes: totalDuration.inMinutes,
      status: safe ? 'Arrived Safely' : 'Cancelled',
      timestamp: DateTime.now(),
      wasExtended: _wasExtended,
    );
    final existingIndex = history.indexWhere((t) => t.id == targetId);
    List<TripRecord> updatedHistory;
    if (existingIndex >= 0) {
      updatedHistory = List<TripRecord>.from(history);
      updatedHistory[existingIndex] = newTrip;
    } else {
      updatedHistory = [...history, newTrip];
    }
    await storage.saveTripHistory(updatedHistory);
    await FirebaseService().refreshLocalTrips();

    if (tripId.isNotEmpty) {
      FirebaseService()
          .saveOrUpdateTrip(
            tripId: tripId,
            destination: destination,
            estimatedTravelMinutes: totalDuration.inMinutes,
            startedAt: tripStartedAt ?? DateTime.now(),
            expectedArrivalAt: expectedArrivalAt,
            completedAt: DateTime.now(),
            status: safe ? 'arrived' : 'cancelled',
            wasExtended: _wasExtended,
          )
          .then((status) {
            debugPrint(
              '[LisKo-UI] End trip (${safe ? "arrived" : "cancelled"}) Firestore write outcome for $tripId: $status',
            );
          })
          .catchError((Object e, StackTrace st) {
            debugPrint(
              '[LisKo-UI] End trip Firestore write error for $tripId: $e',
            );
          });
    }

    if (safe && destination.isNotEmpty) {
      try {
        final studentUid = await FirebaseService().ensureAnonymousAuth();
        await _smsAlertService.dispatchPrimaryArrivalSms(
          destination: destination,
          studentUid: studentUid,
        );
      } catch (e) {
        debugPrint('Primary safe arrival SMS notice (${e.runtimeType}).');
      }
    }

    if (safe && mounted) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Trip completed. Trip monitoring has stopped.',
            style: GoogleFonts.plusJakartaSans(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
          backgroundColor: const Color(0xFF10B981),
          duration: const Duration(seconds: 4),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      );
    }

    setState(() {
      tripActive = false;
      isArrived = false;
      isTimeoutWarning = false;

      _isEscalating = false;
      remaining = Duration.zero;
      arrivalCountdown = 90;
      expectedArrivalAt = null;
      safetyCheckDeadline = null;
      tripId = '';
      tripStartedAt = null;
    });

    if (!_isTestEnvironment) FlutterBackgroundService().invoke('stopService');
  }

  Future<void> _extendTrip() async {
    _arrivalTimer?.cancel();
    final bool wasArrived = isArrived;

    final currentTime = DateTime.now();
    // If we've already passed expectedArrivalAt, or it's null, base it on now
    if (expectedArrivalAt == null || currentTime.isAfter(expectedArrivalAt!)) {
      expectedArrivalAt = currentTime.add(const Duration(minutes: 15));
    } else {
      expectedArrivalAt = expectedArrivalAt!.add(const Duration(minutes: 15));
    }

    setState(() {
      isArrived = false;
      isTimeoutWarning = false;

      arrivalCountdown = 90;

      remaining = expectedArrivalAt!.difference(currentTime);
      _wasExtended = true;
    });

    await const LocalStorageService().saveActiveTrip(
      isActive: true,
      destination: destination,
      totalDurationSeconds: totalDuration.inSeconds,
      expectedArrivalAtMs: expectedArrivalAt?.millisecondsSinceEpoch,
      isArrived: false,
      isTimeoutWarning: false,
      suppressArrivalUntilExit: wasArrived,
      tripId: tripId,
      startedAtMs: tripStartedAt?.millisecondsSinceEpoch,
      wasExtended: true,
    );

    if (tripId.isNotEmpty && tripStartedAt != null) {
      FirebaseService().saveOrUpdateTrip(
        tripId: tripId,
        destination: destination,
        estimatedTravelMinutes: totalDuration.inMinutes,
        startedAt: tripStartedAt!,
        expectedArrivalAt: expectedArrivalAt,
        status: 'Trip Extended',
        wasExtended: true,
      );
    }

    // Re-enable travel countdown & restart geofence monitoring
    _geofenceService.startMonitoring(
      destination: destination,
      onArrival: (target, distance) {
        if (!mounted) return;
        _handleArrivalDetected(target.name);
      },
    );

    _startTravelTimer();
  }

  bool _alertScreenOpen = false;
  bool _sheetOpen = false;
  bool _verifyingParentForScheduler = false;

  bool _isPreparingSos = false;

  @visibleForTesting
  void triggerEmergencyFlowForTesting() => _triggerEmergencyFlow();

  void _triggerEmergencyFlow({bool immediate = false}) async {
    if (_alertScreenOpen || _isPreparingSos) return;

    _alertScreenOpen = true;
    _isPreparingSos = true; // Lock background timeouts
    await const LocalStorageService().saveEmergencyActive(true);

    bool? executed;
    try {
      if (!mounted) return;
      final permService = widget.permissionService ?? PermissionService();
      await permService.checkTripRequirements(context);

      // Wait for the user to return if they were sent to OS settings.
      final state = WidgetsBinding.instance.lifecycleState;
      if (state != null && state != AppLifecycleState.resumed) {
        await Future.delayed(const Duration(milliseconds: 500));
        while (WidgetsBinding.instance.lifecycleState != null &&
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed) {
          await Future.delayed(const Duration(milliseconds: 500));
        }
      }

      if (!mounted) return;

      // Re-check BOTH: Location Permission AND Location Services Enabled
      final bool hasLocationPermission =
          await permService.checkLocationPermission();
      final bool serviceEnabled =
          await permService.isLocationServiceEnabled();

      if (!hasLocationPermission || !serviceEnabled) {
        debugPrint(
          '[MainDashboard] Manual SOS aborted: location permission ($hasLocationPermission) '
          'or service ($serviceEnabled) disabled.',
        );
        if (mounted) {
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                !hasLocationPermission
                    ? 'Location permission is required for Manual SOS.'
                    : 'Location Service (GPS) must be turned ON for Manual SOS.',
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              backgroundColor: AppColors.primary,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        return;
      }

      // Check Active Parent Connection state without blocking Manual SOS:
      // Unlinked or offline students MUST still be able to trigger SOS
      // (notifying trusted contacts via SMS and recording/queuing in Firestore).
      final linkingService = widget.linkingService ?? StudentLinkingService();
      final ParentLinkVerificationState linkState =
          await linkingService.checkActiveParentLinkState();
      String? parentLinkNotice;
      if (linkState == ParentLinkVerificationState.noActiveParentConfirmed) {
        parentLinkNotice =
            'No active Parent is connected. Your emergency alert will be sent to your trusted contacts via SMS.';
        debugPrint(
          '[MainDashboard] Manual SOS proceeding without active Parent connection.',
        );
      } else if (linkState ==
          ParentLinkVerificationState.verificationUnavailable) {
        parentLinkNotice =
            'Unable to verify Parent connection right now. Proceeding with emergency alert via trusted contacts; cloud sync will retry when online.';
        debugPrint(
          '[MainDashboard] Manual SOS proceeding with Parent verification unavailable (offline/server error).',
        );
      }
      if (!mounted) return;
      executed = await Navigator.push<bool>(
        context,
        PageRouteBuilder(
          opaque: false,
          fullscreenDialog: true,
          pageBuilder: (context, _, __) => EmergencyAlertScreen(
            isManualSos: true,
            immediateExecute: immediate,
            parentLinkNotice: parentLinkNotice,
            onExecute: () => _escalateEmergencyAlert(isManualSos: true),
            onCancel: () {
              _isPreparingSos = false;
              if (isArrived && arrivalCountdown == 0) {
                _endTrip(safe: false);
              }
            },
          ),
        ),
      );

      if (executed == true && mounted) {
        try {
          if (Navigator.of(context).canPop()) {
            Navigator.of(context).popUntil((route) => route.isFirst);
          }
        } catch (_) {}
      }
    } finally {
      if (mounted) {
        _alertScreenOpen = false;
        _isPreparingSos = false;

        if (executed != true &&
            (isArrived || isTimeoutWarning) &&
            safetyCheckDeadline != null &&
            !_isEscalating) {
          final now = DateTime.now();
          if (now.isBefore(safetyCheckDeadline!) && !_safetyScreenOpen) {
            NotificationService().showArrivalAlarm(destination);
            _presentSafetyScreen();
          }
        }
      }
      await const LocalStorageService().saveEmergencyActive(false);
    }
  }

  void _openTripScheduler() async {
    if (_sheetOpen || _verifyingParentForScheduler) return;

    // Emergency lock: never stage/create a trip while an emergency case is
    // unresolved. This guards every scheduler entry point (Home button, Edit
    // Setup, walkthrough modal trigger).
    if (_emergencyLock.isLocked) {
      debugPrint(
        '[LisKo-UI] Trip setup blocked by emergency lock '
        '(${_emergencyLock.lockingCaseCount} unresolved).',
      );
      _showEmergencyLockNotice();
      return;
    }

    _verifyingParentForScheduler = true;
    final linkingService = widget.linkingService ?? StudentLinkingService();
    final bool hasActiveParent;
    try {
      hasActiveParent = await linkingService.verifyActiveParentLink();
    } finally {
      _verifyingParentForScheduler = false;
    }

    if (_emergencyLock.isLocked) {
      debugPrint(
        '[LisKo-UI] Trip setup blocked by emergency lock after verification.',
      );
      if (mounted) _showEmergencyLockNotice();
      return;
    }

    if (!hasActiveParent) {
      await _showParentConnectionRequiredModal();
      return;
    }
    if (_sheetOpen) return;
    _sheetOpen = true;
    if (!mounted) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => TripSchedulerSheet(
        initialDestination: tripStaged ? stagedDestination : null,
        initialDuration: tripStaged ? stagedDuration : null,
        destinationRowKey: _tripModalDestinationKey,
        fineTuneKey: _tripModalTimerKey,
        saveButtonKey: _tripModalSaveButtonKey,
        onSave: (selectedDestination, duration) async {
          setState(() {
            tripStaged = true;
            stagedDestination = selectedDestination;
            stagedDuration = duration;
          });
          return true;
        },
      ),
    ).whenComplete(() {
      if (mounted) _sheetOpen = false;
    });
  }

  static const Key _homeKey = ValueKey('home-dashboard');

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Scaffold(
          backgroundColor: AppColors.canvas,
          appBar: null,
          body: IndexedStack(
            index: selectedTab,
            children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                child: tripActive
                    ? ActiveTripTab(
                        key: const ValueKey('active-trip'),
                        destination: destination,
                        remaining: remaining,
                        totalDuration: totalDuration,
                        onSafe: _handleSafePressed,
                        onExtend: _extendTrip,
                        onSos: _triggerEmergencyFlow,
                        onCancel: _confirmAndCancelTrip,
                        isArrived: isArrived,
                        arrivalRemainingSeconds: arrivalCountdown,
                      )
                    : HomeDashboardTab(
                        key: _homeKey,
                        selectedTab: selectedTab,
                        setUpTripKey: _setUpTripKey,
                        sosKey: _sosKey,
                        activeTripStartButtonKey: _activeTripStartButtonKey,
                        emergencyLocked: _emergencyLock.isLocked,
                        emergencyLockState: _emergencyLock,
                        onEmergencyLockedTap: _openEmergencyDetailsScreen,
                        canSelfResolve: _emergencyLock.canStudentSelfResolve,
                        isSelfResolving: _isSelfResolvingEmergency,
                        onSelfResolve: _promptStudentSelfResolve,
                        onSetUpTrip: _openTripScheduler,
                        onStartTrip: () =>
                            _startTrip(stagedDestination, stagedDuration),
                        onSos: () => _triggerEmergencyFlow(immediate: false),
                        tripStaged: tripStaged,
                        stagedDestination: stagedDestination,
                        stagedDuration: stagedDuration,
                        onAdjustMinutes: (deltaMins) {
                          setState(() {
                            final currentMins = stagedDuration.inMinutes;
                            final newMins = (currentMins + deltaMins).clamp(
                              1,
                              1440,
                            );
                            stagedDuration = Duration(minutes: newMins);
                          });
                        },
                        onEditSetup: _openTripScheduler,
                        onCancelSetup: () {
                          setState(() {
                            tripStaged = false;
                            stagedDestination = '';
                            stagedDuration = Duration.zero;
                          });
                        },
                      ),
              ),
              TripsTab(
                key: const ValueKey('trips'),
                summaryKey: _tripsSummaryKey,
                filterChipsKey: _tripsFilterChipsKey,
                calendarIconKey: _tripsCalendarIconKey,
                exportKey: _tripsExportKey,
                onStartNewTrip: () {
                  setState(() {
                    selectedTab = 0;
                  });
                },
              ),
              ContactsTab(
                key: const ValueKey('contacts'),
                addContactKey: _addContactKey,
                importContactsKey: _importContactsKey,
                isSelected: selectedTab == 2,
              ),
              SettingsTab(
                key: const ValueKey('settings'),
                homeLocationKey: _homeLocationKey,
                expiryAlertKey: _expiryAlertKey,
                protectContactsKey: _protectContactsKey,
                sosWidgetKey: _sosWidgetKey,
                isWalkthroughActive: showWalkthrough,
                walkthroughStep: walkthroughStep,
                initialHomeLat: _homeLat,
                initialHomeLng: _homeLng,
                onHomeCoordinatesSaved: (lat, lng) {
                  setState(() {
                    _homeLat = lat;
                    _homeLng = lng;
                  });
                },
                onReplayWalkthrough: (stepIndex, endStepIndex, targetTab) {
                  setState(() {
                    selectedTab = targetTab;
                    walkthroughStep = stepIndex;
                    walkthroughEndStep = endStepIndex;
                    tripStaged = false;
                    stagedDestination = '';
                    stagedDuration = Duration.zero;
                  });
                  _showWalkthroughOverlay();
                },
              ),
            ],
          ),
          bottomNavigationBar: BottomNavigationBar(
            currentIndex: selectedTab,
            onTap: (index) {
              if (selectedTab == index) return;
              setState(() {
                selectedTab = index;
              });
            },
            backgroundColor: AppColors.card,
            selectedItemColor: AppColors.primary,
            unselectedItemColor: AppColors.body,
            type: BottomNavigationBarType.fixed,
            elevation: 16,
            iconSize: 22,
            selectedFontSize: 11,
            unselectedFontSize: 11,
            selectedLabelStyle: const TextStyle(fontWeight: FontWeight.w800),
            unselectedLabelStyle: const TextStyle(fontWeight: FontWeight.w600),
            items: [
              const BottomNavigationBarItem(
                icon: AppIcon.standard(
                  AppIcons.homeOutline,
                  color: AppColors.body,
                  semanticIcon: Icons.home_outlined,
                ),
                activeIcon: AppIcon.standard(
                  AppIcons.home,
                  color: AppColors.primary,
                  semanticIcon: Icons.home_rounded,
                ),
                label: 'Home',
              ),
              BottomNavigationBarItem(
                icon: KeyedSubtree(
                  key: _tripsTabKey,
                  child: const AppIcon.standard(
                    AppIcons.mapOutline,
                    color: AppColors.body,
                    semanticIcon: Icons.map_outlined,
                  ),
                ),
                activeIcon: KeyedSubtree(
                  key: _tripsTabKey,
                  child: const AppIcon.standard(
                    AppIcons.map,
                    color: AppColors.primary,
                    semanticIcon: Icons.map_rounded,
                  ),
                ),
                label: 'Trips',
              ),
              BottomNavigationBarItem(
                icon: KeyedSubtree(
                  key: _contactsTabKey,
                  child: const AppIcon.standard(
                    AppIcons.peopleOutline,
                    color: AppColors.body,
                    semanticIcon: Icons.people_outline_rounded,
                  ),
                ),
                activeIcon: KeyedSubtree(
                  key: _contactsTabKey,
                  child: const AppIcon.standard(
                    AppIcons.people,
                    color: AppColors.primary,
                    semanticIcon: Icons.people_rounded,
                  ),
                ),
                label: 'Contacts',
              ),
              BottomNavigationBarItem(
                icon: KeyedSubtree(
                  key: _settingsTabKey,
                  child: const AppIcon.standard(
                    AppIcons.settingsOutline,
                    color: AppColors.body,
                    semanticIcon: Icons.settings_outlined,
                  ),
                ),
                activeIcon: KeyedSubtree(
                  key: _settingsTabKey,
                  child: const AppIcon.standard(
                    AppIcons.settings,
                    color: AppColors.primary,
                    semanticIcon: Icons.settings_rounded,
                  ),
                ),
                label: 'Settings',
              ),
            ],
          ),
        ),
      ],
    );
  }
}
