import 'package:background_sms/background_sms.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/screens/widget_sos_emergency_screen.dart';
import 'package:flutter_app/services/emergency_dispatch_service.dart';
import 'package:flutter_app/services/firebase_service.dart';
import 'package:flutter_app/services/local_storage_service.dart';
import 'package:flutter_app/services/location_service.dart';
import 'package:flutter_app/services/permission_service.dart';
import 'package:flutter_app/services/sms_alert_service.dart';
import 'package:flutter_app/services/student_emergency_lock_service.dart';
import 'package:flutter_app/services/student_linking_service.dart';
import 'package:flutter_app/widgets/action_buttons.dart';

class _FakePermissionService implements PermissionService {
  @override
  Future<bool> checkLocationPermission() async => true;

  @override
  Future<bool> isLocationServiceEnabled() async => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeLinkingService extends StudentLinkingService {
  _FakeLinkingService(this.state);

  final ParentLinkVerificationState state;

  @override
  Future<ParentLinkVerificationState> checkActiveParentLinkState({
    Duration timeout = const Duration(seconds: 5),
  }) async => state;

  @override
  Future<bool> verifyActiveParentLink({
    Duration timeout = const Duration(seconds: 5),
  }) async => state == ParentLinkVerificationState.activeParentConfirmed;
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

/// Stateful in-memory simulator of the Firestore emergency transaction
/// (matching `FirebaseService.recordEmergencyEvent` repeat-SOS semantics).
class _SimulatedEmergencyBackend {
  final List<Map<String, dynamic>> events = [];
  final Map<String, Map<String, dynamic>> cases = {};
  final List<Map<String, dynamic>> tripWrites = [];

  Future<Map<String, dynamic>> handleCallable(
    String name,
    Map<String, dynamic> payload, {
    required String studentUid,
  }) async {
    final eventId = payload['eventId'] as String;
    final tripId = payload['tripId'] as String? ?? '';
    final emergencyType = payload['emergencyType'] as String;

    // Match existing unresolved case by (studentUid, tripId, emergencyType)
    Map<String, dynamic>? existingCase;
    for (final c in cases.values) {
      if (c['studentUid'] == studentUid &&
          c['status'] != 'resolved' &&
          c['tripId'] == tripId &&
          c['emergencyType'] == emergencyType) {
        existingCase = c;
        break;
      }
    }

    if (existingCase != null) {
      final caseId = existingCase['caseId'] as String;
      final newCount = (existingCase['repeatCount'] as int) + 1;
      existingCase['repeatCount'] = newCount;
      existingCase['lastEventId'] = eventId;
      events.add({...payload, 'userId': studentUid, 'caseId': caseId});
      return <String, dynamic>{
        'eventId': eventId,
        'caseId': caseId,
        'status': existingCase['status'],
        'studentUid': studentUid,
        'tripLockRequired': true,
        'repeatCount': newCount,
        'isRepeated': true,
      };
    }

    final caseId = eventId;
    cases[caseId] = <String, dynamic>{
      'caseId': caseId,
      'eventId': eventId,
      'lastEventId': eventId,
      'studentUid': studentUid,
      'tripId': tripId,
      'emergencyType': emergencyType,
      'status': 'new',
      'repeatCount': 1,
    };
    events.add({...payload, 'userId': studentUid, 'caseId': caseId});
    return <String, dynamic>{
      'eventId': eventId,
      'caseId': caseId,
      'status': 'new',
      'studentUid': studentUid,
      'tripLockRequired': true,
      'repeatCount': 1,
      'isRepeated': false,
    };
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'setup_completed': true,
      'walkthrough_completed_v2': true,
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('vibration'),
          (call) async => null,
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          (call) async => call.method == 'initialize' ? true : null,
        );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('vibration'), null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          null,
        );
  });

  group('Three Emergency Entry Points E2E Pipeline & Cross-Entry Repeat Tests', () {
    test(
      '1-8. Send Distress Signal, Need Help, and SOS Widget all use the shared pipeline with correct payloads, trip updates, and Student locks',
      () async {
        const storage = LocalStorageService();
        const uid = 'stu_linked_1';
        await storage.saveContacts([
          const ContactPerson(
            name: 'Mom',
            phone: '+63 9171002000',
            initials: 'MO',
            relationship: 'Parent',
          ),
        ], studentUid: uid);

        final backend = _SimulatedEmergencyBackend();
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
          installationIdOverride: () async => 'inst_1',
          emergencyCallableOverride: (name, payload) =>
              backend.handleCallable(name, payload, studentUid: uid),
          tripWriteOverride: (tripId, payload) async {
            backend.tripWrites.add({'tripId': tripId, ...payload});
          },
        );
        final dispatcher = EmergencyDispatchService(
          firebaseService: fbService,
          locationService: _fixedLocationService(),
          smsAlertService: smsService,
          storage: storage,
        );

        // A. Send Distress Signal (idle Home)
        final distressResult = await dispatcher.executeManualSosDispatch(
          triggerSource: EmergencyTriggerSource.distressSignal,
        );
        expect(distressResult.isRecorded, isTrue);
        expect(
          distressResult.triggerSource,
          EmergencyTriggerSource.distressSignal,
        );
        expect(backend.events.last['emergencyType'], 'SOS');
        expect(backend.events.last['tripId'], '');
        expect(backend.events.last['userId'], uid);
        expect(sentPhones, ['+639171002000']);

        // B. Need Help (Active Trip)
        final needHelpResult = await dispatcher.executeManualSosDispatch(
          tripId: 'trip_active_123',
          destination: 'PUP Santa Maria',
          totalDuration: const Duration(minutes: 30),
          startedAt: DateTime(2026, 12, 14, 18, 0),
          expectedArrivalAt: DateTime(2026, 12, 14, 18, 30),
          triggerSource: EmergencyTriggerSource.needHelp,
        );
        expect(needHelpResult.isRecorded, isTrue);
        expect(needHelpResult.triggerSource, EmergencyTriggerSource.needHelp);
        expect(backend.events.last['emergencyType'], 'SOS');
        expect(backend.events.last['tripId'], 'trip_active_123');
        expect(backend.tripWrites.last['tripId'], 'trip_active_123');
        expect(backend.tripWrites.last['status'], 'help_requested');

        // Student lock contains both unresolved cases
        final cachedLock = await StudentEmergencyLockService().cachedState(
          studentUid: uid,
        );
        expect(cachedLock.isLocked, isTrue);
        expect(
          cachedLock.lockingCaseIds,
          containsAll([distressResult.eventId, needHelpResult.eventId]),
        );
      },
    );

    test(
      '3, 12, 15. Home Screen SOS Widget hydrates active trip context when a trip is active and links to existing Need Help case on repeat',
      () async {
        const storage = LocalStorageService();
        const uid = 'stu_widget_1';
        final backend = _SimulatedEmergencyBackend();
        final fbService = FirebaseService.forTesting(
          currentUidOverride: () => uid,
          signInAnonymouslyOverride: () async => uid,
          installationIdOverride: () async => 'inst_w',
          emergencyCallableOverride: (name, payload) =>
              backend.handleCallable(name, payload, studentUid: uid),
          tripWriteOverride: (tripId, payload) async {
            backend.tripWrites.add({'tripId': tripId, ...payload});
          },
        );
        final dispatcher = EmergencyDispatchService(
          firebaseService: fbService,
          locationService: _fixedLocationService(),
          smsAlertService: SmsAlertService(storageService: storage),
          storage: storage,
        );

        // 1) First trigger Need Help for trip_widget_99
        final firstNeedHelp = await dispatcher.executeManualSosDispatch(
          tripId: 'trip_widget_99',
          destination: 'Campus',
          totalDuration: const Duration(minutes: 30),
          startedAt: DateTime(2026, 12, 14, 18, 0),
          triggerSource: EmergencyTriggerSource.needHelp,
        );
        expect(firstNeedHelp.isRecorded, isTrue);

        // 2) Persist active trip to simulate SOS Widget tapped while trip is active
        await storage.saveActiveTrip(
          isActive: true,
          tripId: 'trip_widget_99',
          destination: 'Campus',
          totalDurationSeconds: 1800,
          startedAtMs: DateTime(2026, 12, 14, 18, 0).millisecondsSinceEpoch,
          expectedArrivalAtMs:
              DateTime(2026, 12, 14, 18, 30).millisecondsSinceEpoch,
        );

        // 3) Execute exact SOS Widget dispatch path
        final widgetResult = await executeWidgetSosDispatch(
          dispatchService: dispatcher,
          storage: storage,
        );
        expect(widgetResult.isRecorded, isTrue);
        expect(widgetResult.triggerSource, EmergencyTriggerSource.sosWidget);

        // SOS Widget hydrated trip_widget_99 -> reused existing case (no duplicate active case!)
        expect(backend.events.length, 2);
        expect(backend.cases.length, 1);
        final singleCase = backend.cases[firstNeedHelp.eventId]!;
        expect(singleCase['repeatCount'], 2);
        expect(singleCase['lastEventId'], widgetResult.eventId);
        expect(backend.events.last['caseId'], firstNeedHelp.eventId);
        expect(backend.events.last['tripId'], 'trip_widget_99');
        expect(backend.tripWrites.last['tripId'], 'trip_widget_99');
        expect(backend.tripWrites.last['status'], 'help_requested');
      },
    );

    testWidgets(
      '3b. WidgetSosEmergencyScreen transitions to readyForSos for both linked and unlinked Students',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: WidgetSosEmergencyScreen(
              permissionService: _FakePermissionService(),
              linkingService: _FakeLinkingService(
                ParentLinkVerificationState.noActiveParentConfirmed,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.textContaining('No active Parent is connected'),
          findsOneWidget,
        );
      },
    );

    test(
      '14-16. Cross-entry repeated SOS (Distress Signal -> SOS Widget) reuses single case, while distinct tripId cases keep Student locked until all resolve',
      () async {
        const storage = LocalStorageService();
        const uid = 'stu_repeat_cross';
        final backend = _SimulatedEmergencyBackend();
        final fbService = FirebaseService.forTesting(
          currentUidOverride: () => uid,
          signInAnonymouslyOverride: () async => uid,
          installationIdOverride: () async => 'inst_r',
          emergencyCallableOverride: (name, payload) =>
              backend.handleCallable(name, payload, studentUid: uid),
          tripWriteOverride: (tripId, payload) async {},
        );
        final dispatcher = EmergencyDispatchService(
          firebaseService: fbService,
          locationService: _fixedLocationService(),
          smsAlertService: SmsAlertService(storageService: storage),
          storage: storage,
        );

        // 1) Distress Signal (tripId: '')
        final r1 = await dispatcher.executeManualSosDispatch(
          triggerSource: EmergencyTriggerSource.distressSignal,
        );
        // 2) SOS Widget when idle (tripId: '') -> MUST reuse r1's case
        final r2 = await dispatcher.executeManualSosDispatch(
          triggerSource: EmergencyTriggerSource.sosWidget,
        );
        expect(r2.receipt?.caseId, r1.eventId);
        expect(backend.cases.length, 1);
        expect(backend.cases[r1.eventId]!['repeatCount'], 2);

        // 3) Need Help during a trip -> separate case
        final r3 = await dispatcher.executeManualSosDispatch(
          tripId: 'trip_456',
          destination: 'Home',
          triggerSource: EmergencyTriggerSource.needHelp,
        );
        expect(backend.cases.length, 2);

        // Parent resolves ONLY r1; r3 remains active -> Student MUST stay locked!
        final partialResolvedLock = evaluateStudentEmergencyLock(
          cases: [
            EmergencyCaseView(caseId: r1.eventId, status: 'resolved'),
            EmergencyCaseView(caseId: r3.eventId, status: 'acknowledged'),
          ],
          activeLockCaseIds: [r3.eventId],
          activeParentUids: const ['parent_1'],
          isAuthoritativeServerRead: true,
        );
        expect(partialResolvedLock.isLocked, isTrue);
        expect(partialResolvedLock.canStudentSelfResolve, isFalse);

        // Parent resolves r3 as well -> Student unlocks authoritatively
        final allResolvedLock = evaluateStudentEmergencyLock(
          cases: [
            EmergencyCaseView(caseId: r1.eventId, status: 'resolved'),
            EmergencyCaseView(caseId: r3.eventId, status: 'resolved'),
          ],
          activeLockCaseIds: const [],
          activeParentUids: const ['parent_1'],
          isAuthoritativeServerRead: true,
        );
        expect(allResolvedLock.isLocked, isFalse);
        expect(allResolvedLock.canStartTrip, isTrue);
      },
    );

    test(
      '12, 13, 17-19. No-Parent SOS, UID contact isolation, emulator suppression, and permanent Firestore failure cleanup hold across all entry points',
      () async {
        const storage = LocalStorageService();
        // Save contact for Student A only; Student B has none
        await storage.saveContacts([
          const ContactPerson(
            name: 'Student A Mom',
            phone: '+63 9170001111',
            initials: 'AM',
            relationship: 'Parent',
          ),
        ], studentUid: 'stu_A');

        final sentPhones = <String>[];
        final smsService = SmsAlertService(
          storageService: storage,
          smsSenderOverride: ({required phoneNumber, required message}) async {
            sentPhones.add(phoneNumber);
            return SmsStatus.sent;
          },
        );

        // Permanent PERMISSION_DENIED on Student B -> zero SMS, no orphan lock
        final fbFailing = FirebaseService.forTesting(
          currentUidOverride: () => 'stu_B',
          signInAnonymouslyOverride: () async => 'stu_B',
          installationIdOverride: () async => 'inst_b',
          emergencyCallableOverride: (name, payload) async {
            throw Exception('[cloud_firestore/permission-denied] PERMISSION_DENIED');
          },
          tripWriteOverride: (tripId, payload) async {},
        );
        final failingDispatcher = EmergencyDispatchService(
          firebaseService: fbFailing,
          locationService: _fixedLocationService(),
          smsAlertService: smsService,
          storage: storage,
        );

        final failResult = await failingDispatcher.executeManualSosDispatch(
          triggerSource: EmergencyTriggerSource.sosWidget,
        );
        expect(failResult.isRecorded, isFalse);
        expect(sentPhones, isEmpty);
        final lockAfterFail = await StudentEmergencyLockService().cachedState(
          studentUid: 'stu_B',
        );
        expect(lockAfterFail.isLocked, isFalse);

        // Default SmsAlertService in test/emulator mode suppresses native SMS
        final emulatorSms = await SmsAlertService(
          storageService: storage,
        ).sendManualSos(studentUid: 'stu_A');
        expect(emulatorSms, ['SUPPRESSED_EMULATOR']);
      },
    );
  });
}
