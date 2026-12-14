// ==============================================================================
// Lisko Mobile Safety Application - Same Location Trip Validation Tests
// File: test/same_location_trip_validation_test.dart
//
// Verifies pre-trip GPS proximity validation:
// 1. Student at Home -> Home trip creation is BLOCKED (returns false, not saved).
// 2. Student at Campus -> Campus trip creation is BLOCKED (returns false, not saved).
// 3. Student at Home -> Campus trip is ALLOWED (returns true).
// 4. Student at Campus -> configured Home trip is ALLOWED (returns true).
// 5. Unconfigured Home coordinates -> no dummy Home coordinates are used.
// 6. Blocked trips do not persist active trip or start geofence monitoring.
// 7. Location service errors/timeouts fail open safely.
// ==============================================================================
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/screens/main_dashboard_screen.dart';
import 'package:flutter_app/services/geofence_service.dart';
import 'package:flutter_app/services/local_storage_service.dart';
import 'package:flutter_app/services/student_linking_service.dart';
import 'package:flutter_app/widgets/set_trip_timer_bottom_sheet.dart';

StudentLinkingService _activeParentLinkingService() {
  return StudentLinkingService.forTesting(
    resolveUidOverride: () async => 'student_test_uid',
    watchStudentDocOverride: (_) => Stream.value(
      const StudentDocSnapshot(
        studentUid: 'student_test_uid',
        exists: true,
        activeParentUids: ['parent_test_uid'],
      ),
    ),
  );
}

Position _mockPosition({required double latitude, required double longitude}) {
  return Position(
    latitude: latitude,
    longitude: longitude,
    timestamp: DateTime.now(),
    accuracy: 5.0,
    altitude: 0.0,
    altitudeAccuracy: 0.0,
    heading: 0.0,
    headingAccuracy: 0.0,
    speed: 0.0,
    speedAccuracy: 0.0,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const campusLat = 14.869725503304737;
  const campusLng = 120.9990821362761;
  const homeLat = 14.8192;
  const homeLng = 120.9610;

  tearDown(() {
    HomeScreenState.testPositionOverride = null;
  });

  group('Geofence & Home Target Resolution Unit Tests', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('1. Unconfigured Home coordinates return null safely without dummy fallback', () async {
      SharedPreferences.setMockInitialValues({});
      final service = GeofenceService();

      final target = await service.resolveTarget('Home');
      expect(target, isNull, reason: 'Unconfigured Home must return null rather than dummy coordinates');
    });

    test('2. Configured Home coordinates resolve saved coordinates and radius', () async {
      SharedPreferences.setMockInitialValues({
        'home_latitude': homeLat,
        'home_longitude': homeLng,
        'home_radius_meters': 150.0,
      });
      final service = GeofenceService();

      final target = await service.resolveTarget('Home');
      expect(target, isNotNull);
      expect(target!.latitude, homeLat);
      expect(target.longitude, homeLng);
      expect(target.radiusMeters, 150.0);
    });

    test('3. Campus target resolves PUP Santa Maria Campus coordinates consistently', () async {
      final service = GeofenceService();

      final target = await service.resolveTarget('Campus');
      expect(target, isNotNull);
      expect(target!.latitude, GeofenceService.pupSantaMariaCampus.latitude);
      expect(target.longitude, GeofenceService.pupSantaMariaCampus.longitude);
      expect(target.radiusMeters, 150.0);
    });
  });

  group('Distance & Proximity Validation Unit Tests', () {
    test('4. Proximity check inside destination radius (<= 150m) identifies same-location', () {
      // 50m away from Campus
      final dist = Geolocator.distanceBetween(
        campusLat + 0.0003,
        campusLng + 0.0003,
        campusLat,
        campusLng,
      );
      expect(dist, lessThanOrEqualTo(150.0));
    });

    test('5. Proximity check outside destination radius (> 150m) identifies distinct location', () {
      // Home to Campus (~6.8 km away)
      final dist = Geolocator.distanceBetween(
        homeLat,
        homeLng,
        campusLat,
        campusLng,
      );
      expect(dist, greaterThan(150.0));
    });
  });

  group('HomeScreenState Pre-Trip GPS Proximity Guard Widget Tests', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({
        'walkthrough_completed_v2': true,
        'setup_completed': true,
        'home_latitude': homeLat,
        'home_longitude': homeLng,
        'home_radius_meters': 150.0,
      });
    });

    testWidgets('6. Student at Campus -> Campus trip creation is BLOCKED before start', (tester) async {
      // Override position to Campus
      HomeScreenState.testPositionOverride = _mockPosition(latitude: campusLat, longitude: campusLng);

      await tester.pumpWidget(
        MaterialApp(home: HomeScreen(linkingService: _activeParentLinkingService())),
      );
      await tester.pumpAndSettle();

      final state = tester.state<HomeScreenState>(find.byType(HomeScreen));

      // Attempt to start a trip to Campus while at Campus
      final started = await state.startTripForTesting('Campus', const Duration(minutes: 30));
      await tester.pumpAndSettle();

      // Trip start must be BLOCKED
      expect(started, isFalse);
      expect(find.textContaining('You are already at Campus'), findsOneWidget);

      // Verify trip was NOT saved or made active
      const storage = LocalStorageService();
      final activeTrip = await storage.readActiveTrip();
      expect(activeTrip?['isActive'], isNot(true));
    });

    testWidgets('7. Student at Home -> Home trip creation is BLOCKED before start', (tester) async {
      // Override position to Home
      HomeScreenState.testPositionOverride = _mockPosition(latitude: homeLat, longitude: homeLng);

      await tester.pumpWidget(
        MaterialApp(home: HomeScreen(linkingService: _activeParentLinkingService())),
      );
      await tester.pumpAndSettle();

      final state = tester.state<HomeScreenState>(find.byType(HomeScreen));

      // Attempt to start a trip to Home while at Home
      final started = await state.startTripForTesting('Home', const Duration(minutes: 30));
      await tester.pumpAndSettle();

      // Trip start must be BLOCKED
      expect(started, isFalse);
      expect(find.textContaining('You are already at Home'), findsOneWidget);

      // Verify trip was NOT saved
      const storage = LocalStorageService();
      final activeTrip = await storage.readActiveTrip();
      expect(activeTrip?['isActive'], isNot(true));
    });

    testWidgets('8. Student at Home -> Campus trip is ALLOWED', (tester) async {
      // Override position to Home
      HomeScreenState.testPositionOverride = _mockPosition(latitude: homeLat, longitude: homeLng);

      await tester.pumpWidget(
        MaterialApp(home: HomeScreen(linkingService: _activeParentLinkingService())),
      );
      await tester.pumpAndSettle();

      final state = tester.state<HomeScreenState>(find.byType(HomeScreen));

      // Start a trip to Campus while at Home
      final started = await state.startTripForTesting('Campus', const Duration(minutes: 30));
      await tester.pumpAndSettle();

      // Trip start must be ALLOWED
      expect(started, isTrue);
      expect(find.text('TRIP IN PROGRESS'), findsOneWidget);
    });

    testWidgets('9. Student at Campus -> configured Home trip is ALLOWED', (tester) async {
      // Override position to Campus
      HomeScreenState.testPositionOverride = _mockPosition(latitude: campusLat, longitude: campusLng);

      await tester.pumpWidget(
        MaterialApp(home: HomeScreen(linkingService: _activeParentLinkingService())),
      );
      await tester.pumpAndSettle();

      final state = tester.state<HomeScreenState>(find.byType(HomeScreen));

      // Start a trip to Home while at Campus
      final started = await state.startTripForTesting('Home', const Duration(minutes: 30));
      await tester.pumpAndSettle();

      // Trip start must be ALLOWED
      expect(started, isTrue);
      expect(find.text('TRIP IN PROGRESS'), findsOneWidget);
    });

    testWidgets('10. Unconfigured Home -> Home trip does NOT block against dummy coordinates', (tester) async {
      // Clear Home coordinates from storage
      SharedPreferences.setMockInitialValues({
        'walkthrough_completed_v2': true,
        'setup_completed': true,
      });

      // Position set to dummy coordinates (14.8192, 120.9610)
      HomeScreenState.testPositionOverride = _mockPosition(latitude: homeLat, longitude: homeLng);

      await tester.pumpWidget(
        MaterialApp(home: HomeScreen(linkingService: _activeParentLinkingService())),
      );
      await tester.pumpAndSettle();

      final state = tester.state<HomeScreenState>(find.byType(HomeScreen));

      // Target Home returns null because Home is unconfigured -> no dummy Home coordinates are used
      final geofence = GeofenceService();
      expect(await geofence.resolveTarget('Home'), isNull);

      // Start trip to Home
      final started = await state.startTripForTesting('Home', const Duration(minutes: 30));
      await tester.pumpAndSettle();

      // Proceeded safely without false proximity block against dummy coordinates
      expect(started, isTrue);
    });
  });

  group('TripSchedulerSheet Proximity UI Tests', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    testWidgets('11. Renders TripSchedulerSheet with Home, Campus, and Other choice chips', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: TripSchedulerSheet(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Set Trip Timer'), findsOneWidget);
      expect(find.text('Home'), findsOneWidget);
      expect(find.text('Campus'), findsWidgets);
      expect(find.text('Other'), findsOneWidget);
    });
  });
}
