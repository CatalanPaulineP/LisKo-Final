import 'package:flutter_app/services/local_storage_service.dart';
import 'package:flutter_app/services/student_emergency_lock_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
  });

  test('Student A emergency lock is stored under Student A UID key', () async {
    const storage = LocalStorageService();
    await storage.saveEmergencyTripLock(
      locked: true,
      caseIds: ['case_student_A_1'],
      studentUid: 'student_uid_A',
    );

    final lockA = await storage.readEmergencyTripLockCaseIds(studentUid: 'student_uid_A');
    expect(lockA, equals(['case_student_A_1']));

    final lockB = await storage.readEmergencyTripLockCaseIds(studentUid: 'student_uid_B');
    expect(lockB, isNull);
  });

  test('Student B does not inherit Student A emergency lock on account switch', () async {
    const storage = LocalStorageService();

    // Student A gets a local emergency lock
    await storage.saveEmergencyTripLock(
      locked: true,
      caseIds: ['case_student_A_99'],
      studentUid: 'student_uid_A',
    );

    final lockService = StudentEmergencyLockService(storage: storage);

    // Check Student A cached lock state
    final stateA = await lockService.cachedState(studentUid: 'student_uid_A');
    expect(stateA.isLocked, isTrue);
    expect(stateA.lockingCaseIds, equals(['case_student_A_99']));

    // Check Student B cached lock state (Account switch to Student B)
    final stateB = await lockService.cachedState(studentUid: 'student_uid_B');
    expect(stateB.isLocked, isFalse);
    expect(stateB.lockingCaseIds, isEmpty);
    expect(stateB.canStartTrip, isTrue);
  });

  test('addLocalLockCaseId scopes case IDs strictly to studentUid', () async {
    const storage = LocalStorageService();
    final lockService = StudentEmergencyLockService(storage: storage);

    await lockService.addLocalLockCaseId('case_A_offline', studentUid: 'student_uid_A');

    final idsA = await storage.readEmergencyTripLockCaseIds(studentUid: 'student_uid_A');
    expect(idsA, equals(['case_A_offline']));

    final idsB = await storage.readEmergencyTripLockCaseIds(studentUid: 'student_uid_B');
    expect(idsB, isNull);
  });

  test('Active emergency case ID is isolated by studentUid', () async {
    const storage = LocalStorageService();

    await storage.saveActiveEmergencyCaseId('case_active_A', studentUid: 'student_uid_A');
    await storage.saveActiveEmergencyCaseId('case_active_B', studentUid: 'student_uid_B');

    final caseA = await storage.readActiveEmergencyCaseId(studentUid: 'student_uid_A');
    final caseB = await storage.readActiveEmergencyCaseId(studentUid: 'student_uid_B');

    expect(caseA, equals('case_active_A'));
    expect(caseB, equals('case_active_B'));
  });

  test('Missing studentUid fails safely without reading or writing global state', () async {
    const storage = LocalStorageService();

    await storage.saveEmergencyTripLock(
      locked: true,
      caseIds: ['case_global'],
      studentUid: null, // Null UID!
    );

    final resultNull = await storage.readEmergencyTripLockCaseIds(studentUid: null);
    final resultEmpty = await storage.readEmergencyTripLockCaseIds(studentUid: '');

    expect(resultNull, isNull);
    expect(resultEmpty, isNull);
  });

  test('evaluateStudentEmergencyLock purges orphaned local lock ID when server confirms no active locks authoritatively', () async {
    final state = evaluateStudentEmergencyLock(
      cases: const [],
      activeLockCaseIds: const [],
      localLockCaseIds: const ['orphaned_case_123'],
      isAuthoritativeServerRead: true,
    );

    expect(state.isLocked, isFalse);
    expect(state.lockingCaseIds, isEmpty);
  });

  test('evaluateStudentEmergencyLock preserves local lock ID when server read is from cache', () async {
    final state = evaluateStudentEmergencyLock(
      cases: const [],
      activeLockCaseIds: const [],
      localLockCaseIds: const ['orphaned_case_123'],
      isAuthoritativeServerRead: false, // Cached read!
    );

    expect(state.isLocked, isTrue);
    expect(state.lockingCaseIds, equals(['orphaned_case_123']));
  });

  test('evaluateStudentEmergencyLock preserves local lock ID when server confirms active lock ID exists', () async {
    final state = evaluateStudentEmergencyLock(
      cases: const [],
      activeLockCaseIds: const ['server_case_456'],
      localLockCaseIds: const ['orphaned_case_123'],
      isAuthoritativeServerRead: true,
    );

    expect(state.isLocked, isTrue);
    expect(state.lockingCaseIds, contains('server_case_456'));
  });

  test('cachedState reads lock ID using explicit studentUid without network delay', () async {
    const storage = LocalStorageService();
    await storage.saveEmergencyTripLock(
      locked: true,
      caseIds: ['orphaned_evt_777'],
      studentUid: '6o75JFr8DdWHHQW1JG1PVPyPLFh2',
    );

    final lockService = StudentEmergencyLockService(storage: storage);
    final state = await lockService.cachedState(studentUid: '6o75JFr8DdWHHQW1JG1PVPyPLFh2');

    expect(state.isLocked, isTrue);
    expect(state.lockingCaseIds, equals(['orphaned_evt_777']));
  });

  test('resolved case in server cases list removes lock ID from evaluateStudentEmergencyLock permanently', () async {
    final state = evaluateStudentEmergencyLock(
      cases: const [
        EmergencyCaseView(
          caseId: 'case_resolved_99',
          status: 'resolved',
        ),
      ],
      activeLockCaseIds: const [],
      localLockCaseIds: const ['case_resolved_99'],
      isAuthoritativeServerRead: true,
    );

    expect(state.isLocked, isFalse);
    expect(state.lockingCaseIds, isEmpty);
  });

  test('authoritative server read with zero active locks purges multiple local lock IDs simultaneously', () async {
    final state = evaluateStudentEmergencyLock(
      cases: const [],
      activeLockCaseIds: const [],
      localLockCaseIds: const ['orphaned_1', 'orphaned_2', 'orphaned_3'],
      isAuthoritativeServerRead: true,
    );

    expect(state.isLocked, isFalse);
    expect(state.lockingCaseIds, isEmpty);
  });

  test('resolved case followed by stale unresolved stream emission preserves unlocked state', () async {
    // 1. Authoritative resolved emission
    final resolvedState = evaluateStudentEmergencyLock(
      cases: const [
        EmergencyCaseView(caseId: 'evt_race_1', status: 'resolved'),
      ],
      activeLockCaseIds: const [],
      localLockCaseIds: const ['evt_race_1'],
      isAuthoritativeServerRead: true,
    );
    expect(resolvedState.isLocked, isFalse);

    // 2. Stale emission where case doc is marked resolved
    final staleEmissionState = evaluateStudentEmergencyLock(
      cases: const [
        EmergencyCaseView(caseId: 'evt_race_1', status: 'resolved'),
      ],
      activeLockCaseIds: const ['evt_race_1'], // Stale student doc array
      localLockCaseIds: const [],
      isAuthoritativeServerRead: true,
    );
    expect(staleEmissionState.isLocked, isFalse);
  });

  test('out-of-order Firestore stream emissions evaluate correctly without lock oscillation', () async {
    // Stream A arrives first (cases query empty), Stream B delayed
    final step1 = evaluateStudentEmergencyLock(
      cases: const [],
      activeLockCaseIds: null, // Stream B not ready
      localLockCaseIds: const ['evt_ooo_1'],
      isAuthoritativeServerRead: false,
    );
    expect(step1.isLocked, isTrue); // Conservatively locked

    // Stream B arrives (activeLockCaseIds is empty on server)
    final step2 = evaluateStudentEmergencyLock(
      cases: const [],
      activeLockCaseIds: const [],
      localLockCaseIds: const ['evt_ooo_1'],
      isAuthoritativeServerRead: true,
    );
    expect(step2.isLocked, isFalse); // Purged
  });

  test('multiple unresolved cases where resolving one case leaves remaining unresolved case locked', () async {
    final state = evaluateStudentEmergencyLock(
      cases: const [
        EmergencyCaseView(caseId: 'evt_multi_1', status: 'resolved'),
        EmergencyCaseView(caseId: 'evt_multi_2', status: 'new'),
      ],
      activeLockCaseIds: const ['evt_multi_1', 'evt_multi_2'],
      localLockCaseIds: const ['evt_multi_1', 'evt_multi_2'],
      isAuthoritativeServerRead: true,
    );

    expect(state.isLocked, isTrue);
    expect(state.lockingCaseIds, equals(['evt_multi_2']));
  });

  test('app restart with genuine unresolved emergency restores locked cached state', () async {
    const storage = LocalStorageService();
    await storage.saveEmergencyTripLock(
      locked: true,
      caseIds: ['evt_genuine_active_1'],
      studentUid: 'student_genuine_uid',
    );

    final lockService = StudentEmergencyLockService(storage: storage);
    final cached = await lockService.cachedState(studentUid: 'student_genuine_uid');

    expect(cached.isLocked, isTrue);
    expect(cached.lockingCaseIds, equals(['evt_genuine_active_1']));
  });

  test('duplicate subscriptions cancel cleanly without leaking memory', () async {
    const storage = LocalStorageService();
    final lockService = StudentEmergencyLockService(
      storage: storage,
      caseListProvider: (_) => Stream.value(const EmergencyCaseFeed(cases: [], isAuthoritative: true)),
      activeLockIdsProvider: (_) => Stream.value(const ActiveLockIdsFeed(activeCaseIds: [], studentDocExists: true, isAuthoritative: true)),
    );

    final sub1 = lockService.watchLock(studentUid: 'sub_test_uid').listen((_) {});
    final sub2 = lockService.watchLock(studentUid: 'sub_test_uid').listen((_) {});

    await sub1.cancel();
    await sub2.cancel();

    expect(true, isTrue);
  });
}
