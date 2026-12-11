import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parent_app/services/parent_student_data_service.dart';

void main() {
  final baseStart = DateTime.utc(2026, 12, 6, 8, 0, 0);
  final baseExpected = DateTime.utc(2026, 12, 6, 8, 45, 0);
  final baseCompleted = DateTime.utc(2026, 12, 6, 8, 40, 0);

  Map<String, dynamic> validTripMap({
    String userId = 'student-uid-1',
    String destination = 'PUP Santa Maria',
    int estimatedTravelMinutes = 45,
    dynamic startedAt,
    String status = 'active',
    dynamic expectedArrivalAt,
    dynamic completedAt,
    dynamic startLocationLat,
    dynamic startLocationLng,
    bool? wasExtended,
  }) {
    return <String, dynamic>{
      'userId': userId,
      'installationId': 'inst-1',
      'destination': destination,
      'estimatedTravelMinutes': estimatedTravelMinutes,
      'startedAt': startedAt ?? Timestamp.fromDate(baseStart),
      'status': status,
      'expectedArrivalAt': ?expectedArrivalAt,
      'completedAt': ?completedAt,
      'startLocationLat': ?startLocationLat,
      'startLocationLng': ?startLocationLng,
      'wasExtended': ?wasExtended,
    };
  }

  Map<String, dynamic> validEmergencyMap({
    String userId = 'student-uid-1',
    String? tripId = 'trip-1',
    String emergencyType = 'SOS',
    dynamic triggeredAt,
    String status = 'active',
    dynamic latitude,
    dynamic longitude,
  }) {
    return <String, dynamic>{
      'userId': userId,
      'installationId': 'inst-1',
      'deviceId': 'dev-1',
      'tripId': ?tripId,
      'emergencyType': emergencyType,
      'triggeredAt': triggeredAt ?? Timestamp.fromDate(baseStart),
      'status': status,
      'latitude': ?latitude,
      'longitude': ?longitude,
    };
  }

  group('TripRecord mapping', () {
    test('maps all eight known Student trip statuses and preserves rawStatus', () {
      const cases = <String, StudentTripStatus>{
        'active': StudentTripStatus.active,
        'timeout_warning': StudentTripStatus.timeoutWarning,
        'arrived': StudentTripStatus.arrived,
        'extended': StudentTripStatus.extended,
        'cancelled': StudentTripStatus.cancelled,
        'help_requested': StudentTripStatus.helpRequested,
        'expired': StudentTripStatus.expired,
        'Trip Extended': StudentTripStatus.extended,
      };

      for (final entry in cases.entries) {
        final record = StudentTripRecord.tryFromMap(
          validTripMap(status: entry.key),
          id: 'trip-${entry.key}',
        );
        expect(record, isNotNull, reason: 'Status ${entry.key} should parse');
        expect(record!.status, entry.value);
        expect(record.rawStatus, entry.key);
      }
    });

    test('maps unknown status to unknown and never assumes safe arrival', () {
      final record = StudentTripRecord.tryFromMap(
        validTripMap(status: 'future_custom_status'),
        id: 'trip-unknown',
      );
      expect(record, isNotNull);
      expect(record!.status, StudentTripStatus.unknown);
      expect(record.status, isNot(StudentTripStatus.arrived));
      expect(record.rawStatus, 'future_custom_status');
    });

    test('derives expectedArrivalAt in-memory when missing from Firestore', () {
      final record = StudentTripRecord.tryFromMap(
        validTripMap(estimatedTravelMinutes: 30),
        id: 'trip-derived-eta',
      );
      expect(record, isNotNull);
      expect(record!.expectedArrivalAt, isNull);
      expect(record.isExpectedArrivalDerived, isTrue);
      expect(
        record.derivedExpectedArrivalAt?.toUtc(),
        baseStart.add(const Duration(minutes: 30)),
      );
    });

    test('uses stored expectedArrivalAt when present', () {
      final record = StudentTripRecord.tryFromMap(
        validTripMap(expectedArrivalAt: Timestamp.fromDate(baseExpected)),
        id: 'trip-stored-eta',
      );
      expect(record, isNotNull);
      expect(record!.expectedArrivalAt?.toUtc(), baseExpected);
      expect(record.derivedExpectedArrivalAt?.toUtc(), baseExpected);
      expect(record.isExpectedArrivalDerived, isFalse);
    });

    test('keeps completedAt null when absent and parses it when present', () {
      final withoutCompleted = StudentTripRecord.tryFromMap(
        validTripMap(status: 'arrived'),
        id: 'trip-no-completed',
      );
      expect(withoutCompleted!.completedAt, isNull);

      final withCompleted = StudentTripRecord.tryFromMap(
        validTripMap(
          status: 'arrived',
          completedAt: Timestamp.fromDate(baseCompleted),
        ),
        id: 'trip-with-completed',
      );
      expect(withCompleted!.completedAt?.toUtc(), baseCompleted);
    });

    test('validates paired start coordinates including genuine (0, 0)', () {
      final valid = StudentTripRecord.tryFromMap(
        validTripMap(startLocationLat: 14.8694, startLocationLng: 120.9991),
        id: 'trip-valid-coords',
      );
      expect(valid!.hasValidStartCoordinates, isTrue);
      expect(valid.startLocationLat, 14.8694);
      expect(valid.startLocationLng, 120.9991);
      expect(valid.startLocationDisplayText, '14.86940, 120.99910');

      final zeroZero = StudentTripRecord.tryFromMap(
        validTripMap(startLocationLat: 0, startLocationLng: 0.0),
        id: 'trip-zero-coords',
      );
      expect(zeroZero!.hasValidStartCoordinates, isTrue);
      expect(zeroZero.startLocationLat, 0.0);
      expect(zeroZero.startLocationLng, 0.0);

      final unavailable = StudentTripRecord.tryFromMap(
        validTripMap(),
        id: 'trip-no-coords',
      );
      expect(unavailable!.hasValidStartCoordinates, isFalse);
      expect(unavailable.startLocationDisplayText, 'Location unavailable');
    });

    test('rejects partial, out-of-range, non-finite, and non-numeric coordinates', () {
      final invalidPairs = <List<dynamic>>[
        [14.8, null],
        [null, 120.9],
        [90.1, 120.9],
        [-90.1, 120.9],
        [14.8, 180.1],
        [14.8, -180.1],
        [double.nan, 120.9],
        [14.8, double.infinity],
        [double.negativeInfinity, 120.9],
        ['14.8', '120.9'],
      ];

      for (var i = 0; i < invalidPairs.length; i++) {
        final pair = invalidPairs[i];
        final record = StudentTripRecord.tryFromMap(
          validTripMap(startLocationLat: pair[0], startLocationLng: pair[1]),
          id: 'trip-invalid-$i',
        );
        expect(record, isNotNull);
        expect(
          record!.hasValidStartCoordinates,
          isFalse,
          reason: 'Pair $pair must be treated as unavailable',
        );
        expect(record.startLocation, isNull);
      }
    });

    test('returns null safely when required trip fields are missing or invalid', () {
      expect(StudentTripRecord.tryFromMap(validTripMap(), id: '  '), isNull);
      expect(
        StudentTripRecord.tryFromMap(validTripMap(userId: ''), id: 't1'),
        isNull,
      );
      expect(
        StudentTripRecord.tryFromMap(validTripMap(destination: ' '), id: 't2'),
        isNull,
      );
      expect(
        StudentTripRecord.tryFromMap(
          validTripMap(estimatedTravelMinutes: 0),
          id: 't3',
        ),
        isNull,
      );
      expect(
        StudentTripRecord.tryFromMap(
          validTripMap(estimatedTravelMinutes: -5),
          id: 't4',
        ),
        isNull,
      );
      expect(
        StudentTripRecord.tryFromMap(validTripMap(status: ''), id: 't5'),
        isNull,
      );
      final missingStartedAt = validTripMap()..remove('startedAt');
      expect(StudentTripRecord.tryFromMap(missingStartedAt, id: 't6'), isNull);
    });
  });

  group('EmergencyRecord mapping', () {
    test('maps SOS and TIMEOUT_ESCALATION with exact display labels', () {
      final sos = StudentEmergencyRecord.tryFromMap(
        validEmergencyMap(emergencyType: 'SOS'),
        id: 'evt-sos',
      );
      expect(sos, isNotNull);
      expect(sos!.emergencyType, StudentEmergencyType.sos);
      expect(sos.rawEmergencyType, 'SOS');
      expect(sos.displayTypeLabel, 'SOS Emergency Alert');

      final timeout = StudentEmergencyRecord.tryFromMap(
        validEmergencyMap(emergencyType: 'TIMEOUT_ESCALATION'),
        id: 'evt-timeout',
      );
      expect(timeout, isNotNull);
      expect(timeout!.emergencyType, StudentEmergencyType.timeoutEscalation);
      expect(timeout.rawEmergencyType, 'TIMEOUT_ESCALATION');
      expect(timeout.displayTypeLabel, 'Safety Check Timeout');
    });

    test('maps unknown future emergencyType to safe fallback without crashing', () {
      final unknown = StudentEmergencyRecord.tryFromMap(
        validEmergencyMap(emergencyType: 'PANIC_BUTTON_V2'),
        id: 'evt-future',
      );
      expect(unknown, isNotNull);
      expect(unknown!.emergencyType, StudentEmergencyType.unknown);
      expect(unknown.rawEmergencyType, 'PANIC_BUTTON_V2');
      expect(unknown.displayTypeLabel, 'Emergency Alert');
    });

    test('validates paired coordinates including valid (0, 0) and rejects invalid pairs', () {
      final zero = StudentEmergencyRecord.tryFromMap(
        validEmergencyMap(latitude: 0.0, longitude: 0.0),
        id: 'evt-zero',
      );
      expect(zero!.hasValidCoordinates, isTrue);
      expect(zero.latitude, 0.0);
      expect(zero.longitude, 0.0);

      final missing = StudentEmergencyRecord.tryFromMap(
        validEmergencyMap(),
        id: 'evt-missing',
      );
      expect(missing!.hasValidCoordinates, isFalse);
      expect(missing.locationDisplayText, 'Location unavailable');

      final partial = StudentEmergencyRecord.tryFromMap(
        validEmergencyMap(latitude: 14.8),
        id: 'evt-partial',
      );
      expect(partial!.hasValidCoordinates, isFalse);

      final outOfRange = StudentEmergencyRecord.tryFromMap(
        validEmergencyMap(latitude: 95.0, longitude: 120.0),
        id: 'evt-range',
      );
      expect(outOfRange!.hasValidCoordinates, isFalse);

      final nonFinite = StudentEmergencyRecord.tryFromMap(
        validEmergencyMap(latitude: double.nan, longitude: 120.0),
        id: 'evt-nan',
      );
      expect(nonFinite!.hasValidCoordinates, isFalse);
    });

    test('handles missing optional fields and invalid required fields safely', () {
      final noTripId = StudentEmergencyRecord.tryFromMap(
        validEmergencyMap(tripId: null),
        id: 'evt-notrip',
      );
      expect(noTripId, isNotNull);
      expect(noTripId!.tripId, '');

      expect(
        StudentEmergencyRecord.tryFromMap(validEmergencyMap(), id: ''),
        isNull,
      );
      expect(
        StudentEmergencyRecord.tryFromMap(
          validEmergencyMap(userId: ''),
          id: 'evt-bad-user',
        ),
        isNull,
      );
      expect(
        StudentEmergencyRecord.tryFromMap(
          validEmergencyMap(emergencyType: ''),
          id: 'evt-bad-type',
        ),
        isNull,
      );
      expect(
        StudentEmergencyRecord.tryFromMap(
          validEmergencyMap(status: ''),
          id: 'evt-bad-status',
        ),
        isNull,
      );
      final noTriggeredAt = validEmergencyMap()..remove('triggeredAt');
      expect(
        StudentEmergencyRecord.tryFromMap(noTriggeredAt, id: 'evt-bad-time'),
        isNull,
      );
    });
  });

  group('Derived ParentUpdate builder', () {
    test('maps supported trip & emergency events, sorts newest-first, and uses stable IDs', () {
      final t1 = StudentTripRecord.tryFromMap(
        validTripMap(
          status: 'active',
          startedAt: Timestamp.fromDate(DateTime.utc(2026, 12, 6, 8, 0)),
        ),
        id: 'trip-active',
      )!;
      final t2 = StudentTripRecord.tryFromMap(
        validTripMap(
          status: 'Trip Extended',
          wasExtended: true,
          startedAt: Timestamp.fromDate(DateTime.utc(2026, 12, 6, 8, 10)),
        ),
        id: 'trip-ext',
      )!;
      final t3 = StudentTripRecord.tryFromMap(
        validTripMap(
          status: 'timeout_warning',
          startedAt: Timestamp.fromDate(DateTime.utc(2026, 12, 6, 8, 20)),
        ),
        id: 'trip-warn',
      )!;
      final t4 = StudentTripRecord.tryFromMap(
        validTripMap(
          status: 'help_requested',
          startedAt: Timestamp.fromDate(DateTime.utc(2026, 12, 6, 8, 30)),
        ),
        id: 'trip-help',
      )!;
      final t5 = StudentTripRecord.tryFromMap(
        validTripMap(
          status: 'arrived',
          startedAt: Timestamp.fromDate(DateTime.utc(2026, 12, 6, 7, 0)),
          completedAt: Timestamp.fromDate(DateTime.utc(2026, 12, 6, 7, 45)),
        ),
        id: 'trip-arrived',
      )!;
      final t6 = StudentTripRecord.tryFromMap(
        validTripMap(
          status: 'cancelled',
          startedAt: Timestamp.fromDate(DateTime.utc(2026, 12, 6, 6, 0)),
        ),
        id: 'trip-cancel',
      )!;
      final t7 = StudentTripRecord.tryFromMap(
        validTripMap(
          status: 'expired',
          startedAt: Timestamp.fromDate(DateTime.utc(2026, 12, 6, 5, 0)),
        ),
        id: 'trip-exp',
      )!;

      final e1 = StudentEmergencyRecord.tryFromMap(
        validEmergencyMap(
          emergencyType: 'SOS',
          triggeredAt: Timestamp.fromDate(DateTime.utc(2026, 12, 6, 9, 0)),
        ),
        id: 'evt-1',
      )!;
      final e2 = StudentEmergencyRecord.tryFromMap(
        validEmergencyMap(
          emergencyType: 'TIMEOUT_ESCALATION',
          triggeredAt: Timestamp.fromDate(DateTime.utc(2026, 12, 6, 8, 50)),
        ),
        id: 'evt-2',
      )!;

      final firstRun = buildDerivedParentUpdates(
        trips: [t7, t1, t5, t3, t2, t6, t4],
        emergencies: [e2, e1],
        studentDisplayName: 'Vivo Student',
      );
      final secondRun = buildDerivedParentUpdates(
        trips: [t1, t2, t3, t4, t5, t6, t7],
        emergencies: [e1, e2],
        studentDisplayName: 'Vivo Student',
      );

      // Stable deterministic IDs & ordering regardless of input order
      expect(
        firstRun.map((u) => u.id).toList(),
        secondRun.map((u) => u.id).toList(),
      );
      expect(firstRun.map((u) => u.id).toSet().length, firstRun.length);

      // Strictly newest-first
      for (var i = 0; i < firstRun.length - 1; i++) {
        expect(
          firstRun[i].occurredAt.isBefore(firstRun[i + 1].occurredAt),
          isFalse,
        );
      }
      expect(firstRun.first.id, 'emergency:evt-1:sos');

      // Honest wording checks
      final helpUpdate = firstRun.firstWhere(
        (u) => u.kind == ParentDerivedUpdateKind.helpRequested,
      );
      expect(helpUpdate.description.toLowerCase(), isNot(contains('sms')));

      final arrivedUpdate = firstRun.firstWhere(
        (u) => u.kind == ParentDerivedUpdateKind.tripArrived,
      );
      expect(
        arrivedUpdate.description.toLowerCase(),
        isNot(contains('confirmed safety')),
      );
    });

    test('does not fabricate timestamps or duplicate events', () {
      final arrivedNoCompleted = StudentTripRecord.tryFromMap(
        validTripMap(status: 'arrived', startedAt: Timestamp.fromDate(baseStart)),
        id: 'trip-arrived-no-ts',
      )!;

      final updates = buildDerivedParentUpdates(
        trips: [arrivedNoCompleted, arrivedNoCompleted],
        emergencies: const [],
      );

      // Only one reliable update at startedAt; no fabricated completedAt or duplicate
      expect(updates.length, 1);
      expect(updates.single.kind, ParentDerivedUpdateKind.tripArrived);
      expect(updates.single.occurredAt.toUtc(), baseStart);
    });

    test('handles unknown trip statuses and emergency types safely', () {
      final unknownTrip = StudentTripRecord.tryFromMap(
        validTripMap(status: 'custom_state'),
        id: 'trip-u',
      )!;
      final unknownEmergency = StudentEmergencyRecord.tryFromMap(
        validEmergencyMap(emergencyType: 'CUSTOM_ALERT'),
        id: 'evt-u',
      )!;

      final updates = buildDerivedParentUpdates(
        trips: [unknownTrip],
        emergencies: [unknownEmergency],
      );

      expect(updates.length, 2);
      expect(
        updates.any((u) => u.kind == ParentDerivedUpdateKind.tripStatusUpdate),
        isTrue,
      );
      expect(
        updates.any((u) => u.kind == ParentDerivedUpdateKind.emergencyAlert),
        isTrue,
      );
    });
  });

  group('ParentStudentDataService stream behavior', () {
    test('scopes trips and emergency queries to studentUid with DESC order, limit 50, metadata', () async {
      final capturedSpecs = <StudentQuerySpec>[];
      final tripsController = StreamController<RawFirestoreQuerySnapshot>();
      final eventsController = StreamController<RawFirestoreQuerySnapshot>();

      final service = ParentStudentDataService.forTesting(
        watchQueryOverride: (spec) {
          capturedSpecs.add(spec);
          return spec.collection == ParentStudentDataService.tripsCollection
              ? tripsController.stream
              : eventsController.stream;
        },
      );

      final tripSub = service.watchStudentTrips('student-A').listen((_) {});
      final evtSub = service
          .watchStudentEmergencyEvents('student-A')
          .listen((_) {});
      await Future<void>.delayed(Duration.zero);

      expect(capturedSpecs.length, 2);

      final tripSpec = capturedSpecs.firstWhere(
        (s) => s.collection == 'trips',
      );
      expect(tripSpec.studentUid, 'student-A');
      expect(tripSpec.orderByField, 'startedAt');
      expect(tripSpec.descending, isTrue);
      expect(tripSpec.limit, 50);
      expect(tripSpec.includeMetadataChanges, isTrue);

      final evtSpec = capturedSpecs.firstWhere(
        (s) => s.collection == 'emergency_events',
      );
      expect(evtSpec.studentUid, 'student-A');
      expect(evtSpec.orderByField, 'triggeredAt');
      expect(evtSpec.descending, isTrue);
      expect(evtSpec.limit, 50);
      expect(evtSpec.includeMetadataChanges, isTrue);

      await tripSub.cancel();
      await evtSub.cancel();
      await tripsController.close();
      await eventsController.close();
    });

    test('distinguishes loading, cached, server-confirmed, and empty snapshots', () async {
      final controller = StreamController<RawFirestoreQuerySnapshot>();
      final service = ParentStudentDataService.forTesting(
        watchQueryOverride: (_) => controller.stream,
      );

      final emissions = <StudentDataSnapshot<StudentTripRecord>>[];
      final sub = service.watchStudentTrips('student-A').listen(emissions.add);
      await Future<void>.delayed(Duration.zero);

      // 1. Loading
      expect(emissions.length, 1);
      expect(emissions.last.isLoading, isTrue);

      // 2. Cached snapshot
      controller.add(
        RawFirestoreQuerySnapshot(
          docs: [
            RawFirestoreDoc(
              id: 'trip-1',
              data: validTripMap(userId: 'student-A'),
            ),
          ],
          isFromCache: true,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(emissions.last.isLoaded, isTrue);
      expect(emissions.last.isFromCache, isTrue);
      expect(emissions.last.isServerConfirmed, isFalse);
      expect(emissions.last.items.length, 1);
      expect(emissions.last.items.single.id, 'trip-1');

      // 3. Server-confirmed empty snapshot
      controller.add(
        const RawFirestoreQuerySnapshot(docs: [], isFromCache: false),
      );
      await Future<void>.delayed(Duration.zero);
      expect(emissions.last.isLoaded, isTrue);
      expect(emissions.last.isServerConfirmed, isTrue);
      expect(emissions.last.isEmpty, isTrue);

      await sub.cancel();
      await controller.close();
    });

    test('surfaces permission-denied and generic errors without silently returning empty success', () async {
      final controller = StreamController<RawFirestoreQuerySnapshot>();
      final service = ParentStudentDataService.forTesting(
        watchQueryOverride: (_) => controller.stream,
      );

      final emissions = <StudentDataSnapshot<StudentEmergencyRecord>>[];
      final sub = service
          .watchStudentEmergencyEvents('student-A')
          .listen(emissions.add);
      await Future<void>.delayed(Duration.zero);

      controller.addError(
        FirebaseException(
          plugin: 'cloud_firestore',
          code: 'permission-denied',
          message: 'Missing or insufficient permissions.',
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(emissions.last.isError, isTrue);
      expect(emissions.last.isLoaded, isFalse);
      expect(emissions.last.isEmpty, isFalse);
      expect(emissions.last.isPermissionDenied, isTrue);
      expect(emissions.last.errorCode, StudentDataErrorCode.permissionDenied);

      controller.addError(StateError('unexpected transport error'));
      await Future<void>.delayed(Duration.zero);

      expect(emissions.last.isError, isTrue);
      expect(emissions.last.errorCode, StudentDataErrorCode.unknown);

      await sub.cancel();
      await controller.close();
    });

    test('filters out malformed docs and cross-Student UID docs as defense-in-depth', () async {
      final controller = StreamController<RawFirestoreQuerySnapshot>();
      final service = ParentStudentDataService.forTesting(
        watchQueryOverride: (_) => controller.stream,
      );

      final emissions = <StudentDataSnapshot<StudentTripRecord>>[];
      final sub = service.watchStudentTrips('student-A').listen(emissions.add);
      await Future<void>.delayed(Duration.zero);

      controller.add(
        RawFirestoreQuerySnapshot(
          docs: [
            RawFirestoreDoc(
              id: 'trip-valid',
              data: validTripMap(userId: 'student-A'),
            ),
            RawFirestoreDoc(
              id: 'trip-other-student',
              data: validTripMap(userId: 'student-B'),
            ),
            const RawFirestoreDoc(id: 'trip-malformed', data: {'foo': 'bar'}),
          ],
          isFromCache: false,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(emissions.last.items.length, 1);
      expect(emissions.last.items.single.id, 'trip-valid');
      expect(emissions.last.skippedMalformedCount, 2);

      await sub.cancel();
      await controller.close();
    });

    test('rejects empty studentUid without issuing any Firestore query', () async {
      var queryOpened = false;
      final service = ParentStudentDataService.forTesting(
        watchQueryOverride: (_) {
          queryOpened = true;
          return const Stream<RawFirestoreQuerySnapshot>.empty();
        },
      );

      final emissions = await service.watchStudentTrips('   ').toList();
      expect(queryOpened, isFalse);
      expect(emissions.length, 1);
      expect(emissions.single.isError, isTrue);
      expect(emissions.single.errorCode, StudentDataErrorCode.invalidStudentUid);
    });

    test('cancelling subscription cancels underlying raw stream cleanly', () async {
      var cancelled = false;
      final controller = StreamController<RawFirestoreQuerySnapshot>(
        onCancel: () {
          cancelled = true;
        },
      );

      final service = ParentStudentDataService.forTesting(
        watchQueryOverride: (_) => controller.stream,
      );

      final sub = service.watchStudentTrips('student-A').listen((_) {});
      await Future<void>.delayed(Duration.zero);
      expect(cancelled, isFalse);

      await sub.cancel();
      expect(cancelled, isTrue);
    });
  });
}
