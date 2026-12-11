import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parent_app/screens/parent_home_screen.dart';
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
  String status = 'active',
  required DateTime startedAt,
  DateTime? completedAt,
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
    },
  );
}

RawFirestoreDoc _emergencyDoc({
  required String id,
  required String userId,
  String emergencyType = 'SOS',
  String tripId = 'trip-1',
  required DateTime triggeredAt,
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
    },
  );
}

void main() {
  testWidgets(
    'renders trip & emergency derived updates newest-first, supports All/New filter, detail sheet, and unknown/malformed records',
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
                    id: 'trip-1',
                    userId: 'student-a',
                    destination: 'PUP Santa Maria',
                    status: 'active',
                    startedAt: DateTime(2026, 12, 6, 9, 0),
                  ),
                  _tripDoc(
                    id: 'trip-unknown',
                    userId: 'student-a',
                    destination: 'Town Plaza',
                    status: 'custom_future_status',
                    startedAt: DateTime(2026, 12, 6, 8, 30),
                  ),
                  const RawFirestoreDoc(
                    id: 'trip-malformed',
                    data: {'invalid': true},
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
                  id: 'evt-sos',
                  userId: 'student-a',
                  emergencyType: 'SOS',
                  triggeredAt: DateTime(2026, 12, 6, 10, 0),
                ),
                _emergencyDoc(
                  id: 'evt-future',
                  userId: 'student-a',
                  emergencyType: 'FUTURE_TYPE',
                  triggeredAt: DateTime(2026, 12, 6, 9, 30),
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

      await tester.tap(find.text('Updates'));
      await tester.pumpAndSettle();

      // Newest-first vertical ordering: SOS (10:00) above Emergency Alert (9:30) above Trip Started (9:00) above Trip Status Recorded (8:30)
      final sosY = tester.getTopLeft(find.text('SOS Emergency Alert').last).dy;
      final unknownEvtY = tester.getTopLeft(find.text('Emergency Alert')).dy;
      final tripY = tester.getTopLeft(find.text('Trip Started').last).dy;
      final unknownTripY = tester
          .getTopLeft(find.text('Trip Status Recorded'))
          .dy;
      expect(sosY, lessThan(unknownEvtY));
      expect(unknownEvtY, lessThan(tripY));
      expect(tripY, lessThan(unknownTripY));

      // Tap SOS update -> opens read-only detail sheet and marks it SEEN locally
      await tester.tap(find.text('SOS Emergency Alert').last);
      await tester.pumpAndSettle();
      expect(find.text('Emergency Status'), findsOneWidget);
      expect(find.text('ACTIVE'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      // Switch to 'New' filter: seen SOS update is hidden; unseen updates remain visible
      await tester.tap(find.text('New'));
      await tester.pumpAndSettle();
      expect(find.text('Trip Started'), findsWidgets);
      expect(find.text('Trip Status Recorded'), findsOneWidget);

      // Switch back to 'All': SOS reappears marked SEEN
      await tester.tap(find.text('All'));
      await tester.pumpAndSettle();
      expect(find.text('SEEN'), findsOneWidget);
    },
  );

  testWidgets(
    'switching Students cancels old subscriptions and clears previous Student updates immediately',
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
              destination: 'Alpha Secret Place',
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

      // Switch to Beta Student on Home, then open Updates before Beta emits
      await tester.tap(find.widgetWithText(ChoiceChip, 'Beta Student'));
      await tester.pump();
      expect(sACancelled, isTrue);

      await tester.tap(find.text('Updates'));
      await tester.pump();

      expect(find.text('Loading updates...'), findsOneWidget);
      expect(find.textContaining('Alpha Secret Place'), findsNothing);

      // Beta emits its own trip
      sBTrips.add(
        RawFirestoreQuerySnapshot(
          docs: [
            _tripDoc(
              id: 'trip-b',
              userId: 'student-b',
              destination: 'Beta Campus',
              status: 'arrived',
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

      expect(find.textContaining('Beta Campus'), findsOneWidget);
      expect(find.textContaining('Alpha Secret Place'), findsNothing);
    },
  );

  testWidgets(
    'shows loading, empty, cached/offline, stream error, and permission-denied revocation on Updates tab',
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

      await tester.tap(find.text('Updates'));
      await tester.pump();
      expect(find.text('Loading updates...'), findsOneWidget);

      // Empty cached state shows cache banner + No Updates Yet
      tripsCtrl.add(
        const RawFirestoreQuerySnapshot(docs: [], isFromCache: true),
      );
      eventsCtrl.add(
        const RawFirestoreQuerySnapshot(docs: [], isFromCache: true),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Showing cached updates'), findsOneWidget);
      expect(find.text('No Updates Yet'), findsOneWidget);

      // Generic error on trips while events ok surfaces error banner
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
      expect(find.text('No Updates Yet'), findsOneWidget);
    },
  );
}
