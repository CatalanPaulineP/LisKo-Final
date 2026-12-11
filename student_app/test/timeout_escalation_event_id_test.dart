// ==============================================================================
// LisKo - Foreground timeout-escalation event ID regression test.
// File: test/timeout_escalation_event_id_test.dart
//
// The dashboard's foreground timer-expiry escalation builds its
// [EmergencyEventRequest] inline, so a focused unit test verifies the request
// contract it must now satisfy:
// - The emergency event ID comes from FirebaseService.generateEmergencyEventId
//   (valid `evt_<epochMs>_<16hex>` format), NOT the active trip ID.
// - The active trip ID is attached separately via the `tripId` field.
// - The pre-fix forms (trip ID or raw millisecond timestamp as event ID) are
//   rejected by the request factory, which is why foreground timeout
//   escalations previously failed to record.
//
// No SMS, no Firebase Emulator, no online Firebase writes.
// ==============================================================================
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_app/services/firebase_service.dart';

/// Exact generator output format: `evt_<epochMs: 13 digits>_<16 lowercase hex>`.
final RegExp evtIdPattern = RegExp(r'^evt_\d{13}_[0-9a-f]{16}$');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final firebase = FirebaseService.forTesting(
    currentUidOverride: () => 'test_student_uid',
    installationIdOverride: () async => 'test_installation_id',
  );

  test(
    'Foreground timeout escalation can build a request with a valid evt_ id and the trip id attached separately',
    () async {
      final emergencyEventId = FirebaseService.generateEmergencyEventId();
      const activeTripId = '1700000000000';

      // Unavailable location stays null (never 0.0, 0.0).
      final request = await firebase.buildEmergencyEventRequest(
        eventId: emergencyEventId,
        deviceId: 'local_device',
        tripId: activeTripId,
        latitude: null,
        longitude: null,
        emergencyType: 'TIMEOUT_ESCALATION',
        triggeredAtMs: DateTime.now().millisecondsSinceEpoch,
      );

      expect(emergencyEventId, matches(evtIdPattern));
      expect(request.eventId, emergencyEventId);
      expect(request.eventId, isNot(activeTripId));
      expect(request.tripId, activeTripId);
      expect(request.emergencyType, 'TIMEOUT_ESCALATION');
      expect(request.latitude, isNull);
      expect(request.longitude, isNull);
      expect(
        request.toCallablePayload()['eventId'],
        emergencyEventId,
      );
      expect(
        request.toCallablePayload()['tripId'],
        activeTripId,
      );
    },
  );

  test(
    'Acquired timeout-escalation coordinates pass through when available',
    () async {
      final request = await firebase.buildEmergencyEventRequest(
        eventId: FirebaseService.generateEmergencyEventId(),
        deviceId: 'local_device',
        tripId: '1700000000000',
        latitude: 14.8697,
        longitude: 120.9991,
        emergencyType: 'TIMEOUT_ESCALATION',
        triggeredAtMs: DateTime.now().millisecondsSinceEpoch,
      );

      expect(request.latitude, 14.8697);
      expect(request.longitude, 120.9991);
    },
  );

  test(
    'The pre-fix event ID forms (active trip ID / raw millisecond timestamp) are rejected',
    () async {
      const activeTripId = '1700000000000';
      final epochMs = DateTime.now().millisecondsSinceEpoch.toString();

      Future<void> expectRejected(String badEventId) async {
        await expectLater(
          firebase.buildEmergencyEventRequest(
            eventId: badEventId,
            deviceId: 'local_device',
            tripId: activeTripId,
            latitude: null,
            longitude: null,
            emergencyType: 'TIMEOUT_ESCALATION',
            triggeredAtMs: DateTime.now().millisecondsSinceEpoch,
          ),
          throwsArgumentError,
        );
      }

      // Trip ID as event ID (the pre-fix foreground form).
      await expectRejected(activeTripId);
      // Raw millisecond timestamp as event ID (the pre-fix idle form).
      await expectRejected(epochMs);
    },
  );
}
