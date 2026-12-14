import 'dart:async';
import 'dart:ui';
import 'package:firebase_core/firebase_core.dart' show Firebase;
import 'package:flutter/material.dart';
import 'package:flutter_background_service/flutter_background_service.dart';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:vibration/vibration.dart';

import '../firebase_options.dart';
import 'cor_parser_service.dart';
import 'firebase_app_check_config.dart';
import 'firebase_emulator_config.dart';
import 'firebase_service.dart';
import 'geofence_service.dart';
import 'local_storage_service.dart';
import 'location_service.dart';
import 'notification_service.dart';
import 'offline_sync_service.dart';
import 'student_emergency_lock_service.dart';
import 'sms_alert_service.dart';

Future<void> initializeBackgroundService() async {
  debugPrint(
    '[LisKo-BG-Diag] initializeBackgroundService() configuring FlutterBackgroundService',
  );
  final service = FlutterBackgroundService();

  const AndroidNotificationChannel channel = AndroidNotificationChannel(
    'lisko_trip_channel',
    'Lisko Trip Monitoring',
    description: 'Ongoing background monitoring for your active travel.',
    importance: Importance.low,
  );

  final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin =
      FlutterLocalNotificationsPlugin();

  await flutterLocalNotificationsPlugin
      .resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin
      >()
      ?.createNotificationChannel(channel);

  await service.configure(
    androidConfiguration: AndroidConfiguration(
      onStart: onStart,
      autoStart: false,
      autoStartOnBoot: false,
      isForegroundMode: true,
      notificationChannelId: 'lisko_trip_channel',
      initialNotificationTitle: 'LisKo Safety',
      initialNotificationContent: 'Monitoring your travel...',
      foregroundServiceNotificationId: 888,
      foregroundServiceTypes: [
        AndroidForegroundType.location,
        AndroidForegroundType.dataSync,
      ],
    ),
    iosConfiguration: IosConfiguration(
      autoStart: false,
      onForeground: onStart,
      onBackground: onIosBackground,
    ),
  );
}

@pragma('vm:entry-point')
Future<bool> onIosBackground(ServiceInstance service) async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  return true;
}

Timer? _bgPeriodicTimer;
Timer? _bgSafetyCheckTimer;
Timer? _bgDeadlineTimer;
Timer? _bgVibrationPhaseTimer;
bool _isBgEscalating = false;

/// Lifecycle state of the background-owned notification Need Help countdown.
enum BgSosCountdownState { idle, countingDown, dispatching }

/// Outcome returned by background manual SOS dispatch.
class BgEmergencyDispatchResult {
  const BgEmergencyDispatchResult({
    required this.success,
    required this.sentList,
    this.permissionDenied = false,
    this.error,
    this.recordingOutcome,
  });

  final bool success;
  final List<String> sentList;
  final bool permissionDenied;
  final String? error;
  final EmergencyEventRecordingOutcome? recordingOutcome;
}

/// Single-owner state machine managing the 5-second notification-triggered
/// Need Help countdown, explicit cancellation, commit-point enforcement, and
/// bounded-grace recovery inside the Background Service isolate.
class BackgroundSosCountdownController {
  BackgroundSosCountdownController({
    LocalStorageService? storage,
    DateTime Function()? nowProvider,
    String Function()? idGenerator,
    required void Function(String event, Map<String, dynamic> payload)
    emitEvent,
    required Future<void> Function() onBeforeCountdownStart,
    required Future<void> Function() onRestoreSafetyCheck,
    required Future<BgEmergencyDispatchResult> Function(
      Map<String, dynamic> snapshot,
      String countdownId,
    )
    executeManualSosDispatch,
    Future<void> Function()? onAfterDispatchComplete,
    Duration countdownDuration = const Duration(seconds: 5),
    Duration recoveryGraceWindow = const Duration(seconds: 15),
  }) : _storage = storage ?? const LocalStorageService(),
       _now = nowProvider ?? DateTime.now,
       _idGenerator = idGenerator ?? FirebaseService.generateEmergencyEventId,
       _emitEvent = emitEvent,
       _onBeforeCountdownStart = onBeforeCountdownStart,
       _onRestoreSafetyCheck = onRestoreSafetyCheck,
       _executeManualSosDispatch = executeManualSosDispatch,
       _onAfterDispatchComplete = onAfterDispatchComplete,
       _countdownDuration = countdownDuration,
       _recoveryGraceWindow = recoveryGraceWindow;

  final LocalStorageService _storage;
  final DateTime Function() _now;
  final String Function() _idGenerator;
  final void Function(String event, Map<String, dynamic> payload) _emitEvent;
  final Future<void> Function() _onBeforeCountdownStart;
  final Future<void> Function() _onRestoreSafetyCheck;
  final Future<BgEmergencyDispatchResult> Function(
    Map<String, dynamic> snapshot,
    String countdownId,
  )
  _executeManualSosDispatch;
  final Future<void> Function()? _onAfterDispatchComplete;
  final Duration _countdownDuration;
  final Duration _recoveryGraceWindow;

  Timer? _bgSosCountdownTimer;
  String? _activeSosCountdownId;
  int? _activeSosExpiresAtMs;
  Map<String, dynamic>? _activeTripSnapshot;
  bool _isRecoveringBgSos = false;
  bool _isDispatchingSos = false;
  bool _dispatchCommitted = false;
  String? _inFlightCancelId;

  BgSosCountdownState get state {
    if (_isDispatchingSos) return BgSosCountdownState.dispatching;
    if (_bgSosCountdownTimer != null && _activeSosCountdownId != null) {
      return BgSosCountdownState.countingDown;
    }
    return BgSosCountdownState.idle;
  }

  String? get activeCountdownId => _activeSosCountdownId;
  int? get activeExpiresAtMs => _activeSosExpiresAtMs;
  bool get isRecovering => _isRecoveringBgSos;
  bool get isDispatching => _isDispatchingSos;
  bool get isDispatchCommitted => _dispatchCommitted;
  bool get isBusy =>
      _isRecoveringBgSos ||
      _isDispatchingSos ||
      _bgSosCountdownTimer != null ||
      _activeSosCountdownId != null;

  /// Handles a genuine `kNotifActionSos` tap (`IDLE -> COUNTING_DOWN`).
  Future<bool> startCountdownFromAction(
    Map<String, dynamic>? activeTrip,
  ) async {
    if (isBusy || _isBgEscalating) {
      debugPrint(
        '[LisKo-BG-SOS] Ignoring duplicate kNotifActionSos while busy (state=$state, recovering=$_isRecoveringBgSos).',
      );
      return false;
    }

    final countdownId = _idGenerator();
    final nowMs = _now().millisecondsSinceEpoch;
    final expiresAtMs = nowMs + _countdownDuration.inMilliseconds;

    final dest = activeTrip?['destination'] as String? ?? 'Need Help';
    final tId = activeTrip?['tripId'] as String? ?? '';
    final totalSecs = activeTrip?['totalDurationSeconds'] as int? ?? 0;
    final startedMs = activeTrip?['startedAtMs'] as int?;
    final expMs = activeTrip?['expectedArrivalAtMs'] as int?;

    final snapshot = <String, dynamic>{
      'countdownId': countdownId,
      'expiresAtMs': expiresAtMs,
      'createdAtMs': nowMs,
      'tripId': tId,
      'destination': dest,
      'totalDurationSeconds': totalSecs,
      'startedAtMs': startedMs,
      'expectedArrivalAtMs': expMs,
    };

    _activeSosCountdownId = countdownId;
    _activeSosExpiresAtMs = expiresAtMs;
    _activeTripSnapshot = snapshot;

    final saved = await _storage.savePendingBgSos(
      countdownId: countdownId,
      expiresAtMs: expiresAtMs,
      createdAtMs: nowMs,
      tripId: tId,
      destination: dest,
      totalDurationSeconds: totalSecs,
      startedAtMs: startedMs,
      expectedArrivalAtMs: expMs,
    );

    if (!saved) {
      debugPrint(
        '[LisKo-BG-SOS] Failed to persist pending_bg_sos_json for $countdownId. Aborting countdown.',
      );
      _activeSosCountdownId = null;
      _activeSosExpiresAtMs = null;
      _activeTripSnapshot = null;
      _emitEvent('sosDispatched', {
        'countdownId': countdownId,
        'success': false,
        'sentList': <String>[],
        'permissionDenied': false,
        'cloudRecorded': false,
        'error': 'Unable to persist emergency countdown state.',
      });
      return false;
    }

    if (_inFlightCancelId == countdownId) {
      _inFlightCancelId = null;
      await _storage.clearPendingBgSos(expectedCountdownId: countdownId);
      _activeSosCountdownId = null;
      _activeSosExpiresAtMs = null;
      _activeTripSnapshot = null;
      _emitEvent('sosCancelled', {'countdownId': countdownId});
      return false;
    }

    await _onBeforeCountdownStart();

    _bgSosCountdownTimer?.cancel();
    _bgSosCountdownTimer = Timer(_countdownDuration, () {
      _onCountdownExpired(countdownId);
    });

    _emitEvent('sosCountdownStarted', {
      'countdownId': countdownId,
      'expiresAtMs': expiresAtMs,
      'seconds': _countdownDuration.inSeconds,
    });
    return true;
  }

  Future<void> handleCancelRequest(String? countdownId) async {
    if (countdownId == null || countdownId.isEmpty) return;

    if (_activeSosCountdownId == null || countdownId != _activeSosCountdownId) {
      debugPrint(
        '[LisKo-BG-SOS] Ignoring stale/mismatched cancelPendingSos($countdownId); active=$_activeSosCountdownId.',
      );
      return;
    }

    if (_dispatchCommitted) {
      debugPrint(
        '[LisKo-BG-SOS] Rejecting cancelPendingSos($countdownId): dispatch already committed.',
      );
      _emitEvent('sosCancelRejected', {'countdownId': countdownId});
      return;
    }

    if (_isDispatchingSos) {
      _inFlightCancelId = countdownId;
      return;
    }

    if (_bgSosCountdownTimer == null) {
      _inFlightCancelId = countdownId;
      return;
    }

    _bgSosCountdownTimer?.cancel();
    _bgSosCountdownTimer = null;

    await _storage.clearPendingBgSos(expectedCountdownId: countdownId);
    _activeSosCountdownId = null;
    _activeSosExpiresAtMs = null;
    _activeTripSnapshot = null;
    _inFlightCancelId = null;

    _emitEvent('sosCancelled', {'countdownId': countdownId});
    await _onRestoreSafetyCheck();
  }

  Future<void> abortForServiceStop() async {
    final activeId = _activeSosCountdownId;
    _bgSosCountdownTimer?.cancel();
    _bgSosCountdownTimer = null;
    if (activeId != null && !_dispatchCommitted) {
      await _storage.clearPendingBgSos(expectedCountdownId: activeId);
    }
    if (!_isDispatchingSos) {
      _activeSosCountdownId = null;
      _activeSosExpiresAtMs = null;
      _activeTripSnapshot = null;
      _inFlightCancelId = null;
    }
  }

  Future<bool> recoverPendingSosIfAny({
    Map<String, dynamic>? activeTripOverride,
  }) async {
    _isRecoveringBgSos = true;
    try {
      final pending = await _storage.readPendingBgSos();
      if (pending == null) return false;

      final countdownId = pending['countdownId'] as String? ?? '';
      final expiresAtMs = pending['expiresAtMs'] as int?;
      final pendingTripId = pending['tripId'] as String? ?? '';

      if (countdownId.isEmpty || expiresAtMs == null) {
        await _storage.clearPendingBgSos();
        return false;
      }

      final cancelledId = await _storage.readCancelledBgSosId();
      if (cancelledId == countdownId) {
        await _storage.clearPendingBgSos(expectedCountdownId: countdownId);
        _emitEvent('sosCancelled', {'countdownId': countdownId});
        return false;
      }

      final activeTrip = activeTripOverride ?? await _storage.readActiveTrip();
      final tripIsValid =
          activeTrip != null &&
          activeTrip['isActive'] == true &&
          (pendingTripId.isEmpty || activeTrip['tripId'] == pendingTripId);
      if (!tripIsValid) {
        await _storage.clearPendingBgSos(expectedCountdownId: countdownId);
        return false;
      }

      final nowMs = _now().millisecondsSinceEpoch;
      final graceDeadlineMs = expiresAtMs + _recoveryGraceWindow.inMilliseconds;

      if (nowMs < expiresAtMs) {
        final remainingMs = expiresAtMs - nowMs;
        _activeSosCountdownId = countdownId;
        _activeSosExpiresAtMs = expiresAtMs;
        _activeTripSnapshot = pending;

        await _onBeforeCountdownStart();

        _bgSosCountdownTimer?.cancel();
        _bgSosCountdownTimer = Timer(Duration(milliseconds: remainingMs), () {
          _onCountdownExpired(countdownId);
        });

        _emitEvent('sosCountdownStarted', {
          'countdownId': countdownId,
          'expiresAtMs': expiresAtMs,
          'seconds': (remainingMs / 1000).ceil(),
        });
        return true;
      }

      if (nowMs <= graceDeadlineMs) {
        _activeSosCountdownId = countdownId;
        _activeSosExpiresAtMs = expiresAtMs;
        _activeTripSnapshot = pending;
        await _onCountdownExpired(countdownId);
        return true;
      }

      debugPrint(
        '[LisKo-BG-SOS] Discarding stale pending_bg_sos_json ($countdownId) expired beyond grace window.',
      );
      await _storage.clearPendingBgSos(expectedCountdownId: countdownId);
      return false;
    } finally {
      _isRecoveringBgSos = false;
    }
  }

  Future<void> _onCountdownExpired(String countdownId) async {
    if (_activeSosCountdownId != countdownId || _isDispatchingSos) return;

    _bgSosCountdownTimer?.cancel();
    _bgSosCountdownTimer = null;
    _isDispatchingSos = true;
    _isBgEscalating = true;

    final snapshot = _activeTripSnapshot ?? <String, dynamic>{};
    bool shouldRunPostDispatchCleanup = false;

    try {
      final cancelledId = await _storage.readCancelledBgSosId();
      if (cancelledId == countdownId || _inFlightCancelId == countdownId) {
        await _storage.clearPendingBgSos(expectedCountdownId: countdownId);
        _emitEvent('sosCancelled', {'countdownId': countdownId});
        await _onRestoreSafetyCheck();
        return;
      }

      final deleted = await _storage.clearPendingBgSos(
        expectedCountdownId: countdownId,
      );
      if (!deleted) {
        debugPrint(
          '[LisKo-BG-SOS] Failed to delete pending_bg_sos_json for $countdownId before SMS. Aborting to prevent duplicate dispatch.',
        );
        _emitEvent('sosDispatched', {
          'countdownId': countdownId,
          'success': false,
          'sentList': <String>[],
          'permissionDenied': false,
          'cloudRecorded': false,
          'error': 'Unable to clear pending emergency state before dispatch.',
        });
        return;
      }

      final finalCancelledId = await _storage.readCancelledBgSosId();
      if (finalCancelledId == countdownId || _inFlightCancelId == countdownId) {
        _emitEvent('sosCancelled', {'countdownId': countdownId});
        await _onRestoreSafetyCheck();
        return;
      }

      _dispatchCommitted = true;

      BgEmergencyDispatchResult result;
      try {
        result = await _executeManualSosDispatch(snapshot, countdownId);
      } catch (e) {
        result = BgEmergencyDispatchResult(
          success: false,
          sentList: const [],
          permissionDenied: e.toString().contains('SMS_PERMISSION_DENIED'),
          error: e.toString(),
        );
      }

      _emitEvent('sosDispatched', {
        'countdownId': countdownId,
        'success': result.success,
        'sentList': result.sentList,
        'permissionDenied': result.permissionDenied,
        'cloudRecorded': result.recordingOutcome?.isRecorded == true,
        'error': result.error,
      });
      shouldRunPostDispatchCleanup = true;
    } finally {
      _dispatchCommitted = false;
      _isDispatchingSos = false;
      _isBgEscalating = false;
      _activeSosCountdownId = null;
      _activeSosExpiresAtMs = null;
      _activeTripSnapshot = null;
      _inFlightCancelId = null;
    }

    if (shouldRunPostDispatchCleanup && _onAfterDispatchComplete != null) {
      await _onAfterDispatchComplete();
    }
  }
}

BackgroundSosCountdownController? _bgSosController;

BackgroundSosCountdownController _ensureBgSosController(
  ServiceInstance service,
) {
  return _bgSosController ??= BackgroundSosCountdownController(
    emitEvent: (event, payload) => service.invoke(event, payload),
    onBeforeCountdownStart: () async {
      _bgSafetyCheckTimer?.cancel();
      _cancelBackgroundSafetyVibration('kNotifActionSos');
      await NotificationService().cancelArrivalAlarm();
    },
    onRestoreSafetyCheck: () async {
      await _restoreSafetyCheckIfStillRequired(service);
    },
    executeManualSosDispatch: (snapshot, countdownId) async {
      return _executeBackgroundEmergencyEscalation(
        service: service,
        destination: snapshot['destination'] as String? ?? 'Need Help',
        tripId: snapshot['tripId'] as String? ?? '',
        totalDurationSeconds: snapshot['totalDurationSeconds'] as int? ?? 0,
        startedAtMs: snapshot['startedAtMs'] as int?,
        expectedArrivalAtMs: snapshot['expectedArrivalAtMs'] as int?,
        isManualSos: true,
        alreadyClaimedEscalationLock: true,
        stopServiceOnComplete: false,
      );
    },
    onAfterDispatchComplete: () async {
      service.stopSelf();
    },
  );
}

Future<void> _restoreSafetyCheckIfStillRequired(ServiceInstance service) async {
  final activeTrip = await const LocalStorageService().readActiveTrip();
  if (activeTrip == null || activeTrip['isActive'] != true) return;

  final int? safetyMs = activeTrip['safetyCheckDeadlineMs'] as int?;
  if (safetyMs == null) return;

  final nowMs = DateTime.now().millisecondsSinceEpoch;
  final dest = activeTrip['destination'] as String? ?? 'Campus';
  final tId = activeTrip['tripId'] as String? ?? '';
  final totalSecs = activeTrip['totalDurationSeconds'] as int? ?? 45 * 60;
  final startedMs = activeTrip['startedAtMs'] as int?;
  final expMs = activeTrip['expectedArrivalAtMs'] as int?;

  if (nowMs >= safetyMs) {
    await _executeBackgroundEmergencyEscalation(
      service: service,
      destination: dest,
      tripId: tId,
      totalDurationSeconds: totalSecs,
      startedAtMs: startedMs,
      expectedArrivalAtMs: expMs,
      isManualSos: false,
    );
    return;
  }

  final remainingWindowSecs = ((safetyMs - nowMs) / 1000).ceil();
  await NotificationService().showTimeoutAlarm(dest);
  _scheduleNextVibrationPhase(safetyMs);
  _bgSafetyCheckTimer?.cancel();
  _bgSafetyCheckTimer = Timer(Duration(seconds: remainingWindowSecs), () async {
    await _executeBackgroundEmergencyEscalation(
      service: service,
      destination: dest,
      tripId: tId,
      totalDurationSeconds: totalSecs,
      startedAtMs: startedMs,
      expectedArrivalAtMs: expMs,
      isManualSos: false,
    );
  });
}

void _cancelBackgroundSafetyVibration(String reason) {
  _bgVibrationPhaseTimer?.cancel();
  _bgVibrationPhaseTimer = null;
  Vibration.cancel();
  debugPrint('[LisKo-BG-Diag] Safety vibration cancelled reason=$reason');
}

List<int> _buildPulsePattern(int activeDurationMs) {
  final List<int> pattern = [0];
  int remaining = activeDurationMs;
  while (remaining > 0) {
    final pulseOn = remaining >= 2000 ? 2000 : remaining;
    pattern.add(pulseOn);
    remaining -= pulseOn;
    if (remaining > 0) {
      final pulseOff = remaining >= 2000 ? 2000 : remaining;
      pattern.add(pulseOff);
      remaining -= pulseOff;
    }
  }
  return pattern;
}

void _scheduleNextVibrationPhase(int safetyDeadlineMs) {
  _bgVibrationPhaseTimer?.cancel();

  final nowMs = DateTime.now().millisecondsSinceEpoch;
  if (nowMs >= safetyDeadlineMs) {
    Vibration.cancel();
    return;
  }

  final remainingWindowMs = safetyDeadlineMs - nowMs;
  final elapsedMs = 90000 - remainingWindowMs;
  final currentElapsed = elapsedMs < 0 ? 0 : elapsedMs;

  int phaseRemainingMs = 0;
  bool isVibratingPhase = false;
  String phaseName = '';

  if (currentElapsed < 20000) {
    isVibratingPhase = true;
    phaseRemainingMs = 20000 - currentElapsed;
    phaseName = 'Phase 1 Active (0-20s)';
  } else if (currentElapsed < 30000) {
    isVibratingPhase = false;
    phaseRemainingMs = 30000 - currentElapsed;
    phaseName = 'Phase 1 Silent (20-30s)';
  } else if (currentElapsed < 50000) {
    isVibratingPhase = true;
    phaseRemainingMs = 50000 - currentElapsed;
    phaseName = 'Phase 2 Active (30-50s)';
  } else if (currentElapsed < 60000) {
    isVibratingPhase = false;
    phaseRemainingMs = 60000 - currentElapsed;
    phaseName = 'Phase 2 Silent (50-60s)';
  } else if (currentElapsed < 80000) {
    isVibratingPhase = true;
    phaseRemainingMs = 80000 - currentElapsed;
    phaseName = 'Phase 3 Active (60-80s)';
  } else {
    isVibratingPhase = false;
    phaseRemainingMs = safetyDeadlineMs - nowMs;
    phaseName = 'Phase 3 Silent (80-90s)';
  }

  if (isVibratingPhase && phaseRemainingMs > 0) {
    debugPrint('[LisKo-BG-Diag] Vibration phase: $phaseName');
    final pattern = _buildPulsePattern(phaseRemainingMs);
    Vibration.vibrate(pattern: pattern);
  } else {
    Vibration.cancel();
  }

  _bgVibrationPhaseTimer = Timer(Duration(milliseconds: phaseRemainingMs), () {
    _scheduleNextVibrationPhase(safetyDeadlineMs);
  });
}

@pragma('vm:entry-point')
void onStart(ServiceInstance service) async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  debugPrint('[LisKo-BG-Diag] BackgroundService onStart() entered');

  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
      debugPrint(
        '[LisKo-BG-Diag] Firebase initialized in BackgroundService isolate',
      );
    }
    await FirebaseEmulatorConfig.configureIfEnabled();
    if (!FirebaseEmulatorConfig.isEnabled) {
      try {
        await FirebaseAppCheckConfig.activateIfSupported().timeout(
          const Duration(seconds: 2),
        );
      } catch (error) {
        debugPrint(
          '[LisKo-BG-Diag] Firebase App Check initialization notice: $error',
        );
      }
    }
    final firebaseService = FirebaseService()
      ..configureAuthPolicy(allowSignIn: false);
    await firebaseService.ensureAnonymousAuth();
  } catch (e) {
    debugPrint(
      '[LisKo-BG-Diag] Firebase initialization notice in BackgroundService isolate: $e',
    );
  }

  try {
    await NotificationService().initializeForBackgroundService();
  } catch (e) {
    debugPrint(
      '[LisKo-BG-Diag] NotificationService background init notice: $e',
    );
  }

  final sosController = _ensureBgSosController(service);

  if (service is AndroidServiceInstance) {
    service.on('setAsForeground').listen((event) {
      service.setAsForegroundService();
    });
    service.on('setAsBackground').listen((event) {
      service.setAsBackgroundService();
    });
  }

  service.on('stopService').listen((event) async {
    debugPrint(
      '[LisKo-BG-Diag] BackgroundService received stopService event, stopping monitoring and calling stopSelf()',
    );
    await sosController.abortForServiceStop();
    _bgPeriodicTimer?.cancel();
    _bgSafetyCheckTimer?.cancel();
    _bgDeadlineTimer?.cancel();
    _cancelBackgroundSafetyVibration('stopService');
    GeofenceService().stopMonitoring();
    await NotificationService().cancelPersistentTripNotification();
    service.stopSelf();
  });

  service.on('startTripMonitoring').listen((event) async {
    debugPrint(
      '[LisKo-BG-Diag] BackgroundService received startTripMonitoring event: $event',
    );
    await _checkAndResumeActiveTripInBackground(service);
  });

  service.on('notificationAction').listen((event) async {
    debugPrint(
      '[LisKo-BG-Diag] BackgroundService received notificationAction event: $event',
    );
    final actionId = event?['actionId'] as String? ?? '';
    await _handleBackgroundNotificationAction(service, actionId);
  });

  service.on('cancelPendingSos').listen((event) async {
    final countdownId = event?['countdownId'] as String?;
    debugPrint(
      '[LisKo-BG-Diag] BackgroundService received cancelPendingSos event: countdownId=$countdownId',
    );
    await sosController.handleCancelRequest(countdownId);
  });

  service.on('updateNotification').listen((event) {
    if (event == null) return;
    final title = event['title'] as String?;
    final content = event['content'] as String?;
    final expMs = event['expectedArrivalAtMs'] as int?;
    if (title != null && content != null) {
      _showNotification888(
        title: title,
        content: content,
        expectedArrivalAtMs: expMs,
      );
    }
  });

  service.on('checkProactiveNow').listen((event) {
    debugPrint('[LisKo-BG] Immediate proactive check requested via event.');
    _checkProactiveSuggestions();
  });

  // 1. Proactive Suggestion Check (Every 5 mins)
  Timer.periodic(const Duration(minutes: 5), (timer) async {
    _checkProactiveSuggestions();
  });

  // 2. Offline SMS Retry Queue Processor (Every 2 mins)
  Timer.periodic(const Duration(minutes: 2), (timer) async {
    await SmsAlertService().processRetryQueue();
  });

  // Execute autonomous background restore check on entry (handles START_STICKY process death restarts)
  await _checkAndResumeActiveTripInBackground(service);

  // Execute initial proactive suggestion check
  _checkProactiveSuggestions();
}

void _showNotification888({
  required String title,
  required String content,
  int? expectedArrivalAtMs,
}) {
  final plugin = FlutterLocalNotificationsPlugin();
  plugin.show(
    id: 888,
    title: title,
    body: content,
    notificationDetails: NotificationDetails(
      android: AndroidNotificationDetails(
        'lisko_trip_channel',
        'Lisko Trip Monitoring',
        icon: 'ic_bg_service_small',
        ongoing: true,
        autoCancel: false,
        showWhen: expectedArrivalAtMs != null,
        when: expectedArrivalAtMs,
        usesChronometer: expectedArrivalAtMs != null,
        chronometerCountDown: expectedArrivalAtMs != null,
        importance: Importance.low,
        priority: Priority.low,
        visibility: NotificationVisibility.public,
        category: AndroidNotificationCategory.status,
      ),
    ),
  );
}

/// Force an immediate check for proactive suggestions.
/// Exported so UI can trigger it after schedule updates.
Future<void> triggerProactiveCheck() async {
  await _checkProactiveSuggestions();
}

Future<void> _checkProactiveSuggestions() async {
  try {
    const storage = LocalStorageService();

    // Check Silent Hours
    if (await storage.isSilentHoursEnabled()) {
      final now = DateTime.now();
      final startStr = await storage.readSilentHoursStart();
      final endStr = await storage.readSilentHoursEnd();

      final sParts = startStr.split(':');
      final eParts = endStr.split(':');

      final start = DateTime(now.year, now.month, now.day, int.parse(sParts[0]), int.parse(sParts[1]));
      var end = DateTime(now.year, now.month, now.day, int.parse(eParts[0]), int.parse(eParts[1]));

      if (end.isBefore(start)) {
        if (now.isAfter(start)) {
          end = end.add(const Duration(days: 1));
        } else {
          final startPrev = start.subtract(const Duration(days: 1));
          if (now.isAfter(startPrev) && now.isBefore(end)) {
            debugPrint('[LisKo-BG] Silent hours active (overnight). Suppressing suggestions.');
            return;
          }
        }
      }

      if (now.isAfter(start) && now.isBefore(end)) {
        debugPrint('[LisKo-BG] Silent hours active. Suppressing suggestions.');
        return;
      }
    }

    final schedule = await storage.readCorSchedule();
    if (schedule == null) return;

    final today = CorParserService.getTodayDay();
    final daySchedule = schedule.firstWhere(
      (s) => s.day == today,
      orElse: () => DailySchedule(day: today, isOffDay: true),
    );
    if (daySchedule.isOffDay ||
        daySchedule.startTime == null ||
        daySchedule.endTime == null) {
      return;
    }

    final now = DateTime.now();
    final partsStart = daySchedule.startTime!.split(':');
    final partsEnd = daySchedule.endTime!.split(':');

    final classStart = DateTime(
      now.year,
      now.month,
      now.day,
      int.parse(partsStart[0]),
      int.parse(partsStart[1]),
    );
    final classEnd = DateTime(
      now.year,
      now.month,
      now.day,
      int.parse(partsEnd[0]),
      int.parse(partsEnd[1]),
    );

    // 1. Morning Commute Suggestion (60 mins before class)
    final morningTrigger = classStart.subtract(const Duration(minutes: 60));
    if (now.isAfter(morningTrigger) && now.isBefore(classStart)) {
      final slotId = '${today}_morning';
      if (!(await storage.wasSuggestionTriggeredToday(slotId))) {
        await NotificationService().showCommuteSuggestion(
          title: 'Morning Commute',
          body: 'Your first class starts at ${daySchedule.startTime}. Start your trip now?',
          payload: 'commute:Campus',
        );
        await storage.markSuggestionTriggeredToday(slotId);
      }
    }

    // 2. Evening Commute Suggestion (15 mins after class)
    final eveningTrigger = classEnd.add(const Duration(minutes: 15));
    final eveningWindowEnd = eveningTrigger.add(const Duration(hours: 1));
    if (now.isAfter(eveningTrigger) && now.isBefore(eveningWindowEnd)) {
      final slotId = '${today}_evening';
      if (!(await storage.wasSuggestionTriggeredToday(slotId))) {
        await NotificationService().showCommuteSuggestion(
          title: 'Going Home?',
          body: 'Your classes have ended. Start your trip home?',
          payload: 'commute:Home',
        );
        await storage.markSuggestionTriggeredToday(slotId);
      }
    }

    // 3. Class Window Started / Reminder (within first 15 mins)
    final classWindowEnd = classStart.add(const Duration(minutes: 15));
    if (now.isAfter(classStart) && now.isBefore(classWindowEnd)) {
      final slotId = '${today}_reminder';
      if (!(await storage.wasSuggestionTriggeredToday(slotId))) {
        await NotificationService().showCommuteSuggestion(
          title: 'Class Started',
          body: 'Your ${daySchedule.day} class window (${daySchedule.startTime} - ${daySchedule.endTime}) is now active.',
          payload: 'class_reminder',
          actionLabel: 'Setup Trip',
          actionId: kNotifActionSetupTrip,
        );
        await storage.markSuggestionTriggeredToday(slotId);
      }
    }
  } catch (e) {
    debugPrint('[LisKo-BG] Error checking proactive suggestions: $e');
  }
}

Future<void> _handleBackgroundNotificationAction(
  ServiceInstance service,
  String actionId,
) async {
  if (actionId == kNotifActionSafe) {
    debugPrint(
      '[LisKo-BG-Diag] BackgroundService handling kNotifActionSafe ("I\'m Safe")',
    );
    await _ensureBgSosController(service).abortForServiceStop();
    _bgPeriodicTimer?.cancel();
    _bgSafetyCheckTimer?.cancel();
    _bgDeadlineTimer?.cancel();
    _cancelBackgroundSafetyVibration('kNotifActionSafe');
    GeofenceService().stopMonitoring();

    final activeTrip = await const LocalStorageService().readActiveTrip();
    final String dest = activeTrip?['destination'] as String? ?? '';
    final String tId = activeTrip?['tripId'] as String? ?? '';
    final int totalSecs = activeTrip?['totalDurationSeconds'] as int? ?? 0;
    final int? startedMs = activeTrip?['startedAtMs'] as int?;
    final int? expectedMs = activeTrip?['expectedArrivalAtMs'] as int?;
    final bool isArrived = activeTrip?['isArrived'] as bool? ?? false;
    final bool isTimeoutWarning =
        activeTrip?['isTimeoutWarning'] as bool? ?? false;
    final bool wasExt = activeTrip?['wasExtended'] as bool? ?? false;

    await const LocalStorageService().saveActiveTrip(isActive: false);
    await NotificationService().cancelPersistentTripNotification();
    await NotificationService().cancelArrivalAlarm();

    if (isArrived || isTimeoutWarning) {
      try {
        final storage = const LocalStorageService();
        final history = await storage.readTripHistory();
        history.add(
          TripRecord(
            id: tId.isNotEmpty
                ? tId
                : DateTime.now().millisecondsSinceEpoch.toString(),
            destination: dest,
            durationMinutes: totalSecs ~/ 60,
            status: 'Arrived Safely',
            timestamp: startedMs != null
                ? DateTime.fromMillisecondsSinceEpoch(startedMs)
                : DateTime.now(),
            wasExtended: wasExt,
          ),
        );
        await storage.saveTripHistory(history);

        if (tId.isNotEmpty && startedMs != null) {
          await FirebaseService().saveOrUpdateTrip(
            tripId: tId,
            destination: dest,
            estimatedTravelMinutes: totalSecs ~/ 60,
            startedAt: DateTime.fromMillisecondsSinceEpoch(startedMs),
            expectedArrivalAt: expectedMs != null
                ? DateTime.fromMillisecondsSinceEpoch(expectedMs)
                : null,
            completedAt: DateTime.now(),
            status: 'arrived',
            wasExtended: wasExt,
          );
        }

        if (dest.isNotEmpty) {
          try {
            final bgStudentUid = await FirebaseService().ensureAnonymousAuth();
            await SmsAlertService().dispatchPrimaryArrivalSms(
              destination: dest,
              studentUid: bgStudentUid,
            );
          } catch (e) {
            debugPrint(
              '[LisKo-BG-Diag] Primary safe arrival SMS notice (${e.runtimeType}).',
            );
          }
        }

        await const LocalStorageService().saveTripCompletedFeedback(true);
      } catch (e) {
        debugPrint(
          '[LisKo-BG-Diag] Error completing safe arrival in background: $e',
        );
      }
    }

    await const LocalStorageService().consumePendingActionIfMatches(actionId);
    service.stopSelf();
  } else if (actionId == kNotifActionExtend) {
    debugPrint(
      '[LisKo-BG-Diag] BackgroundService handling kNotifActionExtend ("+15 min")',
    );
    _bgSafetyCheckTimer?.cancel();
    _cancelBackgroundSafetyVibration('kNotifActionExtend');
    await NotificationService().cancelArrivalAlarm();
    await _checkAndResumeActiveTripInBackground(service);
  } else if (actionId == kNotifActionSos) {
    debugPrint(
      '[LisKo-BG-Diag] BackgroundService handling kNotifActionSos ("Need Help") via 5s countdown',
    );
    final activeTrip = await const LocalStorageService().readActiveTrip();
    await _ensureBgSosController(service).startCountdownFromAction(activeTrip);
  }
}

Future<void> _checkAndResumeActiveTripInBackground(
  ServiceInstance service,
) async {
  debugPrint(
    '[LisKo-BG-Diag] BackgroundService _checkAndResumeActiveTripInBackground() executing',
  );

  final sosController = _ensureBgSosController(service);

  final recoveredSos = await sosController.recoverPendingSosIfAny();
  if (recoveredSos) {
    return;
  }

  final pendingAction = await const LocalStorageService()
      .readAndClearPendingAction();
  if (pendingAction != null && pendingAction.isNotEmpty) {
    debugPrint(
      '[LisKo-BG-Diag] BackgroundService: Found pending notification action "$pendingAction"',
    );
    await _handleBackgroundNotificationAction(service, pendingAction);
    if (pendingAction == kNotifActionSafe || pendingAction == kNotifActionSos) {
      return;
    }
  }

  final activeTrip = await const LocalStorageService().readActiveTrip();

  if (activeTrip == null || activeTrip['isActive'] != true) {
    _bgPeriodicTimer?.cancel();
    _bgSafetyCheckTimer?.cancel();
    GeofenceService().stopMonitoring();
    await NotificationService().cancelPersistentTripNotification();
    return;
  }

  final String destination = activeTrip['destination'] as String? ?? 'Campus';
  final int? expMs = activeTrip['expectedArrivalAtMs'] as int?;
  final int? safetyMs = activeTrip['safetyCheckDeadlineMs'] as int?;
  final bool isArrived = activeTrip['isArrived'] as bool? ?? false;
  final bool isTimeout = activeTrip['isTimeoutWarning'] as bool? ?? false;
  final bool suppressArrivalUntilExit =
      activeTrip['suppressArrivalUntilExit'] as bool? ?? false;
  final String tripId = activeTrip['tripId'] as String? ?? '';
  final int totalSecs = activeTrip['totalDurationSeconds'] as int? ?? 45 * 60;
  final int? startedMs = activeTrip['startedAtMs'] as int?;

  final now = DateTime.now();
  final nowMs = now.millisecondsSinceEpoch;

  if (safetyMs != null && nowMs >= safetyMs && !_isBgEscalating) {
    await _executeBackgroundEmergencyEscalation(
      service: service,
      destination: destination,
      tripId: tripId,
      totalDurationSeconds: totalSecs,
      startedAtMs: startedMs,
      expectedArrivalAtMs: expMs,
      isManualSos: false,
    );
    return;
  }

  if (safetyMs != null && nowMs < safetyMs) {
    final remainingWindowSecs = ((safetyMs - nowMs) / 1000).ceil();
    await NotificationService().showTimeoutAlarm(destination);

    _scheduleNextVibrationPhase(safetyMs);

    _bgSafetyCheckTimer?.cancel();
    _bgSafetyCheckTimer = Timer(
      Duration(seconds: remainingWindowSecs),
      () async {
        await _executeBackgroundEmergencyEscalation(
          service: service,
          destination: destination,
          tripId: tripId,
          totalDurationSeconds: totalSecs,
          startedAtMs: startedMs,
          expectedArrivalAtMs: expMs,
          isManualSos: false,
        );
      },
    );
    return;
  }

  if (expMs != null && nowMs >= expMs && !isArrived && !isTimeout) {
    await _handleBackgroundTimeoutDetected(
      service: service,
      destination: destination,
      tripId: tripId,
      totalDurationSeconds: totalSecs,
      startedAtMs: startedMs,
      expectedArrivalAtMs: expMs,
    );
    return;
  }

  if (expMs != null && nowMs < expMs && !isArrived && !isTimeout) {
    _showNotification888(
      title: 'Lisko: Active Travel Timer',
      content: 'Heading to $destination',
      expectedArrivalAtMs: expMs,
    );

    await GeofenceService().startMonitoring(
      destination: destination,
      suppressArrivalUntilExit: suppressArrivalUntilExit,
      onArrival: (target, distance) async {
        await _handleBackgroundArrivalDetected(
          service: service,
          destination: target.name,
          tripId: tripId,
          totalDurationSeconds: totalSecs,
          startedAtMs: startedMs,
          expectedArrivalAtMs: expMs,
        );
      },
    );

    final remainingMs = expMs - nowMs;
    if (remainingMs > 0) {
      _bgDeadlineTimer?.cancel();
      _bgDeadlineTimer = Timer(Duration(milliseconds: remainingMs), () async {
        await _handleBackgroundTimeoutDetected(
          service: service,
          destination: destination,
          tripId: tripId,
          totalDurationSeconds: totalSecs,
          startedAtMs: startedMs,
          expectedArrivalAtMs: expMs,
        );
      });
    }

    _bgPeriodicTimer?.cancel();
    _bgPeriodicTimer = Timer.periodic(const Duration(seconds: 30), (_) async {
      final currentNow = DateTime.now();
      final currentMs = currentNow.millisecondsSinceEpoch;

      if (currentMs >= expMs) {
        _bgPeriodicTimer?.cancel();
        await _handleBackgroundTimeoutDetected(
          service: service,
          destination: destination,
          tripId: tripId,
          totalDurationSeconds: totalSecs,
          startedAtMs: startedMs,
          expectedArrivalAtMs: expMs,
        );
      }
    });
  }
}

Future<void> _handleBackgroundArrivalDetected({
  required ServiceInstance service,
  required String destination,
  required String tripId,
  required int totalDurationSeconds,
  int? startedAtMs,
  int? expectedArrivalAtMs,
}) async {
  final current = await const LocalStorageService().readActiveTrip();
  if (current == null || current['isArrived'] == true) return;

  _bgDeadlineTimer?.cancel();

  final nowMs = DateTime.now().millisecondsSinceEpoch;
  final safetyDeadlineMs = nowMs + 90000;

  await const LocalStorageService().saveActiveTrip(
    isActive: true,
    destination: destination,
    totalDurationSeconds: totalDurationSeconds,
    expectedArrivalAtMs: expectedArrivalAtMs,
    isArrived: true,
    isTimeoutWarning: false,
    safetyCheckDeadlineMs: safetyDeadlineMs,
    tripId: tripId,
    startedAtMs: startedAtMs,
  );

  service.invoke('arrivalDetected', {'destination': destination});

  final bool isUserEmergency = await const LocalStorageService()
      .readEmergencyActive();
  if (isUserEmergency) {
    return;
  }

  await NotificationService().showArrivalAlarm(destination);
  _scheduleNextVibrationPhase(safetyDeadlineMs);

  _bgSafetyCheckTimer?.cancel();
  _bgSafetyCheckTimer = Timer(const Duration(seconds: 90), () async {
    await _executeBackgroundEmergencyEscalation(
      service: service,
      destination: destination,
      tripId: tripId,
      totalDurationSeconds: totalDurationSeconds,
      startedAtMs: startedAtMs,
      expectedArrivalAtMs: expectedArrivalAtMs,
      isManualSos: false,
    );
  });
}

Future<void> _handleBackgroundTimeoutDetected({
  required ServiceInstance service,
  required String destination,
  required String tripId,
  required int totalDurationSeconds,
  int? startedAtMs,
  int? expectedArrivalAtMs,
}) async {
  final current = await const LocalStorageService().readActiveTrip();
  if (current == null || current['isActive'] != true) {
    return;
  }
  if (current['isArrived'] == true || current['isTimeoutWarning'] == true) {
    return;
  }
  if (expectedArrivalAtMs != null && current['expectedArrivalAtMs'] != null) {
    final storedExp = current['expectedArrivalAtMs'] as int;
    if (storedExp != expectedArrivalAtMs) {
      return;
    }
  }

  _bgDeadlineTimer?.cancel();
  _bgPeriodicTimer?.cancel();

  final nowMs = DateTime.now().millisecondsSinceEpoch;
  final safetyDeadlineMs = nowMs + 90000;

  await const LocalStorageService().saveActiveTrip(
    isActive: true,
    destination: destination,
    totalDurationSeconds: totalDurationSeconds,
    expectedArrivalAtMs: expectedArrivalAtMs,
    isArrived: false,
    isTimeoutWarning: true,
    safetyCheckDeadlineMs: safetyDeadlineMs,
    tripId: tripId,
    startedAtMs: startedAtMs,
  );

  await NotificationService().showTimeoutAlarm(destination);
  service.invoke('timeoutDetected', {'destination': destination});

  _scheduleNextVibrationPhase(safetyDeadlineMs);

  _bgSafetyCheckTimer?.cancel();
  _bgSafetyCheckTimer = Timer(const Duration(seconds: 90), () async {
    await _executeBackgroundEmergencyEscalation(
      service: service,
      destination: destination,
      tripId: tripId,
      totalDurationSeconds: totalDurationSeconds,
      startedAtMs: startedAtMs,
      expectedArrivalAtMs: expectedArrivalAtMs,
      isManualSos: false,
    );
  });
}

Future<BgEmergencyDispatchResult> _executeBackgroundEmergencyEscalation({
  required ServiceInstance service,
  required String destination,
  required String tripId,
  required int totalDurationSeconds,
  int? startedAtMs,
  int? expectedArrivalAtMs,
  required bool isManualSos,
  bool alreadyClaimedEscalationLock = false,
  bool stopServiceOnComplete = true,
}) async {
  if (!alreadyClaimedEscalationLock) {
    if (_isBgEscalating) {
      return const BgEmergencyDispatchResult(
        success: false,
        sentList: [],
        error: 'Escalation already in progress.',
      );
    }
    _isBgEscalating = true;
  }
  _cancelBackgroundSafetyVibration('escalation');

  List<String> sentList = [];
  bool permissionDenied = false;
  String? dispatchError;

  try {
    final pendingAction = await const LocalStorageService().peekPendingAction();

    if (!isManualSos && pendingAction == kNotifActionSafe) {
      return const BgEmergencyDispatchResult(
        success: false,
        sentList: [],
        error: 'Aborted: pending safe action.',
      );
    }
    if (!isManualSos && pendingAction == kNotifActionExtend) {
      return const BgEmergencyDispatchResult(
        success: false,
        sentList: [],
        error: 'Aborted: pending extend action.',
      );
    }

    final bool effectiveIsManualSos =
        isManualSos || (pendingAction == kNotifActionSos);
    if (pendingAction == kNotifActionSos) {
      await const LocalStorageService().consumePendingActionIfMatches(
        kNotifActionSos,
      );
    }

    final freshTrip = await const LocalStorageService().readActiveTrip();
    if (freshTrip == null || freshTrip['isActive'] != true) {
      return const BgEmergencyDispatchResult(
        success: false,
        sentList: [],
        error: 'Trip is no longer active.',
      );
    }
    if (!effectiveIsManualSos &&
        freshTrip['isArrived'] != true &&
        freshTrip['isTimeoutWarning'] != true) {
      return const BgEmergencyDispatchResult(
        success: false,
        sentList: [],
        error: 'Safety check is no longer active.',
      );
    }

    if (!effectiveIsManualSos) {
      final claimed = await const LocalStorageService()
          .claimAutomaticEscalation();
      if (!claimed) {
        return const BgEmergencyDispatchResult(
          success: false,
          sentList: [],
          error: 'Escalation already claimed.',
        );
      }
    }

    final locResult = await LocationService().acquireEmergencyLocation(
      tripId: tripId,
      allowPositionStream: false,
    );

    final double? lat = locResult.latitude;
    final double? lng = locResult.longitude;
    final double? acc = locResult.accuracy;
    final String? locationError = locResult.locationError;
    final bool isLastKnown = locResult.isFallbackLocation;
    final DateTime? locationCapturedAt = locResult.capturedAt;

    final bool freshIsArrived = (freshTrip['isArrived'] as bool?) ?? false;
    final bool wasExt = (freshTrip['wasExtended'] as bool?) ?? false;

    final firebaseService = FirebaseService();
    final emergencyEventId = FirebaseService.generateEmergencyEventId();
    final triggeredAtMs = DateTime.now().millisecondsSinceEpoch;
    EmergencyEventRequest? emergencyEventRequest;
    EmergencyEventRecordingOutcome? requestPreparationFailure;
    try {
      emergencyEventRequest = await firebaseService.buildEmergencyEventRequest(
        eventId: emergencyEventId,
        deviceId: 'local_device',
        tripId: tripId,
        latitude: lat,
        longitude: lng,
        emergencyType: effectiveIsManualSos ? 'SOS' : 'TIMEOUT_ESCALATION',
        triggeredAtMs: triggeredAtMs,
      );
    } catch (error, stackTrace) {
      debugPrint(
        '[LisKo-BG-Diag] Emergency request preparation failed: $error\n$stackTrace',
      );
      requestPreparationFailure = EmergencyEventRecordingOutcome.failed(
        error,
        stackTrace,
      );
    }

    permissionDenied = (locationError == 'Permission Denied');

    try {
      sentList = await dispatchBackgroundEmergencySms(
        firebaseService: firebaseService,
        smsAlertService: SmsAlertService(),
        isManualSos: effectiveIsManualSos,
        destination: destination,
        latitude: lat,
        longitude: lng,
        accuracy: acc,
        locationError: locationError,
        isArrived: freshIsArrived,
        isLastKnown: isLastKnown,
        locationCapturedAt: locationCapturedAt,
      );
      await NotificationService().showEmergencySentNotification(
        sentList,
        permissionDenied: permissionDenied,
        isManualSos: effectiveIsManualSos,
      );
    } catch (e) {
      dispatchError = e.toString();
      if (dispatchError.contains('SMS_PERMISSION_DENIED')) {
        permissionDenied = true;
      }
      try {
        await NotificationService().showEmergencySentNotification(
          const [],
          permissionDenied: permissionDenied,
          isManualSos: effectiveIsManualSos,
        );
      } catch (_) {}
    }

    final storage = const LocalStorageService();
    final recordingOutcome = await finalizeBackgroundEmergencyPostSms(
      storage: storage,
      firebaseService: firebaseService,
      emergencyEventId: emergencyEventId,
      emergencyEventRequest: emergencyEventRequest,
      requestPreparationFailure: requestPreparationFailure,
      tripId: tripId,
      destination: destination,
      totalDurationSeconds: totalDurationSeconds,
      startedAtMs: startedAtMs,
      expectedArrivalAtMs: expectedArrivalAtMs,
      effectiveIsManualSos: effectiveIsManualSos,
      freshIsArrived: freshIsArrived,
      wasExtended: wasExt,
      onLocalCleanup: () async {
        _bgPeriodicTimer?.cancel();
        _bgSafetyCheckTimer?.cancel();
        GeofenceService().stopMonitoring();
        await NotificationService().cancelPersistentTripNotification();
        await NotificationService().cancelArrivalAlarm();
      },
    );

    return BgEmergencyDispatchResult(
      success: sentList.isNotEmpty,
      sentList: sentList,
      permissionDenied: permissionDenied,
      recordingOutcome: recordingOutcome,
      error: sentList.isEmpty
          ? (dispatchError ?? 'No trusted contacts received emergency SMS.')
          : null,
    );
  } catch (e) {
    debugPrint('[LisKo-BG-Diag] Background emergency escalation error: $e');
    return BgEmergencyDispatchResult(
      success: false,
      sentList: sentList,
      permissionDenied: permissionDenied,
      error: e.toString(),
    );
  } finally {
    if (!alreadyClaimedEscalationLock) {
      _isBgEscalating = false;
    }
    if (stopServiceOnComplete) {
      service.stopSelf();
    }
  }
}

@visibleForTesting
Future<List<String>> dispatchBackgroundEmergencySms({
  required FirebaseService firebaseService,
  required SmsAlertService smsAlertService,
  required bool isManualSos,
  required String destination,
  double? latitude,
  double? longitude,
  double? accuracy,
  String? locationError,
  bool isArrived = true,
  bool isLastKnown = false,
  DateTime? locationCapturedAt,
}) async {
  String? bgStudentUid;
  try {
    bgStudentUid = await firebaseService.ensureAnonymousAuth();
  } catch (e) {
    debugPrint(
      '[LisKo-BG-Diag] Failed to resolve studentUid for background SMS (${e.runtimeType}).',
    );
    bgStudentUid = null;
  }

  final normalizedUid = bgStudentUid?.trim();
  if (normalizedUid == null || normalizedUid.isEmpty) {
    debugPrint(
      '[LisKo-BG-Diag] No verified studentUid available for background SMS; dispatching to 0 recipients.',
    );
    return <String>[];
  }

  if (isManualSos) {
    return smsAlertService.sendManualSos(
      studentUid: normalizedUid,
      latitude: latitude,
      longitude: longitude,
      accuracy: accuracy,
      locationError: locationError,
      isLastKnown: isLastKnown,
      locationCapturedAt: locationCapturedAt,
    );
  }
  return smsAlertService.dispatchEmergencyAlert(
    destination: destination,
    studentUid: normalizedUid,
    latitude: latitude,
    longitude: longitude,
    accuracy: accuracy,
    locationError: locationError,
    isArrived: isArrived,
    isLastKnown: isLastKnown,
    locationCapturedAt: locationCapturedAt,
  );
}

@visibleForTesting
Future<EmergencyEventRecordingOutcome> finalizeBackgroundEmergencyPostSms({
  required LocalStorageService storage,
  required FirebaseService firebaseService,
  required String emergencyEventId,
  required EmergencyEventRequest? emergencyEventRequest,
  required EmergencyEventRecordingOutcome? requestPreparationFailure,
  required String tripId,
  required String destination,
  required int totalDurationSeconds,
  required int? startedAtMs,
  required int? expectedArrivalAtMs,
  required bool effectiveIsManualSos,
  required bool freshIsArrived,
  required bool wasExtended,
  required Future<void> Function() onLocalCleanup,
  Duration firestoreWriteTimeout = const Duration(seconds: 2),
  Duration emergencyCallTimeout = const Duration(seconds: 10),
  StudentEmergencyLockService? emergencyLockService,
}) async {
  // Local lock service uses only SharedPreferences (the supported
  // cross-isolate persistence mechanism), so it is safe to instantiate and
  // use inside the background isolate. No Firestore access happens here.
  final bgStudentUid = await firebaseService.ensureAnonymousAuth();
  final lockService = emergencyLockService ?? StudentEmergencyLockService();
  final String recordId = tripId.isNotEmpty ? tripId : emergencyEventId;

  // Persist the emergency trip lock BEFORE the Firestore recording attempt
  // so the lock survives a failed or timed-out recording. Reuses the exact
  // emergencyEventId of the request (never a second id) and appends to any
  // existing unresolved lock ids without disturbing them.
  if (emergencyEventRequest != null) {
    await lockService.addLocalLockCaseId(emergencyEventId, studentUid: bgStudentUid);
    await OfflineSyncService().enqueueEmergencyEvent(emergencyEventRequest, studentUid: bgStudentUid);
  }

  try {
    final history = await storage.readTripHistory();
    final String historyStatus = effectiveIsManualSos
        ? 'Need Help'
        : (freshIsArrived ? 'Arrival Unconfirmed' : 'Timer Expired');

    final newTrip = TripRecord(
      id: recordId,
      destination: destination,
      durationMinutes: totalDurationSeconds ~/ 60,
      status: historyStatus,
      timestamp: DateTime.now(),
      wasExtended: wasExtended,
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
  } catch (e) {
    debugPrint('[LisKo-BG-Diag] Local history save error: $e');
  }

  try {
    await storage.saveActiveTrip(isActive: false);
  } catch (e) {
    debugPrint('[LisKo-BG-Diag] Local active trip deactivation error: $e');
  }

  if (emergencyEventRequest != null) {
    try {
      final current = await storage.readEmergencyTripLockCaseIds(studentUid: bgStudentUid) ??
          const <String>[];
      if (!current.contains(emergencyEventId)) {
        await storage.saveEmergencyTripLock(
          locked: true,
          caseIds: [...current, emergencyEventId],
          studentUid: bgStudentUid,
        );
      }
    } catch (e) {
      debugPrint('[LisKo-BG-Diag] Emergency trip lock save error: $e');
    }
  }

  try {
    await onLocalCleanup();
  } catch (e) {
    debugPrint('[LisKo-BG-Diag] Cleanup error: $e');
  }

  if (tripId.isNotEmpty && startedAtMs != null) {
    try {
      await firebaseService.saveOrUpdateTrip(
        tripId: tripId,
        destination: destination,
        estimatedTravelMinutes: totalDurationSeconds ~/ 60,
        startedAt: DateTime.fromMillisecondsSinceEpoch(startedAtMs),
        expectedArrivalAt: expectedArrivalAtMs != null
            ? DateTime.fromMillisecondsSinceEpoch(expectedArrivalAtMs)
            : null,
        completedAt: DateTime.now(),
        status: effectiveIsManualSos ? 'help_requested' : 'expired',
        wasExtended: wasExtended,
        authTimeout: firestoreWriteTimeout,
        writeTimeout: firestoreWriteTimeout,
      );
    } catch (e) {
      debugPrint('[LisKo-BG-Diag] Trip synchronization error: $e');
    }
  }

  if (emergencyEventRequest != null) {
    final outcome = await firebaseService.recordEmergencyEvent(
      emergencyEventRequest,
      authTimeout: firestoreWriteTimeout,
      callTimeout: emergencyCallTimeout,
    );
    if (outcome.isRecorded) {
      final lockCaseId = outcome.receipt?.caseId ?? emergencyEventId;
      await storage.saveActiveEmergencyCaseId(lockCaseId, studentUid: bgStudentUid);
      await lockService.addLocalLockCaseId(lockCaseId, studentUid: bgStudentUid);
      await OfflineSyncService().removeEmergencyQueueItem(emergencyEventId);
    }
    return outcome;
  }
  return requestPreparationFailure ??
      EmergencyEventRecordingOutcome.failed(
        StateError('Emergency callable request was not prepared.'),
        StackTrace.current,
      );
}
