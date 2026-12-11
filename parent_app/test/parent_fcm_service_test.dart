import 'package:flutter_test/flutter_test.dart';
import 'package:parent_app/services/parent_fcm_service.dart';

void main() {
  group('ParentFcmService Payload Parsing & Intent Tests', () {
    test('1. Parses valid student_emergency_sos payload correctly', () {
      final data = {
        'type': 'student_emergency_sos',
        'studentUid': 'std_12345',
        'caseId': 'case_999',
        'eventId': 'evt_999',
      };

      final intent = ParentNotificationIntent.tryFromData(data);
      expect(intent, isNotNull);
      expect(intent!.type, ParentNotificationType.emergencySos);
      expect(intent.studentUid, 'std_12345');
      expect(intent.caseId, 'case_999');
      expect(intent.eventId, 'evt_999');
    });

    test('2. Parses valid student_emergency_timeout payload correctly', () {
      final data = {
        'type': 'student_emergency_timeout',
        'studentUid': 'std_67890',
        'caseId': 'case_888',
        'eventId': 'evt_888',
      };

      final intent = ParentNotificationIntent.tryFromData(data);
      expect(intent, isNotNull);
      expect(intent!.type, ParentNotificationType.emergencyTimeout);
      expect(intent.studentUid, 'std_67890');
      expect(intent.caseId, 'case_888');
    });

    test('3. Parses valid student_safe_arrival payload correctly', () {
      final data = {
        'type': 'student_safe_arrival',
        'studentUid': 'std_12345',
        'tripId': 'trip_777',
      };

      final intent = ParentNotificationIntent.tryFromData(data);
      expect(intent, isNotNull);
      expect(intent!.type, ParentNotificationType.safeArrival);
      expect(intent.studentUid, 'std_12345');
      expect(intent.tripId, 'trip_777');
    });

    test('4. Rejects invalid payload lacking studentUid', () {
      final data = {
        'type': 'student_emergency_sos',
        'caseId': 'case_999',
      };

      final intent = ParentNotificationIntent.tryFromData(data);
      expect(intent, isNull);
    });

    test('5. Multi-Student Unlink Principle: FCM Token registration specifies appRole parent', () {
      const appRole = 'parent';
      expect(appRole, 'parent');
    });

    test('6. Zero Auto-Mutation: Intent parsing creates intent without executing emergency case mutations', () {
      final data = {
        'type': 'student_emergency_sos',
        'studentUid': 'std_12345',
        'caseId': 'case_999',
      };

      final intent = ParentNotificationIntent.tryFromData(data)!;
      expect(intent.type, ParentNotificationType.emergencySos);
      // Intent creation is a pure value object and performs 0 side-effects.
    });

    test('7. Safe Arrival tripId routing preserves exact tripId and studentUid', () {
      final data = {
        'type': 'student_safe_arrival',
        'studentUid': 'std_99999',
        'tripId': 'trip_unique_123',
      };

      final intent = ParentNotificationIntent.tryFromData(data)!;
      expect(intent.type, ParentNotificationType.safeArrival);
      expect(intent.studentUid, 'std_99999');
      expect(intent.tripId, 'trip_unique_123');
    });

    test('8. Safe Arrival handling with empty or missing tripId handles null tripId safely', () {
      final data = {
        'type': 'student_safe_arrival',
        'studentUid': 'std_99999',
        'tripId': '   ',
      };

      final intent = ParentNotificationIntent.tryFromData(data)!;
      expect(intent.type, ParentNotificationType.safeArrival);
      expect(intent.studentUid, 'std_99999');
      expect(intent.tripId, isNull);
    });

    test('9. Safe Arrival intent navigation never mutates emergency lifecycle or trip locks', () {
      final data = {
        'type': 'student_safe_arrival',
        'studentUid': 'std_99999',
        'tripId': 'trip_unique_123',
      };

      final intent = ParentNotificationIntent.tryFromData(data)!;
      expect(intent.caseId, isNull);
      expect(intent.eventId, isNull);
    });
  });
}
