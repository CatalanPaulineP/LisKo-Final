import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/models/student_parent_response_record.dart';
import 'package:flutter_app/screens/home_tab.dart';
import 'package:flutter_app/services/student_emergency_lock_service.dart';

void main() {
  final baseTriggered = DateTime(2026, 12, 11, 15, 0, 0);
  final baseSeen = DateTime(2026, 12, 11, 15, 2, 0);
  final baseAck = DateTime(2026, 12, 11, 15, 5, 0);

  group('StudentExpandableEmergencyBanner Widget Tests', () {
    testWidgets('1. Collapsed state renders NEW badge and status description', (tester) async {
      const caseView = EmergencyCaseView(
        caseId: 'case_1',
        status: 'new',
        triggeredAt: null,
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: StudentEmergencyBanner(caseRecord: caseView),
          ),
        ),
      );

      expect(find.text('Emergency Trip Lock Active'), findsOneWidget);
      expect(find.text('NEW'), findsOneWidget);
      expect(find.text('Emergency alert sent. Waiting for your Parent.'), findsOneWidget);
      expect(find.text('EMERGENCY PROGRESS'), findsNothing);
    });

    testWidgets('2. Collapsed state renders SEEN badge and updated summary text', (tester) async {
      final caseView = EmergencyCaseView(
        caseId: 'case_1',
        status: 'seen',
        triggeredAt: baseTriggered,
        seenAt: baseSeen,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StudentEmergencyBanner(caseRecord: caseView),
          ),
        ),
      );

      expect(find.text('SEEN'), findsOneWidget);
      expect(find.text('Your Parent has viewed your emergency.'), findsOneWidget);
    });

    testWidgets('3. Collapsed state renders ACKNOWLEDGED badge and summary', (tester) async {
      final caseView = EmergencyCaseView(
        caseId: 'case_1',
        status: 'acknowledged',
        triggeredAt: baseTriggered,
        seenAt: baseSeen,
        acknowledgedAt: baseAck,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StudentEmergencyBanner(caseRecord: caseView),
          ),
        ),
      );

      expect(find.text('ACKNOWLEDGED'), findsOneWidget);
      expect(find.text('Your Parent has acknowledged your emergency.'), findsOneWidget);
    });

    testWidgets('4. Tapping banner expands view to reveal vertical timeline and Quick Responses section', (tester) async {
      final caseView = EmergencyCaseView(
        caseId: 'case_1',
        status: 'seen',
        triggeredAt: baseTriggered,
        seenAt: baseSeen,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StudentEmergencyBanner(
              caseRecord: caseView,
              responsesStream: Stream.value(const []),
            ),
          ),
        ),
      );

      expect(find.text('EMERGENCY PROGRESS'), findsNothing);

      // Tap banner to expand
      await tester.tap(find.text('Emergency Trip Lock Active'));
      await tester.pumpAndSettle();

      expect(find.text('EMERGENCY PROGRESS'), findsOneWidget);
      expect(find.text('PARENT QUICK RESPONSES'), findsOneWidget);
      expect(find.text('New'), findsOneWidget);
      expect(find.text('Seen'), findsOneWidget);
      expect(find.text('Acknowledged'), findsOneWidget);
      expect(find.text('Resolved'), findsOneWidget);
      expect(find.text('No message received from your parent yet.'), findsOneWidget);
    });

    testWidgets('5. Expanded state renders Parent Quick Response message from stream', (tester) async {
      final caseView = EmergencyCaseView(
        caseId: 'case_1',
        status: 'seen',
        triggeredAt: baseTriggered,
        seenAt: baseSeen,
      );

      final responses = [
        StudentParentResponseRecord(
          responseId: 'resp_1',
          caseId: 'case_1',
          parentUid: 'parent_1',
          body: 'I am coming to help.',
          messageType: 'preset',
          presetKey: 'coming_to_help',
          createdAt: DateTime(2026, 12, 11, 15, 3, 0),
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StudentEmergencyBanner(
              caseRecord: caseView,
              responsesStream: Stream.value(responses),
              initialExpanded: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('I am coming to help.'), findsOneWidget);
      expect(find.textContaining('Received'), findsOneWidget);
    });

    testWidgets('6. Tapping expanded banner collapses details back without altering lock', (tester) async {
      final caseView = EmergencyCaseView(
        caseId: 'case_1',
        status: 'seen',
        triggeredAt: baseTriggered,
        seenAt: baseSeen,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StudentEmergencyBanner(
              caseRecord: caseView,
              responsesStream: Stream.value(const []),
              initialExpanded: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('EMERGENCY PROGRESS'), findsOneWidget);

      // Tap banner to collapse
      await tester.tap(find.text('Emergency Trip Lock Active'));
      await tester.pumpAndSettle();

      expect(find.text('EMERGENCY PROGRESS'), findsNothing);
      expect(find.text('Emergency Trip Lock Active'), findsOneWidget);
    });
  });

  group('StudentParentResponseRecord & EmergencyCaseView Unit Tests', () {
    test('StudentParentResponseRecord.tryFromMap parses valid map cleanly', () {
      final map = <String, dynamic>{
        'caseId': 'case_100',
        'parentUid': 'parent_200',
        'body': 'I have contacted someone nearby.',
        'messageType': 'preset',
        'presetKey': 'contacted_nearby',
        'createdAt': 1796973000000,
      };

      final record = StudentParentResponseRecord.tryFromMap(map, id: 'resp_999');
      expect(record, isNotNull);
      expect(record!.responseId, 'resp_999');
      expect(record.caseId, 'case_100');
      expect(record.parentUid, 'parent_200');
      expect(record.body, 'I have contacted someone nearby.');
      expect(record.presetKey, 'contacted_nearby');
    });

    test('StudentParentResponseRecord.tryFromMap returns null for missing required fields', () {
      expect(StudentParentResponseRecord.tryFromMap(const {}, id: 'id'), isNull);
      expect(
        StudentParentResponseRecord.tryFromMap(
          const {'caseId': 'c1', 'parentUid': 'p1'},
          id: 'id',
        ),
        isNull,
      );
    });

    test('EmergencyCaseView parses timestamps and computes primaryActiveCase in lock state', () {
      final docData = <String, dynamic>{
        'status': 'acknowledged',
        'tripLockRequired': true,
        'triggeredAt': 1796972000000,
        'seenAt': 1796972100000,
        'acknowledgedAt': 1796972200000,
      };

      final view = EmergencyCaseView.fromDoc('case_abc', docData);
      expect(view.caseId, 'case_abc');
      expect(view.status, 'acknowledged');
      expect(view.isLocking, isTrue);
      expect(view.triggeredAt, isNotNull);
      expect(view.seenAt, isNotNull);
      expect(view.acknowledgedAt, isNotNull);
      expect(view.resolvedAt, isNull);

      final lockState = evaluateStudentEmergencyLock(
        cases: [view],
        activeLockCaseIds: ['case_abc'],
        localLockCaseIds: const [],
        isAuthoritativeServerRead: true,
      );

      expect(lockState.isLocked, isTrue);
      expect(lockState.lockingCaseCount, 1);
      expect(lockState.primaryActiveCase?.caseId, 'case_abc');
      expect(lockState.primaryActiveCase?.status, 'acknowledged');
    });
  });
}
