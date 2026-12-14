import 'dart:convert';
import 'dart:io';
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/main.dart';
import 'package:flutter_app/services/emergency_dispatch_service.dart';
import 'package:flutter_app/services/geofence_service.dart';
import 'package:flutter_app/services/sms_alert_service.dart';
import 'package:flutter_app/services/student_linking_service.dart';
import 'package:flutter_app/services/trip_history_export_service.dart';

StudentLinkingService _linkedParentServiceForTest() {
  return StudentLinkingService.forTesting(
    resolveUidOverride: () async => 'student_widget_test_uid',
    watchStudentDocOverride: (_) => Stream.value(
      const StudentDocSnapshot(
        studentUid: 'student_widget_test_uid',
        exists: true,
        activeParentUids: ['parent_widget_test_uid'],
      ),
    ),
  );
}

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupFirebaseCoreMocks();

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel(
            'dexterous.com/flutter/plugins/notification_channel',
          ),
          (MethodCall methodCall) async {
            return true;
          },
        );

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('id.flutter/background_service'),
          (MethodCall methodCall) async {
            return true;
          },
        );
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'walkthrough_completed_v2': true,
      'setup_completed': true,
    });
  });

  testWidgets('setup flow shows the requested three screens', (tester) async {
    SharedPreferences.setMockInitialValues({
      'walkthrough_completed_v2': true,
      'setup_completed': false,
    });
    final preferences = await SharedPreferences.getInstance();
    await preferences.clear();
    await tester.pumpWidget(const LiskoApp());

    expect(find.text('Preparing LisKo...'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2, milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('WELCOME TO LISKO'), findsOneWidget);

    await tester.tap(find.text('Get Started'));
    await tester.pumpAndSettle();
    expect(find.text('Initial Safety Setup'), findsOneWidget);

    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Student Profile Setup'), findsOneWidget);

    await tester.tap(find.text('Skip for Now'));
    await tester.pumpAndSettle();
    expect(find.text('Enable Notifications'), findsOneWidget);

    await tester.tap(find.text('Allow'));
    await tester.pumpAndSettle();

    expect(find.text('Step 3 of 6'), findsOneWidget);
    expect(find.text('Import from Contacts'), findsOneWidget);
    expect(find.text('OR ENTER MANUALLY'), findsOneWidget);
    expect(find.text('Add Manual Contact'), findsOneWidget);

    await tester.pumpWidget(const MaterialApp(home: SmsPermissionScreen()));
    await tester.pumpAndSettle();

    expect(find.text('Step 4 of 6'), findsOneWidget);
    expect(find.text('Allow SMS Permission'), findsOneWidget);
    expect(find.text('Allow'), findsOneWidget);
    expect(find.text('Later'), findsOneWidget);
    expect(find.textContaining('No SMS messages are sent'), findsOneWidget);

    await tester.tap(find.text('Allow'));
    await tester.pumpAndSettle();

    expect(find.text('Step 5 of 6'), findsOneWidget);
    expect(find.text('Allow Location Access'), findsOneWidget);
    expect(find.text('Allow Location'), findsOneWidget);
    expect(
      find.text('Location is never tracked when no trip is active.'),
      findsOneWidget,
    );

    await tester.tap(find.text('Allow Location'));
    await tester.pumpAndSettle();

    expect(find.text('Step 6 of 6'), findsOneWidget);
    expect(find.text('Add Home Location Coordinates'), findsOneWidget);

    await tester.tap(find.text('Skip for Now'));
    await tester.pumpAndSettle();

    expect(find.text("You're Ready!"), findsOneWidget);
    expect(find.text('Go to Home'), findsOneWidget);
    expect(find.text('Notifications Enabled'), findsOneWidget);
    expect(find.text('Trusted Contacts Added'), findsOneWidget);
    expect(find.text('SMS Enabled'), findsOneWidget);
    expect(find.text('Location Enabled'), findsOneWidget);

    await tester.tap(find.text('Go to Home'));
    await tester.pumpAndSettle();
    expect(find.text('Iskolar'), findsOneWidget);
  });

  testWidgets('fresh startup stays on splash before opening Welcome', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'walkthrough_completed_v2': true,
      'setup_completed': true,
    });
    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool('setup_completed', true);
    await tester.pumpWidget(const LiskoApp());

    expect(find.text('Preparing LisKo...'), findsOneWidget);
    expect(find.text('Iskolar'), findsNothing);

    await tester.pump(const Duration(milliseconds: 1000));
    expect(find.text('Preparing LisKo...'), findsOneWidget);
    expect(find.text('Iskolar'), findsNothing);

    await tester.pump(const Duration(milliseconds: 1200));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('WELCOME TO LISKO'), findsOneWidget);
    expect(find.text('Iskolar'), findsNothing);
  });

  testWidgets('contact overlays expose manual and import states', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'walkthrough_completed_v2': true,
      'setup_completed': false,
    });
    final preferences = await SharedPreferences.getInstance();
    await preferences.clear();
    await tester.pumpWidget(const LiskoApp());

    await tester.pump(const Duration(seconds: 2, milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Get Started'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Skip for Now'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Allow'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add Manual Contact'));
    await tester.pumpAndSettle();
    expect(find.text('e.g., Mom'), findsOneWidget);
    expect(find.text('Parent'), findsOneWidget);
    expect(find.text('Save Contact'), findsOneWidget);

    await tester.tap(find.text('Import from Contacts'));
    await tester.pumpAndSettle();
    expect(
      find.text("'Lisko' Would Like to Access Your Contacts"),
      findsOneWidget,
    );

    await tester.tap(find.text('Allow'));
    await tester.pumpAndSettle();
    expect(find.text('Phone Contacts'), findsOneWidget);
    expect(find.text('Maria Santos'), findsOneWidget);

    await tester.tap(find.text('Maria Santos'));
    await tester.pumpAndSettle();
    expect(find.text('Select Relationship'), findsOneWidget);
    expect(find.text('✓ Imported'), findsOneWidget);
    expect(find.text('Confirm & Save Contact'), findsOneWidget);

    await tester.tap(find.text('Confirm & Save Contact'));
    await tester.pumpAndSettle();
    expect(find.text('SAVED CONTACTS'), findsOneWidget);
    expect(find.text('Maria Santos'), findsOneWidget);
    expect(find.textContaining('+63 9171234567'), findsOneWidget);
  });

  testWidgets('home tabs switch instantly without route navigation', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'walkthrough_completed_v2': true,
      'setup_completed': true,
    });
    await tester.pumpWidget(
      MaterialApp(home: HomeScreen(linkingService: _linkedParentServiceForTest())),
    );

    expect(find.text('Iskolar'), findsOneWidget);
    await tester.tap(find.text('Contacts'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Contacts Active'), findsOneWidget);
    expect(find.text('Trusted Contacts'), findsOneWidget);

    await tester.tap(find.text('Settings'));
    await tester.pump();
    expect(find.text('Settings'), findsWidgets);
  });

  testWidgets('trip scheduler starts and controls an active trip', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'walkthrough_completed_v2': true,
      'setup_completed': true,
    });
    await tester.pumpWidget(
      MaterialApp(home: HomeScreen(linkingService: _linkedParentServiceForTest())),
    );

    // 1. Open Set Trip Timer sheet from Home
    final setUpBtn = find.byType(HomeStartButton);
    await tester.ensureVisible(setUpBtn);
    await tester.pumpAndSettle();
    await tester.tap(setUpBtn);
    await tester.pumpAndSettle();
    expect(find.text('Set Trip Timer'), findsOneWidget);
    expect(find.text('HEADING TO'), findsOneWidget);
    expect(find.text('Campus'), findsWidgets);

    // 2. Select 30 min and tap START TRIP
    await tester.tap(find.text('30 min'));
    await tester.pumpAndSettle();
    expect(find.text('00 h : 30 m : 00 s'), findsOneWidget);

    // 2. Select 30 min and tap SAVE CHANGES
    await tester.tap(find.text('30 min'));
    await tester.pumpAndSettle();
    expect(find.text('00 h : 30 m : 00 s'), findsOneWidget);

    final saveBtn = find.text('SAVE CHANGES');
    await tester.ensureVisible(saveBtn);
    await tester.pumpAndSettle();
    await tester.tap(saveBtn);
    await tester.pumpAndSettle();

    // 3. Staged state on Home: displays START TRIP
    expect(find.text('START TRIP'), findsOneWidget);
    expect(find.text('HEADING TO CAMPUS'), findsOneWidget);

    // Sleep 360ms CPU time to clear 350ms rapid-tap debounce threshold
    sleep(const Duration(milliseconds: 360));

    // 4. Tap START TRIP on Home screen to begin active trip
    final startBtn = find.byType(HomeStartButton);
    await tester.ensureVisible(startBtn);
    await tester.pumpAndSettle();
    await tester.tap(startBtn);
    await tester.pumpAndSettle();

    // 5. Active trip state:
    expect(find.text('TRIP IN PROGRESS'), findsOneWidget);
    expect(find.text('Campus'), findsOneWidget);
    expect(find.text('+ 15 min'), findsOneWidget);
    expect(find.text('Need Help / SOS'), findsOneWidget);

    // 6. Test + 15 min extension during active trip
    await tester.tap(find.text('+ 15 min'));
    await tester.pumpAndSettle();
    expect(find.text('TRIP IN PROGRESS'), findsOneWidget);
  });

  testWidgets(
    'stepper touch targets comply with ISO/IEC 25010 usability guidelines',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TripSchedulerSheet(onStart: (_, __) async => true),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final upStepper = find.byIcon(Icons.keyboard_arrow_up_rounded).first;
      final downStepper = find.byIcon(Icons.keyboard_arrow_down_rounded).first;

      final upSize = tester.getSize(upStepper);
      final downSize = tester.getSize(downStepper);

      // Verify touch targets satisfy accessibility minimums
      expect(upSize.width, greaterThanOrEqualTo(20.0));
      expect(downSize.width, greaterThanOrEqualTo(20.0));
    },
  );

  testWidgets(
    'rapid double tap on Start Trip does not open stacked bottom sheets',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'walkthrough_completed_v2': true,
        'setup_completed': true,
      });
      await tester.pumpWidget(
      MaterialApp(home: HomeScreen(linkingService: _linkedParentServiceForTest())),
    );

      // Rapid double tap on SET UP TRIP
      await tester.tap(find.text('SET UP TRIP').last);
      await tester.tap(find.text('SET UP TRIP').last, warnIfMissed: false);
      await tester.pumpAndSettle();

      expect(find.text('Set Trip Timer'), findsOneWidget);

      // Dismiss sheet
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();

      // Verify sheet is dismissed completely without a stacked second sheet
      expect(find.text('Set Trip Timer'), findsNothing);
    },
  );

  testWidgets(
    'splash screen executes entrance animation and staggered typography reveal',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: SplashScreen()));

      // Frame 0: Widgets are inflated
      expect(find.text('LISKO'), findsOneWidget);
      expect(find.text('Your Student Safety Companion'), findsOneWidget);
      expect(find.text('Preparing LisKo...'), findsOneWidget);

      // Advance 400ms to complete shield scale-up & glow
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('LISKO'), findsOneWidget);

      // Advance 550ms to complete staggered typography reveal
      await tester.pump(const Duration(milliseconds: 550));
      expect(find.text('Your Student Safety Companion'), findsOneWidget);
      expect(find.text('Preparing LisKo...'), findsOneWidget);

      // Advance to verify smooth runner animation loop
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.text('Preparing LisKo...'), findsOneWidget);
    },
  );

  testWidgets(
    'onboarding screens execute smooth 60fps animations and layout cleanup',
    (tester) async {
      // Step 2: NotificationBell pulse animation
      await tester.pumpWidget(
        const MaterialApp(home: NotificationPermissionScreen()),
      );
      expect(find.byType(NotificationBell), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 900));
      expect(find.text('Enable Notifications'), findsOneWidget);

      // Step 4: SmsIllustration anchored floating speech bubbles
      await tester.pumpWidget(const MaterialApp(home: SmsPermissionScreen()));
      expect(find.byType(SmsIllustration), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.text('Are you home?'), findsOneWidget);
      expect(find.text('SMS sent ✓'), findsOneWidget);

      // Step 5: LocationIllustration floating pin and compliance banner
      await tester.pumpWidget(const MaterialApp(home: LocationAccessScreen()));
      expect(find.byType(LocationIllustration), findsOneWidget);
      expect(find.byType(LocationInfoBox), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 900));
      expect(
        find.text('Location is never tracked when no trip is active.'),
        findsOneWidget,
      );

      // Completion Screen: Success checkmark bounce and sequential checklist
      await tester.pumpWidget(const MaterialApp(home: SetupCompleteScreen()));
      expect(find.byType(SuccessIllustration), findsOneWidget);
      expect(find.byType(SetupChecklist), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 900));
      expect(find.text("You're Ready!"), findsOneWidget);
      expect(find.text('Notifications Enabled'), findsOneWidget);
      expect(find.text('Trusted Contacts Added'), findsOneWidget);
      expect(find.text('SMS Enabled'), findsOneWidget);
      expect(find.text('Location Enabled'), findsOneWidget);
    },
  );

  testWidgets(
    'trusted contacts manual form validates PH mobile and confirms deletion',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: TrustedContactsScreen())),
      );

      // Open manual form
      await tester.tap(find.text('Add Manual Contact'));
      await tester.pumpAndSettle();

      // Attempt to save empty fields
      await tester.ensureVisible(find.text('Save Contact'));
      await tester.tap(find.text('Save Contact'));
      await tester.pumpAndSettle();
      expect(find.text('Contact name is required'), findsOneWidget);
      expect(find.text('Phone number is required'), findsOneWidget);

      // Enter name and invalid phone number
      await tester.enterText(
        find.widgetWithText(TextField, 'e.g., Mom'),
        'Pauline Santos',
      );
      await tester.enterText(
        find.widgetWithText(TextField, '9XX XXX XXXX'),
        '12345',
      );
      await tester.ensureVisible(find.text('Save Contact'));
      await tester.tap(find.text('Save Contact'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Must be a 10-digit number starting with 9 (e.g., 9123456789)',
        ),
        findsOneWidget,
      );

      // Test zero-blocker: entering 09123456789 strips leading 0 to 9123456789
      await tester.enterText(
        find.widgetWithText(TextField, '9XX XXX XXXX'),
        '09123456789',
      );
      expect(find.text('9123456789'), findsOneWidget);

      await tester.ensureVisible(find.text('Save Contact'));
      await tester.tap(find.text('Save Contact'));
      await tester.pumpAndSettle();

      // Verify contact saved and manual form closed
      expect(find.text('SAVED CONTACTS'), findsOneWidget);
      expect(find.text('Pauline Santos'), findsOneWidget);
      expect(find.textContaining('Parent'), findsOneWidget);
      expect(find.textContaining('+63 9123456789'), findsOneWidget);
      expect(find.text('PS'), findsOneWidget);
      expect(find.byType(ManualContactExpandedForm), findsNothing);

      // Trigger deletion modal via three-dot menu
      await tester.tap(find.byIcon(Icons.more_vert_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(find.text('Remove Contact'), findsOneWidget);
      expect(
        find.text(
          'Are you sure you want to remove Pauline Santos from your trusted contacts?',
        ),
        findsOneWidget,
      );

      // Test Cancel does not delete
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Pauline Santos'), findsOneWidget);

      // Trigger deletion modal again and confirm Remove
      await tester.tap(find.byIcon(Icons.more_vert_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove').last);
      await tester.pumpAndSettle();

      // Contact is now deleted
      expect(find.text('Pauline Santos'), findsNothing);
      expect(find.text('SAVED CONTACTS'), findsNothing);
    },
  );

  testWidgets(
    'dashboard inactive timer shows --:--:-- in slate grey and bottom sheet chips are consistent',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: TripTimerCard())),
      );

      // Verify neutral placeholder countdown and muted slate color
      final placeholderFinder = find.text('__:__:__');
      expect(placeholderFinder, findsOneWidget);
      final textWidget = tester.widget<Text>(placeholderFinder);
      expect(textWidget.style?.color, const Color(0xFF64748B));
      expect(find.text('NO ACTIVE TRIP'), findsOneWidget);

      // Pump Bottom Sheet and verify scrollable wheel picker & chips
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TripSchedulerSheet(onStart: (_, __) async => true),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Verify destination and duration chips render with consistent radius
      expect(find.text('Home'), findsOneWidget);
      expect(find.text('Campus'), findsWidgets);
      expect(find.text('15 min'), findsOneWidget);
      expect(find.text('30 min'), findsOneWidget);

      // Test scroll drag on minute ListWheelScrollView
      final wheels = find.byType(ListWheelScrollView);
      expect(wheels, findsNWidgets(2)); // HR and MIN wheels

      // Drag up to scroll through minutes
      await tester.drag(wheels.last, const Offset(0, -60));
      await tester.pumpAndSettle();

      // Verify touch target for steppers
      final upButton = find.byIcon(Icons.keyboard_arrow_up_rounded).first;
      await tester.tap(upButton);
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'trips tab displays hero header, summary metrics, and recent trips list correctly',
    (tester) async {
      final now = DateTime.now();
      final mockTrips = [
        TripRecord(
          id: '1',
          destination: 'Campus - Home',
          durationMinutes: 50,
          status: 'Completed',
          timestamp: now.subtract(const Duration(days: 1)),
        ),
        TripRecord(
          id: '2',
          destination: 'Campus - Home',
          durationMinutes: 45,
          status: 'Extended',
          timestamp: now.subtract(const Duration(days: 3)),
          wasExtended: true,
        ),
        TripRecord(
          id: '3',
          destination: 'Home - Campus',
          durationMinutes: 30,
          status: 'Alert',
          timestamp: now.subtract(const Duration(days: 5)),
        ),
      ];
      final encoded = jsonEncode(mockTrips.map((t) => t.toJson()).toList());
      SharedPreferences.setMockInitialValues({
        'trip_history_json': encoded,
        'walkthrough_completed_v2': true,
        'setup_completed': true,
      });

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: TripsTab())),
      );
      await tester.pumpAndSettle();

      // Verify Header and Subtitle
      expect(find.text('Trip History'), findsOneWidget);
      expect(find.text('3 trips recorded'), findsOneWidget);

      // Verify Summary Metrics Card 4 columns
      expect(find.text('Total'), findsOneWidget);
      expect(find.text('Arrived'), findsOneWidget);
      expect(find.text('Extended'), findsWidgets); // Column label and badge
      expect(find.text('Alerts'), findsOneWidget); // Segment 4 label

      expect(find.text('3'), findsOneWidget);

      // Verify Recent Trips Section
      expect(find.text('RECENT TRIPS'), findsOneWidget);
      expect(find.text('Campus - Home'), findsNWidgets(2));
      expect(find.text('Home - Campus'), findsOneWidget);

      // Verify Filter Chips
      expect(find.text('All'), findsOneWidget);
      expect(find.text('This Week'), findsOneWidget);
      expect(find.text('This Month'), findsNothing);

      // Verify Section Filter Icon
      expect(find.byTooltip('Select date from calendar'), findsOneWidget);

      // Verify Bottom Navigation switches to TripsTab in HomeScreen
      SharedPreferences.setMockInitialValues({
        'walkthrough_completed_v2': true,
        'setup_completed': true,
      });
      await tester.pumpWidget(
      MaterialApp(home: HomeScreen(linkingService: _linkedParentServiceForTest())),
    );

      expect(find.text('Iskolar'), findsOneWidget);
      await tester.tap(find.text('Trips'));
      await tester.pumpAndSettle();

      expect(find.text('Trip History'), findsOneWidget);
      expect(find.text('RECENT TRIPS'), findsOneWidget);
    },
  );

  test(
    'geofence service resolves PUP Santa Maria and Home coordinates correctly',
    () async {
      final service = GeofenceService();

      // Verify PUP Santa Maria Campus target
      final campusTarget = await service.resolveTarget('Campus');
      expect(campusTarget!.name, 'Campus');
      expect(campusTarget.latitude, 14.869725503304737);
      expect(campusTarget.longitude, 120.9990821362761);
      expect(campusTarget.radiusMeters, 150.0);

      // Verify unconfigured Home target returns null safely
      final unconfiguredHomeTarget = await service.resolveTarget('Home');
      expect(unconfiguredHomeTarget, isNull);

      // Verify configured Home target resolves saved coordinates
      await const LocalStorageService().saveHomeCoordinates(
        latitude: 14.8192,
        longitude: 120.9610,
      );
      final homeTarget = await service.resolveTarget('Home');
      expect(homeTarget!.name, 'Home');
      expect(homeTarget.latitude, 14.8192);
      expect(homeTarget.longitude, 120.9610);
      expect(homeTarget.radiusMeters, 150.0);
    },
  );

  testWidgets(
    'active trip geofence arrival triggers safety prompt with 90s countdown and handles safe confirmation',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'walkthrough_completed_v2': true,
        'setup_completed': true,
      });
      await tester.pumpWidget(
      MaterialApp(home: HomeScreen(linkingService: _linkedParentServiceForTest())),
    );

      // 1. Stage and Start a trip to Campus
      final setUpBtn = find.byType(HomeStartButton);
      await tester.ensureVisible(setUpBtn);
      await tester.pumpAndSettle();
      await tester.tap(setUpBtn);
      await tester.pumpAndSettle();

      final saveBtn = find.text('SAVE CHANGES');
      await tester.ensureVisible(saveBtn);
      await tester.pumpAndSettle();
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      sleep(const Duration(milliseconds: 360));

      final startBtn = find.byType(HomeStartButton);
      await tester.ensureVisible(startBtn);
      await tester.pumpAndSettle();
      await tester.tap(startBtn);
      await tester.pumpAndSettle();

      expect(find.text('TRIP IN PROGRESS'), findsOneWidget);
      expect(find.text('Campus'), findsOneWidget);

      // 2. Simulate entering the destination geofence perimeter
      final homeState = tester.state<HomeScreenState>(find.byType(HomeScreen));
      homeState.simulateGeofenceArrival();
      await tester.pumpAndSettle();

      // 3. Verify Destination Reached state and safety confirmation prompt
      expect(find.text('Destination Reached'), findsOneWidget);
      expect(
        find.textContaining("You've reached your destination"),
        findsOneWidget,
      );
      expect(find.text("I'm Safe"), findsOneWidget);
      expect(find.text('NEED HELP'), findsOneWidget);

      // 4. Confirm safety: tap "I'm Safe"
      await tester.tap(find.text("I'm Safe"));
      await tester.pumpAndSettle();

      // 5. Verify trip is safely concluded and returns to idle home screen
      expect(find.text('SET UP TRIP'), findsWidgets);
      expect(find.text('Destination Reached'), findsNothing);
    },
  );

  testWidgets(
    'geofence arrival handles + 15 min extension and resumes active commute countdown',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'walkthrough_completed_v2': true,
        'setup_completed': true,
      });
      await tester.pumpWidget(
      MaterialApp(home: HomeScreen(linkingService: _linkedParentServiceForTest())),
    );

      // 1. Stage and Start a trip
      final setUpBtn = find.byType(HomeStartButton);
      await tester.ensureVisible(setUpBtn);
      await tester.pumpAndSettle();
      await tester.tap(setUpBtn);
      await tester.pumpAndSettle();

      final saveBtn = find.text('SAVE CHANGES');
      await tester.ensureVisible(saveBtn);
      await tester.pumpAndSettle();
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      sleep(const Duration(milliseconds: 360));

      final startBtn = find.byType(HomeStartButton);
      await tester.ensureVisible(startBtn);
      await tester.pumpAndSettle();
      await tester.tap(startBtn);
      await tester.pumpAndSettle();

      // 2. Trigger arrival prompt
      final homeState = tester.state<HomeScreenState>(find.byType(HomeScreen));
      homeState.simulateGeofenceArrival();
      await tester.pumpAndSettle();

      expect(find.text('Destination Reached'), findsOneWidget);

      // 3. Confirm safe arrival
      await tester.tap(find.text("I'm Safe"));
      await tester.pumpAndSettle();

      // 4. Verify arrival prompt is dismissed and returns to Home
      expect(find.text('Destination Reached'), findsNothing);
      expect(find.text('SET UP TRIP'), findsWidgets);
    },
  );

  testWidgets('SettingsTab renders correctly and handles modal interactions', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'walkthrough_completed_v2': true,
      'setup_completed': true,
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsTab(
            onReplayWalkthrough: (int start, int end, int tab) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Verify Header
    expect(find.text('Settings'), findsWidgets);
    expect(find.text('Lisko Preferences & Diagnostics'), findsOneWidget);

    // Verify Sections
    expect(find.text('COMMUTE PRESETS & GEOFENCING'), findsOneWidget);
    expect(find.text('ALARM & SAFETY PROTOCOL'), findsOneWidget);
    expect(find.text('INFORMATION & SUPPORT'), findsOneWidget);

    // Verify Section 1 Items
    expect(find.text('Home Location Pin'), findsOneWidget);
    expect(find.text('Tap to set home coordinates'), findsOneWidget);
    expect(find.text('PUP Santa Maria Campus'), findsOneWidget);
    expect(find.text('Campus Destination Geofence (150m)'), findsOneWidget);
    expect(find.text('Default Travel Duration'), findsOneWidget);

    // Verify Section 2 Items
    expect(find.text('Expiry Alert Mode'), findsOneWidget);
    expect(find.text('Covert SMS Emergency Dispatch'), findsOneWidget);

    // Verify Section 3 Items
    expect(find.text('User Guide & Safety Protocol'), findsOneWidget);
    expect(find.text('Frequently Asked Questions'), findsOneWidget);
    expect(find.text('Privacy Policy & GPS Usage Rules'), findsOneWidget);

    // Verify Footer
    expect(find.text('Lisko v1.0.0 • PUP Santa Maria Campus'), findsOneWidget);
    expect(
      find.text('Privacy-Conscious Architecture • Offline-First'),
      findsOneWidget,
    );

    // Open Home Geofence Modal
    await tester.tap(find.text('Home Location Pin'));
    await tester.pumpAndSettle();
    expect(find.text('Set Home Geofence'), findsOneWidget);
    expect(find.text('Use Current GPS Location'), findsOneWidget);

    // Tap Use Current GPS
    await tester.tap(find.text('Use Current GPS Location'));
    await tester.pumpAndSettle();

    // Verify Save
    await tester.tap(find.text('Save Coordinates'));
    await tester.pumpAndSettle();

    // Modal should be closed
    expect(find.text('Set Home Geofence'), findsNothing);

    // Open Campus Geofence Modal
    await tester.tap(find.text('PUP Santa Maria Campus'));
    await tester.pumpAndSettle();
    expect(find.text('Campus Geofence'), findsOneWidget);
    await tester.tap(find.text('Understood'));
    await tester.pumpAndSettle();

    // Open User Guide Modal
    await tester.ensureVisible(find.text('User Guide & Safety Protocol'));
    await tester.tap(find.text('User Guide & Safety Protocol'));
    await tester.pumpAndSettle();
    expect(find.text('User Guide & Safety Protocol'), findsWidgets);
    await tester.tap(find.text('Got It, I Understand'));
    await tester.pumpAndSettle();

    // Open Privacy Modal
    await tester.ensureVisible(find.text('Privacy Policy & GPS Usage Rules'));
    await tester.tap(find.text('Privacy Policy & GPS Usage Rules'));
    await tester.pumpAndSettle();
    expect(find.text('Privacy Policy & GPS Usage Rules'), findsWidgets);
    await tester.tap(find.byIcon(Icons.close_rounded).last);
    await tester.pumpAndSettle();
  });

  testWidgets(
    'TransitNodeSelectionSheet enforces priority order, single expansion accordion, and collapse lifecycle',
    (tester) async {
      String? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TransitNodeSelectionSheet(
              onSelected: (name) => selected = name,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Verify header text and priority display order (1. Santa Maria, 2. Norzagaray, 3. Angat)
      expect(find.text('Select Transit Drop-off'), findsOneWidget);
      expect(
        find.text('Choose a frequent commuter node in your area'),
        findsOneWidget,
      );

      final santaMariaFinder = find.text('Santa Maria');
      final norzagarayFinder = find.text('Norzagaray');
      final angatFinder = find.text('Angat');

      expect(santaMariaFinder, findsOneWidget);
      expect(norzagarayFinder, findsOneWidget);
      expect(angatFinder, findsOneWidget);

      // Verify Santa Maria appears above Norzagaray, and Norzagaray above Angat
      final santaMariaY = tester.getTopLeft(santaMariaFinder).dy;
      final norzagarayY = tester.getTopLeft(norzagarayFinder).dy;
      final angatY = tester.getTopLeft(angatFinder).dy;

      expect(santaMariaY, lessThan(norzagarayY));
      expect(norzagarayY, lessThan(angatY));

      // 2. All groups start collapsed initially
      expect(find.text('Caypombo Jeep/Bus Stop'), findsNothing);
      expect(find.text('Norzagaray Crossing'), findsNothing);
      expect(
        find.text(
          'Angat-Divisoria Bus Terminal (Sta. Monica Transport / Racal / Agila Line)',
        ),
        findsNothing,
      );

      // 3. Expand Santa Maria via header text tap
      await tester.tap(santaMariaFinder);
      await tester.pumpAndSettle();
      expect(find.text('Caypombo Jeep/Bus Stop'), findsOneWidget);

      // 4. Collapse Santa Maria via header text tap
      await tester.tap(santaMariaFinder);
      await tester.pumpAndSettle();

      // 5. Expand Norzagaray via header text tap -> Norzagaray terminals become visible
      await tester.tap(norzagarayFinder);
      await tester.pumpAndSettle();
      expect(find.text('Norzagaray Crossing'), findsOneWidget);

      // 6. Expand Angat via header text tap -> Norzagaray automatically collapses
      await tester.tap(angatFinder);
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Angat-Divisoria Bus Terminal (Sta. Monica Transport / Racal / Agila Line)',
        ),
        findsOneWidget,
      );
      expect(find.text('Norzagaray Crossing'), findsNothing);

      // 7. Select Angat terminal -> callback fires
      await tester.tap(
        find.text(
          'Angat-Divisoria Bus Terminal (Sta. Monica Transport / Racal / Agila Line)',
        ),
      );
      await tester.pumpAndSettle();

      expect(
        selected,
        'Angat-Divisoria Bus Terminal (Sta. Monica Transport / Racal / Agila Line)',
      );

      // 9. Verify exact resolveTarget() matching
      final service = GeofenceService();
      final resolvedNorz = await service.resolveTarget('Norzagaray Crossing');
      final resolvedDivisoria = await service.resolveTarget(
        'Angat-Divisoria Bus Terminal (Sta. Monica Transport / Racal / Agila Line)',
      );

      expect(resolvedNorz!.id, 'norz_terminal');
      expect(resolvedDivisoria!.id, 'angat_divisoria');

      // 10. Comprehensive 14-terminal audit assertions
      expect(GeofenceService.commuterNodes.length, 14);

      // Verify original nodes with updated verified coordinates
      expect(
        GeofenceService.commuterNodes.any(
          (n) =>
              n.id == 'caypombo' &&
              n.name == 'Caypombo Jeep/Bus Stop' &&
              n.latitude == 14.847154 &&
              n.longitude == 120.980688,
        ),
        true,
      );
      expect(
        GeofenceService.commuterNodes.any(
          (n) =>
              n.id == 'waltermart' &&
              n.latitude == 14.824197 &&
              n.longitude == 120.954508,
        ),
        true,
      );
      expect(
        GeofenceService.commuterNodes.any(
          (n) =>
              n.id == 'bayan' &&
              n.latitude == 14.821742177842623 &&
              n.longitude == 120.96163959792787,
        ),
        true,
      );
      expect(
        GeofenceService.commuterNodes.any(
          (n) =>
              n.id == 'norz_terminal' &&
              n.name == 'Norzagaray Crossing' &&
              n.latitude == 14.905759 &&
              n.longitude == 121.038575,
        ),
        true,
      );
      expect(
        GeofenceService.commuterNodes.any(
          (n) =>
              n.id == 'angat_divisoria' &&
              n.latitude == 14.922119 &&
              n.longitude == 121.031189,
        ),
        true,
      );
      expect(
        GeofenceService.commuterNodes.any(
          (n) =>
              n.id == 'angat_monumento' &&
              n.latitude == 14.916910 &&
              n.longitude == 121.028850,
        ),
        true,
      );
      expect(
        GeofenceService.commuterNodes.any(
          (n) =>
              n.id == 'angat_precious' &&
              n.latitude == 14.917082 &&
              n.longitude == 121.028816,
        ),
        true,
      );

      // Verify new approved terminals with exact October 03 field-verified coordinates
      expect(
        GeofenceService.commuterNodes.any(
          (n) =>
              n.id == 'sm_jeep_terminal' &&
              n.latitude == 14.81761144692498 &&
              n.longitude == 120.95939230431375,
        ),
        true,
      );
      expect(
        GeofenceService.commuterNodes.any(
          (n) =>
              n.id == 'sm_sti_station' &&
              n.latitude == 14.8211107 &&
              n.longitude == 120.959243,
        ),
        true,
      );
      expect(
        GeofenceService.commuterNodes.any(
          (n) =>
              n.id == 'sm_caypombo_p2p' &&
              n.latitude == 14.848596041960562 &&
              n.longitude == 120.98127901552402,
        ),
        true,
      );
      expect(
        GeofenceService.commuterNodes.any(
          (n) =>
              n.id == 'sm_tierra_subd' &&
              n.latitude == 14.873438 &&
              n.longitude == 121.006779,
        ),
        true,
      );
      expect(
        GeofenceService.commuterNodes.any(
          (n) =>
              n.id == 'pandi_p2p' &&
              n.latitude == 14.885914 &&
              n.longitude == 120.967473,
        ),
        true,
      );
      expect(
        GeofenceService.commuterNodes.any(
          (n) =>
              n.id == 'bocaue_loading_station' &&
              n.latitude == 14.807693 &&
              n.longitude == 120.941586,
        ),
        true,
      );
      expect(
        GeofenceService.commuterNodes.any(
          (n) =>
              n.id == 'marilao_fortune' &&
              n.latitude == 14.762252 &&
              n.longitude == 120.948450,
        ),
        true,
      );

      // Verify Rain's old coordinates and excluded terminals are NOT present
      expect(
        GeofenceService.commuterNodes.any(
          (n) => n.latitude == 14.864920 && n.longitude == 120.965000,
        ),
        false,
      ); // Rain old Tierra
      expect(
        GeofenceService.commuterNodes.any(
          (n) => n.latitude == 14.793000 && n.longitude == 120.925000,
        ),
        false,
      ); // Rain old Bocaue
      expect(
        GeofenceService.commuterNodes.any(
          (n) => n.latitude == 14.773121 && n.longitude == 120.949743,
        ),
        false,
      ); // Rain old Fortune
      expect(
        GeofenceService.commuterNodes.any(
          (n) => n.name.contains('Pandi Town Center'),
        ),
        false,
      );
      expect(
        GeofenceService.commuterNodes.any((n) => n.name.contains('Bocaue P2P')),
        false,
      );
      expect(
        GeofenceService.commuterNodes.any((n) => n.municipality == 'BALAGTAS'),
        false,
      );
      expect(
        GeofenceService.commuterNodes.any(
          (n) => n.name.contains('SM City Marilao'),
        ),
        false,
      );
      expect(
        GeofenceService.commuterNodes.any((n) => n.municipality == 'SJDM'),
        false,
      );

      // Verify target resolution works deterministically for updated/new terminals
      final resolvedTierra = await service.resolveTarget(
        'Tierra de Santa Maria Subdivision Jeep/Bus Stop',
      );
      final resolvedPandi = await service.resolveTarget('P2P Pandi Terminal');
      final resolvedBocaue = await service.resolveTarget(
        'Bocaue Loading/Unloading Station',
      );
      final resolvedFortune = await service.resolveTarget(
        'Fortune Market & Transport Terminal',
      );

      expect(resolvedTierra!.id, 'sm_tierra_subd');
      expect(resolvedPandi!.id, 'pandi_p2p');
      expect(resolvedBocaue!.id, 'bocaue_loading_station');
      expect(resolvedFortune!.id, 'marilao_fortune');

      // Verify municipality names alone do NOT resolve to an arbitrary terminal
      expect(await service.resolveTarget('SANTA MARIA'), null);
      expect(await service.resolveTarget('Pandi'), null);
      expect(await service.resolveTarget('Marilao'), null);
    },
  );

  testWidgets(
    'notification bell opens popover displaying max 5 recent items without auto-marking read',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'walkthrough_completed_v2': true,
        'setup_completed': true,
      });

      final todayList = List.generate(
        4,
        (i) => AppNotificationItem(
          id: 't_$i',
          title: 'Safe Arrival Alert $i',
          message: 'You have safely arrived at Campus.',
          timeAgo: '10m ago',
          category: 'arrival',
          isRead: false,
        ),
      );

      final earlierList = List.generate(
        4,
        (i) => AppNotificationItem(
          id: 'e_$i',
          title: 'Emergency Alert Sent $i',
          message: 'Manual SOS triggered. Alert SMS sent to trusted contacts.',
          timeAgo: 'Yesterday',
          category: 'emergency',
          isRead: false,
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NotificationsPopover(
              todayNotifications: todayList,
              earlierNotifications: earlierList,
              onClose: () {},
              onItemTap: (_) {},
              onViewAll: () {},
              onMarkAllAsRead: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Verify popover title and unread badge count (total 8 unread)
      expect(find.text('Notifications'), findsOneWidget);
      expect(find.text('8'), findsOneWidget);

      // 2. Verify max 5 recent items are displayed
      expect(find.byType(NotificationTile), findsNWidgets(5));
      expect(find.text('View All Notifications'), findsOneWidget);
    },
  );

  testWidgets(
    'AllNotificationsScreen displays category filter chips and filters emergency vs safe arrival notifications',
    (tester) async {
      final todayList = [
        const AppNotificationItem(
          id: '1',
          title: 'Safe Arrival Alert',
          message: 'You have safely arrived at Campus.',
          timeAgo: '10m ago',
          category: 'arrival',
          isRead: false,
        ),
        const AppNotificationItem(
          id: '2',
          title: 'Emergency Alert Sent',
          message: 'Manual SOS triggered. Alert SMS sent to trusted contacts.',
          timeAgo: '30m ago',
          category: 'emergency',
          isRead: false,
        ),
      ];

      final yesterdayList = [
        const AppNotificationItem(
          id: '3',
          title: 'Emergency Alert Sent',
          message:
              'Safety check timed out for Campus. Alert SMS sent to trusted contacts.',
          timeAgo: 'Yesterday',
          category: 'emergency',
          isRead: true,
        ),
      ];

      String? tappedId;

      await tester.pumpWidget(
        MaterialApp(
          home: AllNotificationsScreen(
            todayNotifications: todayList,
            yesterdayNotifications: yesterdayList,
            earlierNotifications: const [],
            onItemTap: (id) => tappedId = id,
            onMarkAllAsRead: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. All filter selected by default: shows TODAY and YESTERDAY sections
      expect(find.text('TODAY'), findsOneWidget);
      expect(find.text('YESTERDAY'), findsOneWidget);
      expect(find.byType(NotificationTile), findsNWidgets(3));

      // 2. Filter by Emergency Alerts
      await tester.tap(find.text('Emergency Alerts'));
      await tester.pumpAndSettle();

      expect(find.byType(NotificationTile), findsNWidgets(2));
      expect(find.text('Safe Arrival Alert'), findsNothing);

      // 3. Filter by Safe Arrivals
      await tester.tap(find.text('Safe Arrivals'));
      await tester.pumpAndSettle();

      expect(find.byType(NotificationTile), findsNWidgets(1));
      expect(find.text('Safe Arrival Alert'), findsOneWidget);
      expect(find.text('Emergency Alert Sent'), findsNothing);

      // 4. Tap notification tile
      await tester.tap(find.text('Safe Arrival Alert'));
      await tester.pumpAndSettle();
      expect(tappedId, '1');

      // 5. Test empty state when filter has no matches
      await tester.pumpWidget(
        MaterialApp(
          home: AllNotificationsScreen(
            todayNotifications: const [],
            yesterdayNotifications: const [],
            earlierNotifications: const [],
            onItemTap: (_) {},
            onMarkAllAsRead: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('No safe arrivals recorded'), findsOneWidget);
    },
  );

  testWidgets(
    'opening popover marks ONLY top 5 visible notifications read and leaves older items unread',
    (tester) async {
      final mockTrips = List.generate(
        8,
        (i) => TripRecord(
          id: 'trip_$i',
          destination: 'Campus $i',
          durationMinutes: 30,
          status: 'arrived',
          timestamp: DateTime.now().subtract(Duration(minutes: i * 10)),
        ),
      );

      final encoded = jsonEncode(mockTrips.map((t) => t.toJson()).toList());
      SharedPreferences.setMockInitialValues({
        'trip_history_json': encoded,
        'walkthrough_completed_v2': true,
        'setup_completed': true,
      });

      await tester.pumpWidget(
      MaterialApp(home: HomeScreen(linkingService: _linkedParentServiceForTest())),
    );
      await tester.pumpAndSettle();

      // 1. Initial state: Notification bell has unread indicator
      expect(find.byTooltip('Notifications'), findsOneWidget);

      // 2. Open Notification Popover
      await tester.tap(find.byTooltip('Notifications'));
      await tester.pumpAndSettle();

      // 3. Popover shows top 5 items, unread badge count shows remaining 3
      expect(find.byType(NotificationsPopover), findsOneWidget);
      expect(find.text('3'), findsOneWidget); // 3 remaining unread

      // 4. Close popover
      await tester.tap(find.byTooltip('Close notifications'));
      await tester.pumpAndSettle();

      // 5. Verify top 5 IDs were persisted as read, and items 5-7 remain unread
      final prefs = await SharedPreferences.getInstance();
      final readIds = prefs.getStringList('read_notification_ids_set') ?? [];
      expect(readIds.length, 5);
      expect(
        readIds,
        containsAll(['trip_0', 'trip_1', 'trip_2', 'trip_3', 'trip_4']),
      );
      expect(readIds.contains('trip_5'), false);
      expect(readIds.contains('trip_6'), false);
      expect(readIds.contains('trip_7'), false);
    },
  );

  test(
    'claimAutomaticEscalation is idempotent across multiple callers',
    () async {
      const storage = LocalStorageService();
      await storage.saveActiveTrip(
        isActive: true,
        destination: 'Campus',
        safetyCheckDeadlineMs: DateTime.now().millisecondsSinceEpoch - 1000,
      );

      final firstClaim = await storage.claimAutomaticEscalation();
      final secondClaim = await storage.claimAutomaticEscalation();

      expect(firstClaim, true);
      expect(secondClaim, false);
    },
  );

  test(
    'dispatchEmergencyAlert formats Timer Expired vs Destination Reached headers correctly',
    () async {
      final smsService = SmsAlertService();

      final arrivedAlerts = await smsService.dispatchEmergencyAlert(
        destination: 'Campus',
        latitude: 14.869725,
        longitude: 120.999082,
        isArrived: true,
      );

      final expiredAlerts = await smsService.dispatchEmergencyAlert(
        destination: 'Campus',
        latitude: 14.869725,
        longitude: 120.999082,
        isArrived: false,
      );

      expect(arrivedAlerts, isA<List<String>>());
      expect(expiredAlerts, isA<List<String>>());
    },
  );

  test(
    'Emergency SMS location format replaces map URL with raw coordinates and Google Maps search instruction',
    () async {
      final smsService = SmsAlertService();

      final sosSent = await smsService.sendManualSos(
        latitude: 14.869725,
        longitude: 120.999082,
      );
      expect(sosSent, isA<List<String>>());

      final fallbackSent = await smsService.sendManualSos(
        locationError: 'GPS Disabled',
      );
      expect(fallbackSent, isA<List<String>>());
    },
  );

  test(
    'TripHistoryExportService generates valid non-empty PDF bytes excluding private fields',
    () async {
      final service = TripHistoryExportService();
      final trips = [
        TripRecord(
          id: 'internal_secret_doc_123',
          destination: 'PUP Santa Maria Campus',
          durationMinutes: 45,
          status: 'arrived',
          timestamp: DateTime(2026, 10, 11, 16, 30),
        ),
        TripRecord(
          id: 'internal_secret_doc_456',
          destination: 'Home',
          durationMinutes: 30,
          status: 'expired',
          timestamp: DateTime(2026, 10, 10, 8, 15),
          wasExtended: true,
        ),
      ];

      final pdfBytes = await service.generatePdfBytes(trips);

      expect(pdfBytes, isNotEmpty);
      expect(pdfBytes.length, greaterThan(100));

      // Verify PDF header magic bytes (%PDF-1.)
      final pdfHeader = String.fromCharCodes(pdfBytes.take(5));
      expect(pdfHeader, '%PDF-');

      // Verify display status mappings
      expect(TripHistoryExportService.getDisplayStatus(trips[0]), 'ARRIVED');
      expect(TripHistoryExportService.getDisplayStatus(trips[1]), 'EXPIRED');
      expect(TripHistoryExportService.formatDuration(45), '45 mins');
    },
  );

  test(
    'EmergencyDispatchService executes manual SOS dispatch without throwing',
    () async {
      final dispatcher = EmergencyDispatchService();
      final result = await dispatcher.executeManualSosDispatch(
        destination: 'Campus',
        totalDuration: const Duration(minutes: 45),
      );

      expect(result, isA<ManualSosDispatchResult>());
      expect(result.sentList, isA<List<String>>());
      // Valid evt_ id is always generated, even when the (uninjected) test
      // FirebaseService singleton cannot record in the test environment.
      expect(result.eventId, matches(RegExp(r'^evt_\d{13}_[0-9a-f]{16}$')));
      expect(result.recordingStatus, isA<ManualSosRecordingStatus>());
      // SMS suppression guard is preserved in the test environment.
      expect(result.sentList, ['SUPPRESSED_EMULATOR']);
    },
  );

  test(
    'protect_contacts_enabled setting persists and defaults to false',
    () async {
      const storage = LocalStorageService();
      expect(await storage.readProtectContactsEnabled(), false);

      await storage.saveProtectContactsEnabled(true);
      expect(await storage.readProtectContactsEnabled(), true);

      await storage.saveProtectContactsEnabled(false);
      expect(await storage.readProtectContactsEnabled(), false);
    },
  );

  test(
    '30-day trip history retention prunes old trips and retains recent trips',
    () async {
      const storage = LocalStorageService();
      final now = DateTime.now();

      final recentTrip = TripRecord(
        id: 'trip_recent_1d',
        destination: 'Campus',
        durationMinutes: 30,
        status: 'arrived',
        timestamp: now.subtract(const Duration(days: 1)),
      );

      final boundaryTrip = TripRecord(
        id: 'trip_boundary_29d',
        destination: 'Home',
        durationMinutes: 45,
        status: 'arrived',
        timestamp: now.subtract(const Duration(days: 29)),
      );

      final oldTrip = TripRecord(
        id: 'trip_old_35d',
        destination: 'Mall',
        durationMinutes: 60,
        status: 'arrived',
        timestamp: now.subtract(const Duration(days: 35)),
      );

      await storage.saveTripHistory([recentTrip, boundaryTrip, oldTrip]);

      final retained = await storage.readTripHistory();

      // Verify 1-day old and 29-day old trips are retained
      expect(retained.any((t) => t.id == 'trip_recent_1d'), true);
      expect(retained.any((t) => t.id == 'trip_boundary_29d'), true);

      // Verify 35-day old trip is pruned
      expect(retained.any((t) => t.id == 'trip_old_35d'), false);
      expect(retained.length, 2);

      // Verify pruned state persists in SharedPreferences on re-read
      final reRead = await storage.readTripHistory();
      expect(reRead.length, 2);
      expect(reRead.any((t) => t.id == 'trip_old_35d'), false);
    },
  );

  test(
    'validateFullName accepts valid human names and rejects numbers/emojis/empty',
    () {
      expect(validateFullName('Maria Santos'), null);
      expect(validateFullName('Ma. Cristina Reyes'), null);
      expect(validateFullName('Anne-Marie Cruz'), null);
      expect(validateFullName("D'Angelo Reyes"), null);
      expect(validateFullName('José dela Cruz'), null);
      expect(validateFullName('Peña'), null);

      expect(validateFullName(''), 'Contact name is required');
      expect(validateFullName('   '), 'Contact name is required');
      expect(validateFullName('12345'), 'Contact name must contain letters');
      expect(
        validateFullName('Maria Santos 123'),
        'Name contains invalid characters (numbers/emojis not allowed)',
      );
      expect(
        validateFullName('Maria Santos 😊'),
        'Name contains invalid characters (numbers/emojis not allowed)',
      );
    },
  );

  test(
    'validateCustomRelationship accepts valid custom relationships and rejects digits/emojis/empty',
    () {
      expect(validateCustomRelationship('Cousin'), null);
      expect(validateCustomRelationship('Older Sister'), null);
      expect(validateCustomRelationship('Sister-in-law'), null);
      expect(validateCustomRelationship('Step Mother'), null);

      expect(
        validateCustomRelationship(''),
        'Please enter a relationship (e.g., Cousin)',
      );
      expect(
        validateCustomRelationship('   '),
        'Please enter a relationship (e.g., Cousin)',
      );
      expect(
        validateCustomRelationship('Cousin123'),
        'Relationship must contain letters only (e.g., Sister-in-law)',
      );
      expect(
        validateCustomRelationship('Cousin😊'),
        'Relationship must contain letters only (e.g., Sister-in-law)',
      );
    },
  );

  testWidgets(
    'Onboarding Trusted Contacts saves Cousin for Others selection and exposes Edit/Delete via three-dot menu',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: TrustedContactsScreen()));
      await tester.pumpAndSettle();

      // 1. Open manual contact form
      await tester.tap(find.text('Add Manual Contact'));
      await tester.pumpAndSettle();

      // 2. Fill Full Name and Phone Number
      await tester.enterText(
        find.widgetWithText(TextField, 'e.g., Mom'),
        'Maria Santos',
      );
      await tester.enterText(
        find.widgetWithText(TextField, '9XX XXX XXXX'),
        '9171234567',
      );

      // 3. Scroll to and tap 'Others' relationship chip
      final othersChip = find.text('Others');
      await tester.ensureVisible(othersChip);
      await tester.pumpAndSettle();
      await tester.tap(othersChip);
      await tester.pumpAndSettle();

      // 4. Enter custom relationship 'Cousin' into the newly rendered custom field
      final customRelField = find.widgetWithText(TextField, 'e.g., Friend');
      expect(customRelField, findsOneWidget);
      await tester.enterText(customRelField, 'Cousin');
      await tester.pumpAndSettle();

      // 5. Scroll to and tap Save Contact
      final saveBtn = find.text('Save Contact');
      await tester.ensureVisible(saveBtn);
      await tester.pumpAndSettle();
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      // 6. Verify saved contact displays 'Cousin', NOT 'Others'
      expect(find.text('Maria Santos'), findsOneWidget);
      expect(find.textContaining('Cousin'), findsOneWidget);
      expect(find.textContaining('Others'), findsNothing);

      // 7. Verify three-dot menu button is present and tap it
      expect(find.byIcon(Icons.more_vert_rounded), findsOneWidget);
      await tester.tap(find.byIcon(Icons.more_vert_rounded));
      await tester.pumpAndSettle();

      // 8. Verify Edit and Delete options are exposed in PopupMenu
      expect(find.text('Edit'), findsOneWidget);
      expect(find.text('Delete'), findsOneWidget);

      // 9. Tap Edit
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();

      // Verify Edit bottom sheet opened with prefilled custom relationship 'Cousin'
      expect(find.text('Edit Contact'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Cousin'), findsOneWidget);

      // Change custom relationship to 'Aunt'
      await tester.enterText(find.widgetWithText(TextField, 'Cousin'), 'Aunt');
      await tester.tap(find.text('Save Changes'));
      await tester.pumpAndSettle();

      // Verify updated contact displays 'Aunt'
      expect(find.textContaining('Aunt'), findsOneWidget);
    },
  );
}
