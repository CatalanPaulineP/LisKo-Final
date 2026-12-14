import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parent_app/screens/link_student_screen.dart';
import 'package:parent_app/screens/parent_home_screen.dart';
import 'package:parent_app/screens/parent_settings_screen.dart';
import 'package:parent_app/services/parent_linking_service.dart';
import 'package:parent_app/services/parent_profile_service.dart';
import 'package:parent_app/widgets/ui_helpers.dart';

ParentProfileService _confirmedParentProfileService({
  String uid = 'parent_uid_1',
  String fullName = 'Elena Reyes',
  String? relationship = 'Parent',
}) {
  return ParentProfileService.forTesting(
    resolveUidOverride: () async => uid,
    fetchServerDocOverride: (_) async => {
      'parentUid': uid,
      'fullName': fullName,
      'relationship': relationship,
    },
    callUpsertOverride: (payload) async => {
      'parentUid': uid,
      'fullName': payload['fullName'],
      'relationship': payload['relationship'],
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
    },
  );
}

ParentAccountLinkRecord _makeLink({
  required String pairId,
  required String studentUid,
  required ParentLinkStatus status,
  String parentUid = 'parent_uid_1',
  String attemptId = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  DateTime? requestedAt,
  DateTime? expiresAt,
  DateTime? approvedAt,
  DateTime? updatedAt,
}) {
  final base = DateTime(2026, 6, 1, 10, 0);
  return ParentAccountLinkRecord(
    pairId: pairId,
    studentUid: studentUid,
    parentUid: parentUid,
    status: status,
    attemptId: attemptId,
    requestedAt: requestedAt ?? base,
    expiresAt: expiresAt ?? base.add(const Duration(minutes: 10)),
    approvedAt: approvedAt,
    updatedAt: updatedAt ?? base,
  );
}

LinkedStudentProfile _makeStudent({
  required String studentUid,
  required String fullName,
  String campus = 'PUP Santa Maria',
  List<String> activeParentUids = const ['parent_uid_1'],
}) {
  return LinkedStudentProfile(
    studentUid: studentUid,
    fullName: fullName,
    campus: campus,
    activeParentUids: activeParentUids,
  );
}

void main() {
  group('ParentLinkingService unit tests', () {
    test('1. Successful QR direct link request returns success', () async {
      final now = DateTime(2026, 6, 1, 10, 0);

      final service = ParentLinkingService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        nowOverride: () => now,
        callFunctionOverride: (name, payload) async {
          expect(name, 'createDirectLinkRequest');
          expect(payload, {'studentUid': 'student_uid_1'});
          return {
            'pairId': 'link_student_uid_1_parent_uid_1',
            'studentUid': 'student_uid_1',
            'parentUid': 'parent_uid_1',
            'attemptId': 'att_123',
            'status': 'pending',
            'expiresAt': now.add(const Duration(hours: 24)).millisecondsSinceEpoch,
          };
        },
      );

      final result = await service.createDirectLinkRequest(studentUid: 'student_uid_1');
      expect(result.isSuccess, isTrue);
      expect(result.data?.studentUid, 'student_uid_1');
      expect(result.data?.parentUid, 'parent_uid_1');
      expect(result.data?.pairId, 'link_student_uid_1_parent_uid_1');
      expect(result.data?.status, ParentLinkStatus.pending);
    });

    test('2. Permission-denied error returns failure without fake success', () async {
      final service = ParentLinkingService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        callFunctionOverride: (_, _) async {
          throw FirebaseFunctionsException(
            code: 'permission-denied',
            message: 'You are not authorized to send connection requests.',
          );
        },
      );

      final result = await service.createDirectLinkRequest(studentUid: 'student_uid_1');
      expect(result.isSuccess, isFalse);
      expect(result.errorCode, ParentLinkingErrorCode.permissionDenied);
      expect(result.errorMessage, 'You are not authorized to send connection requests.');
    });

    test('3. Network / unavailable error returns failure without fake success', () async {
      final service = ParentLinkingService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        callFunctionOverride: (_, _) async {
          throw FirebaseFunctionsException(
            code: 'unavailable',
            message: 'Network offline',
          );
        },
      );

      final result = await service.createDirectLinkRequest(studentUid: 'student_uid_1');
      expect(result.isSuccess, isFalse);
      expect(result.errorCode, ParentLinkingErrorCode.unavailable);
    });

    test('4. Unexpected error returns failure without fake success', () async {
      final service = ParentLinkingService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        callFunctionOverride: (_, _) async {
          throw Exception('Unexpected Firestore write failure');
        },
      );

      final result = await service.createDirectLinkRequest(studentUid: 'student_uid_1');
      expect(result.isSuccess, isFalse);
      expect(result.errorCode, ParentLinkingErrorCode.unknown);
    });

    test('11. Locally derived expired display status keeps stored backend status distinct', () {
      final now = DateTime(2026, 6, 1, 10, 15);
      final link = _makeLink(
        pairId: 'pair_exp',
        studentUid: 'student_1',
        status: ParentLinkStatus.pending,
        requestedAt: DateTime(2026, 6, 1, 10, 0),
        expiresAt: DateTime(2026, 6, 1, 10, 10),
      );

      expect(link.status, ParentLinkStatus.pending);
      expect(link.isExpiredAt(now), isTrue);
      expect(link.displayStatusAt(now), ParentLinkStatus.expired);

      final snap = ParentLinksSnapshot(links: [link]);
      expect(snap.pendingLinksAt(now), isEmpty);
      expect(snap.inactiveLinksAt(now).length, 1);
    });

    test('20. Duplicate simultaneous unlink submissions are prevented', () async {
      final unlinkCompleter = Completer<Map<String, dynamic>>();
      var unlinkCalls = 0;

      final service = ParentLinkingService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        callFunctionOverride: (name, _) {
          unlinkCalls++;
          return unlinkCompleter.future;
        },
      );

      final firstUnlink = service.unlinkParent(pairId: 'pair_1');
      final secondUnlink = await service.unlinkParent(pairId: 'pair_1');
      expect(secondUnlink.isSuccess, isFalse);
      expect(secondUnlink.errorCode, ParentLinkingErrorCode.inFlight);
      expect(unlinkCalls, 1);

      unlinkCompleter.complete({
        'pairId': 'pair_1',
        'status': 'unlinked',
        'activeParentCount': 0,
      });

      expect((await firstUnlink).isSuccess, isTrue);
    });

    test('21. generateAttemptId produces 32 cryptographically secure hex characters', () {
      final attempt1 = ParentLinkingService.generateAttemptId();
      final attempt2 = ParentLinkingService.generateAttemptId();

      expect(attempt1.length, 32);
      expect(attempt2.length, 32);
      expect(RegExp(r'^[0-9a-f]{32}$').hasMatch(attempt1), isTrue);
      expect(RegExp(r'^[0-9a-f]{32}$').hasMatch(attempt2), isTrue);
      expect(attempt1, isNot(equals(attempt2)));
    });
  });

  group('Parent App Linking UI widget tests', () {
    testWidgets('6. Offline request submission is blocked cleanly in LinkStudentScreen', (tester) async {
      var called = false;
      final service = ParentLinkingService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        callFunctionOverride: (_, _) async {
          called = true;
          return {};
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: LinkStudentScreen(
            linkingService: service,
            isOffline: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('You appear to be offline'), findsOneWidget);
      final scanButton = tester.widget<AppActionButton>(
        find.widgetWithText(AppActionButton, 'Scan Student QR Code'),
      );
      expect(scanButton.onPressed, isNull);
      expect(called, isFalse);
    });

    testWidgets('7, 8, 9. Pending request shows waiting state without exposing Student name, then transitions to active with real Student profile', (tester) async {
      final now = DateTime(2026, 6, 1, 10, 0);
      final linksController = StreamController<ParentLinksSnapshot>.broadcast();
      final studentsController = StreamController<LinkedStudentsSnapshot>.broadcast();
      addTearDown(linksController.close);
      addTearDown(studentsController.close);

      final initialPending = _makeLink(
        pairId: 'pair_live',
        studentUid: 'student_real_1',
        status: ParentLinkStatus.pending,
        expiresAt: now.add(const Duration(minutes: 10)),
      );

      final service = ParentLinkingService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        nowOverride: () => now,
        watchLinksOverride: (_) => linksController.stream,
        watchStudentsOverride: (_) => studentsController.stream,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: LinkStudentScreen(
            linkingService: service,
            initialPendingLink: initialPending,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Pending state: neutral message, NO Student full name exposed
      expect(find.text('Waiting for Student Approval'), findsOneWidget);
      expect(
        find.text('Your connection request has been sent. Waiting for the Student to approve.'),
        findsOneWidget,
      );
      expect(find.text('Juan Dela Cruz'), findsNothing);
      expect(find.text('Alex Santos'), findsNothing);

      // Student approves -> account_links becomes active + students query authorizes profile
      linksController.add(
        ParentLinksSnapshot(
          links: [
            _makeLink(
              pairId: 'pair_live',
              studentUid: 'student_real_1',
              status: ParentLinkStatus.active,
              approvedAt: now,
            ),
          ],
        ),
      );
      studentsController.add(
        LinkedStudentsSnapshot(
          students: [
            _makeStudent(
              studentUid: 'student_real_1',
              fullName: 'Juan Dela Cruz',
              campus: 'PUP Santa Maria',
            ),
          ],
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Student Connected'), findsOneWidget);
      expect(find.text('Juan Dela Cruz'), findsOneWidget);
      expect(find.text('PUP Santa Maria'), findsOneWidget);
    });

    testWidgets('10. Student rejection updates LinkStudentScreen to Request Rejected', (tester) async {
      final now = DateTime(2026, 6, 1, 10, 0);
      final linksController = StreamController<ParentLinksSnapshot>.broadcast();
      addTearDown(linksController.close);

      final service = ParentLinkingService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        nowOverride: () => now,
        watchLinksOverride: (_) => linksController.stream,
        watchStudentsOverride: (_) => const Stream<LinkedStudentsSnapshot>.empty(),
      );

      final pending = _makeLink(
        pairId: 'pair_rej',
        studentUid: 'student_rej',
        status: ParentLinkStatus.pending,
        expiresAt: now.add(const Duration(minutes: 9)),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: LinkStudentScreen(
            linkingService: service,
            initialPendingLink: pending,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Waiting for Student Approval'), findsOneWidget);

      linksController.add(
        ParentLinksSnapshot(
          links: [
            _makeLink(
              pairId: 'pair_rej',
              studentUid: 'student_rej',
              status: ParentLinkStatus.rejected,
            ),
          ],
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Request Rejected'), findsOneWidget);
      expect(find.text('Scan Student QR Code'), findsOneWidget);
    });

    testWidgets('12, 13, 14. Multiple linked Students, switching Student updates tabs, and empty state when none linked', (tester) async {
      final now = DateTime(2026, 6, 1, 10, 0);

      // 14. Empty linked student state
      final emptyLinking = ParentLinkingService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        nowOverride: () => now,
        watchLinksOverride: (_) => Stream.value(const ParentLinksSnapshot(links: [])),
        watchStudentsOverride: (_) => Stream.value(const LinkedStudentsSnapshot(students: [])),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ParentHomeScreen(
            uid: 'parent_uid_1',
            profileService: _confirmedParentProfileService(),
            linkingService: emptyLinking,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('No Student Account Linked Yet'), findsOneWidget);
      expect(find.text('Alex Santos'), findsNothing);

      // 12 & 13. Multiple linked students + switching context
      final multiLinking = ParentLinkingService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        nowOverride: () => now,
        watchLinksOverride: (_) => Stream.value(
          ParentLinksSnapshot(
            links: [
              _makeLink(pairId: 'p1', studentUid: 's1', status: ParentLinkStatus.active),
              _makeLink(pairId: 'p2', studentUid: 's2', status: ParentLinkStatus.active),
            ],
          ),
        ),
        watchStudentsOverride: (_) => Stream.value(
          LinkedStudentsSnapshot(
            students: [
              _makeStudent(studentUid: 's1', fullName: 'Juan Dela Cruz'),
              _makeStudent(studentUid: 's2', fullName: 'Maria Clara'),
            ],
          ),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ParentHomeScreen(
            key: const ValueKey('multi'),
            uid: 'parent_uid_1',
            profileService: _confirmedParentProfileService(),
            linkingService: multiLinking,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Juan Dela Cruz'), findsWidgets);
      expect(find.text('Link Another Student'), findsOneWidget);

      // Switch to second Student
      await tester.tap(find.widgetWithText(ChoiceChip, 'Maria Clara'));
      await tester.pumpAndSettle();

      expect(find.text('Maria Clara'), findsWidgets);
      expect(find.text('No active emergency alerts for Maria Clara.'), findsOneWidget);

      // Updates tab reflects selected Student context
      await tester.tap(find.text('Updates'));
      await tester.pumpAndSettle();
      expect(find.text('Trip updates for Maria Clara.'), findsOneWidget);
      expect(find.text('No Updates Yet'), findsOneWidget);
    });

    testWidgets('15, 16, 17, 18. Unlink cancel, failed unlink retains student, successful unlink removes only target Student', (tester) async {
      final now = DateTime(2026, 6, 1, 10, 0);
      final linksController = StreamController<ParentLinksSnapshot>.broadcast();
      final studentsController = StreamController<LinkedStudentsSnapshot>.broadcast();
      addTearDown(linksController.close);
      addTearDown(studentsController.close);

      var links = [
        _makeLink(pairId: 'pair_s1', studentUid: 's1', status: ParentLinkStatus.active),
        _makeLink(pairId: 'pair_s2', studentUid: 's2', status: ParentLinkStatus.active),
      ];
      var students = [
        _makeStudent(studentUid: 's1', fullName: 'Juan Dela Cruz'),
        _makeStudent(studentUid: 's2', fullName: 'Maria Clara'),
      ];

      var unlinkCalls = 0;
      var shouldFail = true;

      final linkingService = ParentLinkingService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        nowOverride: () => now,
        watchLinksOverride: (_) => linksController.stream,
        watchStudentsOverride: (_) => studentsController.stream,
        refreshLinksOverride: (_) async => ParentLinksSnapshot(links: links),
        refreshStudentsOverride: (_) async => LinkedStudentsSnapshot(students: students),
        callFunctionOverride: (name, payload) async {
          expect(name, 'unlinkParent');
          expect(payload, {'pairId': 'pair_s1'});
          unlinkCalls++;
          if (shouldFail) {
            throw FirebaseFunctionsException(
              code: 'unavailable',
              message: 'Network error',
            );
          }
          links = [
            _makeLink(pairId: 'pair_s1', studentUid: 's1', status: ParentLinkStatus.unlinked),
            _makeLink(pairId: 'pair_s2', studentUid: 's2', status: ParentLinkStatus.active),
          ];
          students = [_makeStudent(studentUid: 's2', fullName: 'Maria Clara')];
          linksController.add(ParentLinksSnapshot(links: links));
          studentsController.add(LinkedStudentsSnapshot(students: students));
          return {
            'pairId': 'pair_s1',
            'status': 'unlinked',
            'activeParentCount': 0,
          };
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ParentHomeScreen(
            uid: 'parent_uid_1',
            profileService: _confirmedParentProfileService(),
            linkingService: linkingService,
          ),
        ),
      );
      await tester.pumpAndSettle();

      linksController.add(ParentLinksSnapshot(links: links));
      studentsController.add(LinkedStudentsSnapshot(students: students));
      await tester.pumpAndSettle();

      // Open Settings
      await tester.tap(find.byTooltip('Profile & Settings'));
      await tester.pumpAndSettle();

      final settingsScrollable = find
          .descendant(
            of: find.byType(ParentSettingsScreen),
            matching: find.byType(Scrollable),
          )
          .first;

      await tester.scrollUntilVisible(
        find.text('Maria Clara'),
        200,
        scrollable: settingsScrollable,
      );
      expect(find.text('Juan Dela Cruz'), findsOneWidget);
      expect(find.text('Maria Clara'), findsOneWidget);

      // 16. Cancel unlink -> no backend call
      await tester.scrollUntilVisible(
        find.text('Unlink Juan Dela Cruz'),
        -200,
        scrollable: settingsScrollable,
      );
      await tester.tap(find.text('Unlink Juan Dela Cruz'));
      await tester.pumpAndSettle();
      expect(find.text('Unlink Juan Dela Cruz?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(unlinkCalls, 0);
      expect(find.text('Juan Dela Cruz'), findsOneWidget);

      // 17. Failed unlink -> error shown, Juan retained
      await tester.tap(find.text('Unlink Juan Dela Cruz'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Unlink'));
      await tester.pumpAndSettle();
      expect(unlinkCalls, 1);
      await tester.scrollUntilVisible(
        find.textContaining('Internet access is required'),
        -200,
        scrollable: settingsScrollable,
      );
      expect(find.textContaining('Internet access is required'), findsOneWidget);
      expect(find.text('Juan Dela Cruz'), findsOneWidget);

      // 15 & 18. Successful unlink -> Juan removed, Maria Clara unaffected!
      shouldFail = false;
      await tester.scrollUntilVisible(
        find.text('Unlink Juan Dela Cruz'),
        200,
        scrollable: settingsScrollable,
      );
      await tester.tap(find.text('Unlink Juan Dela Cruz'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Unlink'));
      await tester.pumpAndSettle();

      expect(unlinkCalls, 2);
      expect(find.text('Unlink Juan Dela Cruz'), findsNothing);
      expect(find.text('Maria Clara'), findsOneWidget);
    });

    testWidgets('19. Restart recovers pending and active relationships from Firestore streams', (tester) async {
      final now = DateTime(2026, 6, 1, 10, 0);
      final restartedService = ParentLinkingService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        nowOverride: () => now,
        watchLinksOverride: (_) => Stream.value(
          ParentLinksSnapshot(
            links: [
              _makeLink(
                pairId: 'pair_pending',
                studentUid: 's_pending',
                status: ParentLinkStatus.pending,
                expiresAt: now.add(const Duration(minutes: 6)),
              ),
              _makeLink(
                pairId: 'pair_active',
                studentUid: 's_active',
                status: ParentLinkStatus.active,
                approvedAt: now,
              ),
            ],
          ),
        ),
        watchStudentsOverride: (_) => Stream.value(
          LinkedStudentsSnapshot(
            students: [_makeStudent(studentUid: 's_active', fullName: 'Pedro Penduko')],
          ),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ParentHomeScreen(
            uid: 'parent_uid_1',
            profileService: _confirmedParentProfileService(),
            linkingService: restartedService,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Pending Requests'), findsOneWidget);
      expect(find.text('Student Connection Request'), findsOneWidget);
      expect(find.text('Pedro Penduko'), findsOneWidget);
    });

    testWidgets('20. Empty online account-link snapshot displays empty state without offline warning banner', (tester) async {
      final now = DateTime(2026, 6, 1, 10, 0);
      final emptyOnlineLinking = ParentLinkingService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        nowOverride: () => now,
        watchLinksOverride: (_) => Stream.value(const ParentLinksSnapshot(links: [], isFromCache: false)),
        watchStudentsOverride: (_) => Stream.value(const LinkedStudentsSnapshot(students: [], isFromCache: false)),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ParentHomeScreen(
            uid: 'parent_uid_1',
            profileService: _confirmedParentProfileService(),
            linkingService: emptyOnlineLinking,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('No Student Account Linked Yet'), findsOneWidget);
      expect(find.textContaining('Showing cached data'), findsNothing);
    });

    testWidgets('21. Cached snapshot with active student displays cached data warning banner', (tester) async {
      final now = DateTime(2026, 6, 1, 10, 0);
      final cachedLinking = ParentLinkingService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        nowOverride: () => now,
        watchLinksOverride: (_) => Stream.value(
          ParentLinksSnapshot(
            links: [
              _makeLink(pairId: 'p1', studentUid: 's1', status: ParentLinkStatus.active),
            ],
            isFromCache: true,
          ),
        ),
        watchStudentsOverride: (_) => Stream.value(
          LinkedStudentsSnapshot(
            students: [
              _makeStudent(studentUid: 's1', fullName: 'Juan Dela Cruz'),
            ],
            isFromCache: true,
          ),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ParentHomeScreen(
            uid: 'parent_uid_1',
            profileService: _confirmedParentProfileService(),
            linkingService: cachedLinking,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Juan Dela Cruz'), findsOneWidget);
      expect(find.textContaining('Showing cached data'), findsOneWidget);
    });
  });
}
