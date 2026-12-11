import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parent_app/services/parent_emergency_lifecycle_service.dart';
import 'package:parent_app/services/parent_student_data_service.dart';

void main() {
  final baseTriggered = DateTime.utc(2026, 12, 7, 5, 0, 0);
  final baseCreated = DateTime.utc(2026, 12, 7, 5, 0, 2);
  final baseUpdated = DateTime.utc(2026, 12, 7, 5, 1, 0);

  Map<String, dynamic> validCaseMap({
    String eventId = 'evt_case_1',
    String studentUid = 'student-uid-1',
    String tripId = 'trip-1',
    String emergencyType = 'SOS',
    dynamic triggeredAt,
    String status = 'new',
    bool tripLockRequired = true,
    dynamic createdAt,
    dynamic updatedAt,
    dynamic latitude,
    dynamic longitude,
    dynamic seenAt,
    String? seenByParentUid,
    dynamic acknowledgedAt,
    String? acknowledgedByParentUid,
    dynamic resolvedAt,
    String? resolvedByParentUid,
  }) {
    return <String, dynamic>{
      'eventId': eventId,
      'studentUid': studentUid,
      'tripId': tripId,
      'emergencyType': emergencyType,
      'triggeredAt': triggeredAt ?? Timestamp.fromDate(baseTriggered),
      'status': status,
      'tripLockRequired': tripLockRequired,
      'createdAt': createdAt ?? Timestamp.fromDate(baseCreated),
      'updatedAt': updatedAt ?? Timestamp.fromDate(baseUpdated),
      'latitude': ?latitude,
      'longitude': ?longitude,
      'seenAt': ?seenAt,
      'seenByParentUid': ?seenByParentUid,
      'acknowledgedAt': ?acknowledgedAt,
      'acknowledgedByParentUid': ?acknowledgedByParentUid,
      'resolvedAt': ?resolvedAt,
      'resolvedByParentUid': ?resolvedByParentUid,
    };
  }

  Map<String, dynamic> validReceiptMap({
    String caseId = 'evt_case_1',
    String eventId = 'evt_case_1',
    String studentUid = 'student-uid-1',
    String status = 'seen',
    bool tripLockRequired = true,
    int activeEmergencyCaseCount = 1,
    int updatedAtMs = 1796600000000,
  }) {
    return <String, dynamic>{
      'caseId': caseId,
      'eventId': eventId,
      'studentUid': studentUid,
      'status': status,
      'tripLockRequired': tripLockRequired,
      'activeEmergencyCaseCount': activeEmergencyCaseCount,
      'updatedAt': updatedAtMs,
    };
  }

  group('watchStudentEmergencyCases stream', () {
    test(
      'emits loading then loaded with correct studentUid filter, createdAt DESC order, and metadata',
      () async {
        StudentQuerySpec? capturedSpec;
        final controller = StreamController<RawFirestoreQuerySnapshot>();
        final service = ParentEmergencyLifecycleService.forTesting(
          watchQueryOverride: (spec) {
            capturedSpec = spec;
            return controller.stream;
          },
        );

        final snapshots = <StudentDataSnapshot<ParentEmergencyCaseRecord>>[];
        final sub = service
            .watchStudentEmergencyCases('  student-uid-1  ', limit: 25)
            .listen(snapshots.add);

        await Future<void>.delayed(Duration.zero);
        expect(capturedSpec, isNotNull);
        expect(capturedSpec!.collection, 'emergency_cases');
        expect(capturedSpec!.studentUid, 'student-uid-1');
        expect(capturedSpec!.orderByField, 'createdAt');
        expect(capturedSpec!.descending, isTrue);
        expect(capturedSpec!.limit, 25);
        expect(capturedSpec!.includeMetadataChanges, isTrue);

        expect(snapshots.length, 1);
        expect(snapshots.first.isLoading, isTrue);

        controller.add(
          RawFirestoreQuerySnapshot(
            isFromCache: true,
            hasPendingWrites: true,
            docs: [
              RawFirestoreDoc(
                id: 'evt_newer',
                data: validCaseMap(
                  eventId: 'evt_newer',
                  status: 'seen',
                  latitude: 14.8172,
                  longitude: 120.9565,
                  createdAt: Timestamp.fromDate(
                    baseCreated.add(const Duration(minutes: 5)),
                  ),
                ),
              ),
              RawFirestoreDoc(
                id: 'evt_older',
                data: validCaseMap(
                  eventId: 'evt_older',
                  status: 'resolved',
                  tripLockRequired: true,
                  createdAt: Timestamp.fromDate(baseCreated),
                ),
              ),
            ],
          ),
        );
        await Future<void>.delayed(Duration.zero);

        expect(snapshots.length, 2);
        final loaded = snapshots.last;
        expect(loaded.isLoaded, isTrue);
        expect(loaded.isFromCache, isTrue);
        expect(loaded.hasPendingWrites, isTrue);
        expect(loaded.items.length, 2);
        expect(loaded.items[0].caseId, 'evt_newer');
        expect(loaded.items[0].status, ParentEmergencyCaseStatus.seen);
        expect(loaded.items[0].hasValidCoordinates, isTrue);
        expect(loaded.items[1].caseId, 'evt_older');
        expect(loaded.items[1].status, ParentEmergencyCaseStatus.resolved);

        await sub.cancel();
        await controller.close();
      },
    );

    test('emits empty loaded snapshot when no emergency cases exist', () async {
      final controller = StreamController<RawFirestoreQuerySnapshot>();
      final service = ParentEmergencyLifecycleService.forTesting(
        watchQueryOverride: (_) => controller.stream,
      );

      final snapshots = <StudentDataSnapshot<ParentEmergencyCaseRecord>>[];
      final sub = service
          .watchStudentEmergencyCases('student-uid-1')
          .listen(snapshots.add);

      await Future<void>.delayed(Duration.zero);
      controller.add(
        const RawFirestoreQuerySnapshot(docs: [], isFromCache: false),
      );
      await Future<void>.delayed(Duration.zero);

      expect(snapshots.last.isLoaded, isTrue);
      expect(snapshots.last.isEmpty, isTrue);
      expect(snapshots.last.isServerConfirmed, isTrue);

      await sub.cancel();
      await controller.close();
    });

    test('rejects empty studentUid immediately with invalidStudentUid error', () async {
      var watchCalled = false;
      final service = ParentEmergencyLifecycleService.forTesting(
        watchQueryOverride: (_) {
          watchCalled = true;
          return const Stream<RawFirestoreQuerySnapshot>.empty();
        },
      );

      final snapshots = await service.watchStudentEmergencyCases('   ').toList();
      expect(watchCalled, isFalse);
      expect(snapshots.length, 1);
      expect(snapshots.first.isError, isTrue);
      expect(
        snapshots.first.errorCode,
        StudentDataErrorCode.invalidStudentUid,
      );
    });

    test('filters out malformed and foreign-student documents', () async {
      final controller = StreamController<RawFirestoreQuerySnapshot>();
      final service = ParentEmergencyLifecycleService.forTesting(
        watchQueryOverride: (_) => controller.stream,
      );

      final snapshots = <StudentDataSnapshot<ParentEmergencyCaseRecord>>[];
      final sub = service
          .watchStudentEmergencyCases('student-uid-1')
          .listen(snapshots.add);

      await Future<void>.delayed(Duration.zero);
      controller.add(
        RawFirestoreQuerySnapshot(
          isFromCache: false,
          docs: [
            RawFirestoreDoc(
              id: 'evt_valid',
              data: validCaseMap(
                eventId: 'evt_valid',
                studentUid: 'student-uid-1',
              ),
            ),
            RawFirestoreDoc(
              id: 'evt_foreign',
              data: validCaseMap(
                eventId: 'evt_foreign',
                studentUid: 'student-uid-OTHER',
              ),
            ),
            const RawFirestoreDoc(
              id: 'evt_malformed',
              data: {'studentUid': 'student-uid-1'},
            ),
          ],
        ),
      );
      await Future<void>.delayed(Duration.zero);

      final loaded = snapshots.last;
      expect(loaded.isLoaded, isTrue);
      expect(loaded.items.length, 1);
      expect(loaded.items.first.caseId, 'evt_valid');
      expect(loaded.skippedMalformedCount, 2);

      await sub.cancel();
      await controller.close();
    });

    test('surfaces permission-denied and unavailable stream errors explicitly', () async {
      final permController = StreamController<RawFirestoreQuerySnapshot>();
      final unavailController = StreamController<RawFirestoreQuerySnapshot>();
      var callCount = 0;

      final service = ParentEmergencyLifecycleService.forTesting(
        watchQueryOverride: (_) {
          callCount++;
          return callCount == 1
              ? permController.stream
              : unavailController.stream;
        },
      );

      final permSnapshots = <StudentDataSnapshot<ParentEmergencyCaseRecord>>[];
      final permSub = service
          .watchStudentEmergencyCases('student-uid-1')
          .listen(permSnapshots.add);
      await Future<void>.delayed(Duration.zero);
      permController.addError(
        FirebaseException(
          plugin: 'cloud_firestore',
          code: 'permission-denied',
          message: 'Missing or insufficient permissions.',
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(permSnapshots.last.isError, isTrue);
      expect(permSnapshots.last.isPermissionDenied, isTrue);
      expect(permSnapshots.last.items, isEmpty);

      final unavailSnapshots =
          <StudentDataSnapshot<ParentEmergencyCaseRecord>>[];
      final unavailSub = service
          .watchStudentEmergencyCases('student-uid-1')
          .listen(unavailSnapshots.add);
      await Future<void>.delayed(Duration.zero);
      unavailController.addError(
        FirebaseException(
          plugin: 'cloud_firestore',
          code: 'unavailable',
          message: 'Service unavailable.',
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(unavailSnapshots.last.isError, isTrue);
      expect(
        unavailSnapshots.last.errorCode,
        StudentDataErrorCode.unavailable,
      );

      await permSub.cancel();
      await unavailSub.cancel();
      await permController.close();
      await unavailController.close();
    });

    test('cancels previous student subscription when switching students', () async {
      var studentACancelled = false;
      final controllerA = StreamController<RawFirestoreQuerySnapshot>(
        onCancel: () {
          studentACancelled = true;
        },
      );
      final controllerB = StreamController<RawFirestoreQuerySnapshot>();

      final service = ParentEmergencyLifecycleService.forTesting(
        watchQueryOverride: (spec) =>
            spec.studentUid == 'student-A'
                ? controllerA.stream
                : controllerB.stream,
      );

      final snapshotsA = <StudentDataSnapshot<ParentEmergencyCaseRecord>>[];
      final subA = service
          .watchStudentEmergencyCases('student-A')
          .listen(snapshotsA.add);
      await Future<void>.delayed(Duration.zero);

      controllerA.add(
        RawFirestoreQuerySnapshot(
          isFromCache: false,
          docs: [
            RawFirestoreDoc(
              id: 'evt_a',
              data: validCaseMap(eventId: 'evt_a', studentUid: 'student-A'),
            ),
          ],
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(snapshotsA.last.items.first.caseId, 'evt_a');

      // Switch to Student B: cancel Student A first.
      await subA.cancel();
      expect(studentACancelled, isTrue);

      final snapshotsB = <StudentDataSnapshot<ParentEmergencyCaseRecord>>[];
      final subB = service
          .watchStudentEmergencyCases('student-B')
          .listen(snapshotsB.add);
      await Future<void>.delayed(Duration.zero);

      controllerB.add(
        RawFirestoreQuerySnapshot(
          isFromCache: false,
          docs: [
            RawFirestoreDoc(
              id: 'evt_b',
              data: validCaseMap(eventId: 'evt_b', studentUid: 'student-B'),
            ),
          ],
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(snapshotsB.last.items.length, 1);
      expect(snapshotsB.last.items.first.caseId, 'evt_b');
      expect(snapshotsB.last.items.first.studentUid, 'student-B');

      await subB.cancel();
      await controllerA.close();
      await controllerB.close();
    });

    test('normalizes limit <= 0 to default query limit of 50', () async {
      final capturedLimits = <int>[];
      final service = ParentEmergencyLifecycleService.forTesting(
        watchQueryOverride: (spec) {
          capturedLimits.add(spec.limit);
          return Stream<RawFirestoreQuerySnapshot>.value(
            const RawFirestoreQuerySnapshot(docs: [], isFromCache: false),
          );
        },
      );

      await service
          .watchStudentEmergencyCases('student-uid-1', limit: 0)
          .take(2)
          .toList();
      await service
          .watchStudentEmergencyCases('student-uid-1', limit: -10)
          .take(2)
          .toList();
      await service
          .watchStudentEmergencyCases('student-uid-1', limit: 15)
          .take(2)
          .toList();

      expect(capturedLimits, [50, 50, 15]);
    });

    test('parses unknown future status safely and preserves genuine (0, 0) coordinates', () async {
      final controller = StreamController<RawFirestoreQuerySnapshot>();
      final service = ParentEmergencyLifecycleService.forTesting(
        watchQueryOverride: (_) => controller.stream,
      );

      final snapshots = <StudentDataSnapshot<ParentEmergencyCaseRecord>>[];
      final sub = service
          .watchStudentEmergencyCases('student-uid-1')
          .listen(snapshots.add);

      await Future<void>.delayed(Duration.zero);
      controller.add(
        RawFirestoreQuerySnapshot(
          isFromCache: false,
          docs: [
            RawFirestoreDoc(
              id: 'evt_future_zero',
              data: validCaseMap(
                eventId: 'evt_future_zero',
                status: 'escalated_v2',
                latitude: 0,
                longitude: 0,
              ),
            ),
          ],
        ),
      );
      await Future<void>.delayed(Duration.zero);

      final loaded = snapshots.last;
      expect(loaded.isLoaded, isTrue);
      expect(loaded.items.length, 1);
      final record = loaded.items.first;
      expect(record.status, ParentEmergencyCaseStatus.unknown);
      expect(record.rawStatus, 'escalated_v2');
      expect(record.hasValidCoordinates, isTrue);
      expect(record.latitude, 0.0);
      expect(record.longitude, 0.0);

      await sub.cancel();
      await controller.close();
    });
  });

  group('Lifecycle callables', () {
    test(
      'markEmergencySeen, acknowledgeEmergencyCase, and resolveEmergencyCase call exact names and {caseId} payloads',
      () async {
        final calls = <(String, Map<String, dynamic>)>[];
        final service = ParentEmergencyLifecycleService.forTesting(
          resolveUidOverride: () async => 'parent-uid-1',
          callFunctionOverride: (name, payload) async {
            calls.add((name, Map<String, dynamic>.from(payload)));
            final status = switch (name) {
              'markEmergencySeen' => 'seen',
              'acknowledgeEmergencyCase' => 'acknowledged',
              'resolveEmergencyCase' => 'resolved',
              _ => 'unknown',
            };
            return validReceiptMap(
              caseId: payload['caseId'] as String,
              status: status,
              activeEmergencyCaseCount: status == 'resolved' ? 0 : 1,
            );
          },
        );

        final seen = await service.markEmergencySeen(caseId: '  evt_case_1  ');
        final ack = await service.acknowledgeEmergencyCase(
          caseId: 'evt_case_1',
        );
        final resolved = await service.resolveEmergencyCase(
          caseId: 'evt_case_1',
        );

        expect(calls.map((c) => c.$1).toList(), [
          'markEmergencySeen',
          'acknowledgeEmergencyCase',
          'resolveEmergencyCase',
        ]);
        for (final call in calls) {
          expect(call.$2, <String, dynamic>{'caseId': 'evt_case_1'});
        }

        expect(seen.isSuccess, isTrue);
        expect(seen.receipt?.status, ParentEmergencyCaseStatus.seen);
        expect(seen.receipt?.activeEmergencyCaseCount, 1);

        expect(ack.isSuccess, isTrue);
        expect(ack.receipt?.status, ParentEmergencyCaseStatus.acknowledged);
        expect(ack.receipt?.activeEmergencyCaseCount, 1);

        expect(resolved.isSuccess, isTrue);
        expect(resolved.receipt?.status, ParentEmergencyCaseStatus.resolved);
        expect(resolved.receipt?.activeEmergencyCaseCount, 0);
        expect(service.isCaseActionInFlight('evt_case_1'), isFalse);
      },
    );

    test('rejects invalid caseIds locally before any network call', () async {
      var networkCalls = 0;
      final service = ParentEmergencyLifecycleService.forTesting(
        resolveUidOverride: () async => 'parent-uid-1',
        callFunctionOverride: (_, _) async {
          networkCalls++;
          return validReceiptMap();
        },
      );

      final invalidIds = <String>[
        '',
        '   ',
        'bad/caseId',
        List.filled(129, 'a').join(),
      ];

      for (final badId in invalidIds) {
        final result = await service.markEmergencySeen(caseId: badId);
        expect(result.isSuccess, isFalse);
        expect(
          result.errorCode,
          ParentEmergencyLifecycleErrorCode.invalidArgument,
        );
      }
      expect(networkCalls, 0);
    });

    test('rejects unauthenticated caller before invoking callable', () async {
      var networkCalls = 0;
      final service = ParentEmergencyLifecycleService.forTesting(
        resolveUidOverride: () async => null,
        callFunctionOverride: (_, _) async {
          networkCalls++;
          return validReceiptMap();
        },
      );

      final result = await service.acknowledgeEmergencyCase(
        caseId: 'evt_case_1',
      );
      expect(result.isSuccess, isFalse);
      expect(
        result.errorCode,
        ParentEmergencyLifecycleErrorCode.unauthenticated,
      );
      expect(networkCalls, 0);
    });

    test(
      'maps permission-denied, failed-precondition, and not-found backend rejections cleanly',
      () async {
        final codesToTest = <(String, ParentEmergencyLifecycleErrorCode)>[
          (
            'permission-denied',
            ParentEmergencyLifecycleErrorCode.permissionDenied,
          ),
          (
            'failed-precondition',
            ParentEmergencyLifecycleErrorCode.failedPrecondition,
          ),
          ('not-found', ParentEmergencyLifecycleErrorCode.notFound),
        ];

        for (final (rawCode, expectedCode) in codesToTest) {
          final service = ParentEmergencyLifecycleService.forTesting(
            resolveUidOverride: () async => 'parent-uid-1',
            callFunctionOverride: (_, _) async {
              throw FirebaseFunctionsException(
                code: rawCode,
                message: 'Backend rejected with $rawCode.',
              );
            },
          );

          final result = await service.resolveEmergencyCase(
            caseId: 'evt_case_1',
          );
          expect(result.isSuccess, isFalse);
          expect(result.errorCode, expectedCode);
          expect(result.errorMessage, contains(rawCode));
          expect(service.isCaseActionInFlight('evt_case_1'), isFalse);
        }
      },
    );

    test('handles timeout and unavailable network failures safely', () async {
      final hangingService = ParentEmergencyLifecycleService.forTesting(
        resolveUidOverride: () async => 'parent-uid-1',
        callFunctionOverride: (_, _) => Completer<Object?>().future,
      );

      final timeoutResult = await hangingService.markEmergencySeen(
        caseId: 'evt_timeout',
        timeout: const Duration(milliseconds: 30),
      );
      expect(timeoutResult.isSuccess, isFalse);
      expect(
        timeoutResult.errorCode,
        ParentEmergencyLifecycleErrorCode.timeout,
      );
      expect(timeoutResult.wasTimeout, isTrue);
      expect(hangingService.isCaseActionInFlight('evt_timeout'), isFalse);

      final offlineService = ParentEmergencyLifecycleService.forTesting(
        resolveUidOverride: () async => 'parent-uid-1',
        callFunctionOverride: (_, _) async {
          throw FirebaseFunctionsException(
            code: 'unavailable',
            message: 'No network.',
          );
        },
      );

      final offlineResult = await offlineService.acknowledgeEmergencyCase(
        caseId: 'evt_offline',
      );
      expect(offlineResult.isSuccess, isFalse);
      expect(
        offlineResult.errorCode,
        ParentEmergencyLifecycleErrorCode.unavailable,
      );
      expect(offlineService.isCaseActionInFlight('evt_offline'), isFalse);
    });

    test('rejects malformed or mismatched backend responses', () async {
      final nonMapService = ParentEmergencyLifecycleService.forTesting(
        resolveUidOverride: () async => 'parent-uid-1',
        callFunctionOverride: (_, _) async => 'unexpected-string',
      );
      final nonMapResult = await nonMapService.markEmergencySeen(
        caseId: 'evt_case_1',
      );
      expect(nonMapResult.isSuccess, isFalse);
      expect(
        nonMapResult.errorCode,
        ParentEmergencyLifecycleErrorCode.malformedResponse,
      );

      final mismatchedService = ParentEmergencyLifecycleService.forTesting(
        resolveUidOverride: () async => 'parent-uid-1',
        callFunctionOverride: (_, _) async =>
            validReceiptMap(caseId: 'evt_other_case'),
      );
      final mismatchedResult = await mismatchedService.resolveEmergencyCase(
        caseId: 'evt_case_1',
      );
      expect(mismatchedResult.isSuccess, isFalse);
      expect(
        mismatchedResult.errorCode,
        ParentEmergencyLifecycleErrorCode.malformedResponse,
      );
    });

    test('accepts idempotent backend responses cleanly', () async {
      final service = ParentEmergencyLifecycleService.forTesting(
        resolveUidOverride: () async => 'parent-uid-1',
        callFunctionOverride: (name, payload) async {
          // Backend returns already-resolved state idempotently for markEmergencySeen
          // and resolveEmergencyCase.
          return validReceiptMap(
            caseId: payload['caseId'] as String,
            status: 'resolved',
            activeEmergencyCaseCount: 0,
          );
        },
      );

      final seenOnResolved = await service.markEmergencySeen(
        caseId: 'evt_done',
      );
      final resolvedAgain = await service.resolveEmergencyCase(
        caseId: 'evt_done',
      );

      expect(seenOnResolved.isSuccess, isTrue);
      expect(
        seenOnResolved.receipt?.status,
        ParentEmergencyCaseStatus.resolved,
      );
      expect(resolvedAgain.isSuccess, isTrue);
      expect(
        resolvedAgain.receipt?.status,
        ParentEmergencyCaseStatus.resolved,
      );
      expect(resolvedAgain.receipt?.activeEmergencyCaseCount, 0);
    });

    test(
      'blocks duplicate concurrent calls for the same caseId and releases guard after success and failure',
      () async {
        final firstCompleter = Completer<Object?>();
        var callCount = 0;

        final service = ParentEmergencyLifecycleService.forTesting(
          resolveUidOverride: () async => 'parent-uid-1',
          callFunctionOverride: (_, payload) {
            callCount++;
            if (callCount == 1) {
              return firstCompleter.future;
            }
            return Future<Object?>.error(
              FirebaseFunctionsException(
                code: 'unavailable',
                message: 'Temporary error.',
              ),
            );
          },
        );

        final firstFuture = service.acknowledgeEmergencyCase(
          caseId: 'evt_dup',
        );
        expect(service.isCaseActionInFlight('evt_dup'), isTrue);

        // Concurrent duplicate call for the same caseId is rejected immediately.
        final duplicateResult = await service.resolveEmergencyCase(
          caseId: 'evt_dup',
        );
        expect(duplicateResult.isSuccess, isFalse);
        expect(
          duplicateResult.errorCode,
          ParentEmergencyLifecycleErrorCode.inFlight,
        );
        expect(callCount, 1);

        // Complete first call -> guard releases.
        firstCompleter.complete(
          validReceiptMap(caseId: 'evt_dup', status: 'acknowledged'),
        );
        final firstResult = await firstFuture;
        expect(firstResult.isSuccess, isTrue);
        expect(service.isCaseActionInFlight('evt_dup'), isFalse);

        // Second call fails -> guard still releases in finally.
        final failedResult = await service.resolveEmergencyCase(
          caseId: 'evt_dup',
        );
        expect(failedResult.isSuccess, isFalse);
        expect(service.isCaseActionInFlight('evt_dup'), isFalse);
      },
    );

    test('allows two different case IDs to execute concurrently without blocking each other', () async {
      final completer1 = Completer<Object?>();
      final completer2 = Completer<Object?>();
      final startedCaseIds = <String>[];

      final service = ParentEmergencyLifecycleService.forTesting(
        resolveUidOverride: () async => 'parent-uid-1',
        callFunctionOverride: (_, payload) {
          final id = payload['caseId'] as String;
          startedCaseIds.add(id);
          return id == 'evt_case_1' ? completer1.future : completer2.future;
        },
      );

      final future1 = service.markEmergencySeen(caseId: 'evt_case_1');
      final future2 = service.acknowledgeEmergencyCase(caseId: 'evt_case_2');
      await Future<void>.delayed(Duration.zero);

      expect(startedCaseIds, ['evt_case_1', 'evt_case_2']);
      expect(service.isCaseActionInFlight('evt_case_1'), isTrue);
      expect(service.isCaseActionInFlight('evt_case_2'), isTrue);

      completer1.complete(
        validReceiptMap(caseId: 'evt_case_1', status: 'seen'),
      );
      completer2.complete(
        validReceiptMap(caseId: 'evt_case_2', status: 'acknowledged'),
      );

      final results = await Future.wait([future1, future2]);
      expect(results[0].isSuccess, isTrue);
      expect(results[0].receipt?.caseId, 'evt_case_1');
      expect(results[1].isSuccess, isTrue);
      expect(results[1].receipt?.caseId, 'evt_case_2');
      expect(service.isCaseActionInFlight('evt_case_1'), isFalse);
      expect(service.isCaseActionInFlight('evt_case_2'), isFalse);
    });

    test('shares the same in-flight guard across whitespace-normalized case IDs', () async {
      final completer = Completer<Object?>();
      var callCount = 0;

      final service = ParentEmergencyLifecycleService.forTesting(
        resolveUidOverride: () async => 'parent-uid-1',
        callFunctionOverride: (_, _) {
          callCount++;
          return completer.future;
        },
      );

      final firstFuture = service.markEmergencySeen(caseId: 'evt_norm_1');
      expect(service.isCaseActionInFlight('  evt_norm_1  '), isTrue);

      final paddedDuplicate = await service.acknowledgeEmergencyCase(
        caseId: '  evt_norm_1  ',
      );
      expect(paddedDuplicate.isSuccess, isFalse);
      expect(
        paddedDuplicate.errorCode,
        ParentEmergencyLifecycleErrorCode.inFlight,
      );
      expect(callCount, 1);

      completer.complete(
        validReceiptMap(caseId: 'evt_norm_1', status: 'seen'),
      );
      final firstResult = await firstFuture;
      expect(firstResult.isSuccess, isTrue);
      expect(service.isCaseActionInFlight('evt_norm_1'), isFalse);
    });

    test('unconfigured forTesting() service fails safely with unknown error without calling Firebase', () async {
      final unconfiguredService = ParentEmergencyLifecycleService.forTesting(
        resolveUidOverride: () async => 'parent-uid-1',
      );

      final result = await unconfiguredService.markEmergencySeen(
        caseId: 'evt_unconfigured',
      );
      expect(result.isSuccess, isFalse);
      expect(
        result.errorCode,
        ParentEmergencyLifecycleErrorCode.unknown,
      );
      expect(
        unconfiguredService.isCaseActionInFlight('evt_unconfigured'),
        isFalse,
      );
    });
  });

  group('ParentEmergencyCaseRecord.tryFromMap parsing', () {
    test('parses production emergency_cases documents missing tripLockRequired, createdAt, or updatedAt', () {
      final docMap = <String, dynamic>{
        'eventId': 'evt_1796972497538_07b2997b6c252be3',
        'studentUid': '5ExOI7a024UmYwbqApgI5hSm2rG3',
        'emergencyType': 'SOS',
        'triggeredAt': Timestamp.fromDate(baseTriggered),
        'status': 'new',
        'latitude': 14.8161014,
        'longitude': 120.9490346,
        'tripId': '',
      };

      final parsed = ParentEmergencyCaseRecord.tryFromMap(
        docMap,
        id: 'evt_1796972497538_07b2997b6c252be3',
      );

      final expectedTime = Timestamp.fromDate(baseTriggered).toDate();
      expect(parsed, isNotNull);
      expect(parsed!.caseId, 'evt_1796972497538_07b2997b6c252be3');
      expect(parsed.eventId, 'evt_1796972497538_07b2997b6c252be3');
      expect(parsed.studentUid, '5ExOI7a024UmYwbqApgI5hSm2rG3');
      expect(parsed.status, ParentEmergencyCaseStatus.newCase);
      expect(parsed.tripLockRequired, isTrue);
      expect(parsed.createdAt, expectedTime);
      expect(parsed.updatedAt, expectedTime);
      expect(parsed.latitude, 14.8161014);
      expect(parsed.longitude, 120.9490346);
    });

    test('parses all lifecycle status strings cleanly', () {
      final statuses = <String, ParentEmergencyCaseStatus>{
        'new': ParentEmergencyCaseStatus.newCase,
        'seen': ParentEmergencyCaseStatus.seen,
        'acknowledged': ParentEmergencyCaseStatus.acknowledged,
        'resolved': ParentEmergencyCaseStatus.resolved,
        'unknown_status': ParentEmergencyCaseStatus.unknown,
      };

      for (final entry in statuses.entries) {
        final docMap = validCaseMap(status: entry.key);
        final parsed = ParentEmergencyCaseRecord.tryFromMap(
          docMap,
          id: 'case_test',
        );
        expect(parsed, isNotNull);
        expect(parsed!.status, entry.value);
      }
    });
  });
}
