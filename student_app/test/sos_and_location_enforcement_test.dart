import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/screens/emergency_alert_screen.dart';
import 'package:flutter_app/screens/main_dashboard_screen.dart';
import 'package:flutter_app/screens/widget_sos_emergency_screen.dart';
import 'package:flutter_app/services/local_storage_service.dart';
import 'package:flutter_app/services/permission_service.dart';
import 'package:flutter_app/services/student_linking_service.dart';

class MockPermissionService implements PermissionService {
  MockPermissionService({
    this.locationPermissionGranted = true,
    this.locationServiceEnabled = true,
  });

  bool locationPermissionGranted;
  bool locationServiceEnabled;

  @override
  Future<bool> checkLocationPermission() async => locationPermissionGranted;

  @override
  Future<bool> isLocationServiceEnabled() async => locationServiceEnabled;

  @override
  Future<bool> checkTripRequirements(BuildContext context) async {
    return locationPermissionGranted && locationServiceEnabled;
  }

  @override
  Future<bool> checkContactsPermission() async => true;

  @override
  Future<bool> checkNotificationPermission() async => true;

  @override
  Future<bool> checkSmsPermission() async => true;

  @override
  Future<bool> requestContactsPermission() async => true;

  @override
  Future<bool> requestLocationPermission() async => locationPermissionGranted;

  @override
  Future<bool> requestNotificationPermission() async => true;

  @override
  Future<bool> requestSmsPermission() async => true;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({
      'setup_completed': true,
      'student_full_name': 'Test Student',
      'student_campus': 'PUP Main',
    });
  });

  group('Student SOS Location & Parent Link Enforcement Tests', () {
    testWidgets('1. Widget SOS blocks dispatch and cleans up state when GPS is OFF', (tester) async {
      const storage = LocalStorageService();
      await storage.saveEmergencyActive(true);

      final permService = MockPermissionService(
        locationPermissionGranted: true,
        locationServiceEnabled: false,
      );

      final linkingService = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'student_123',
        watchStudentDocOverride: (_) => Stream.value(
          const StudentDocSnapshot(
            studentUid: 'student_123',
            exists: true,
            activeParentUids: ['parent_123'],
          ),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: WidgetSosEmergencyScreen(
            permissionService: permService,
            linkingService: linkingService,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Unable to Verify Setup'), findsOneWidget);
      final emergencyActive = await storage.readEmergencyActive();
      expect(emergencyActive, isFalse);
    });

    testWidgets('2. Widget SOS blocks dispatch and cleans up state when Location Permission is DENIED', (tester) async {
      const storage = LocalStorageService();
      await storage.saveEmergencyActive(true);

      final permService = MockPermissionService(
        locationPermissionGranted: false,
        locationServiceEnabled: true,
      );

      final linkingService = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'student_123',
        watchStudentDocOverride: (_) => Stream.value(
          const StudentDocSnapshot(
            studentUid: 'student_123',
            exists: true,
            activeParentUids: ['parent_123'],
          ),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: WidgetSosEmergencyScreen(
            permissionService: permService,
            linkingService: linkingService,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Unable to Verify Setup'), findsOneWidget);
      final emergencyActive = await storage.readEmergencyActive();
      expect(emergencyActive, isFalse);
    });

    testWidgets('3. Widget SOS proceeds with unlinked notice when No Active Parent is confirmed', (tester) async {
      final permService = MockPermissionService(
        locationPermissionGranted: true,
        locationServiceEnabled: true,
      );

      final linkingService = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'student_123',
        watchStudentDocOverride: (_) => Stream.value(
          const StudentDocSnapshot(
            studentUid: 'student_123',
            exists: true,
            activeParentUids: [],
          ),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: WidgetSosEmergencyScreen(
            permissionService: permService,
            linkingService: linkingService,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byType(EmergencyAlertScreen), findsOneWidget);
      expect(find.textContaining('No active Parent is connected'), findsOneWidget);
    });

    testWidgets('4. Widget SOS opens EmergencyAlertScreen when GPS ON, Permission Granted, and Active Parent confirmed', (tester) async {
      final permService = MockPermissionService(
        locationPermissionGranted: true,
        locationServiceEnabled: true,
      );

      final linkingService = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'student_123',
        watchStudentDocOverride: (_) => Stream.value(
          const StudentDocSnapshot(
            studentUid: 'student_123',
            exists: true,
            activeParentUids: ['parent_123'],
          ),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: WidgetSosEmergencyScreen(
            permissionService: permService,
            linkingService: linkingService,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byType(EmergencyAlertScreen), findsOneWidget);
    });

    testWidgets('5. Dashboard Manual SOS proceeds with unlinked notice when No Active Parent is confirmed', (tester) async {
      final permService = MockPermissionService(
        locationPermissionGranted: true,
        locationServiceEnabled: true,
      );

      final linkingService = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'student_123',
        watchStudentDocOverride: (_) => Stream.value(
          const StudentDocSnapshot(
            studentUid: 'student_123',
            exists: true,
            activeParentUids: [],
          ),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HomeScreen(
              permissionService: permService,
              linkingService: linkingService,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final homeState = tester.state<HomeScreenState>(find.byType(HomeScreen));
      homeState.triggerEmergencyFlowForTesting();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(EmergencyAlertScreen), findsOneWidget);
      expect(find.textContaining('No active Parent is connected'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    });

    test('6. StudentLinkingService distinguishes verificationUnavailable from noActiveParentConfirmed on network error', () async {
      final service = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'student_123',
        watchStudentDocOverride: (_) => Stream.error(Exception('Simulated network timeout')),
      );

      final state = await service.checkActiveParentLinkState();
      expect(state, ParentLinkVerificationState.verificationUnavailable);

      final verified = await service.verifyActiveParentLink();
      expect(verified, isFalse);
    });

    testWidgets('7. _startTrip blocks trip creation at boundary when no active parent confirmed', (tester) async {
      final permService = MockPermissionService(
        locationPermissionGranted: true,
        locationServiceEnabled: true,
      );

      final linkingService = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'student_123',
        watchStudentDocOverride: (_) => Stream.value(
          const StudentDocSnapshot(
            studentUid: 'student_123',
            exists: true,
            activeParentUids: [],
          ),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HomeScreen(
              permissionService: permService,
              linkingService: linkingService,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final homeState = tester.state<HomeScreenState>(find.byType(HomeScreen));
      final started = await homeState.startTripForTesting('Campus', const Duration(minutes: 30));

      expect(started, isFalse);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.textContaining('active Parent or Guardian connection'), findsOneWidget);
    });
  });
}
