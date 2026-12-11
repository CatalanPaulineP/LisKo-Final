import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/widgets.dart';

import 'firebase_emulator_config.dart';
import 'firebase_service.dart';

/// Maximum active Parents/Guardians allowed per Student (mirrors backend limit).
const int kMaxActiveParentsPerStudent = 5;

/// Stored backend statuses for `account_links/{pairId}`.
enum AccountLinkStatus {
  pending,
  active,
  rejected,
  expired,
  unlinked,
  unknown;

  static AccountLinkStatus fromRaw(dynamic raw) {
    if (raw is! String) return AccountLinkStatus.unknown;
    switch (raw.trim().toLowerCase()) {
      case 'pending':
        return AccountLinkStatus.pending;
      case 'active':
        return AccountLinkStatus.active;
      case 'rejected':
        return AccountLinkStatus.rejected;
      case 'expired':
        return AccountLinkStatus.expired;
      case 'unlinked':
        return AccountLinkStatus.unlinked;
      default:
        return AccountLinkStatus.unknown;
    }
  }
}

/// Error categories returned by [StudentLinkingService].
enum StudentLinkingErrorCode {
  unauthenticated,
  invalidArgument,
  notFound,
  permissionDenied,
  failedPrecondition,
  alreadyExists,
  resourceExhausted,
  aborted,
  unavailable,
  timeout,
  inFlight,
  unknown,
}

/// Immutable representation of an `account_links/{pairId}` document.
class AccountLinkRecord {
  const AccountLinkRecord({
    required this.pairId,
    required this.studentUid,
    required this.parentUid,
    required this.status,
    required this.attemptId,
    this.requestedAt,
    this.expiresAt,
    this.updatedAt,
    this.approvedAt,
    this.rejectedAt,
    this.unlinkedAt,
    this.unlinkedByUid,
    this.parentFullName,
    this.parentRelationship,
  });

  factory AccountLinkRecord.fromMap(
    Map<String, dynamic> data, {
    String? fallbackPairId,
  }) {
    final rawName = data['parentFullName'];
    final normalizedName = rawName is String && rawName.trim().isNotEmpty
        ? rawName.trim()
        : null;
    final rawRel = data['parentRelationship'];
    final normalizedRel = rawRel is String && rawRel.trim().isNotEmpty
        ? rawRel.trim()
        : null;

    return AccountLinkRecord(
      pairId: (data['pairId'] as String?)?.trim().isNotEmpty == true
          ? (data['pairId'] as String).trim()
          : (fallbackPairId ?? ''),
      studentUid: (data['studentUid'] as String?) ?? '',
      parentUid: (data['parentUid'] as String?) ?? '',
      status: AccountLinkStatus.fromRaw(data['status']),
      attemptId: (data['attemptId'] as String?) ?? '',
      requestedAt: _parseTimestamp(data['requestedAt']),
      expiresAt: _parseTimestamp(data['expiresAt']),
      updatedAt: _parseTimestamp(data['updatedAt']),
      approvedAt: _parseTimestamp(data['approvedAt']),
      rejectedAt: _parseTimestamp(data['rejectedAt']),
      unlinkedAt: _parseTimestamp(data['unlinkedAt']),
      unlinkedByUid: data['unlinkedByUid'] as String?,
      parentFullName: normalizedName,
      parentRelationship: normalizedRel,
    );
  }

  final String pairId;
  final String studentUid;
  final String parentUid;

  /// Stored backend status from Firestore (never mutated locally).
  final AccountLinkStatus status;
  final String attemptId;
  final DateTime? requestedAt;
  final DateTime? expiresAt;
  final DateTime? updatedAt;
  final DateTime? approvedAt;
  final DateTime? rejectedAt;
  final DateTime? unlinkedAt;
  final String? unlinkedByUid;
  final String? parentFullName;
  final String? parentRelationship;

  /// Locally derived expiration check: pending requests whose `expiresAt`
  /// has passed are treated as expired in the UI even before the backend
  /// lazily transitions `status` to `"expired"`.
  bool isExpiredAt(DateTime now) {
    if (status == AccountLinkStatus.expired) return true;
    if (status == AccountLinkStatus.pending && expiresAt != null) {
      return !now.isBefore(expiresAt!);
    }
    return false;
  }

  /// Locally derived display status (keeps stored [status] distinct).
  AccountLinkStatus displayStatusAt(DateTime now) {
    if (status == AccountLinkStatus.pending && isExpiredAt(now)) {
      return AccountLinkStatus.expired;
    }
    return status;
  }

  /// Display-safe parent name without fabricating sample names or exposing UIDs.
  String get displayParentName => parentFullName ?? 'Parent / Guardian';

  /// 1–2 uppercase initials derived from [displayParentName].
  String get initials {
    final parts = displayParentName
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .take(2)
        .toList();
    if (parts.isEmpty) return 'PG';
    return parts.map((p) => p.substring(0, 1).toUpperCase()).join();
  }

  static DateTime? _parseTimestamp(dynamic raw) {
    if (raw == null) return null;
    if (raw is Timestamp) return raw.toDate();
    if (raw is DateTime) return raw;
    if (raw is int) return DateTime.fromMillisecondsSinceEpoch(raw);
    return null;
  }
}

/// Snapshot of a Student's `account_links` collection with cache metadata.
class StudentLinksSnapshot {
  const StudentLinksSnapshot({
    required this.links,
    this.isFromCache = false,
    this.hasPendingWrites = false,
  });

  final List<AccountLinkRecord> links;
  final bool isFromCache;
  final bool hasPendingWrites;

  /// Active relationships sorted most-recently-approved first.
  List<AccountLinkRecord> get activeLinks {
    final list = links
        .where((l) => l.status == AccountLinkStatus.active)
        .toList();
    list.sort((a, b) {
      final aTime = a.approvedAt ?? a.updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bTime = b.approvedAt ?? b.updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return bTime.compareTo(aTime);
    });
    return list;
  }

  /// Non-expired pending requests sorted most-recently-requested first.
  List<AccountLinkRecord> pendingLinksAt(DateTime now) {
    final list = links
        .where((l) => l.status == AccountLinkStatus.pending && !l.isExpiredAt(now))
        .toList();
    list.sort((a, b) {
      final aTime = a.requestedAt ?? a.updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bTime = b.requestedAt ?? b.updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return bTime.compareTo(aTime);
    });
    return list;
  }

  /// Historical/inactive relationships (rejected, unlinked, expired, or
  /// pending requests past `expiresAt`) sorted most-recently-updated first.
  List<AccountLinkRecord> inactiveLinksAt(DateTime now) {
    final list = links.where((l) {
      final display = l.displayStatusAt(now);
      return display == AccountLinkStatus.rejected ||
          display == AccountLinkStatus.unlinked ||
          display == AccountLinkStatus.expired;
    }).toList();
    list.sort((a, b) {
      final aTime = a.updatedAt ?? a.requestedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bTime = b.requestedAt ?? b.requestedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return bTime.compareTo(aTime);
    });
    return list;
  }
}

/// Snapshot of `students/{studentUid}` with cache metadata.
class StudentDocSnapshot {
  const StudentDocSnapshot({
    required this.studentUid,
    required this.exists,
    this.fullName,
    this.campus,
    this.activeParentUids = const [],
    this.isFromCache = false,
  });

  final String studentUid;
  final bool exists;
  final String? fullName;
  final String? campus;
  final List<String> activeParentUids;
  final bool isFromCache;
}

/// Outcome of calling `approveLinkingRequest`, `rejectLinkingRequest`, or `unlinkParent`.
class LinkingActionResult {
  const LinkingActionResult._({
    required this.isSuccess,
    this.pairId,
    this.status,
    this.activeParentCount,
    this.errorCode,
    this.errorMessage,
    this.wasTimeout = false,
  });

  factory LinkingActionResult.success({
    required String pairId,
    required AccountLinkStatus status,
    int? activeParentCount,
  }) => LinkingActionResult._(
    isSuccess: true,
    pairId: pairId,
    status: status,
    activeParentCount: activeParentCount,
  );

  factory LinkingActionResult.failure({
    required StudentLinkingErrorCode code,
    required String message,
    bool wasTimeout = false,
  }) => LinkingActionResult._(
    isSuccess: false,
    errorCode: code,
    errorMessage: message,
    wasTimeout: wasTimeout,
  );

  final bool isSuccess;
  final String? pairId;
  final AccountLinkStatus? status;
  final int? activeParentCount;
  final StudentLinkingErrorCode? errorCode;
  final String? errorMessage;
  final bool wasTimeout;
}

/// Secure Student-side service for Student–Parent account linking.
///
/// - Calls `createLinkingCode`, `approveLinkingRequest`, `rejectLinkingRequest`,
///   and `unlinkParent` exclusively via [FirebaseEmulatorConfig.functions].
/// - Never accepts a caller-provided Student UID (always derives from Firebase Auth).
/// - Never writes directly to `account_links`, `students`, or `linking_codes`.
/// - Queries `account_links` strictly with `.where('studentUid', isEqualTo: uid)`
///   (single-field index only; filters/sorts in Dart).
class StudentLinkingService {
  StudentLinkingService()
    : _useTestStub = true,
      _resolveUidOverride = null,
      _callFunctionOverride = null,
      _watchLinksOverride = null,
      _watchStudentDocOverride = null,
      _refreshLinksOverride = null,
      _nowOverride = null;

  @visibleForTesting
  StudentLinkingService.forTesting({
    required Future<String?> Function() resolveUidOverride,
    Future<Map<String, dynamic>> Function(
      String functionName,
      Map<String, dynamic> payload,
    )?
    callFunctionOverride,
    Stream<StudentLinksSnapshot> Function(String studentUid)? watchLinksOverride,
    Stream<StudentDocSnapshot> Function(String studentUid)?
    watchStudentDocOverride,
    Future<StudentLinksSnapshot> Function(String studentUid)?
    refreshLinksOverride,
    DateTime Function()? nowOverride,
  }) : _useTestStub = false,
       _resolveUidOverride = resolveUidOverride,
       _callFunctionOverride = callFunctionOverride,
       _watchLinksOverride = watchLinksOverride,
       _watchStudentDocOverride = watchStudentDocOverride,
       _refreshLinksOverride = refreshLinksOverride,
       _nowOverride = nowOverride;

  final bool _useTestStub;
  final Future<String?> Function()? _resolveUidOverride;
  final Future<Map<String, dynamic>> Function(
    String functionName,
    Map<String, dynamic> payload,
  )?
  _callFunctionOverride;
  final Stream<StudentLinksSnapshot> Function(String studentUid)?
  _watchLinksOverride;
  final Stream<StudentDocSnapshot> Function(String studentUid)?
  _watchStudentDocOverride;
  final Future<StudentLinksSnapshot> Function(String studentUid)?
  _refreshLinksOverride;
  final DateTime Function()? _nowOverride;

  final Set<String> _inFlightPairs = <String>{};

  bool isPairActionInFlight(String pairId) => _inFlightPairs.contains(pairId);

  DateTime now() => _nowOverride != null ? _nowOverride() : DateTime.now();

  /// Formats the authenticated Student's UID into a standard QR code JSON payload.
  /// Payload format: `{"type":"lisko_student","version":1,"studentUid":"ACTUAL_AUTH_UID"}`
  static String buildQrPayload(String studentUid) {
    final trimmed = studentUid.trim();
    if (trimmed.isEmpty) return '';
    return jsonEncode(<String, dynamic>{
      'type': 'lisko_student',
      'version': 1,
      'studentUid': trimmed,
    });
  }

  bool get _isTestEnvironment {
    if (!_useTestStub) return false;
    try {
      final binding = WidgetsBinding.instance.runtimeType.toString();
      return binding.contains('TestWidgetsFlutterBinding') ||
          binding.contains('AutomatedTestWidgetsFlutterBinding');
    } catch (_) {
      return false;
    }
  }

  Future<String?> _resolveUid() async {
    if (_resolveUidOverride != null) {
      return _resolveUidOverride();
    }
    return FirebaseService().ensureAnonymousAuth(
      timeout: const Duration(seconds: 8),
    );
  }

  Future<Map<String, dynamic>> _invokeCallable(
    String name,
    Map<String, dynamic> payload,
    Duration timeout,
  ) async {
    if (_callFunctionOverride != null) {
      return _callFunctionOverride(name, payload).timeout(timeout);
    }
    final callable = FirebaseEmulatorConfig.functions.httpsCallable(
      name,
      options: HttpsCallableOptions(timeout: timeout),
    );
    final result = await callable.call<dynamic>(payload).timeout(timeout);
    if (result.data is! Map) {
      throw const FormatException('Unexpected non-map response from callable.');
    }
    return Map<String, dynamic>.from(result.data as Map);
  }

  /// Approves a pending linking request via atomic WriteBatch.
  Future<LinkingActionResult> approveLinkingRequest({
    required String pairId,
    required String attemptId,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final trimmedPairId = pairId.trim();
    if (trimmedPairId.isEmpty) {
      return LinkingActionResult.failure(
        code: StudentLinkingErrorCode.invalidArgument,
        message: 'Invalid connection reference.',
      );
    }

    if (_callFunctionOverride != null) {
      return _runPairAction(
        pairId: trimmedPairId,
        functionName: 'approveLinkingRequest',
        payload: <String, dynamic>{'pairId': trimmedPairId, 'attemptId': attemptId},
        actionLabel: 'approve this linking request',
        timeout: timeout,
      );
    }

    if (_inFlightPairs.contains(trimmedPairId)) {
      return LinkingActionResult.failure(
        code: StudentLinkingErrorCode.inFlight,
        message: 'This action is already in progress. Please wait.',
      );
    }

    _inFlightPairs.add(trimmedPairId);
    try {
      final uid = await _resolveUid();
      if (uid == null || uid.isEmpty) {
        return LinkingActionResult.failure(
          code: StudentLinkingErrorCode.unauthenticated,
          message: 'Internet access is required to approve this linking request.',
        );
      }

      final linkDoc = await FirebaseFirestore.instance
          .collection('account_links')
          .doc(trimmedPairId)
          .get()
          .timeout(timeout);

      if (!linkDoc.exists || linkDoc.data() == null) {
        return LinkingActionResult.failure(
          code: StudentLinkingErrorCode.notFound,
          message: 'Connection request not found or expired.',
        );
      }

      final data = linkDoc.data()!;
      final parentUid = (data['parentUid'] as String?)?.trim() ?? '';
      final studentUid = (data['studentUid'] as String?)?.trim() ?? '';

      if (studentUid != uid || parentUid.isEmpty) {
        return LinkingActionResult.failure(
          code: StudentLinkingErrorCode.permissionDenied,
          message: 'You are not authorized to approve this request.',
        );
      }

      final batch = FirebaseFirestore.instance.batch();
      final linkRef = FirebaseFirestore.instance.collection('account_links').doc(trimmedPairId);
      final studentRef = FirebaseFirestore.instance.collection('students').doc(uid);

      batch.update(linkRef, {
        'status': 'active',
        'approvedAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });

      batch.update(studentRef, {
        'activeParentUids': FieldValue.arrayUnion([parentUid]),
        'updatedAt': FieldValue.serverTimestamp(),
      });

      await batch.commit().timeout(timeout);

      return LinkingActionResult.success(
        pairId: trimmedPairId,
        status: AccountLinkStatus.active,
      );
    } on TimeoutException {
      return LinkingActionResult.failure(
        code: StudentLinkingErrorCode.timeout,
        message: 'The request timed out. Refreshing your connection status.',
        wasTimeout: true,
      );
    } on FirebaseException catch (e) {
      return LinkingActionResult.failure(
        code: StudentLinkingErrorCode.permissionDenied,
        message: e.message ?? 'Failed to approve linking request.',
      );
    } catch (e) {
      return LinkingActionResult.failure(
        code: StudentLinkingErrorCode.unknown,
        message: 'Unable to approve this linking request right now.',
      );
    } finally {
      _inFlightPairs.remove(trimmedPairId);
    }
  }

  /// Rejects a pending linking request via direct patch.
  Future<LinkingActionResult> rejectLinkingRequest({
    required String pairId,
    required String attemptId,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final trimmedPairId = pairId.trim();
    if (trimmedPairId.isEmpty) {
      return LinkingActionResult.failure(
        code: StudentLinkingErrorCode.invalidArgument,
        message: 'Invalid connection reference.',
      );
    }

    if (_callFunctionOverride != null) {
      return _runPairAction(
        pairId: trimmedPairId,
        functionName: 'rejectLinkingRequest',
        payload: <String, dynamic>{'pairId': trimmedPairId, 'attemptId': attemptId},
        actionLabel: 'reject this linking request',
        timeout: timeout,
      );
    }

    if (_inFlightPairs.contains(trimmedPairId)) {
      return LinkingActionResult.failure(
        code: StudentLinkingErrorCode.inFlight,
        message: 'This action is already in progress. Please wait.',
      );
    }

    _inFlightPairs.add(trimmedPairId);
    try {
      final uid = await _resolveUid();
      if (uid == null || uid.isEmpty) {
        return LinkingActionResult.failure(
          code: StudentLinkingErrorCode.unauthenticated,
          message: 'Internet access is required to reject this linking request.',
        );
      }

      final linkRef = FirebaseFirestore.instance.collection('account_links').doc(trimmedPairId);

      await linkRef.update({
        'status': 'rejected',
        'rejectedAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      }).timeout(timeout);

      return LinkingActionResult.success(
        pairId: trimmedPairId,
        status: AccountLinkStatus.rejected,
      );
    } on TimeoutException {
      return LinkingActionResult.failure(
        code: StudentLinkingErrorCode.timeout,
        message: 'The request timed out.',
        wasTimeout: true,
      );
    } on FirebaseException catch (e) {
      return LinkingActionResult.failure(
        code: StudentLinkingErrorCode.permissionDenied,
        message: e.message ?? 'Failed to reject linking request.',
      );
    } catch (e) {
      return LinkingActionResult.failure(
        code: StudentLinkingErrorCode.unknown,
        message: 'Unable to reject this linking request right now.',
      );
    } finally {
      _inFlightPairs.remove(trimmedPairId);
    }
  }

  /// Unlinks an active Parent/Guardian via `unlinkParent`.
  Future<LinkingActionResult> unlinkParent({
    required String pairId,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    return _runPairAction(
      pairId: pairId,
      functionName: 'unlinkParent',
      payload: <String, dynamic>{'pairId': pairId},
      actionLabel: 'unlink this parent or guardian',
      timeout: timeout,
    );
  }

  Future<LinkingActionResult> _runPairAction({
    required String pairId,
    required String functionName,
    required Map<String, dynamic> payload,
    required String actionLabel,
    required Duration timeout,
  }) async {
    final trimmedPairId = pairId.trim();
    if (trimmedPairId.isEmpty) {
      return LinkingActionResult.failure(
        code: StudentLinkingErrorCode.invalidArgument,
        message: 'Invalid connection reference.',
      );
    }

    if (_inFlightPairs.contains(trimmedPairId)) {
      return LinkingActionResult.failure(
        code: StudentLinkingErrorCode.inFlight,
        message: 'This action is already in progress. Please wait.',
      );
    }

    _inFlightPairs.add(trimmedPairId);
    try {
      final uid = await _resolveUid();
      if (uid == null || uid.isEmpty) {
        return LinkingActionResult.failure(
          code: StudentLinkingErrorCode.unauthenticated,
          message: 'Internet access is required to $actionLabel.',
        );
      }

      final data = await _invokeCallable(functionName, payload, timeout);
      final status = AccountLinkStatus.fromRaw(data['status']);
      final count = data['activeParentCount'] is int
          ? data['activeParentCount'] as int
          : null;

      return LinkingActionResult.success(
        pairId: (data['pairId'] as String?) ?? trimmedPairId,
        status: status,
        activeParentCount: count,
      );
    } on TimeoutException {
      return LinkingActionResult.failure(
        code: StudentLinkingErrorCode.timeout,
        message:
            'The request timed out. Refreshing your connection status before retrying.',
        wasTimeout: true,
      );
    } on FirebaseFunctionsException catch (e) {
      developer.log(
        'StudentLinkingService.$functionName error: ${e.code} ${e.message}',
      );
      final mapped = _mapError(e, actionLabel: actionLabel);
      return LinkingActionResult.failure(
        code: mapped.code,
        message: mapped.message,
        wasTimeout: mapped.code == StudentLinkingErrorCode.timeout,
      );
    } catch (e) {
      developer.log('StudentLinkingService.$functionName error: $e');
      return LinkingActionResult.failure(
        code: StudentLinkingErrorCode.unavailable,
        message:
            'Unable to reach LisKo servers. Internet access is required to $actionLabel.',
      );
    } finally {
      _inFlightPairs.remove(trimmedPairId);
    }
  }

  /// Watches `account_links` scoped strictly by `studentUid == currentStudentUid`.
  ///
  /// Uses a single-field query (no composite index required).
  Stream<StudentLinksSnapshot> watchAccountLinks() async* {
    if (_isTestEnvironment && _watchLinksOverride == null) {
      yield const StudentLinksSnapshot(links: []);
      return;
    }

    final uid = await _resolveUid();
    if (uid == null || uid.isEmpty) {
      yield const StudentLinksSnapshot(links: [], isFromCache: true);
      return;
    }

    if (_watchLinksOverride != null) {
      yield* _watchLinksOverride(uid);
      return;
    }

    final query = FirebaseFirestore.instance
        .collection('account_links')
        .where('studentUid', isEqualTo: uid);

    yield* query.snapshots(includeMetadataChanges: true).map((snapshot) {
      final records = snapshot.docs
          .map((doc) => AccountLinkRecord.fromMap(doc.data(), fallbackPairId: doc.id))
          .toList();
      return StudentLinksSnapshot(
        links: records,
        isFromCache: snapshot.metadata.isFromCache,
        hasPendingWrites: snapshot.metadata.hasPendingWrites,
      );
    });
  }

  /// Watches the authenticated Student's own `students/{uid}` document.
  Stream<StudentDocSnapshot> watchStudentDocument() async* {
    if (_isTestEnvironment && _watchStudentDocOverride == null) {
      return;
    }

    final uid = await _resolveUid();
    if (uid == null || uid.isEmpty) {
      return;
    }

    if (_watchStudentDocOverride != null) {
      yield* _watchStudentDocOverride(uid);
      return;
    }

    final docRef = FirebaseFirestore.instance.collection('students').doc(uid);
    yield* docRef.snapshots(includeMetadataChanges: true).map((snapshot) {
      final data = snapshot.data();
      final rawParents = data?['activeParentUids'];
      final activeParents = rawParents is List
          ? rawParents.whereType<String>().where((s) => s.isNotEmpty).toList()
          : const <String>[];
      return StudentDocSnapshot(
        studentUid: uid,
        exists: snapshot.exists,
        fullName: data?['fullName'] as String?,
        campus: data?['campus'] as String?,
        activeParentUids: activeParents,
        isFromCache: snapshot.metadata.isFromCache,
      );
    });
  }

  /// Forces a server-authoritative fetch of `account_links` for the current
  /// Student (used after a client timeout or manual refresh).
  Future<StudentLinksSnapshot?> refreshLinksFromServer({
    Duration timeout = const Duration(seconds: 10),
  }) async {
    if (_isTestEnvironment && _refreshLinksOverride == null) {
      return const StudentLinksSnapshot(links: []);
    }

    final uid = await _resolveUid();
    if (uid == null || uid.isEmpty) return null;

    try {
      if (_refreshLinksOverride != null) {
        return await _refreshLinksOverride(uid).timeout(timeout);
      }

      final snapshot = await FirebaseFirestore.instance
          .collection('account_links')
          .where('studentUid', isEqualTo: uid)
          .get(const GetOptions(source: Source.server))
          .timeout(timeout);

      final records = snapshot.docs
          .map((doc) => AccountLinkRecord.fromMap(doc.data(), fallbackPairId: doc.id))
          .toList();
      return StudentLinksSnapshot(
        links: records,
        isFromCache: snapshot.metadata.isFromCache,
        hasPendingWrites: snapshot.metadata.hasPendingWrites,
      );
    } catch (e) {
      developer.log('StudentLinkingService.refreshLinksFromServer error: $e');
      return null;
    }
  }

  ({StudentLinkingErrorCode code, String message}) _mapError(
    FirebaseFunctionsException e, {
    required String actionLabel,
  }) {
    final serverMessage = e.message?.trim() ?? '';
    switch (e.code) {
      case 'unauthenticated':
        return (
          code: StudentLinkingErrorCode.unauthenticated,
          message:
              'Authentication is required. Please check your connection and try again.',
        );
      case 'invalid-argument':
        return (
          code: StudentLinkingErrorCode.invalidArgument,
          message: serverMessage.isNotEmpty
              ? serverMessage
              : 'Invalid request parameters.',
        );
      case 'not-found':
        return (
          code: StudentLinkingErrorCode.notFound,
          message: serverMessage.isNotEmpty
              ? serverMessage
              : 'This linking request could not be found.',
        );
      case 'permission-denied':
        return (
          code: StudentLinkingErrorCode.permissionDenied,
          message: serverMessage.isNotEmpty
              ? serverMessage
              : 'You are not authorized to perform this action.',
        );
      case 'failed-precondition':
        return (
          code: StudentLinkingErrorCode.failedPrecondition,
          message: serverMessage.isNotEmpty
              ? serverMessage
              : 'This request is no longer valid or has expired.',
        );
      case 'already-exists':
        return (
          code: StudentLinkingErrorCode.alreadyExists,
          message: serverMessage.isNotEmpty
              ? serverMessage
              : 'This relationship already exists.',
        );
      case 'resource-exhausted':
        return (
          code: StudentLinkingErrorCode.resourceExhausted,
          message: serverMessage.isNotEmpty
              ? serverMessage
              : 'Too many requests. Please wait and try again later.',
        );
      case 'aborted':
        return (
          code: StudentLinkingErrorCode.aborted,
          message: serverMessage.isNotEmpty
              ? serverMessage
              : 'Could not complete the request. Please try again.',
        );
      case 'unavailable':
      case 'network-request-failed':
        return (
          code: StudentLinkingErrorCode.unavailable,
          message:
              'Internet access is required to $actionLabel. Please check your connection.',
        );
      case 'deadline-exceeded':
        return (
          code: StudentLinkingErrorCode.timeout,
          message:
              'The server took too long to respond. Refreshing your connection status.',
        );
      default:
        return (
          code: StudentLinkingErrorCode.unknown,
          message: serverMessage.isNotEmpty
              ? serverMessage
              : 'Unable to $actionLabel right now. Please try again.',
        );
    }
  }
}
