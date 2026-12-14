// ==============================================================================
// LisKo - Student Emergency History Screen & Settings Navigation Tests
// File: test/student_emergency_history_test.dart
// ==============================================================================

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_app/screens/emergency_history_screen.dart';
import 'package:flutter_app/screens/settings_tab.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Student EmergencyHistoryScreen Unit & Widget Tests', () {
    testWidgets('1. Displays loading indicator when stream is waiting', (tester) async {
      final controller = StreamController<List<Map<String, dynamic>>>();

      await tester.pumpWidget(
        MaterialApp(
          home: EmergencyHistoryScreen(
            emergencyCasesStreamOverride: controller.stream,
          ),
        ),
      );

      expect(find.text('Loading emergency records...'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      await controller.close();
    });

    testWidgets('2. Displays empty state when no emergency cases exist', (tester) async {
      final controller = StreamController<List<Map<String, dynamic>>>();

      await tester.pumpWidget(
        MaterialApp(
          home: EmergencyHistoryScreen(
            emergencyCasesStreamOverride: controller.stream,
          ),
        ),
      );

      controller.add(<Map<String, dynamic>>[]);
      await tester.pumpAndSettle();

      expect(find.text('No Emergency History'), findsOneWidget);
      expect(
        find.text('Past SOS alerts and emergency cases will be recorded here.'),
        findsOneWidget,
      );

      await controller.close();
    });

    testWidgets('3. Displays error state on stream error', (tester) async {
      final controller = StreamController<List<Map<String, dynamic>>>();

      await tester.pumpWidget(
        MaterialApp(
          home: EmergencyHistoryScreen(
            emergencyCasesStreamOverride: controller.stream,
          ),
        ),
      );

      controller.addError(Exception('Simulated network error'));
      await tester.pumpAndSettle();

      expect(find.text('Unable to load emergency history.'), findsOneWidget);
      expect(find.textContaining('Simulated network error'), findsOneWidget);

      await controller.close();
    });

    testWidgets('4. Displays emergency cases with correct badges and newest-first order', (tester) async {
      final controller = StreamController<List<Map<String, dynamic>>>();

      final now = DateTime.now();
      final mockData = <Map<String, dynamic>>[
        {
          'caseId': 'case_newest_1',
          'emergencyType': 'SOS',
          'status': 'resolved',
          'createdAt': now,
          'resolvedAt': now,
          'resolvedByParentUid': 'parent_uid_999',
          'repeatCount': 3,
          'latitude': 14.8697,
          'longitude': 120.9991,
        },
        {
          'caseId': 'case_ack_2',
          'emergencyType': 'TIMEOUT_ESCALATION',
          'status': 'acknowledged',
          'createdAt': now.subtract(const Duration(hours: 2)),
          'acknowledgedAt': now.subtract(const Duration(hours: 1)),
          'repeatCount': 1,
        },
        {
          'caseId': 'case_seen_3',
          'emergencyType': 'SOS',
          'status': 'seen',
          'createdAt': now.subtract(const Duration(hours: 5)),
          'seenAt': now.subtract(const Duration(hours: 4)),
        },
        {
          'caseId': 'case_new_4',
          'emergencyType': 'SOS',
          'status': 'new',
          'createdAt': now.subtract(const Duration(days: 1)),
        },
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: EmergencyHistoryScreen(
            emergencyCasesStreamOverride: controller.stream,
          ),
        ),
      );

      controller.add(mockData);
      await tester.pumpAndSettle();

      // Check lifecycle status badges
      expect(find.text('Resolved'), findsOneWidget);
      expect(find.text('Acknowledged'), findsOneWidget);
      expect(find.text('Seen'), findsOneWidget);
      expect(find.text('New'), findsOneWidget);

      // Check emergency types
      expect(find.text('Manual SOS'), findsNWidgets(3));
      expect(find.text('Safety Check Timeout'), findsOneWidget);

      // Check repeat count text
      expect(find.text('Triggered 3 times'), findsOneWidget);

      await controller.close();
    });

    testWidgets('5. Detail modal hides raw caseId and displays friendly Parent / Guardian label in READ-ONLY mode', (tester) async {
      final controller = StreamController<List<Map<String, dynamic>>>();

      final now = DateTime.now();
      final mockData = <Map<String, dynamic>>[
        {
          'caseId': 'case_resolved_777_secret',
          'emergencyType': 'SOS',
          'status': 'resolved',
          'createdAt': now,
          'lastRepeatedAt': now,
          'resolvedAt': now,
          'resolvedByParentUid': 'parent_uid_999_raw_auth_id',
          'repeatCount': 2,
          'latitude': 14.869726,
          'longitude': 120.999082,
        },
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: EmergencyHistoryScreen(
            emergencyCasesStreamOverride: controller.stream,
          ),
        ),
      );

      controller.add(mockData);
      await tester.pumpAndSettle();

      // Tap on the history card to open detail modal
      await tester.tap(find.text('Manual SOS'));
      await tester.pumpAndSettle();

      // Verify detail modal contents
      expect(find.text('Incident Details'), findsOneWidget);
      expect(find.text('Close Audit Log'), findsOneWidget);

      // Privacy checks: raw caseId and raw parent UID must NOT be displayed
      expect(find.textContaining('case_resolved_777_secret'), findsNothing);
      expect(find.textContaining('parent_uid_999_raw_auth_id'), findsNothing);

      // Friendly label MUST be displayed
      expect(find.text('Parent / Guardian'), findsOneWidget);
      expect(find.textContaining('Lat: 14.869726°'), findsOneWidget);
      expect(find.textContaining('Lng: 120.999082°'), findsOneWidget);

      // Dismiss modal by tapping Close icon
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();

      expect(find.text('Incident Details'), findsNothing);

      await controller.close();
    });

    testWidgets('6. Missing or null timestamp falls back gracefully to "Date unavailable"', (tester) async {
      final controller = StreamController<List<Map<String, dynamic>>>();

      final mockData = <Map<String, dynamic>>[
        {
          'caseId': 'case_null_time',
          'emergencyType': 'SOS',
          'status': 'new',
          'createdAt': null,
          'triggeredAt': null,
        },
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: EmergencyHistoryScreen(
            emergencyCasesStreamOverride: controller.stream,
          ),
        ),
      );

      controller.add(mockData);
      await tester.pumpAndSettle();

      expect(find.text('Date unavailable'), findsOneWidget);

      await controller.close();
    });

    testWidgets('7. Unknown lifecycle status renders neutral "Unknown" badge without defaulting to "New"', (tester) async {
      final controller = StreamController<List<Map<String, dynamic>>>();

      final now = DateTime.now();
      final mockData = <Map<String, dynamic>>[
        {
          'caseId': 'case_unknown_status',
          'emergencyType': 'SOS',
          'status': 'archived_custom_status',
          'createdAt': now,
        },
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: EmergencyHistoryScreen(
            emergencyCasesStreamOverride: controller.stream,
          ),
        ),
      );

      controller.add(mockData);
      await tester.pumpAndSettle();

      expect(find.text('Unknown'), findsOneWidget);
      expect(find.text('New'), findsNothing);

      await controller.close();
    });

    testWidgets('9. Invalid or unparseable string timestamp displays "Date unavailable" without crashing', (tester) async {
      final controller = StreamController<List<Map<String, dynamic>>>();

      final mockData = <Map<String, dynamic>>[
        {
          'caseId': 'case_invalid_date_str',
          'emergencyType': 'SOS',
          'status': 'new',
          'createdAt': 'not-a-valid-date',
          'triggeredAt': 'unparseable-string-timestamp',
        },
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: EmergencyHistoryScreen(
            emergencyCasesStreamOverride: controller.stream,
          ),
        ),
      );

      controller.add(mockData);
      await tester.pumpAndSettle();

      expect(find.text('Date unavailable'), findsOneWidget);

      await controller.close();
    });
  });

  group('SettingsTab Emergency History Menu Entry Tests', () {
    testWidgets('8. SettingsTab renders Emergency History tile under Security & Guardians', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: SettingsTab(
            onReplayWalkthrough: (_, __, ___) {},
          ),
        ),
      );

      await tester.pumpAndSettle();

      expect(find.text('SECURITY & GUARDIANS'), findsOneWidget);
      expect(find.text('Emergency History'), findsOneWidget);
      expect(find.text('View past SOS alerts and resolution log'), findsOneWidget);
    });
  });
}
