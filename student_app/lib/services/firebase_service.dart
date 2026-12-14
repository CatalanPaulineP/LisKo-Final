import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/widgets.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'coordinate_validator.dart';
import 'firebase_app_check_config.dart';
import 'firebase_emulator_config.dart';
import 'local_storage_service.dart';
import 'offline_sync_service.dart';

/// Outcome of a bounded Firestore write operation.
///
/// Explicitly distinguishes server-acknowledged writes from writes that remain
/// queued/pending offline after the caller's bounded wait expires.
enum FirestoreWriteStatus {
  /// Server acknowledged the write before the caller's wait expired.
  acknowledged,

  /// Underlying write was submitted and remains queued/pending offline (not server-confirmed).
  pendingOrTimedOut,

  /// Underlying write failed with an error.
  failed,

  /// Write was skipped (e.g., test stub, unavailable Firestore, or missing UID).
  skipped,
}

@immutable
class EmergencyEventRequest {
  const EmergencyEventRequest._({
    required this.eventId,
    required this.installationId,
    required this.deviceId,
    required this.tripId,
    required this.emergencyType,
    required this.triggeredAtMs,
    this.latitude,
    this.longitude,
  });

  factory EmergencyEventRequest({
    required String eventId,
    required String installationId,
    required String deviceId,
    required String tripId,
    required String emergencyType,
    required int triggeredAtMs,
    double? latitude,
    double? longitude,
  }) {
    final normalizedEventId = eventId.trim();
    final normalizedInstallationId = installationId.trim();
    final normalizedDeviceId = deviceId.trim();
    final normalizedTripId = tripId.trim();
    if (normalizedEventId.length > 128 ||
        !RegExp(r'^evt_[A-Za-z0-9_-]{1,124}$').hasMatch(normalizedEventId)) {
      throw ArgumentError.value(
        eventId,
        'eventId',
        'Invalid emergency event ID.',
      );
    }
    if (normalizedInstallationId.isEmpty ||
        normalizedInstallationId.length > 128) {
      throw ArgumentError.value(
        installationId,
        'installationId',
        'Invalid installation ID.',
      );
    }
    if (normalizedDeviceId.isEmpty || normalizedDeviceId.length > 128) {
      throw ArgumentError.value(deviceId, 'deviceId', 'Invalid device ID.');
    }
    if (normalizedTripId.length > 128) {
      throw ArgumentError.value(tripId, 'tripId', 'Trip ID is too long.');
    }
    if (emergencyType != 'SOS' && emergencyType != 'TIMEOUT_ESCALATION') {
      throw ArgumentError.value(
        emergencyType,
        'emergencyType',
        'Invalid emergency event type.',
      );
    }
    if (triggeredAtMs < DateTime.utc(2000).millisecondsSinceEpoch ||
        triggeredAtMs >
            DateTime.now()
                .add(const Duration(minutes: 5))
                .millisecondsSinceEpoch) {
      throw ArgumentError.value(
        triggeredAtMs,
        'triggeredAtMs',
        'Invalid emergency event timestamp.',
      );
    }

    final coordinates = validateCoordinates(latitude, longitude);
    return EmergencyEventRequest._(
      eventId: normalizedEventId,
      installationId: normalizedInstallationId,
      deviceId: normalizedDeviceId,
      tripId: normalizedTripId,
      emergencyType: emergencyType,
      triggeredAtMs: triggeredAtMs,
      latitude: coordinates.isValid ? coordinates.latitude : null,
      longitude: coordinates.isValid ? coordinates.longitude : null,
    );
  }

  final String eventId;
  final String installationId;
  final String deviceId;
  final String tripId;
  final String emergencyType;
  final int triggeredAtMs;
  final double? latitude;
  final double? longitude;

  Map<String, dynamic> toCallablePayload() =>
      Map<String, dynamic>.unmodifiable({
        'eventId': eventId,
        'installationId': installationId,
        'deviceId': deviceId,
        'tripId': tripId,
        'emergencyType': emergencyType,
        'triggeredAtMs': triggeredAtMs,
        if (latitude != null && longitude != null) ...{
          'latitude': latitude,
          'longitude': longitude,
        },
      });
}

@immutable
class EmergencyEventReceipt {
  const EmergencyEventReceipt({
    required this.eventId,
    required this.caseId,
    required this.studentUid,
    required this.tripLockRequired,
    required this.snapshotPolicyVersion,
    required this.recordedAt,
    required this.recordingOutcome,
    this.status,
    this.repeatCount = 1,
    this.isRepeated = false,
  });

  factory EmergencyEventReceipt.fromCallableData(
    Object? data, {
    required EmergencyEventRequest request,
    required String expectedStudentUid,
  }) {
    if (data is! Map) {
      throw const FormatException('Callable returned a malformed receipt.');
    }
    final receipt = Map<String, dynamic>.from(data);
    final eventId = receipt['eventId'] as String? ?? request.eventId;
    final caseId = receipt['caseId'] as String? ?? request.eventId;
    final studentUid = receipt['studentUid'] as String? ?? expectedStudentUid;
    final status = receipt['status'] as String?;
    final tripLockRequired = receipt['tripLockRequired'] is bool
        ? receipt['tripLockRequired'] as bool
        : true;
    final recordedAtValue = receipt['recordedAt'];
    final recordedAt = (recordedAtValue is num && recordedAtValue.isFinite)
        ? recordedAtValue.toInt()
        : DateTime.now().millisecondsSinceEpoch;
    final outcome = receipt['recordingOutcome'] as String? ?? 'recorded';
    final repeatCount = receipt['repeatCount'] is int
        ? receipt['repeatCount'] as int
        : (receipt['repeatCount'] is num
              ? (receipt['repeatCount'] as num).toInt()
              : 1);
    final isRepeated = receipt['isRepeated'] is bool
        ? receipt['isRepeated'] as bool
        : false;

    return EmergencyEventReceipt(
      eventId: eventId,
      caseId: caseId,
      studentUid: studentUid,
      tripLockRequired: tripLockRequired,
      snapshotPolicyVersion: 1,
      recordedAt: recordedAt,
      recordingOutcome: outcome,
      status: status,
      repeatCount: repeatCount,
      isRepeated: isRepeated,
    );
  }

  final String eventId;
  final String caseId;
  final String studentUid;
  final bool tripLockRequired;
  final int snapshotPolicyVersion;
  final int recordedAt;
  final String recordingOutcome;
  final String? status;
  final int repeatCount;
  final bool isRepeated;
}

@immutable
class EmergencyEventRecordingOutcome {
  const EmergencyEventRecordingOutcome._({
    this.receipt,
    this.error,
    this.stackTrace,
  });

  factory EmergencyEventRecordingOutcome.recorded(
    EmergencyEventReceipt receipt,
  ) => EmergencyEventRecordingOutcome._(receipt: receipt);

  factory EmergencyEventRecordingOutcome.failed(
    Object error,
    StackTrace stackTrace,
  ) => EmergencyEventRecordingOutcome._(error: error, stackTrace: stackTrace);

  final EmergencyEventReceipt? receipt;
  final Object? error;
  final StackTrace? stackTrace;

  bool get isRecorded => receipt != null;
}

/// Service for interacting with Firebase Cloud Firestore.
///
/// Maintains trips and trusted contacts, and records emergencies through the
/// trusted `recordEmergencyEvent` callable.
class FirebaseService {
  static final FirebaseService _instance = FirebaseService._internal();
  factory FirebaseService() => _instance;
  FirebaseService._internal()
    : _useTestStub = true,
      _currentUidOverride = null,
      _signInAnonymouslyOverride = null,
      _authStateStreamOverride = null,
      _emergencyCallableOverride = null,
      _tripWriteOverride = null,
      _onTripWriteOutcome = null,
      _installationIdOverride = null,
      _reloadOverride = null,
      _signOutOverride = null,
      _authHydrationTimeout = _defaultAuthHydrationTimeout;

  /// Injectable constructor for deterministic auth, callable, and trip-write tests.
  @visibleForTesting
  FirebaseService.forTesting({
    String? Function()? currentUidOverride,
    Future<String?> Function()? signInAnonymouslyOverride,
    Stream<String?> Function()? authStateStreamOverride,
    Future<Object?> Function(String callableName, Map<String, dynamic> payload)?
    emergencyCallableOverride,
    Future<void> Function(String tripId, Map<String, dynamic> payload)?
    tripWriteOverride,
    void Function(String tripId, FirestoreWriteStatus status, Object? error)?
    onTripWriteOutcome,
    Future<String> Function()? installationIdOverride,
    Duration authHydrationTimeout = _defaultAuthHydrationTimeout,

    /// Overrides `auth.currentUser!.reload()` for unit testing the
    /// invalid-session recovery path. Throws to simulate failure.
    Future<void> Function()? reloadOverride,

    /// Overrides `auth.signOut()` for unit testing. Provides call-count
    /// verification without a live FirebaseAuth instance.
    Future<void> Function()? signOutOverride,
  }) : _useTestStub = false,
       _currentUidOverride = currentUidOverride,
       _signInAnonymouslyOverride = signInAnonymouslyOverride,
       _authStateStreamOverride = authStateStreamOverride,
       _emergencyCallableOverride = emergencyCallableOverride,
       _tripWriteOverride = tripWriteOverride,
       _onTripWriteOutcome = onTripWriteOutcome,
       _installationIdOverride = installationIdOverride,
       _authHydrationTimeout = authHydrationTimeout,
       _reloadOverride = reloadOverride,
       _signOutOverride = signOutOverride;

  static final Random _secureRandom = Random.secure();

  /// Generates a cryptographically secure, collision-resistant emergency event ID
  /// in the format `evt_<epochMs>_<16hex>`.
  static String generateEmergencyEventId({DateTime? now}) {
    final epochMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final hexBuffer = StringBuffer();
    for (var i = 0; i < 8; i++) {
      hexBuffer.write(
        _secureRandom.nextInt(256).toRadixString(16).padLeft(2, '0'),
      );
    }
    return 'evt_${epochMs}_${hexBuffer.toString()}';
  }

  static const Duration _defaultAuthHydrationTimeout = Duration(seconds: 5);

  final bool _useTestStub;
  final String? Function()? _currentUidOverride;
  final Future<String?> Function()? _signInAnonymouslyOverride;
  final Stream<String?> Function()? _authStateStreamOverride;
  final Future<Object?> Function(
    String callableName,
    Map<String, dynamic> payload,
  )?
  _emergencyCallableOverride;
  final Future<void> Function(String tripId, Map<String, dynamic> payload)?
  _tripWriteOverride;
  final void Function(
    String tripId,
    FirestoreWriteStatus status,
    Object? error,
  )?
  _onTripWriteOutcome;
  final Future<String> Function()? _installationIdOverride;
  final Duration _authHydrationTimeout;
  final Future<void> Function()? _reloadOverride;
  final Future<void> Function()? _signOutOverride;
  bool _allowAnonymousSignIn = false;

  bool get _isTestEnvironment {
    if (!_useTestStub) return false;
    try {
      final binding = WidgetsBinding.instance.runtimeType.toString();
      return binding.contains('TestWidgetsFlutterBinding') ||
          binding.contains('AutomatedTestWidgetsFlutterBinding');
    } catch (_) {
      return false;
    }
  }

  FirebaseFirestore? get _firestore {
    if (_isTestEnvironment) return null;
    try {
      return FirebaseFirestore.instance;
    } catch (_) {
      return null;
    }
  }

  FirebaseAuth? get _auth {
    if (_isTestEnvironment) return null;
    try {
      return FirebaseAuth.instance;
    } catch (_) {
      return null;
    }
  }

  Future<String?>? _authInFlight;

  /// Controls whether this isolate may create its own anonymous account.
  ///
  /// The UI isolate may allow sign-in; background isolates should disable it
  /// and only reuse an already authenticated UID.
  String? _lastAuthErrorType;
  String? _lastAuthErrorCode;

  /// Diagnostic classification of the most recent auth failure, if any.
  String? get lastAuthErrorType => _lastAuthErrorType;

  /// Diagnostic error code of the most recent auth failure, if any.
  String? get lastAuthErrorCode => _lastAuthErrorCode;

  void configureAuthPolicy({required bool allowSignIn}) {
    _allowAnonymousSignIn = allowSignIn;
  }

  /// Ensures Firebase Anonymous Authentication is initialized and returns the authenticated user ID.
  ///
  /// Waits for the initial auth state before considering sign-in. A hydration
  /// timeout or stream error fails closed and never creates an account.
  /// Uses a shared in-flight Future mutex (`_authInFlight`) so concurrent
  /// callers never launch duplicate `signInAnonymously()` requests.
  ///
  /// When [timeout] is provided, only the caller's wait is bounded; `_authInFlight`
  /// remains active until the underlying native sign-in settles, preventing
  /// concurrent sign-in races and UID overwrites.
  Future<String?> ensureAnonymousAuth({Duration? timeout}) {
    _lastAuthErrorType = null;
    _lastAuthErrorCode = null;
    developer.log(
      'FirebaseService: ensureAnonymousAuth called with timeout=${timeout?.inSeconds}s',
    );
    final future = _ensureAnonymousAuthCore();
    if (timeout == null) {
      return future;
    }
    return future.timeout(
      timeout,
      onTimeout: () {
        _lastAuthErrorType = 'timeout';
        _lastAuthErrorCode = 'auth-timeout';
        debugPrint(
          '[FirebaseService] ensureAnonymousAuth timed out after ${timeout.inSeconds}s',
        );
        developer.log(
          'FirebaseService: Outer ensureAnonymousAuth timeout bounded call after ${timeout.inSeconds}s',
        );
        return null;
      },
    );
  }

  /// Returns true when a Firebase Auth error code or wrapped Platform error
  /// string represents a permanently invalid/revoked session that must be
  /// replaced with a fresh anonymous sign-in.
  ///
  /// Explicit transient errors (network-unavailable, too-many-requests,
  /// timeout) return false so the cached session is NOT discarded on
  /// connectivity loss.
  static bool _isUnrecoverableAuthCode(String code) {
    // Codes that confirm the token or account is gone server-side.
    const unrecoverable = <String>{
      'invalid-refresh-token',
      'user-not-found',
      'user-disabled',
      'token-expired',
    };
    // Explicit transient codes — preserve session.
    const transient = <String>{
      'network-request-failed',
      'too-many-requests',
      'operation-not-allowed',
      'web-context-cancelled',
      'quota-exceeded',
    };
    final lower = code.toLowerCase();
    if (transient.any((t) => lower.contains(t))) return false;
    return unrecoverable.any((u) => lower.contains(u));
  }

  Future<String?> _ensureAnonymousAuthCore() async {
    if (_isTestEnvironment) return 'test_anonymous_uid';

    if (_authInFlight != null) {
      developer.log('FirebaseService: Reusing in-flight auth mutex');
      return _authInFlight;
    }

    final completer = Completer<String?>();
    _authInFlight = completer.future;

    try {
      final auth = _auth;
      final existingUid = _currentUidOverride != null
          ? _currentUidOverride()
          : auth?.currentUser?.uid;
      final existingUidState = existingUid == null
          ? 'null'
          : (existingUid.isEmpty ? 'empty' : 'present');
      developer.log(
        'FirebaseService: _ensureAnonymousAuthCore starting. Initial currentUser state: $existingUidState, allowAnonymousSignIn: $_allowAnonymousSignIn',
      );
      if (existingUid != null && existingUid.isNotEmpty) {
        developer.log(
          'FirebaseService: Reusing existing authenticated currentUser (state: $existingUidState)',
        );
        if (auth?.currentUser != null || _reloadOverride != null) {
          bool sessionInvalid = false;
          try {
            if (_reloadOverride != null) {
              await _reloadOverride();
            } else {
              await auth!.currentUser!.reload().timeout(
                const Duration(seconds: 2),
                onTimeout: () {
                  debugPrint('[LISKO_DIAG_AUTH] reload timed out (transient)');
                },
              );
            }
            // ignore: avoid_print
            print('[LISKO_DIAG_AUTH] reload succeeded for uid=$existingUid');
          } on FirebaseAuthException catch (e) {
            // ignore: avoid_print
            print(
              '[LISKO_DIAG_AUTH] reload failed: code=${e.code} '
              'message=${e.message?.substring(0, (e.message?.length ?? 0).clamp(0, 120))}',
            );
            final combined = '${e.code} ${e.message ?? ''}';
            if (_isUnrecoverableAuthCode(e.code) ||
                combined.contains('INVALID_REFRESH_TOKEN') ||
                combined.contains('invalid-refresh-token') ||
                combined.contains('USER_NOT_FOUND') ||
                combined.contains('user-not-found')) {
              sessionInvalid = true;
            }
          } catch (e) {
            final msg = e.toString();
            // ignore: avoid_print
            print(
              '[LISKO_DIAG_AUTH] reload failed: code=unknown message=${e.runtimeType}',
            );
            if (msg.contains('INVALID_REFRESH_TOKEN') ||
                msg.contains('invalid-refresh-token') ||
                msg.contains('USER_NOT_FOUND') ||
                msg.contains('user-not-found')) {
              sessionInvalid = true;
            }
            // Network/transient errors (e.g. SocketException, TimeoutException):
            // sessionInvalid stays false → preserve the cached session.
          }

          if (sessionInvalid) {
            developer.log(
              'FirebaseService: Cached session for $existingUid is unrecoverable. '
              'Signing out stale credentials.',
            );
            debugPrint(
              '[FirebaseService] Stale anonymous session detected (uid=$existingUid). '
              'Signing out to allow fresh anonymous sign-in.',
            );
            try {
              if (_signOutOverride != null) {
                await _signOutOverride();
              } else {
                await auth!.signOut();
              }
            } catch (signOutError) {
              developer.log(
                'FirebaseService: signOut() after invalid session failed: $signOutError',
              );
            }
            // Fall through to the full auth flow below.
            // The in-flight mutex will serialise any concurrent callers.
          } else {
            completer.complete(existingUid);
            return completer.future;
          }
        } else {
          completer.complete(existingUid);
          return completer.future;
        }
      }

      final authStateStream =
          _authStateStreamOverride?.call() ??
          auth?.authStateChanges().map((user) => user?.uid);
      if (authStateStream == null) {
        if (_signInAnonymouslyOverride != null) {
          developer.log(
            'FirebaseService: authStateStream is null, invoking _signInAnonymouslyOverride...',
          );
          completer.complete(await _signInAnonymouslyOverride());
        } else {
          developer.log('FirebaseService: authStateStream is null');
          completer.complete(null);
        }
      } else {
        developer.log(
          'FirebaseService: Awaiting authStateChanges().first timeout (${_authHydrationTimeout.inSeconds}s)...',
        );
        final hydratedUid = await authStateStream.first.timeout(
          _authHydrationTimeout,
        );
        final hydratedUidState = hydratedUid == null
            ? 'null'
            : (hydratedUid.isEmpty ? 'empty' : 'present');
        developer.log(
          'FirebaseService: authStateChanges().first completed. Emitted hydratedUid state: $hydratedUidState',
        );
        if (hydratedUid != null) {
          developer.log(
            'FirebaseService: Using hydratedUid (state: $hydratedUidState)',
          );
          completer.complete(hydratedUid.isEmpty ? null : hydratedUid);
        } else if (!_allowAnonymousSignIn) {
          developer.log(
            'FirebaseService: hydratedUid is null and _allowAnonymousSignIn is false. Completing null.',
          );
          completer.complete(null);
        } else {
          final currentUid = _currentUidOverride != null
              ? _currentUidOverride()
              : auth?.currentUser?.uid;
          final currentUidState = currentUid == null
              ? 'null'
              : (currentUid.isEmpty ? 'empty' : 'present');
          if (currentUid != null && currentUid.isNotEmpty) {
            developer.log(
              'FirebaseService: Re-checked currentUid (state: $currentUidState)',
            );
            completer.complete(currentUid);
          } else if (_signInAnonymouslyOverride != null) {
            developer.log(
              'FirebaseService: Invoking _signInAnonymouslyOverride...',
            );
            completer.complete(await _signInAnonymouslyOverride());
          } else if (auth == null) {
            developer.log(
              'FirebaseService: auth is null before signInAnonymously',
            );
            completer.complete(null);
          } else {
            developer.log(
              'FirebaseService: Entering auth.signInAnonymously()...',
            );
            final credential = await auth.signInAnonymously();
            final uid = credential.user?.uid;
            final resultUidState = uid == null
                ? 'null'
                : (uid.isEmpty ? 'empty' : 'present');
            developer.log(
              'FirebaseService: Anonymous auth successful. UID state: $resultUidState',
            );
            completer.complete(uid);
          }
        }
      }
    } on FirebaseAuthException catch (e, st) {
      _lastAuthErrorType = 'firebase_auth';
      _lastAuthErrorCode = e.code;
      final rawMsg = (e.message ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
      final safeMsg = rawMsg.length > 180
          ? '${rawMsg.substring(0, 180)}...'
          : rawMsg;
      debugPrint(
        '[FirebaseService] FirebaseAuthException code=${e.code}, message=$safeMsg',
      );
      developer.log(
        'FirebaseService: FirebaseAuthException code=${e.code}, message=${e.message}',
        error: e,
        stackTrace: st,
      );
      completer.complete(null);
    } on TimeoutException catch (e, st) {
      _lastAuthErrorType = 'timeout';
      _lastAuthErrorCode = 'hydration-timeout';
      debugPrint(
        '[FirebaseService] Auth hydration TimeoutException (${_authHydrationTimeout.inSeconds}s)',
      );
      developer.log(
        'FirebaseService: Auth hydration stream TimeoutException (${_authHydrationTimeout.inSeconds}s)',
        error: e,
        stackTrace: st,
      );
      completer.complete(null);
    } catch (e, st) {
      _lastAuthErrorType = 'unknown';
      _lastAuthErrorCode = e.runtimeType.toString();
      debugPrint('[FirebaseService] Unexpected auth error: ${e.runtimeType}');
      developer.log(
        'FirebaseService: Auth hydration/sign-in error: $e',
        error: e,
        stackTrace: st,
      );
      completer.complete(null);
    } finally {
      _authInFlight = null;
    }

    return completer.future;
  }

  DateTime _parseDateSafely(dynamic rawDate) {
    if (rawDate == null) return DateTime.now();
    if (rawDate is Timestamp) return rawDate.toDate();
    if (rawDate is String) return DateTime.tryParse(rawDate) ?? DateTime.now();
    if (rawDate is int) return DateTime.fromMillisecondsSinceEpoch(rawDate);
    return DateTime.now();
  }

  /// Retrieves the actual saved trip records from Firebase for the Trips tab.
  Future<List<TripRecord>> getTrips() async {
    final firestore = _firestore;
    if (firestore == null) return [];
    try {
      final uid = await ensureAnonymousAuth();
      if (uid == null || uid.isEmpty) {
        developer.log(
          'FirebaseService: Skipping getTrips because authenticated UID is null or empty.',
        );
        return [];
      }

      final cutoff = DateTime.now().subtract(const Duration(days: 30));
      final snapshot = await firestore
          .collection('trips')
          .where('userId', isEqualTo: uid)
          .where(
            'startedAt',
            isGreaterThanOrEqualTo: Timestamp.fromDate(cutoff),
          )
          .orderBy('startedAt', descending: true)
          .get();

      return snapshot.docs.map((doc) {
        final data = doc.data();
        return TripRecord(
          id: doc.id,
          destination: data['destination'] ?? 'Unknown',
          durationMinutes: data['estimatedTravelMinutes'] ?? 0,
          status: data['status'] ?? 'Unknown',
          timestamp: _parseDateSafely(data['completedAt'] ?? data['startedAt']),
          wasExtended: data['wasExtended'] as bool? ?? false,
        );
      }).toList();
    } catch (e) {
      developer.log('FirebaseService: Failed to fetch trips. Error: $e');
      return [];
    }
  }

  StreamController<List<TripRecord>>? _tripsController;
  StreamSubscription? _subTrips;
  StreamSubscription? _subEvents;

  List<TripRecord> _localTrips = [];
  List<TripRecord> _currentTrips = [];
  List<TripRecord> _currentEvents = [];

  int statusPriority(String status) {
    final s = status.trim().toLowerCase();
    if ([
      'arrived',
      'arrived safely',
      'completed',
      'cancelled',
      'expired',
      'timer expired',
      'arrival unconfirmed',
      'help_requested',
      'manual sos',
      'alert',
      'need help',
      'resolved',
    ].contains(s)) {
      return 4; // Terminal outcome
    }
    if (['extended', 'trip extended'].contains(s)) {
      return 3; // Extension status
    }
    if (['timeout_warning', 'warning'].contains(s)) {
      return 2; // Warning status
    }
    return 1; // Active / Unknown
  }

  String resolveTripStatus(String statusA, String statusB) {
    final sA = statusA.trim().toLowerCase();
    final sB = statusB.trim().toLowerCase();
    if (sA == 'resolved') return statusA;
    if (sB == 'resolved') return statusB;
    final pA = statusPriority(statusA);
    final pB = statusPriority(statusB);
    return pA >= pB ? statusA : statusB;
  }

  List<TripRecord> combineTripsForTesting({
    required List<TripRecord> localTrips,
    required List<TripRecord> currentTrips,
    List<TripRecord> currentEvents = const [],
  }) {
    final map = <String, TripRecord>{};
    for (final t in localTrips) {
      final existing = map[t.id];
      if (existing == null) {
        map[t.id] = t;
      } else {
        final bool isExtended = t.wasExtended || existing.wasExtended;
        final String resolvedStatus = resolveTripStatus(
          existing.status,
          t.status,
        );
        final DateTime resolvedTimestamp =
            statusPriority(existing.status) >= statusPriority(t.status)
            ? existing.timestamp
            : t.timestamp;
        final String resolvedDestination =
            existing.destination.isNotEmpty && existing.destination != 'Unknown'
            ? existing.destination
            : t.destination;
        map[t.id] = TripRecord(
          id: t.id,
          destination: resolvedDestination,
          durationMinutes: t.durationMinutes > 0
              ? t.durationMinutes
              : existing.durationMinutes,
          status: resolvedStatus,
          timestamp: resolvedTimestamp,
          wasExtended: isExtended,
        );
      }
    }
    for (final t in currentTrips) {
      final existing = map[t.id];
      final bool isExtended = t.wasExtended || (existing?.wasExtended ?? false);
      final String resolvedStatus = existing != null
          ? resolveTripStatus(existing.status, t.status)
          : t.status;
      final DateTime resolvedTimestamp =
          (existing != null &&
              statusPriority(existing.status) > statusPriority(t.status))
          ? existing.timestamp
          : t.timestamp;
      final String resolvedDestination =
          (existing != null &&
              existing.destination.isNotEmpty &&
              existing.destination != 'Unknown')
          ? existing.destination
          : t.destination;
      map[t.id] = TripRecord(
        id: t.id,
        destination: resolvedDestination,
        durationMinutes: t.durationMinutes > 0
            ? t.durationMinutes
            : (existing?.durationMinutes ?? 0),
        status: resolvedStatus,
        timestamp: resolvedTimestamp,
        wasExtended: isExtended,
      );
    }
    for (final t in currentEvents) {
      final existing = map[t.id];
      final bool isExtended = t.wasExtended || (existing?.wasExtended ?? false);
      final String resolvedStatus = existing != null
          ? resolveTripStatus(existing.status, t.status)
          : t.status;
      map[t.id] = TripRecord(
        id: t.id,
        destination: (existing != null && existing.destination.isNotEmpty)
            ? existing.destination
            : t.destination,
        durationMinutes: t.durationMinutes > 0
            ? t.durationMinutes
            : (existing?.durationMinutes ?? 0),
        status: resolvedStatus,
        timestamp: t.timestamp,
        wasExtended: isExtended,
      );
    }

    final cutoff = DateTime.now().subtract(const Duration(days: 30));
    final combined = map.values
        .where((t) => !t.timestamp.isBefore(cutoff))
        .toList();

    combined.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return combined;
  }

  void _emitCombinedTrips() {
    if (_tripsController == null || _tripsController!.isClosed) return;
    final combined = combineTripsForTesting(
      localTrips: _localTrips,
      currentTrips: _currentTrips,
      currentEvents: _currentEvents,
    );
    _tripsController!.add(combined);
  }

  Future<void> refreshLocalTrips() async {
    try {
      _localTrips = await const LocalStorageService().readTripHistory();
      final activeData = await const LocalStorageService().readActiveTrip();
      if (activeData != null && activeData['isActive'] == true) {
        final activeId = activeData['tripId'] as String? ?? '';
        if (activeId.isNotEmpty && activeData['startedAtMs'] != null) {
          _localTrips.add(
            TripRecord(
              id: activeId,
              destination: activeData['destination'] as String? ?? 'Unknown',
              durationMinutes:
                  (activeData['totalDurationSeconds'] as int? ?? 0) ~/ 60,
              status: 'active',
              timestamp: DateTime.fromMillisecondsSinceEpoch(
                activeData['startedAtMs'] as int,
              ),
            ),
          );
        }
      }
      _emitCombinedTrips();
    } catch (_) {}
  }

  Stream<List<TripRecord>> getTripsStream() {
    _tripsController ??= StreamController<List<TripRecord>>.broadcast(
      onListen: () async {
        await refreshLocalTrips();

        final firestore = _firestore;
        if (firestore == null) return;

        final uid = await ensureAnonymousAuth();
        if (uid == null || uid.isEmpty) {
          developer.log(
            'FirebaseService: No authenticated UID available. Serving local trip history only.',
          );
          return;
        }

        final cutoff = DateTime.now().subtract(const Duration(days: 30));
        final cutoffTimestamp = Timestamp.fromDate(cutoff);

        _subTrips = firestore
            .collection('trips')
            .where('userId', isEqualTo: uid)
            .where('startedAt', isGreaterThanOrEqualTo: cutoffTimestamp)
            .orderBy('startedAt', descending: true)
            .snapshots()
            .listen(
              (snapshot) {
                _currentTrips = snapshot.docs.map((doc) {
                  final data = doc.data();
                  return TripRecord(
                    id: doc.id,
                    destination: data['destination'] ?? 'Unknown',
                    durationMinutes: data['estimatedTravelMinutes'] ?? 0,
                    status: data['status'] ?? 'Unknown',
                    timestamp: _parseDateSafely(
                      data['completedAt'] ?? data['startedAt'],
                    ),
                    wasExtended: data['wasExtended'] as bool? ?? false,
                  );
                }).toList();
                _emitCombinedTrips();
              },
              onError: (e) {
                developer.log('FirebaseService trips error: $e');
              },
            );

        _subEvents = firestore
            .collection('emergency_cases')
            .where('studentUid', isEqualTo: uid)
            .where('triggeredAt', isGreaterThanOrEqualTo: cutoffTimestamp)
            .orderBy('triggeredAt', descending: true)
            .snapshots()
            .listen(
              (snapshot) {
                _currentEvents = snapshot.docs.map((doc) {
                  final data = doc.data();
                  final rawType = data['emergencyType'] as String? ?? 'SOS';
                  final displayDest = rawType == 'TIMEOUT_ESCALATION'
                      ? 'Safety Check Timeout'
                      : 'Manual SOS';
                  final rawStatus = (data['status'] as String? ?? 'new')
                      .toLowerCase();
                  final statusDisplay = rawStatus == 'resolved'
                      ? 'Resolved'
                      : 'Alert';
                  return TripRecord(
                    id: doc.id,
                    destination: displayDest,
                    durationMinutes: 0,
                    status: statusDisplay,
                    timestamp: _parseDateSafely(data['triggeredAt']),
                    wasExtended: false,
                  );
                }).toList();
                _emitCombinedTrips();
              },
              onError: (e) {
                developer.log('FirebaseService emergency_cases error: $e');
              },
            );
      },
      onCancel: () {
        _subTrips?.cancel();
        _subEvents?.cancel();
        _tripsController = null;
      },
    );

    return _tripsController!.stream;
  }

  /// Returns a stream of emergency cases for the authenticated student,
  /// ordered by creation timestamp descending for the Emergency History view.
  Stream<List<Map<String, dynamic>>> getStudentEmergencyCasesStream() {
    final firestore = _firestore ?? FirebaseFirestore.instance;
    return Stream.fromFuture(ensureAnonymousAuth()).asyncExpand((uid) {
      if (uid == null || uid.isEmpty) {
        return Stream.value(<Map<String, dynamic>>[]);
      }
      return firestore
          .collection('emergency_cases')
          .where('studentUid', isEqualTo: uid)
          .orderBy('createdAt', descending: true)
          .snapshots()
          .map((snapshot) {
        return snapshot.docs.map((doc) {
          final data = doc.data();
          return <String, dynamic>{
            'caseId': doc.id,
            ...data,
          };
        }).toList();
      });
    });
  }

  /// Creates or updates a trip in Firebase with bounded auth and caller waits.
  ///
  /// When offline, Firestore `.set()` remains queued in local persistence and
  /// synchronizes when connectivity returns. This method bounds the caller's
  /// wait to [writeTimeout] (without cancelling the underlying write) and
  /// attaches `.then()` / `.catchError()` handlers directly to the write Future
  /// so delayed completion or rejection is always observed cleanly.
  Future<FirestoreWriteStatus> saveOrUpdateTrip({
    required String tripId,
    required String destination,
    required int estimatedTravelMinutes,
    required DateTime startedAt,
    DateTime? expectedArrivalAt,
    DateTime? completedAt,
    required String status,
    double? startLat,
    double? startLng,
    bool? wasExtended,
    bool enqueueSync = true,
    Duration authTimeout = const Duration(seconds: 10),
    Duration writeTimeout = const Duration(seconds: 10),
    void Function(FirestoreWriteStatus status, Object? error)? onWriteSettled,
  }) async {
    final firestore = _tripWriteOverride == null ? _firestore : null;
    if (_tripWriteOverride == null && firestore == null) {
      return FirestoreWriteStatus.skipped;
    }

    try {
      final uid = await ensureAnonymousAuth(timeout: authTimeout);
      if (uid == null || uid.isEmpty) {
        developer.log(
          'FirebaseService: Skipping saveOrUpdateTrip because authenticated UID is null or empty.',
        );
        return FirestoreWriteStatus.skipped;
      }

      final installId = _installationIdOverride != null
          ? await _installationIdOverride()
          : await const LocalStorageService().getOrCreateInstallationId();
      final safeMinutes = estimatedTravelMinutes > 0
          ? estimatedTravelMinutes
          : 1;
      final data = {
        'userId': uid,
        'installationId': installId,
        'destination': destination,
        'estimatedTravelMinutes': safeMinutes,
        'startedAt': Timestamp.fromDate(startedAt),
        if (expectedArrivalAt != null)
          'expectedArrivalAt': Timestamp.fromDate(expectedArrivalAt),
        if (completedAt != null) 'completedAt': Timestamp.fromDate(completedAt),
        'status': status,
        if (startLat != null) 'startLocationLat': startLat,
        if (startLng != null) 'startLocationLng': startLng,
        if (wasExtended != null) 'wasExtended': wasExtended,
      };

      final completer = Completer<FirestoreWriteStatus>();
      void completeOnce(FirestoreWriteStatus outcome) {
        if (!completer.isCompleted) {
          completer.complete(outcome);
        }
      }

      final tripOverride = _tripWriteOverride;
      if (tripOverride != null) {
        final Future<void> writeFuture = tripOverride(tripId, data);
        writeFuture
            .then((_) {
              _onTripWriteOutcome?.call(
                tripId,
                FirestoreWriteStatus.acknowledged,
                null,
              );
              onWriteSettled?.call(FirestoreWriteStatus.acknowledged, null);
              completeOnce(FirestoreWriteStatus.acknowledged);
            })
            .catchError((Object e, StackTrace st) {
              _onTripWriteOutcome?.call(tripId, FirestoreWriteStatus.failed, e);
              onWriteSettled?.call(FirestoreWriteStatus.failed, e);
              completeOnce(FirestoreWriteStatus.failed);
            });
        return await completer.future.timeout(
          writeTimeout,
          onTimeout: () {
            _onTripWriteOutcome?.call(
              tripId,
              FirestoreWriteStatus.pendingOrTimedOut,
              null,
            );
            onWriteSettled?.call(FirestoreWriteStatus.pendingOrTimedOut, null);
            return FirestoreWriteStatus.pendingOrTimedOut;
          },
        );
      }

      // Enqueue sync items only when requested (e.g. from UI triggers, not from drainQueue itself)
      if (enqueueSync) {
        final syncService = OfflineSyncService();
        if (status == 'arrived' || status == 'arrived safely') {
          final arrivalMs =
              completedAt?.millisecondsSinceEpoch ??
              DateTime.now().millisecondsSinceEpoch;
          await syncService.enqueueArrival(
            tripId: tripId,
            studentUid: uid,
            clientReportedArrivalAtMs: arrivalMs,
          );
        } else if (status == 'cancelled') {
          await syncService.enqueueCancellation(
            tripId: tripId,
            studentUid: uid,
            destination: destination,
            estimatedTravelMinutes: safeMinutes,
            startedAtMs: startedAt.millisecondsSinceEpoch,
          );
        } else {
          await syncService.enqueueTripUpsert(
            tripId: tripId,
            studentUid: uid,
            destination: destination,
            estimatedTravelMinutes: safeMinutes,
            startedAtMs: startedAt.millisecondsSinceEpoch,
          );
        }
      } else if (status == 'cancelled') {
        await OfflineSyncService().purgePendingTripUpserts(tripId);
      }

      // Safe Arrival: Route status 'arrived' strictly through markTripArrived callable
      if (status == 'arrived' || status == 'arrived safely') {
        final syncService = OfflineSyncService();
        // Attempt immediate drain if online
        try {
          final fns = FirebaseEmulatorConfig.isEnabled
              ? FirebaseEmulatorConfig.functions
              : FirebaseFunctions.instanceFor(
                  region: FirebaseEmulatorConfig.functionsRegion,
                );
          await syncService.drainQueue(firebaseService: this, functions: fns);
          _onTripWriteOutcome?.call(
            tripId,
            FirestoreWriteStatus.acknowledged,
            null,
          );
          onWriteSettled?.call(FirestoreWriteStatus.acknowledged, null);
          return FirestoreWriteStatus.acknowledged;
        } catch (e, st) {
          developer.log(
            'OfflineSyncService drain queued arrival for $tripId',
            error: e,
            stackTrace: st,
          );
          _onTripWriteOutcome?.call(
            tripId,
            FirestoreWriteStatus.pendingOrTimedOut,
            e,
          );
          onWriteSettled?.call(FirestoreWriteStatus.pendingOrTimedOut, e);
          return FirestoreWriteStatus.pendingOrTimedOut;
        }
      }

      final FirebaseFirestore targetFirestore = firestore!;
      Future<void> performWrite() async {
        final docRef = targetFirestore.collection('trips').doc(tripId);
        if (enqueueSync) {
          // Direct UI write: check if document exists to separate create vs update
          final snap = await docRef.get();
          if (snap.exists && snap.data() != null) {
            final snapData = snap.data()!;
            final existingStatus =
                (snapData['status'] as String? ?? '').trim().toLowerCase();
            const terminalStatuses = {
              'arrived',
              'cancelled',
              'completed',
              'expired',
            };
            final requestedStatus = status.trim().toLowerCase();
            if (terminalStatuses.contains(existingStatus) &&
                !terminalStatuses.contains(requestedStatus)) {
              developer.log(
                'FirebaseService: Write blocked overwriting terminal status ($existingStatus) with $status for trip $tripId.',
              );
              return;
            }
            final updateData = <String, dynamic>{
              'estimatedTravelMinutes': safeMinutes,
              'status': status,
              'updatedAt': FieldValue.serverTimestamp(),
              if (expectedArrivalAt != null)
                'expectedArrivalAt': Timestamp.fromDate(expectedArrivalAt),
              if (completedAt != null)
                'completedAt': Timestamp.fromDate(completedAt),
              if (startLat != null) 'startLocationLat': startLat,
              if (startLng != null) 'startLocationLng': startLng,
              if (wasExtended != null) 'wasExtended': wasExtended,
            };
            await docRef.update(updateData);
          } else {
            await docRef.set(data, SetOptions(merge: true));
          }
        } else {
          // Background queue drain write: use runTransaction to check terminal status
          await targetFirestore.runTransaction((transaction) async {
            final snapshot = await transaction.get(docRef);
            if (snapshot.exists && snapshot.data() != null) {
              final snapData = snapshot.data()!;
              final existingStatus =
                  (snapData['status'] as String? ?? '')
                      .trim()
                      .toLowerCase();
              const terminalStatuses = {
                'arrived',
                'cancelled',
                'completed',
                'expired',
              };
              final requestedStatus = status.trim().toLowerCase();
              if (terminalStatuses.contains(existingStatus) &&
                  !terminalStatuses.contains(requestedStatus)) {
                developer.log(
                  'FirebaseService: Transaction blocked overwriting terminal status ($existingStatus) with $status for trip $tripId.',
                );
                return;
              }
              final updateData = <String, dynamic>{
                'estimatedTravelMinutes': safeMinutes,
                'status': status,
                'updatedAt': FieldValue.serverTimestamp(),
                if (expectedArrivalAt != null)
                  'expectedArrivalAt': Timestamp.fromDate(expectedArrivalAt),
                if (completedAt != null)
                  'completedAt': Timestamp.fromDate(completedAt),
                if (startLat != null) 'startLocationLat': startLat,
                if (startLng != null) 'startLocationLng': startLng,
                if (wasExtended != null) 'wasExtended': wasExtended,
              };
              transaction.update(docRef, updateData);
            } else {
              transaction.set(docRef, data, SetOptions(merge: true));
            }
          });
        }
      }

      final Future<void> writeFuture = performWrite();

      // Attach handlers directly to the actual Firestore write Future so delayed
      // server acknowledgment or rejection is observed without unhandled errors.
      writeFuture
          .then((_) async {
            if (enqueueSync && status == 'active') {
              await OfflineSyncService().purgePendingTripUpserts(tripId);
            }
            developer.log(
              'FirebaseService: Saved/Updated trip $tripId ($status).',
            );
            _onTripWriteOutcome?.call(
              tripId,
              FirestoreWriteStatus.acknowledged,
              null,
            );
            onWriteSettled?.call(FirestoreWriteStatus.acknowledged, null);
            completeOnce(FirestoreWriteStatus.acknowledged);
          })
          .catchError((Object e, StackTrace st) {
            debugPrint(
              '[LisKo-Firebase-Error] Failed to save trip $tripId ($status): $e',
            );
            developer.log(
              'FirebaseService: Failed to save trip. Error: $e',
              error: e,
              stackTrace: st,
            );
            _onTripWriteOutcome?.call(tripId, FirestoreWriteStatus.failed, e);
            onWriteSettled?.call(FirestoreWriteStatus.failed, e);
            completeOnce(FirestoreWriteStatus.failed);
          });

      return await completer.future.timeout(
        writeTimeout,
        onTimeout: () {
          developer.log(
            'FirebaseService: Trip $tripId ($status) write wait reached ${writeTimeout.inMilliseconds}ms ceiling; write remains queued/pending offline.',
          );
          _onTripWriteOutcome?.call(
            tripId,
            FirestoreWriteStatus.pendingOrTimedOut,
            null,
          );
          completeOnce(FirestoreWriteStatus.pendingOrTimedOut);
          return FirestoreWriteStatus.pendingOrTimedOut;
        },
      );
    } catch (e, st) {
      debugPrint(
        '[LisKo-Firebase-Error] Failed to save trip $tripId ($status): $e',
      );
      developer.log(
        'FirebaseService: Failed to save trip. Error: $e',
        error: e,
        stackTrace: st,
      );
      _onTripWriteOutcome?.call(tripId, FirestoreWriteStatus.failed, e);
      onWriteSettled?.call(FirestoreWriteStatus.failed, e);
      return FirestoreWriteStatus.failed;
    }
  }

  /// Captures the immutable, client-supplied payload before SMS dispatch.
  Future<EmergencyEventRequest> buildEmergencyEventRequest({
    required String eventId,
    required String deviceId,
    required String tripId,
    double? latitude,
    double? longitude,
    required String emergencyType,
    required int triggeredAtMs,
  }) async {
    final installationId = _installationIdOverride != null
        ? await _installationIdOverride()
        : await const LocalStorageService().getOrCreateInstallationId();
    return EmergencyEventRequest(
      eventId: eventId,
      installationId: installationId,
      deviceId: deviceId,
      tripId: tripId,
      latitude: latitude,
      longitude: longitude,
      emergencyType: emergencyType,
      triggeredAtMs: triggeredAtMs,
    );
  }

  /// Returns `true` when [recordEmergencyEvent] should invoke the live
  /// `FirebaseEmulatorConfig.functions.httpsCallable('recordEmergencyEvent')`
  /// path (production/emulator singleton outside Flutter test bindings).
  /// Backward compatibility for legacy caller paths.
  Future<void> logEmergencyEvent({
    required String eventId,
    required String deviceId,
    required String tripId,
    required double latitude,
    required double longitude,
    required String emergencyType,
  }) async {
    try {
      final request = await buildEmergencyEventRequest(
        eventId: eventId,
        deviceId: deviceId,
        tripId: tripId,
        latitude: latitude,
        longitude: longitude,
        emergencyType: emergencyType,
        triggeredAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      await recordEmergencyEvent(request);
    } catch (e) {
      developer.log('FirebaseService: logEmergencyEvent fallback error: $e');
    }
  }

  @visibleForTesting
  bool shouldUseLiveEmergencyCallable({bool? isTestEnvironmentOverride}) {
    final isTestEnv = isTestEnvironmentOverride ?? _isTestEnvironment;
    return _emergencyCallableOverride == null && _useTestStub && !isTestEnv;
  }

  /// Records the immutable event via the trusted callable and returns a receipt
  /// only after validating the server response.
  Future<EmergencyEventRecordingOutcome> recordEmergencyEvent(
    EmergencyEventRequest request, {
    Duration authTimeout = const Duration(seconds: 8),
    Duration callTimeout = const Duration(seconds: 10),
    @visibleForTesting bool? isTestEnvironmentOverride,
    @visibleForTesting
    Future<Object?> Function(
      String callableName,
      Map<String, dynamic> payload,
      Duration callTimeout,
    )?
    liveCallableInvokerOverride,
  }) async {
    debugPrint(
      '[FirebaseService] recordEmergencyEvent start: '
      'eventId=${request.eventId}, type=${request.emergencyType}',
    );
    try {
      if (_emergencyCallableOverride == null && !_isTestEnvironment) {
        await FirebaseEmulatorConfig.configureIfEnabled();
        if (!FirebaseEmulatorConfig.isEnabled) {
          await FirebaseAppCheckConfig.activateIfSupported().timeout(
            callTimeout,
          );
        }
      }

      final uid = await ensureAnonymousAuth(timeout: authTimeout);
      if (uid == null || uid.isEmpty) {
        debugPrint(
          '[FirebaseService] recordEmergencyEvent early-return: uid is null/empty',
        );
        throw StateError(
          'Authentication is unavailable for emergency event recording.',
        );
      }
      final shortUid = uid.length > 8
          ? '${uid.substring(0, 4)}...${uid.substring(uid.length - 4)}'
          : '***';
      debugPrint(
        '[FirebaseService] recordEmergencyEvent authenticated uid=$shortUid',
      );

      final Map<String, dynamic> payload = request.toCallablePayload();
      final Object? responseData;
      if (_emergencyCallableOverride != null) {
        responseData = await _emergencyCallableOverride(
          'recordEmergencyEvent',
          payload,
        ).timeout(callTimeout);
      } else {
        if (!shouldUseLiveEmergencyCallable(
          isTestEnvironmentOverride: isTestEnvironmentOverride,
        )) {
          throw StateError(
            'No emergency callable is configured for this test service.',
          );
        }
        if (liveCallableInvokerOverride != null) {
          responseData = await liveCallableInvokerOverride(
            'recordEmergencyEvent',
            payload,
            callTimeout,
          ).timeout(callTimeout);
        } else {
          final firestore = _firestore ?? FirebaseFirestore.instance;

          // Ensure `students/{uid}` exists before the atomic SOS transaction.
          // Firestore Rules require `activeEmergencyCaseIds.size() == 0` when
          // creating a new student document (`allow create`), whereas appending
          // a case ID uses `allow update` (branch 2). Initializing an empty
          // student profile first preserves strict security Rules and ensures
          // the subsequent SOS transaction is fully atomic with zero partial
          // emergency writes.
          final preStudentRef = firestore.collection('students').doc(uid);
          final preStudentSnap = await preStudentRef.get().timeout(callTimeout);
          if (!preStudentSnap.exists) {
            const storage = LocalStorageService();
            final cachedName = await storage.readCachedStudentFullName();
            final validName =
                (cachedName != null && cachedName.trim().length >= 2)
                ? cachedName.trim()
                : 'Student User';
            await preStudentRef.set(<String, dynamic>{
              'studentUid': uid,
              'fullName': validName,
              'campus': 'PUP Santa Maria',
              'activeParentUids': <String>[],
              'activeEmergencyCaseIds': <String>[],
              'createdAt': FieldValue.serverTimestamp(),
              'updatedAt': FieldValue.serverTimestamp(),
            }).timeout(callTimeout);
          }

          final Map<String, dynamic> resultData = await firestore.runTransaction<Map<String, dynamic>>((tx) async {
            final eventRef = firestore
                .collection('emergency_events')
                .doc(request.eventId);
            final eventSnap = await tx.get(eventRef);

            final eventCaseRef = firestore
                .collection('emergency_cases')
                .doc(request.eventId);
            final eventCaseSnap = await tx.get(eventCaseRef);

            final studentRef = firestore.collection('students').doc(uid);
            final studentSnap = await tx.get(studentRef);

            String? activeUnresolvedCaseId;
            DocumentReference<Map<String, dynamic>>? activeUnresolvedCaseRef;
            DocumentSnapshot<Map<String, dynamic>>? activeUnresolvedCaseSnap;

            final List<String> staleCaseIds = [];
            if (studentSnap.exists && studentSnap.data() != null) {
              final data = studentSnap.data()!;
              final activeCaseIds = data['activeEmergencyCaseIds'];
              if (activeCaseIds is List && activeCaseIds.isNotEmpty) {
                for (final caseId in activeCaseIds.whereType<String>()) {
                  final caseRef = (caseId == request.eventId)
                      ? eventCaseRef
                      : firestore.collection('emergency_cases').doc(caseId);
                  final caseSnap = (caseId == request.eventId)
                      ? eventCaseSnap
                      : await tx.get(caseRef);

                  if (caseSnap.exists && caseSnap.data() != null) {
                    final caseData = caseSnap.data()!;
                    final caseStatus = caseData['status'] as String?;
                    final caseStudentUid = caseData['studentUid'] as String?;
                    final caseTripId = caseData['tripId'] as String?;
                    final caseEmergencyType = caseData['emergencyType'] as String?;

                    if (caseStatus != 'resolved') {
                      if (caseStudentUid == uid &&
                          caseTripId == request.tripId &&
                          caseEmergencyType == request.emergencyType) {
                        activeUnresolvedCaseId = caseId;
                        activeUnresolvedCaseRef = caseRef;
                        activeUnresolvedCaseSnap = caseSnap;
                        break;
                      }
                    }
                  } else {
                    staleCaseIds.add(caseId);
                  }
                }
              }
            }

            // Pre-read associated case snapshot if eventSnap already exists with a different caseId
            final String? preExistingCaseId = eventSnap.exists
                ? (eventSnap.data()?['caseId'] as String?)
                : null;
            final DocumentSnapshot<Map<String, dynamic>>? preExistingCaseSnap =
                (preExistingCaseId != null && preExistingCaseId != request.eventId)
                    ? await tx.get(firestore.collection('emergency_cases').doc(preExistingCaseId))
                    : null;

            // IDEMPOTENCY GUARD: If event was already recorded (e.g. offline queue retry)
            if (eventSnap.exists) {
              final String targetCaseId = preExistingCaseId ??
                  activeUnresolvedCaseId ??
                  request.eventId;
              final DocumentSnapshot<Map<String, dynamic>>? targetCaseSnap =
                  (targetCaseId == request.eventId)
                      ? eventCaseSnap
                      : (preExistingCaseSnap ?? activeUnresolvedCaseSnap);

              final String targetStatus =
                  (targetCaseSnap != null && targetCaseSnap.exists && targetCaseSnap.data() != null)
                      ? ((targetCaseSnap.data()!['status'] as String?) ?? 'resolved')
                      : 'resolved';

              return <String, dynamic>{
                'eventId': request.eventId,
                'caseId': targetCaseId,
                'status': targetStatus,
              };
            }

            final String resolvedCaseId = activeUnresolvedCaseId ?? request.eventId;

            // WRITE PHASE (Strictly after ALL transaction reads above)

            // Always record the raw trigger event in emergency_events/{eventId} with caseId association
            tx.set(eventRef, <String, dynamic>{
              'userId': uid,
              'tripId': request.tripId,
              'emergencyType': request.emergencyType,
              'triggeredAt': FieldValue.serverTimestamp(),
              'status': 'active',
              'caseId': resolvedCaseId,
              if (request.latitude != null) 'latitude': request.latitude,
              if (request.longitude != null) 'longitude': request.longitude,
            });

            final String finalCaseId;
            final String finalStatus;

            if (activeUnresolvedCaseId != null && activeUnresolvedCaseSnap != null && activeUnresolvedCaseRef != null) {
              // REUSE EXISTING UNRESOLVED CASE: Update location, repeatCount, lastRepeatedAt & lastEventId
              finalCaseId = activeUnresolvedCaseId;
              finalStatus = (activeUnresolvedCaseSnap.data()!['status'] as String?) ?? 'new';
              final currentCount = activeUnresolvedCaseSnap.data()!['repeatCount'] is int
                  ? activeUnresolvedCaseSnap.data()!['repeatCount'] as int
                  : 1;

              tx.update(activeUnresolvedCaseRef, <String, dynamic>{
                'updatedAt': FieldValue.serverTimestamp(),
                'lastRepeatedAt': FieldValue.serverTimestamp(),
                'repeatCount': currentCount + 1,
                'lastEventId': request.eventId,
                if (request.latitude != null) 'latitude': request.latitude,
                if (request.longitude != null) 'longitude': request.longitude,
              });

              // Do NOT write `activeParentUids` or strip `activeEmergencyCaseIds`
              // on repeat SOS: `students` update rules strictly forbid adding a
              // missing `activeParentUids` field or removing unresolved IDs.
              tx.set(studentRef, <String, dynamic>{
                'updatedAt': FieldValue.serverTimestamp(),
              }, SetOptions(merge: true));
            } else {
              // FIRST SOS / NEW CASE AFTER RESOLUTION: Create new case doc
              finalCaseId = request.eventId;
              finalStatus = 'new';

              final caseRef = firestore
                  .collection('emergency_cases')
                  .doc(finalCaseId);

              tx.set(caseRef, <String, dynamic>{
                'eventId': request.eventId,
                'caseId': finalCaseId,
                'studentUid': uid,
                'tripId': request.tripId,
                'emergencyType': request.emergencyType,
                'triggeredAt': FieldValue.serverTimestamp(),
                'status': 'new',
                'createdAt': FieldValue.serverTimestamp(),
                'updatedAt': FieldValue.serverTimestamp(),
                'repeatCount': 1,
                'lastEventId': request.eventId,
                if (request.latitude != null) 'latitude': request.latitude,
                if (request.longitude != null) 'longitude': request.longitude,
              });

              final currentList = (studentSnap.data()?['activeEmergencyCaseIds'] as List?)?.whereType<String>().toList() ?? <String>[];
              final updatedList = List<String>.from(currentList);
              if (!updatedList.contains(finalCaseId)) {
                updatedList.add(finalCaseId);
              }

              if (studentSnap.exists) {
                // Only write `activeEmergencyCaseIds` and `updatedAt` so
                // `diff(resource.data).affectedKeys()` strictly satisfies
                // `hasOnly(['activeEmergencyCaseIds', 'updatedAt'])` even when
                // an unlinked Student doc does not yet have `activeParentUids`.
                tx.set(studentRef, <String, dynamic>{
                  'activeEmergencyCaseIds': updatedList,
                  'updatedAt': FieldValue.serverTimestamp(),
                }, SetOptions(merge: true));
              } else {
                const storage = LocalStorageService();
                final cachedName = await storage.readCachedStudentFullName();
                final validName = (cachedName != null && cachedName.trim().length >= 2)
                    ? cachedName.trim()
                    : 'Student User';
                tx.set(studentRef, <String, dynamic>{
                  'studentUid': uid,
                  'fullName': validName,
                  'campus': 'PUP Santa Maria',
                  'activeParentUids': <String>[],
                  'activeEmergencyCaseIds': updatedList,
                  'createdAt': FieldValue.serverTimestamp(),
                  'updatedAt': FieldValue.serverTimestamp(),
                });
              }
            }

            return <String, dynamic>{
              'eventId': request.eventId,
              'caseId': finalCaseId,
              'status': finalStatus,
            };
          }).timeout(callTimeout);

          responseData = resultData;
        }
      }

      final receipt = EmergencyEventReceipt.fromCallableData(
        responseData,
        request: request,
        expectedStudentUid: uid,
      );
      return EmergencyEventRecordingOutcome.recorded(receipt);
    } catch (error, stackTrace) {
      debugPrint(
        '[FirebaseService] recordEmergencyEvent FAILED for ${request.eventId}: $error',
      );
      developer.log(
        'FirebaseService: Trusted emergency event recording failed for ${request.eventId}.',
        error: error,
        stackTrace: stackTrace,
      );
      return EmergencyEventRecordingOutcome.failed(error, stackTrace);
    }
  }

  String _generateSecureRandomHex(int bytes) {
    final random = Random.secure();
    final values = List<int>.generate(bytes, (_) => random.nextInt(256));
    return values
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
  }

  /// Creates a single-use authenticated deletion verification reference document in '/deletion_verifications/{refId}'.
  /// Uses CSPRNG (Random.secure()) with 128 bits of unpredictable entropy.
  /// Returns the generated reference string (e.g. 'REF-3F05B702050BEC13FC1A73CBC55A3CE0'), or null if creation fails.
  Future<String?> createDeletionVerificationReference() async {
    final firestore = _firestore;
    if (firestore == null) return null;

    try {
      final uid = await ensureAnonymousAuth();
      if (uid == null || uid.isEmpty) {
        developer.log(
          'FirebaseService: Skipping createDeletionVerificationReference because authenticated UID is null or empty.',
        );
        return null;
      }

      final now = DateTime.now();
      final randomHex = _generateSecureRandomHex(
        16,
      ); // 16 bytes = 128 bits entropy
      final refId = 'REF-$randomHex';
      final expiresAt = now.add(const Duration(hours: 24));

      await firestore.collection('deletion_verifications').doc(refId).set({
        'userId': uid,
        'referenceId': refId,
        'createdAt': FieldValue.serverTimestamp(),
        'expiresAt': Timestamp.fromDate(expiresAt),
        'status': 'pending',
      });

      developer.log(
        'FirebaseService: Successfully created deletion verification reference: $refId.',
      );
      return refId;
    } catch (e, st) {
      debugPrint(
        '[LisKo-Firebase-Error] Failed to create deletion verification reference: $e',
      );
      developer.log(
        'FirebaseService: Failed to create deletion verification reference. Error: $e',
        error: e,
        stackTrace: st,
      );
      return null;
    }
  }
}
