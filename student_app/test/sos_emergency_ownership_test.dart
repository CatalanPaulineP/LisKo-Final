import 'dart:io';

import 'package:flutter_app/services/firebase_service.dart';
import 'package:flutter_app/services/offline_sync_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late OfflineSyncService syncService;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    OfflineSyncService.resetInFlightLocksForTesting();
    tempDir = await Directory.systemTemp.createTemp('sos_ownership_test_');
    syncService = OfflineSyncService();
    await syncService.initialize(customBaseDir: tempDir);
  });

  tearDown(() async {
    OfflineSyncService.resetInFlightLocksForTesting();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  test('Enqueue emergency event captures explicit studentUid', () async {
    final req = EmergencyEventRequest(
      eventId: 'evt_test_1001',
      installationId: 'inst_test_1001',
      deviceId: 'device_test',
      tripId: 'trip_1001',
      latitude: 14.5995,
      longitude: 120.9842,
      emergencyType: 'SOS',
      triggeredAtMs: DateTime.now().millisecondsSinceEpoch,
    );

    await syncService.enqueueEmergencyEvent(req, studentUid: 'test_anonymous_uid');

    final items = await syncService.getPendingEmergencyItems();
    expect(items.length, equals(1));
    expect(items.first.emergencyEventId, equals('evt_test_1001'));
    expect(items.first.studentUid, equals('test_anonymous_uid'));
  });

  test('Replay matching studentUid == currentUid succeeds and drains queue', () async {
    final req = EmergencyEventRequest(
      eventId: 'evt_test_1002',
      installationId: 'inst_test_1002',
      deviceId: 'device_test',
      tripId: 'trip_1002',
      latitude: 14.5995,
      longitude: 120.9842,
      emergencyType: 'SOS',
      triggeredAtMs: DateTime.now().millisecondsSinceEpoch,
    );

    final mockFb = FirebaseService.forTesting(
      currentUidOverride: () => 'test_anonymous_uid',
      signInAnonymouslyOverride: () async => 'test_anonymous_uid',
      emergencyCallableOverride: (name, payload) async {
        return <String, dynamic>{
          'eventId': 'evt_test_1002',
          'caseId': 'case_test_1002',
          'studentUid': 'test_anonymous_uid',
          'status': 'new',
        };
      },
    );

    final currentUid = await mockFb.ensureAnonymousAuth();
    expect(currentUid, equals('test_anonymous_uid'));

    await syncService.enqueueEmergencyEvent(req, studentUid: currentUid!);

    await syncService.drainEmergencyQueue(firebaseService: mockFb);

    final remaining = await syncService.getPendingEmergencyItems();
    expect(remaining, isEmpty);
  });

  test('Replay mismatched studentUid != currentUid quarantines item', () async {
    final req = EmergencyEventRequest(
      eventId: 'evt_test_1003',
      installationId: 'inst_test_1003',
      deviceId: 'device_test',
      tripId: 'trip_1003',
      latitude: 14.5995,
      longitude: 120.9842,
      emergencyType: 'SOS',
      triggeredAtMs: DateTime.now().millisecondsSinceEpoch,
    );

    await syncService.enqueueEmergencyEvent(req, studentUid: 'student_uid_A_different');

    bool recordedCalled = false;
    final mockFb = FirebaseService.forTesting(
      currentUidOverride: () => 'test_anonymous_uid',
      signInAnonymouslyOverride: () async => 'test_anonymous_uid',
      emergencyCallableOverride: (name, payload) async {
        recordedCalled = true;
        return <String, dynamic>{};
      },
    );

    await syncService.drainEmergencyQueue(firebaseService: mockFb);

    expect(recordedCalled, isFalse);
    final remaining = await syncService.getPendingEmergencyItems();
    expect(remaining, isEmpty);

    // Verify item was moved to quarantine directory
    final quarantineDir = Directory('${tempDir.path}/quarantined_emergency_events');
    expect(await quarantineDir.exists(), isTrue);
    final quarantinedFiles = quarantineDir.listSync().whereType<File>().toList();
    expect(quarantinedFiles.length, equals(1));
    expect(quarantinedFiles.first.path.contains('evt_test_1003'), isTrue);
  });

  test('Replay legacy empty studentUid quarantines item safely', () async {
    final req = EmergencyEventRequest(
      eventId: 'evt_test_1004',
      installationId: 'inst_test_1004',
      deviceId: 'device_test',
      tripId: 'trip_1004',
      latitude: 14.5995,
      longitude: 120.9842,
      emergencyType: 'SOS',
      triggeredAtMs: DateTime.now().millisecondsSinceEpoch,
    );

    await syncService.enqueueEmergencyEvent(req, studentUid: ''); // Empty UID!

    bool recordedCalled = false;
    final mockFb = FirebaseService.forTesting(
      currentUidOverride: () => 'test_anonymous_uid',
      signInAnonymouslyOverride: () async => 'test_anonymous_uid',
      emergencyCallableOverride: (name, payload) async {
        recordedCalled = true;
        return <String, dynamic>{};
      },
    );

    await syncService.drainEmergencyQueue(firebaseService: mockFb);

    expect(recordedCalled, isFalse);
    final remaining = await syncService.getPendingEmergencyItems();
    expect(remaining, isEmpty);

    final quarantineDir = Directory('${tempDir.path}/quarantined_emergency_events');
    expect(await quarantineDir.exists(), isTrue);
    final quarantinedFiles = quarantineDir.listSync().whereType<File>().toList();
    expect(quarantinedFiles.any((f) => f.path.contains('evt_test_1004')), isTrue);
  });

  test('Auth resolution returns null: active emergency queue file remains pending and intact', () async {
    final req = EmergencyEventRequest(
      eventId: 'evt_test_1005',
      installationId: 'inst_test_1005',
      deviceId: 'device_test',
      tripId: 'trip_1005',
      latitude: 14.5995,
      longitude: 120.9842,
      emergencyType: 'SOS',
      triggeredAtMs: DateTime.now().millisecondsSinceEpoch,
    );

    await syncService.enqueueEmergencyEvent(req, studentUid: 'student_uid_A');

    final mockFb = FirebaseService.forTesting(
      currentUidOverride: () => null, // Null UID / auth unavailable!
      signInAnonymouslyOverride: () async => null,
    );

    await syncService.drainEmergencyQueue(firebaseService: mockFb);

    // Active item must remain intact in pending queue
    final remaining = await syncService.getPendingEmergencyItems();
    expect(remaining.length, equals(1));
    expect(remaining.first.emergencyEventId, equals('evt_test_1005'));

    // Quarantine directory must NOT contain the item
    final quarantineDir = Directory('${tempDir.path}/quarantined_emergency_events');
    if (await quarantineDir.exists()) {
      final quarantinedFiles = quarantineDir.listSync().whereType<File>().toList();
      expect(quarantinedFiles.any((f) => f.path.contains('evt_test_1005')), isFalse);
    }
  });

  test('Existing quarantine file does not overwrite existing payload', () async {
    final req = EmergencyEventRequest(
      eventId: 'evt_test_1006',
      installationId: 'inst_test_1006',
      deviceId: 'device_test',
      tripId: 'trip_1006',
      latitude: 14.5995,
      longitude: 120.9842,
      emergencyType: 'SOS',
      triggeredAtMs: DateTime.now().millisecondsSinceEpoch,
    );

    // Create a pre-existing quarantine file with distinct content
    final quarantineDir = Directory('${tempDir.path}/quarantined_emergency_events')..createSync(recursive: true);
    final preExistingFile = File('${quarantineDir.path}/evt_test_1006.json');
    await preExistingFile.writeAsString('{"preExistingKey": "original_payload"}');

    // Enqueue a mismatched emergency event
    await syncService.enqueueEmergencyEvent(req, studentUid: 'student_uid_mismatched');

    final mockFb = FirebaseService.forTesting(
      currentUidOverride: () => 'test_anonymous_uid',
      signInAnonymouslyOverride: () async => 'test_anonymous_uid',
    );

    await syncService.drainEmergencyQueue(firebaseService: mockFb);

    // Original quarantine file content is PRESERVED and not overwritten
    final content = await preExistingFile.readAsString();
    expect(content, contains('original_payload'));
  });
}
