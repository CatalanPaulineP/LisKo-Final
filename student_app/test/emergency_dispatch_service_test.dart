// ==============================================================================
// LisKo - EmergencyDispatchService Manual SOS correction tests.
// File: test/emergency_dispatch_service_test.dart
//
// Verifies the Step 1 contract without sending SMS, touching the Firebase
// Emulator, or writing to online Firebase:
// - Valid `evt_<epochMs>_<16hex>` emergency event ID is used.
// - Exactly ONE Firestore recording attempt occurs per dispatch invocation.
// - Acquired coordinates pass through to SMS and the recording payload.
// - Unavailable coordinates remain null (never 0.0, 0.0).
// - Firestore recording failure does not prevent SMS dispatch.
// - Request preparation failure does not prevent SMS dispatch.
// ==============================================================================
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/services/emergency_dispatch_service.dart';
import 'package:flutter_app/services/firebase_service.dart';
import 'package:flutter_app/services/local_storage_service.dart';
import 'package:flutter_app/services/location_service.dart';

/// Exact generator output format: `evt_<epochMs: 13 digits>_<16 lowercase hex>`
/// (FirebaseService.generateEmergencyEventId builds 8 bytes -> 16 hex chars).
final RegExp evtIdPattern = RegExp(r'^evt_\d{13}_[0-9a-f]{16}$');

Position _position(double lat, double lng, {double accuracy = 8.0}) {
  final now = DateTime.now();
  return Position(
    latitude: lat,
    longitude: lng,
    timestamp: now,
    accuracy: accuracy,
    altitude: 0,
    altitudeAccuracy: 0,
    heading: 0,
    headingAccuracy: 0,
    speed: 0,
    speedAccuracy: 0,
  );
}

LocationService _grantedLocationService(Position position) {
  return LocationService.forTesting(
    checkPermission: () async => LocationPermission.whileInUse,
    isLocationServiceEnabled: () async => true,
    getPositionStream: (settings) => const Stream.empty(),
    getCurrentPosition: (timeLimit) async => position,
    getLastKnownPosition: () async => null,
  );
}

LocationService _deniedLocationService() {
  return LocationService.forTesting(
    checkPermission: () async => LocationPermission.denied,
    isLocationServiceEnabled: () async => true,
    getPositionStream: (settings) => const Stream.empty(),
    getCurrentPosition: (timeLimit) async =>
        throw Exception('no fix in test'),
    getLastKnownPosition: () async => null,
  );
}

/// Builds an injectable FirebaseService whose `recordEmergencyEvent` callable
/// is fully captured. [receiptData] customizes the server receipt; returning
/// null simulates a malformed/failing callable response.
({FirebaseService service, List<Map<String, dynamic>> payloads}) _firebase({
  required Map<String, dynamic>? Function(
      String callableName, Map<String, dynamic> payload)? responder,
  Future<String> Function()? installationIdOverride,
  Future<void> Function(String tripId, Map<String, dynamic> payload)?
      tripWriteOverride,
}) {
  final payloads = <Map<String, dynamic>>[];
  final service = FirebaseService.forTesting(
    currentUidOverride: () => 'test_student_uid',
    signInAnonymouslyOverride: () async => 'test_student_uid',
    installationIdOverride: installationIdOverride ??
        () async => 'test_installation_id',
    emergencyCallableOverride: (callableName, payload) async {
      payloads.add(Map<String, dynamic>.from(payload));
      final respond = responder;
      if (respond == null) return null;
      return respond(callableName, payload);
    },
    tripWriteOverride: tripWriteOverride ?? ((tripId, payload) async {}),
  );
  return (service: service, payloads: payloads);
}

Map<String, dynamic> _validReceipt(Map<String, dynamic> payload) => <String, dynamic>{
      'eventId': payload['eventId'],
      'studentUid': 'test_student_uid',
      'tripLockRequired': false,
      'snapshotPolicyVersion': 1,
      'recordedAt': DateTime.now().millisecondsSinceEpoch,
      'recordingOutcome': 'recorded',
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    // Guard against background-method-channel noise in the test VM.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('dexterous.com/flutter/plugins/notification_channel'),
      (call) async => true,
    );
  });

  test(
    'Manual SOS uses a valid evt_ id and records exactly once with the acquired coordinates',
    () async {
      final position = _position(14.8697, 120.9991, accuracy: 10.0);
      final location = _grantedLocationService(position);
      final fb = _firebase(
        responder: (name, payload) => _validReceipt(payload),
      );

      final result = await EmergencyDispatchService(
        firebaseService: fb.service,
        locationService: location,
      ).executeManualSosDispatch();

      // Valid event id produced by the real generator.
      expect(result.eventId, matches(evtIdPattern));

      // Exactly ONE recording attempt, carrying the generated id.
      expect(fb.payloads.length, 1);
      expect(fb.payloads.first['eventId'], result.eventId);
      expect(fb.payloads.first['emergencyType'], 'SOS');

      // Acquired coordinates pass through (SMS used the same source).
      expect(result.latitude, 14.8697);
      expect(result.longitude, 120.9991);
      expect(fb.payloads.first['latitude'], 14.8697);
      expect(fb.payloads.first['longitude'], 120.9991);

      // Recording succeeded with a receipt echoing the event id.
      expect(result.recordingStatus, ManualSosRecordingStatus.recorded);
      expect(result.isRecorded, isTrue);
      expect(result.receipt?.eventId, result.eventId);

      // SMS dispatch was suppressed (emulator/test guard), never blocked.
      expect(result.sentList, ['SUPPRESSED_EMULATOR']);
      expect(result.permissionDenied, isFalse);

      // Idle SOS: local history row keyed by the emergency event id.
      final history = await const LocalStorageService().readTripHistory();
      expect(
        history.any((t) => t.id == result.eventId && t.status == 'Manual SOS'),
        isTrue,
      );
    },
  );

  test(
    'Unavailable location stays null for Firestore and SMS; never 0.0, 0.0',
    () async {
      final location = _deniedLocationService();
      final fb = _firebase(
        responder: (name, payload) => _validReceipt(payload),
      );

      final result = await EmergencyDispatchService(
        firebaseService: fb.service,
        locationService: location,
      ).executeManualSosDispatch();

      expect(result.locationError, 'Permission Denied');
      expect(result.permissionDenied, isTrue);
      expect(result.latitude, isNull);
      expect(result.longitude, isNull);

      expect(fb.payloads.length, 1);
      // The recording payload must omit coordinates entirely.
      expect(fb.payloads.first.containsKey('latitude'), isFalse,
          reason: 'idle SOS must not record 0.0, 0.0');
      expect(fb.payloads.first.containsKey('longitude'), isFalse);
      expect(fb.payloads.first['eventId'], matches(evtIdPattern));

      expect(result.recordingStatus, ManualSosRecordingStatus.recorded);
      expect(result.sentList, ['SUPPRESSED_EMULATOR']);
    },
  );

  test(
    'Firestore recording failure does not prevent SMS dispatch',
    () async {
      final position = _position(14.5, 120.9);
      final location = _grantedLocationService(position);
      // Malformed callable response: receipt validation fails.
      final fb = _firebase(responder: null);

      final result = await EmergencyDispatchService(
        firebaseService: fb.service,
        locationService: location,
      ).executeManualSosDispatch();

      expect(fb.payloads.length, 1);
      expect(result.recordingStatus, ManualSosRecordingStatus.recordingFailed);
      expect(result.isRecorded, isFalse);
      expect(result.recordingError, isNotNull);
      expect(result.receipt, isNull);

      // SMS dispatch still completed (suppressed by the test/emulator guard).
      expect(result.sentList, ['SUPPRESSED_EMULATOR']);
      // Local history is still written so the student sees the event.
      final history = await const LocalStorageService().readTripHistory();
      expect(history.any((t) => t.id == result.eventId), isTrue);
    },
  );

  test(
    'Request preparation failure does not prevent SMS dispatch and records nothing',
    () async {
      final position = _position(14.5, 120.9);
      final location = _grantedLocationService(position);
      // Installation-id resolution throws -> request construction fails
      // before SMS dispatch and no recording is ever attempted.
      final fb = _firebase(
        responder: (name, payload) => _validReceipt(payload),
        installationIdOverride: () async => throw StateError('storage gone'),
      );

      final result = await EmergencyDispatchService(
        firebaseService: fb.service,
        locationService: location,
      ).executeManualSosDispatch();

      expect(fb.payloads, isEmpty,
          reason: 'preparation failure must not reach the recording callable');
      expect(
          result.recordingStatus, ManualSosRecordingStatus.preparationFailed);
      expect(result.isRecorded, isFalse);
      expect(result.recordingError, isA<StateError>());

      // SMS dispatch still completed.
      expect(result.sentList, ['SUPPRESSED_EMULATOR']);

      // Local history is still written with the generated evt_ id.
      final history = await const LocalStorageService().readTripHistory();
      expect(history.any((t) => t.id == result.eventId), isTrue);
    },
  );

  test(
    'Active-trip Manual SOS keys local history to the trip id and forwards trip context',
    () async {
      final position = _position(14.7, 121.0);
      final location = _grantedLocationService(position);
      final writtenTrips = <String>[];
      final fb = _firebase(
        responder: (name, payload) => _validReceipt(payload),
        tripWriteOverride: (tripId, payload) async {
          writtenTrips.add(tripId);
        },
      );

      final result = await EmergencyDispatchService(
        firebaseService: fb.service,
        locationService: location,
      ).executeManualSosDispatch(
        tripId: '1700000000000',
        destination: 'Campus',
        totalDuration: const Duration(minutes: 45),
        startedAt: DateTime.now().subtract(const Duration(minutes: 10)),
        expectedArrivalAt: DateTime.now().add(const Duration(minutes: 35)),
      );

      // Recording still uses the generated evt_ id (not the trip id).
      expect(result.eventId, matches(evtIdPattern));
      expect(fb.payloads.first['eventId'], result.eventId);
      expect(fb.payloads.first['tripId'], '1700000000000');
      expect(result.recordingStatus, ManualSosRecordingStatus.recorded);

      // Local history and trip sync key off the active trip id.
      final history = await const LocalStorageService().readTripHistory();
      expect(
        history.any((t) => t.id == '1700000000000' && t.status == 'Need Help'),
        isTrue,
      );
      expect(writtenTrips, contains('1700000000000'));
    },
  );

  test(
    'Emulator dispatch suppresses real SMS and FCM (returns SUPPRESSED_EMULATOR)',
    () async {
      final position = _position(14.6, 120.98);
      final location = _grantedLocationService(position);
      final fb = _firebase(
        responder: (name, payload) => _validReceipt(payload),
      );

      final result = await EmergencyDispatchService(
        firebaseService: fb.service,
        locationService: location,
      ).executeManualSosDispatch();

      expect(result.sentList, equals(['SUPPRESSED_EMULATOR']));
      expect(result.permissionDenied, isFalse);
      expect(result.isRecorded, isTrue);
    },
  );
}

