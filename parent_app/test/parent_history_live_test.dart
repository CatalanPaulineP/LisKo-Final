import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parent_app/screens/parent_home_screen.dart';
import 'package:parent_app/services/parent_emergency_lifecycle_service.dart';
import 'package:parent_app/services/parent_linking_service.dart';
import 'package:parent_app/services/parent_profile_service.dart';
import 'package:parent_app/services/parent_student_data_service.dart';

ParentProfileService _confirmedProfileService() {
  return ParentProfileService.forTesting(
    resolveUidOverride: () async => 'parent-1',
    fetchServerDocOverride: (_) async => {
      'parentUid': 'parent-1',
      'fullName': 'Maria Parent',
      'relationship': 'Parent',
    },
    callUpsertOverride: (payload) async => {
      'parentUid': 'parent-1',
      'fullName': payload['fullName'],
      'relationship': payload['relationship'],
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
    },
  );
}

ParentAccountLinkRecord _activeLink(String pairId, String studentUid) {
  return ParentAccountLinkRecord(
    pairId: pairId,
    studentUid: studentUid,
    parentUid: 'parent-1',
    status: ParentLinkStatus.active,
    attemptId: 'att-$studentUid',
    approvedAt: DateTime(2026, 12, 6, 9, 0),
  );
}

LinkedStudentProfile _studentProfile(String uid, String name) {
  return LinkedStudentProfile(
    studentUid: uid,
    fullName: name,
    campus: 'PUP Santa Maria',
    activeParentUids: const ['parent-1'],
  );
}

RawFirestoreDoc _tripDoc({
  required String id,
  required String userId,
  required String destination,
  String status = 'arrived',
  required DateTime startedAt,
  DateTime? completedAt,
  double? lat,
  double? lng,
}) {
  return RawFirestoreDoc(
    id: id,
    data: <String, dynamic>{
      'userId': userId,
      'installationId': 'inst-1',
      'destination': destination,
      'estimatedTravelMinutes': 30,
      'startedAt': Timestamp.fromDate(startedAt),
      'completedAt': ?(completedAt != null
          ? Timestamp.fromDate(completedAt)
          : null),
      'status': status,
      'startLocationLat': ?lat,
      'startLocationLng': ?lng,
    },
  );
}

RawFirestoreDoc _emergencyDoc({
  required String id,
  required String userId,
  String emergencyType = 'SOS',
  String tripId = 'trip-1',
  required DateTime triggeredAt,
  double? lat,
  double? lng,
}) {
  return RawFirestoreDoc(
    id: id,
    data: <String, dynamic>{
      'userId': userId,
      'installationId': 'inst-1',
      'deviceId': 'dev-1',
      'tripId': tripId,
      'emergencyType': emergencyType,
      'triggeredAt': Timestamp.fromDate(triggeredAt),
      'status': 'active',
      'latitude': ?lat,
      'longitude': ?lng,
    },
  );
}

void main() {
  testWidgets(
    'displays newest-first trip & emergency history, supports All/Trips/Emergencies filters, detail sheets, and unknown/malformed records',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final linking = ParentLinkingService.forTesting(
        resolveUidOverride: () async => 'parent-1',
        watchLinksOverride: (_) => Stream.value(
          ParentLinksSnapshot(links: [_activeLink('pair-a', 'student-a')]),
        ),
        watchStudentsOverride: (_) => Stream.value(
          LinkedStudentsSnapshot(
            students: [_studentProfile('student-a', 'Vivo Student')],
          ),
        ),
      );

      final dataService = ParentStudentDataService.forTesting(
        watchQueryOverride: (spec) {
          if (spec.collection == ParentStudentDataService.tripsCollection) {
            return Stream.value(
              RawFirestoreQuerySnapshot(
                docs: [
                  _tripDoc(
                    id: 'trip-older',
                    userId: 'student-a',
                    destination: 'Older Library Trip',
                    status: 'future_trip_status',
                    startedAt: DateTime(2026, 12, 6, 8, 0),
                  ),
                  _tripDoc(
                    id: 'trip-newer',
                    userId: 'student-a',
                    destination: 'Newer Campus Trip',
                    status: 'arrived',
                    startedAt: DateTime(2026, 12, 6, 10, 0),
                    completedAt: DateTime(2026, 12, 6, 10, 25),
                  ),
                  const RawFirestoreDoc(
                    id: 'trip-malformed',
                    data: {'bad': 123},
                  ),
                ],
                isFromCache: false,
              ),
            );
          }
          return Stream.value(
            RawFirestoreQuerySnapshot(
              docs: [
                _emergencyDoc(
                  id: 'evt-older',
                  userId: 'student-a',
                  emergencyType: 'TIMEOUT_ESCALATION',
                  triggeredAt: DateTime(2026, 12, 6, 8, 30),
                ),
                _emergencyDoc(
                  id: 'evt-newer',
                  userId: 'student-a',
                  emergencyType: 'SOS',
                  triggeredAt: DateTime(2026, 12, 6, 10, 15),
                ),
              ],
              isFromCache: false,
            ),
          );
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ParentHomeScreen(
            uid: 'parent-1',
            profileService: _confirmedProfileService(),
            linkingService: linking,
            studentDataService: dataService,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('History'));
      await tester.pumpAndSettle();

      // Newest-first trip ordering & emergency ordering
      final newerTripY = tester
          .getTopLeft(find.text('Newer Campus Trip').last)
          .dy;
      final olderTripY = tester.getTopLeft(find.text('Older Library Trip')).dy;
      expect(newerTripY, lessThan(olderTripY));

      final newerEvtY = tester
          .getTopLeft(find.text('SOS Emergency Alert').last)
          .dy;
      final olderEvtY = tester
          .getTopLeft(find.text('Safety Check Timeout'))
          .dy;
      expect(newerEvtY, lessThan(olderEvtY));

      // Filter: Trips only
      await tester.tap(find.text('Trips').first);
      await tester.pumpAndSettle();
      expect(find.text('Newer Campus Trip'), findsWidgets);
      expect(find.text('Safety Check Timeout'), findsNothing);

      // Tap older trip (unknown status + missing coordinates + no completedAt) -> read-only Trip detail sheet
      await tester.tap(find.text('Older Library Trip'));
      await tester.pumpAndSettle();
      expect(find.text('Read-only trip record'), findsOneWidget);
      expect(find.text('future_trip_status'), findsOneWidget);
      expect(find.text('Location unavailable'), findsWidgets);
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('Completed'),
        ),
        findsNothing,
      );
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      // Filter: Emergencies only
      await tester.tap(find.text('Emergencies'));
      await tester.pumpAndSettle();
      expect(find.text('Older Library Trip'), findsNothing);
      expect(find.text('Safety Check Timeout'), findsOneWidget);

      // Tap emergency -> opens read-only Emergency Details
      await tester.tap(find.text('Safety Check Timeout'));
      await tester.pumpAndSettle();
      expect(find.text('Emergency Details'), findsOneWidget);
      expect(find.text('Safety Check Timeout'), findsOneWidget);
      expect(find.text('Quick Response'), findsNothing);
    },
  );

  testWidgets(
    'switching Students cancels old subscriptions and clears previous Student history immediately',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var sACancelled = false;
      final sATrips = StreamController<RawFirestoreQuerySnapshot>(
        onCancel: () => sACancelled = true,
      );
      final sAEvents = StreamController<RawFirestoreQuerySnapshot>();
      final sBTrips = StreamController<RawFirestoreQuerySnapshot>();
      final sBEvents = StreamController<RawFirestoreQuerySnapshot>();
      addTearDown(() async {
        await sATrips.close();
        await sAEvents.close();
        await sBTrips.close();
        await sBEvents.close();
      });

      final linking = ParentLinkingService.forTesting(
        resolveUidOverride: () async => 'parent-1',
        watchLinksOverride: (_) => Stream.value(
          ParentLinksSnapshot(
            links: [
              _activeLink('pair-a', 'student-a'),
              _activeLink('pair-b', 'student-b'),
            ],
          ),
        ),
        watchStudentsOverride: (_) => Stream.value(
          LinkedStudentsSnapshot(
            students: [
              _studentProfile('student-a', 'Alpha Student'),
              _studentProfile('student-b', 'Beta Student'),
            ],
          ),
        ),
      );

      final dataService = ParentStudentDataService.forTesting(
        watchQueryOverride: (spec) {
          if (spec.studentUid == 'student-a') {
            return spec.collection == ParentStudentDataService.tripsCollection
                ? sATrips.stream
                : sAEvents.stream;
          }
          return spec.collection == ParentStudentDataService.tripsCollection
              ? sBTrips.stream
              : sBEvents.stream;
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ParentHomeScreen(
            uid: 'parent-1',
            profileService: _confirmedProfileService(),
            linkingService: linking,
            studentDataService: dataService,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));

      sATrips.add(
        RawFirestoreQuerySnapshot(
          docs: [
            _tripDoc(
              id: 'trip-a',
              userId: 'student-a',
              destination: 'Alpha Secret History',
              startedAt: DateTime(2026, 12, 6, 9, 0),
            ),
          ],
          isFromCache: false,
        ),
      );
      sAEvents.add(
        const RawFirestoreQuerySnapshot(docs: [], isFromCache: false),
      );
      await tester.pumpAndSettle();

      // Switch to Beta Student on Home, then open History before Beta emits
      await tester.tap(find.widgetWithText(ChoiceChip, 'Beta Student'));
      await tester.pump();
      expect(sACancelled, isTrue);

      await tester.tap(find.text('History'));
      await tester.pump();

      expect(find.text('Loading history...'), findsOneWidget);
      expect(find.text('Alpha Secret History'), findsNothing);

      // Beta emits its own trip
      sBTrips.add(
        RawFirestoreQuerySnapshot(
          docs: [
            _tripDoc(
              id: 'trip-b',
              userId: 'student-b',
              destination: 'Beta Verified Trip',
              startedAt: DateTime(2026, 12, 6, 10, 0),
            ),
          ],
          isFromCache: false,
        ),
      );
      sBEvents.add(
        const RawFirestoreQuerySnapshot(docs: [], isFromCache: false),
      );
      await tester.pumpAndSettle();

      expect(find.text('Beta Verified Trip'), findsWidgets);
      expect(find.text('Alpha Secret History'), findsNothing);
    },
  );

  testWidgets(
    'shows loading, empty, cached/offline, stream error, and permission-denied revocation on History tab',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final linksCtrl = StreamController<ParentLinksSnapshot>();
      final studentsCtrl = StreamController<LinkedStudentsSnapshot>();
      final tripsCtrl = StreamController<RawFirestoreQuerySnapshot>();
      final eventsCtrl = StreamController<RawFirestoreQuerySnapshot>();
      addTearDown(() async {
        await linksCtrl.close();
        await studentsCtrl.close();
        await tripsCtrl.close();
        await eventsCtrl.close();
      });

      var refreshedFromServer = false;
      final linking = ParentLinkingService.forTesting(
        resolveUidOverride: () async => 'parent-1',
        watchLinksOverride: (_) => linksCtrl.stream,
        watchStudentsOverride: (_) => studentsCtrl.stream,
        refreshLinksOverride: (_) async {
          refreshedFromServer = true;
          return const ParentLinksSnapshot(links: []);
        },
        refreshStudentsOverride: (_) async =>
            const LinkedStudentsSnapshot(students: []),
      );

      final dataService = ParentStudentDataService.forTesting(
        watchQueryOverride: (spec) =>
            spec.collection == ParentStudentDataService.tripsCollection
            ? tripsCtrl.stream
            : eventsCtrl.stream,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ParentHomeScreen(
            uid: 'parent-1',
            profileService: _confirmedProfileService(),
            linkingService: linking,
            studentDataService: dataService,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));

      linksCtrl.add(
        ParentLinksSnapshot(links: [_activeLink('pair-a', 'student-a')]),
      );
      studentsCtrl.add(
        LinkedStudentsSnapshot(
          students: [_studentProfile('student-a', 'Vivo Student')],
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));

      await tester.tap(find.text('History'));
      await tester.pump();
      expect(find.text('Loading history...'), findsOneWidget);

      // Empty cached state shows cache banner + No History Yet
      tripsCtrl.add(
        const RawFirestoreQuerySnapshot(docs: [], isFromCache: true),
      );
      eventsCtrl.add(
        const RawFirestoreQuerySnapshot(docs: [], isFromCache: true),
      );
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Showing cached history records'),
        findsOneWidget,
      );
      expect(find.text('No History Yet'), findsOneWidget);

      // Stream error on trips surfaces error banner
      tripsCtrl.addError(
        FirebaseException(
          plugin: 'cloud_firestore',
          code: 'unavailable',
          message: 'Offline.',
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Unable to reach the server to sync trip records'),
        findsOneWidget,
      );

      // Permission denied triggers server refresh and clears Student
      eventsCtrl.addError(
        FirebaseException(
          plugin: 'cloud_firestore',
          code: 'permission-denied',
          message: 'Revoked.',
        ),
      );
      await tester.pumpAndSettle();
      expect(refreshedFromServer, isTrue);
      expect(find.text('No History Yet'), findsOneWidget);
    },
  );

  testWidgets(
    'History displays RESOLVED case status and Current Trip filters ongoing trips',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final linking = ParentLinkingService.forTesting(
        resolveUidOverride: () async => 'parent-1',
        watchLinksOverride: (_) => Stream.value(
          ParentLinksSnapshot(links: [_activeLink('pair-a', 'student-a')]),
        ),
        watchStudentsOverride: (_) => Stream.value(
          LinkedStudentsSnapshot(
            students: [_studentProfile('student-a', 'Paw Student')],
          ),
        ),
      );

      final emergencyLifecycle = ParentEmergencyLifecycleService.forTesting(
        watchQueryOverride: (spec) {
          return Stream.value(
            RawFirestoreQuerySnapshot(
              docs: [
                RawFirestoreDoc(
                  id: 'evt_100',
                  data: <String, dynamic>{
                    'eventId': 'evt_100',
                    'studentUid': 'student-a',
                    'tripId': 'trip-cancelled',
                    'emergencyType': 'SOS',
                    'triggeredAt': Timestamp.fromDate(DateTime(2026, 12, 11, 15, 0)),
                    'status': 'resolved',
                    'tripLockRequired': true,
                    'createdAt': Timestamp.fromDate(DateTime(2026, 12, 11, 15, 0)),
                    'updatedAt': Timestamp.fromDate(DateTime(2026, 12, 11, 15, 10)),
                  },
                ),
              ],
              isFromCache: false,
            ),
          );
        },
      );

      final dataService = ParentStudentDataService.forTesting(
        watchQueryOverride: (spec) {
          if (spec.collection == ParentStudentDataService.tripsCollection) {
            return Stream.value(
              RawFirestoreQuerySnapshot(
                docs: [
                  _tripDoc(
                    id: 'trip-cancelled',
                    userId: 'student-a',
                    destination: 'Campus',
                    status: 'cancelled',
                    startedAt: DateTime(2026, 12, 11, 14, 0),
                  ),
                ],
                isFromCache: false,
              ),
            );
          }
          return Stream.value(
            RawFirestoreQuerySnapshot(
              docs: [
                _emergencyDoc(
                  id: 'evt_100',
                  userId: 'student-a',
                  emergencyType: 'SOS',
                  triggeredAt: DateTime(2026, 12, 11, 15, 0),
                ),
              ],
              isFromCache: false,
            ),
          );
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ParentHomeScreen(
            uid: 'parent-1',
            profileService: _confirmedProfileService(),
            linkingService: linking,
            studentDataService: dataService,
            emergencyLifecycleService: emergencyLifecycle,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Current Trip section should show clean empty state for active trip
      expect(find.text('Current Trip'), findsOneWidget);
      expect(find.text('No active trip in progress for Paw Student.'), findsOneWidget);

      // Open History tab
      await tester.tap(find.text('History'));
      await tester.pumpAndSettle();

      // History should display RESOLVED status pill in green instead of ACTIVE
      expect(find.text('RESOLVED'), findsOneWidget);
      expect(find.text('ACTIVE'), findsNothing);
    },
  );
}
