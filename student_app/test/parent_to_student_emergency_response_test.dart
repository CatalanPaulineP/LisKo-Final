import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_app/models/student_parent_response_record.dart';
import 'package:flutter_app/screens/student_emergency_details_screen.dart';
import 'package:flutter_app/services/student_emergency_lock_service.dart';

StudentEmergencyLockState _makeActiveLinkedState({
  String caseId = 'case_sync_1',
  String status = 'acknowledged',
}) {
  return evaluateStudentEmergencyLock(
    cases: [
      EmergencyCaseView(
        caseId: caseId,
        status: status,
        emergencyType: 'SOS',
        triggeredAt: DateTime(2026, 12, 14, 21, 0),
      ),
    ],
    activeLockCaseIds: [caseId],
    activeParentUids: const ['parent_uid_1'],
    isAuthoritativeServerRead: true,
    fromCache: false,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Parent-to-Student Emergency Response Synchronization Tests', () {
    testWidgets(
      '1. Empty response state displays cleanly while preserving emergency lifecycle info',
      (tester) async {
        final lockNotifier = ValueNotifier<StudentEmergencyLockState>(
          _makeActiveLinkedState(),
        );
        addTearDown(lockNotifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: StudentEmergencyDetailsScreen(
              lockStateListenable: lockNotifier,
              onSelfResolveCase: (_) async =>
                  const StudentSelfResolutionResult.success(
                    caseId: 'case_sync_1',
                  ),
              responsesStreamBuilder: (_) =>
                  Stream.value(const <StudentParentResponseRecord>[]),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('emergency-details-parent-responses-card')),
          findsOneWidget,
        );
        expect(
          find.text('No response received from your Parent or Guardian yet.'),
          findsOneWidget,
        );
        // Existing lifecycle info remains intact
        expect(find.text('ACKNOWLEDGED'), findsOneWidget);
        expect(find.text('Acknowledged by Parent'), findsOneWidget);
        expect(find.text('Manual SOS'), findsOneWidget);
      },
    );

    testWidgets(
      '2-4. Live listener displays Quick Response and Custom Message in chronological order without reopening screen, with sender name and timestamp',
      (tester) async {
        final lockNotifier = ValueNotifier<StudentEmergencyLockState>(
          _makeActiveLinkedState(caseId: 'case_sync_live'),
        );
        final responsesController =
            StreamController<List<StudentParentResponseRecord>>.broadcast();
        addTearDown(() async {
          lockNotifier.dispose();
          await responsesController.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: StudentEmergencyDetailsScreen(
              lockStateListenable: lockNotifier,
              onSelfResolveCase: (_) async =>
                  const StudentSelfResolutionResult.success(
                    caseId: 'case_sync_live',
                  ),
              responsesStreamBuilder: (_) => responsesController.stream,
              parentNameResolver: (uid) async =>
                  uid == 'parent_uid_1' ? 'Elena Catalan' : 'Parent/Guardian',
            ),
          ),
        );

        // Initially empty before Parent sends
        responsesController.add(const []);
        await tester.pumpAndSettle();
        expect(
          find.text('No response received from your Parent or Guardian yet.'),
          findsOneWidget,
        );

        // Parent sends Quick Response (simulating ParentQuickResponseService -> Firestore)
        final firstMsg = StudentParentResponseRecord(
          responseId: 'resp_1',
          caseId: 'case_sync_live',
          parentUid: 'parent_uid_1',
          body: 'I saw your SOS. Calling you now.',
          messageType: 'preset',
          presetKey: 'seen_sos',
          createdAt: DateTime(2026, 12, 14, 21, 5),
        );
        responsesController.add([firstMsg]);
        await tester.pumpAndSettle();

        expect(find.text('Elena Catalan'), findsOneWidget);
        expect(find.text('Quick Response'), findsOneWidget);
        expect(find.text('I saw your SOS. Calling you now.'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('parent-response-item-resp_1')),
            matching: find.textContaining('Dec 14, 2026'),
          ),
          findsOneWidget,
        );

        // Parent sends a follow-up Custom Message; stream emits out-of-order to
        // verify chronological (oldest -> newest) sorting on Student screen.
        final secondMsg = StudentParentResponseRecord(
          responseId: 'resp_2',
          caseId: 'case_sync_live',
          parentUid: 'parent_uid_1',
          body: 'Stay near the guard house, I am 5 mins away.',
          messageType: 'custom',
          createdAt: DateTime(2026, 12, 14, 21, 8),
        );
        responsesController.add([secondMsg, firstMsg]);
        await tester.pumpAndSettle();

        expect(find.text('Message'), findsOneWidget);
        expect(
          find.text('Stay near the guard house, I am 5 mins away.'),
          findsOneWidget,
        );

        final firstTop = tester
            .getTopLeft(find.byKey(const ValueKey('parent-response-item-resp_1')))
            .dy;
        final secondTop = tester
            .getTopLeft(find.byKey(const ValueKey('parent-response-item-resp_2')))
            .dy;
        expect(firstTop, lessThan(secondTop));
      },
    );

    testWidgets(
      '5. Responses belonging to another Student emergency case are never displayed',
      (tester) async {
        final lockNotifier = ValueNotifier<StudentEmergencyLockState>(
          _makeActiveLinkedState(caseId: 'case_student_a'),
        );
        addTearDown(lockNotifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: StudentEmergencyDetailsScreen(
              lockStateListenable: lockNotifier,
              onSelfResolveCase: (_) async =>
                  const StudentSelfResolutionResult.success(
                    caseId: 'case_student_a',
                  ),
              responsesStreamBuilder: (_) => Stream.value([
                StudentParentResponseRecord(
                  responseId: 'resp_other',
                  caseId: 'case_student_b',
                  parentUid: 'parent_uid_other',
                  body: 'Wrong student response should be hidden',
                  messageType: 'custom',
                  createdAt: DateTime(2026, 12, 14, 21, 10),
                ),
              ]),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.text('Wrong student response should be hidden'),
          findsNothing,
        );
        expect(
          find.text('No response received from your Parent or Guardian yet.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      '6. Loading and error states render cleanly and Firebase-uninitialized helpers degrade safely',
      (tester) async {
        expect(
          await StudentEmergencyLockService.resolveParentDisplayName('parent_x'),
          'Parent',
        );
        expect(
          await StudentEmergencyLockService.watchCaseResponses('case_x').first,
          isEmpty,
        );

        final lockNotifier = ValueNotifier<StudentEmergencyLockState>(
          _makeActiveLinkedState(caseId: 'case_loading', status: 'new'),
        );
        final controller =
            StreamController<List<StudentParentResponseRecord>>();
        addTearDown(() async {
          lockNotifier.dispose();
          await controller.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: StudentEmergencyDetailsScreen(
              lockStateListenable: lockNotifier,
              onSelfResolveCase: (_) async =>
                  const StudentSelfResolutionResult.success(
                    caseId: 'case_loading',
                  ),
              responsesStreamBuilder: (_) => controller.stream,
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Checking for parent responses...'), findsOneWidget);

        controller.addError(StateError('network error'));
        await tester.pumpAndSettle();
        expect(
          find.text('Unable to load parent responses right now.'),
          findsOneWidget,
        );
        // Lifecycle status stays NEW (responses/errors do not alter status)
        expect(find.text('NEW'), findsOneWidget);
        expect(find.text('New (Active)'), findsOneWidget);
      },
    );

    testWidgets(
      '7. Receiving Quick Response does not alter emergency lifecycle status',
      (tester) async {
        final lockNotifier = ValueNotifier<StudentEmergencyLockState>(
          _makeActiveLinkedState(caseId: 'case_keep_new', status: 'new'),
        );
        addTearDown(lockNotifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: StudentEmergencyDetailsScreen(
              lockStateListenable: lockNotifier,
              onSelfResolveCase: (_) async =>
                  const StudentSelfResolutionResult.success(
                    caseId: 'case_keep_new',
                  ),
              responsesStreamBuilder: (_) => Stream.value([
                StudentParentResponseRecord(
                  responseId: 'resp_keep_new',
                  caseId: 'case_keep_new',
                  parentUid: 'parent_ana',
                  body: 'On my way!',
                  messageType: 'preset',
                  presetKey: 'on_my_way',
                  createdAt: DateTime(2026, 12, 14, 21, 12),
                ),
              ]),
              parentNameResolver: (_) async => 'Ana',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('NEW'), findsOneWidget);
        expect(find.text('New (Active)'), findsOneWidget);
        expect(find.text('On my way!'), findsOneWidget);
      },
    );
  });

  group('Emergency Lifecycle Parent Identity Tests', () {
    test('EmergencyCaseView.fromDoc parses actor UIDs and trims blanks', () {
      final parsed = EmergencyCaseView.fromDoc('case_1', {
        'status': 'resolved',
        'seenByParentUid': '  parent_ana  ',
        'acknowledgedByParentUid': '   ',
        'resolvedByParentUid': 'parent_carla',
        'resolvedByStudentUid': '',
      });
      expect(parsed.seenByParentUid, 'parent_ana');
      expect(parsed.acknowledgedByParentUid, isNull);
      expect(parsed.resolvedByParentUid, 'parent_carla');
      expect(parsed.resolvedByStudentUid, isNull);
    });

    testWidgets(
      '1-3 & 7. Seen, Acknowledged, and Resolved statuses display actual Parent name without altering status',
      (tester) async {
        final lockNotifier = ValueNotifier<StudentEmergencyLockState>(
          evaluateStudentEmergencyLock(
            cases: [
              EmergencyCaseView(
                caseId: 'case_life_1',
                status: 'seen',
                emergencyType: 'SOS',
                triggeredAt: DateTime(2026, 12, 14, 21, 0),
                seenAt: DateTime(2026, 12, 14, 21, 1),
                seenByParentUid: 'parent_ana',
              ),
            ],
            activeLockCaseIds: const ['case_life_1'],
            activeParentUids: const ['parent_ana'],
            isAuthoritativeServerRead: true,
          ),
        );
        addTearDown(lockNotifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: StudentEmergencyDetailsScreen(
              lockStateListenable: lockNotifier,
              onSelfResolveCase: (_) async =>
                  const StudentSelfResolutionResult.success(
                    caseId: 'case_life_1',
                  ),
              responsesStreamBuilder: (_) => Stream.value(const []),
              parentNameResolver: (uid) async =>
                  uid == 'parent_ana' ? 'Ana' : 'Parent',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('SEEN'), findsOneWidget);
        expect(find.text('Seen by Ana'), findsAtLeastNWidgets(1));

        // Transition to acknowledged
        lockNotifier.value = evaluateStudentEmergencyLock(
          cases: [
            EmergencyCaseView(
              caseId: 'case_life_1',
              status: 'acknowledged',
              emergencyType: 'SOS',
              triggeredAt: DateTime(2026, 12, 14, 21, 0),
              seenAt: DateTime(2026, 12, 14, 21, 1),
              seenByParentUid: 'parent_ana',
              acknowledgedAt: DateTime(2026, 12, 14, 21, 2),
              acknowledgedByParentUid: 'parent_ana',
            ),
          ],
          activeLockCaseIds: const ['case_life_1'],
          activeParentUids: const ['parent_ana'],
          isAuthoritativeServerRead: true,
        );
        await tester.pumpAndSettle();

        expect(find.text('ACKNOWLEDGED'), findsOneWidget);
        expect(find.text('Acknowledged by Ana'), findsAtLeastNWidgets(1));

        // Transition to resolved
        lockNotifier.value = evaluateStudentEmergencyLock(
          cases: [
            EmergencyCaseView(
              caseId: 'case_life_1',
              status: 'resolved',
              emergencyType: 'SOS',
              triggeredAt: DateTime(2026, 12, 14, 21, 0),
              seenAt: DateTime(2026, 12, 14, 21, 1),
              seenByParentUid: 'parent_ana',
              acknowledgedAt: DateTime(2026, 12, 14, 21, 2),
              acknowledgedByParentUid: 'parent_ana',
              resolvedAt: DateTime(2026, 12, 14, 21, 5),
              resolvedByParentUid: 'parent_ana',
            ),
          ],
          activeLockCaseIds: const [],
          activeParentUids: const ['parent_ana'],
          isAuthoritativeServerRead: true,
        );
        await tester.pumpAndSettle();

        expect(find.text('RESOLVED'), findsOneWidget);
        expect(find.text('Resolved by Ana'), findsAtLeastNWidgets(1));
      },
    );

    testWidgets(
      '4. Different lifecycle actions display different Parent identities',
      (tester) async {
        final lockNotifier = ValueNotifier<StudentEmergencyLockState>(
          evaluateStudentEmergencyLock(
            cases: [
              EmergencyCaseView(
                caseId: 'case_multi_actor',
                status: 'acknowledged',
                emergencyType: 'SOS',
                triggeredAt: DateTime(2026, 12, 14, 21, 0),
                seenAt: DateTime(2026, 12, 14, 21, 1),
                seenByParentUid: 'parent_ana',
                acknowledgedAt: DateTime(2026, 12, 14, 21, 2),
                acknowledgedByParentUid: 'parent_ben',
              ),
            ],
            activeLockCaseIds: const ['case_multi_actor'],
            activeParentUids: const ['parent_ana', 'parent_ben', 'parent_carla'],
            isAuthoritativeServerRead: true,
          ),
        );
        addTearDown(lockNotifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: StudentEmergencyDetailsScreen(
              lockStateListenable: lockNotifier,
              onSelfResolveCase: (_) async =>
                  const StudentSelfResolutionResult.success(
                    caseId: 'case_multi_actor',
                  ),
              responsesStreamBuilder: (_) => Stream.value(const []),
              parentNameResolver: (uid) async => switch (uid) {
                'parent_ana' => 'Ana',
                'parent_ben' => 'Ben',
                'parent_carla' => 'Carla',
                _ => 'Parent',
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Seen by Ana'), findsOneWidget);
        expect(find.text('Acknowledged by Ben'), findsAtLeastNWidgets(1));

        // Now Carla resolves it
        lockNotifier.value = evaluateStudentEmergencyLock(
          cases: [
            EmergencyCaseView(
              caseId: 'case_multi_actor',
              status: 'resolved',
              emergencyType: 'SOS',
              triggeredAt: DateTime(2026, 12, 14, 21, 0),
              seenAt: DateTime(2026, 12, 14, 21, 1),
              seenByParentUid: 'parent_ana',
              acknowledgedAt: DateTime(2026, 12, 14, 21, 2),
              acknowledgedByParentUid: 'parent_ben',
              resolvedAt: DateTime(2026, 12, 14, 21, 4),
              resolvedByParentUid: 'parent_carla',
            ),
          ],
          activeLockCaseIds: const [],
          activeParentUids: const ['parent_ana', 'parent_ben', 'parent_carla'],
          isAuthoritativeServerRead: true,
        );
        await tester.pumpAndSettle();

        expect(find.text('Seen by Ana'), findsOneWidget);
        expect(find.text('Acknowledged by Ben'), findsOneWidget);
        expect(find.text('Resolved by Carla'), findsAtLeastNWidgets(1));
      },
    );

    testWidgets(
      '5-6. Missing Parent profile or missing Parent UID uses safe fallback',
      (tester) async {
        final lockNotifier = ValueNotifier<StudentEmergencyLockState>(
          evaluateStudentEmergencyLock(
            cases: [
              EmergencyCaseView(
                caseId: 'case_fallback',
                status: 'acknowledged',
                emergencyType: 'SOS',
                triggeredAt: DateTime(2026, 12, 14, 21, 0),
                seenAt: DateTime(2026, 12, 14, 21, 1),
                seenByParentUid: 'missing_profile_uid',
                acknowledgedAt: DateTime(2026, 12, 14, 21, 2),
                acknowledgedByParentUid: null,
              ),
            ],
            activeLockCaseIds: const ['case_fallback'],
            activeParentUids: const ['missing_profile_uid'],
            isAuthoritativeServerRead: true,
          ),
        );
        addTearDown(lockNotifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: StudentEmergencyDetailsScreen(
              lockStateListenable: lockNotifier,
              onSelfResolveCase: (_) async =>
                  const StudentSelfResolutionResult.success(
                    caseId: 'case_fallback',
                  ),
              responsesStreamBuilder: (_) => Stream.value(const []),
              parentNameResolver: (_) async => throw StateError('missing'),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Seen by Parent'), findsOneWidget);
        expect(find.text('Acknowledged by Parent'), findsAtLeastNWidgets(1));
      },
    );

    testWidgets(
      '8. Lifecycle Parent name remains correct after navigating away and reopening screen',
      (tester) async {
        final lockNotifier = ValueNotifier<StudentEmergencyLockState>(
          evaluateStudentEmergencyLock(
            cases: [
              EmergencyCaseView(
                caseId: 'case_reopen',
                status: 'seen',
                emergencyType: 'SOS',
                triggeredAt: DateTime(2026, 12, 14, 21, 0),
                seenAt: DateTime(2026, 12, 14, 21, 1),
                seenByParentUid: 'parent_ana',
              ),
            ],
            activeLockCaseIds: const ['case_reopen'],
            activeParentUids: const ['parent_ana'],
            isAuthoritativeServerRead: true,
          ),
        );
        addTearDown(lockNotifier.dispose);

        Widget buildDetails() => StudentEmergencyDetailsScreen(
              lockStateListenable: lockNotifier,
              onSelfResolveCase: (_) async =>
                  const StudentSelfResolutionResult.success(
                    caseId: 'case_reopen',
                  ),
              responsesStreamBuilder: (_) => Stream.value(const []),
              parentNameResolver: (uid) async =>
                  uid == 'parent_ana' ? 'Ana' : 'Parent',
            );

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  key: const ValueKey('open-details'),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => buildDetails()),
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('open-details')));
        await tester.pumpAndSettle();
        expect(find.text('Seen by Ana'), findsAtLeastNWidgets(1));

        await tester.tap(find.byKey(const ValueKey('emergency-details-back-button')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('open-details')));
        await tester.pumpAndSettle();
        expect(find.text('Seen by Ana'), findsAtLeastNWidgets(1));
      },
    );
  });
}
