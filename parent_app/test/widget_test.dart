import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parent_app/models/parent_demo_data.dart';
import 'package:parent_app/screens/emergency_details_screen.dart';
import 'package:parent_app/screens/parent_home_screen.dart';
import 'package:parent_app/theme/app_theme.dart';
import 'package:parent_app/widgets/emergency_alert_card.dart';
import 'package:parent_app/widgets/emergency_progress_tracker.dart';

void main() {
  testWidgets('navigates through Parent Home tabs cleanly with empty states', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: ParentHomeScreen(uid: 'test-parent-uid')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Parent'), findsOneWidget);
    expect(find.text('No Student Account Linked Yet'), findsOneWidget);

    await tester.tap(find.text('Updates'));
    await tester.pumpAndSettle();
    expect(find.text('No Updates Yet'), findsOneWidget);

    await tester.tap(find.text('Emergency'));
    await tester.pumpAndSettle();
    expect(find.text('No Emergency Alerts'), findsOneWidget);

    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    expect(find.text('No History Yet'), findsOneWidget);
  });

  testWidgets(
    'renders emergency progress steps horizontally on narrow screens',
    (WidgetTester tester) async {
      final emergency = EmergencyRecord(
        id: 'tracker-test',
        type: 'Need Help',
        studentName: 'Student',
        triggeredAt: DateTime(2026, 12, 5, 10),
        location: 'Unavailable',
        status: EmergencyStatus.seen,
        seenAt: DateTime(2026, 12, 5, 10, 5),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 280,
                child: EmergencyProgressTracker(emergency: emergency),
              ),
            ),
          ),
        ),
      );

      final pendingCenter = tester.getCenter(find.text('Pending'));
      final seenCenter = tester.getCenter(find.text('Seen'));
      final acknowledgedCenter = tester.getCenter(find.text('Acknowledged'));
      final resolvedCenter = tester.getCenter(find.text('Resolved'));
      expect(seenCenter.dx, greaterThan(pendingCenter.dx));
      expect(acknowledgedCenter.dx, greaterThan(seenCenter.dx));
      expect(resolvedCenter.dx, greaterThan(acknowledgedCenter.dx));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('emergency details remain usable on a narrow screen', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final emergency = DemoParentData().emergencies.first;
    await tester.pumpWidget(
      MaterialApp(
        home: EmergencyDetailsScreen(
          emergency: emergency,
          school: 'PUP Santa Maria',
          course: '',
          onEmergencyChanged: (_) {},
        ),
      ),
    );
    await tester.scrollUntilVisible(
      find.text('I have contacted someone nearby.'),
      120,
      scrollable: find.byType(Scrollable).last,
    );

    expect(find.text('Quick Response'), findsOneWidget);
    expect(find.text('I have contacted someone nearby.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Maps action explains when the selected location is unavailable',
    (WidgetTester tester) async {
      final emergency = DemoParentData().emergencies.firstWhere(
        (e) => !e.hasValidCoordinates,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: EmergencyDetailsScreen(
            emergency: emergency,
            school: 'PUP Santa Maria',
            course: '',
            onEmergencyChanged: (_) {},
          ),
        ),
      );

      final mapsButton = tester.widget<OutlinedButton>(
        find.widgetWithText(OutlinedButton, 'Open in Maps'),
      );
      expect(mapsButton.onPressed, isNotNull);
      await tester.tap(find.widgetWithText(OutlinedButton, 'Open in Maps'));
      await tester.pump();

      expect(
        find.text('Location is unavailable or Maps could not be opened.'),
        findsOneWidget,
      );
    },
  );

  testWidgets('demo map and custom quick response remain demo-only', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final demoEmergency = DemoParentData().emergencies.last;
    final changes = <EmergencyRecord>[];
    final launchedUrls = <String>[];
    var launchAttempts = 0;
    var shouldUseBrowserFallback = false;
    const launcherChannel = MethodChannel('plugins.flutter.io/url_launcher');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      launcherChannel,
      (call) async {
        final arguments = call.arguments as Map<Object?, Object?>;
        launchedUrls.add(arguments['url']! as String);
        launchAttempts++;
        if (shouldUseBrowserFallback && launchAttempts == 2) return false;
        return true;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        launcherChannel,
        null,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: EmergencyDetailsScreen(
          emergency: demoEmergency,
          school: 'Unused for demo record',
          course: '',
          onEmergencyChanged: changes.add,
        ),
      ),
    );

    final mapsButton = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Open in Maps'),
    );
    expect(demoEmergency.isDemo, isTrue);
    expect(mapsButton.onPressed, isNotNull);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Open in Maps'));
    await tester.pumpAndSettle();
    final mapsUri = Uri.parse(launchedUrls.single);
    expect(mapsUri.host, 'www.google.com');

    shouldUseBrowserFallback = true;
    await tester.tap(find.widgetWithText(OutlinedButton, 'Open in Maps'));
    await tester.pumpAndSettle();
    expect(launchAttempts, 3);

    await tester.tap(find.text('Write a Custom Message'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'I am on my way.');
    await tester.ensureVisible(find.text('Send Selected Message'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send Selected Message'));
    await tester.pumpAndSettle();

    expect(
      find.text('Demo only — no message was sent to the student.'),
      findsOneWidget,
    );
    expect(changes, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'renders red border for unresolved emergency cards and neutral border for resolved card',
    (WidgetTester tester) async {
      final pending = EmergencyRecord(
        id: 'pending-1',
        type: 'Need Help',
        studentName: 'Student',
        triggeredAt: DateTime.now(),
        location: 'Location 1',
        status: EmergencyStatus.newAlert,
      );
      final seen = EmergencyRecord(
        id: 'seen-1',
        type: 'Distress',
        studentName: 'Student',
        triggeredAt: DateTime.now(),
        location: 'Location 2',
        status: EmergencyStatus.seen,
      );
      final acknowledged = EmergencyRecord(
        id: 'ack-1',
        type: 'SOS Widget',
        studentName: 'Student',
        triggeredAt: DateTime.now(),
        location: 'Location 3',
        status: EmergencyStatus.acknowledged,
      );
      final resolved = EmergencyRecord(
        id: 'resolved-1',
        type: 'Check Timeout',
        studentName: 'Student',
        triggeredAt: DateTime.now(),
        location: 'Location 4',
        status: EmergencyStatus.resolved,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: [
                  EmergencyAlertCard(emergency: pending, onTap: () {}),
                  EmergencyAlertCard(emergency: seen, onTap: () {}),
                  EmergencyAlertCard(emergency: acknowledged, onTap: () {}),
                  EmergencyAlertCard(emergency: resolved, onTap: () {}),
                ],
              ),
            ),
          ),
        ),
      );

      final cardWidgets = tester.widgetList<Card>(find.byType(Card)).toList();
      expect(cardWidgets.length, 4);

      expect(
        (cardWidgets[0].shape as RoundedRectangleBorder).side.color,
        AppColors.primary,
      );
      expect(
        (cardWidgets[1].shape as RoundedRectangleBorder).side.color,
        AppColors.primary,
      );
      expect(
        (cardWidgets[2].shape as RoundedRectangleBorder).side.color,
        AppColors.primary,
      );
      expect(
        (cardWidgets[3].shape as RoundedRectangleBorder).side.color,
        AppColors.border,
      );
    },
  );
}
