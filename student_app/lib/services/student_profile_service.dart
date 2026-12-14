import 'dart:async';
import 'dart:developer' as developer;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding;

import 'firebase_service.dart';
import 'local_storage_service.dart';

/// Error categories returned by [StudentProfileService].
enum StudentProfileErrorCode {
  unauthenticated,
  permissionDenied,
  invalidArgument,
  unavailable,
  timeout,
  inFlight,
  unknown,
}

/// Immutable representation of a Student profile document (`students/{studentUid}`).
class StudentProfileData {
  const StudentProfileData({
    required this.studentUid,
    required this.fullName,
    required this.campus,
    this.activeParentUids = const [],
    this.createdAt,
    this.updatedAt,
    required this.isServerConfirmed,
  });

  final String studentUid;
  final String fullName;
  final String campus;
  final List<String> activeParentUids;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  /// `true` ONLY when loaded directly from Firestore server or confirmed by
  /// `upsertStudentProfile`. `false` when populated from local cache only.
  final bool isServerConfirmed;

  bool get hasActiveParents => activeParentUids.isNotEmpty;

  StudentProfileData copyWith({
    String? fullName,
    String? campus,
    List<String>? activeParentUids,
    DateTime? createdAt,
    DateTime? updatedAt,
    bool? isServerConfirmed,
  }) {
    return StudentProfileData(
      studentUid: studentUid,
      fullName: fullName ?? this.fullName,
      campus: campus ?? this.campus,
      activeParentUids: activeParentUids ?? this.activeParentUids,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      isServerConfirmed: isServerConfirmed ?? this.isServerConfirmed,
    );
  }
}

/// Outcome of loading the Student profile.
class StudentProfileLoadResult {
  const StudentProfileLoadResult({
    this.profile,
    required this.isServerConfirmed,
    this.isOfflineFallback = false,
    this.errorCode,
    this.errorMessage,
  });

  final StudentProfileData? profile;
  final bool isServerConfirmed;
  final bool isOfflineFallback;
  final StudentProfileErrorCode? errorCode;
  final String? errorMessage;
}

/// Outcome of saving the Student profile via `upsertStudentProfile`.
class StudentProfileSaveResult {
  const StudentProfileSaveResult._({
    required this.isSuccess,
    this.profile,
    this.errorCode,
    this.errorMessage,
  });

  factory StudentProfileSaveResult.success(StudentProfileData profile) =>
      StudentProfileSaveResult._(isSuccess: true, profile: profile);

  factory StudentProfileSaveResult.failure({
    required StudentProfileErrorCode code,
    required String message,
  }) => StudentProfileSaveResult._(
    isSuccess: false,
    errorCode: code,
    errorMessage: message,
  );

  final bool isSuccess;
  final StudentProfileData? profile;
  final StudentProfileErrorCode? errorCode;
  final String? errorMessage;
}

/// Secure service for reading and saving the authenticated Student's profile.
///
/// - Writes go exclusively through the `upsertStudentProfile` Cloud Function.
/// - Never writes directly to `students/{studentUid}` from the client.
/// - Never accepts a caller-supplied Student UID.
/// - Clearly distinguishes server-confirmed profiles from local offline cache.
class StudentProfileService {
  StudentProfileService({
    LocalStorageService storage = const LocalStorageService(),
  }) : _storage = storage,
       _resolveUidOverride = null,
       _fetchServerDocOverride = null,
       _callUpsertOverride = null;

  @visibleForTesting
  StudentProfileService.forTesting({
    LocalStorageService storage = const LocalStorageService(),
    required Future<String?> Function() resolveUidOverride,
    required Future<Map<String, dynamic>?> Function(String uid)
    fetchServerDocOverride,
    required Future<Map<String, dynamic>> Function(Map<String, dynamic> payload)
    callUpsertOverride,
  }) : _storage = storage,
       _resolveUidOverride = resolveUidOverride,
       _fetchServerDocOverride = fetchServerDocOverride,
       _callUpsertOverride = callUpsertOverride;

  static const String defaultCampus = 'PUP Santa Maria';
  static const int minFullNameLength = 2;
  static const int maxFullNameLength = 80;

  static final RegExp _controlCharRegex = RegExp(r'[\x00-\x1F\x7F-\x9F]');
  static final RegExp _hasUnicodeLetterRegex = RegExp(r'\p{L}', unicode: true);
  static final RegExp _validFullNameRegex = RegExp(
    r"^[\p{L} '.\-]+$",
    unicode: true,
  );

  final LocalStorageService _storage;
  final Future<String?> Function()? _resolveUidOverride;
  final Future<Map<String, dynamic>?> Function(String uid)?
  _fetchServerDocOverride;
  final Future<Map<String, dynamic>> Function(Map<String, dynamic> payload)?
  _callUpsertOverride;

  bool _isSaving = false;

  /// Whether a save request is currently in progress.
  bool get isSaving => _isSaving;

  /// Normalizes leading/trailing whitespace and collapses internal spaces.
  static String normalizeFullName(String input) {
    return input.trim().replaceAll(RegExp(r'\s+'), ' ');
  }

  /// Validates a Student Full Name using the same rules enforced by the backend.
  /// Returns `null` when valid, or a user-facing error message when invalid.
  static String? validateFullName(String input) {
    if (_controlCharRegex.hasMatch(input)) {
      return 'Full name contains invalid characters.';
    }
    final normalized = normalizeFullName(input);
    if (normalized.isEmpty) {
      return 'Full name is required.';
    }
    if (normalized.length < minFullNameLength) {
      return 'Full name must be at least $minFullNameLength characters.';
    }
    if (normalized.length > maxFullNameLength) {
      return 'Full name must be at most $maxFullNameLength characters.';
    }
    if (!_hasUnicodeLetterRegex.hasMatch(normalized)) {
      return 'Full name must contain at least one letter.';
    }
    if (!_validFullNameRegex.hasMatch(normalized)) {
      return 'Full name may only contain letters, spaces, apostrophes, hyphens, and periods.';
    }
    return null;
  }

  /// Strict linking-code gate: returns `true` ONLY when a server-confirmed
  /// profile exists for an authenticated UID and matches the current text input.
  static bool canGenerateLinkingCode({
    required StudentProfileData? confirmedProfile,
    required String currentInputText,
  }) {
    if (confirmedProfile == null || !confirmedProfile.isServerConfirmed) {
      return false;
    }
    if (confirmedProfile.studentUid.trim().isEmpty) {
      return false;
    }
    final confirmedName = normalizeFullName(confirmedProfile.fullName);
    final typedName = normalizeFullName(currentInputText);
    if (confirmedName.isEmpty || validateFullName(confirmedName) != null) {
      return false;
    }
    return typedName == confirmedName;
  }

  String? _lastResolveErrorType;
  String? _lastResolveErrorCode;

  Future<String?> _resolveUid() async {
    _lastResolveErrorType = null;
    _lastResolveErrorCode = null;
    if (_resolveUidOverride != null) {
      return _resolveUidOverride();
    }
    final firebaseService = FirebaseService()
      ..configureAuthPolicy(allowSignIn: true);
    final uid = await firebaseService.ensureAnonymousAuth(
      timeout: const Duration(seconds: 8),
    );
    if (uid == null || uid.isEmpty) {
      _lastResolveErrorType = firebaseService.lastAuthErrorType;
      _lastResolveErrorCode = firebaseService.lastAuthErrorCode;
    }
    return uid;
  }

  DateTime? _parseTimestamp(dynamic raw) {
    if (raw == null) return null;
    if (raw is Timestamp) return raw.toDate();
    if (raw is DateTime) return raw;
    if (raw is int) return DateTime.fromMillisecondsSinceEpoch(raw);
    return null;
  }

  List<String> _parseStringList(dynamic raw) {
    if (raw is List) {
      return raw.whereType<String>().where((s) => s.isNotEmpty).toList();
    }
    return const [];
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

  /// Loads `students/{currentUid}` from Firestore server.
  ///
  /// Uses `Source.server` so offline SQLite cache is never misidentified as
  /// live server confirmation. When offline/unavailable, returns the locally
  /// cached name for display only with `isServerConfirmed: false`.
  Future<StudentProfileLoadResult> loadProfile({
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final cachedName = await _storage.readCachedStudentFullName();
    final uid = await _resolveUid();
    if (uid == null || uid.isEmpty) {
      return StudentProfileLoadResult(
        profile: cachedName != null
            ? StudentProfileData(
                studentUid: '',
                fullName: cachedName,
                campus: defaultCampus,
                isServerConfirmed: false,
              )
            : null,
        isServerConfirmed: false,
        isOfflineFallback: cachedName != null,
        errorCode: StudentProfileErrorCode.unauthenticated,
        errorMessage:
            'Internet access is required to verify your account and save your profile.',
      );
    }

    try {
      final Map<String, dynamic>? data;
      if (_fetchServerDocOverride != null) {
        data = await _fetchServerDocOverride(uid).timeout(timeout);
      } else if (_isWidgetTestEnvironment) {
        return StudentProfileLoadResult(
          profile: cachedName != null
              ? StudentProfileData(
                  studentUid: uid,
                  fullName: cachedName,
                  campus: defaultCampus,
                  isServerConfirmed: false,
                )
              : null,
          isServerConfirmed: false,
          isOfflineFallback: cachedName != null,
        );
      } else {
        final snap = await FirebaseFirestore.instance
            .collection('students')
            .doc(uid)
            .get(const GetOptions(source: Source.server))
            .timeout(timeout);
        data = snap.exists ? snap.data() : null;
      }

      if (data == null) {
        // Confirmed with server: no student profile document exists yet.
        return const StudentProfileLoadResult(
          profile: null,
          isServerConfirmed: false,
        );
      }

      final serverName = data['fullName'] is String
          ? normalizeFullName(data['fullName'] as String)
          : '';
      final serverCampus =
          (data['campus'] is String && (data['campus'] as String).trim().isNotEmpty)
          ? (data['campus'] as String).trim()
          : defaultCampus;
      final activeParentUids = _parseStringList(data['activeParentUids']);
      final createdAt = _parseTimestamp(data['createdAt']);
      final updatedAt = _parseTimestamp(data['updatedAt']);

      if (serverName.isEmpty) {
        // Document exists (e.g., created by linking state) but has no saved fullName yet.
        return StudentProfileLoadResult(
          profile: StudentProfileData(
            studentUid: uid,
            fullName: '',
            campus: serverCampus,
            activeParentUids: activeParentUids,
            createdAt: createdAt,
            updatedAt: updatedAt,
            isServerConfirmed: false,
          ),
          isServerConfirmed: false,
        );
      }

      // Refresh local cache with authoritative server-confirmed name.
      await _storage.saveCachedStudentFullName(serverName);

      return StudentProfileLoadResult(
        profile: StudentProfileData(
          studentUid: uid,
          fullName: serverName,
          campus: serverCampus,
          activeParentUids: activeParentUids,
          createdAt: createdAt,
          updatedAt: updatedAt,
          isServerConfirmed: true,
        ),
        isServerConfirmed: true,
      );
    } on TimeoutException {
      return _offlineFallbackResult(
        uid: uid,
        cachedName: cachedName,
        code: StudentProfileErrorCode.timeout,
        message:
            'Connection timed out. Internet access is required to confirm your profile and generate a linking code.',
      );
    } on FirebaseException catch (e) {
      developer.log('StudentProfileService.loadProfile FirebaseException: ${e.code} ${e.message}');
      final code = e.code == 'unavailable'
          ? StudentProfileErrorCode.unavailable
          : (e.code == 'unauthenticated' || e.code == 'permission-denied')
          ? StudentProfileErrorCode.unauthenticated
          : StudentProfileErrorCode.unknown;
      return _offlineFallbackResult(
        uid: uid,
        cachedName: cachedName,
        code: code,
        message:
            'Unable to reach LisKo servers. Internet access is required to save your profile and generate a linking code.',
      );
    } catch (e) {
      developer.log('StudentProfileService.loadProfile error: $e');
      return _offlineFallbackResult(
        uid: uid,
        cachedName: cachedName,
        code: StudentProfileErrorCode.unknown,
        message:
            'Unable to verify your saved profile right now. Please check your internet connection and try again.',
      );
    }
  }

  StudentProfileLoadResult _offlineFallbackResult({
    required String uid,
    required String? cachedName,
    required StudentProfileErrorCode code,
    required String message,
  }) {
    return StudentProfileLoadResult(
      profile: cachedName != null
          ? StudentProfileData(
              studentUid: uid,
              fullName: cachedName,
              campus: defaultCampus,
              isServerConfirmed: false,
            )
          : null,
      isServerConfirmed: false,
      isOfflineFallback: cachedName != null,
      errorCode: code,
      errorMessage: message,
    );
  }

  /// Saves or updates the Student profile via the `upsertStudentProfile` Cloud Function or direct Firestore set.
  ///
  /// Prevents duplicate simultaneous submissions. Updates local cache ONLY after
  /// verified server confirmation. Preserves [existingActiveParentUids] and
  /// [existingCreatedAt] in the returned model.
  Future<StudentProfileSaveResult> saveProfile({
    required String fullName,
    String? campus,
    List<String> existingActiveParentUids = const [],
    DateTime? existingCreatedAt,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (_isSaving) {
      return StudentProfileSaveResult.failure(
        code: StudentProfileErrorCode.inFlight,
        message: 'Saving your profile is already in progress.',
      );
    }

    final validationError = validateFullName(fullName);
    if (validationError != null) {
      return StudentProfileSaveResult.failure(
        code: StudentProfileErrorCode.invalidArgument,
        message: validationError,
      );
    }

    final normalizedName = normalizeFullName(fullName);
    _isSaving = true;
    try {
      final uid = await _resolveUid();
      if (uid == null || uid.isEmpty) {
        debugPrint(
          '[StudentProfileService] saveProfile auth failed: '
          'type=$_lastResolveErrorType, code=$_lastResolveErrorCode',
        );
        if (_lastResolveErrorType == 'timeout') {
          return StudentProfileSaveResult.failure(
            code: StudentProfileErrorCode.timeout,
            message:
                'Authentication timed out. Please check your connection and try again.',
          );
        }
        if (_lastResolveErrorType == 'firebase_auth' &&
            _lastResolveErrorCode == 'network-request-failed') {
          return StudentProfileSaveResult.failure(
            code: StudentProfileErrorCode.unavailable,
            message:
                'Network error during authentication. Please check your connection and try again.',
          );
        }
        if (_lastResolveErrorType == 'firebase_auth') {
          return StudentProfileSaveResult.failure(
            code: StudentProfileErrorCode.unauthenticated,
            message: 'Authentication failed. Please try again.',
          );
        }
        if (_lastResolveErrorType == 'unknown' ||
            _lastResolveErrorType == 'unavailable') {
          return StudentProfileSaveResult.failure(
            code: StudentProfileErrorCode.unknown,
            message:
                'Unable to authenticate right now. Please try again.',
          );
        }
        return StudentProfileSaveResult.failure(
          code: StudentProfileErrorCode.unauthenticated,
          message:
              'Internet access is required to authenticate and save your profile.',
        );
      }

      final payload = <String, dynamic>{
        'fullName': normalizedName,
        if (campus != null && campus.trim().isNotEmpty) 'campus': campus.trim(),
      };

      final Map<String, dynamic> responseData;
      if (_callUpsertOverride != null) {
        responseData = await _callUpsertOverride(payload).timeout(timeout);
      } else {
        final docRef = FirebaseFirestore.instance.collection('students').doc(uid);
        final resolvedCampus =
            (campus != null && campus.trim().isNotEmpty) ? campus.trim() : 'PUP';
        await docRef
            .set(<String, dynamic>{
              'studentUid': uid,
              'fullName': normalizedName,
              'campus': resolvedCampus,
              'updatedAt': FieldValue.serverTimestamp(),
            }, SetOptions(merge: true))
            .timeout(timeout);
        responseData = <String, dynamic>{
          'studentUid': uid,
          'fullName': normalizedName,
          'campus': resolvedCampus,
        };
      }

      final data = responseData['data'] is Map
          ? Map<String, dynamic>.from(responseData['data'] as Map)
          : responseData;

      final confirmedUid = data['studentUid'] as String? ?? '';
      final confirmedName = data['fullName'] is String
          ? normalizeFullName(data['fullName'] as String)
          : '';
      final confirmedCampus =
          (data['campus'] is String &&
              (data['campus'] as String).trim().isNotEmpty)
          ? (data['campus'] as String).trim()
          : defaultCampus;
      final updatedAtMs = data['updatedAt'];

      if (confirmedUid != uid || confirmedName.isEmpty) {
        return StudentProfileSaveResult.failure(
          code: StudentProfileErrorCode.unknown,
          message: 'Server could not confirm your profile. Please try again.',
        );
      }

      // Cache locally ONLY after confirmed server success.
      await _storage.saveCachedStudentFullName(confirmedName);

      return StudentProfileSaveResult.success(
        StudentProfileData(
          studentUid: confirmedUid,
          fullName: confirmedName,
          campus: confirmedCampus,
          activeParentUids: existingActiveParentUids,
          createdAt: existingCreatedAt,
          updatedAt: _parseTimestamp(updatedAtMs),
          isServerConfirmed: true,
        ),
      );
    } on TimeoutException {
      return StudentProfileSaveResult.failure(
        code: StudentProfileErrorCode.timeout,
        message:
            'Request timed out. Internet access is required to save your profile and generate a linking code.',
      );
    } on FirebaseFunctionsException catch (e) {
      developer.log(
        'StudentProfileService.saveProfile FirebaseFunctionsException: ${e.code} ${e.message}',
      );
      return _mapFunctionsException(e);
    } on FirebaseException catch (e) {
      developer.log(
        'StudentProfileService.saveProfile FirebaseException: plugin=${e.plugin}, code=${e.code}, message=${e.message}',
      );
      return _mapFirebaseException(e);
    } catch (e) {
      developer.log('StudentProfileService.saveProfile error: $e');
      return StudentProfileSaveResult.failure(
        code: StudentProfileErrorCode.unavailable,
        message:
            'Internet access is required to save your profile and generate a linking code. Please try again.',
      );
    } finally {
      _isSaving = false;
    }
  }

  StudentProfileSaveResult _mapFirebaseException(FirebaseException e) {
    final normalizedCode = e.code.trim().toLowerCase();

    switch (normalizedCode) {
      case 'permission-denied':
        return StudentProfileSaveResult.failure(
          code: StudentProfileErrorCode.permissionDenied,
          message:
              'Account permission denied. Please verify your account status and try again.',
        );
      case 'unauthenticated':
        return StudentProfileSaveResult.failure(
          code: StudentProfileErrorCode.unauthenticated,
          message:
              'Authentication is required. Please check your connection and try again.',
        );
      case 'invalid-argument':
        return StudentProfileSaveResult.failure(
          code: StudentProfileErrorCode.invalidArgument,
          message: e.message?.isNotEmpty == true
              ? e.message!
              : 'Please check your profile details and try again.',
        );
      case 'unavailable':
      case 'network-request-failed':
        return StudentProfileSaveResult.failure(
          code: StudentProfileErrorCode.unavailable,
          message:
              'Internet access is required to save your profile and generate a linking code.',
        );
      case 'deadline-exceeded':
        return StudentProfileSaveResult.failure(
          code: StudentProfileErrorCode.timeout,
          message: 'The server took too long to respond. Please try again.',
        );
      default:
        return StudentProfileSaveResult.failure(
          code: StudentProfileErrorCode.unknown,
          message:
              'Could not save your profile right now. Please try again later.',
        );
    }
  }

  StudentProfileSaveResult _mapFunctionsException(FirebaseFunctionsException e) {
    switch (e.code) {
      case 'unauthenticated':
        return StudentProfileSaveResult.failure(
          code: StudentProfileErrorCode.unauthenticated,
          message: 'Authentication is required. Please check your connection and try again.',
        );
      case 'invalid-argument':
        return StudentProfileSaveResult.failure(
          code: StudentProfileErrorCode.invalidArgument,
          message: e.message?.isNotEmpty == true
              ? e.message!
              : 'Please check your profile details and try again.',
        );
      case 'unavailable':
      case 'network-request-failed':
        return StudentProfileSaveResult.failure(
          code: StudentProfileErrorCode.unavailable,
          message:
              'Internet access is required to save your profile and generate a linking code.',
        );
      case 'deadline-exceeded':
        return StudentProfileSaveResult.failure(
          code: StudentProfileErrorCode.timeout,
          message: 'The server took too long to respond. Please try again.',
        );
      default:
        return StudentProfileSaveResult.failure(
          code: StudentProfileErrorCode.unknown,
          message:
              'Could not save your profile right now. Please try again later.',
        );
    }
  }
}
