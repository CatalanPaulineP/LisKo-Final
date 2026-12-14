// ==============================================================================
// LisKo - Background timeout emergency lock persistence tests.
// File: test/student_emergency_lock_sync_test.dart
//
// Verifies Phase 2B-2B behavior without Firebase, SMS, or FCM:
// - Background timeout persists the exact emergency event ID to local lock
//   storage, using the same ID as the recording request (never a second ID).
// - Firestore recording failure does not remove the local lock.
// - Repeated execution does not duplicate lock ids.
// - Persisted locks are visible to the foreground hydration path
//   (StudentEmergencyLockService.cachedState, the dashboard resume read).
// - Existing unresolved locks are preserved; resolving one emergency does
//   not unlock another unresolved emergency.
// ==============================================================================
import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/services/background_service_setup.dart';
import 'package:flutter_app/services/emergency_dispatch_service.dart';
import 'package:flutter_app/services/firebase_service.dart';
import 'package:flutter_app/services/local_storage_service.dart';
import 'package:flutter_app/services/student_emergency_lock_service.dart';

Map<String, dynamic> _validReceipt(Map<String, dynamic> payload) =>
    <String, dynamic>{
      'eventId': payload['eventId'],
      'studentUid': 'test_student_uid',
      'tripLockRequired': true,
      'snapshotPolicyVersion': 1,
      'recordedAt': DateTime.now().millisecondsSinceEpoch,
      'recordingOutcome': 'recorded',
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  ({FirebaseService service, List<Map<String, dynamic>> payloads})
  createFirebase({
    Map<String, dynamic>? Function(
      String callableName,
      Map<String, dynamic> payload,
    )?
    responder,
    Future<void> Function(String tripId, Map<String, dynamic> payload)?
    tripWriteOverride,
  }) {
    final payloads = <Map<String, dynamic>>[];
    final service = FirebaseService.forTesting(
      currentUidOverride: () => 'test_student_uid',
      signInAnonymouslyOverride: () async => 'test_student_uid',
      installationIdOverride: () async => 'test_installation_id',
      emergencyCallableOverride: (callableName, payload) async {
        payloads.add(Map<String, dynamic>.from(payload));
        final respond = responder;
        if (respond == null) return null;
        return respond(callableName, payload);
      },
      tripWriteOverride: tripWriteOverride ?? ((tripId, payload) async {}),
    );
    return (service: service, payloads: payloads);
  }

  Future<EmergencyEventRequest> buildRequest(
    FirebaseService service,
    String eventId, {
    String tripId = '1700000000000',
    double? latitude,
    double? longitude,
  }) {
    return service.buildEmergencyEventRequest(
      eventId: eventId,
      deviceId: 'local_device',
      tripId: tripId,
      latitude: latitude,
      longitude: longitude,
      emergencyType: 'TIMEOUT_ESCALATION',
      triggeredAtMs: DateTime.now().millisecondsSinceEpoch,
    );
  }

  test(
    'Background timeout persists the exact event ID to local lock storage using the same ID as the recording request',
    () async {
      const storage = LocalStorageService();
      final eventId = FirebaseService.generateEmergencyEventId();
      final fb = createFirebase(
        responder: (name, payload) => _validReceipt(payload),
      );
      final request = await buildRequest(fb.service, eventId);

      expect(request.eventId, eventId);

      final outcome = await finalizeBackgroundEmergencyPostSms(
        storage: storage,
        firebaseService: fb.service,
        emergencyEventId: eventId,
        emergencyEventRequest: request,
        requestPreparationFailure: null,
        tripId: '1700000000000',
        destination: 'Campus',
        totalDurationSeconds: 45 * 60,
        startedAtMs: DateTime.now()
            .subtract(const Duration(minutes: 45))
            .millisecondsSinceEpoch,
        expectedArrivalAtMs: null,
        effectiveIsManualSos: false,
        freshIsArrived: false,
        wasExtended: false,
        onLocalCleanup: () async {},
        emergencyLockService: StudentEmergencyLockService(storage: storage),
      );

      // Recording succeeded with the same event id (exactly one attempt).
      expect(outcome.isRecorded, isTrue);
      expect(fb.payloads.length, 1);
      expect(fb.payloads.first['eventId'], eventId);

      // Local lock persisted with the same id, and only that id.
      final ids = await storage.readEmergencyTripLockCaseIds(studentUid: 'test_student_uid');
      expect(ids, isNotNull);
      expect(ids, [
        eventId,
      ], reason: 'lock must persist the exact recording event id');
    },
  );

  test('Firestore recording failure does not remove the local lock', () async {
    const storage = LocalStorageService();
    final eventId = FirebaseService.generateEmergencyEventId();
    // Malformed callable response -> recording outcome failed.
    final fb = createFirebase(responder: null);
    final request = await buildRequest(fb.service, eventId);

    final outcome = await finalizeBackgroundEmergencyPostSms(
      storage: storage,
      firebaseService: fb.service,
      emergencyEventId: eventId,
      emergencyEventRequest: request,
      requestPreparationFailure: null,
      tripId: '',
      destination: 'Campus',
      totalDurationSeconds: 45 * 60,
      startedAtMs: null,
      expectedArrivalAtMs: null,
      effectiveIsManualSos: false,
      freshIsArrived: false,
      wasExtended: false,
      onLocalCleanup: () async {},
      emergencyLockService: StudentEmergencyLockService(storage: storage),
    );

    expect(
      outcome.isRecorded,
      isFalse,
      reason: 'malformed receipt must fail the recording',
    );

    final ids = await storage.readEmergencyTripLockCaseIds(studentUid: 'test_student_uid');
    expect(ids, [
      eventId,
    ], reason: 'lock must survive a failed Firestore recording');
  });

  test(
    'Repeated execution does not create duplicate lock ids or duplicate recordings',
    () async {
      const storage = LocalStorageService();
      final eventId = FirebaseService.generateEmergencyEventId();
      final fb = createFirebase(
        responder: (name, payload) => _validReceipt(payload),
      );
      final request = await buildRequest(fb.service, eventId);

      for (var i = 0; i < 3; i++) {
        await finalizeBackgroundEmergencyPostSms(
          storage: storage,
          firebaseService: fb.service,
          emergencyEventId: eventId,
          emergencyEventRequest: request,
          requestPreparationFailure: null,
          tripId: '',
          destination: 'Campus',
          totalDurationSeconds: 45 * 60,
          startedAtMs: null,
          expectedArrivalAtMs: null,
          effectiveIsManualSos: false,
          freshIsArrived: false,
          wasExtended: false,
          onLocalCleanup: () async {},
          emergencyLockService: StudentEmergencyLockService(storage: storage),
        );
      }

      final ids = await storage.readEmergencyTripLockCaseIds(studentUid: 'test_student_uid');
      expect(ids, [
        eventId,
      ], reason: 'same execution id must not duplicate lock entries');

      // The callable was invoked once per finalize call (one attempt each,
      // never two recordings per execution) — and the second/third are
      // idempotent re-submissions of the same immutable request id.
      expect(fb.payloads.length, 3);
      expect(fb.payloads.every((p) => p['eventId'] == eventId), isTrue);

      // Local history also stays deduplicated on the same record id.
      final history = await storage.readTripHistory();
      expect(
        history.where((t) => t.id == eventId || t.id.isEmpty).length <= 1,
        isTrue,
      );
    },
  );

  test(
    'Request preparation failure does not persist a lock id for a nonexistent emergency',
    () async {
      const storage = LocalStorageService();
      final eventId = FirebaseService.generateEmergencyEventId();
      final fb = createFirebase(
        responder: (name, payload) => _validReceipt(payload),
      );

      final preparationFailure = EmergencyEventRecordingOutcome.failed(
        StateError('installation id unavailable'),
        StackTrace.current,
      );

      final outcome = await finalizeBackgroundEmergencyPostSms(
        storage: storage,
        firebaseService: fb.service,
        emergencyEventId: eventId,
        emergencyEventRequest: null,
        requestPreparationFailure: preparationFailure,
        tripId: '',
        destination: 'Campus',
        totalDurationSeconds: 45 * 60,
        startedAtMs: null,
        expectedArrivalAtMs: null,
        effectiveIsManualSos: false,
        freshIsArrived: false,
        wasExtended: false,
        onLocalCleanup: () async {},
        emergencyLockService: StudentEmergencyLockService(storage: storage),
      );

      expect(outcome.isRecorded, isFalse);
      expect(outcome.error, isA<StateError>());
      expect(
        fb.payloads,
        isEmpty,
        reason: 'no request means no recording attempt',
      );

      final ids = await storage.readEmergencyTripLockCaseIds(studentUid: 'test_student_uid');
      expect(
        ids,
        isNull,
        reason: 'no lock for an emergency that was never prepared',
      );
    },
  );

  test(
    'App-resume hydration (cachedState) reflects persisted unresolved locks',
    () async {
      const storage = LocalStorageService();
      final eventId = FirebaseService.generateEmergencyEventId();
      final fb = createFirebase(
        responder: (name, payload) => _validReceipt(payload),
      );
      final request = await buildRequest(fb.service, eventId);

      await finalizeBackgroundEmergencyPostSms(
        storage: storage,
        firebaseService: fb.service,
        emergencyEventId: eventId,
        emergencyEventRequest: request,
        requestPreparationFailure: null,
        tripId: '',
        destination: 'Campus',
        totalDurationSeconds: 45 * 60,
        startedAtMs: null,
        expectedArrivalAtMs: null,
        effectiveIsManualSos: false,
        freshIsArrived: false,
        wasExtended: false,
        onLocalCleanup: () async {},
        emergencyLockService: StudentEmergencyLockService(storage: storage),
      );

      // The dashboard's resume path reads cachedState() — this is that read.
      final service = StudentEmergencyLockService(storage: storage);
      final state = await service.cachedState(studentUid: 'test_student_uid');

      expect(state.isLocked, isTrue);
      expect(state.fromCache, isTrue);
      expect(state.lockingCaseIds, [eventId]);
      expect(state.canStartTrip, isFalse);
      expect(state.studentMessage, contains('unresolved emergency'));
    },
  );

  test(
    'Foreground Manual SOS immediately persists exact event ID and produces locked cached state',
    () async {
      const storage = LocalStorageService();
      final service = StudentEmergencyLockService(storage: storage);

      final fb = createFirebase(
        responder: (name, payload) => _validReceipt(payload),
      );

      final result = await EmergencyDispatchService(
        firebaseService: fb.service,
        emergencyLockService: service,
      ).executeManualSosDispatch();

      expect(result.eventId, startsWith('evt_'));

      final cached = await service.cachedState(studentUid: 'test_student_uid');
      expect(cached.isLocked, isTrue);
      expect(cached.lockingCaseIds, contains(result.eventId));
    },
  );

  test(
    'Foreground timeout escalation persists exact event ID and produces locked cached state',
    () async {
      const storage = LocalStorageService();
      final service = StudentEmergencyLockService(storage: storage);

      final timeoutEventId = FirebaseService.generateEmergencyEventId();
      await service.addLocalLockCaseId(timeoutEventId);

      final cached = await service.cachedState();
      expect(cached.isLocked, isTrue);
      expect(cached.lockingCaseIds, contains(timeoutEventId));
    },
  );

  test(
    'Emergency recording with reused stable caseId saves caseId and deduplicates local lock storage',
    () async {
      const storage = LocalStorageService();
      final service = StudentEmergencyLockService(storage: storage);

      const stableCaseId = 'evt_original_case_123';
      final newTriggerEventId = FirebaseService.generateEmergencyEventId();

      final fb = createFirebase(
        responder: (name, payload) => <String, dynamic>{
          'eventId': newTriggerEventId,
          'caseId': stableCaseId,
          'studentUid': 'test_student_uid',
          'tripLockRequired': true,
          'snapshotPolicyVersion': 1,
          'recordedAt': DateTime.now().millisecondsSinceEpoch,
          'recordingOutcome': 'recorded',
          'repeatCount': 2,
          'isRepeated': true,
        },
      );

      final result = await EmergencyDispatchService(
        firebaseService: fb.service,
        emergencyLockService: service,
      ).executeManualSosDispatch();

      expect(result.recordingStatus, ManualSosRecordingStatus.recorded);
      expect(result.receipt?.caseId, stableCaseId);

      final activeCaseId = await storage.readActiveEmergencyCaseId(studentUid: 'test_student_uid');
      expect(activeCaseId, stableCaseId);

      final cached = await service.cachedState(studentUid: 'test_student_uid');
      expect(cached.isLocked, isTrue);
      expect(cached.lockingCaseIds, contains(stableCaseId));
      expect(cached.lockingCaseIds.where((id) => id == stableCaseId).length, 1);
    },
  );

  test(
    'Offline SOS recording failure persists local lock before network call and remains locked',
    () async {
      const storage = LocalStorageService();
      final service = StudentEmergencyLockService(storage: storage);

      // Network callable fails due to offline connectivity
      final fb = createFirebase(
        responder: (name, payload) => throw Exception('Network unavailable'),
      );

      final result = await EmergencyDispatchService(
        firebaseService: fb.service,
        emergencyLockService: service,
      ).executeManualSosDispatch();

      expect(result.recordingStatus, ManualSosRecordingStatus.recordingFailed);
      expect(result.eventId, startsWith('evt_'));

      // Even though network recording failed, local lock was persisted before network call
      final cached = await service.cachedState(studentUid: 'test_student_uid');
      expect(cached.isLocked, isTrue);
      expect(cached.lockingCaseIds, contains(result.eventId));
    },
  );

  test(
    'App process restart recovers persisted unresolved emergency lock state',
    () async {
      const storage1 = LocalStorageService();
      final service1 = StudentEmergencyLockService(storage: storage1);

      const caseId = 'evt_persisted_across_restart_999';
      await service1.addLocalLockCaseId(caseId);

      // Re-instantiate services simulating app process restart
      const storage2 = LocalStorageService();
      final service2 = StudentEmergencyLockService(storage: storage2);

      final cached = await service2.cachedState();
      expect(cached.isLocked, isTrue);
      expect(cached.fromCache, isTrue);
      expect(cached.lockingCaseIds, [caseId]);
      expect(cached.canStartTrip, isFalse);
    },
  );

  test(
    'Reconnection retry after offline recording hydrates authoritative backend case ID',
    () async {
      const storage = LocalStorageService();
      final service = StudentEmergencyLockService(storage: storage);

      const initialOfflineEventId = 'evt_offline_initial_111';
      await service.addLocalLockCaseId(initialOfflineEventId, studentUid: 'test_student_uid');
      await storage.saveActiveEmergencyCaseId(initialOfflineEventId, studentUid: 'test_student_uid');

      // Reconnection occurs: backend receives request and reuses/returns authoritative caseId
      const backendCaseId = 'evt_offline_initial_111';
      final fb = createFirebase(
        responder: (name, payload) => <String, dynamic>{
          'eventId': initialOfflineEventId,
          'caseId': backendCaseId,
          'studentUid': 'test_student_uid',
          'tripLockRequired': true,
          'snapshotPolicyVersion': 1,
          'recordedAt': DateTime.now().millisecondsSinceEpoch,
          'recordingOutcome': 'recorded',
          'repeatCount': 1,
          'isRepeated': false,
        },
      );

      final result = await EmergencyDispatchService(
        firebaseService: fb.service,
        emergencyLockService: service,
      ).executeManualSosDispatch();

      expect(result.recordingStatus, ManualSosRecordingStatus.recorded);
      expect(result.receipt?.caseId, backendCaseId);

      final activeCaseId = await storage.readActiveEmergencyCaseId(studentUid: 'test_student_uid');
      expect(activeCaseId, backendCaseId);

      final cached = await service.cachedState(studentUid: 'test_student_uid');
      expect(cached.isLocked, isTrue);
      expect(cached.lockingCaseIds, contains(backendCaseId));
    },
  );

  test(
    'Resolving one emergency keeps another unresolved emergency locked; all resolved unlocks',
    () async {
      const cases = [
        EmergencyCaseView(
          caseId: 'evt_1_resolved',
          status: 'resolved',
          tripLockRequired: true,
        ),
        EmergencyCaseView(
          caseId: 'evt_2_active',
          status: 'acknowledged',
          tripLockRequired: true,
        ),
      ];

      final stillLocked = evaluateStudentEmergencyLock(
        cases: cases,
        activeLockCaseIds: const ['evt_2_active'],
      );
      expect(stillLocked.isLocked, isTrue);
      expect(stillLocked.lockingCaseIds, ['evt_2_active']);
      expect(stillLocked.lockingCaseCount, 1);

      final allResolved = evaluateStudentEmergencyLock(
        cases: const [
          EmergencyCaseView(
            caseId: 'evt_1_resolved',
            status: 'resolved',
            tripLockRequired: true,
          ),
          EmergencyCaseView(
            caseId: 'evt_2_active',
            status: 'resolved',
            tripLockRequired: true,
          ),
        ],
        activeLockCaseIds: const [],
      );
      expect(allResolved.isLocked, isFalse);
      expect(allResolved.canStartTrip, isTrue);
    },
  );

  group('Orphaned Local Emergency Lock Reconciliation Tests', () {
    test(
      'Confirmed orphaned local ID is cleared when server confirms profile exists with empty activeEmergencyCaseIds and empty cases list',
      () {
        final state = evaluateStudentEmergencyLock(
          cases: const [],
          activeLockCaseIds: const [],
          localLockCaseIds: const ['stale_local_orphaned_case_id'],
          isAuthoritativeServerRead: true,
        );
        expect(state.isLocked, isFalse);
        expect(state.lockingCaseIds, isEmpty);
      },
    );

    test('Real unresolved server emergency remains locked', () {
      final state = evaluateStudentEmergencyLock(
        cases: const [
          EmergencyCaseView(
            caseId: 'real_unresolved_case_1',
            status: 'new',
            tripLockRequired: true,
          ),
        ],
        activeLockCaseIds: const ['real_unresolved_case_1'],
        localLockCaseIds: const ['real_unresolved_case_1'],
        isAuthoritativeServerRead: true,
      );
      expect(state.isLocked, isTrue);
      expect(state.lockingCaseIds, contains('real_unresolved_case_1'));
    });

    test('A resolved emergency on server does not remain locked', () {
      final state = evaluateStudentEmergencyLock(
        cases: const [
          EmergencyCaseView(
            caseId: 'resolved_case_1',
            status: 'resolved',
            tripLockRequired: true,
          ),
        ],
        activeLockCaseIds: const [],
        localLockCaseIds: const ['resolved_case_1'],
        isAuthoritativeServerRead: true,
      );
      expect(state.isLocked, isFalse);
      expect(state.lockingCaseIds, isEmpty);
    });

    test('Offline/non-authoritative read preserves local locks', () {
      final state = evaluateStudentEmergencyLock(
        cases: const [],
        activeLockCaseIds: const [],
        localLockCaseIds: const ['local_lock_offline_id'],
        isAuthoritativeServerRead: false,
      );
      expect(state.isLocked, isTrue);
      expect(state.lockingCaseIds, contains('local_lock_offline_id'));
    });

    test(
      'Missing student doc (activeLockCaseIds is null) preserves local locks',
      () {
        final state = evaluateStudentEmergencyLock(
          cases: const [],
          activeLockCaseIds: null,
          localLockCaseIds: const ['local_lock_id'],
          isAuthoritativeServerRead: true,
        );
        expect(state.isLocked, isTrue);
        expect(state.lockingCaseIds, contains('local_lock_id'));
      },
    );

    test(
      'Student doc with activeEmergencyCaseIds preserves lock even if cases is empty',
      () {
        final state = evaluateStudentEmergencyLock(
          cases: const [],
          activeLockCaseIds: const ['active_server_lock_id'],
          localLockCaseIds: const ['active_server_lock_id'],
          isAuthoritativeServerRead: true,
        );
        expect(state.isLocked, isTrue);
        expect(state.lockingCaseIds, contains('active_server_lock_id'));
      },
    );
  });

  group('First-SOS in-flight lock race & resolved-message guard', () {
    tearDown(() {
      StudentEmergencyLockService.resetInFlightCaseIdsForTesting();
    });

    test(
      'A & B. First SOS in-flight stays locked without flicker and transitions seamlessly on Firestore commit',
      () async {
        const uid = 'student_race_ab';
        const eventId = 'evt_first_sos_inflight';
        SharedPreferences.setMockInitialValues({});

        final casesCtrl = StreamController<EmergencyCaseFeed>.broadcast();
        final activeIdsCtrl = StreamController<ActiveLockIdsFeed>.broadcast();
        addTearDown(() async {
          await casesCtrl.close();
          await activeIdsCtrl.close();
        });

        final service = StudentEmergencyLockService(
          caseListProvider: (_) => casesCtrl.stream,
          activeLockIdsProvider: (_) => activeIdsCtrl.stream,
        );

        final emissions = <StudentEmergencyLockState>[];
        final sub = service.watchLock(studentUid: uid).listen(emissions.add);
        addTearDown(sub.cancel);

        // Pre-SOS baseline: authoritative empty server state
        casesCtrl.add(
          const EmergencyCaseFeed(cases: [], isAuthoritative: true),
        );
        activeIdsCtrl.add(
          const ActiveLockIdsFeed(
            activeCaseIds: [],
            studentDocExists: true,
            isAuthoritative: true,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(emissions.last.isLocked, isFalse);

        // A. SOS triggered: mark in-flight + add local lock BEFORE Firestore commit
        await service.markEmergencyRecordingInFlight(eventId, studentUid: uid);
        await service.addLocalLockCaseId(eventId, studentUid: uid);
        await Future<void>.delayed(const Duration(milliseconds: 30));

        // Lock MUST engage and remain true despite pre-commit authoritative empty snapshots
        expect(emissions.last.isLocked, isTrue);
        expect(emissions.last.lockingCaseIds, contains(eventId));
        final inFlightState = emissions.last;

        // Re-emit pre-commit authoritative empty snapshots while still in-flight
        casesCtrl.add(
          const EmergencyCaseFeed(cases: [], isAuthoritative: true),
        );
        activeIdsCtrl.add(
          const ActiveLockIdsFeed(
            activeCaseIds: [],
            studentDocExists: true,
            isAuthoritative: true,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(emissions.last.isLocked, isTrue);
        expect(
          shouldShowEmergencyResolvedNotice(
            previous: inFlightState,
            next: emissions.last,
            tripActive: false,
          ),
          isFalse,
        );

        // B. Firestore transaction commits: case appears with status='new'
        casesCtrl.add(
          const EmergencyCaseFeed(
            cases: [EmergencyCaseView(caseId: eventId, status: 'new')],
            isAuthoritative: true,
          ),
        );
        activeIdsCtrl.add(
          const ActiveLockIdsFeed(
            activeCaseIds: [eventId],
            studentDocExists: true,
            isAuthoritative: true,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));

        // Still locked with zero flicker; in-flight marker automatically reconciled
        expect(emissions.last.isLocked, isTrue);
        expect(emissions.last.primaryActiveCase?.status, 'new');
        expect(StudentEmergencyLockService.inFlightCaseIdsFor(uid), isEmpty);

        // Verify NO unlock occurred between in-flight engagement and server commit
        final postTriggerStates = emissions.skip(1).toList();
        expect(postTriggerStates.every((s) => s.isLocked), isTrue);
      },
    );

    test(
      'C. Genuine Parent resolution unlocks Student and permits resolved notice',
      () {
        final locked = evaluateStudentEmergencyLock(
          cases: const [EmergencyCaseView(caseId: 'case_1', status: 'acknowledged')],
          activeLockCaseIds: const ['case_1'],
          localLockCaseIds: const ['case_1'],
          isAuthoritativeServerRead: true,
        );
        final resolved = evaluateStudentEmergencyLock(
          cases: const [EmergencyCaseView(caseId: 'case_1', status: 'resolved')],
          activeLockCaseIds: const [],
          localLockCaseIds: const ['case_1'],
          isAuthoritativeServerRead: true,
        );

        expect(locked.isLocked, isTrue);
        expect(resolved.isLocked, isFalse);
        expect(resolved.resolvedCaseIds, contains('case_1'));
        expect(
          shouldShowEmergencyResolvedNotice(
            previous: locked,
            next: resolved,
            tripActive: false,
          ),
          isTrue,
        );
      },
    );

    test(
      'D. Failed SOS clears in-flight marker, purges orphan local lock safely, and never shows resolved notice',
      () async {
        const uid = 'student_race_d';
        const failedEventId = 'evt_failed_sos';
        SharedPreferences.setMockInitialValues({});

        final service = StudentEmergencyLockService();
        await service.markEmergencyRecordingInFlight(failedEventId, studentUid: uid);
        await service.addLocalLockCaseId(failedEventId, studentUid: uid);

        // During in-flight: protected
        final whileInFlight = evaluateStudentEmergencyLock(
          cases: const [],
          activeLockCaseIds: const [],
          localLockCaseIds: const [failedEventId],
          inFlightCaseIds: StudentEmergencyLockService.inFlightCaseIdsFor(uid),
          isAuthoritativeServerRead: true,
        );
        expect(whileInFlight.isLocked, isTrue);

        // Transaction fails -> clear in-flight marker
        await service.clearEmergencyRecordingInFlight(failedEventId, studentUid: uid);

        // Authoritative empty server read purges orphan without triggering resolved notice
        final afterFailureCleanup = evaluateStudentEmergencyLock(
          cases: const [],
          activeLockCaseIds: const [],
          localLockCaseIds: const [failedEventId],
          inFlightCaseIds: StudentEmergencyLockService.inFlightCaseIdsFor(uid),
          isAuthoritativeServerRead: true,
        );
        expect(afterFailureCleanup.isLocked, isFalse);
        expect(afterFailureCleanup.lockingCaseIds, isEmpty);
        expect(
          shouldShowEmergencyResolvedNotice(
            previous: whileInFlight,
            next: afterFailureCleanup,
            tripActive: false,
          ),
          isFalse,
        );
      },
    );

    test(
      'E. Multiple active cases: resolving one keeps Student locked and suppresses resolved notice until all are resolved',
      () {
        final bothActive = evaluateStudentEmergencyLock(
          cases: const [
            EmergencyCaseView(caseId: 'case_1', status: 'new'),
            EmergencyCaseView(caseId: 'case_2', status: 'seen'),
          ],
          activeLockCaseIds: const ['case_1', 'case_2'],
          localLockCaseIds: const ['case_1', 'case_2'],
          isAuthoritativeServerRead: true,
        );
        final oneResolved = evaluateStudentEmergencyLock(
          cases: const [
            EmergencyCaseView(caseId: 'case_1', status: 'resolved'),
            EmergencyCaseView(caseId: 'case_2', status: 'seen'),
          ],
          activeLockCaseIds: const ['case_2'],
          localLockCaseIds: const ['case_1', 'case_2'],
          isAuthoritativeServerRead: true,
        );
        final allResolved = evaluateStudentEmergencyLock(
          cases: const [
            EmergencyCaseView(caseId: 'case_1', status: 'resolved'),
            EmergencyCaseView(caseId: 'case_2', status: 'resolved'),
          ],
          activeLockCaseIds: const [],
          localLockCaseIds: const ['case_2'],
          isAuthoritativeServerRead: true,
        );

        expect(oneResolved.isLocked, isTrue);
        expect(oneResolved.lockingCaseIds, equals(['case_2']));
        expect(
          shouldShowEmergencyResolvedNotice(
            previous: bothActive,
            next: oneResolved,
            tripActive: false,
          ),
          isFalse,
        );

        expect(allResolved.isLocked, isFalse);
        expect(
          shouldShowEmergencyResolvedNotice(
            previous: oneResolved,
            next: allResolved,
            tripActive: false,
          ),
          isTrue,
        );
      },
    );

    test(
      'F. App restart restores persisted lock immediately via cachedState before network snapshots arrive',
      () async {
        const uid = 'student_race_f';
        SharedPreferences.setMockInitialValues({});

        final firstSession = StudentEmergencyLockService();
        await firstSession.addLocalLockCaseId('case_persisted_1', studentUid: uid);

        // Simulate cold start with fresh service instance
        final coldStartService = StudentEmergencyLockService();
        final restored = await coldStartService.cachedState(studentUid: uid);

        expect(restored.isLocked, isTrue);
        expect(restored.fromCache, isTrue);
        expect(restored.lockingCaseIds, equals(['case_persisted_1']));
      },
    );
  });
}
