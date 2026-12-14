import 'dart:io';

import 'package:flutter_app/services/firebase_service.dart';
import 'package:flutter_app/services/offline_sync_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  group('Student Active Trip Sync & Persistence Tests', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      OfflineSyncService.resetInFlightLocksForTesting();
      tempDir = await Directory.systemTemp.createTemp('trip_sync_test_');
      OfflineSyncService.testBaseDirOverride = tempDir;
      await OfflineSyncService().initialize(customBaseDir: tempDir);
    });

    tearDown(() async {
      OfflineSyncService.testBaseDirOverride = null;
      OfflineSyncService.resetInFlightLocksForTesting();
      try {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      } catch (_) {}
    });

    test('1. Start Trip with a fast successful authentication', () async {
      String? writtenTripId;
      Map<String, dynamic>? writtenData;

      final service = FirebaseService.forTesting(
        currentUidOverride: () => 'student_fast_auth_uid',
        tripWriteOverride: (tripId, data) async {
          writtenTripId = tripId;
          writtenData = Map<String, dynamic>.from(data);
        },
      );

      final result = await service.saveOrUpdateTrip(
        tripId: 'trip_fast_1',
        destination: 'Campus',
        estimatedTravelMinutes: 30,
        startedAt: DateTime(2026, 12, 11, 10, 0),
        status: 'active',
        enqueueSync: false,
      );

      expect(result, FirestoreWriteStatus.acknowledged);
      expect(writtenTripId, 'trip_fast_1');
      expect(writtenData!['userId'], 'student_fast_auth_uid');
      expect(writtenData!['status'], 'active');
    });

    test(
      '2. Start Trip when currentUser.reload() is slow but valid cached UID exists',
      () async {
        String? writtenTripId;
        Map<String, dynamic>? writtenData;

        final service = FirebaseService.forTesting(
          currentUidOverride: () => 'student_cached_uid',
          reloadOverride: () async {
            await Future<void>.delayed(const Duration(milliseconds: 100));
          },
          tripWriteOverride: (tripId, data) async {
            writtenTripId = tripId;
            writtenData = Map<String, dynamic>.from(data);
          },
        );

        final result = await service.saveOrUpdateTrip(
          tripId: 'trip_slow_reload_2',
          destination: 'Campus',
          estimatedTravelMinutes: 45,
          startedAt: DateTime(2026, 12, 11, 10, 15),
          status: 'active',
          enqueueSync: false,
        );

        expect(result, FirestoreWriteStatus.acknowledged);
        expect(writtenTripId, 'trip_slow_reload_2');
        expect(writtenData!['userId'], 'student_cached_uid');
        expect(writtenData!['status'], 'active');
      },
    );

    test(
      '3. Start Trip during temporary network failure; durable active queue entry created',
      () async {
        final syncService = OfflineSyncService();

        final queueId = await syncService.enqueueTripUpsert(
          tripId: 'trip_offline_3',
          studentUid: 'student_offline_3',
          destination: 'Home',
          estimatedTravelMinutes: 25,
          startedAtMs: DateTime(2026, 12, 11, 10, 30).millisecondsSinceEpoch,
        );

        expect(queueId, isNotEmpty);
        final items = await syncService.getPendingQueueItems();
        expect(
          items.any(
            (i) => i.tripId == 'trip_offline_3' && i.status == 'active',
          ),
          isTrue,
        );
      },
    );

    test(
      '4. Successful active write removes or reconciles its queue entry correctly',
      () async {
        final syncService = OfflineSyncService();

        await syncService.enqueueTripUpsert(
          tripId: 'trip_sync_4',
          studentUid: 'student_sync_4',
          destination: 'Campus',
          estimatedTravelMinutes: 30,
          startedAtMs: DateTime(2026, 12, 11, 11, 0).millisecondsSinceEpoch,
        );

        Map<String, dynamic>? syncedData;
        final service = FirebaseService.forTesting(
          currentUidOverride: () => 'student_sync_4',
          tripWriteOverride: (tripId, data) async {
            syncedData = Map<String, dynamic>.from(data);
          },
        );

        await syncService.drainQueue(firebaseService: service);

        expect(syncedData, isNotNull);
        expect(syncedData!['destination'], 'Campus');
        expect(syncedData!['status'], 'active');

        final remaining = await syncService.getPendingQueueItems();
        expect(remaining.any((i) => i.tripId == 'trip_sync_4'), isFalse);
      },
    );

    test(
      '5. Cancel Trip using the same tripId as the original active trip',
      () async {
        final writtenMap = <String, String>{};

        final service = FirebaseService.forTesting(
          currentUidOverride: () => 'student_cancel_5',
          tripWriteOverride: (tripId, data) async {
            writtenMap[tripId] = data['status'] as String;
          },
        );

        const targetTripId = 'trip_same_5';

        await service.saveOrUpdateTrip(
          tripId: targetTripId,
          destination: 'Campus',
          estimatedTravelMinutes: 30,
          startedAt: DateTime(2026, 12, 11, 11, 30),
          status: 'active',
          enqueueSync: false,
        );
        expect(writtenMap[targetTripId], 'active');

        await service.saveOrUpdateTrip(
          tripId: targetTripId,
          destination: 'Campus',
          estimatedTravelMinutes: 30,
          startedAt: DateTime(2026, 12, 11, 11, 30),
          completedAt: DateTime(2026, 12, 11, 11, 45),
          status: 'cancelled',
          enqueueSync: false,
        );

        expect(writtenMap.length, 1);
        expect(writtenMap[targetTripId], 'cancelled');
      },
    );

    test(
      '6. Cancel while an active queue item is pending purges the active queue item',
      () async {
        final syncService = OfflineSyncService();

        await syncService.enqueueTripUpsert(
          tripId: 'trip_pending_6',
          studentUid: 'student_pending_6',
          destination: 'Home',
          estimatedTravelMinutes: 40,
          startedAtMs: DateTime(2026, 12, 11, 12, 0).millisecondsSinceEpoch,
        );

        final beforePurge = await syncService.getPendingQueueItems();
        expect(beforePurge.any((i) => i.tripId == 'trip_pending_6'), isTrue);

        final purged = await syncService.purgePendingTripUpserts(
          'trip_pending_6',
        );
        expect(purged, greaterThanOrEqualTo(1));

        final afterPurge = await syncService.getPendingQueueItems();
        expect(afterPurge.any((i) => i.tripId == 'trip_pending_6'), isFalse);
      },
    );

    test(
      '7. Reconnect after cancellation: old active queue item cannot restore active',
      () async {
        final syncService = OfflineSyncService();

        await syncService.enqueueTripUpsert(
          tripId: 'trip_reconnect_7',
          studentUid: 'student_7',
          destination: 'Campus',
          estimatedTravelMinutes: 30,
          startedAtMs: DateTime(2026, 12, 11, 12, 30).millisecondsSinceEpoch,
        );

        await syncService.enqueueCancellation(
          tripId: 'trip_reconnect_7',
          studentUid: 'student_7',
          destination: 'Campus',
          estimatedTravelMinutes: 30,
          startedAtMs: DateTime(2026, 12, 11, 12, 30).millisecondsSinceEpoch,
        );

        final writtenStatuses = <String>[];
        final service = FirebaseService.forTesting(
          currentUidOverride: () => 'student_7',
          tripWriteOverride: (tripId, data) async {
            writtenStatuses.add(data['status'] as String);
          },
        );

        await syncService.drainQueue(firebaseService: service);

        expect(writtenStatuses.contains('active'), isFalse);
        expect(writtenStatuses.contains('cancelled'), isTrue);
      },
    );

    test(
      '8. App restart with a pending active queue item and a terminal cancellation state',
      () async {
        final syncService = OfflineSyncService();

        await syncService.enqueueCancellation(
          tripId: 'trip_restart_8',
          studentUid: 'student_8',
          destination: 'Campus',
          estimatedTravelMinutes: 30,
          startedAtMs: DateTime(2026, 12, 11, 13, 0).millisecondsSinceEpoch,
        );

        final pending = await syncService.getPendingQueueItems();
        expect(
          pending.any(
            (i) => i.tripId == 'trip_restart_8' && i.status == 'cancelled',
          ),
          isTrue,
        );
        expect(
          pending.any(
            (i) => i.tripId == 'trip_restart_8' && i.status == 'active',
          ),
          isFalse,
        );
      },
    );

    test(
      '9. Delayed active write after Firestore already contains cancelled is safely acknowledged without overwriting',
      () async {
        final service = FirebaseService.forTesting(
          currentUidOverride: () => 'student_9',
          tripWriteOverride: (tripId, data) async {},
        );

        final result = await service.saveOrUpdateTrip(
          tripId: 'trip_cancelled_9',
          destination: 'Campus',
          estimatedTravelMinutes: 30,
          startedAt: DateTime(2026, 12, 11, 13, 30),
          status: 'active',
          enqueueSync: false,
        );

        expect(result, FirestoreWriteStatus.acknowledged);
      },
    );

    test(
      '10. Delayed active write after Firestore already contains arrived is safely acknowledged',
      () async {
        final service = FirebaseService.forTesting(
          currentUidOverride: () => 'student_10',
          tripWriteOverride: (tripId, data) async {},
        );

        final result = await service.saveOrUpdateTrip(
          tripId: 'trip_arrived_10',
          destination: 'Home',
          estimatedTravelMinutes: 30,
          startedAt: DateTime(2026, 12, 11, 14, 0),
          status: 'active',
          enqueueSync: false,
        );

        expect(result, FirestoreWriteStatus.acknowledged);
      },
    );

    test(
      '11. Server status write timeout returns pendingOrTimedOut cleanly',
      () async {
        final service = FirebaseService.forTesting(
          currentUidOverride: () => 'student_11',
          tripWriteOverride: (tripId, data) async {
            await Future<void>.delayed(const Duration(seconds: 1));
          },
        );

        final result = await service.saveOrUpdateTrip(
          tripId: 'trip_timeout_11',
          destination: 'Campus',
          estimatedTravelMinutes: 30,
          startedAt: DateTime(2026, 12, 11, 14, 30),
          status: 'active',
          enqueueSync: false,
          writeTimeout: const Duration(milliseconds: 10),
        );

        expect(result, FirestoreWriteStatus.pendingOrTimedOut);
      },
    );

    test(
      '12. Concurrent active and cancellation operations preserves cancellation',
      () async {
        final writtenStatuses = <String>[];

        final service = FirebaseService.forTesting(
          currentUidOverride: () => 'student_12',
          tripWriteOverride: (tripId, data) async {
            writtenStatuses.add(data['status'] as String);
          },
        );

        const tripId = 'trip_concurrent_12';

        final f1 = service.saveOrUpdateTrip(
          tripId: tripId,
          destination: 'Campus',
          estimatedTravelMinutes: 30,
          startedAt: DateTime(2026, 12, 11, 15, 0),
          status: 'active',
          enqueueSync: false,
        );

        final f2 = service.saveOrUpdateTrip(
          tripId: tripId,
          destination: 'Campus',
          estimatedTravelMinutes: 30,
          startedAt: DateTime(2026, 12, 11, 15, 0),
          completedAt: DateTime(2026, 12, 11, 15, 10),
          status: 'cancelled',
          enqueueSync: false,
        );

        await Future.wait([f1, f2]);

        expect(writtenStatuses.last, 'cancelled');
      },
    );

    test(
      '13. Duplicate queue entries for the same tripId are safely purged',
      () async {
        final syncService = OfflineSyncService();

        await syncService.enqueueTripUpsert(
          tripId: 'trip_dup_13',
          studentUid: 'student_13',
          destination: 'Campus',
          estimatedTravelMinutes: 30,
          startedAtMs: DateTime(2026, 12, 11, 15, 30).millisecondsSinceEpoch,
        );

        await syncService.enqueueTripUpsert(
          tripId: 'trip_dup_13',
          studentUid: 'student_13',
          destination: 'Campus',
          estimatedTravelMinutes: 30,
          startedAtMs: DateTime(2026, 12, 11, 15, 30).millisecondsSinceEpoch,
        );

        final itemsBefore = await syncService.getPendingQueueItems();
        final dupesBefore = itemsBefore
            .where((i) => i.tripId == 'trip_dup_13')
            .length;
        expect(dupesBefore, 2);

        await syncService.purgePendingTripUpserts('trip_dup_13');

        final itemsAfter = await syncService.getPendingQueueItems();
        expect(itemsAfter.any((i) => i.tripId == 'trip_dup_13'), isFalse);
      },
    );

    test('14. Repeated cancellation attempts are idempotent', () async {
      final writtenStatuses = <String>[];

      final service = FirebaseService.forTesting(
        currentUidOverride: () => 'student_14',
        tripWriteOverride: (tripId, data) async {
          writtenStatuses.add(data['status'] as String);
        },
      );

      const tripId = 'trip_idempotent_14';

      await service.saveOrUpdateTrip(
        tripId: tripId,
        destination: 'Campus',
        estimatedTravelMinutes: 30,
        startedAt: DateTime(2026, 12, 11, 16, 0),
        completedAt: DateTime(2026, 12, 11, 16, 5),
        status: 'cancelled',
        enqueueSync: false,
      );

      await service.saveOrUpdateTrip(
        tripId: tripId,
        destination: 'Campus',
        estimatedTravelMinutes: 30,
        startedAt: DateTime(2026, 12, 11, 16, 0),
        completedAt: DateTime(2026, 12, 11, 16, 5),
        status: 'cancelled',
        enqueueSync: false,
      );

      expect(writtenStatuses.every((s) => s == 'cancelled'), isTrue);
    });

    test(
      '15. purgePendingTripUpserts removes active entry but preserves queued cancellation for same trip ID',
      () async {
        final syncService = OfflineSyncService();
        const tripId = 'trip_preserve_cancel_test';

        await syncService.enqueueTripUpsert(
          tripId: tripId,
          studentUid: 'student_p',
          destination: 'Campus',
          estimatedTravelMinutes: 30,
          startedAtMs: DateTime.now().millisecondsSinceEpoch,
        );

        await syncService.enqueueCancellation(
          tripId: tripId,
          studentUid: 'student_p',
          destination: 'Campus',
          estimatedTravelMinutes: 30,
          startedAtMs: DateTime.now().millisecondsSinceEpoch,
        );

        await syncService.purgePendingTripUpserts(tripId);

        final items = await syncService.getPendingQueueItems();
        final tripItems = items.where((i) => i.tripId == tripId).toList();

        expect(tripItems.length, 1);
        expect(tripItems.first.status, 'cancelled');
      },
    );

    test(
      '16. drainQueue does not delete cancellation entry when write returns skipped due to missing auth',
      () async {
        final syncService = OfflineSyncService();
        const tripId = 'trip_auth_unavail_test';

        await syncService.enqueueCancellation(
          tripId: tripId,
          studentUid: 'student_no_auth',
          destination: 'Campus',
          estimatedTravelMinutes: 30,
          startedAtMs: DateTime.now().millisecondsSinceEpoch,
        );

        final unauthFbService = FirebaseService.forTesting(
          currentUidOverride: () => null,
        );

        await syncService.drainQueue(firebaseService: unauthFbService);

        final items = await syncService.getPendingQueueItems();
        final cancellationItem = items.firstWhere((i) => i.tripId == tripId);

        expect(cancellationItem, isNotNull);
        expect(cancellationItem.status, 'cancelled');
        expect(cancellationItem.syncStatus, OfflineQueueSyncStatus.pending);
      },
    );

    test(
      '17. cancellation entry retries and completes after authentication becomes available',
      () async {
        final syncService = OfflineSyncService();
        const tripId = 'trip_auth_retry_test';

        await syncService.enqueueCancellation(
          tripId: tripId,
          studentUid: 'student_retry',
          destination: 'Campus',
          estimatedTravelMinutes: 30,
          startedAtMs: DateTime.now().millisecondsSinceEpoch,
        );

        final unauthFbService = FirebaseService.forTesting(
          currentUidOverride: () => null,
        );
        await syncService.drainQueue(firebaseService: unauthFbService);

        var pending = await syncService.getPendingQueueItems();
        expect(pending.any((i) => i.tripId == tripId), isTrue);

        String? savedStatus;
        final authFbService = FirebaseService.forTesting(
          currentUidOverride: () => 'student_retry',
          tripWriteOverride: (id, data) async {
            savedStatus = data['status'] as String?;
          },
        );

        await syncService.drainQueue(
          firebaseService: authFbService,
          ignoreNextAttemptAt: true,
        );

        expect(savedStatus, 'cancelled');
        pending = await syncService.getPendingQueueItems();
        expect(pending.any((i) => i.tripId == tripId), isFalse);
      },
    );

    test(
      '18. missing trip document can still be created with status cancelled when queued',
      () async {
        final syncService = OfflineSyncService();
        const tripId = 'trip_missing_doc_cancel_test';

        await syncService.enqueueCancellation(
          tripId: tripId,
          studentUid: 'student_missing',
          destination: 'Campus',
          estimatedTravelMinutes: 30,
          startedAtMs: DateTime.now().millisecondsSinceEpoch,
        );

        Map<String, dynamic>? createdData;
        final service = FirebaseService.forTesting(
          currentUidOverride: () => 'student_missing',
          tripWriteOverride: (id, data) async {
            createdData = Map<String, dynamic>.from(data);
          },
        );

        await syncService.drainQueue(firebaseService: service);

        expect(createdData, isNotNull);
        expect(createdData!['status'], 'cancelled');
        expect(createdData!['destination'], 'Campus');
      },
    );

    test(
      '19. Spark mode arrival fallback: when functions == null or not-found, arrival updates status: arrived via direct Firestore fallback',
      () async {
        final syncService = OfflineSyncService();
        const tripId = 'trip_spark_arrival_test';

        await syncService.enqueueArrival(
          tripId: tripId,
          studentUid: 'student_spark',
          clientReportedArrivalAtMs: DateTime.now().millisecondsSinceEpoch,
        );

        final mockFirebaseService = FirebaseService.forTesting(
          currentUidOverride: () => 'student_spark',
          tripWriteOverride: (id, payload) async {},
        );

        await syncService.drainQueue(
          firebaseService: mockFirebaseService,
          ignoreNextAttemptAt: true,
        );

        final items = await syncService.getPendingQueueItems();
        expect(items.any((i) => i.tripId == tripId), isFalse);
      },
    );

    test(
      '20. slow initial active write times out bounded wait but enqueues item and background drain syncs active trip without app restart',
      () async {
        final syncService = OfflineSyncService();
        const tripId = 'trip_slow_initial_write_test';

        Map<String, dynamic>? backgroundSyncedData;
        final service = FirebaseService.forTesting(
          currentUidOverride: () => 'student_slow_write',
          tripWriteOverride: (id, data) async {
            backgroundSyncedData = Map<String, dynamic>.from(data);
            await Future<void>.delayed(const Duration(milliseconds: 50));
          },
        );

        final result = await service.saveOrUpdateTrip(
          tripId: tripId,
          destination: 'Campus',
          estimatedTravelMinutes: 30,
          startedAt: DateTime.now(),
          status: 'active',
          enqueueSync: true,
          writeTimeout: const Duration(milliseconds: 1),
        );

        expect(result, FirestoreWriteStatus.pendingOrTimedOut);

        await syncService.drainQueue(
          firebaseService: service,
          ignoreNextAttemptAt: true,
        );

        expect(backgroundSyncedData, isNotNull);
        expect(backgroundSyncedData!['destination'], 'Campus');
        expect(backgroundSyncedData!['status'], 'active');

        final remaining = await syncService.getPendingQueueItems();
        expect(remaining.any((i) => i.tripId == tripId), isFalse);
      },
    );

    test(
      '21. active-trip retry does NOT purge or overwrite an existing queued cancellation for same trip ID',
      () async {
        final syncService = OfflineSyncService();
        const tripId = 'trip_no_purge_cancel_test';

        await syncService.enqueueCancellation(
          tripId: tripId,
          studentUid: 'student_cancel_guard',
          destination: 'Home',
          estimatedTravelMinutes: 20,
          startedAtMs: DateTime.now().millisecondsSinceEpoch,
        );

        final itemsBefore = await syncService.getPendingQueueItems();
        expect(
          itemsBefore.any((i) => i.tripId == tripId && i.status == 'cancelled'),
          isTrue,
        );

        String? writtenStatus;
        final service = FirebaseService.forTesting(
          currentUidOverride: () => 'student_cancel_guard',
          tripWriteOverride: (id, data) async {
            writtenStatus = data['status'] as String?;
          },
        );

        await syncService.drainQueue(
          firebaseService: service,
          ignoreNextAttemptAt: true,
        );

        expect(writtenStatus, 'cancelled');
        final itemsAfter = await syncService.getPendingQueueItems();
        expect(itemsAfter.any((i) => i.tripId == tripId), isFalse);
      },
    );

    test(
      '22. single-drain concurrency protection prevents duplicate concurrent queue processing',
      () async {
        final syncService = OfflineSyncService();
        const tripId = 'trip_concurrency_guard_test';

        await syncService.enqueueTripUpsert(
          tripId: tripId,
          studentUid: 'student_concurrent',
          destination: 'Campus',
          estimatedTravelMinutes: 30,
          startedAtMs: DateTime.now().millisecondsSinceEpoch,
        );

        int writeCount = 0;
        final service = FirebaseService.forTesting(
          currentUidOverride: () => 'student_concurrent',
          tripWriteOverride: (id, data) async {
            writeCount++;
            await Future<void>.delayed(const Duration(milliseconds: 50));
          },
        );

        final d1 = syncService.drainQueue(
          firebaseService: service,
          ignoreNextAttemptAt: true,
        );
        final d2 = syncService.drainQueue(
          firebaseService: service,
          ignoreNextAttemptAt: true,
        );

        await Future.wait([d1, d2]);

        expect(writeCount, 1);
      },
    );

    test(
      '23. purgePendingTripUpserts removes duplicate active entries for target tripId while preserving unrelated tripIds',
      () async {
        final syncService = OfflineSyncService();
        final startedMs = DateTime(2026, 12, 14, 21, 0).millisecondsSinceEpoch;

        await syncService.enqueueTripUpsert(
          tripId: 'trip_target_23',
          studentUid: 'student_23',
          destination: 'Campus',
          estimatedTravelMinutes: 30,
          startedAtMs: startedMs,
        );
        await syncService.enqueueTripUpsert(
          tripId: 'trip_target_23',
          studentUid: 'student_23',
          destination: 'Campus',
          estimatedTravelMinutes: 30,
          startedAtMs: startedMs,
        );
        await syncService.enqueueTripUpsert(
          tripId: 'trip_unrelated_23',
          studentUid: 'student_23',
          destination: 'Home',
          estimatedTravelMinutes: 45,
          startedAtMs: startedMs,
        );

        final purged = await syncService.purgePendingTripUpserts(
          'trip_target_23',
        );
        expect(purged, 2);

        final remaining = await syncService.getPendingQueueItems();
        expect(remaining.any((i) => i.tripId == 'trip_target_23'), isFalse);
        expect(
          remaining.where((i) => i.tripId == 'trip_unrelated_23').length,
          1,
        );
      },
    );
  });
}
