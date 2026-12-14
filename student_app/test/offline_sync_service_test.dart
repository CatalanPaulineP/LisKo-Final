import 'dart:io';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_app/services/firebase_service.dart';
import 'package:flutter_app/services/local_storage_service.dart';
import 'package:flutter_app/services/offline_sync_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class MockFunctionsForTest implements FirebaseFunctions {
  final Future<HttpsCallableResult<T>> Function<T>(
    String name,
    dynamic parameters,
  ) callHandler;

  MockFunctionsForTest(this.callHandler);

  @override
  HttpsCallable httpsCallable(String name, {HttpsCallableOptions? options}) {
    return _MockHttpsCallable(name, callHandler);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockHttpsCallable implements HttpsCallable {
  final String name;
  final Future<HttpsCallableResult<T>> Function<T>(
    String name,
    dynamic parameters,
  ) callHandler;

  _MockHttpsCallable(this.name, this.callHandler);

  @override
  Future<HttpsCallableResult<T>> call<T>([dynamic parameters]) {
    return callHandler<T>(name, parameters);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockHttpsCallableResult<T> implements HttpsCallableResult<T> {
  @override
  final T data;

  _MockHttpsCallableResult(this.data);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late OfflineSyncService service;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('offline_sync_test_');
    OfflineSyncService.resetInFlightLocksForTesting();
    service = OfflineSyncService();
    await service.initialize(customBaseDir: tempDir);
  });

  tearDown(() async {
    OfflineSyncService.resetInFlightLocksForTesting();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('OfflineSyncService Strategy 3 & Cold-Start Recovery Tests', () {
    test(
      '1. Timeout non-blocking arrival: tripArrived executes despite timing-out tripUpsert and purges preceding stale upsert',
      () async {
        const tripId = 'trip_timeout_001';
        const studentUid = 'student_001';
        final nowMs = DateTime.now().millisecondsSinceEpoch;

        // Enqueue preceding tripUpsert
        await service.enqueueTripUpsert(
          tripId: tripId,
          studentUid: studentUid,
          destination: 'Campus',
          estimatedTravelMinutes: 15,
          startedAtMs: nowMs,
        );

        // Small delay to ensure timestamp separation
        await Future<void>.delayed(const Duration(milliseconds: 10));

        // Enqueue subsequent tripArrived
        await service.enqueueArrival(
          tripId: tripId,
          studentUid: studentUid,
          clientReportedArrivalAtMs: nowMs + 10,
        );

        var queueBefore = await service.getPendingQueueItems();
        expect(queueBefore.length, 2);

        var callableInvocations = 0;
        final mockFunctions = MockFunctionsForTest(
          <T>(name, params) async {
            if (name == 'markTripArrived') {
              callableInvocations++;
              return _MockHttpsCallableResult<T>(
                <String, dynamic>{'outcome': 'arrived'} as T,
              );
            }
            throw UnimplementedError();
          },
        );

        final mockFirebaseService = FirebaseService.forTesting(
          tripWriteOverride: (id, payload) async {
            // Simulate 2s writeTimeout / pendingOrTimedOut write failure
            throw Exception('Simulated local write timeout');
          },
        );

        await service.drainQueue(
          firebaseService: mockFirebaseService,
          functions: mockFunctions,
        );

        expect(callableInvocations, 1);
        final queueAfter = await service.getPendingQueueItems();
        expect(queueAfter.length, 0); // Both items purged upon successful arrival!
      },
    );

    test(
      '2. Missing server document retry: not-found with pending tripUpsert schedules retry instead of permanent rejection',
      () async {
        const tripId = 'trip_missing_002';
        const studentUid = 'student_002';
        final nowMs = DateTime.now().millisecondsSinceEpoch;

        await service.enqueueTripUpsert(
          tripId: tripId,
          studentUid: studentUid,
          destination: 'Home',
          estimatedTravelMinutes: 20,
          startedAtMs: nowMs,
        );

        await Future<void>.delayed(const Duration(milliseconds: 10));

        await service.enqueueArrival(
          tripId: tripId,
          studentUid: studentUid,
          clientReportedArrivalAtMs: nowMs + 10,
        );

        final mockFunctions = MockFunctionsForTest(
          <T>(name, params) async {
            if (name == 'markTripArrived') {
              throw FirebaseFunctionsException(
                code: 'not-found',
                message: 'Trip document not found.',
              );
            }
            throw UnimplementedError();
          },
        );

        final mockFirebaseService = FirebaseService.forTesting(
          currentUidOverride: () => studentUid,
          tripWriteOverride: (id, payload) async {
            throw Exception('Simulated network delay');
          },
        );

        await service.drainQueue(
          firebaseService: mockFirebaseService,
          functions: mockFunctions,
        );

        final queueAfter = await service.getPendingQueueItems();
        expect(queueAfter.length, 1); // Arrival item remains queued for transient retry
        expect(
          queueAfter.single.actionType,
          OfflineQueueActionType.tripArrived,
        );
        expect(
          queueAfter.single.syncStatus,
          OfflineQueueSyncStatus.pending,
        );
      },
    );

    test(
      'Direct Firestore fallback acknowledged: deletes arrival queue item and purges stale preceding tripUpsert',
      () async {
        const tripId = 'trip_fallback_ack_001';
        const studentUid = 'student_fallback_001';
        final nowMs = DateTime.now().millisecondsSinceEpoch;

        await service.enqueueTripUpsert(
          tripId: tripId,
          studentUid: studentUid,
          destination: 'Library',
          estimatedTravelMinutes: 15,
          startedAtMs: nowMs,
        );

        await Future<void>.delayed(const Duration(milliseconds: 10));

        await service.enqueueArrival(
          tripId: tripId,
          studentUid: studentUid,
          clientReportedArrivalAtMs: nowMs + 10,
        );

        final mockFirebaseService = FirebaseService.forTesting(
          currentUidOverride: () => studentUid,
          tripWriteOverride: (id, payload) async {},
        );

        // functions: null triggers direct fallback
        await service.drainQueue(
          firebaseService: mockFirebaseService,
          functions: null,
        );

        final queueAfter = await service.getPendingQueueItems();
        expect(queueAfter, isEmpty);
      },
    );

    test(
      'Direct Firestore fallback failed: retains arrival queue item as pending with retry backoff',
      () async {
        const tripId = 'trip_fallback_fail_002';
        const studentUid = 'student_fallback_002';
        final nowMs = DateTime.now().millisecondsSinceEpoch;

        await service.enqueueArrival(
          tripId: tripId,
          studentUid: studentUid,
          clientReportedArrivalAtMs: nowMs,
        );

        final mockFirebaseService = FirebaseService.forTesting(
          currentUidOverride: () => studentUid,
          tripWriteOverride: (id, payload) async {
            throw Exception('Simulated direct Firestore write failure');
          },
        );

        await service.drainQueue(
          firebaseService: mockFirebaseService,
          functions: null,
        );

        final queueAfter = await service.getPendingQueueItems();
        expect(queueAfter.length, 1);
        expect(
          queueAfter.single.actionType,
          OfflineQueueActionType.tripArrived,
        );
        expect(queueAfter.single.syncStatus, OfflineQueueSyncStatus.pending);
        expect(queueAfter.single.attemptCount, 1);
        expect(queueAfter.single.nextAttemptAtMs, greaterThan(nowMs));
      },
    );

    test(
      'Direct Firestore fallback pendingOrTimedOut/skipped: retains arrival queue item without false success',
      () async {
        const tripId = 'trip_fallback_timeout_003';
        const studentUid = 'student_fallback_003';
        final nowMs = DateTime.now().millisecondsSinceEpoch;

        await service.enqueueArrival(
          tripId: tripId,
          studentUid: studentUid,
          clientReportedArrivalAtMs: nowMs,
        );

        // FirebaseService without UID returns FirestoreWriteStatus.skipped
        final mockSkippedService = FirebaseService.forTesting(
          currentUidOverride: () => '',
        );

        await service.drainQueue(
          firebaseService: mockSkippedService,
          functions: null,
        );

        final queueAfterSkipped = await service.getPendingQueueItems();
        expect(queueAfterSkipped.length, 1);
        expect(
          queueAfterSkipped.single.actionType,
          OfflineQueueActionType.tripArrived,
        );
        expect(
          queueAfterSkipped.single.syncStatus,
          OfflineQueueSyncStatus.pending,
        );
      },
    );

    test(
      '3. Already-arrived idempotent replay: outcome already_arrived purges queue file cleanly',
      () async {
        const tripId = 'trip_idempotent_003';
        const studentUid = 'student_003';

        await service.enqueueArrival(
          tripId: tripId,
          studentUid: studentUid,
          clientReportedArrivalAtMs: DateTime.now().millisecondsSinceEpoch,
        );

        var callableInvocations = 0;
        final mockFunctions = MockFunctionsForTest(
          <T>(name, params) async {
            if (name == 'markTripArrived') {
              callableInvocations++;
              return _MockHttpsCallableResult<T>(
                <String, dynamic>{'outcome': 'already_arrived'} as T,
              );
            }
            throw UnimplementedError();
          },
        );

        await service.drainQueue(functions: mockFunctions);

        expect(callableInvocations, 1);
        final queueAfter = await service.getPendingQueueItems();
        expect(queueAfter.length, 0); // Purged cleanly on idempotent replay
      },
    );

    test(
      '4. Disk queue recovery after restart: queue items are reloaded from disk and processed in order',
      () async {
        const tripId = 'trip_restart_004';
        const studentUid = 'student_004';
        final nowMs = DateTime.now().millisecondsSinceEpoch;

        await service.enqueueTripUpsert(
          tripId: tripId,
          studentUid: studentUid,
          destination: 'Library',
          estimatedTravelMinutes: 10,
          startedAtMs: nowMs,
        );

        await service.enqueueArrival(
          tripId: tripId,
          studentUid: studentUid,
          clientReportedArrivalAtMs: nowMs + 5,
        );

        // Simulate app restart by instantiating a new service pointing to the same base directory
        final restartedService = OfflineSyncService();
        await restartedService.initialize(customBaseDir: tempDir);

        final restoredItems = await restartedService.getPendingQueueItems();
        expect(restoredItems.length, 2);
        expect(restoredItems.first.actionType, OfflineQueueActionType.tripUpsert);
        expect(restoredItems.last.actionType, OfflineQueueActionType.tripArrived);

        final mockFunctions = MockFunctionsForTest(
          <T>(name, params) async {
            return _MockHttpsCallableResult<T>(
              <String, dynamic>{'outcome': 'arrived'} as T,
            );
          },
        );

        final mockFirebaseService = FirebaseService.forTesting(
          tripWriteOverride: (id, payload) async {},
        );

        await restartedService.drainQueue(
          firebaseService: mockFirebaseService,
          functions: mockFunctions,
        );

        final queueAfter = await restartedService.getPendingQueueItems();
        expect(queueAfter.length, 0);
      },
    );

    test(
      '5. Bounded cleanup preserves newer tripUpsert and unrelated queue items',
      () async {
        const targetTripId = 'trip_target_005';
        const unrelatedTripId = 'trip_unrelated_999';
        const studentUid = 'student_005';
        final nowMs = DateTime.now().millisecondsSinceEpoch;

        // Preceding upsert for target trip (should be purged)
        await service.enqueueTripUpsert(
          tripId: targetTripId,
          studentUid: studentUid,
          destination: 'Home',
          estimatedTravelMinutes: 15,
          startedAtMs: nowMs,
        );

        await Future<void>.delayed(const Duration(milliseconds: 10));

        // Arrival for target trip
        final arrivalTimeMs = DateTime.now().millisecondsSinceEpoch;
        await service.enqueueArrival(
          tripId: targetTripId,
          studentUid: studentUid,
          clientReportedArrivalAtMs: arrivalTimeMs,
        );

        await Future<void>.delayed(const Duration(milliseconds: 10));

        // Newer upsert for target trip created AFTER arrival (e.g. subsequent trip update, should be PRESERVED)
        await service.enqueueTripUpsert(
          tripId: targetTripId,
          studentUid: studentUid,
          destination: 'Home Extended',
          estimatedTravelMinutes: 20,
          startedAtMs: DateTime.now().millisecondsSinceEpoch,
        );

        // Upsert for an unrelated trip (should be PRESERVED)
        await service.enqueueTripUpsert(
          tripId: unrelatedTripId,
          studentUid: studentUid,
          destination: 'Gym',
          estimatedTravelMinutes: 30,
          startedAtMs: DateTime.now().millisecondsSinceEpoch,
        );

        var queueBefore = await service.getPendingQueueItems();
        expect(queueBefore.length, 4);

        final mockFunctions = MockFunctionsForTest(
          <T>(name, params) async {
            return _MockHttpsCallableResult<T>(
              <String, dynamic>{'outcome': 'arrived'} as T,
            );
          },
        );

        final mockFirebaseService = FirebaseService.forTesting(
          currentUidOverride: () => studentUid,
          tripWriteOverride: (id, payload) async {
            throw Exception('Simulated write timeout on upserts');
          },
        );

        await service.drainQueue(
          firebaseService: mockFirebaseService,
          functions: mockFunctions,
        );

        final queueAfter = await service.getPendingQueueItems();
        expect(queueAfter.length, 2);
        expect(queueAfter.any((item) => item.tripId == unrelatedTripId), isTrue);
        expect(
          queueAfter.any(
            (item) =>
                item.tripId == targetTripId &&
                item.actionType == OfflineQueueActionType.tripUpsert &&
                item.createdAtMs > arrivalTimeMs,
          ),
          isTrue,
        );
      },
    );

    test(
      '6. Cold-start drain on empty queue completes instantly with zero errors',
      () async {
        final mockFunctions = MockFunctionsForTest(
          <T>(name, params) async {
            fail('Functions callable should not be invoked for an empty queue.');
          },
        );

        final itemsBefore = await service.getPendingQueueItems();
        expect(itemsBefore, isEmpty);

        await service.drainQueue(functions: mockFunctions);

        final itemsAfter = await service.getPendingQueueItems();
        expect(itemsAfter, isEmpty);
      },
    );

    test(
      '7. Shared static lock isolates concurrent drainQueue calls across separate service instances',
      () async {
        const tripId = 'trip_concurrent_007';
        const studentUid = 'student_007';

        await service.enqueueArrival(
          tripId: tripId,
          studentUid: studentUid,
          clientReportedArrivalAtMs: DateTime.now().millisecondsSinceEpoch,
        );

        final instanceA = OfflineSyncService();
        await instanceA.initialize(customBaseDir: tempDir);

        final instanceB = OfflineSyncService();
        await instanceB.initialize(customBaseDir: tempDir);

        var callCount = 0;
        final mockFunctions = MockFunctionsForTest(
          <T>(name, params) async {
            callCount++;
            await Future<void>.delayed(const Duration(milliseconds: 50));
            return _MockHttpsCallableResult<T>(
              <String, dynamic>{'outcome': 'arrived'} as T,
            );
          },
        );

        // Invoke drainQueue concurrently on instanceA and instanceB
        await Future.wait([
          instanceA.drainQueue(functions: mockFunctions),
          instanceB.drainQueue(functions: mockFunctions),
        ]);

        // Static shared lock guarantees only 1 invocation occurred
        expect(callCount, 1);

        final queueAfter = await service.getPendingQueueItems();
        expect(queueAfter, isEmpty);
      },
    );
  });

  group('Offline Emergency Event Queue & Recovery Tests', () {
    test(
      '8. enqueueEmergencyEvent persists durable queue item to disk with exact original eventId and payload',
      () async {
        final fb = FirebaseService.forTesting(
          currentUidOverride: () => 'test_student_uid',
        );

        final request = await fb.buildEmergencyEventRequest(
          eventId: FirebaseService.generateEmergencyEventId(),
          deviceId: 'local_device',
          tripId: '1700000000000',
          latitude: 14.5995,
          longitude: 120.9842,
          emergencyType: 'SOS',
          triggeredAtMs: DateTime.now().millisecondsSinceEpoch,
        );

        final queuedEventId = await service.enqueueEmergencyEvent(
          request,
          studentUid: 'test_student_uid',
        );

        expect(queuedEventId, request.eventId);

        final pendingItems = await service.getPendingEmergencyItems();
        expect(pendingItems.length, 1);
        expect(pendingItems.first.emergencyEventId, request.eventId);
        expect(pendingItems.first.emergencyType, 'SOS');
        expect(pendingItems.first.latitude, 14.5995);
        expect(pendingItems.first.longitude, 120.9842);
        expect(pendingItems.first.syncStatus, OfflineQueueSyncStatus.pending);
      },
    );

    test(
      '9. Cold-start process restart reloads pending emergency queue files from disk and drains queue on reconnection',
      () async {
        final fb = FirebaseService.forTesting(
          currentUidOverride: () => 'test_student_uid',
          emergencyCallableOverride: (name, payload) async => <String, dynamic>{
            'eventId': payload['eventId'],
            'caseId': payload['eventId'],
            'studentUid': 'test_student_uid',
            'tripLockRequired': true,
            'snapshotPolicyVersion': 1,
            'recordedAt': DateTime.now().millisecondsSinceEpoch,
            'recordingOutcome': 'recorded',
            'repeatCount': 1,
            'isRepeated': false,
          },
        );

        final request = await fb.buildEmergencyEventRequest(
          eventId: FirebaseService.generateEmergencyEventId(),
          deviceId: 'local_device',
          tripId: '1700000000000',
          latitude: 14.5,
          longitude: 120.9,
          emergencyType: 'SOS',
          triggeredAtMs: DateTime.now().millisecondsSinceEpoch,
        );

        await service.enqueueEmergencyEvent(request, studentUid: 'test_student_uid');

        // Simulate app process restart by instantiating new service pointing to same directory
        final restartedService = OfflineSyncService();
        await restartedService.initialize(customBaseDir: tempDir);

        final restoredItems = await restartedService.getPendingEmergencyItems();
        expect(restoredItems.length, 1);
        expect(restoredItems.first.emergencyEventId, request.eventId);

        // Network returns: drain emergency queue
        await restartedService.drainEmergencyQueue(firebaseService: fb);

        final remainingItems = await restartedService.getPendingEmergencyItems();
        expect(remainingItems, isEmpty);
      },
    );

    test(
      '10. Transient callable failure preserves queue file for backoff retry',
      () async {
        final fb = FirebaseService.forTesting(
          currentUidOverride: () => 'test_student_uid',
          emergencyCallableOverride: (name, payload) async =>
              throw Exception('Simulated network timeout'),
        );

        final request = await fb.buildEmergencyEventRequest(
          eventId: FirebaseService.generateEmergencyEventId(),
          deviceId: 'local_device',
          tripId: '1700000000000',
          latitude: 14.5,
          longitude: 120.9,
          emergencyType: 'SOS',
          triggeredAtMs: DateTime.now().millisecondsSinceEpoch,
        );

        await service.enqueueEmergencyEvent(request, studentUid: 'test_student_uid');

        await service.drainEmergencyQueue(firebaseService: fb);

        final pendingItems = await service.getPendingEmergencyItems();
        expect(pendingItems.length, 1);
        expect(pendingItems.first.attemptCount, 1);
        expect(pendingItems.first.syncStatus, OfflineQueueSyncStatus.pending);
        expect(pendingItems.first.lastErrorCode, contains('Simulated network timeout'));
      },
    );

    test(
      '11. Shared in-flight lock isolates concurrent drainEmergencyQueue calls across instances',
      () async {
        var callCount = 0;
        final fb = FirebaseService.forTesting(
          currentUidOverride: () => 'test_student_uid',
          emergencyCallableOverride: (name, payload) async {
            callCount++;
            await Future<void>.delayed(const Duration(milliseconds: 50));
            return <String, dynamic>{
              'eventId': payload['eventId'],
              'caseId': payload['eventId'],
              'studentUid': 'test_student_uid',
              'tripLockRequired': true,
              'snapshotPolicyVersion': 1,
              'recordedAt': DateTime.now().millisecondsSinceEpoch,
              'recordingOutcome': 'recorded',
            };
          },
        );

        final request = await fb.buildEmergencyEventRequest(
          eventId: FirebaseService.generateEmergencyEventId(),
          deviceId: 'local_device',
          tripId: '',
          latitude: null,
          longitude: null,
          emergencyType: 'SOS',
          triggeredAtMs: DateTime.now().millisecondsSinceEpoch,
        );

        await service.enqueueEmergencyEvent(request, studentUid: 'test_student_uid');

        final instanceA = OfflineSyncService();
        await instanceA.initialize(customBaseDir: tempDir);

        final instanceB = OfflineSyncService();
        await instanceB.initialize(customBaseDir: tempDir);

        await Future.wait([
          instanceA.drainEmergencyQueue(firebaseService: fb),
          instanceB.drainEmergencyQueue(firebaseService: fb),
        ]);

        expect(callCount, 1);
        final remaining = await service.getPendingEmergencyItems();
        expect(remaining, isEmpty);
      },
    );

    test(
      '12. Repeated offline queue replay of an event whose case was resolved on server purges queue file and does not restore local lock',
      () async {
        const studentUid = 'test_student_resolved_uid';
        const storage = LocalStorageService();

        final fb = FirebaseService.forTesting(
          currentUidOverride: () => studentUid,
          emergencyCallableOverride: (name, payload) async => <String, dynamic>{
            'eventId': payload['eventId'],
            'caseId': payload['eventId'],
            'studentUid': studentUid,
            'status': 'resolved',
            'tripLockRequired': true,
            'snapshotPolicyVersion': 1,
            'recordedAt': DateTime.now().millisecondsSinceEpoch,
            'recordingOutcome': 'recorded',
          },
        );

        final request = await fb.buildEmergencyEventRequest(
          eventId: FirebaseService.generateEmergencyEventId(),
          deviceId: 'local_device',
          tripId: '1700000000000',
          latitude: 14.5,
          longitude: 120.9,
          emergencyType: 'SOS',
          triggeredAtMs: DateTime.now().millisecondsSinceEpoch,
        );

        await service.enqueueEmergencyEvent(request, studentUid: studentUid);

        // First queue drain: processes resolved case receipt
        await service.drainEmergencyQueue(firebaseService: fb);

        final pendingAfterFirstDrain = await service.getPendingEmergencyItems();
        expect(pendingAfterFirstDrain, isEmpty); // Queue file purged cleanly

        // Second queue drain / restart replay: queue is empty, no re-locking occurs
        final restartedService = OfflineSyncService();
        await restartedService.initialize(customBaseDir: tempDir);
        await restartedService.drainEmergencyQueue(firebaseService: fb);

        final pendingAfterSecondDrain = await restartedService.getPendingEmergencyItems();
        expect(pendingAfterSecondDrain, isEmpty);

        final localLocks = await storage.readEmergencyTripLockCaseIds(studentUid: studentUid);
        expect(localLocks ?? const [], isNot(contains(request.eventId)));
      },
    );
  });
}
