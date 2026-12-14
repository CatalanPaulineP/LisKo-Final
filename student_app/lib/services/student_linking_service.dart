import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:crypto/crypto.dart';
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

/// Result of a server-authoritative check for an active Parent link.
///
/// Explicitly distinguishes confirmed unlinked state from network/auth errors
/// so callers never treat an offline failure as proof that no Parent is linked.
enum ParentLinkVerificationState {
  /// Server read succeeded and `activeParentUids` is non-empty.
  activeParentConfirmed,

  /// Server read succeeded and `activeParentUids` is empty (or student doc does
  /// not exist yet).
  noActiveParentConfirmed,

  /// Server verification could not complete (offline, timeout, auth/server error).
  verificationUnavailable,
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

  AccountLinkRecord copyWith({
    String? pairId,
    String? studentUid,
    String? parentUid,
    AccountLinkStatus? status,
    String? attemptId,
    DateTime? requestedAt,
    DateTime? expiresAt,
    DateTime? updatedAt,
    DateTime? approvedAt,
    DateTime? rejectedAt,
    DateTime? unlinkedAt,
    String? unlinkedByUid,
    String? parentFullName,
    String? parentRelationship,
  }) {
    return AccountLinkRecord(
      pairId: pairId ?? this.pairId,
      studentUid: studentUid ?? this.studentUid,
      parentUid: parentUid ?? this.parentUid,
      status: status ?? this.status,
      attemptId: attemptId ?? this.attemptId,
      requestedAt: requestedAt ?? this.requestedAt,
      expiresAt: expiresAt ?? this.expiresAt,
      updatedAt: updatedAt ?? this.updatedAt,
      approvedAt: approvedAt ?? this.approvedAt,
      rejectedAt: rejectedAt ?? this.rejectedAt,
      unlinkedAt: unlinkedAt ?? this.unlinkedAt,
      unlinkedByUid: unlinkedByUid ?? this.unlinkedByUid,
      parentFullName: parentFullName ?? this.parentFullName,
      parentRelationship: parentRelationship ?? this.parentRelationship,
    );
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
      _fetchParentDocOverride = null,
      _watchParentDocOverride = null,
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
    Future<Map<String, dynamic>?> Function(String parentUid)?
    fetchParentDocOverride,
    Stream<Map<String, dynamic>?> Function(String parentUid)?
    watchParentDocOverride,
    DateTime Function()? nowOverride,
  }) : _useTestStub = false,
       _resolveUidOverride = resolveUidOverride,
       _callFunctionOverride = callFunctionOverride,
       _watchLinksOverride = watchLinksOverride,
       _watchStudentDocOverride = watchStudentDocOverride,
       _refreshLinksOverride = refreshLinksOverride,
       _fetchParentDocOverride = fetchParentDocOverride,
       _watchParentDocOverride = watchParentDocOverride,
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
  final Future<Map<String, dynamic>?> Function(String parentUid)?
  _fetchParentDocOverride;
  final Stream<Map<String, dynamic>?> Function(String parentUid)?
  _watchParentDocOverride;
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

  /// Computes the deterministic SHA-256 pair ID digest matching [crypto.ts]:
  ///   `${studentUid.length}:${studentUid}|${parentUid.length}:${parentUid}`
  static String computePairId(String studentUid, String parentUid) {
    if (studentUid.trim().isEmpty || parentUid.trim().isEmpty) {
      throw ArgumentError('Both studentUid and parentUid must be non-empty strings.');
    }
    final canonicalTuple = '${studentUid.length}:$studentUid|${parentUid.length}:$parentUid';
    return sha256.convert(utf8.encode(canonicalTuple)).toString().toLowerCase();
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
      final status = AccountLinkStatus.fromRaw(data['status']);

      if (studentUid != uid || parentUid.isEmpty) {
        return LinkingActionResult.failure(
          code: StudentLinkingErrorCode.permissionDenied,
          message: 'You are not authorized to approve this request.',
        );
      }

      if (status != AccountLinkStatus.pending) {
        return LinkingActionResult.failure(
          code: StudentLinkingErrorCode.failedPrecondition,
          message: 'Connection request is no longer pending.',
        );
      }

      final rawExpiresAt = data['expiresAt'];
      DateTime? expiresAt;
      if (rawExpiresAt is Timestamp) {
        expiresAt = rawExpiresAt.toDate();
      } else if (rawExpiresAt is int) {
        expiresAt = DateTime.fromMillisecondsSinceEpoch(rawExpiresAt);
      }
      final isExpired = expiresAt == null || !now().isBefore(expiresAt);
      if (isExpired) {
        return LinkingActionResult.failure(
          code: StudentLinkingErrorCode.failedPrecondition,
          message: 'Connection request has expired or is invalid.',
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

  /// Unlinks an active Parent/Guardian via atomic direct WriteBatch.
  Future<LinkingActionResult> unlinkParent({
    required String pairId,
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
        functionName: 'unlinkParent',
        payload: <String, dynamic>{'pairId': trimmedPairId},
        actionLabel: 'unlink this parent or guardian',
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
          message: 'Internet access is required to unlink this parent or guardian.',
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
          message: 'Connection record not found.',
        );
      }

      final data = linkDoc.data()!;
      final parentUid = (data['parentUid'] as String?)?.trim() ?? '';
      final studentUid = (data['studentUid'] as String?)?.trim() ?? '';
      final currentStatus = AccountLinkStatus.fromRaw(data['status']);

      final expectedPairId = 'link_${studentUid}_$parentUid';
      if (trimmedPairId != expectedPairId) {
        return LinkingActionResult.failure(
          code: StudentLinkingErrorCode.invalidArgument,
          message: 'Invalid connection pair reference.',
        );
      }

      if (studentUid != uid && parentUid != uid) {
        return LinkingActionResult.failure(
          code: StudentLinkingErrorCode.permissionDenied,
          message: 'You are not authorized to unlink this account pair.',
        );
      }

      if (currentStatus != AccountLinkStatus.active) {
        return LinkingActionResult.failure(
          code: StudentLinkingErrorCode.failedPrecondition,
          message: 'Account link is not active.',
        );
      }

      final studentDoc = await FirebaseFirestore.instance
          .collection('students')
          .doc(studentUid)
          .get()
          .timeout(timeout);

      final studentData = studentDoc.data();
      final currentActiveParents = studentData != null && studentData['activeParentUids'] is List
          ? List<String>.from(studentData['activeParentUids'] as List)
          : <String>[];
      final nextActiveParents = currentActiveParents.where((id) => id != parentUid).toList();

      final activeEmergencyCases = studentData != null && studentData['activeEmergencyCaseIds'] is List
          ? List<String>.from(studentData['activeEmergencyCaseIds'] as List)
          : <String>[];
      final pendingEmergencyEvents = studentData != null && studentData['pendingEmergencyEventIds'] is List
          ? List<String>.from(studentData['pendingEmergencyEventIds'] as List)
          : <String>[];

      if (nextActiveParents.isEmpty && (activeEmergencyCases.isNotEmpty || pendingEmergencyEvents.isNotEmpty)) {
        return LinkingActionResult.failure(
          code: StudentLinkingErrorCode.failedPrecondition,
          message: 'Cannot unlink the last active parent while an emergency remains unresolved.',
        );
      }

      final batch = FirebaseFirestore.instance.batch();
      final linkRef = FirebaseFirestore.instance.collection('account_links').doc(trimmedPairId);
      final studentRef = FirebaseFirestore.instance.collection('students').doc(studentUid);

      batch.update(linkRef, {
        'status': 'unlinked',
        'unlinkedAt': FieldValue.serverTimestamp(),
        'unlinkedByUid': uid,
        'updatedAt': FieldValue.serverTimestamp(),
      });

      batch.update(studentRef, {
        'activeParentUids': FieldValue.arrayRemove([parentUid]),
        'updatedAt': FieldValue.serverTimestamp(),
      });

      await batch.commit().timeout(timeout);

      return LinkingActionResult.success(
        pairId: trimmedPairId,
        status: AccountLinkStatus.unlinked,
        activeParentCount: nextActiveParents.length,
      );
    } on TimeoutException {
      return LinkingActionResult.failure(
        code: StudentLinkingErrorCode.timeout,
        message: 'The request timed out. Refreshing your connection status.',
        wasTimeout: true,
      );
    } on FirebaseException catch (e) {
      final mapped = _mapError(e, actionLabel: 'unlink this parent or guardian');
      return LinkingActionResult.failure(
        code: mapped.code,
        message: mapped.message,
      );
    } catch (e) {
      return LinkingActionResult.failure(
        code: StudentLinkingErrorCode.unknown,
        message: 'Unable to unlink this parent or guardian right now.',
      );
    } finally {
      _inFlightPairs.remove(trimmedPairId);
    }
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

  final Map<String, String> _liveParentNameCache = <String, String>{};

  /// Resolves the current authorized live `fullName` from `parents/{parentUid}`.
  /// Retains fallback on error, missing document, empty name, or offline state.
  Future<String?> resolveParentFullName(String parentUid) async {
    final trimmedParentUid = parentUid.trim();
    if (trimmedParentUid.isEmpty) return null;

    final fetchOverride = _fetchParentDocOverride;
    if (fetchOverride != null) {
      try {
        final data = await fetchOverride(trimmedParentUid);
        final rawName = data?['fullName'];
        if (rawName is String && rawName.trim().isNotEmpty) {
          final normalized = rawName.trim();
          _liveParentNameCache[trimmedParentUid] = normalized;
          return normalized;
        }
      } catch (_) {
        // Fallback on error
      }
      return _liveParentNameCache[trimmedParentUid];
    }

    try {
      final parentDoc = await FirebaseFirestore.instance
          .collection('parents')
          .doc(trimmedParentUid)
          .get();
      if (parentDoc.exists && parentDoc.data() != null) {
        final rawName = parentDoc.data()!['fullName'];
        if (rawName is String && rawName.trim().isNotEmpty) {
          final normalized = rawName.trim();
          _liveParentNameCache[trimmedParentUid] = normalized;
          return normalized;
        }
      }
    } catch (_) {
      // Retain cache/fallback on error or offline
    }
    return _liveParentNameCache[trimmedParentUid];
  }

  /// Helper to enrich account link records with authorized live parent names for active links.
  Future<List<AccountLinkRecord>> enrichRecordsWithLiveNames(
    List<AccountLinkRecord> records,
  ) async {
    return Future.wait(records.map((record) async {
      if (record.status != AccountLinkStatus.active || record.parentUid.trim().isEmpty) {
        return record;
      }
      final liveName = await resolveParentFullName(record.parentUid);
      if (liveName != null && liveName.trim().isNotEmpty) {
        return record.copyWith(parentFullName: liveName.trim());
      }
      return record;
    }));
  }

  /// Watches `account_links` scoped strictly by `studentUid == currentStudentUid`
  /// and maintains continuous Firestore snapshot listeners for active linked Parent profiles.
  Stream<StudentLinksSnapshot> watchAccountLinks() {
    if (_isTestEnvironment && _watchLinksOverride == null && _watchParentDocOverride == null) {
      return Stream.value(const StudentLinksSnapshot(links: []));
    }

    late StreamController<StudentLinksSnapshot> controller;
    StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? linksSub;
    StreamSubscription<StudentLinksSnapshot>? overrideSub;
    final Map<String, StreamSubscription<dynamic>> parentSubs = {};
    StudentLinksSnapshot? latestSnapshot;
    List<AccountLinkRecord> latestRawRecords = [];

    void emitEnrichedSnapshot() {
      if (controller.isClosed) return;
      final enriched = latestRawRecords.map((record) {
        if (record.status == AccountLinkStatus.active &&
            record.parentUid.trim().isNotEmpty) {
          final liveName = _liveParentNameCache[record.parentUid.trim()];
          if (liveName != null && liveName.trim().isNotEmpty) {
            return record.copyWith(parentFullName: liveName.trim());
          }
        }
        return record;
      }).toList();

      controller.add(
        StudentLinksSnapshot(
          links: enriched,
          isFromCache: latestSnapshot?.isFromCache ?? false,
          hasPendingWrites: latestSnapshot?.hasPendingWrites ?? false,
        ),
      );
    }

    void updateParentListeners(List<AccountLinkRecord> records) {
      final activeParentUids = records
          .where((r) => r.status == AccountLinkStatus.active && r.parentUid.trim().isNotEmpty)
          .map((r) => r.parentUid.trim())
          .toSet();

      // Cancel obsolete subscriptions for parents no longer active
      final obsoleteUids = parentSubs.keys.where((uid) => !activeParentUids.contains(uid)).toList();
      for (final uid in obsoleteUids) {
        parentSubs[uid]?.cancel();
        parentSubs.remove(uid);
      }

      // Add subscriptions for newly active parents
      for (final pUid in activeParentUids) {
        if (parentSubs.containsKey(pUid)) continue;

        final watchParentOverride = _watchParentDocOverride;
        if (watchParentOverride != null) {
          final sub = watchParentOverride(pUid).listen((data) {
            final rawName = data?['fullName'];
            if (rawName is String && rawName.trim().isNotEmpty) {
              _liveParentNameCache[pUid] = rawName.trim();
              emitEnrichedSnapshot();
            }
          }, onError: (_) {
            // Retain cache/fallback on error
          });
          parentSubs[pUid] = sub;
        } else if (!_isTestEnvironment) {
          try {
            final docRef = FirebaseFirestore.instance.collection('parents').doc(pUid);
            final sub = docRef.snapshots().listen((snap) {
              if (snap.exists && snap.data() != null) {
                final rawName = snap.data()!['fullName'];
                if (rawName is String && rawName.trim().isNotEmpty) {
                  _liveParentNameCache[pUid] = rawName.trim();
                  emitEnrichedSnapshot();
                }
              }
            }, onError: (_) {
              // Retain cache/fallback on error or permission denied
            });
            parentSubs[pUid] = sub;
          } catch (_) {
            // Ignored, fallback retained
          }
        }
      }
    }

    controller = StreamController<StudentLinksSnapshot>(
      onListen: () async {
        final uid = await _resolveUid();
        if (uid == null || uid.isEmpty) {
          if (!controller.isClosed) {
            controller.add(const StudentLinksSnapshot(links: [], isFromCache: true));
          }
          return;
        }

        final watchOverride = _watchLinksOverride;
        if (watchOverride != null) {
          overrideSub = watchOverride(uid).listen(
            (snap) async {
              latestSnapshot = snap;
              latestRawRecords = snap.links;
              await enrichRecordsWithLiveNames(snap.links);
              updateParentListeners(snap.links);
              emitEnrichedSnapshot();
            },
            onError: (err) {
              if (!controller.isClosed) controller.addError(err);
            },
          );
          return;
        }

        final query = FirebaseFirestore.instance
            .collection('account_links')
            .where('studentUid', isEqualTo: uid);

        linksSub = query.snapshots(includeMetadataChanges: true).listen(
          (snapshot) async {
            final records = snapshot.docs
                .map((doc) => AccountLinkRecord.fromMap(doc.data(), fallbackPairId: doc.id))
                .toList();

            latestSnapshot = StudentLinksSnapshot(
              links: records,
              isFromCache: snapshot.metadata.isFromCache,
              hasPendingWrites: snapshot.metadata.hasPendingWrites,
            );
            latestRawRecords = records;

            // One-time initial fetch for any new active parent name
            await enrichRecordsWithLiveNames(records);

            updateParentListeners(records);
            emitEnrichedSnapshot();
          },
          onError: (err) {
            if (!controller.isClosed) controller.addError(err);
          },
        );
      },
      onCancel: () {
        overrideSub?.cancel();
        linksSub?.cancel();
        for (final sub in parentSubs.values) {
          sub.cancel();
        }
        parentSubs.clear();
      },
    );

    return controller.stream;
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

  /// Verifies server-authoritative presence of at least one active Parent connection.
  /// Performs a server-authoritative check of `students/{uid}.activeParentUids`
  /// and distinguishes active parent, confirmed no-parent, and network/auth
  /// unavailability.
  Future<ParentLinkVerificationState> checkActiveParentLinkState({
    Duration timeout = const Duration(seconds: 10),
  }) async {
    try {
      final uid = await _resolveUid();
      if (uid == null || uid.isEmpty) {
        return ParentLinkVerificationState.verificationUnavailable;
      }

      if (_watchStudentDocOverride != null) {
        final snap = await _watchStudentDocOverride(uid).first;
        return snap.activeParentUids.isNotEmpty
            ? ParentLinkVerificationState.activeParentConfirmed
            : ParentLinkVerificationState.noActiveParentConfirmed;
      }

      if (_isTestEnvironment) {
        return ParentLinkVerificationState.verificationUnavailable;
      }

      final snap = await FirebaseFirestore.instance
          .collection('students')
          .doc(uid)
          .get(const GetOptions(source: Source.server))
          .timeout(timeout);

      if (!snap.exists || snap.data() == null) {
        return ParentLinkVerificationState.noActiveParentConfirmed;
      }
      final data = snap.data()!;
      final rawParents = data['activeParentUids'];
      if (rawParents is List) {
        final activeParents = rawParents
            .whereType<String>()
            .where((s) => s.isNotEmpty)
            .toList();
        return activeParents.isNotEmpty
            ? ParentLinkVerificationState.activeParentConfirmed
            : ParentLinkVerificationState.noActiveParentConfirmed;
      }
      return ParentLinkVerificationState.noActiveParentConfirmed;
    } catch (e) {
      debugPrint(
        '[StudentLinkingService] Server active parent verification unavailable: $e',
      );
      return ParentLinkVerificationState.verificationUnavailable;
    }
  }

  /// Convenience boolean wrapper that fails closed (`false`) unless an active
  /// Parent link is confirmed by the server. Used for trip-creation gating.
  Future<bool> verifyActiveParentLink({
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final state = await checkActiveParentLinkState(timeout: timeout);
    return state == ParentLinkVerificationState.activeParentConfirmed;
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
      final enriched = await enrichRecordsWithLiveNames(records);
      return StudentLinksSnapshot(
        links: enriched,
        isFromCache: snapshot.metadata.isFromCache,
        hasPendingWrites: snapshot.metadata.hasPendingWrites,
      );
    } catch (e) {
      developer.log('StudentLinkingService.refreshLinksFromServer error: $e');
      return null;
    }
  }

  ({StudentLinkingErrorCode code, String message}) _mapError(
    FirebaseException e, {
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
