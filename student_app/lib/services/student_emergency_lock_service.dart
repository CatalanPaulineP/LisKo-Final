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
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart' show Firebase;
import 'package:flutter/widgets.dart' show WidgetsBinding;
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
    this.emergencyType,
    this.repeatCount,
    this.tripLockRequired,
    this.triggeredAt,
    this.seenAt,
    this.seenByParentUid,
    this.acknowledgedAt,
    this.acknowledgedByParentUid,
    this.resolvedAt,
    this.resolvedByParentUid,
    this.resolvedByStudentUid,
    this.updatedAt,
  });

  static String? _parseNonEmptyString(dynamic raw) {
    if (raw is! String) return null;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  factory EmergencyCaseView.fromDoc(String docId, Map<String, dynamic>? data) {
    final rawType = (data?['emergencyType'] as String?)?.trim();
    final rawRepeat = data?['repeatCount'];
    final int? repeatCount = rawRepeat is int
        ? rawRepeat
        : (rawRepeat is num ? rawRepeat.toInt() : null);
    return EmergencyCaseView(
      caseId: docId,
      status: (data?['status'] as String? ?? 'new').trim().toLowerCase(),
      emergencyType: (rawType != null && rawType.isNotEmpty) ? rawType : null,
      repeatCount: repeatCount,
      tripLockRequired: data?['tripLockRequired'] as bool?,
      triggeredAt: _parseDateTime(data?['triggeredAt']),
      seenAt: _parseDateTime(data?['seenAt']),
      seenByParentUid: _parseNonEmptyString(data?['seenByParentUid']),
      acknowledgedAt: _parseDateTime(data?['acknowledgedAt']),
      acknowledgedByParentUid: _parseNonEmptyString(
        data?['acknowledgedByParentUid'],
      ),
      resolvedAt: _parseDateTime(data?['resolvedAt']),
      resolvedByParentUid: _parseNonEmptyString(data?['resolvedByParentUid']),
      resolvedByStudentUid: _parseNonEmptyString(
        data?['resolvedByStudentUid'],
      ),
      updatedAt: _parseDateTime(data?['updatedAt']),
    );
  }

  final String caseId;

  /// Lifecycle status: new | seen | acknowledged | resolved.
  final String status;

  /// Optional emergency type recorded on the case (e.g. 'SOS', 'TIMEOUT_ESCALATION').
  final String? emergencyType;

  /// Optional repeat count recorded on the case.
  final int? repeatCount;

  /// Whether this case participates in the trip lock. Cases recorded without
  /// an active parent snapshot carry `tripLockRequired == false` and never
  /// lock (nothing could ever resolve them).
  final bool? tripLockRequired;

  final DateTime? triggeredAt;
  final DateTime? seenAt;
  final String? seenByParentUid;
  final DateTime? acknowledgedAt;
  final String? acknowledgedByParentUid;
  final DateTime? resolvedAt;
  final String? resolvedByParentUid;
  final String? resolvedByStudentUid;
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

/// Immutable feed snapshot for `students/{uid}` lock ids and active parent UIDs.
@immutable
class ActiveLockIdsFeed {
  const ActiveLockIdsFeed({
    required this.activeCaseIds,
    required this.studentDocExists,
    this.activeParentUids,
    this.isAuthoritative = false,
  });

  final List<String>? activeCaseIds;
  final List<String>? activeParentUids;
  final bool studentDocExists;
  final bool isAuthoritative;
}

/// Error codes for Student self-resolution when no active Parent is linked.
enum StudentSelfResolutionErrorCode {
  unauthenticated,
  invalidCaseId,
  notFound,
  wrongOwner,
  parentLinked,
  permissionDenied,
  unavailable,
  timeout,
  unknown,
}

/// Outcome of a Student self-resolution attempt.
@immutable
class StudentSelfResolutionResult {
  const StudentSelfResolutionResult._({
    required this.isSuccess,
    this.caseId,
    this.alreadyResolved = false,
    this.errorCode,
    this.errorMessage,
  });

  const StudentSelfResolutionResult.success({
    required String caseId,
    bool alreadyResolved = false,
  }) : this._(
         isSuccess: true,
         caseId: caseId,
         alreadyResolved: alreadyResolved,
       );

  const StudentSelfResolutionResult.failure({
    required StudentSelfResolutionErrorCode errorCode,
    required String errorMessage,
  }) : this._(
         isSuccess: false,
         errorCode: errorCode,
         errorMessage: errorMessage,
       );

  final bool isSuccess;
  final String? caseId;
  final bool alreadyResolved;
  final StudentSelfResolutionErrorCode? errorCode;
  final String? errorMessage;
}

/// Immutable snapshot of the Student trip-lock evaluation.
@immutable
class StudentEmergencyLockState {
  const StudentEmergencyLockState._({
    required this.isLocked,
    required this.lockingCaseIds,
    required this.fromCache,
    this.activeCases = const [],
    this.resolvedCases = const [],
    this.resolvedCaseIds = const <String>{},
    this.isAuthoritativeServerRead = false,
    this.hasActiveParentLink,
  });

  /// Unlocked state used before any data is available.
  static const StudentEmergencyLockState unlocked = StudentEmergencyLockState._(
    isLocked: false,
    lockingCaseIds: [],
    fromCache: true,
    activeCases: [],
    resolvedCases: [],
    resolvedCaseIds: <String>{},
    isAuthoritativeServerRead: false,
    hasActiveParentLink: null,
  );

  final bool isLocked;

  /// Case ids currently enforcing the lock (unresolved cases plus any stale
  /// lock ids from the student doc that are not confirmed resolved).
  final List<String> lockingCaseIds;

  /// Detailed case projections for active unresolved cases matching lockingCaseIds.
  final List<EmergencyCaseView> activeCases;

  /// Detailed case projections for resolved cases observed in the feed.
  final List<EmergencyCaseView> resolvedCases;

  /// Case ids explicitly confirmed `status == 'resolved'` in the evaluated
  /// `emergency_cases` snapshot.
  final Set<String> resolvedCaseIds;

  /// True when this state was computed from authoritative (non-cached) server
  /// snapshots of both `emergency_cases` and `students/{uid}`.
  final bool isAuthoritativeServerRead;

  /// Server-confirmed active Parent link state from `students/{uid}.activeParentUids`:
  /// - `true` when at least one active Parent UID is present.
  /// - `false` when `activeParentUids` is confirmed empty.
  /// - `null` when unknown / cached / unverified.
  final bool? hasActiveParentLink;

  /// True when the Student is currently locked, the server authoritatively
  /// confirmed zero active Parents, and at least one locking case ID exists.
  bool get canStudentSelfResolve =>
      isLocked &&
      isAuthoritativeServerRead &&
      hasActiveParentLink == false &&
      lockingCaseIds.isNotEmpty;

  /// True when the state was restored from local persistence rather than a
  /// fresh Firestore emission.
  final bool fromCache;

  bool get canStartTrip => !isLocked;

  int get lockingCaseCount => lockingCaseIds.length;

  /// Primary active emergency case view for UI banner.
  EmergencyCaseView? get primaryActiveCase =>
      activeCases.isNotEmpty ? activeCases.first : null;

  /// Looks up a case projection by [caseId] across active and resolved cases.
  EmergencyCaseView? findCaseById(String? caseId) {
    final trimmed = caseId?.trim() ?? '';
    if (trimmed.isEmpty) return primaryActiveCase;
    for (final c in activeCases) {
      if (c.caseId == trimmed) return c;
    }
    for (final c in resolvedCases) {
      if (c.caseId == trimmed) return c;
    }
    return null;
  }

  String get studentMessage =>
      'A new trip cannot be started yet. You still have '
      '${lockingCaseCount == 1 ? 'an unresolved emergency' : '$lockingCaseCount unresolved emergencies'}. '
      'Your parent or guardian must resolve the emergency before you can set up or start another trip.';
}

/// Returns `true` when a Firestore SOS recording error is a permanent
/// non-retryable rejection (the server definitively did NOT persist the case).
bool isPermanentEmergencyRecordingError(Object? error) {
  if (error == null) return false;
  if (error is FirebaseException) {
    return const {
      'permission-denied',
      'invalid-argument',
      'failed-precondition',
      'unauthenticated',
    }.contains(error.code.trim().toLowerCase());
  }
  final msg = error.toString().toLowerCase();
  return msg.contains('permission-denied') ||
      msg.contains('invalid-argument') ||
      msg.contains('failed-precondition') ||
      msg.contains('unauthenticated');
}

/// Returns `true` ONLY when transitioning from locked -> unlocked based on an
/// authoritative server read that explicitly confirms at least one previously
/// locking emergency case has `status == 'resolved'`.
///
/// Prevents transient unlock flickers, stale snapshots, or orphan-lock cleanups
/// of failed/unrecorded SOS events from falsely telling the Student that their
/// emergency was resolved.
bool shouldShowEmergencyResolvedNotice({
  required StudentEmergencyLockState previous,
  required StudentEmergencyLockState next,
  required bool tripActive,
}) {
  if (!previous.isLocked || next.isLocked || tripActive) return false;
  if (!next.isAuthoritativeServerRead) return false;
  return previous.lockingCaseIds.any(next.resolvedCaseIds.contains);
}

/// Pure evaluation of the lock from both data sources.
StudentEmergencyLockState evaluateStudentEmergencyLock({
  required List<EmergencyCaseView> cases,
  required List<String>? activeLockCaseIds,
  List<String>? localLockCaseIds,
  List<String>? activeParentUids,
  Set<String> inFlightCaseIds = const <String>{},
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
    final bool isInFlight = inFlightCaseIds.contains(trimmed);
    if (serverConfirmsNoActiveLocks && !isKnownOnServer && !isInFlight) {
      // Confirmed orphaned local ID (and NOT currently in-flight)! Purge it.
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

  final bool? hasActiveParentLink =
      (isAuthoritativeServerRead && activeParentUids != null)
      ? activeParentUids.any((id) => id.trim().isNotEmpty)
      : null;

  return StudentEmergencyLockState._(
    isLocked: lockingIds.isNotEmpty,
    lockingCaseIds: lockingIds.toList(growable: false),
    activeCases: List.unmodifiable(activeCaseList),
    resolvedCases: List.unmodifiable(<EmergencyCaseView>[
      for (final c in cases)
        if (!c.isUnresolved) c,
    ]),
    resolvedCaseIds: Set<String>.unmodifiable(resolvedIds),
    isAuthoritativeServerRead: isAuthoritativeServerRead,
    hasActiveParentLink: hasActiveParentLink,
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
    Future<StudentSelfResolutionResult> Function({
      required String caseId,
      required String studentUid,
    })?
    selfResolveOverride,
  }) : _caseListProvider = caseListProvider ?? _defaultCaseListProvider,
       _activeLockIdsProvider =
           activeLockIdsProvider ?? _defaultActiveLockIdsProvider,
       _storage = storage ?? const LocalStorageService(),
       _selfResolveOverride = selfResolveOverride;

  final EmergencyCaseListProvider _caseListProvider;
  final ActiveEmergencyLockIdsProvider _activeLockIdsProvider;
  final LocalStorageService _storage;
  final Future<StudentSelfResolutionResult> Function({
    required String caseId,
    required String studentUid,
  })?
  _selfResolveOverride;

  static final StreamController<List<String>> _localLockController =
      StreamController<List<String>>.broadcast();

  /// Per-student case/event IDs whose Firestore SOS transaction is currently
  /// in-flight (or just committed and awaiting server snapshot catch-up).
  /// Protected from orphan purge until the server snapshot includes the ID
  /// or the recording attempt explicitly fails.
  static final Map<String, Set<String>> _inFlightCaseIdsByStudent =
      <String, Set<String>>{};

  /// Returns the current set of protected in-flight IDs for [studentUid].
  static Set<String> inFlightCaseIdsFor(String studentUid) {
    final trimmedUid = studentUid.trim();
    if (trimmedUid.isEmpty) return const <String>{};
    return Set<String>.unmodifiable(
      _inFlightCaseIdsByStudent[trimmedUid] ?? const <String>{},
    );
  }

  /// Marks [caseId] as in-flight for [studentUid] so authoritative pre-commit
  /// Firestore snapshots cannot mistakenly purge it as an orphan local lock.
  Future<void> markEmergencyRecordingInFlight(
    String caseId, {
    String? studentUid,
  }) async {
    final id = caseId.trim();
    if (id.isEmpty) return;
    final uid = (studentUid ?? await _resolveUid())?.trim();
    if (uid == null || uid.isEmpty) return;
    _inFlightCaseIdsByStudent.putIfAbsent(uid, () => <String>{}).add(id);
  }

  /// Clears [caseId] from the in-flight protection set (e.g. when the
  /// recording attempt fails so orphan cleanup can safely recover) and nudges
  /// active lock watchers to re-evaluate immediately.
  Future<void> clearEmergencyRecordingInFlight(
    String caseId, {
    String? studentUid,
  }) async {
    final id = caseId.trim();
    if (id.isEmpty) return;
    final uid = (studentUid ?? await _resolveUid())?.trim();
    if (uid == null || uid.isEmpty) return;
    final set = _inFlightCaseIdsByStudent[uid];
    if (set != null) {
      set.remove(id);
      if (set.isEmpty) {
        _inFlightCaseIdsByStudent.remove(uid);
      }
    }
    try {
      final current =
          await _storage.readEmergencyTripLockCaseIds(studentUid: uid) ??
          const <String>[];
      if (!_localLockController.isClosed) {
        _localLockController.add(current);
      }
    } catch (_) {}
  }

  /// Removes ONLY [caseId] from local emergency lock persistence (e.g. after a
  /// permanent server rejection where no case was persisted). Preserves any
  /// other unresolved local lock IDs.
  Future<void> removeLocalLockCaseId(String caseId, {String? studentUid}) async {
    final id = caseId.trim();
    if (id.isEmpty) return;
    final uid = (studentUid ?? await _resolveUid())?.trim();
    if (uid == null || uid.isEmpty) return;
    try {
      final current =
          await _storage.readEmergencyTripLockCaseIds(studentUid: uid) ??
          const <String>[];
      if (!current.contains(id)) return;
      final next = current.where((existing) => existing != id).toList();
      await _storage.saveEmergencyTripLock(
        locked: next.isNotEmpty,
        caseIds: next,
        studentUid: uid,
      );
      if (!_localLockController.isClosed) {
        _localLockController.add(next);
      }
    } catch (e) {
      debugPrint('[EmergencyLock] removeLocalLockCaseId error: $e');
    }
  }

  static void _reconcileInFlightWithServer({
    required String studentUid,
    required List<EmergencyCaseView> cases,
    required List<String>? activeCaseIds,
  }) {
    final set = _inFlightCaseIdsByStudent[studentUid];
    if (set == null || set.isEmpty) return;
    final seenOnServer = <String>{
      for (final c in cases) c.caseId,
      ...(activeCaseIds ?? const <String>[]),
    };
    set.removeWhere(seenOnServer.contains);
    if (set.isEmpty) {
      _inFlightCaseIdsByStudent.remove(studentUid);
    }
  }

  @visibleForTesting
  static void resetInFlightCaseIdsForTesting() {
    _inFlightCaseIdsByStudent.clear();
  }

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
      final rawParents = snapshot.data()?['activeParentUids'];
      final parentIds = rawParents is List
          ? rawParents
                .whereType<String>()
                .where((s) => s.trim().isNotEmpty)
                .toList(growable: false)
          : const <String>[];
      return ActiveLockIdsFeed(
        activeCaseIds: ids,
        activeParentUids: parentIds,
        studentDocExists: true,
        isAuthoritative: !snapshot.metadata.isFromCache,
      );
    });
  }

  Future<String?> _resolveUid() async {
    try {
      final currentUid = FirebaseAuth.instance.currentUser?.uid.trim();
      if (currentUid != null && currentUid.isNotEmpty) {
        return currentUid;
      }
    } catch (_) {}
    try {
      return await FirebaseService().ensureAnonymousAuth(
        timeout: const Duration(seconds: 2),
      );
    } catch (_) {
      return null;
    }
  }

  /// Restores the lock immediately from local persistence (app restart).
  Future<StudentEmergencyLockState> cachedState({String? studentUid}) async {
    try {
      final uid = studentUid ?? await _resolveUid();
      final ids = await _storage.readEmergencyTripLockCaseIds(studentUid: uid);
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

  Stream<List<String>> _localLockStream({required String studentUid}) async* {
    final initial =
        await _storage.readEmergencyTripLockCaseIds(studentUid: studentUid) ?? const <String>[];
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
    final localIds = _localLockStream(studentUid: studentUid).handleError((Object e) {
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

      _reconcileInFlightWithServer(
        studentUid: studentUid,
        cases: caseFeed.cases,
        activeCaseIds: lockFeed.activeCaseIds,
      );

      final state = evaluateStudentEmergencyLock(
        cases: caseFeed.cases,
        activeLockCaseIds: lockFeed.activeCaseIds,
        localLockCaseIds: localCaseIds,
        activeParentUids: lockFeed.activeParentUids,
        inFlightCaseIds: inFlightCaseIdsFor(studentUid),
        isAuthoritativeServerRead: isAuthoritative,
      );
      await _persist(state, studentUid: studentUid);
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
    final uid = await _resolveUid();
    if (uid == null || uid.isEmpty) return;
    unawaited(currentLock(studentUid: uid));
    yield* watchLock(studentUid: uid);
  }

  bool get _isWidgetTestEnvironment {
    try {
      final binding = WidgetsBinding.instance.runtimeType.toString();
      return binding.contains('TestWidgetsFlutterBinding') ||
          binding.contains('AutomatedTestWidgetsFlutterBinding');
    } catch (_) {
      return false;
    }
  }

  /// Immediate enforcement check used by trip-creation / trip-start entry
  /// points. Combines the persisted cache with (when reachable) a one-shot
  /// fresh read, so an offline device still enforces the last known lock.
  Future<StudentEmergencyLockState> currentLock({String? studentUid}) async {
    final resolvedUid = studentUid ?? await _resolveUid();
    final cached = await cachedState(studentUid: resolvedUid);
    if (resolvedUid == null || resolvedUid.isEmpty) return cached;
    if (_isWidgetTestEnvironment) return cached;
    try {
      final firestore = FirebaseFirestore.instance;
      QuerySnapshot<Map<String, dynamic>> caseQuery;
      DocumentSnapshot<Map<String, dynamic>> docSnap;
      try {
        caseQuery = await firestore
            .collection('emergency_cases')
            .where('studentUid', isEqualTo: resolvedUid)
            .get(const GetOptions(source: Source.server))
            .timeout(const Duration(seconds: 4));
        docSnap = await firestore
            .collection('students')
            .doc(resolvedUid)
            .get(const GetOptions(source: Source.server))
            .timeout(const Duration(seconds: 4));
      } catch (_) {
        caseQuery = await firestore
            .collection('emergency_cases')
            .where('studentUid', isEqualTo: resolvedUid)
            .get(const GetOptions(source: Source.serverAndCache))
            .timeout(const Duration(seconds: 3));
        docSnap = await firestore
            .collection('students')
            .doc(resolvedUid)
            .get(const GetOptions(source: Source.serverAndCache))
            .timeout(const Duration(seconds: 3));
      }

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
      final rawParents = docSnap.data()?['activeParentUids'];
      final parentIds = docSnap.exists
          ? (rawParents is List
                ? rawParents
                      .whereType<String>()
                      .where((s) => s.trim().isNotEmpty)
                      .toList(growable: false)
                : const <String>[])
          : null;

      final parsedCases = caseQuery.docs
          .map((doc) => EmergencyCaseView.fromDoc(doc.id, doc.data()))
          .toList(growable: false);

      _reconcileInFlightWithServer(
        studentUid: resolvedUid,
        cases: parsedCases,
        activeCaseIds: activeIds,
      );

      final state = evaluateStudentEmergencyLock(
        cases: parsedCases,
        activeLockCaseIds: activeIds,
        localLockCaseIds: cached.lockingCaseIds,
        activeParentUids: parentIds,
        inFlightCaseIds: inFlightCaseIdsFor(resolvedUid),
        isAuthoritativeServerRead: isAuthoritative,
      );
      await _persist(state, studentUid: resolvedUid);
      return state;
    } catch (e) {
      debugPrint('[EmergencyLock] currentLock offline, using cache: $e');
      return cached;
    }
  }

  Future<void> _persist(
    StudentEmergencyLockState state, {
    required String studentUid,
  }) async {
    try {
      final previous =
          await _storage.readEmergencyTripLockCaseIds(studentUid: studentUid) ??
          const <String>[];
      final changed = !listEquals(previous, state.lockingCaseIds);
      await _storage.saveEmergencyTripLock(
        locked: state.isLocked,
        caseIds: state.lockingCaseIds,
        studentUid: studentUid,
      );
      if (changed && !_localLockController.isClosed) {
        _localLockController.add(state.lockingCaseIds);
      }
    } catch (e) {
      debugPrint('[EmergencyLock] persist error: $e');
    }
  }

  /// Adds a locally-known case id (e.g. an emergency recorded while offline)
  /// so the lock engages immediately without waiting for Firestore.
  Future<void> addLocalLockCaseId(String caseId, {String? studentUid}) async {
    final id = caseId.trim();
    if (id.isEmpty) return;
    final uid = studentUid ?? await _resolveUid();
    if (uid == null || uid.isEmpty) return;
    try {
      final current =
          await _storage.readEmergencyTripLockCaseIds(studentUid: uid) ?? const <String>[];
      if (current.contains(id)) {
        if (!_localLockController.isClosed) {
          _localLockController.add(current);
        }
        return;
      }
      final next = [...current, id];
      await _storage.saveEmergencyTripLock(locked: true, caseIds: next, studentUid: uid);
      if (!_localLockController.isClosed) {
        _localLockController.add(next);
      }
    } catch (e) {
      debugPrint('[EmergencyLock] addLocalLockCaseId error: $e');
    }
  }

  /// Atomically resolves an unresolved emergency case on behalf of the
  /// authenticated Student ONLY when `students/{uid}.activeParentUids` is empty.
  ///
  /// Matches Firestore Rules (`students` update branch 3.5 and `emergency_cases`
  /// update branch 2):
  /// - Writes ONLY `status`, `resolvedAt`, `resolvedByStudentUid`, `updatedAt`
  ///   to `emergency_cases/{caseId}`.
  /// - Removes ONLY `caseId` from `students/{uid}.activeEmergencyCaseIds` and
  ///   updates `updatedAt`, preserving any other active emergency case IDs.
  /// - Does NOT optimistically clear the local trip lock; unlocking remains
  ///   owned by the authoritative Firestore snapshot listener.
  Future<StudentSelfResolutionResult> selfResolveEmergencyCase({
    required String caseId,
    String? studentUid,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final trimmedCaseId = caseId.trim();
    if (trimmedCaseId.isEmpty ||
        trimmedCaseId.length > 128 ||
        trimmedCaseId.contains('/')) {
      return const StudentSelfResolutionResult.failure(
        errorCode: StudentSelfResolutionErrorCode.invalidCaseId,
        errorMessage: 'Invalid emergency case reference.',
      );
    }

    final resolvedUid = (studentUid ?? await _resolveUid())?.trim();
    if (resolvedUid == null || resolvedUid.isEmpty) {
      return const StudentSelfResolutionResult.failure(
        errorCode: StudentSelfResolutionErrorCode.unauthenticated,
        errorMessage:
            'Sign-in is required to resolve this emergency. Please check your connection.',
      );
    }

    if (_selfResolveOverride != null) {
      try {
        return await _selfResolveOverride(
          caseId: trimmedCaseId,
          studentUid: resolvedUid,
        ).timeout(timeout);
      } on TimeoutException {
        return const StudentSelfResolutionResult.failure(
          errorCode: StudentSelfResolutionErrorCode.timeout,
          errorMessage:
              'Request timed out while resolving the emergency. Please try again.',
        );
      } catch (e) {
        return StudentSelfResolutionResult.failure(
          errorCode: StudentSelfResolutionErrorCode.unknown,
          errorMessage: 'Unable to resolve emergency right now: $e',
        );
      }
    }

    try {
      final firestore = FirebaseFirestore.instance;
      final studentRef = firestore.collection('students').doc(resolvedUid);
      final caseRef = firestore.collection('emergency_cases').doc(trimmedCaseId);

      final result = await firestore
          .runTransaction<StudentSelfResolutionResult>((tx) async {
            final studentSnap = await tx.get(studentRef);
            final caseSnap = await tx.get(caseRef);

            if (!studentSnap.exists || studentSnap.data() == null) {
              return const StudentSelfResolutionResult.failure(
                errorCode: StudentSelfResolutionErrorCode.notFound,
                errorMessage: 'Student profile was not found on the server.',
              );
            }
            if (!caseSnap.exists || caseSnap.data() == null) {
              return const StudentSelfResolutionResult.failure(
                errorCode: StudentSelfResolutionErrorCode.notFound,
                errorMessage: 'Emergency case was not found on the server.',
              );
            }

            final studentData = studentSnap.data()!;
            final caseData = caseSnap.data()!;

            final caseOwnerUid = (caseData['studentUid'] as String? ?? '')
                .trim();
            if (caseOwnerUid != resolvedUid) {
              return const StudentSelfResolutionResult.failure(
                errorCode: StudentSelfResolutionErrorCode.wrongOwner,
                errorMessage:
                    'You are not authorized to resolve another student\'s emergency.',
              );
            }

            final activeParents =
                (studentData['activeParentUids'] as List?)
                    ?.whereType<String>()
                    .where((s) => s.trim().isNotEmpty)
                    .toList() ??
                const <String>[];
            if (activeParents.isNotEmpty) {
              return const StudentSelfResolutionResult.failure(
                errorCode: StudentSelfResolutionErrorCode.parentLinked,
                errorMessage:
                    'A Parent or Guardian is currently linked to your account and must resolve this emergency.',
              );
            }

            final currentStatus = (caseData['status'] as String? ?? '')
                .trim()
                .toLowerCase();
            if (currentStatus == 'resolved') {
              return StudentSelfResolutionResult.success(
                caseId: trimmedCaseId,
                alreadyResolved: true,
              );
            }

            final activeCaseIds =
                (studentData['activeEmergencyCaseIds'] as List?)
                    ?.whereType<String>()
                    .toList() ??
                const <String>[];
            final updatedActiveCaseIds = activeCaseIds
                .where((id) => id != trimmedCaseId)
                .toList(growable: false);

            tx.update(caseRef, <String, dynamic>{
              'status': 'resolved',
              'resolvedByStudentUid': resolvedUid,
              'resolvedAt': FieldValue.serverTimestamp(),
              'updatedAt': FieldValue.serverTimestamp(),
            });

            if (activeCaseIds.contains(trimmedCaseId)) {
              tx.update(studentRef, <String, dynamic>{
                'activeEmergencyCaseIds': updatedActiveCaseIds,
                'updatedAt': FieldValue.serverTimestamp(),
              });
            }

            return StudentSelfResolutionResult.success(caseId: trimmedCaseId);
          })
          .timeout(timeout);

      return result;
    } on TimeoutException {
      return const StudentSelfResolutionResult.failure(
        errorCode: StudentSelfResolutionErrorCode.timeout,
        errorMessage:
            'Request timed out while resolving the emergency. Please check your connection and try again.',
      );
    } on FirebaseException catch (e) {
      debugPrint(
        '[EmergencyLock] selfResolveEmergencyCase FirebaseException: ${e.code} ${e.message}',
      );
      if (e.code == 'permission-denied') {
        return const StudentSelfResolutionResult.failure(
          errorCode: StudentSelfResolutionErrorCode.permissionDenied,
          errorMessage:
              'Self-resolution was denied. If a Parent or Guardian is linked, they must resolve this emergency.',
        );
      }
      if (e.code == 'unavailable') {
        return const StudentSelfResolutionResult.failure(
          errorCode: StudentSelfResolutionErrorCode.unavailable,
          errorMessage:
              'Unable to reach the server right now. Check your internet connection and try again.',
        );
      }
      return StudentSelfResolutionResult.failure(
        errorCode: StudentSelfResolutionErrorCode.unknown,
        errorMessage: 'Unable to resolve emergency (${e.code}). Please try again.',
      );
    } catch (e) {
      debugPrint('[EmergencyLock] selfResolveEmergencyCase error: $e');
      return const StudentSelfResolutionResult.failure(
        errorCode: StudentSelfResolutionErrorCode.unknown,
        errorMessage: 'Unable to resolve emergency right now. Please try again.',
      );
    }
  }

  static final Map<String, String> _parentNameCache = <String, String>{};

  @visibleForTesting
  static void clearParentNameCacheForTesting() {
    _parentNameCache.clear();
  }

  /// Resolves a linked Parent's display name from `parents/{parentUid}`
  /// (authorized for active Students by Firestore Rules), falling back to
  /// `'Parent'` when unavailable.
  static Future<String> resolveParentDisplayName(String parentUid) async {
    final trimmedUid = parentUid.trim();
    if (trimmedUid.isEmpty) return 'Parent';
    final cached = _parentNameCache[trimmedUid];
    if (cached != null) return cached;
    if (Firebase.apps.isEmpty) return 'Parent';

    try {
      final doc = await FirebaseFirestore.instance
          .collection('parents')
          .doc(trimmedUid)
          .get();
      final rawName = (doc.data()?['fullName'] as String? ?? '').trim();
      if (rawName.isNotEmpty) {
        _parentNameCache[trimmedUid] = rawName;
        return rawName;
      }
      return 'Parent';
    } catch (_) {
      return 'Parent';
    }
  }

  /// Watches real-time Parent Quick Responses under `emergency_cases/{caseId}/responses`.
  static Stream<List<StudentParentResponseRecord>> watchCaseResponses(
    String caseId, {
    bool descending = true,
  }) {
    final trimmedId = caseId.trim();
    if (trimmedId.isEmpty || Firebase.apps.isEmpty) {
      return Stream.value(const []);
    }

    final firestore = FirebaseFirestore.instance;
    return firestore
        .collection('emergency_cases')
        .doc(trimmedId)
        .collection('responses')
        .orderBy('createdAt', descending: descending)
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
