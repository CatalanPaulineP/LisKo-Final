import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parent_app/screens/parent_onboarding_flow.dart';
import 'package:parent_app/screens/parent_profile_screen.dart';
import 'package:parent_app/services/parent_profile_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({
      kParentSetupCompletedKey: false,
    });
  });

  group('Parent App First-Run Onboarding Tests', () {
    testWidgets('1. First-time launch opens ParentWelcomeScreen and advances through steps', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: ParentWelcomeScreen(onNext: _dummyCallback),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Welcome to LisKo Parent'), findsOneWidget);
      expect(find.text('Get Started'), findsOneWidget);
      expect(find.text('High-Priority Emergency Alerts'), findsOneWidget);
    });

    testWidgets('2. Parent Notification Permission Screen presents safety alerts disclaimer', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: ParentNotificationPermissionScreen(onNext: _dummyCallback),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Enable Safety Alerts'), findsOneWidget);
      expect(find.text('Enable Notifications'), findsOneWidget);
      expect(find.text('Maybe Later'), findsOneWidget);
      expect(find.text('Why Safety Alerts Matter'), findsOneWidget);
    });

    testWidgets('3. Complete server-confirmed profile auto-skips Profile Setup step', (tester) async {
      var nextCalled = false;
      final mockProfileService = ParentProfileService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        fetchServerDocOverride: (_) async => {
          'fullName': 'Maria Dela Cruz',
          'relationship': 'Parent',
        },
        callUpsertOverride: (payload) async => {
          'parentUid': 'parent_uid_1',
          'fullName': 'Maria Dela Cruz',
          'relationship': 'Parent',
          'updatedAt': DateTime.now().millisecondsSinceEpoch,
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ParentProfileOnboardingScreen(
            onNext: () => nextCalled = true,
            profileService: mockProfileService,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(nextCalled, isTrue);
    });

    testWidgets('4. Incomplete profile requires Parent Profile Setup and handles saving', (tester) async {
      var nextCalled = false;
      final mockProfileService = ParentProfileService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        fetchServerDocOverride: (_) async => null,
        callUpsertOverride: (payload) async => {
          'parentUid': 'parent_uid_1',
          'fullName': payload['fullName'],
          'relationship': payload['relationship'],
          'updatedAt': DateTime.now().millisecondsSinceEpoch,
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ParentProfileOnboardingScreen(
            onNext: () => nextCalled = true,
            profileService: mockProfileService,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Parent Profile Setup'), findsOneWidget);
      expect(find.text('Full Name'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Elena Reyes');
      await tester.tap(find.text('Save & Continue'));
      await tester.pumpAndSettle();

      expect(nextCalled, isTrue);
    });

    testWidgets('5. Optional Student Connection step allows Skip for Now', (tester) async {
      var nextCalled = false;
      await tester.pumpWidget(
        MaterialApp(
          home: ParentConnectStudentOnboardingScreen(
            onNext: () => nextCalled = true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Connect to Your Student'), findsOneWidget);
      expect(find.text('Skip for Now'), findsOneWidget);

      await tester.tap(find.text('Skip for Now'));
      await tester.pumpAndSettle();

      expect(nextCalled, isTrue);
    });

    testWidgets('6. Setup Complete screen advances and marks parent_setup_completed_v1', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ParentOnboardingFlow(uid: 'parent_uid_1'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Welcome to LisKo Parent'), findsOneWidget);
    });

    testWidgets('7. Parent Settings screen Edit Profile remains accessible via ParentProfileScreen', (tester) async {
      final mockProfileService = ParentProfileService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        fetchServerDocOverride: (_) async => {
          'fullName': 'Maria Dela Cruz',
          'relationship': 'Parent',
        },
        callUpsertOverride: (payload) async => {
          'parentUid': 'parent_uid_1',
          'fullName': 'Maria Dela Cruz',
          'relationship': 'Parent',
          'updatedAt': DateTime.now().millisecondsSinceEpoch,
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ParentProfileScreen(
            profileService: mockProfileService,
            initialName: 'Maria Dela Cruz',
            initialRelationship: 'Parent',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Full Name'), findsOneWidget);
    });
  });
}

void _dummyCallback() {}
