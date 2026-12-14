// ==============================================================================
// Lisko Mobile Safety Application - Shared Emergency Dispatch Service
// File: lib/services/emergency_dispatch_service.dart
//
// Role & Architectural Context:
// Centralized, shared execution service for Manual SOS emergency escalation.
// Encapsulates location acquisition, offline SMS alert dispatch, local history
// persistence, and a single Cloud Firestore emergency recording (using
// installationId). Reused by both in-app Manual SOS (`HomeScreenState`) and
// the dedicated Home Screen SOS Widget (`SosEmergencyActivity`).
//
// Recording Contract (single-attempt):
// - Generates a valid `evt_<epochMs>_<16hex>` emergency event ID via
//   [FirebaseService.generateEmergencyEventId].
// - Builds the immutable [EmergencyEventRequest] BEFORE SMS dispatch, using the
//   acquired [EmergencyLocationResult] coordinates. Unavailable coordinates
//   stay `null` (never substituted with 0.0, 0.0).
// - Performs exactly ONE Firestore recording attempt per invocation via
//   [FirebaseService.recordEmergencyEvent].
// - SMS dispatch and Firestore recording are independent: a preparation or
//   recording failure never blocks SMS, notifications, or local history.
// ==============================================================================
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'firebase_service.dart';
import 'local_storage_service.dart';
import 'location_service.dart';
import 'notification_service.dart';
import 'offline_sync_service.dart';
import 'sms_alert_service.dart';
import 'student_emergency_lock_service.dart';

/// Terminal status of the single Firestore recording attempt for a Manual SOS
/// dispatch. Never nullable so callers cannot miss a failed recording.
enum ManualSosRecordingStatus {
  /// The emergency event was recorded (or idempotently already recorded) and a
  /// validated receipt was returned.
  recorded,

  /// [EmergencyEventRequest] construction failed before SMS dispatch. The
  /// Firestore recording was never attempted.
  preparationFailed,

  /// [FirebaseService.recordEmergencyEvent] was attempted but threw or
  /// returned a non-recorded outcome.
  recordingFailed,
}

/// Identifies which Student UI entry point initiated a manual emergency.
///
/// Preserved as in-memory/diagnostic metadata without adding unauthorized keys
/// to Firestore `emergency_events` or `emergency_cases` documents.
enum EmergencyTriggerSource {
  distressSignal,
  needHelp,
  sosWidget,
}

/// Outcome payload of [EmergencyDispatchService.executeManualSosDispatch].
class ManualSosDispatchResult {
  const ManualSosDispatchResult._({
    required this.sentList,
    required this.permissionDenied,
    required this.eventId,
    required this.recordingStatus,
    required this.triggerSource,
    this.latitude,
    this.longitude,
    this.accuracy,
    this.locationError,
    this.locationCapturedAt,
    this.isLastKnown = false,
    this.recordingError,
    this.recordingStacktrace,
    this.receipt,
  });

  /// Which Student emergency entry point triggered this dispatch.
  final EmergencyTriggerSource triggerSource;

  /// Trusted contacts that received the Manual SOS SMS.
  final List<String> sentList;

  /// True when location permission (or SMS permission) was denied.
  final bool permissionDenied;

  /// The generated `evt_` emergency event ID for this dispatch.
  final String eventId;

  /// Single-attempt Firestore recording status. Never null.
  final ManualSosRecordingStatus recordingStatus;

  /// Location acquired for this dispatch. Null when unavailable. Used for both
  /// SMS and Firestore. Never a 0.0, 0.0 substitute.
  final double? latitude;
  final double? longitude;
  final double? accuracy;

  /// Structured location failure label, e.g. 'Permission Denied',
  /// 'GPS Disabled', 'Location Timeout', 'Location Unavailable'.
  final String? locationError;

  /// Capture timestamp of the acquired (possibly fallback) location.
  final DateTime? locationCapturedAt;

  /// True when coordinates came from a bounded last-known/trip-cache fallback.
  final bool isLastKnown;

  /// Error of the failed request preparation or recording attempt, when any.
  final Object? recordingError;

  /// Stack trace accompanying [recordingError], when available.
  final StackTrace? recordingStacktrace;

  /// Validated receipt, present only when status is
  /// [ManualSosRecordingStatus.recorded].
  final EmergencyEventReceipt? receipt;

  bool get isRecorded =>
      recordingStatus == ManualSosRecordingStatus.recorded;
}

/// Shared service executing the authoritative Manual SOS emergency escalation protocol.
class EmergencyDispatchService {
  EmergencyDispatchService({
    FirebaseService? firebaseService,
    LocationService? locationService,
    String Function({DateTime? now})? eventIdGenerator,
    SmsAlertService? smsAlertService,
    LocalStorageService? storage,
    StudentEmergencyLockService? emergencyLockService,
  })  : _firebaseService = firebaseService ?? FirebaseService(),
        _locationService = locationService ?? LocationService(),
        _eventIdGenerator = eventIdGenerator ?? FirebaseService.generateEmergencyEventId,
        _smsAlertService = smsAlertService ?? SmsAlertService(),
        _storage = storage ?? const LocalStorageService(),
        _emergencyLockService = emergencyLockService ?? StudentEmergencyLockService();

  final FirebaseService _firebaseService;
  final LocationService _locationService;
  final String Function({DateTime? now}) _eventIdGenerator;
  final SmsAlertService _smsAlertService;
  final LocalStorageService _storage;
  final StudentEmergencyLockService _emergencyLockService;

  /// Executes the exact Manual SOS emergency escalation flow:
  /// 1. Generates a valid `evt_` emergency event ID.
  /// 2. Acquires emergency GPS location via [LocationService] (single source
  ///    for both SMS and Firestore).
  /// 3. Builds the immutable [EmergencyEventRequest] before SMS dispatch.
  /// 4. Dispatches offline SMS to trusted contacts via [SmsAlertService].
  /// 5. Displays emergency notification via [NotificationService].
  /// 6. Saves trip history record locally via [LocalStorageService].
  /// 7. Performs exactly one Firestore recording via
  ///    [FirebaseService.recordEmergencyEvent] and returns its outcome.
  Future<ManualSosDispatchResult> executeManualSosDispatch({
    Position? cachedPosition,
    String? tripId,
    String? destination,
    Duration? totalDuration,
    DateTime? startedAt,
    DateTime? expectedArrivalAt,
    EmergencyTriggerSource? triggerSource,
    Duration authTimeout = const Duration(seconds: 5),
  }) async {
    final activeTripId = (tripId != null && tripId.isNotEmpty) ? tripId : '';
    final effectiveSource =
        triggerSource ??
        (activeTripId.isNotEmpty
            ? EmergencyTriggerSource.needHelp
            : EmergencyTriggerSource.distressSignal);
    final eventId = _eventIdGenerator();
    final triggeredAtMs = DateTime.now().millisecondsSinceEpoch;

    // Single location source for SMS and Firestore.
    final locResult = await _locationService.acquireEmergencyLocation(
      cachedTripPosition: cachedPosition,
      tripId: activeTripId.isNotEmpty ? activeTripId : null,
      cachedTripPositionTripId: activeTripId.isNotEmpty ? activeTripId : null,
    );
    final double? lat = locResult.latitude;
    final double? lng = locResult.longitude;
    final double? acc = locResult.accuracy;
    final String? locError = locResult.locationError;
    final bool isLastKnown = locResult.isFallbackLocation;
    final DateTime? locationCapturedAt = locResult.capturedAt;

    // Build the immutable request before SMS dispatch. Null coordinates stay
    // null; the validator normalizes unavailable/unusable pairs to null.
    EmergencyEventRequest? emergencyEventRequest;
    Object? preparationError;
    StackTrace? preparationStacktrace;
    try {
      emergencyEventRequest = await _firebaseService
          .buildEmergencyEventRequest(
            eventId: eventId,
            deviceId: 'local_device',
            tripId: activeTripId,
            latitude: lat,
            longitude: lng,
            emergencyType: 'SOS',
            triggeredAtMs: triggeredAtMs,
          );
    } catch (e, st) {
      preparationError = e;
      preparationStacktrace = st;
      debugPrint(
        '[EmergencyDispatchService] Emergency request preparation failed: $e\n$st',
      );
    }
    debugPrint(
      '[EmergencyDispatchService] Request stage done for $eventId '
      '(request built: ${emergencyEventRequest != null}).',
    );

    // Resolve authenticated Student UID safely. An auth exception, timeout,
    // or null UID must NEVER crash SOS handling or fabricate/substitute a UID.
    String? studentUid;
    Object? authError;
    StackTrace? authStacktrace;
    try {
      final resolved = await _firebaseService
          .ensureAnonymousAuth(timeout: authTimeout)
          .timeout(authTimeout);
      final trimmed = resolved?.trim();
      if (trimmed != null && trimmed.isNotEmpty) {
        studentUid = trimmed;
      }
    } on TimeoutException catch (e, st) {
      authError = e;
      authStacktrace = st;
      debugPrint(
        '[EmergencyDispatchService] Authentication timed out for $eventId; '
        'proceeding without an unverified UID.',
      );
    } catch (e, st) {
      authError = e;
      authStacktrace = st;
      debugPrint(
        '[EmergencyDispatchService] Authentication failed for $eventId '
        '(${e.runtimeType}); proceeding without an unverified UID.',
      );
    }

    // SMS dispatch is independent of Firestore outcome. It always runs.
    List<String> sentList = [];
    bool permissionDenied = (locError == 'Permission Denied');
    try {
      debugPrint('[EmergencyDispatchService] Dispatching Manual SOS alert...');
      sentList = await _smsAlertService.sendManualSos(
        studentUid: studentUid,
        latitude: lat,
        longitude: lng,
        accuracy: acc,
        locationError: locError,
        isLastKnown: isLastKnown,
        locationCapturedAt: locationCapturedAt,
      );
      if (sentList.isEmpty) {
        debugPrint(
          '[EmergencyDispatchService] No trusted contacts configured; 0 SMS messages dispatched.',
        );
      } else {
        debugPrint(
          '[EmergencyDispatchService] SMS dispatched to '
          '${sentList.length} contact(s).',
        );
      }
      await NotificationService().showEmergencySentNotification(
        sentList,
        permissionDenied: permissionDenied,
        isManualSos: true,
      );
    } catch (e) {
      if (e.toString().contains('SMS_PERMISSION_DENIED')) {
        permissionDenied = true;
        await NotificationService().showEmergencySentNotification(
          [],
          permissionDenied: true,
          isManualSos: true,
        );
      } else {
        await NotificationService().showEmergencySentNotification(
          [],
          permissionDenied: false,
          isManualSos: true,
        );
      }
    }

    await _storage.saveActiveTrip(isActive: false);

    // Log the trip locally as Alert. Reuse the tripId when active so history
    // dedupes per trip, otherwise the generated emergency event id.
    final recordId = activeTripId.isNotEmpty ? activeTripId : eventId;
    final history = await _storage.readTripHistory();
    final eventDestination = (activeTripId.isEmpty)
        ? 'Manual SOS'
        : (destination ?? 'Campus');
    final eventType = (activeTripId.isEmpty) ? 'Manual SOS' : 'Need Help';
    final newTrip = TripRecord(
      id: recordId,
      destination: eventDestination,
      durationMinutes: totalDuration?.inMinutes ?? 0,
      status: eventType,
      timestamp: DateTime.now(),
    );
    final existingIndex = history.indexWhere((t) => t.id == recordId);
    final List<TripRecord> updatedHistory;
    if (existingIndex >= 0) {
      updatedHistory = List<TripRecord>.from(history);
      updatedHistory[existingIndex] = newTrip;
    } else {
      updatedHistory = [...history, newTrip];
    }
    await _storage.saveTripHistory(updatedHistory);
    _firebaseService.refreshLocalTrips();

    if (activeTripId.isNotEmpty && startedAt != null) {
      _firebaseService.saveOrUpdateTrip(
        tripId: activeTripId,
        destination: eventDestination,
        estimatedTravelMinutes: totalDuration?.inMinutes ?? 0,
        startedAt: startedAt,
        expectedArrivalAt: expectedArrivalAt,
        completedAt: DateTime.now(),
        status: 'help_requested',
      );
    }

    if (emergencyEventRequest == null) {
      return ManualSosDispatchResult._(
        sentList: sentList,
        permissionDenied: permissionDenied,
        eventId: eventId,
        recordingStatus: ManualSosRecordingStatus.preparationFailed,
        triggerSource: effectiveSource,
        latitude: lat,
        longitude: lng,
        accuracy: acc,
        locationError: locError,
        locationCapturedAt: locationCapturedAt,
        isLastKnown: isLastKnown,
        recordingError: preparationError,
        recordingStacktrace: preparationStacktrace,
      );
    }

    // Without a verified authenticated Student UID, never write an unattributed
    // local emergency lock or unattributed offline queue item (which would be
    // quarantined on drain). Report recording failure cleanly.
    if (studentUid == null) {
      final effectiveAuthError =
          authError ??
          StateError(
            'Authentication is unavailable for emergency event recording.',
          );
      debugPrint(
        '[EmergencyDispatchService] Skipping Firestore recording, local lock, '
        'and offline queue for $eventId: no verified studentUid '
        '(${effectiveAuthError.runtimeType}).',
      );
      return ManualSosDispatchResult._(
        sentList: sentList,
        permissionDenied: permissionDenied,
        eventId: eventId,
        recordingStatus: ManualSosRecordingStatus.recordingFailed,
        triggerSource: effectiveSource,
        latitude: lat,
        longitude: lng,
        accuracy: acc,
        locationError: locError,
        locationCapturedAt: locationCapturedAt,
        isLastKnown: isLastKnown,
        recordingError: effectiveAuthError,
        recordingStacktrace: authStacktrace,
      );
    }

    // Exactly one Firestore recording attempt per dispatch invocation.
    // Whenever the event request exists and the Student UID is verified, the
    // emergency event (and its case) exists or is queued, so the local trip
    // lock engages immediately without waiting for the Firestore snapshot listener.
    await _emergencyLockService.markEmergencyRecordingInFlight(
      eventId,
      studentUid: studentUid,
    );
    await _emergencyLockService.addLocalLockCaseId(
      eventId,
      studentUid: studentUid,
    );
    await OfflineSyncService().enqueueEmergencyEvent(
      emergencyEventRequest,
      studentUid: studentUid,
    );

    EmergencyEventReceipt? receipt;
    Object? recordingError;
    StackTrace? recordingStacktrace;
    try {
      final outcome = await _firebaseService.recordEmergencyEvent(
        emergencyEventRequest,
      );
      if (outcome.isRecorded) {
        receipt = outcome.receipt;
        final lockCaseId = receipt?.caseId ?? eventId;
        if (lockCaseId != eventId) {
          await _emergencyLockService.clearEmergencyRecordingInFlight(
            eventId,
            studentUid: studentUid,
          );
          await _emergencyLockService.markEmergencyRecordingInFlight(
            lockCaseId,
            studentUid: studentUid,
          );
        }
        await _storage.saveActiveEmergencyCaseId(lockCaseId, studentUid: studentUid);
        await _emergencyLockService.addLocalLockCaseId(lockCaseId, studentUid: studentUid);
        await OfflineSyncService().removeEmergencyQueueItem(eventId);
      } else {
        await _emergencyLockService.clearEmergencyRecordingInFlight(
          eventId,
          studentUid: studentUid,
        );
        if (isPermanentEmergencyRecordingError(outcome.error)) {
          await OfflineSyncService().removeEmergencyQueueItem(eventId);
          await _emergencyLockService.removeLocalLockCaseId(
            eventId,
            studentUid: studentUid,
          );
        }
        recordingError = outcome.error;
        recordingStacktrace = outcome.stackTrace;
        debugPrint(
          '[EmergencyDispatchService] Firestore recording failed for '
          '$eventId: ${outcome.error}',
        );
      }
    } catch (e, st) {
      await _emergencyLockService.clearEmergencyRecordingInFlight(
        eventId,
        studentUid: studentUid,
      );
      if (isPermanentEmergencyRecordingError(e)) {
        await OfflineSyncService().removeEmergencyQueueItem(eventId);
        await _emergencyLockService.removeLocalLockCaseId(
          eventId,
          studentUid: studentUid,
        );
      }
      recordingError = e;
      recordingStacktrace = st;
      debugPrint(
        '[EmergencyDispatchService] Firestore recording failed for '
        '$eventId: $e\n$st',
      );
    }

    final recorded = receipt != null;
    return ManualSosDispatchResult._(
      sentList: sentList,
      permissionDenied: permissionDenied,
      eventId: eventId,
      recordingStatus: recorded
          ? ManualSosRecordingStatus.recorded
          : ManualSosRecordingStatus.recordingFailed,
      triggerSource: effectiveSource,
      latitude: lat,
      longitude: lng,
      accuracy: acc,
      locationError: locError,
      locationCapturedAt: locationCapturedAt,
      isLastKnown: isLastKnown,
      recordingError: recordingError ?? preparationError,
      recordingStacktrace: recordingStacktrace ?? preparationStacktrace,
      receipt: receipt,
    );
  }
}
