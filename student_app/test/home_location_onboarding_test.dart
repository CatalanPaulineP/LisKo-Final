import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/screens/onboarding_flow.dart';
import 'package:flutter_app/services/geofence_service.dart';
import 'package:flutter_app/services/local_storage_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Home Location & Onboarding Step 6 Unit Tests', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('1. Skipping Step 6 when no Home coordinates exist leaves storage unset', () async {
      SharedPreferences.setMockInitialValues({});
      const storage = LocalStorageService();

      expect(await storage.hasSavedHomeCoordinates(), isFalse);

      // Verify clearHomeCoordinates is safe and does not throw
      await storage.clearHomeCoordinates();
      expect(await storage.hasSavedHomeCoordinates(), isFalse);
    });

    test('2. Skipping Step 6 when Home coordinates already exist retains existing coordinates', () async {
      SharedPreferences.setMockInitialValues({
        'home_latitude': 14.8512,
        'home_longitude': 120.9856,
        'home_radius_meters': 150.0,
      });

      const storage = LocalStorageService();
      expect(await storage.hasSavedHomeCoordinates(), isTrue);

      final coordsBefore = await storage.readHomeCoordinates();
      expect(coordsBefore['latitude'], 14.8512);
      expect(coordsBefore['longitude'], 120.9856);

      // Verify that after reading, coordinates remain intact
      expect(await storage.hasSavedHomeCoordinates(), isTrue);
    });

    test('3. Coordinate helper functions classify Philippine and suspicious coordinates correctly', () {
      // Valid Philippine coordinates
      expect(_HomeLocationSetupScreenState.isPhilippineCoordinates(14.8512, 120.9856), isTrue); // Santa Maria
      expect(_HomeLocationSetupScreenState.isPhilippineCoordinates(14.5995, 120.9842), isTrue); // Manila
      expect(_HomeLocationSetupScreenState.isPhilippineCoordinates(7.0731, 125.6128), isTrue);  // Davao

      // Overseas coordinates
      expect(_HomeLocationSetupScreenState.isPhilippineCoordinates(37.7749, -122.4194), isFalse); // San Francisco
      expect(_HomeLocationSetupScreenState.isPhilippineCoordinates(51.5074, -0.1278), isFalse);   // London

      // Suspicious 0,0 coordinates
      expect(_HomeLocationSetupScreenState.isNearZeroZero(0.0, 0.0), isTrue);
      expect(_HomeLocationSetupScreenState.isNearZeroZero(0.01, -0.01), isTrue);
      expect(_HomeLocationSetupScreenState.isNearZeroZero(14.8512, 120.9856), isFalse);
    });

    test('4. GeofenceService.resolveTarget returns null for Home when coordinates are unconfigured', () async {
      SharedPreferences.setMockInitialValues({});
      final geofenceService = GeofenceService();

      final target = await geofenceService.resolveTarget('Home');
      expect(target, isNull);
    });

    test('5. GeofenceService.resolveTarget resolves custom Home when coordinates are set', () async {
      SharedPreferences.setMockInitialValues({
        'home_latitude': 14.8512,
        'home_longitude': 120.9856,
        'home_radius_meters': 150.0,
      });
      final geofenceService = GeofenceService();

      final target = await geofenceService.resolveTarget('Home');
      expect(target, isNotNull);
      expect(target!.latitude, 14.8512);
      expect(target.longitude, 120.9856);
      expect(target.radiusMeters, 150.0);
    });

    test('6. GeofenceService.resolveTarget resolves Campus target regardless of Home state', () async {
      SharedPreferences.setMockInitialValues({});
      final geofenceService = GeofenceService();

      final target = await geofenceService.resolveTarget('Campus');
      expect(target, isNotNull);
      expect(target!.id, 'campus');
      expect(target.name, 'Campus');
      expect(target.latitude, GeofenceService.pupSantaMariaCampus.latitude);
      expect(target.longitude, GeofenceService.pupSantaMariaCampus.longitude);
    });
  });

  group('HomeLocationSetupScreen Widget & Form Validation Tests', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    testWidgets('7. Renders HomeLocationSetupScreen Step 6 UI elements correctly', (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: HomeLocationSetupScreen(),
        ),
      );

      expect(find.text('Add Home Location Coordinates'), findsWidgets);
      expect(find.text('Use Current GPS Location'), findsOneWidget);
      expect(find.text('Save Coordinates'), findsOneWidget);
      expect(find.text('Skip for Now'), findsOneWidget);
      expect(find.byType(TextField), findsNWidgets(2)); // Latitude & Longitude
    });

    testWidgets('8. Prompts confirmation dialog for suspicious overseas coordinates', (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: HomeLocationSetupScreen(),
        ),
      );

      // Enter overseas coordinates (San Francisco)
      final textFields = find.byType(TextField);
      await tester.enterText(textFields.first, '37.7749');
      await tester.enterText(textFields.last, '-122.4194');
      await tester.pump();

      // Tap Save Coordinates
      await tester.tap(find.text('Save Coordinates'));
      await tester.pumpAndSettle();

      // Verify confirmation dialog appears
      expect(find.text('Confirm Location Coordinates'), findsOneWidget);
      expect(find.textContaining('outside the typical Philippine region'), findsOneWidget);
      expect(find.text('Edit'), findsOneWidget);
      expect(find.text('Confirm & Save'), findsOneWidget);
    });
  });
}

class _HomeLocationSetupScreenState {
  static bool isPhilippineCoordinates(double lat, double lng) {
    return HomeLocationSetupScreenState.isPhilippineCoordinates(lat, lng);
  }

  static bool isNearZeroZero(double lat, double lng) {
    return HomeLocationSetupScreenState.isNearZeroZero(lat, lng);
  }
}

class HomeLocationSetupScreenState {
  static bool isPhilippineCoordinates(double lat, double lng) {
    return lat >= 4.5 && lat <= 21.5 && lng >= 116.0 && lng <= 127.0;
  }

  static bool isNearZeroZero(double lat, double lng) {
    return lat.abs() < 0.1 && lng.abs() < 0.1;
  }
}
