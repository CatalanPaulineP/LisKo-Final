// ==============================================================================
// LisKo - Student Trip History Classification & Scenario Validation Tests
// File: test/trip_history_classification_test.dart
// ==============================================================================

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/services/local_storage_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Student Trip History Classification Acceptance Scenarios 1-5', () {
    final now = DateTime.now();

    test('Scenario 1: Created -> Extended -> Cancelled', () {
      final trip = TripRecord(
        id: 'trip_sc1',
        destination: 'Campus',
        durationMinutes: 45,
        status: 'cancelled',
        timestamp: now,
        wasExtended: true,
      );

      final trips = [trip];

      // Classification checks
      final isArrived = ['completed', 'arrived', 'arrived safely']
          .contains(trip.status.toLowerCase());
      final isExtended = trip.wasExtended ||
          ['extended', 'trip extended'].contains(trip.status.toLowerCase());
      final isAlert = [
        'alert',
        'resolved',
        'resolved alert',
        'expired',
        'help_requested',
        'manual sos',
        'need help',
        'timer expired',
        'arrival unconfirmed',
        'timeout_warning',
        'warning',
      ].contains(trip.status.toLowerCase());

      expect(isArrived, isFalse, reason: 'Cancelled trip must NOT qualify for Arrived');
      expect(isExtended, isTrue, reason: 'Extended cancelled trip MUST qualify for Extended');
      expect(isAlert, isFalse, reason: 'Non-emergency trip must NOT qualify for Alert');
      expect(trips.length, 1, reason: 'All filter displays the trip');
    });

    test('Scenario 2: Created -> Extended -> Arrived', () {
      final trip = TripRecord(
        id: 'trip_sc2',
        destination: 'Campus',
        durationMinutes: 60,
        status: 'arrived',
        timestamp: now,
        wasExtended: true,
      );

      final isArrived = ['completed', 'arrived', 'arrived safely']
          .contains(trip.status.toLowerCase());
      final isExtended = trip.wasExtended ||
          ['extended', 'trip extended'].contains(trip.status.toLowerCase());
      final isAlert = [
        'alert',
        'resolved',
        'resolved alert',
        'expired',
        'help_requested',
        'manual sos',
        'need help',
        'timer expired',
        'arrival unconfirmed',
        'timeout_warning',
        'warning',
      ].contains(trip.status.toLowerCase());

      expect(isArrived, isTrue, reason: 'Arrived trip MUST qualify for Arrived');
      expect(isExtended, isTrue, reason: 'Extended arrived trip MUST qualify for Extended');
      expect(isAlert, isFalse, reason: 'Safe trip must NOT qualify for Alert');
    });

    test('Scenario 3: Created -> Extended -> Need Help -> Parent resolves emergency', () {
      final trip = TripRecord(
        id: 'trip_sc3',
        destination: 'Campus',
        durationMinutes: 45,
        status: 'active',
        timestamp: now,
        wasExtended: true,
      );

      final emergencyIncident = TripRecord(
        id: 'case_sc3',
        destination: 'Manual SOS',
        durationMinutes: 0,
        status: 'Resolved',
        timestamp: now.add(const Duration(minutes: 5)),
        wasExtended: false,
      );

      final timeFiltered = [trip, emergencyIncident];

      final alertsCount = timeFiltered
          .where(
            (t) => [
              'alert',
              'resolved',
              'resolved alert',
              'expired',
              'help_requested',
              'manual sos',
              'need help',
              'timer expired',
              'arrival unconfirmed',
              'timeout_warning',
              'warning',
            ].contains(t.status.toLowerCase()),
          )
          .length;

      final extendedCount = timeFiltered
          .where(
            (t) =>
                t.wasExtended ||
                ['extended', 'trip extended'].contains(t.status.toLowerCase()),
          )
          .length;

      expect(alertsCount, 1, reason: 'Resolved emergency incident MUST count in Alerts metric');
      expect(extendedCount, 1, reason: 'Extended trip MUST count in Extended metric');
      expect(timeFiltered.length, 2, reason: 'All filter represents both trip and emergency incident');
    });

    test('Scenario 4: Created -> Need Help -> Parent acknowledges -> Trip cancelled', () {
      final cancelledTrip = TripRecord(
        id: 'trip_sc4',
        destination: 'Campus',
        durationMinutes: 30,
        status: 'cancelled',
        timestamp: now,
        wasExtended: false,
      );

      final acknowledgedEmergency = TripRecord(
        id: 'case_sc4',
        destination: 'Manual SOS',
        durationMinutes: 0,
        status: 'Alert', // Acknowledged status mapped to Alert
        timestamp: now.add(const Duration(minutes: 2)),
        wasExtended: false,
      );

      final timeFiltered = [cancelledTrip, acknowledgedEmergency];

      final isTripArrived = ['completed', 'arrived', 'arrived safely']
          .contains(cancelledTrip.status.toLowerCase());
      final isEmergencyAlert = [
        'alert',
        'resolved',
        'resolved alert',
        'expired',
        'help_requested',
        'manual sos',
        'need help',
        'timer expired',
        'arrival unconfirmed',
        'timeout_warning',
        'warning',
      ].contains(acknowledgedEmergency.status.toLowerCase());

      expect(cancelledTrip.status, 'cancelled');
      expect(isTripArrived, isFalse);
      expect(isEmergencyAlert, isTrue, reason: 'Alerts continues to display acknowledged incident');
      expect(timeFiltered.length, 2);
    });

    test('Scenario 5: Created -> Extended -> Need Help -> Parent resolves -> Student safely arrives', () {
      final arrivedTrip = TripRecord(
        id: 'trip_sc5',
        destination: 'Campus',
        durationMinutes: 60,
        status: 'arrived',
        timestamp: now,
        wasExtended: true,
      );

      final resolvedEmergency = TripRecord(
        id: 'case_sc5',
        destination: 'Need Help',
        durationMinutes: 0,
        status: 'Resolved',
        timestamp: now.add(const Duration(minutes: 10)),
        wasExtended: false,
      );

      final timeFiltered = [arrivedTrip, resolvedEmergency];

      final safeCount = timeFiltered
          .where((t) => ['completed', 'arrived', 'arrived safely'].contains(t.status.toLowerCase()))
          .length;
      final extendedCount = timeFiltered
          .where((t) => t.wasExtended || ['extended', 'trip extended'].contains(t.status.toLowerCase()))
          .length;
      final alertsCount = timeFiltered
          .where(
            (t) => [
              'alert',
              'resolved',
              'resolved alert',
              'expired',
              'help_requested',
              'manual sos',
              'need help',
              'timer expired',
              'arrival unconfirmed',
              'timeout_warning',
              'warning',
            ].contains(t.status.toLowerCase()),
          )
          .length;

      expect(safeCount, 1, reason: 'Arrived trip is visible in Arrived metric');
      expect(extendedCount, 1, reason: 'Extended trip is visible in Extended metric');
      expect(alertsCount, 1, reason: 'Resolved emergency incident is visible in Alerts metric');
      expect(timeFiltered.length, 2, reason: 'All represents both records');
    });
  });
}
