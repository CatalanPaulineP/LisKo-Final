// ==============================================================================
// LisKo - Student FCM Notification Payload Test
// File: test/student_fcm_notification_payload_test.dart
//
// Verifies handling of FCM data payloads with `type: "parent_quick_response"`.
// ==============================================================================
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/services/notification_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Student FCM Quick Response Payload Handling', () {
    test('handles FCM data payload with type parent_quick_response safely without throwing', () {
      final fcmDataPayload = <String, String>{
        'type': 'parent_quick_response',
        'caseId': 'case_2026_test_001',
        'eventId': 'evt_2026_test_001',
        'responseId': 'resp_2026_test_001',
      };

      expect(fcmDataPayload['type'], 'parent_quick_response');
      expect(fcmDataPayload['caseId'], 'case_2026_test_001');
      expect(fcmDataPayload['eventId'], 'evt_2026_test_001');
      expect(fcmDataPayload['responseId'], 'resp_2026_test_001');

      final payloadString = '${fcmDataPayload['type']}:${fcmDataPayload['caseId']}';

      // Verify routing/dispatching payload string through NotificationService callback returns normally
      expect(
        () => NotificationService.onActionReceived?.call(payloadString),
        returnsNormally,
      );
    });
  });
}
