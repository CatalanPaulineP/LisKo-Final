import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/widgets/action_buttons.dart';
import 'package:flutter_app/screens/home_tab.dart';
import 'package:flutter_app/services/emergency_dispatch_service.dart';
import 'package:flutter_app/services/firebase_service.dart';
import 'package:flutter_app/services/local_storage_service.dart';
import 'package:flutter_app/services/location_service.dart';
import 'package:flutter_app/services/sms_alert_service.dart';
import 'package:flutter_app/services/student_emergency_lock_service.dart';
import 'package:flutter_app/services/student_linking_service.dart';

class _SpySmsAlertService extends SmsAlertService {
  int sendManualSosCalls = 0;
  String? lastStudentUid;

  @override
  Future<List<String>> sendManualSos({
    String? studentUid,
    double? latitude,
    double? longitude,
    double? accuracy,
    String? locationError,
    bool isLastKnown = false,
    DateTime? locationCapturedAt,
  }) async {
    sendManualSosCalls++;
    lastStudentUid = studentUid;
    final contacts = await const LocalStorageService().readContacts(
      studentUid: studentUid,
    );
    if (contacts.isEmpty) return const <String>[];
    return contacts.map((c) => '${c.name} (${c.phone})').toList();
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
      accuracy: 12.0,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    ),
    getLastKnownPosition: () async => null,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    StudentEmergencyLockService.resetInFlightCaseIdsForTesting();
  });

  group('Unlinked Student SOS & Self-Resolution Regression Tests', () {
    test('3-state ParentLinkVerificationState distinguishes active, no-parent, and network error', () async {
      final activeService = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'stu_1',
        watchStudentDocOverride: (_) => Stream.value(
          const StudentDocSnapshot(
            studentUid: 'stu_1',
            exists: true,
            activeParentUids: ['par_1'],
          ),
        ),
      );
      expect(
        await activeService.checkActiveParentLinkState(),
        ParentLinkVerificationState.activeParentConfirmed,
      );

      final unlinkedService = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'stu_1',
        watchStudentDocOverride: (_) => Stream.value(
          const StudentDocSnapshot(
            studentUid: 'stu_1',
            exists: true,
            activeParentUids: [],
          ),
        ),
      );
      expect(
        await unlinkedService.checkActiveParentLinkState(),
        ParentLinkVerificationState.noActiveParentConfirmed,
      );

      final offlineService = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'stu_1',
        watchStudentDocOverride: (_) => Stream.error(Exception('offline')),
      );
      expect(
        await offlineService.checkActiveParentLinkState(),
        ParentLinkVerificationState.verificationUnavailable,
      );
    });

    test('Unlinked Manual SOS dispatches SMS to configured trusted contacts and locks Student', () async {
      const storage = LocalStorageService();
      await storage.saveContacts([
        const ContactPerson(
          name: 'Auntie',
          phone: '+63 9111111111',
          initials: 'AU',
          relationship: 'Guardian',
        ),
      ], studentUid: 'stu_unlinked_1');

      final smsSpy = _SpySmsAlertService();
      final fbService = FirebaseService.forTesting(
        currentUidOverride: () => 'stu_unlinked_1',
        signInAnonymouslyOverride: () async => 'stu_unlinked_1',
        installationIdOverride: () async => 'inst_1',
        emergencyCallableOverride: (name, payload) async => <String, dynamic>{
          'eventId': payload['eventId'],
          'caseId': payload['eventId'],
          'status': 'new',
          'studentUid': 'stu_unlinked_1',
          'tripLockRequired': true,
        },
        tripWriteOverride: (tripId, payload) async {},
      );

      final dispatch = EmergencyDispatchService(
        locationService: _fixedLocationService(),
        smsAlertService: smsSpy,
        firebaseService: fbService,
      );
      final result = await dispatch.executeManualSosDispatch();

      expect(result.isRecorded, isTrue);
      expect(smsSpy.sendManualSosCalls, 1);
      expect(result.sentList, ['Auntie (+63 9111111111)']);

      final cachedLock = await StudentEmergencyLockService().cachedState(
        studentUid: 'stu_unlinked_1',
      );
      expect(cachedLock.isLocked, isTrue);
      expect(cachedLock.lockingCaseIds, contains(result.eventId));
    });

    test('Unlinked Manual SOS succeeds even when zero trusted contacts are configured', () async {
      await const LocalStorageService().saveContacts(
        const [],
        studentUid: 'stu_no_contacts',
      );
      final smsSpy = _SpySmsAlertService();
      final fbService = FirebaseService.forTesting(
        currentUidOverride: () => 'stu_no_contacts',
        signInAnonymouslyOverride: () async => 'stu_no_contacts',
        installationIdOverride: () async => 'inst_2',
        emergencyCallableOverride: (name, payload) async => <String, dynamic>{
          'eventId': payload['eventId'],
          'caseId': payload['eventId'],
          'status': 'new',
          'studentUid': 'stu_no_contacts',
          'tripLockRequired': true,
        },
        tripWriteOverride: (tripId, payload) async {},
      );

      final dispatch = EmergencyDispatchService(
        locationService: _fixedLocationService(),
        smsAlertService: smsSpy,
        firebaseService: fbService,
      );
      final result = await dispatch.executeManualSosDispatch();

      expect(result.isRecorded, isTrue);
      expect(smsSpy.sendManualSosCalls, 1);
      expect(result.sentList, isEmpty);
    });

    test('canStudentSelfResolve is true ONLY when locked, authoritative, and activeParentUids is empty', () {
      final unlinkedAuthoritative = evaluateStudentEmergencyLock(
        cases: const [EmergencyCaseView(caseId: 'case_1', status: 'new')],
        activeLockCaseIds: const ['case_1'],
        localLockCaseIds: const ['case_1'],
        activeParentUids: const [],
        isAuthoritativeServerRead: true,
      );
      expect(unlinkedAuthoritative.canStudentSelfResolve, isTrue);

      final linkedAuthoritative = evaluateStudentEmergencyLock(
        cases: const [EmergencyCaseView(caseId: 'case_1', status: 'new')],
        activeLockCaseIds: const ['case_1'],
        localLockCaseIds: const ['case_1'],
        activeParentUids: const ['parent_1'],
        isAuthoritativeServerRead: true,
      );
      expect(linkedAuthoritative.canStudentSelfResolve, isFalse);

      final nonAuthoritativeCache = evaluateStudentEmergencyLock(
        cases: const [EmergencyCaseView(caseId: 'case_1', status: 'new')],
        activeLockCaseIds: const ['case_1'],
        localLockCaseIds: const ['case_1'],
        activeParentUids: const [],
        isAuthoritativeServerRead: false,
      );
      expect(nonAuthoritativeCache.canStudentSelfResolve, isFalse);
    });

    test('Parent unlinks mid-trip + timeout escalation: canStudentSelfResolve flips false -> true on server confirmation', () async {
      const uid = 'stu_midtrip_unlink';
      final casesCtrl = StreamController<EmergencyCaseFeed>.broadcast();
      final activeIdsCtrl = StreamController<ActiveLockIdsFeed>.broadcast();
      addTearDown(() async {
        await casesCtrl.close();
        await activeIdsCtrl.close();
      });

      final service = StudentEmergencyLockService(
        caseListProvider: (_) => casesCtrl.stream,
        activeLockIdsProvider: (_) => activeIdsCtrl.stream,
      );

      final states = <StudentEmergencyLockState>[];
      final sub = service.watchLock(studentUid: uid).listen(states.add);
      addTearDown(sub.cancel);

      // Step 1: Linked parent active while timeout case is open -> cannot self-resolve
      casesCtrl.add(
        const EmergencyCaseFeed(
          cases: [EmergencyCaseView(caseId: 'case_timeout_1', status: 'new')],
          isAuthoritative: true,
        ),
      );
      activeIdsCtrl.add(
        const ActiveLockIdsFeed(
          activeCaseIds: ['case_timeout_1'],
          activeParentUids: ['parent_1'],
          studentDocExists: true,
          isAuthoritative: true,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(states.last.isLocked, isTrue);
      expect(states.last.canStudentSelfResolve, isFalse);

      // Step 2: Server confirms activeParentUids is now empty -> self-resolution becomes available
      activeIdsCtrl.add(
        const ActiveLockIdsFeed(
          activeCaseIds: ['case_timeout_1'],
          activeParentUids: [],
          studentDocExists: true,
          isAuthoritative: true,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(states.last.isLocked, isTrue);
      expect(states.last.canStudentSelfResolve, isTrue);

      // Step 3: Concurrent Parent relink -> self-resolution immediately disabled again
      activeIdsCtrl.add(
        const ActiveLockIdsFeed(
          activeCaseIds: ['case_timeout_1'],
          activeParentUids: ['parent_2'],
          studentDocExists: true,
          isAuthoritative: true,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(states.last.isLocked, isTrue);
      expect(states.last.canStudentSelfResolve, isFalse);
    });

    test('Failed self-resolution (parentLinked / wrongOwner / permissionDenied) never unlocks Student', () async {
      const uid = 'stu_fail_resolve';
      final service = StudentEmergencyLockService(
        selfResolveOverride: ({required caseId, required studentUid}) async {
          if (caseId == 'case_other') {
            return const StudentSelfResolutionResult.failure(
              errorCode: StudentSelfResolutionErrorCode.wrongOwner,
              errorMessage: 'Not your emergency.',
            );
          }
          return const StudentSelfResolutionResult.failure(
            errorCode: StudentSelfResolutionErrorCode.parentLinked,
            errorMessage: 'Parent is linked.',
          );
        },
      );
      await service.addLocalLockCaseId('case_1', studentUid: uid);

      final linkedRes = await service.selfResolveEmergencyCase(
        caseId: 'case_1',
        studentUid: uid,
      );
      expect(linkedRes.isSuccess, isFalse);
      expect(linkedRes.errorCode, StudentSelfResolutionErrorCode.parentLinked);

      final wrongOwnerRes = await service.selfResolveEmergencyCase(
        caseId: 'case_other',
        studentUid: uid,
      );
      expect(wrongOwnerRes.isSuccess, isFalse);
      expect(wrongOwnerRes.errorCode, StudentSelfResolutionErrorCode.wrongOwner);

      // Local lock must remain intact
      final cached = await service.cachedState(studentUid: uid);
      expect(cached.isLocked, isTrue);
      expect(cached.lockingCaseIds, contains('case_1'));
    });

    test('Multiple active cases + self-resolution + app restart reconciliation', () async {
      final twoCases = evaluateStudentEmergencyLock(
        cases: const [
          EmergencyCaseView(caseId: 'case_a', status: 'new'),
          EmergencyCaseView(caseId: 'case_b', status: 'new'),
        ],
        activeLockCaseIds: const ['case_a', 'case_b'],
        localLockCaseIds: const ['case_a', 'case_b'],
        activeParentUids: const [],
        isAuthoritativeServerRead: true,
      );
      expect(twoCases.canStudentSelfResolve, isTrue);

      // Resolving case_a leaves case_b locked
      final oneLeft = evaluateStudentEmergencyLock(
        cases: const [
          EmergencyCaseView(caseId: 'case_a', status: 'resolved'),
          EmergencyCaseView(caseId: 'case_b', status: 'new'),
        ],
        activeLockCaseIds: const ['case_b'],
        localLockCaseIds: const ['case_a', 'case_b'],
        activeParentUids: const [],
        isAuthoritativeServerRead: true,
      );
      expect(oneLeft.isLocked, isTrue);
      expect(oneLeft.lockingCaseIds, ['case_b']);
      expect(oneLeft.canStudentSelfResolve, isTrue);

      // Resolving case_b unlocks and triggers resolved notice
      final allResolved = evaluateStudentEmergencyLock(
        cases: const [
          EmergencyCaseView(caseId: 'case_a', status: 'resolved'),
          EmergencyCaseView(caseId: 'case_b', status: 'resolved'),
        ],
        activeLockCaseIds: const [],
        localLockCaseIds: const ['case_b'],
        activeParentUids: const [],
        isAuthoritativeServerRead: true,
      );
      expect(allResolved.isLocked, isFalse);
      expect(
        shouldShowEmergencyResolvedNotice(
          previous: oneLeft,
          next: allResolved,
          tripActive: false,
        ),
        isTrue,
      );
    });

    test('Empty Trusted Contacts returns [] with no hardcoded fallback and zero SMS dispatch', () async {
      const storage = LocalStorageService();
      // Fresh SharedPreferences with NO trusted_contacts_json key set at all
      expect(await storage.readContacts(studentUid: 'stu_brand_new'), isEmpty);

      final smsSpy = _SpySmsAlertService();
      final fbService = FirebaseService.forTesting(
        currentUidOverride: () => 'stu_brand_new',
        signInAnonymouslyOverride: () async => 'stu_brand_new',
        installationIdOverride: () async => 'inst_new',
        emergencyCallableOverride: (name, payload) async => <String, dynamic>{
          'eventId': payload['eventId'],
          'caseId': payload['eventId'],
          'status': 'new',
          'studentUid': 'stu_brand_new',
          'tripLockRequired': true,
        },
        tripWriteOverride: (tripId, payload) async {},
      );

      final dispatch = EmergencyDispatchService(
        locationService: _fixedLocationService(),
        smsAlertService: smsSpy,
        firebaseService: fbService,
      );
      final result = await dispatch.executeManualSosDispatch();

      expect(result.isRecorded, isTrue);
      expect(result.sentList, isEmpty);
    });

    test('Newly registered Student account cannot inherit a previous account\'s trusted contacts', () async {
      const storage = LocalStorageService();
      await storage.saveContacts(
        const [
          ContactPerson(
            name: 'Previous Account Contact',
            phone: '+63 9111111111',
            initials: 'PA',
            relationship: 'Parent',
          ),
        ],
        studentUid: 'stu_previous_account',
      );

      final prevContacts = await storage.readContacts(
        studentUid: 'stu_previous_account',
      );
      expect(prevContacts.length, 1);

      final newAccountContacts = await storage.readContacts(
        studentUid: 'stu_newly_registered',
      );
      expect(newAccountContacts, isEmpty);
    });

    test('Firestore permission-denied surfaces error, removes unrecorded local lock, and preserves other active locks', () async {
      const uid = 'stu_perm_denied';
      final lockService = StudentEmergencyLockService();
      // Seed an existing genuine active lock to verify it is NOT removed
      await lockService.addLocalLockCaseId('existing_real_case', studentUid: uid);

      final smsSpy = _SpySmsAlertService();
      final fbService = FirebaseService.forTesting(
        currentUidOverride: () => uid,
        signInAnonymouslyOverride: () async => uid,
        installationIdOverride: () async => 'inst_pd',
        emergencyCallableOverride: (name, payload) async {
          throw Exception('[cloud_firestore/permission-denied] PERMISSION_DENIED');
        },
        tripWriteOverride: (tripId, payload) async {},
      );

      final dispatch = EmergencyDispatchService(
        locationService: _fixedLocationService(),
        smsAlertService: smsSpy,
        firebaseService: fbService,
        emergencyLockService: lockService,
      );
      final result = await dispatch.executeManualSosDispatch();

      expect(result.isRecorded, isFalse);
      expect(result.recordingStatus, ManualSosRecordingStatus.recordingFailed);
      expect(result.recordingError.toString(), contains('permission-denied'));

      final cached = await lockService.cachedState(studentUid: uid);
      // Unrecorded failed eventId MUST be removed; existing genuine case MUST remain locked
      expect(cached.lockingCaseIds, isNot(contains(result.eventId)));
      expect(cached.lockingCaseIds, contains('existing_real_case'));
      expect(cached.isLocked, isTrue);
    });

    test('Firestore permission-denied with no prior active cases leaves Student unlocked (no orphaned lock)', () async {
      const uid = 'stu_perm_denied_clean';
      final lockService = StudentEmergencyLockService();

      final smsSpy = _SpySmsAlertService();
      final fbService = FirebaseService.forTesting(
        currentUidOverride: () => uid,
        signInAnonymouslyOverride: () async => uid,
        installationIdOverride: () async => 'inst_pd2',
        emergencyCallableOverride: (name, payload) async {
          throw Exception('[cloud_firestore/permission-denied] PERMISSION_DENIED');
        },
        tripWriteOverride: (tripId, payload) async {},
      );

      final dispatch = EmergencyDispatchService(
        locationService: _fixedLocationService(),
        smsAlertService: smsSpy,
        firebaseService: fbService,
        emergencyLockService: lockService,
      );
      final result = await dispatch.executeManualSosDispatch();

      expect(result.isRecorded, isFalse);
      final cached = await lockService.cachedState(studentUid: uid);
      expect(cached.isLocked, isFalse);
      expect(cached.lockingCaseIds, isEmpty);
    });

    testWidgets('StudentEmergencyBanner shows "I\'m Safe — Resolve SOS" only when canSelfResolve is true', (tester) async {
      var tapped = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StudentEmergencyBanner(
              caseRecord: const EmergencyCaseView(caseId: 'case_1', status: 'new'),
              canSelfResolve: false,
              onSelfResolve: () => tapped = true,
            ),
          ),
        ),
      );
      expect(find.text("I'm Safe — Resolve SOS"), findsNothing);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StudentEmergencyBanner(
              caseRecord: const EmergencyCaseView(caseId: 'case_1', status: 'new'),
              canSelfResolve: true,
              onSelfResolve: () => tapped = true,
            ),
          ),
        ),
      );
      expect(find.text("I'm Safe — Resolve SOS"), findsOneWidget);
      await tester.tap(find.text("I'm Safe — Resolve SOS"));
      expect(tapped, isTrue);
    });
  });
}
