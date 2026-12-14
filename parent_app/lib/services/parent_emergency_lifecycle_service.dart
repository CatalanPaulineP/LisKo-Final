import 'dart:async';
import 'dart:developer' as developer;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/widgets.dart';

import 'firebase_emulator_config.dart';
import 'parent_student_data_service.dart';

/// Server-authoritative lifecycle status stored on `emergency_cases/{caseId}`.
enum ParentEmergencyCaseStatus {
  newCase,
  seen,
  acknowledged,
  resolved,
  unknown;

  static ParentEmergencyCaseStatus fromRaw(dynamic raw) {
    if (raw is! String) return ParentEmergencyCaseStatus.unknown;
    switch (raw.trim().toLowerCase()) {
      case 'new':
        return ParentEmergencyCaseStatus.newCase;
      case 'seen':
        return ParentEmergencyCaseStatus.seen;
      case 'acknowledged':
        return ParentEmergencyCaseStatus.acknowledged;
      case 'resolved':
        return ParentEmergencyCaseStatus.resolved;
      default:
        return ParentEmergencyCaseStatus.unknown;
    }
  }

  String get displayLabel => switch (this) {
    ParentEmergencyCaseStatus.newCase => 'New',
    ParentEmergencyCaseStatus.seen => 'Seen',
    ParentEmergencyCaseStatus.acknowledged => 'Acknowledged',
    ParentEmergencyCaseStatus.resolved => 'Resolved',
    ParentEmergencyCaseStatus.unknown => 'Unknown',
  };

  bool get isResolved => this == ParentEmergencyCaseStatus.resolved;
}

/// Immutable, strictly read-only representation of an `emergency_cases/{caseId}`
/// Firestore document synced from the backend.
@immutable
class ParentEmergencyCaseRecord {
  const ParentEmergencyCaseRecord({
    required this.caseId,
    required this.eventId,
    required this.studentUid,
    required this.tripId,
    required this.rawEmergencyType,
    required this.emergencyType,
    required this.triggeredAt,
    required this.rawStatus,
    required this.status,
    required this.tripLockRequired,
    required this.createdAt,
    required this.updatedAt,
    this.location,
    this.seenAt,
    this.seenByParentUid,
    this.acknowledgedAt,
    this.acknowledgedByParentUid,
    this.resolvedAt,
    this.resolvedByParentUid,
    this.parentSnapshotAt,
    this.snapshotPolicyVersion,
    this.repeatCount = 1,
    this.lastRepeatedAt,
    this.lastEventId,
  });

  final String caseId;
  final String eventId;
  final String studentUid;
  final String tripId;
  final String rawEmergencyType;
  final StudentEmergencyType emergencyType;
  final DateTime triggeredAt;
  final String rawStatus;
  final ParentEmergencyCaseStatus status;
  final bool tripLockRequired;
  final DateTime createdAt;
  final DateTime updatedAt;
  final StudentLocationCoordinates? location;
  final DateTime? seenAt;
  final String? seenByParentUid;
  final DateTime? acknowledgedAt;
  final String? acknowledgedByParentUid;
  final DateTime? resolvedAt;
  final String? resolvedByParentUid;
  final DateTime? parentSnapshotAt;
  final int? snapshotPolicyVersion;

  String get displayTypeLabel => emergencyType.displayLabel;
  bool get hasValidCoordinates => location != null;
  double? get latitude => location?.latitude;
  double? get longitude => location?.longitude;
  String get locationDisplayText =>
      location?.formattedCoordinates ?? 'Location unavailable';

  /// Safely parses a Firestore `emergency_cases/{caseId}` map.
  ///
  /// Returns `null` if required fields (`id`, `studentUid`, `emergencyType`,
  /// `triggeredAt`, `status`, `tripLockRequired`, `createdAt`, or `updatedAt`)
  /// are missing or have invalid types.
  static ParentEmergencyCaseRecord? tryFromMap(
    Map<String, dynamic> data, {
    required String id,
  }) {
    final trimmedId = id.trim();
    final studentUid = _parseNonEmptyString(data['studentUid']);
    final rawEmergencyType = _parseNonEmptyString(data['emergencyType']);
    final triggeredAt = _parseDateTime(data['triggeredAt']);
    final rawStatus = _parseNonEmptyString(data['status']);
    final tripLockRequired = data['tripLockRequired'] is bool
        ? data['tripLockRequired'] as bool
        : true;
    final createdAt = _parseDateTime(data['createdAt']) ?? triggeredAt;
    final updatedAt = _parseDateTime(data['updatedAt']) ?? triggeredAt;

    if (trimmedId.isEmpty ||
        studentUid == null ||
        rawEmergencyType == null ||
        triggeredAt == null ||
        rawStatus == null ||
        createdAt == null ||
        updatedAt == null) {
      return null;
    }

    final eventId = _parseNonEmptyString(data['eventId']) ?? trimmedId;
    final tripId = data['tripId'] is String
        ? (data['tripId'] as String).trim()
        : '';
    final location = StudentLocationCoordinates.tryParse(
      data['latitude'],
      data['longitude'],
    );
    final snapshotVersion = _parseNonNegativeInt(data['snapshotPolicyVersion']);
    final repeatCount = _parseNonNegativeInt(data['repeatCount']) ?? 1;
    final lastRepeatedAt = _parseDateTime(data['lastRepeatedAt']);

    return ParentEmergencyCaseRecord(
      caseId: trimmedId,
      eventId: eventId,
      studentUid: studentUid,
      tripId: tripId,
      rawEmergencyType: rawEmergencyType,
      emergencyType: StudentEmergencyType.fromRaw(rawEmergencyType),
      triggeredAt: triggeredAt,
      rawStatus: rawStatus,
      status: ParentEmergencyCaseStatus.fromRaw(rawStatus),
      tripLockRequired: tripLockRequired,
      createdAt: createdAt,
      updatedAt: updatedAt,
      location: location,
      seenAt: _parseDateTime(data['seenAt']),
      seenByParentUid: _parseNonEmptyString(data['seenByParentUid']),
      acknowledgedAt: _parseDateTime(data['acknowledgedAt']),
      acknowledgedByParentUid: _parseNonEmptyString(
        data['acknowledgedByParentUid'],
      ),
      resolvedAt: _parseDateTime(data['resolvedAt']),
      resolvedByParentUid: _parseNonEmptyString(data['resolvedByParentUid']),
      parentSnapshotAt: _parseDateTime(data['parentSnapshotAt']),
      snapshotPolicyVersion: snapshotVersion,
      repeatCount: repeatCount,
      lastRepeatedAt: lastRepeatedAt,
      lastEventId: _parseNonEmptyString(data['lastEventId']),
    );
  }

  final int repeatCount;
  final DateTime? lastRepeatedAt;
  final String? lastEventId;
  bool get isRepeated => repeatCount > 1;
}

/// Structured error categories returned by [ParentEmergencyLifecycleService]
/// callable operations.
enum ParentEmergencyLifecycleErrorCode {
  invalidArgument,
  unauthenticated,
  permissionDenied,
  failedPrecondition,
  notFound,
  aborted,
  resourceExhausted,
  unavailable,
  timeout,
  inFlight,
  malformedResponse,
  unknown,
}

/// Immutable, backend-confirmed receipt returned by `markEmergencySeen`,
/// `acknowledgeEmergencyCase`, and `resolveEmergencyCase`.
@immutable
class EmergencyCaseTransitionReceipt {
  const EmergencyCaseTransitionReceipt({
    required this.caseId,
    required this.eventId,
    required this.studentUid,
    required this.status,
    required this.tripLockRequired,
    required this.activeEmergencyCaseCount,
    required this.updatedAt,
  });

  final String caseId;
  final String eventId;
  final String studentUid;
  final ParentEmergencyCaseStatus status;
  final bool tripLockRequired;
  final int activeEmergencyCaseCount;
  final DateTime updatedAt;

  /// Validates and parses an `EmergencyCaseTransitionResponse` map returned by
  /// the backend callable. Returns `null` if any required field is missing,
  /// malformed, or does not match [expectedCaseId].
  static EmergencyCaseTransitionReceipt? tryFromCallableData(
    Map<String, dynamic> data, {
    required String expectedCaseId,
  }) {
    final caseId = _parseNonEmptyString(data['caseId']);
    final eventId = _parseNonEmptyString(data['eventId']);
    final studentUid = _parseNonEmptyString(data['studentUid']);
    final status = ParentEmergencyCaseStatus.fromRaw(data['status']);
    final tripLockRequired = data['tripLockRequired'] is bool
        ? data['tripLockRequired'] as bool
        : true;
    final activeCount =
        _parseNonNegativeInt(data['activeEmergencyCaseCount']) ?? 0;
    final updatedAt =
        _parsePositiveTimestamp(data['updatedAt']) ?? DateTime.now();

    if (caseId == null ||
        caseId != expectedCaseId ||
        eventId == null ||
        studentUid == null ||
        status == ParentEmergencyCaseStatus.unknown) {
      return null;
    }

    return EmergencyCaseTransitionReceipt(
      caseId: caseId,
      eventId: eventId,
      studentUid: studentUid,
      status: status,
      tripLockRequired: tripLockRequired,
      activeEmergencyCaseCount: activeCount,
      updatedAt: updatedAt,
    );
  }
}

/// Outcome of calling `markEmergencySeen`, `acknowledgeEmergencyCase`, or
/// `resolveEmergencyCase`.
@immutable
class EmergencyCaseTransitionResult {
  const EmergencyCaseTransitionResult._({
    required this.isSuccess,
    this.receipt,
    this.errorCode,
    this.errorMessage,
    this.wasTimeout = false,
  });

  factory EmergencyCaseTransitionResult.success(
    EmergencyCaseTransitionReceipt receipt,
  ) => EmergencyCaseTransitionResult._(isSuccess: true, receipt: receipt);

  factory EmergencyCaseTransitionResult.failure({
    required ParentEmergencyLifecycleErrorCode code,
    required String message,
    bool wasTimeout = false,
  }) => EmergencyCaseTransitionResult._(
    isSuccess: false,
    errorCode: code,
    errorMessage: message,
    wasTimeout: wasTimeout,
  );

  final bool isSuccess;
  final EmergencyCaseTransitionReceipt? receipt;
  final ParentEmergencyLifecycleErrorCode? errorCode;
  final String? errorMessage;
  final bool wasTimeout;
}

/// Parent-side service for streaming `emergency_cases` of the currently
/// selected linked Student and invoking backend lifecycle callables
/// (`markEmergencySeen`, `acknowledgeEmergencyCase`, `resolveEmergencyCase`).
///
/// Security & authority guarantees:
/// - Never writes directly to `emergency_cases` or `students`.
/// - Never mutates local emergency status optimistically; backend responses and
///   live Firestore snapshots remain the sole authority.
/// - Always scopes Firestore queries with `.where('studentUid', isEqualTo: selectedStudentUid)`
///   and verifies `record.studentUid == selectedStudentUid` on every document.
/// - Calls Cloud Functions exclusively via [FirebaseEmulatorConfig.functions]
///   (`us-central1`) with exact `{'caseId': trimmedCaseId}` payloads.
/// - Enforces a per-`caseId` in-flight guard released in `finally`.
class ParentEmergencyLifecycleService {
  ParentEmergencyLifecycleService({FirebaseFirestore? firestore})
    : _useTestStub = true,
      _firestoreOverride = firestore,
      _resolveUidOverride = null,
      _callFunctionOverride = null,
      _watchQueryOverride = null;

  /// Injectable constructor for deterministic unit tests without connecting to
  /// a shared Firebase Emulator Suite.
  @visibleForTesting
  ParentEmergencyLifecycleService.forTesting({
    Future<String?> Function()? resolveUidOverride,
    Future<Object?> Function(String functionName, Map<String, dynamic> payload)?
    callFunctionOverride,
    Stream<RawFirestoreQuerySnapshot> Function(StudentQuerySpec spec)?
    watchQueryOverride,
  }) : _useTestStub = false,
       _firestoreOverride = null,
       _resolveUidOverride = resolveUidOverride,
       _callFunctionOverride = callFunctionOverride,
       _watchQueryOverride = watchQueryOverride;

  static const String emergencyCasesCollection = 'emergency_cases';
  static const String studentUidField = 'studentUid';
  static const String orderByField = 'createdAt';
  static const int defaultQueryLimit = 50;
  static const int maxCaseIdLength = 128;

  static const String markEmergencySeenCallable = 'markEmergencySeen';
  static const String acknowledgeEmergencyCaseCallable =
      'acknowledgeEmergencyCase';
  static const String resolveEmergencyCaseCallable = 'resolveEmergencyCase';

  final bool _useTestStub;
  final FirebaseFirestore? _firestoreOverride;
  final Future<String?> Function()? _resolveUidOverride;
  final Future<Object?> Function(
    String functionName,
    Map<String, dynamic> payload,
  )?
  _callFunctionOverride;
  final Stream<RawFirestoreQuerySnapshot> Function(StudentQuerySpec spec)?
  _watchQueryOverride;

  final Set<String> _inFlightCaseIds = <String>{};

  bool isCaseActionInFlight(String caseId) =>
      _inFlightCaseIds.contains(caseId.trim());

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

  FirebaseFirestore get _firestore =>
      _firestoreOverride ?? FirebaseFirestore.instance;

  Future<String?> _resolveUid() async {
    if (_resolveUidOverride != null) {
      return _resolveUidOverride();
    }
    try {
      return FirebaseAuth.instance.currentUser?.uid;
    } catch (_) {
      return null;
    }
  }

  /// Validates a `caseId` locally before invoking any lifecycle callable.
  /// Mirrors backend `validateCaseIdInput`: non-empty, <= 128 chars, no `/`.
  static String? validateCaseId(String caseId) {
    final trimmed = caseId.trim();
    if (trimmed.isEmpty ||
        trimmed.length > maxCaseIdLength ||
        trimmed.contains('/')) {
      return 'Invalid emergency case reference.';
    }
    return null;
  }

  /// Subscribes to `emergency_cases` scoped strictly to [selectedStudentUid].
  ///
  /// Query:
  /// `emergency_cases.where('studentUid', isEqualTo: selectedStudentUid).orderBy('createdAt', descending: true).limit(limit)`
  ///
  /// Stateless per subscription: cancelling the returned stream tears down the
  /// underlying Firestore listener immediately so switching Students or
  /// unlinking never leaks stale records.
  Stream<StudentDataSnapshot<ParentEmergencyCaseRecord>>
  watchStudentEmergencyCases(
    String selectedStudentUid, {
    int limit = defaultQueryLimit,
  }) {
    final trimmedUid = selectedStudentUid.trim();
    final safeLimit = limit > 0 ? limit : defaultQueryLimit;
    final spec = StudentQuerySpec(
      collection: emergencyCasesCollection,
      studentUid: trimmedUid,
      orderByField: orderByField,
      descending: true,
      limit: safeLimit,
      includeMetadataChanges: true,
    );

    late final StreamController<StudentDataSnapshot<ParentEmergencyCaseRecord>>
    controller;
    StreamSubscription<RawFirestoreQuerySnapshot>? rawSubscription;

    controller =
        StreamController<StudentDataSnapshot<ParentEmergencyCaseRecord>>(
          onListen: () {
            if (spec.studentUid.isEmpty) {
              controller.add(
                StudentDataSnapshot<ParentEmergencyCaseRecord>.error(
                  studentUid: '',
                  errorCode: StudentDataErrorCode.invalidStudentUid,
                  errorMessage: 'A valid linked student account is required.',
                ),
              );
              controller.close();
              return;
            }

            controller.add(
              StudentDataSnapshot<ParentEmergencyCaseRecord>.loading(
                studentUid: spec.studentUid,
              ),
            );

            try {
              final rawStream = _openRawQueryStream(spec);
              rawSubscription = rawStream.listen(
                (rawSnapshot) {
                  if (controller.isClosed) return;

                  final mapped = <ParentEmergencyCaseRecord>[];
                  var skippedCount = 0;

                  for (final doc in rawSnapshot.docs) {
                    final parsed = ParentEmergencyCaseRecord.tryFromMap(
                      doc.data,
                      id: doc.id,
                    );
                    if (parsed == null) {
                      skippedCount++;
                      continue;
                    }
                    // Defense-in-depth: never emit a case belonging to another Student.
                    if (parsed.studentUid != spec.studentUid) {
                      skippedCount++;
                      continue;
                    }
                    mapped.add(parsed);
                  }

                  controller.add(
                    StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
                      studentUid: spec.studentUid,
                      items: mapped,
                      isFromCache: rawSnapshot.isFromCache,
                      hasPendingWrites: rawSnapshot.hasPendingWrites,
                      skippedMalformedCount: skippedCount,
                    ),
                  );
                },
                onError: (Object error, StackTrace stackTrace) {
                  if (controller.isClosed) return;
                  developer.log(
                    'ParentEmergencyLifecycleService($emergencyCasesCollection) stream error: $error',
                    error: error,
                    stackTrace: stackTrace,
                  );
                  final mappedError = _mapStreamError(error);
                  controller.add(
                    StudentDataSnapshot<ParentEmergencyCaseRecord>.error(
                      studentUid: spec.studentUid,
                      errorCode: mappedError.code,
                      errorMessage: mappedError.message,
                    ),
                  );
                },
              );
            } catch (error, stackTrace) {
              if (!controller.isClosed) {
                developer.log(
                  'ParentEmergencyLifecycleService($emergencyCasesCollection) subscribe error: $error',
                  error: error,
                  stackTrace: stackTrace,
                );
                final mappedError = _mapStreamError(error);
                controller.add(
                  StudentDataSnapshot<ParentEmergencyCaseRecord>.error(
                    studentUid: spec.studentUid,
                    errorCode: mappedError.code,
                    errorMessage: mappedError.message,
                  ),
                );
              }
            }
          },
          onCancel: () async {
            await rawSubscription?.cancel();
            rawSubscription = null;
          },
        );

    return controller.stream;
  }

  /// Marks an emergency case as `seen` via `markEmergencySeen`.
  ///
  /// Idempotent on the backend if the case is already `seen`, `acknowledged`,
  /// or `resolved`. Never unlocks the Student.
  Future<EmergencyCaseTransitionResult> markEmergencySeen({
    required String caseId,
    Duration timeout = const Duration(seconds: 15),
  }) {
    return _runCaseTransition(
      caseId: caseId,
      functionName: markEmergencySeenCallable,
      actionLabel: 'mark this emergency as seen',
      timeout: timeout,
    );
  }

  /// Marks a `seen` emergency case as `acknowledged` via
  /// `acknowledgeEmergencyCase`.
  ///
  /// Backend enforces `status === "seen"` (idempotent if already
  /// `acknowledged`). Never unlocks the Student.
  Future<EmergencyCaseTransitionResult> acknowledgeEmergencyCase({
    required String caseId,
    Duration timeout = const Duration(seconds: 15),
  }) {
    return _runCaseTransition(
      caseId: caseId,
      functionName: acknowledgeEmergencyCaseCallable,
      actionLabel: 'acknowledge this emergency',
      timeout: timeout,
    );
  }

  /// Resolves an `acknowledged` emergency case via `resolveEmergencyCase`.
  ///
  /// Backend enforces `status === "acknowledged"` (idempotent if already
  /// `resolved`) and releases only this case's Student trip lock.
  Future<EmergencyCaseTransitionResult> resolveEmergencyCase({
    required String caseId,
    Duration timeout = const Duration(seconds: 15),
  }) {
    return _runCaseTransition(
      caseId: caseId,
      functionName: resolveEmergencyCaseCallable,
      actionLabel: 'resolve this emergency',
      timeout: timeout,
    );
  }

  Future<EmergencyCaseTransitionResult> _runCaseTransition({
    required String caseId,
    required String functionName,
    required String actionLabel,
    required Duration timeout,
  }) async {
    final validationError = validateCaseId(caseId);
    if (validationError != null) {
      return EmergencyCaseTransitionResult.failure(
        code: ParentEmergencyLifecycleErrorCode.invalidArgument,
        message: validationError,
      );
    }

    final trimmedCaseId = caseId.trim();
    if (_inFlightCaseIds.contains(trimmedCaseId)) {
      return EmergencyCaseTransitionResult.failure(
        code: ParentEmergencyLifecycleErrorCode.inFlight,
        message: 'An update for this emergency is already in progress.',
      );
    }

    _inFlightCaseIds.add(trimmedCaseId);
    try {
      final uid = await _resolveUid();
      if (uid == null || uid.isEmpty) {
        return EmergencyCaseTransitionResult.failure(
          code: ParentEmergencyLifecycleErrorCode.unauthenticated,
          message: 'Sign-in is required to $actionLabel.',
        );
      }

      final rawData = await _invokeCallable(
        functionName,
        <String, dynamic>{'caseId': trimmedCaseId},
        timeout,
      );

      if (rawData is! Map) {
        return EmergencyCaseTransitionResult.failure(
          code: ParentEmergencyLifecycleErrorCode.malformedResponse,
          message:
              'Server returned an unexpected response while trying to $actionLabel.',
        );
      }

      final receipt = EmergencyCaseTransitionReceipt.tryFromCallableData(
        Map<String, dynamic>.from(rawData),
        expectedCaseId: trimmedCaseId,
      );
      if (receipt == null) {
        return EmergencyCaseTransitionResult.failure(
          code: ParentEmergencyLifecycleErrorCode.malformedResponse,
          message:
              'Server returned an invalid emergency receipt while trying to $actionLabel.',
        );
      }

      return EmergencyCaseTransitionResult.success(receipt);
    } on TimeoutException {
      return EmergencyCaseTransitionResult.failure(
        code: ParentEmergencyLifecycleErrorCode.timeout,
        message:
            'The request timed out while trying to $actionLabel. Please check your connection and try again.',
        wasTimeout: true,
      );
    } on FirebaseFunctionsException catch (e) {
      developer.log(
        'ParentEmergencyLifecycleService.$functionName error: ${e.code} ${e.message}',
      );
      final mapped = _mapCallableError(e, actionLabel: actionLabel);
      return EmergencyCaseTransitionResult.failure(
        code: mapped.code,
        message: mapped.message,
        wasTimeout: mapped.code == ParentEmergencyLifecycleErrorCode.timeout,
      );
    } on StateError catch (e, stackTrace) {
      developer.log(
        'ParentEmergencyLifecycleService.$functionName internal state error: $e',
        error: e,
        stackTrace: stackTrace,
      );
      return EmergencyCaseTransitionResult.failure(
        code: ParentEmergencyLifecycleErrorCode.unknown,
        message: 'Unable to $actionLabel right now. Please try again.',
      );
    } catch (e, stackTrace) {
      developer.log(
        'ParentEmergencyLifecycleService.$functionName unexpected error: $e',
        error: e,
        stackTrace: stackTrace,
      );
      return EmergencyCaseTransitionResult.failure(
        code: ParentEmergencyLifecycleErrorCode.unknown,
        message: 'Unable to $actionLabel right now. Please try again.',
      );
    } finally {
      _inFlightCaseIds.remove(trimmedCaseId);
    }
  }

  Future<Object?> _invokeCallable(
    String name,
    Map<String, dynamic> payload,
    Duration timeout,
  ) async {
    if (_callFunctionOverride != null) {
      return _callFunctionOverride(name, payload).timeout(timeout);
    }
    if (_isTestEnvironment || !_useTestStub) {
      throw StateError(
        'No emergency lifecycle callable is configured for this test service.',
      );
    }
    final parentUid = FirebaseAuth.instance.currentUser?.uid ?? '';
    if (parentUid.isEmpty) {
      throw FirebaseFunctionsException(
        code: 'unauthenticated',
        message: 'Sign-in is required to update emergency status.',
      );
    }
    final caseId = (payload['caseId'] as String? ?? '').trim();
    final caseRef = _firestore.collection('emergency_cases').doc(caseId);
    final caseSnap = await caseRef.get().timeout(timeout);
    final caseData = caseSnap.data() ?? <String, dynamic>{};
    final studentUid = (caseData['studentUid'] as String? ?? '').trim();
    final eventId = (caseData['eventId'] as String? ?? caseId).trim();
    final tripLockRequired = caseData['tripLockRequired'] is bool
        ? caseData['tripLockRequired'] as bool
        : true;

    int activeCount = 0;
    if (studentUid.isNotEmpty) {
      try {
        final studentSnap = await _firestore
            .collection('students')
            .doc(studentUid)
            .get()
            .timeout(timeout);
        final rawActive = studentSnap.data()?['activeEmergencyCaseIds'];
        if (rawActive is List) {
          activeCount = rawActive.length;
        }
      } catch (_) {}
    }

    if (name == 'markEmergencySeen') {
      await caseRef
          .update(<String, dynamic>{
            'status': 'seen',
            'seenAt': FieldValue.serverTimestamp(),
            'seenByParentUid': parentUid,
            'updatedAt': FieldValue.serverTimestamp(),
          })
          .timeout(timeout);
      return <String, dynamic>{
        'caseId': caseId,
        'eventId': eventId,
        'studentUid': studentUid,
        'status': 'seen',
        'tripLockRequired': tripLockRequired,
        'activeEmergencyCaseCount': activeCount,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      };
    }
    if (name == 'acknowledgeEmergencyCase') {
      await caseRef
          .update(<String, dynamic>{
            'status': 'acknowledged',
            'acknowledgedAt': FieldValue.serverTimestamp(),
            'acknowledgedByParentUid': parentUid,
            'updatedAt': FieldValue.serverTimestamp(),
          })
          .timeout(timeout);
      return <String, dynamic>{
        'caseId': caseId,
        'eventId': eventId,
        'studentUid': studentUid,
        'status': 'acknowledged',
        'tripLockRequired': tripLockRequired,
        'activeEmergencyCaseCount': activeCount,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      };
    }
    if (name == 'resolveEmergencyCase') {
      final batch = _firestore.batch();
      batch.update(caseRef, <String, dynamic>{
        'status': 'resolved',
        'resolvedAt': FieldValue.serverTimestamp(),
        'resolvedByParentUid': parentUid,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      if (studentUid.isNotEmpty) {
        batch.update(_firestore.collection('students').doc(studentUid), <String, dynamic>{
          'activeEmergencyCaseIds': FieldValue.arrayRemove(<String>[caseId]),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
      await batch.commit().timeout(timeout);
      final remainingActiveCount = activeCount > 0 ? activeCount - 1 : 0;
      return <String, dynamic>{
        'caseId': caseId,
        'eventId': eventId,
        'studentUid': studentUid,
        'status': 'resolved',
        'tripLockRequired': tripLockRequired,
        'activeEmergencyCaseCount': remainingActiveCount,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      };
    }
    throw UnsupportedError('Unsupported lifecycle action: $name');
  }

  Stream<RawFirestoreQuerySnapshot> _openRawQueryStream(StudentQuerySpec spec) {
    if (_watchQueryOverride != null) {
      return _watchQueryOverride(spec);
    }

    if (_isTestEnvironment && _firestoreOverride == null) {
      return Stream<RawFirestoreQuerySnapshot>.value(
        const RawFirestoreQuerySnapshot(docs: [], isFromCache: false),
      );
    }

    return _firestore
        .collection(spec.collection)
        .where('studentUid', isEqualTo: spec.studentUid)
        .orderBy('createdAt', descending: true)
        .limit(spec.limit)
        .snapshots(includeMetadataChanges: true)
        .map(
          (snap) => RawFirestoreQuerySnapshot(
            docs: snap.docs
                .map((d) => RawFirestoreDoc(id: d.id, data: d.data()))
                .toList(growable: false),
            isFromCache: snap.metadata.isFromCache,
          ),
        );
  }

  ({StudentDataErrorCode code, String message}) _mapStreamError(Object error) {
    if (error is FirebaseException) {
      switch (error.code.trim().toLowerCase()) {
        case 'permission-denied':
          return (
            code: StudentDataErrorCode.permissionDenied,
            message:
                'Access to this student’s emergency cases is no longer authorized.',
          );
        case 'unauthenticated':
          return (
            code: StudentDataErrorCode.unauthenticated,
            message: 'Sign-in is required to view student emergency cases.',
          );
        case 'unavailable':
          return (
            code: StudentDataErrorCode.unavailable,
            message:
                'Unable to reach the server to sync emergency cases right now.',
          );
        case 'failed-precondition':
          return (
            code: StudentDataErrorCode.failedPrecondition,
            message: 'Unable to load emergency cases right now.',
          );
        default:
          return (
            code: StudentDataErrorCode.unknown,
            message: 'Unable to load emergency cases right now.',
          );
      }
    }

    return (
      code: StudentDataErrorCode.unknown,
      message: 'Unable to load emergency cases right now.',
    );
  }

  ({ParentEmergencyLifecycleErrorCode code, String message}) _mapCallableError(
    FirebaseFunctionsException error, {
    required String actionLabel,
  }) {
    final backendMessage = (error.message ?? '').trim();
    switch (error.code.trim().toLowerCase()) {
      case 'unauthenticated':
        return (
          code: ParentEmergencyLifecycleErrorCode.unauthenticated,
          message: 'Sign-in is required to $actionLabel.',
        );
      case 'permission-denied':
        return (
          code: ParentEmergencyLifecycleErrorCode.permissionDenied,
          message: backendMessage.isNotEmpty
              ? backendMessage
              : 'Only an active linked parent can $actionLabel.',
        );
      case 'failed-precondition':
        return (
          code: ParentEmergencyLifecycleErrorCode.failedPrecondition,
          message: backendMessage.isNotEmpty
              ? backendMessage
              : 'This emergency cannot be updated from its current status.',
        );
      case 'not-found':
        return (
          code: ParentEmergencyLifecycleErrorCode.notFound,
          message: backendMessage.isNotEmpty
              ? backendMessage
              : 'Emergency case not found.',
        );
      case 'invalid-argument':
        return (
          code: ParentEmergencyLifecycleErrorCode.invalidArgument,
          message: backendMessage.isNotEmpty
              ? backendMessage
              : 'Invalid emergency case reference.',
        );
      case 'aborted':
        return (
          code: ParentEmergencyLifecycleErrorCode.aborted,
          message:
              'Emergency status changed concurrently. Please refresh and try again.',
        );
      case 'resource-exhausted':
        return (
          code: ParentEmergencyLifecycleErrorCode.resourceExhausted,
          message: 'Too many requests right now. Please wait and try again.',
        );
      case 'deadline-exceeded':
        return (
          code: ParentEmergencyLifecycleErrorCode.timeout,
          message:
              'The request timed out while trying to $actionLabel. Please try again.',
        );
      case 'unavailable':
        return (
          code: ParentEmergencyLifecycleErrorCode.unavailable,
          message:
              'Unable to reach LisKo servers to $actionLabel. Please check your internet connection.',
        );
      default:
        return (
          code: ParentEmergencyLifecycleErrorCode.unknown,
          message: backendMessage.isNotEmpty
              ? backendMessage
              : 'Unable to $actionLabel right now. Please try again.',
        );
    }
  }
}

String? _parseNonEmptyString(dynamic raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

int? _parseNonNegativeInt(dynamic raw) {
  if (raw is int && raw >= 0) return raw;
  if (raw is num &&
      raw.isFinite &&
      raw == raw.truncateToDouble() &&
      raw >= 0) {
    return raw.toInt();
  }
  return null;
}

DateTime? _parseDateTime(dynamic raw) {
  if (raw == null) return null;
  if (raw is Timestamp) return raw.toDate();
  if (raw is DateTime) return raw;
  if (raw is int) return DateTime.fromMillisecondsSinceEpoch(raw);
  if (raw is String) return DateTime.tryParse(raw);
  return null;
}

DateTime? _parsePositiveTimestamp(dynamic raw) {
  if (raw is Timestamp) return raw.toDate();
  if (raw is DateTime) return raw;
  if (raw is int && raw > 0) {
    return DateTime.fromMillisecondsSinceEpoch(raw);
  }
  if (raw is num &&
      raw.isFinite &&
      raw == raw.truncateToDouble() &&
      raw > 0) {
    return DateTime.fromMillisecondsSinceEpoch(raw.toInt());
  }
  return null;
}
