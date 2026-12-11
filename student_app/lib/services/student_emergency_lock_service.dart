// ==============================================================================
// LisKo Mobile Safety Application - Student Emergency Trip Lock
// File: lib/services/student_emergency_lock_service.dart
//
// Role & Architectural Context:
// Blocks Student trip creation and trip start while at least one emergency
// CASE remains unresolved. Follows the existing data model:
// - `emergency_cases/{caseId}` carries the case lifecycle status
//   (new | seen | acknowledged | resolved). The CASE is the authoritative
//   lockable record; the immutable `emergency_events` doc is NOT consulted.
// - `students/{uid}.activeEmergencyCaseIds` is the redundant lock array the
//   trusted backend maintains (added on recording, removed on resolution).
//
// Lock semantics:
// - A case locks trips while `status != 'resolved'` and it has not explicitly
//   opted out (`tripLockRequired == false` cases never lock).
// - Any id still present in `activeEmergencyCaseIds` whose case doc is not
//   resolved also locks (safety-first: ids without a readable case doc are
//   treated as unresolved).
// - Multiple active cases are supported: the lock releases only when BOTH
//   sources are empty, so resolving one case never unlocks while others
//   remain.
//
// Reconciliation & Orphaned Local Lock Handling:
// - Every computed state is persisted to [LocalStorageService] so the lock is
//   restored immediately after app restart, even before any network data
//   arrives.
// - If the server authoritatively confirms that the Student profile exists,
//   `activeEmergencyCaseIds` is empty, the `emergency_cases` query completed
//   successfully, and a local case ID has no corresponding server case document,
//   that confirmed orphaned local ID is safely purged.
// - Firestore snapshot streams are error-tolerant: transport errors keep the
//   last computed state (and the persisted cache) until the listener
//   reconnects and re-emits, so offline/reconnect cycles or query errors
//   never spuriously unlock the student.
// ==============================================================================
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../models/student_parent_response_record.dart';
import 'firebase_service.dart';
import 'local_storage_service.dart';

/// Read-only projection of an `emergency_cases` document.
@immutable
class EmergencyCaseView {
  const EmergencyCaseView({
    required this.caseId,
    required this.status,
    this.tripLockRequired,
    this.triggeredAt,
    this.seenAt,
    this.acknowledgedAt,
    this.resolvedAt,
    this.updatedAt,
  });

  factory EmergencyCaseView.fromDoc(String docId, Map<String, dynamic>? data) {
    return EmergencyCaseView(
      caseId: docId,
      status: (data?['status'] as String? ?? 'new').trim().toLowerCase(),
      tripLockRequired: data?['tripLockRequired'] as bool?,
      triggeredAt: _parseDateTime(data?['triggeredAt']),
      seenAt: _parseDateTime(data?['seenAt']),
      acknowledgedAt: _parseDateTime(data?['acknowledgedAt']),
      resolvedAt: _parseDateTime(data?['resolvedAt']),
      updatedAt: _parseDateTime(data?['updatedAt']),
    );
  }

  final String caseId;

  /// Lifecycle status: new | seen | acknowledged | resolved.
  final String status;

  /// Whether this case participates in the trip lock. Cases recorded without
  /// an active parent snapshot carry `tripLockRequired == false` and never
  /// lock (nothing could ever resolve them).
  final bool? tripLockRequired;

  final DateTime? triggeredAt;
  final DateTime? seenAt;
  final DateTime? acknowledgedAt;
  final DateTime? resolvedAt;
  final DateTime? updatedAt;

  bool get isUnresolved => status != 'resolved';

  /// An unresolved case locks only when it has not explicitly opted out.
  bool get isLocking => isUnresolved && tripLockRequired != false;
}

/// Immutable feed snapshot for `emergency_cases`.
@immutable
class EmergencyCaseFeed {
  const EmergencyCaseFeed({required this.cases, this.isAuthoritative = false});

  final List<EmergencyCaseView> cases;
  final bool isAuthoritative;
}

/// Immutable feed snapshot for `students/{uid}` lock ids.
@immutable
class ActiveLockIdsFeed {
  const ActiveLockIdsFeed({
    required this.activeCaseIds,
    required this.studentDocExists,
    this.isAuthoritative = false,
  });

  final List<String>? activeCaseIds;
  final bool studentDocExists;
  final bool isAuthoritative;
}

/// Immutable snapshot of the Student trip-lock evaluation.
@immutable
class StudentEmergencyLockState {
  const StudentEmergencyLockState._({
    required this.isLocked,
    required this.lockingCaseIds,
    required this.fromCache,
    this.activeCases = const [],
  });

  /// Unlocked state used before any data is available.
  static const StudentEmergencyLockState unlocked = StudentEmergencyLockState._(
    isLocked: false,
    lockingCaseIds: [],
    fromCache: true,
    activeCases: [],
  );

  final bool isLocked;

  /// Case ids currently enforcing the lock (unresolved cases plus any stale
  /// lock ids from the student doc that are not confirmed resolved).
  final List<String> lockingCaseIds;

  /// Detailed case projections for active unresolved cases matching lockingCaseIds.
  final List<EmergencyCaseView> activeCases;

  /// True when the state was restored from local persistence rather than a
  /// fresh Firestore emission.
  final bool fromCache;

  bool get canStartTrip => !isLocked;

  int get lockingCaseCount => lockingCaseIds.length;

  /// Primary active emergency case view for UI banner.
  EmergencyCaseView? get primaryActiveCase =>
      activeCases.isNotEmpty ? activeCases.first : null;

  String get studentMessage =>
      'A new trip cannot be started yet. You still have '
      '${lockingCaseCount == 1 ? 'an unresolved emergency' : '$lockingCaseCount unresolved emergencies'}. '
      'Your parent or guardian must resolve the emergency before you can set up or start another trip.';
}

/// Pure evaluation of the lock from both data sources.
StudentEmergencyLockState evaluateStudentEmergencyLock({
  required List<EmergencyCaseView> cases,
  required List<String>? activeLockCaseIds,
  List<String>? localLockCaseIds,
  bool fromCache = false,
  bool isAuthoritativeServerRead = false,
}) {
  final resolvedIds = <String>{
    for (final c in cases)
      if (c.isUnresolved == false) c.caseId,
  };
  final knownCaseIdsOnServer = <String>{for (final c in cases) c.caseId};

  final lockingIds = <String>{};

  // 1. Unresolved emergency cases from server
  for (final c in cases) {
    if (c.isLocking) lockingIds.add(c.caseId);
  }

  // 2. Redundant student-doc lock array: any id not confirmed resolved locks.
  for (final id in activeLockCaseIds ?? const <String>[]) {
    final trimmed = id.trim();
    if (trimmed.isEmpty) continue;
    if (resolvedIds.contains(trimmed)) continue;
    lockingIds.add(trimmed);
  }

  // 3. Local lock array:
  final bool serverConfirmsNoActiveLocks =
      isAuthoritativeServerRead &&
      activeLockCaseIds != null &&
      activeLockCaseIds.isEmpty;

  for (final id in localLockCaseIds ?? const <String>[]) {
    final trimmed = id.trim();
    if (trimmed.isEmpty) continue;
    if (resolvedIds.contains(trimmed)) continue;

    final bool isKnownOnServer = knownCaseIdsOnServer.contains(trimmed);
    if (serverConfirmsNoActiveLocks && !isKnownOnServer) {
      // Confirmed orphaned local ID! Purge it (do NOT add to lockingIds).
      continue;
    }

    lockingIds.add(trimmed);
  }

  final activeCaseList = <EmergencyCaseView>[];
  for (final c in cases) {
    if (lockingIds.contains(c.caseId)) {
      activeCaseList.add(c);
    }
  }

  return StudentEmergencyLockState._(
    isLocked: lockingIds.isNotEmpty,
    lockingCaseIds: lockingIds.toList(growable: false),
    activeCases: List.unmodifiable(activeCaseList),
    fromCache: fromCache,
  );
}

/// Provider contract for the student's emergency case feed.
typedef EmergencyCaseListProvider =
    Stream<EmergencyCaseFeed> Function(String studentUid);

/// Provider contract for the student doc's activeEmergencyCaseIds array.
typedef ActiveEmergencyLockIdsProvider =
    Stream<ActiveLockIdsFeed> Function(String studentUid);

/// Watches and persists the Student emergency trip lock.
class StudentEmergencyLockService {
  StudentEmergencyLockService({
    EmergencyCaseListProvider? caseListProvider,
    ActiveEmergencyLockIdsProvider? activeLockIdsProvider,
    LocalStorageService? storage,
  }) : _caseListProvider = caseListProvider ?? _defaultCaseListProvider,
       _activeLockIdsProvider =
           activeLockIdsProvider ?? _defaultActiveLockIdsProvider,
       _storage = storage ?? const LocalStorageService();

  final EmergencyCaseListProvider _caseListProvider;
  final ActiveEmergencyLockIdsProvider _activeLockIdsProvider;
  final LocalStorageService _storage;

  static final StreamController<List<String>> _localLockController =
      StreamController<List<String>>.broadcast();

  static Stream<EmergencyCaseFeed> _defaultCaseListProvider(String studentUid) {
    final firestore = FirebaseFirestore.instance;
    return firestore
        .collection('emergency_cases')
        .where('studentUid', isEqualTo: studentUid)
        .snapshots()
        .map(
          (snapshot) => EmergencyCaseFeed(
            cases: snapshot.docs
                .map((doc) => EmergencyCaseView.fromDoc(doc.id, doc.data()))
                .toList(growable: false),
            isAuthoritative: !snapshot.metadata.isFromCache,
          ),
        );
  }

  static Stream<ActiveLockIdsFeed> _defaultActiveLockIdsProvider(
    String studentUid,
  ) {
    final firestore = FirebaseFirestore.instance;
    return firestore.collection('students').doc(studentUid).snapshots().map((
      snapshot,
    ) {
      if (!snapshot.exists) {
        return const ActiveLockIdsFeed(
          activeCaseIds: null,
          studentDocExists: false,
          isAuthoritative: false,
        );
      }
      final raw = snapshot.data()?['activeEmergencyCaseIds'];
      final ids = raw is List
          ? raw.whereType<String>().toList(growable: false)
          : const <String>[];
      return ActiveLockIdsFeed(
        activeCaseIds: ids,
        studentDocExists: true,
        isAuthoritative: !snapshot.metadata.isFromCache,
      );
    });
  }

  /// Restores the lock immediately from local persistence (app restart).
  Future<StudentEmergencyLockState> cachedState() async {
    try {
      final ids = await _storage.readEmergencyTripLockCaseIds();
      if (ids == null) return StudentEmergencyLockState.unlocked;
      if (ids.isEmpty) {
        return const StudentEmergencyLockState._(
          isLocked: false,
          lockingCaseIds: [],
          fromCache: true,
        );
      }
      return StudentEmergencyLockState._(
        isLocked: true,
        lockingCaseIds: ids,
        fromCache: true,
      );
    } catch (e) {
      debugPrint('[EmergencyLock] cachedState error: $e');
      return StudentEmergencyLockState.unlocked;
    }
  }

  Stream<List<String>> _localLockStream() async* {
    final initial =
        await _storage.readEmergencyTripLockCaseIds() ?? const <String>[];
    yield initial;
    yield* _localLockController.stream;
  }

  /// Live lock stream for the signed-in student. Transport errors keep the
  /// last emitted state; Firestore snapshots auto-resubscribe on reconnect.
  Stream<StudentEmergencyLockState> watchLock({required String studentUid}) {
    final cases = _caseListProvider(studentUid).handleError((Object e) {
      debugPrint('[EmergencyLock] case stream error (keeping last state): $e');
    });
    final activeIds = _activeLockIdsProvider(studentUid).handleError((
      Object e,
    ) {
      debugPrint(
        '[EmergencyLock] student doc stream error (keeping last state): $e',
      );
    });
    final localIds = _localLockStream().handleError((Object e) {
      debugPrint('[EmergencyLock] local lock stream error: $e');
    });

    return _combineLatest3<EmergencyCaseFeed, ActiveLockIdsFeed, List<String>>(
      streamA: cases,
      streamB: activeIds,
      streamC: localIds,
    ).asyncMap((triple) async {
      final caseFeed = triple.$1;
      final lockFeed = triple.$2;
      final localCaseIds = triple.$3;

      final bool isAuthoritative =
          caseFeed.isAuthoritative &&
          lockFeed.isAuthoritative &&
          lockFeed.studentDocExists;

      final state = evaluateStudentEmergencyLock(
        cases: caseFeed.cases,
        activeLockCaseIds: lockFeed.activeCaseIds,
        localLockCaseIds: localCaseIds,
        isAuthoritativeServerRead: isAuthoritative,
      );
      await _persist(state);
      return state;
    });
  }

  Stream<(A, B, C)> _combineLatest3<A, B, C>({
    required Stream<A> streamA,
    required Stream<B> streamB,
    required Stream<C> streamC,
  }) {
    late StreamController<(A, B, C)> controller;
    StreamSubscription<A>? subA;
    StreamSubscription<B>? subB;
    StreamSubscription<C>? subC;

    A? lastA;
    B? lastB;
    C? lastC;
    bool hasA = false;
    bool hasB = false;
    bool hasC = false;

    void emitIfReady() {
      if (hasA && hasB && hasC && !controller.isClosed) {
        controller.add((lastA as A, lastB as B, lastC as C));
      }
    }

    controller = StreamController<(A, B, C)>.broadcast(
      onListen: () {
        subA = streamA.listen((a) {
          lastA = a;
          hasA = true;
          emitIfReady();
        }, onError: (Object e, StackTrace st) => controller.addError(e, st));
        subB = streamB.listen((b) {
          lastB = b;
          hasB = true;
          emitIfReady();
        }, onError: (Object e, StackTrace st) => controller.addError(e, st));
        subC = streamC.listen((c) {
          lastC = c;
          hasC = true;
          emitIfReady();
        }, onError: (Object e, StackTrace st) => controller.addError(e, st));
      },
      onCancel: () {
        subA?.cancel();
        subB?.cancel();
        subC?.cancel();
      },
    );

    return controller.stream;
  }

  /// Convenience wiring for callers that resolve the uid via the existing
  /// anonymous auth path. Emits nothing when the uid cannot be resolved.
  Stream<StudentEmergencyLockState> watchLockForCurrentUser() async* {
    final uid = await FirebaseService().ensureAnonymousAuth(
      timeout: const Duration(seconds: 5),
    );
    if (uid == null || uid.isEmpty) return;
    yield* watchLock(studentUid: uid);
  }

  /// Immediate enforcement check used by trip-creation / trip-start entry
  /// points. Combines the persisted cache with (when reachable) a one-shot
  /// fresh read, so an offline device still enforces the last known lock.
  Future<StudentEmergencyLockState> currentLock({String? studentUid}) async {
    final cached = await cachedState();
    if (studentUid == null || studentUid.isEmpty) return cached;
    try {
      final firestore = FirebaseFirestore.instance;
      final caseQuery = await firestore
          .collection('emergency_cases')
          .where('studentUid', isEqualTo: studentUid)
          .get(const GetOptions(source: Source.serverAndCache))
          .timeout(const Duration(seconds: 5));
      final docSnap = await firestore
          .collection('students')
          .doc(studentUid)
          .get(const GetOptions(source: Source.serverAndCache))
          .timeout(const Duration(seconds: 5));

      final bool isAuthoritative =
          !caseQuery.metadata.isFromCache &&
          !docSnap.metadata.isFromCache &&
          docSnap.exists;

      final rawActive = docSnap.data()?['activeEmergencyCaseIds'];
      final activeIds = docSnap.exists
          ? (rawActive is List
                ? rawActive.whereType<String>().toList(growable: false)
                : const <String>[])
          : null;

      final state = evaluateStudentEmergencyLock(
        cases: caseQuery.docs
            .map((doc) => EmergencyCaseView.fromDoc(doc.id, doc.data()))
            .toList(growable: false),
        activeLockCaseIds: activeIds,
        localLockCaseIds: cached.lockingCaseIds,
        isAuthoritativeServerRead: isAuthoritative,
      );
      await _persist(state);
      return state;
    } catch (e) {
      debugPrint('[EmergencyLock] currentLock offline, using cache: $e');
      return cached;
    }
  }

  Future<void> _persist(StudentEmergencyLockState state) async {
    try {
      await _storage.saveEmergencyTripLock(
        locked: state.isLocked,
        caseIds: state.lockingCaseIds,
      );
    } catch (e) {
      debugPrint('[EmergencyLock] persist error: $e');
    }
  }

  /// Adds a locally-known case id (e.g. an emergency recorded while offline)
  /// so the lock engages immediately without waiting for Firestore.
  Future<void> addLocalLockCaseId(String caseId) async {
    final id = caseId.trim();
    if (id.isEmpty) return;
    try {
      final current =
          await _storage.readEmergencyTripLockCaseIds() ?? const <String>[];
      if (current.contains(id)) {
        _localLockController.add(current);
        return;
      }
      final next = [...current, id];
      await _storage.saveEmergencyTripLock(locked: true, caseIds: next);
      _localLockController.add(next);
    } catch (e) {
      debugPrint('[EmergencyLock] addLocalLockCaseId error: $e');
    }
  }

  /// Watches real-time Parent Quick Responses under `emergency_cases/{caseId}/responses`.
  static Stream<List<StudentParentResponseRecord>> watchCaseResponses(
    String caseId,
  ) {
    final trimmedId = caseId.trim();
    if (trimmedId.isEmpty) return Stream.value(const []);

    final firestore = FirebaseFirestore.instance;
    return firestore
        .collection('emergency_cases')
        .doc(trimmedId)
        .collection('responses')
        .orderBy('createdAt', descending: true)
        .snapshots()
        .map(
          (snap) => snap.docs
              .map(
                (d) => StudentParentResponseRecord.tryFromMap(
                  d.data(),
                  id: d.id,
                ),
              )
              .whereType<StudentParentResponseRecord>()
              .toList(growable: false),
        );
  }
}

DateTime? _parseDateTime(dynamic raw) {
  if (raw == null) return null;
  if (raw is Timestamp) return raw.toDate();
  if (raw is DateTime) return raw;
  if (raw is int) return DateTime.fromMillisecondsSinceEpoch(raw);
  if (raw is String) return DateTime.tryParse(raw);
  return null;
}
