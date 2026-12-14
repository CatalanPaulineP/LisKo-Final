import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:background_sms/background_sms.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/screens/main_dashboard_screen.dart';
import 'package:flutter_app/services/emergency_dispatch_service.dart';
import 'package:flutter_app/services/firebase_service.dart';
import 'package:flutter_app/services/local_storage_service.dart';
import 'package:flutter_app/services/location_service.dart';
import 'package:flutter_app/services/offline_sync_service.dart';
import 'package:flutter_app/services/sms_alert_service.dart';
import 'package:flutter_app/services/student_emergency_lock_service.dart';
import 'package:flutter_app/widgets/action_buttons.dart';

/// Subclass simulating a hard thrown exception or hang directly from
/// `ensureAnonymousAuth()` (bypassing `_ensureAnonymousAuthCore`'s catch).
class _ThrowingAuthFirebaseService extends FirebaseService {
  _ThrowingAuthFirebaseService({required this.authBehavior})
    : super.forTesting(
        installationIdOverride: () async => 'inst_throwing_auth',
        emergencyCallableOverride: (name, payload) async {
          throw StateError('Callable must not be invoked without a UID');
        },
        tripWriteOverride: (tripId, payload) async {},
      );

  final Future<String?> Function(Duration? timeout) authBehavior;
  int recordCallableCount = 0;

  @override
  Future<String?> ensureAnonymousAuth({Duration? timeout}) {
    return authBehavior(timeout);
  }
}

LocationService _fixedLocationService() {
  final now = DateTime.now();
  return LocationService.forTesting(
    checkPermission: () async => LocationPermission.whileInUse,
    isLocationServiceEnabled: () async => true,
    getPositionStream: (settings) => const Stream.empty(),
    getCurrentPosition: (timeLimit) async => Position(
      latitude: 14.8161,
      longitude: 120.9490,
      timestamp: now,
      accuracy: 10.0,
      altitude: 0.0,
      altitudeAccuracy: 0.0,
      heading: 0.0,
      headingAccuracy: 0.0,
      speed: 0.0,
      speedAccuracy: 0.0,
    ),
    getLastKnownPosition: () async => null,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempQueueDir;

  setUp(() async {
    tempQueueDir = await Directory.systemTemp.createTemp(
      'lisko_sos_auth_failure_test_',
    );
    await OfflineSyncService().initialize(customBaseDir: tempQueueDir);
    SharedPreferences.setMockInitialValues(<String, Object>{
      // Pre-populate legacy unscoped key and another student's contacts to
      // prove no auth failure can ever leak or fall back to them.
      'trusted_contacts_json': jsonEncode([
        const ContactPerson(
          name: 'Legacy Fallback Contact',
          phone: '+63 9170000001',
          initials: 'LF',
          relationship: 'Parent',
        ).toJson(),
      ]),
    });
    const storage = LocalStorageService();
    await storage.saveContacts([
      const ContactPerson(
        name: 'Other Student Contact',
        phone: '+63 9170000002',
        initials: 'OS',
        relationship: 'Parent',
      ),
    ], studentUid: 'stu_other_account');
  });

  tearDown(() async {
    if (await tempQueueDir.exists()) {
      await tempQueueDir.delete(recursive: true);
    }
  });

  group('SOS Authentication Failure Path Regression Tests', () {
    test(
      '1. Successful authentication dispatches UID-scoped SMS, records to Firestore, locks Student, and clears queue item',
      () async {
        const storage = LocalStorageService();
        const uid = 'stu_auth_ok';
        await storage.saveContacts([
          const ContactPerson(
            name: 'Valid Student Mom',
            phone: '+63 9171111111',
            initials: 'VM',
            relationship: 'Parent',
          ),
        ], studentUid: uid);

        final sentPhones = <String>[];
        final smsService = SmsAlertService(
          storageService: storage,
          smsSenderOverride: ({required phoneNumber, required message}) async {
            sentPhones.add(phoneNumber);
            return SmsStatus.sent;
          },
        );
        final fbService = FirebaseService.forTesting(
          currentUidOverride: () => uid,
          signInAnonymouslyOverride: () async => uid,
          installationIdOverride: () async => 'inst_ok',
          emergencyCallableOverride: (name, payload) async => <String, dynamic>{
            'eventId': payload['eventId'],
            'caseId': payload['eventId'],
            'status': 'new',
            'studentUid': uid,
            'tripLockRequired': true,
          },
          tripWriteOverride: (tripId, payload) async {},
        );

        final dispatcher = EmergencyDispatchService(
          firebaseService: fbService,
          locationService: _fixedLocationService(),
          smsAlertService: smsService,
          storage: storage,
        );

        final result = await dispatcher.executeManualSosDispatch();

        expect(result.isRecorded, isTrue);
        expect(sentPhones, ['+639171111111']);

        final lock = await StudentEmergencyLockService().cachedState(
          studentUid: uid,
        );
        expect(lock.isLocked, isTrue);
        expect(lock.lockingCaseIds, contains(result.eventId));
        expect(
          (await OfflineSyncService().getPendingEmergencyItems())
              .any((i) => i.emergencyEventId == result.eventId),
          isFalse,
        );
      },
    );

    test(
      '2, 6, 7, 8. Authentication returning null sends 0 SMS (no legacy/cross-Student leak), stops trip, and leaves no unattributed lock or queue item',
      () async {
        const storage = LocalStorageService();
        await storage.saveActiveTrip(
          isActive: true,
          tripId: 'trip_null_auth',
          destination: 'Campus',
          totalDurationSeconds: 1800,
        );

        final sentPhones = <String>[];
        final smsService = SmsAlertService(
          storageService: storage,
          smsSenderOverride: ({required phoneNumber, required message}) async {
            sentPhones.add(phoneNumber);
            return SmsStatus.sent;
          },
        );
        final fbService = FirebaseService.forTesting(
          currentUidOverride: () => null,
          authStateStreamOverride: () => Stream<String?>.value(null),
          signInAnonymouslyOverride: () async => null,
          installationIdOverride: () async => 'inst_null',
          emergencyCallableOverride: (name, payload) async {
            fail('Firestore callable must not be invoked when UID is null');
          },
        );

        final dispatcher = EmergencyDispatchService(
          firebaseService: fbService,
          locationService: _fixedLocationService(),
          smsAlertService: smsService,
          storage: storage,
        );

        final result = await dispatcher.executeManualSosDispatch();

        expect(result.isRecorded, isFalse);
        expect(result.recordingStatus, ManualSosRecordingStatus.recordingFailed);
        expect(result.recordingError, isA<StateError>());
        // Zero SMS dispatched (neither legacy nor stu_other_account)
        expect(sentPhones, isEmpty);
        expect(result.sentList, isEmpty);
        // Active trip cleared & local history logged
        final activeTrip = await storage.readActiveTrip();
        expect(activeTrip == null || activeTrip['isActive'] == false, isTrue);
        expect(await storage.readTripHistory(), isNotEmpty);
        // No unattributed local lock or offline queue item created
        final otherLock = await StudentEmergencyLockService().cachedState(
          studentUid: 'stu_other_account',
        );
        expect(otherLock.isLocked, isFalse);
        expect(
          (await OfflineSyncService().getPendingEmergencyItems())
              .any((i) => i.emergencyEventId == result.eventId),
          isFalse,
        );
      },
    );

    test(
      '3, 6, 7, 8. Authentication throwing an exception does not crash SOS dispatch, sends 0 SMS, preserves local history, and creates no unattributed lock or queue item',
      () async {
        const storage = LocalStorageService();
        final sentPhones = <String>[];
        final smsService = SmsAlertService(
          storageService: storage,
          smsSenderOverride: ({required phoneNumber, required message}) async {
            sentPhones.add(phoneNumber);
            return SmsStatus.sent;
          },
        );
        final throwingFb = _ThrowingAuthFirebaseService(
          authBehavior: (_) async {
            throw FirebaseAuthException(
              code: 'internal-error',
              message: 'Simulated auth crash',
            );
          },
        );

        final dispatcher = EmergencyDispatchService(
          firebaseService: throwingFb,
          locationService: _fixedLocationService(),
          smsAlertService: smsService,
          storage: storage,
        );

        final result = await dispatcher.executeManualSosDispatch();

        expect(result.isRecorded, isFalse);
        expect(result.recordingStatus, ManualSosRecordingStatus.recordingFailed);
        expect(result.recordingError, isA<FirebaseAuthException>());
        expect(sentPhones, isEmpty);
        expect(result.sentList, isEmpty);
        expect(await storage.readTripHistory(), isNotEmpty);
        expect(
          (await OfflineSyncService().getPendingEmergencyItems())
              .any((i) => i.emergencyEventId == result.eventId),
          isFalse,
        );
      },
    );

    test(
      '4, 6, 8. Authentication timeout is caught cleanly, sends 0 SMS, and leaves no unattributed lock or queue item',
      () async {
        const storage = LocalStorageService();
        final sentPhones = <String>[];
        final smsService = SmsAlertService(
          storageService: storage,
          smsSenderOverride: ({required phoneNumber, required message}) async {
            sentPhones.add(phoneNumber);
            return SmsStatus.sent;
          },
        );
        final hangingFb = _ThrowingAuthFirebaseService(
          authBehavior: (_) => Completer<String?>().future,
        );

        final dispatcher = EmergencyDispatchService(
          firebaseService: hangingFb,
          locationService: _fixedLocationService(),
          smsAlertService: smsService,
          storage: storage,
        );

        final result = await dispatcher.executeManualSosDispatch(
          authTimeout: const Duration(milliseconds: 50),
        );

        expect(result.isRecorded, isFalse);
        expect(result.recordingStatus, ManualSosRecordingStatus.recordingFailed);
        expect(result.recordingError, isA<TimeoutException>());
        expect(sentPhones, isEmpty);
        expect(result.sentList, isEmpty);
        expect(
          (await OfflineSyncService().getPendingEmergencyItems())
              .any((i) => i.emergencyEventId == result.eventId),
          isFalse,
        );
      },
    );

    test(
      '5, 7, 8. Transient network failure with cached verified UID still dispatches ONLY that Student contacts and retains lock + offline queue for retry',
      () async {
        const storage = LocalStorageService();
        const uid = 'stu_cached_offline';
        await storage.saveContacts([
          const ContactPerson(
            name: 'Offline Student Parent',
            phone: '+63 9172222222',
            initials: 'OP',
            relationship: 'Parent',
          ),
        ], studentUid: uid);

        final sentPhones = <String>[];
        final smsService = SmsAlertService(
          storageService: storage,
          smsSenderOverride: ({required phoneNumber, required message}) async {
            sentPhones.add(phoneNumber);
            return SmsStatus.sent;
          },
        );
        // Cached UID exists; reload fails with transient network error ->
        // FirebaseService preserves verified cached UID, while Firestore write
        // fails with transient unavailable error -> lock + queue RETAINED.
        final fbService = FirebaseService.forTesting(
          currentUidOverride: () => uid,
          reloadOverride: () async {
            throw FirebaseAuthException(
              code: 'network-request-failed',
              message: 'No internet connection',
            );
          },
          installationIdOverride: () async => 'inst_offline',
          emergencyCallableOverride: (name, payload) async {
            throw Exception('[cloud_firestore/unavailable] Transient network error');
          },
          tripWriteOverride: (tripId, payload) async {},
        );

        final dispatcher = EmergencyDispatchService(
          firebaseService: fbService,
          locationService: _fixedLocationService(),
          smsAlertService: smsService,
          storage: storage,
        );

        final result = await dispatcher.executeManualSosDispatch();

        // SMS sent ONLY to verified stu_cached_offline's contact (never other account)
        expect(sentPhones, ['+639172222222']);
        // Cloud recording failed (distinct from SMS success)
        expect(result.isRecorded, isFalse);
        expect(result.recordingStatus, ManualSosRecordingStatus.recordingFailed);
        // Transient error retains scoped local lock and offline queue for retry
        final lock = await StudentEmergencyLockService().cachedState(
          studentUid: uid,
        );
        expect(lock.isLocked, isTrue);
        expect(lock.lockingCaseIds, contains(result.eventId));
        expect(
          (await OfflineSyncService().getPendingEmergencyItems())
              .any((i) => i.emergencyEventId == result.eventId),
          isTrue,
        );
      },
    );

    test(
      '6b. Default emulator/test SMS suppression remains intact even when auth fails',
      () async {
        final throwingFb = _ThrowingAuthFirebaseService(
          authBehavior: (_) async => null,
        );
        final dispatcher = EmergencyDispatchService(
          firebaseService: throwingFb,
          locationService: _fixedLocationService(),
          smsAlertService: SmsAlertService(),
        );

        final result = await dispatcher.executeManualSosDispatch();

        expect(result.sentList, ['SUPPRESSED_EMULATOR']);
        expect(result.isRecorded, isFalse);
      },
    );

    test(
      '9. UI outcome feedback shows clear failure message when recordingFailed and 0 SMS sent (never a success message)',
      () async {
        const storage = LocalStorageService();
        final smsService = SmsAlertService(
          storageService: storage,
          smsSenderOverride: ({required phoneNumber, required message}) async =>
              SmsStatus.sent,
        );
        final throwingFb = _ThrowingAuthFirebaseService(
          authBehavior: (_) async => null,
        );
        final dispatcher = EmergencyDispatchService(
          firebaseService: throwingFb,
          locationService: _fixedLocationService(),
          smsAlertService: smsService,
          storage: storage,
        );

        final result = await dispatcher.executeManualSosDispatch();
        expect(result.recordingStatus, ManualSosRecordingStatus.recordingFailed);
        expect(result.sentList, isEmpty);

        final feedback = buildManualSosOutcomeFeedback(result);
        expect(
          feedback.message,
          contains('could not be recorded or sent to your trusted contacts'),
        );
        expect(
          feedback.message,
          contains('contact emergency services or trusted people directly'),
        );
        expect(feedback.message, isNot(contains('request sent')));
        expect(feedback.message, isNot(contains('saved to Firebase')));
      },
    );

    test(
      '10. UI outcome feedback preserves existing success message when recorded and SMS sent',
      () async {
        const storage = LocalStorageService();
        const uid = 'stu_ui_ok';
        await storage.saveContacts([
          const ContactPerson(
            name: 'Mom',
            phone: '+63 9173333333',
            initials: 'MO',
            relationship: 'Parent',
          ),
        ], studentUid: uid);

        final smsService = SmsAlertService(
          storageService: storage,
          smsSenderOverride: ({required phoneNumber, required message}) async =>
              SmsStatus.sent,
        );
        final fbService = FirebaseService.forTesting(
          currentUidOverride: () => uid,
          signInAnonymouslyOverride: () async => uid,
          installationIdOverride: () async => 'inst_ui_ok',
          emergencyCallableOverride: (name, payload) async => <String, dynamic>{
            'eventId': payload['eventId'],
            'caseId': payload['eventId'],
            'status': 'new',
            'studentUid': uid,
            'tripLockRequired': true,
          },
          tripWriteOverride: (tripId, payload) async {},
        );
        final dispatcher = EmergencyDispatchService(
          firebaseService: fbService,
          locationService: _fixedLocationService(),
          smsAlertService: smsService,
          storage: storage,
        );

        final result = await dispatcher.executeManualSosDispatch();
        expect(result.isRecorded, isTrue);
        expect(result.sentList, isNotEmpty);

        final feedback = buildManualSosOutcomeFeedback(result);
        expect(feedback.message, startsWith('Manual SOS SMS request sent to '));
      },
    );
  });
}
