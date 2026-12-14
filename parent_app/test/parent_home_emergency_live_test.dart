import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parent_app/screens/parent_home_screen.dart';
import 'package:parent_app/services/parent_emergency_lifecycle_service.dart';
import 'package:parent_app/services/parent_linking_service.dart';
import 'package:parent_app/services/parent_profile_service.dart';
import 'package:parent_app/services/parent_student_data_service.dart';
import 'package:parent_app/widgets/ui_helpers.dart';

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
  DateTime? startedAt,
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
      'startedAt': Timestamp.fromDate(startedAt ?? DateTime(2026, 12, 6, 10, 0)),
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
  DateTime? triggeredAt,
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
      'triggeredAt': Timestamp.fromDate(
        triggeredAt ?? DateTime(2026, 12, 6, 10, 15),
      ),
      'status': 'active',
      'latitude': ?lat,
      'longitude': ?lng,
    },
  );
}

void main() {
  testWidgets(
    'displays live current trip, emergency alert, derived recent activity, and opens read-only Emergency Details',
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
                    id: 'trip-a1',
                    userId: 'student-a',
                    destination: 'PUP Santa Maria Campus',
                    status: 'active',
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
                  id: 'evt-a1',
                  userId: 'student-a',
                  emergencyType: 'SOS',
                  tripId: 'trip-a1',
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

      // Home displays live emergency, live trip, and derived recent activity
      expect(find.text('SOS Emergency Alert'), findsWidgets);
      expect(find.text('PUP Santa Maria Campus'), findsOneWidget);
      expect(find.text('In Progress'), findsOneWidget);
      expect(find.text('Trip Started'), findsOneWidget);
      expect(find.text('Location unavailable'), findsWidgets);

      // Navigate to Emergency Details from Home
      await tester.tap(find.text('View Emergency Details'));
      await tester.pumpAndSettle();

      expect(find.text('Emergency Details'), findsOneWidget);
      expect(find.text('SOS Emergency Alert'), findsOneWidget);
      expect(find.text('ACTIVE'), findsOneWidget);
      expect(find.text('Vivo Student'), findsOneWidget);
      expect(find.text('PUP Santa Maria'), findsOneWidget);
      expect(find.text('trip-a1'), findsOneWidget);
      expect(find.text('Location unavailable'), findsOneWidget);
      expect(
        find.text('Map coordinates are currently unavailable.'),
        findsOneWidget,
      );
      // Strictly read-only: no Quick Response, no Acknowledge/Resolve, no Program
      expect(find.text('Quick Response'), findsNothing);
      expect(find.text('Acknowledge Emergency'), findsNothing);
      expect(find.text('Resolve Emergency'), findsNothing);
      expect(find.text('Program'), findsNothing);
    },
  );

  testWidgets(
    'switching Students cancels previous subscriptions and immediately clears Student A records',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var studentATripsCancelled = false;
      var studentAEventsCancelled = false;

      final sATrips = StreamController<RawFirestoreQuerySnapshot>(
        onCancel: () => studentATripsCancelled = true,
      );
      final sAEvents = StreamController<RawFirestoreQuerySnapshot>(
        onCancel: () => studentAEventsCancelled = true,
      );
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
      await tester.pump();

      sATrips.add(
        RawFirestoreQuerySnapshot(
          docs: [
            _tripDoc(
              id: 'trip-a',
              userId: 'student-a',
              destination: 'Alpha Secret Destination',
            ),
          ],
          isFromCache: false,
        ),
      );
      sAEvents.add(
        RawFirestoreQuerySnapshot(
          docs: [
            _emergencyDoc(
              id: 'evt-a',
              userId: 'student-a',
              emergencyType: 'SOS',
            ),
          ],
          isFromCache: false,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Alpha Secret Destination'), findsOneWidget);
      expect(find.text('SOS Emergency Alert'), findsWidgets);

      // Switch to Beta Student BEFORE Beta's streams emit
      await tester.tap(find.widgetWithText(ChoiceChip, 'Beta Student'));
      await tester.pump();

      // Old subscriptions cancelled and Alpha's data cleared immediately!
      expect(studentATripsCancelled, isTrue);
      expect(studentAEventsCancelled, isTrue);
      expect(find.text('Alpha Secret Destination'), findsNothing);
      expect(find.text('SOS Emergency Alert'), findsNothing);
      expect(find.text('Loading current trip...'), findsOneWidget);

      // Emit Beta's live data
      sBTrips.add(
        RawFirestoreQuerySnapshot(
          docs: [
            _tripDoc(
              id: 'trip-b',
              userId: 'student-b',
              destination: 'Beta Library',
              status: 'active',
            ),
          ],
          isFromCache: false,
        ),
      );
      sBEvents.add(
        const RawFirestoreQuerySnapshot(docs: [], isFromCache: false),
      );
      await tester.pumpAndSettle();

      expect(find.text('Beta Library'), findsOneWidget);
      expect(find.text('Alpha Secret Destination'), findsNothing);
    },
  );

  testWidgets(
    'handles permission-denied revocation, cached/offline, loading, and error states on Home and Emergency tabs',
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
        refreshStudentsOverride: (_) async {
          return const LinkedStudentsSnapshot(students: []);
        },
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

      // Loading state before data arrives
      expect(find.text('Loading emergency alerts...'), findsOneWidget);
      expect(find.text('Loading current trip...'), findsOneWidget);

      // Cached emergency emission surfaces offline/cached banner
      tripsCtrl.add(
        const RawFirestoreQuerySnapshot(docs: [], isFromCache: true),
      );
      eventsCtrl.add(
        RawFirestoreQuerySnapshot(
          docs: [
            _emergencyDoc(
              id: 'evt-cached',
              userId: 'student-a',
              emergencyType: 'TIMEOUT_ESCALATION',
              lat: 14.8694,
              lng: 120.9991,
            ),
          ],
          isFromCache: true,
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Showing cached data'),
        findsOneWidget,
      );
      expect(find.text('Safety Check Timeout'), findsWidgets);

      // Switch to Emergency tab and verify live emergency list + cache banner
      await tester.tap(find.text('Emergency'));
      await tester.pumpAndSettle();
      expect(find.text('Safety Check Timeout'), findsOneWidget);
      expect(find.text('14.86940, 120.99910'), findsOneWidget);
      expect(
        find.textContaining('Showing cached emergency records'),
        findsOneWidget,
      );

      // Simulate permission-denied after Student unlinks Parent
      eventsCtrl.addError(
        FirebaseException(
          plugin: 'cloud_firestore',
          code: 'permission-denied',
          message: 'Permission denied.',
        ),
      );
      await tester.pumpAndSettle();

      // Server refresh was triggered and revoked Student data was cleared
      expect(refreshedFromServer, isTrue);
      expect(find.text('Safety Check Timeout'), findsNothing);
    },
  );

  group('Home Active Emergency lifecycle filtering', () {
    RawFirestoreDoc caseDoc({
      required String caseId,
      required String eventId,
      required String studentUid,
      required String status,
      String emergencyType = 'SOS',
      DateTime? createdAt,
      int repeatCount = 1,
    }) {
      final ts = Timestamp.fromDate(createdAt ?? DateTime(2026, 12, 8, 10, 0));
      return RawFirestoreDoc(
        id: caseId,
        data: <String, dynamic>{
          'eventId': eventId,
          'studentUid': studentUid,
          'tripId': 'trip-1',
          'emergencyType': emergencyType,
          'triggeredAt': ts,
          'status': status,
          'tripLockRequired': true,
          'createdAt': ts,
          'updatedAt': ts,
          'repeatCount': repeatCount,
        },
      );
    }

    testWidgets(
      'newCase, seen, and acknowledged appear on Home; resolved disappears immediately even when matched emergency_events record remains',
      (tester) async {
        tester.view.physicalSize = const Size(900, 1800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final casesCtrl = StreamController<RawFirestoreQuerySnapshot>();
        addTearDown(casesCtrl.close);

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
                const RawFirestoreQuerySnapshot(docs: [], isFromCache: false),
              );
            }
            // Immutable emergency_events record stays status: 'active' forever.
            return Stream.value(
              RawFirestoreQuerySnapshot(
                docs: [
                  _emergencyDoc(
                    id: 'evt-lifecycle-1',
                    userId: 'student-a',
                    emergencyType: 'SOS',
                  ),
                ],
                isFromCache: false,
              ),
            );
          },
        );

        final lifecycleService = ParentEmergencyLifecycleService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          watchQueryOverride: (_) => casesCtrl.stream,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ParentHomeScreen(
              uid: 'parent-1',
              profileService: _confirmedProfileService(),
              linkingService: linking,
              studentDataService: dataService,
              emergencyLifecycleService: lifecycleService,
            ),
          ),
        );

        // 1. newCase -> visible on Home with NEW pill.
        casesCtrl.add(
          RawFirestoreQuerySnapshot(
            docs: [
              caseDoc(
                caseId: 'case-1',
                eventId: 'evt-lifecycle-1',
                studentUid: 'student-a',
                status: 'new',
              ),
            ],
            isFromCache: false,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('NEW'), findsOneWidget);
        expect(find.text('View Emergency Details'), findsOneWidget);
        expect(
          find.text('No active emergency alerts for Vivo Student.'),
          findsNothing,
        );

        // 2. seen -> remains visible on Home with SEEN pill.
        casesCtrl.add(
          RawFirestoreQuerySnapshot(
            docs: [
              caseDoc(
                caseId: 'case-1',
                eventId: 'evt-lifecycle-1',
                studentUid: 'student-a',
                status: 'seen',
              ),
            ],
            isFromCache: false,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('SEEN'), findsOneWidget);
        expect(find.text('View Emergency Details'), findsOneWidget);

        // 3. acknowledged -> remains visible on Home with ACKNOWLEDGED pill.
        casesCtrl.add(
          RawFirestoreQuerySnapshot(
            docs: [
              caseDoc(
                caseId: 'case-1',
                eventId: 'evt-lifecycle-1',
                studentUid: 'student-a',
                status: 'acknowledged',
              ),
            ],
            isFromCache: false,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('ACKNOWLEDGED'), findsOneWidget);
        expect(find.text('View Emergency Details'), findsOneWidget);

        // 4. resolved -> immediately disappears from Home; matched event does NOT reappear.
        casesCtrl.add(
          RawFirestoreQuerySnapshot(
            docs: [
              caseDoc(
                caseId: 'case-1',
                eventId: 'evt-lifecycle-1',
                studentUid: 'student-a',
                status: 'resolved',
              ),
            ],
            isFromCache: false,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('No active emergency alerts for Vivo Student.'),
          findsOneWidget,
        );
        expect(find.text('View Emergency Details'), findsNothing);

        // 5. Emergency tab still shows the resolved lifecycle case history!
        await tester.tap(find.text('Emergency'));
        await tester.pumpAndSettle();
        expect(find.text('RESOLVED'), findsOneWidget);
        expect(find.text('SOS Emergency Alert'), findsOneWidget);
      },
    );

    testWidgets(
      'multiple cases: Home shows latest eligible unresolved case with consistent count, and unknown case does not hide valid unresolved case',
      (tester) async {
        tester.view.physicalSize = const Size(900, 1800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final casesCtrl = StreamController<RawFirestoreQuerySnapshot>();
        addTearDown(casesCtrl.close);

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
          watchQueryOverride: (_) => Stream.value(
            const RawFirestoreQuerySnapshot(docs: [], isFromCache: false),
          ),
        );

        final lifecycleService = ParentEmergencyLifecycleService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          watchQueryOverride: (_) => casesCtrl.stream,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ParentHomeScreen(
              uid: 'parent-1',
              profileService: _confirmedProfileService(),
              linkingService: linking,
              studentDataService: dataService,
              emergencyLifecycleService: lifecycleService,
            ),
          ),
        );

        // Ordered newest-first: unknown (newest), resolved, acknowledged (latest valid unresolved), seen.
        casesCtrl.add(
          RawFirestoreQuerySnapshot(
            docs: [
              caseDoc(
                caseId: 'case-unknown',
                eventId: 'evt-unknown',
                studentUid: 'student-a',
                status: 'future_status_v9',
                emergencyType: 'SOS',
                createdAt: DateTime(2026, 12, 8, 10, 30),
              ),
              caseDoc(
                caseId: 'case-resolved',
                eventId: 'evt-resolved',
                studentUid: 'student-a',
                status: 'resolved',
                emergencyType: 'SOS',
                createdAt: DateTime(2026, 12, 8, 10, 20),
              ),
              caseDoc(
                caseId: 'case-ack',
                eventId: 'evt-ack',
                studentUid: 'student-a',
                status: 'acknowledged',
                emergencyType: 'TIMEOUT_ESCALATION',
                createdAt: DateTime(2026, 12, 8, 10, 10),
              ),
              caseDoc(
                caseId: 'case-seen',
                eventId: 'evt-seen',
                studentUid: 'student-a',
                status: 'seen',
                emergencyType: 'SOS',
                createdAt: DateTime(2026, 12, 8, 10, 0),
              ),
            ],
            isFromCache: false,
          ),
        );
        await tester.pumpAndSettle();

        // Unknown case does NOT hide the valid unresolved ACKNOWLEDGED case (TIMEOUT_ESCALATION).
        expect(find.text('Safety Check Timeout'), findsOneWidget);
        expect(find.text('ACKNOWLEDGED'), findsOneWidget);
        expect(
          find.textContaining('1 emergency case has an unrecognized status'),
          findsOneWidget,
        );
        // Active unresolved count is 2 (acknowledged + seen), consistent across Home & nav badge.
        expect(find.text('2'), findsWidgets);

        // When only an unknown case remains, it is NOT silently treated as resolved.
        casesCtrl.add(
          RawFirestoreQuerySnapshot(
            docs: [
              caseDoc(
                caseId: 'case-unknown',
                eventId: 'evt-unknown',
                studentUid: 'student-a',
                status: 'future_status_v9',
                emergencyType: 'SOS',
              ),
            ],
            isFromCache: false,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('UNKNOWN'), findsOneWidget);
        expect(
          find.textContaining('Unrecognized emergency status'),
          findsOneWidget,
        );
        expect(
          find.text('No active emergency alerts for Vivo Student.'),
          findsNothing,
        );
      },
    );

    testWidgets(
      'repeated SOS updates existing case card without creating duplicate cards and displays SOS REPEATED ×2 badge',
      (tester) async {
        tester.view.physicalSize = const Size(900, 1800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final casesCtrl = StreamController<RawFirestoreQuerySnapshot>();
        addTearDown(casesCtrl.close);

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
          watchQueryOverride: (_) => Stream.value(
            const RawFirestoreQuerySnapshot(docs: [], isFromCache: false),
          ),
        );

        final lifecycleService = ParentEmergencyLifecycleService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          watchQueryOverride: (_) => casesCtrl.stream,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ParentHomeScreen(
              uid: 'parent-1',
              profileService: _confirmedProfileService(),
              linkingService: linking,
              studentDataService: dataService,
              emergencyLifecycleService: lifecycleService,
            ),
          ),
        );

        // 1. Initial emission: active emergency with repeatCount = 1
        casesCtrl.add(
          RawFirestoreQuerySnapshot(
            docs: [
              caseDoc(
                caseId: 'case-repeat-1',
                eventId: 'evt-repeat-1',
                studentUid: 'student-a',
                status: 'new',
                repeatCount: 1,
              ),
            ],
            isFromCache: false,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('View Emergency Details'), findsOneWidget);
        expect(find.textContaining('SOS REPEATED'), findsNothing);

        // 2. Updated stream emission: same caseId with repeatCount = 2
        casesCtrl.add(
          RawFirestoreQuerySnapshot(
            docs: [
              caseDoc(
                caseId: 'case-repeat-1',
                eventId: 'evt-repeat-1',
                studentUid: 'student-a',
                status: 'new',
                repeatCount: 2,
              ),
            ],
            isFromCache: false,
          ),
        );
        await tester.pumpAndSettle();

        // 3. Existing Parent Home card updates without creating a duplicate card
        expect(find.text('View Emergency Details'), findsOneWidget);

        // 4. Opening Emergency Details displays 'SOS REPEATED ×2' badge
        await tester.tap(find.text('View Emergency Details'));
        await tester.pumpAndSettle();

        expect(find.textContaining('SOS REPEATED ×2'), findsOneWidget);
      },
    );

    testWidgets(
      'repeat SOS with both events and cases streams keeps count at 1 and clears completely on resolution',
      (tester) async {
        tester.view.physicalSize = const Size(900, 1800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final casesCtrl = StreamController<RawFirestoreQuerySnapshot>();
        final eventsCtrl = StreamController<RawFirestoreQuerySnapshot>();
        addTearDown(casesCtrl.close);
        addTearDown(eventsCtrl.close);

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
            if (spec.collection ==
                ParentStudentDataService.emergencyEventsCollection) {
              return eventsCtrl.stream;
            }
            return Stream.value(
              const RawFirestoreQuerySnapshot(docs: [], isFromCache: false),
            );
          },
        );

        final lifecycleService = ParentEmergencyLifecycleService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          watchQueryOverride: (_) => casesCtrl.stream,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ParentHomeScreen(
              uid: 'parent-1',
              profileService: _confirmedProfileService(),
              linkingService: linking,
              studentDataService: dataService,
              emergencyLifecycleService: lifecycleService,
            ),
          ),
        );

        final t1 = Timestamp.fromDate(DateTime(2026, 12, 8, 10, 0));
        final t2 = Timestamp.fromDate(DateTime(2026, 12, 8, 10, 2));
        final t3 = Timestamp.fromDate(DateTime(2026, 12, 8, 10, 4));

        RawFirestoreDoc makeEvent(
          String id, {
          String? caseId,
          required Timestamp ts,
        }) {
          return RawFirestoreDoc(
            id: id,
            data: <String, dynamic>{
              'userId': 'student-a',
              'tripId': 'trip-1',
              'emergencyType': 'SOS',
              'triggeredAt': ts,
              'status': 'active',
              'caseId': ?caseId,
            },
          );
        }

        // 1. First SOS: 1 event + 1 case
        eventsCtrl.add(
          RawFirestoreQuerySnapshot(
            docs: [makeEvent('evt-1', caseId: 'evt-1', ts: t1)],
            isFromCache: false,
          ),
        );
        casesCtrl.add(
          RawFirestoreQuerySnapshot(
            docs: [
              caseDoc(
                caseId: 'evt-1',
                eventId: 'evt-1',
                studentUid: 'student-a',
                status: 'new',
                repeatCount: 1,
              ),
            ],
            isFromCache: false,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('View Emergency Details'), findsOneWidget);
        expect(find.text('1'), findsWidgets);

        // 2. Repeat SOS (#2 and #3): new event IDs pointing to caseId='evt-1'
        eventsCtrl.add(
          RawFirestoreQuerySnapshot(
            docs: [
              makeEvent('evt-3', caseId: 'evt-1', ts: t3),
              makeEvent('evt-2', caseId: 'evt-1', ts: t2),
              makeEvent('evt-1', caseId: 'evt-1', ts: t1),
            ],
            isFromCache: false,
          ),
        );
        casesCtrl.add(
          RawFirestoreQuerySnapshot(
            docs: [
              caseDoc(
                caseId: 'evt-1',
                eventId: 'evt-1',
                studentUid: 'student-a',
                status: 'acknowledged',
                repeatCount: 3,
              ),
            ],
            isFromCache: false,
          ),
        );
        await tester.pumpAndSettle();

        // Still exactly 1 active emergency card; repeat events must NOT inflate Emergency Alert count to 3
        expect(find.text('View Emergency Details'), findsOneWidget);
        final emergencyHeader = tester.widget<SectionHeader>(
          find.widgetWithText(SectionHeader, 'Emergency Alert'),
        );
        expect(emergencyHeader.count, 1);

        // 3. Parent resolves case 'evt-1': all 3 events remain in emergency_events,
        //    but NO active alert or stale legacy alert may remain on Parent Home.
        casesCtrl.add(
          RawFirestoreQuerySnapshot(
            docs: [
              caseDoc(
                caseId: 'evt-1',
                eventId: 'evt-1',
                studentUid: 'student-a',
                status: 'resolved',
                repeatCount: 3,
              ),
            ],
            isFromCache: false,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('View Emergency Details'), findsNothing);
        expect(
          find.text('No active emergency alerts for Vivo Student.'),
          findsOneWidget,
        );

        // 4. Legitimate unmatched legacy event (no caseId, no matching case)
        //    still surfaces as an active legacy alert and is NOT swallowed by resolved case 'evt-1'.
        eventsCtrl.add(
          RawFirestoreQuerySnapshot(
            docs: [
              makeEvent('evt-legacy-unmatched', ts: t3),
              makeEvent('evt-3', caseId: 'evt-1', ts: t3),
              makeEvent('evt-2', caseId: 'evt-1', ts: t2),
              makeEvent('evt-1', caseId: 'evt-1', ts: t1),
            ],
            isFromCache: false,
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.text('No active emergency alerts for Vivo Student.'),
          findsNothing,
        );
      },
    );
  });
}
