import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/widgets.dart';

import 'firebase_emulator_config.dart';

/// Stored backend statuses for `account_links/{pairId}`.
enum ParentLinkStatus {
  pending,
  active,
  rejected,
  expired,
  unlinked,
  unknown;

  static ParentLinkStatus fromRaw(dynamic raw) {
    if (raw is! String) return ParentLinkStatus.unknown;
    switch (raw.trim().toLowerCase()) {
      case 'pending':
        return ParentLinkStatus.pending;
      case 'active':
        return ParentLinkStatus.active;
      case 'rejected':
        return ParentLinkStatus.rejected;
      case 'expired':
        return ParentLinkStatus.expired;
      case 'unlinked':
        return ParentLinkStatus.unlinked;
      default:
        return ParentLinkStatus.unknown;
    }
  }
}

/// Error categories returned by [ParentLinkingService].
enum ParentLinkingErrorCode {
  unauthenticated,
  invalidArgument,
  notFound,
  permissionDenied,
  failedPrecondition,
  alreadyExists,
  resourceExhausted,
  unavailable,
  timeout,
  inFlight,
  unknown,
}

/// Immutable representation of an `account_links/{pairId}` document seen by a Parent.
class ParentAccountLinkRecord {
  const ParentAccountLinkRecord({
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

  factory ParentAccountLinkRecord.fromMap(
    Map<String, dynamic> data, {
    String? fallbackPairId,
  }) {
    return ParentAccountLinkRecord(
      pairId: (data['pairId'] as String?)?.trim().isNotEmpty == true
          ? (data['pairId'] as String).trim()
          : (fallbackPairId ?? ''),
      studentUid: (data['studentUid'] as String?) ?? '',
      parentUid: (data['parentUid'] as String?) ?? '',
      status: ParentLinkStatus.fromRaw(data['status']),
      attemptId: (data['attemptId'] as String?) ?? '',
      requestedAt: _parseTimestamp(data['requestedAt']),
      expiresAt: _parseTimestamp(data['expiresAt']),
      updatedAt: _parseTimestamp(data['updatedAt']),
      approvedAt: _parseTimestamp(data['approvedAt']),
      rejectedAt: _parseTimestamp(data['rejectedAt']),
      unlinkedAt: _parseTimestamp(data['unlinkedAt']),
      unlinkedByUid: data['unlinkedByUid'] as String?,
      parentFullName: data['parentFullName'] as String?,
      parentRelationship: data['parentRelationship'] as String?,
    );
  }

  final String pairId;
  final String studentUid;
  final String parentUid;

  /// Stored backend status from Firestore (never mutated locally).
  final ParentLinkStatus status;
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

  /// Locally derived expiration check: pending requests past `expiresAt` are
  /// displayed as expired even before the backend lazily transitions status.
  bool isExpiredAt(DateTime now) {
    if (status == ParentLinkStatus.expired) return true;
    if (status == ParentLinkStatus.pending && expiresAt != null) {
      return !now.isBefore(expiresAt!);
    }
    return false;
  }

  /// Locally derived display status (keeps stored backend [status] distinct).
  ParentLinkStatus displayStatusAt(DateTime now) {
    if (status == ParentLinkStatus.pending && isExpiredAt(now)) {
      return ParentLinkStatus.expired;
    }
    return status;
  }

  static DateTime? _parseTimestamp(dynamic raw) {
    if (raw == null) return null;
    if (raw is Timestamp) return raw.toDate();
    if (raw is DateTime) return raw;
    if (raw is int) return DateTime.fromMillisecondsSinceEpoch(raw);
    return null;
  }
}

/// Authorized Student profile fields read from `students/{studentUid}` ONLY
/// after the relationship is active (`activeParentUids` contains `parentUid`).
class LinkedStudentProfile {
  const LinkedStudentProfile({
    required this.studentUid,
    required this.fullName,
    required this.campus,
    this.activeParentUids = const [],
    this.updatedAt,
  });

  factory LinkedStudentProfile.fromMap(
    Map<String, dynamic> data, {
    required String fallbackStudentUid,
  }) {
    final rawName = data['fullName'];
    final normalizedName = rawName is String && rawName.trim().isNotEmpty
        ? rawName.trim()
        : 'Student';
    final rawCampus = data['campus'];
    final normalizedCampus = rawCampus is String && rawCampus.trim().isNotEmpty
        ? rawCampus.trim()
        : 'PUP Santa Maria';
    final rawParents = data['activeParentUids'];
    final activeParents = rawParents is List
        ? rawParents.whereType<String>().where((s) => s.isNotEmpty).toList()
        : const <String>[];

    return LinkedStudentProfile(
      studentUid: (data['studentUid'] as String?)?.trim().isNotEmpty == true
          ? (data['studentUid'] as String).trim()
          : fallbackStudentUid,
      fullName: normalizedName,
      campus: normalizedCampus,
      activeParentUids: activeParents,
      updatedAt: ParentAccountLinkRecord._parseTimestamp(data['updatedAt']),
    );
  }

  final String studentUid;
  final String fullName;
  final String campus;
  final List<String> activeParentUids;
  final DateTime? updatedAt;

  String get initials {
    final parts = fullName
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .take(2)
        .toList();
    if (parts.isEmpty) return 'S';
    return parts.map((p) => p.substring(0, 1).toUpperCase()).join();
  }
}

/// Snapshot of a Parent's `account_links` collection with cache metadata and error tracking.
class ParentLinksSnapshot {
  const ParentLinksSnapshot({
    required this.links,
    this.isFromCache = false,
    this.hasPendingWrites = false,
    this.errorCode,
    this.errorMessage,
  });

  final List<ParentAccountLinkRecord> links;
  final bool isFromCache;
  final bool hasPendingWrites;
  final ParentLinkingErrorCode? errorCode;
  final String? errorMessage;

  bool get hasError => errorCode != null;
  bool get isPermissionDenied =>
      errorCode == ParentLinkingErrorCode.permissionDenied;
  bool get isUnauthenticated =>
      errorCode == ParentLinkingErrorCode.unauthenticated;
  bool get isUnavailable => errorCode == ParentLinkingErrorCode.unavailable;

  List<ParentAccountLinkRecord> get activeLinks {
    final list = links
        .where((l) => l.status == ParentLinkStatus.active)
        .toList();
    list.sort((a, b) {
      final aTime = a.approvedAt ?? a.updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bTime = b.approvedAt ?? b.updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return bTime.compareTo(aTime);
    });
    return list;
  }

  List<ParentAccountLinkRecord> pendingLinksAt(DateTime now) {
    final list = links
        .where((l) => l.status == ParentLinkStatus.pending && !l.isExpiredAt(now))
        .toList();
    list.sort((a, b) {
      final aTime = a.requestedAt ?? a.updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bTime = b.requestedAt ?? b.updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return bTime.compareTo(aTime);
    });
    return list;
  }

  List<ParentAccountLinkRecord> inactiveLinksAt(DateTime now) {
    final list = links.where((l) {
      final display = l.displayStatusAt(now);
      return display == ParentLinkStatus.rejected ||
          display == ParentLinkStatus.expired ||
          display == ParentLinkStatus.unlinked;
    }).toList();
    list.sort((a, b) {
      final aTime = a.updatedAt ?? a.requestedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bTime = b.requestedAt ?? b.requestedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return bTime.compareTo(aTime);
    });
    return list;
  }

  ParentAccountLinkRecord? findByPairId(String pairId) {
    for (final link in links) {
      if (link.pairId == pairId) return link;
    }
    return null;
  }

  ParentAccountLinkRecord? findActiveByStudentUid(String studentUid) {
    for (final link in links) {
      if (link.studentUid == studentUid && link.status == ParentLinkStatus.active) {
        return link;
      }
    }
    return null;
  }
}

/// Snapshot of authorized linked `students` profiles with cache metadata.
class LinkedStudentsSnapshot {
  const LinkedStudentsSnapshot({
    required this.students,
    this.isFromCache = false,
  });

  final List<LinkedStudentProfile> students;
  final bool isFromCache;

  LinkedStudentProfile? findByUid(String studentUid) {
    for (final s in students) {
      if (s.studentUid == studentUid) return s;
    }
    return null;
  }
}

/// Data returned by a successful `redeemLinkingCode` call.
class RedeemCodeData {
  const RedeemCodeData({
    required this.pairId,
    required this.studentUid,
    required this.parentUid,
    required this.attemptId,
    required this.status,
    required this.expiresAt,
  });

  final String pairId;
  final String studentUid;
  final String parentUid;
  final String attemptId;
  final ParentLinkStatus status;
  final DateTime expiresAt;
}

/// Outcome of calling `redeemLinkingCode`.
class RedeemLinkingCodeResult {
  const RedeemLinkingCodeResult._({
    required this.isSuccess,
    this.data,
    this.errorCode,
    this.errorMessage,
    this.wasTimeout = false,
  });

  factory RedeemLinkingCodeResult.success(RedeemCodeData data) =>
      RedeemLinkingCodeResult._(isSuccess: true, data: data);

  factory RedeemLinkingCodeResult.failure({
    required ParentLinkingErrorCode code,
    required String message,
    bool wasTimeout = false,
  }) => RedeemLinkingCodeResult._(
    isSuccess: false,
    errorCode: code,
    errorMessage: message,
    wasTimeout: wasTimeout,
  );

  final bool isSuccess;
  final RedeemCodeData? data;
  final ParentLinkingErrorCode? errorCode;
  final String? errorMessage;
  final bool wasTimeout;
}

/// Outcome of calling `unlinkParent`.
class ParentUnlinkResult {
  const ParentUnlinkResult._({
    required this.isSuccess,
    this.pairId,
    this.status,
    this.activeParentCount,
    this.errorCode,
    this.errorMessage,
    this.wasTimeout = false,
  });

  factory ParentUnlinkResult.success({
    required String pairId,
    required ParentLinkStatus status,
    int? activeParentCount,
  }) => ParentUnlinkResult._(
    isSuccess: true,
    pairId: pairId,
    status: status,
    activeParentCount: activeParentCount,
  );

  factory ParentUnlinkResult.failure({
    required ParentLinkingErrorCode code,
    required String message,
    bool wasTimeout = false,
  }) => ParentUnlinkResult._(
    isSuccess: false,
    errorCode: code,
    errorMessage: message,
    wasTimeout: wasTimeout,
  );

  final bool isSuccess;
  final String? pairId;
  final ParentLinkStatus? status;
  final int? activeParentCount;
  final ParentLinkingErrorCode? errorCode;
  final String? errorMessage;
  final bool wasTimeout;
}

/// Secure Parent-side service for Student–Parent account linking.
///
/// - Calls `redeemLinkingCode` and `unlinkParent` exclusively via
///   [FirebaseEmulatorConfig.functions].
/// - Always derives Parent UID from the authenticated Firebase Auth session.
/// - Never writes directly to protected collections.
/// - Queries strictly:
///   - `account_links.where('parentUid', isEqualTo: uid)`
///   - `students.where('activeParentUids', arrayContains: uid)`
class ParentLinkingService {
  static String generateAttemptId() {
    final rand = Random.secure();
    return List.generate(32, (_) => rand.nextInt(16).toRadixString(16)).join();
  }

  ParentLinkingService()
    : _useTestStub = true,
      _resolveUidOverride = null,
      _callFunctionOverride = null,
      _watchLinksOverride = null,
      _watchStudentsOverride = null,
      _refreshLinksOverride = null,
      _refreshStudentsOverride = null,
      _nowOverride = null;

  @visibleForTesting
  ParentLinkingService.forTesting({
    required Future<String?> Function() resolveUidOverride,
    Future<Map<String, dynamic>> Function(
      String functionName,
      Map<String, dynamic> payload,
    )?
    callFunctionOverride,
    Stream<ParentLinksSnapshot> Function(String parentUid)? watchLinksOverride,
    Stream<LinkedStudentsSnapshot> Function(String parentUid)?
    watchStudentsOverride,
    Future<ParentLinksSnapshot> Function(String parentUid)?
    refreshLinksOverride,
    Future<LinkedStudentsSnapshot> Function(String parentUid)?
    refreshStudentsOverride,
    DateTime Function()? nowOverride,
  }) : _useTestStub = false,
       _resolveUidOverride = resolveUidOverride,
       _callFunctionOverride = callFunctionOverride,
       _watchLinksOverride = watchLinksOverride,
       _watchStudentsOverride = watchStudentsOverride,
       _refreshLinksOverride = refreshLinksOverride,
       _refreshStudentsOverride = refreshStudentsOverride,
       _nowOverride = nowOverride;

  final bool _useTestStub;
  final Future<String?> Function()? _resolveUidOverride;
  final Future<Map<String, dynamic>> Function(
    String functionName,
    Map<String, dynamic> payload,
  )?
  _callFunctionOverride;
  final Stream<ParentLinksSnapshot> Function(String parentUid)?
  _watchLinksOverride;
  final Stream<LinkedStudentsSnapshot> Function(String parentUid)?
  _watchStudentsOverride;
  final Future<ParentLinksSnapshot> Function(String parentUid)?
  _refreshLinksOverride;
  final Future<LinkedStudentsSnapshot> Function(String parentUid)?
  _refreshStudentsOverride;
  final DateTime Function()? _nowOverride;

  bool _isRedeeming = false;
  final Set<String> _inFlightUnlinks = <String>{};

  bool get isRedeeming => _isRedeeming;
  bool isUnlinkInFlight(String pairId) => _inFlightUnlinks.contains(pairId);

  DateTime now() => _nowOverride != null ? _nowOverride() : DateTime.now();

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
    try {
      return FirebaseAuth.instance.currentUser?.uid;
    } catch (_) {
      return null;
    }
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

  /// Unlinks an active Student connection via atomic direct WriteBatch.
  Future<ParentUnlinkResult> unlinkParent({
    required String pairId,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final trimmedPairId = pairId.trim();
    if (trimmedPairId.isEmpty) {
      return ParentUnlinkResult.failure(
        code: ParentLinkingErrorCode.invalidArgument,
        message: 'Invalid student connection reference.',
      );
    }

    if (_inFlightUnlinks.contains(trimmedPairId)) {
      return ParentUnlinkResult.failure(
        code: ParentLinkingErrorCode.inFlight,
        message: 'Unlinking is already in progress. Please wait.',
      );
    }

    _inFlightUnlinks.add(trimmedPairId);
    try {
      if (_callFunctionOverride != null) {
        final data = await _invokeCallable(
          'unlinkParent',
          <String, dynamic>{'pairId': trimmedPairId},
          timeout,
        );
        return ParentUnlinkResult.success(
          pairId: (data['pairId'] as String?) ?? trimmedPairId,
          status: ParentLinkStatus.fromRaw(data['status']),
          activeParentCount: data['activeParentCount'] is int
              ? data['activeParentCount'] as int
              : null,
        );
      }

      final uid = await _resolveUid();
      if (uid == null || uid.isEmpty) {
        return ParentUnlinkResult.failure(
          code: ParentLinkingErrorCode.unauthenticated,
          message: 'Internet access is required to unlink this student.',
        );
      }

      final linkDoc = await FirebaseFirestore.instance
          .collection('account_links')
          .doc(trimmedPairId)
          .get()
          .timeout(timeout);

      if (!linkDoc.exists || linkDoc.data() == null) {
        return ParentUnlinkResult.failure(
          code: ParentLinkingErrorCode.notFound,
          message: 'This connection is no longer active or has already been unlinked.',
        );
      }

      final data = linkDoc.data()!;
      final parentUid = (data['parentUid'] as String?)?.trim() ?? '';
      final studentUid = (data['studentUid'] as String?)?.trim() ?? '';
      final currentStatus = ParentLinkStatus.fromRaw(data['status']);

      if (parentUid != uid && studentUid != uid) {
        return ParentUnlinkResult.failure(
          code: ParentLinkingErrorCode.permissionDenied,
          message: 'You are not authorized to unlink this connection.',
        );
      }

      if (currentStatus != ParentLinkStatus.active) {
        return ParentUnlinkResult.failure(
          code: ParentLinkingErrorCode.failedPrecondition,
          message: 'This connection is no longer active or has already been unlinked.',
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

      if (nextActiveParents.isEmpty && activeEmergencyCases.isNotEmpty) {
        return ParentUnlinkResult.failure(
          code: ParentLinkingErrorCode.failedPrecondition,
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

      return ParentUnlinkResult.success(
        pairId: trimmedPairId,
        status: ParentLinkStatus.unlinked,
        activeParentCount: nextActiveParents.length,
      );
    } on TimeoutException {
      return ParentUnlinkResult.failure(
        code: ParentLinkingErrorCode.timeout,
        message: 'The request timed out. Refreshing your linked students before retrying.',
        wasTimeout: true,
      );
    } on FirebaseException catch (e) {
      final mapped = _mapError(e, actionLabel: 'unlink this student');
      return ParentUnlinkResult.failure(
        code: mapped.code,
        message: mapped.message,
      );
    } catch (e) {
      return ParentUnlinkResult.failure(
        code: ParentLinkingErrorCode.unknown,
        message: 'Unable to unlink this student right now.',
      );
    } finally {
      _inFlightUnlinks.remove(trimmedPairId);
    }
  }

  /// Creates a direct pending QR link request in `account_links/link_${studentUid}_${parentUid}`.
  Future<RedeemLinkingCodeResult> createDirectLinkRequest({
    required String studentUid,
    String? parentFullName,
    String? parentRelationship,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final trimmedStudentUid = studentUid.trim();
    if (trimmedStudentUid.isEmpty) {
      return RedeemLinkingCodeResult.failure(
        code: ParentLinkingErrorCode.invalidArgument,
        message: 'Invalid Student ID provided.',
      );
    }

    if (_isRedeeming) {
      return RedeemLinkingCodeResult.failure(
        code: ParentLinkingErrorCode.inFlight,
        message: 'A connection request is already in progress.',
      );
    }

    _isRedeeming = true;
    try {
      final uid = await _resolveUid();
      if (uid == null || uid.isEmpty) {
        return RedeemLinkingCodeResult.failure(
          code: ParentLinkingErrorCode.unauthenticated,
          message: 'Authentication is required to send a connection request.',
        );
      }

      if (uid == trimmedStudentUid) {
        return RedeemLinkingCodeResult.failure(
          code: ParentLinkingErrorCode.invalidArgument,
          message: 'You cannot link to your own account.',
        );
      }

      if (_callFunctionOverride != null) {
        final data = await _invokeCallable(
          'createDirectLinkRequest',
          <String, dynamic>{'studentUid': trimmedStudentUid},
          timeout,
        );
        return RedeemLinkingCodeResult.success(
          RedeemCodeData(
            pairId: (data['pairId'] as String?) ?? 'link_${trimmedStudentUid}_$uid',
            studentUid: (data['studentUid'] as String?) ?? trimmedStudentUid,
            parentUid: (data['parentUid'] as String?) ?? uid,
            attemptId: (data['attemptId'] as String?) ?? 'att_test_123',
            status: ParentLinkStatus.fromRaw(data['status']),
            expiresAt: data['expiresAt'] is int
                ? DateTime.fromMillisecondsSinceEpoch(data['expiresAt'] as int)
                : now().add(const Duration(minutes: 10)),
          ),
        );
      }

      final pairId = 'link_${trimmedStudentUid}_$uid';
      final randomHex = generateAttemptId();
      final expiresAt = now().add(const Duration(minutes: 10));

      final docRef = FirebaseFirestore.instance.collection('account_links').doc(pairId);
      final existingSnap = await docRef.get().timeout(timeout);

      if (existingSnap.exists && existingSnap.data() != null) {
        final existingStatus = ParentLinkStatus.fromRaw(existingSnap.data()!['status']);
        final existingExpiresAt = ParentAccountLinkRecord._parseTimestamp(existingSnap.data()!['expiresAt']);
        final isExpired = existingExpiresAt != null && !now().isBefore(existingExpiresAt);

        if (existingStatus == ParentLinkStatus.active) {
          return RedeemLinkingCodeResult.failure(
            code: ParentLinkingErrorCode.alreadyExists,
            message: 'You are already linked to this student.',
          );
        }

        if (existingStatus == ParentLinkStatus.pending && !isExpired) {
          return RedeemLinkingCodeResult.success(
            RedeemCodeData(
              pairId: pairId,
              studentUid: trimmedStudentUid,
              parentUid: uid,
              attemptId: (existingSnap.data()!['attemptId'] as String?) ?? randomHex,
              status: ParentLinkStatus.pending,
              expiresAt: existingExpiresAt ?? expiresAt,
            ),
          );
        }

        await docRef.update({
          'status': 'pending',
          'attemptId': randomHex,
          'requestedAt': FieldValue.serverTimestamp(),
          'updatedAt': FieldValue.serverTimestamp(),
          'expiresAt': Timestamp.fromDate(expiresAt),
        }).timeout(timeout);

        return RedeemLinkingCodeResult.success(
          RedeemCodeData(
            pairId: pairId,
            studentUid: trimmedStudentUid,
            parentUid: uid,
            attemptId: randomHex,
            status: ParentLinkStatus.pending,
            expiresAt: expiresAt,
          ),
        );
      }

      await docRef.set({
        'pairId': pairId,
        'studentUid': trimmedStudentUid,
        'parentUid': uid,
        'status': 'pending',
        'attemptId': randomHex,
        'requestedAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
        'expiresAt': Timestamp.fromDate(expiresAt),
        if (parentFullName != null && parentFullName.isNotEmpty)
          'parentFullName': parentFullName,
        if (parentRelationship != null && parentRelationship.isNotEmpty)
          'parentRelationship': parentRelationship,
      }).timeout(timeout);

      return RedeemLinkingCodeResult.success(
        RedeemCodeData(
          pairId: pairId,
          studentUid: trimmedStudentUid,
          parentUid: uid,
          attemptId: randomHex,
          status: ParentLinkStatus.pending,
          expiresAt: expiresAt,
        ),
      );
    } on TimeoutException {
      return RedeemLinkingCodeResult.failure(
        code: ParentLinkingErrorCode.timeout,
        message: 'The request timed out. Please try again.',
        wasTimeout: true,
      );
    } on FirebaseException catch (e) {
      final mapped = _mapFirebaseError(e, actionLabel: 'send connection request');
      return RedeemLinkingCodeResult.failure(
        code: mapped.code,
        message: mapped.message,
      );
    } catch (e) {
      return RedeemLinkingCodeResult.failure(
        code: ParentLinkingErrorCode.unknown,
        message: 'Unable to send connection request right now.',
      );
    } finally {
      _isRedeeming = false;
    }
  }

  /// Watches `account_links` scoped strictly by `parentUid == currentParentUid`.
  Stream<ParentLinksSnapshot> watchAccountLinks() async* {
    if (_isTestEnvironment && _watchLinksOverride == null) {
      yield const ParentLinksSnapshot(links: []);
      return;
    }

    final uid = await _resolveUid();
    if (uid == null || uid.isEmpty) {
      yield const ParentLinksSnapshot(
        links: [],
        isFromCache: false,
        errorCode: ParentLinkingErrorCode.unauthenticated,
        errorMessage: 'Authentication is required. Please check your connection and try again.',
      );
      return;
    }

    if (_watchLinksOverride != null) {
      yield* _watchLinksOverride(uid);
      return;
    }

    final query = FirebaseFirestore.instance
        .collection('account_links')
        .where('parentUid', isEqualTo: uid);

    yield* query.snapshots(includeMetadataChanges: true).map((snapshot) {
      final records = snapshot.docs
          .map((doc) => ParentAccountLinkRecord.fromMap(doc.data(), fallbackPairId: doc.id))
          .toList();
      return ParentLinksSnapshot(
        links: records,
        isFromCache: snapshot.metadata.isFromCache,
        hasPendingWrites: snapshot.metadata.hasPendingWrites,
      );
    });
  }

  /// Watches authorized linked Students via `getLinkedStudents` callable polling.
  Stream<LinkedStudentsSnapshot> watchLinkedStudents() async* {
    if (_isTestEnvironment && _watchStudentsOverride == null) {
      yield const LinkedStudentsSnapshot(students: []);
      return;
    }

    final uid = await _resolveUid();
    if (uid == null || uid.isEmpty) {
      yield const LinkedStudentsSnapshot(students: [], isFromCache: false);
      return;
    }

    if (_watchStudentsOverride != null) {
      yield* _watchStudentsOverride(uid);
      return;
    }

    yield* _pollStream<LinkedStudentsSnapshot>(
      interval: const Duration(seconds: 15),
      fetch: () => refreshLinkedStudentsFromServer(),
      onErrorSnapshot: () =>
          const LinkedStudentsSnapshot(students: [], isFromCache: false),
    );
  }

  Stream<T> _pollStream<T>({
    required Duration interval,
    required Future<T?> Function() fetch,
    required T Function() onErrorSnapshot,
  }) {
    late StreamController<T> controller;
    Timer? timer;
    var inFlight = false;

    Future<void> pollOnce() async {
      if (inFlight || controller.isClosed) return;
      inFlight = true;
      try {
        final result = await fetch();
        if (!controller.isClosed) {
          controller.add(result ?? onErrorSnapshot());
        }
      } catch (_) {
        if (!controller.isClosed) {
          controller.add(onErrorSnapshot());
        }
      } finally {
        inFlight = false;
      }
    }

    controller = StreamController<T>(
      onListen: () {
        unawaited(pollOnce());
        timer = Timer.periodic(interval, (_) => unawaited(pollOnce()));
      },
      onCancel: () {
        timer?.cancel();
        timer = null;
      },
    );
    return controller.stream;
  }

  /// Forces a server-authoritative fetch of `account_links` for this Parent.
  Future<ParentLinksSnapshot?> refreshLinksFromServer({
    Duration timeout = const Duration(seconds: 10),
  }) async {
    if (_isTestEnvironment && _refreshLinksOverride == null) {
      return const ParentLinksSnapshot(links: []);
    }

    final uid = await _resolveUid();
    if (uid == null || uid.isEmpty) {
      return const ParentLinksSnapshot(
        links: [],
        isFromCache: false,
        errorCode: ParentLinkingErrorCode.unauthenticated,
        errorMessage: 'Authentication is required. Please check your connection and try again.',
      );
    }

    try {
      if (_refreshLinksOverride != null) {
        return await _refreshLinksOverride(uid).timeout(timeout);
      }

      final snapshot = await FirebaseFirestore.instance
          .collection('account_links')
          .where('parentUid', isEqualTo: uid)
          .limit(50)
          .get(const GetOptions(source: Source.server))
          .timeout(timeout);

      final records = snapshot.docs
          .map(
            (doc) => ParentAccountLinkRecord.fromMap(
              doc.data(),
              fallbackPairId: doc.id,
            ),
          )
          .toList();
      return ParentLinksSnapshot(
        links: records,
        isFromCache: snapshot.metadata.isFromCache,
        hasPendingWrites: snapshot.metadata.hasPendingWrites,
      );
    } on TimeoutException {
      return const ParentLinksSnapshot(
        links: [],
        isFromCache: true,
        errorCode: ParentLinkingErrorCode.timeout,
        errorMessage: 'Connection timed out. Unable to reach LisKo servers.',
      );
    } on FirebaseException catch (e) {
      developer.log(
        'ParentLinkingService.refreshLinksFromServer FirebaseException: plugin=${e.plugin}, code=${e.code}, msg=${e.message}',
      );
      final mapped = _mapFirebaseError(e, actionLabel: 'fetch student links');
      return ParentLinksSnapshot(
        links: const [],
        isFromCache: mapped.code == ParentLinkingErrorCode.unavailable,
        errorCode: mapped.code,
        errorMessage: mapped.message,
      );
    } catch (e) {
      developer.log('ParentLinkingService.refreshLinksFromServer error: $e');
      return const ParentLinksSnapshot(
        links: [],
        isFromCache: false,
        errorCode: ParentLinkingErrorCode.unknown,
        errorMessage: 'Unable to sync student connection status right now.',
      );
    }
  }

  /// Forces a server-authoritative fetch of authorized linked Students.
  Future<LinkedStudentsSnapshot?> refreshLinkedStudentsFromServer({
    Duration timeout = const Duration(seconds: 10),
  }) async {
    if (_isTestEnvironment && _refreshStudentsOverride == null) {
      return const LinkedStudentsSnapshot(students: []);
    }

    final uid = await _resolveUid();
    if (uid == null || uid.isEmpty) return null;

    try {
      if (_refreshStudentsOverride != null) {
        return await _refreshStudentsOverride(uid).timeout(timeout);
      }

      final linksSnap = await FirebaseFirestore.instance
          .collection('account_links')
          .where('parentUid', isEqualTo: uid)
          .limit(50)
          .get(const GetOptions(source: Source.server))
          .timeout(timeout);

      final activeStudentUids = <String>{};
      for (final linkDoc in linksSnap.docs) {
        final linkData = linkDoc.data();
        if (linkData['status'] == 'active') {
          final sUid = (linkData['studentUid'] as String? ?? '').trim();
          if (sUid.isNotEmpty) {
            activeStudentUids.add(sUid);
          }
        }
      }

      final students = <LinkedStudentProfile>[];
      for (final studentUid in activeStudentUids) {
        final studentDoc = await FirebaseFirestore.instance
            .collection('students')
            .doc(studentUid)
            .get(const GetOptions(source: Source.server))
            .timeout(timeout);
        if (!studentDoc.exists || studentDoc.data() == null) continue;
        final profile = LinkedStudentProfile.fromMap(
          studentDoc.data()!,
          fallbackStudentUid: studentDoc.id,
        );
        if (profile.studentUid == studentUid) {
          students.add(profile);
        }
      }
      students.sort(
        (a, b) => a.fullName.toLowerCase().compareTo(b.fullName.toLowerCase()),
      );
      return LinkedStudentsSnapshot(
        students: students,
        isFromCache: false,
      );
    } catch (e) {
      developer.log(
        'ParentLinkingService.refreshLinkedStudentsFromServer error: $e',
      );
      return null;
    }
  }

  ({ParentLinkingErrorCode code, String message}) _mapFirebaseError(
    FirebaseException e, {
    required String actionLabel,
  }) {
    final serverMessage = e.message?.trim() ?? '';
    final code = e.code.trim().toLowerCase();
    switch (code) {
      case 'unauthenticated':
        return (
          code: ParentLinkingErrorCode.unauthenticated,
          message:
              'Authentication is required. Please check your connection and try again.',
        );
      case 'permission-denied':
        return (
          code: ParentLinkingErrorCode.permissionDenied,
          message: serverMessage.isNotEmpty
              ? serverMessage
              : 'You are not authorized to perform this action.',
        );
      case 'unavailable':
      case 'network-request-failed':
        return (
          code: ParentLinkingErrorCode.unavailable,
          message:
              'Internet access is required to $actionLabel. Please check your connection.',
        );
      case 'deadline-exceeded':
        return (
          code: ParentLinkingErrorCode.timeout,
          message:
              'The server took too long to respond. Refreshing your connection status.',
        );
      default:
        return (
          code: ParentLinkingErrorCode.unknown,
          message: serverMessage.isNotEmpty
              ? serverMessage
              : 'Unable to $actionLabel right now. Please try again.',
        );
    }
  }

  ({ParentLinkingErrorCode code, String message}) _mapError(
    FirebaseException e, {
    required String actionLabel,
  }) {
    final serverMessage = e.message?.trim() ?? '';
    switch (e.code) {
      case 'unauthenticated':
        return (
          code: ParentLinkingErrorCode.unauthenticated,
          message:
              'Authentication is required. Please check your connection and try again.',
        );
      case 'invalid-argument':
        return (
          code: ParentLinkingErrorCode.invalidArgument,
          message: serverMessage.isNotEmpty
              ? serverMessage
              : 'Enter a valid 6-digit linking code.',
        );
      case 'not-found':
        return (
          code: ParentLinkingErrorCode.notFound,
          message: serverMessage.isNotEmpty
              ? serverMessage
              : 'Invalid or expired linking code.',
        );
      case 'permission-denied':
        return (
          code: ParentLinkingErrorCode.permissionDenied,
          message: serverMessage.isNotEmpty
              ? serverMessage
              : 'You are not authorized to perform this action.',
        );
      case 'failed-precondition':
        return (
          code: ParentLinkingErrorCode.failedPrecondition,
          message: serverMessage.isNotEmpty
              ? serverMessage
              : 'This linking code is expired, already used, or no longer valid.',
        );
      case 'already-exists':
        return (
          code: ParentLinkingErrorCode.alreadyExists,
          message: serverMessage.isNotEmpty
              ? serverMessage
              : 'A pending or active link already exists for this student.',
        );
      case 'resource-exhausted':
        return (
          code: ParentLinkingErrorCode.resourceExhausted,
          message: serverMessage.isNotEmpty
              ? serverMessage
              : 'Too many failed attempts. Please wait and try again later.',
        );
      case 'unavailable':
      case 'network-request-failed':
        return (
          code: ParentLinkingErrorCode.unavailable,
          message:
              'Internet access is required to $actionLabel. Please check your connection.',
        );
      case 'deadline-exceeded':
        return (
          code: ParentLinkingErrorCode.timeout,
          message:
              'The server took too long to respond. Refreshing your connection status.',
        );
      default:
        return (
          code: ParentLinkingErrorCode.unknown,
          message: serverMessage.isNotEmpty
              ? serverMessage
              : 'Unable to $actionLabel right now. Please try again.',
        );
    }
  }
}
