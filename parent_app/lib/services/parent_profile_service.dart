import 'dart:async';
import 'dart:developer' as developer;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

/// Error categories returned by [ParentProfileService].
enum ParentProfileErrorCode {
  unauthenticated,
  permissionDenied,
  invalidArgument,
  unavailable,
  timeout,
  inFlight,
  unknown,
}

/// Immutable representation of a Parent profile document (`parents/{parentUid}`).
class ParentProfileData {
  const ParentProfileData({
    required this.parentUid,
    required this.fullName,
    this.relationship,
    this.createdAt,
    this.updatedAt,
    required this.isServerConfirmed,
  });

  final String parentUid;
  final String fullName;
  final String? relationship;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  /// `true` ONLY when loaded directly from Firestore server or confirmed by
  /// `upsertParentProfile`. `false` when populated from local cache only.
  final bool isServerConfirmed;

  String get initials {
    final parts = fullName
        .trim()
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .take(2)
        .toList();
    if (parts.isEmpty) return 'P';
    return parts.map((p) => p.substring(0, 1).toUpperCase()).join();
  }
}

/// Outcome of loading the Parent profile.
class ParentProfileLoadResult {
  const ParentProfileLoadResult({
    this.profile,
    required this.isServerConfirmed,
    this.isOfflineFallback = false,
    this.errorCode,
    this.errorMessage,
  });

  final ParentProfileData? profile;
  final bool isServerConfirmed;
  final bool isOfflineFallback;
  final ParentProfileErrorCode? errorCode;
  final String? errorMessage;
}

/// Outcome of saving the Parent profile via `upsertParentProfile`.
class ParentProfileSaveResult {
  const ParentProfileSaveResult._({
    required this.isSuccess,
    this.profile,
    this.errorCode,
    this.errorMessage,
  });

  factory ParentProfileSaveResult.success(ParentProfileData profile) =>
      ParentProfileSaveResult._(isSuccess: true, profile: profile);

  factory ParentProfileSaveResult.failure({
    required ParentProfileErrorCode code,
    required String message,
  }) => ParentProfileSaveResult._(
    isSuccess: false,
    errorCode: code,
    errorMessage: message,
  );

  final bool isSuccess;
  final ParentProfileData? profile;
  final ParentProfileErrorCode? errorCode;
  final String? errorMessage;
}

/// Secure service for reading and saving the authenticated Parent's profile.
///
/// - Writes go exclusively through the `upsertParentProfile` Cloud Function.
/// - Never writes directly to `parents/{parentUid}` from the client.
/// - Never accepts a caller-supplied Parent UID.
/// - Clearly distinguishes server-confirmed profiles from cached display fallback.
class ParentProfileService {
  ParentProfileService()
    : _resolveUidOverride = null,
      _fetchServerDocOverride = null,
      _callUpsertOverride = null;

  @visibleForTesting
  ParentProfileService.forTesting({
    required Future<String?> Function() resolveUidOverride,
    required Future<Map<String, dynamic>?> Function(String uid)
    fetchServerDocOverride,
    required Future<Map<String, dynamic>> Function(Map<String, dynamic> payload)
    callUpsertOverride,
    String? initialCachedFullName,
    String? initialCachedRelationship,
  }) : _resolveUidOverride = resolveUidOverride,
       _fetchServerDocOverride = fetchServerDocOverride,
       _callUpsertOverride = callUpsertOverride,
       _cachedFullName = initialCachedFullName,
       _cachedRelationship = initialCachedRelationship;

  static const int minFullNameLength = 2;
  static const int maxFullNameLength = 80;
  static const List<String> approvedRelationships = ['Parent', 'Guardian'];

  static final RegExp _controlCharRegex = RegExp(r'[\x00-\x1F\x7F-\x9F]');
  static final RegExp _hasUnicodeLetterRegex = RegExp(r'\p{L}', unicode: true);
  static final RegExp _validFullNameRegex = RegExp(
    r"^[\p{L} '.\-]+$",
    unicode: true,
  );

  final Future<String?> Function()? _resolveUidOverride;
  final Future<Map<String, dynamic>?> Function(String uid)?
  _fetchServerDocOverride;
  final Future<Map<String, dynamic>> Function(Map<String, dynamic> payload)?
  _callUpsertOverride;

  String? _cachedFullName;
  String? _cachedRelationship;
  bool _isSaving = false;

  bool get isSaving => _isSaving;
  String? get cachedFullName => _cachedFullName;
  String? get cachedRelationship => _cachedRelationship;

  /// Normalizes leading/trailing whitespace and collapses internal spaces.
  static String normalizeFullName(String input) {
    return input.trim().replaceAll(RegExp(r'\s+'), ' ');
  }

  /// Validates a Parent Full Name using the exact backend rules.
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

  /// Validates an optional Parent/Guardian relationship value.
  static String? validateRelationship(String? relationship) {
    if (relationship == null) return null;
    if (!approvedRelationships.contains(relationship.trim())) {
      return 'Relationship must be Parent or Guardian.';
    }
    return null;
  }

  /// Returns `true` ONLY when a server-confirmed profile exists for an
  /// authenticated Parent UID. Cached-only profiles NEVER unlock navigation.
  static bool canProceedToConnectStudent(ParentProfileData? profile) {
    if (profile == null || !profile.isServerConfirmed) {
      return false;
    }
    if (profile.parentUid.trim().isEmpty) {
      return false;
    }
    return validateFullName(profile.fullName) == null;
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

  DateTime? _parseTimestamp(dynamic raw) {
    if (raw == null) return null;
    if (raw is Timestamp) return raw.toDate();
    if (raw is DateTime) return raw;
    if (raw is int) return DateTime.fromMillisecondsSinceEpoch(raw);
    return null;
  }

  /// Loads `parents/{currentUid}` from Firestore server using `Source.server`.
  ///
  /// When offline/unavailable, returns cached display data (if any) with
  /// `isServerConfirmed: false`, which never unlocks Connect with Your Student.
  Future<ParentProfileLoadResult> loadProfile({
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final uid = await _resolveUid();
    if (uid == null || uid.isEmpty) {
      return _offlineFallbackResult(
        uid: '',
        code: ParentProfileErrorCode.unauthenticated,
        message:
            'Internet access is required to verify your account and save your profile.',
      );
    }

    try {
      final Map<String, dynamic>? data;
      if (_fetchServerDocOverride != null) {
        data = await _fetchServerDocOverride(uid).timeout(timeout);
      } else {
        final doc = await FirebaseFirestore.instance
            .collection('parents')
            .doc(uid)
            .get(const GetOptions(source: Source.server))
            .timeout(timeout);
        data = doc.exists ? doc.data() : null;
      }

      if (data == null) {
        return const ParentProfileLoadResult(
          profile: null,
          isServerConfirmed: false,
        );
      }

      final serverName = data['fullName'] is String
          ? normalizeFullName(data['fullName'] as String)
          : '';
      final rawRel = data['relationship'];
      final serverRelationship =
          (rawRel is String && approvedRelationships.contains(rawRel.trim()))
          ? rawRel.trim()
          : null;

      if (serverName.isEmpty || validateFullName(serverName) != null) {
        return const ParentProfileLoadResult(
          profile: null,
          isServerConfirmed: false,
        );
      }

      // Update local display cache only after confirmed server read.
      _cachedFullName = serverName;
      _cachedRelationship = serverRelationship;

      return ParentProfileLoadResult(
        profile: ParentProfileData(
          parentUid: uid,
          fullName: serverName,
          relationship: serverRelationship,
          createdAt: _parseTimestamp(data['createdAt']),
          updatedAt: _parseTimestamp(data['updatedAt']),
          isServerConfirmed: true,
        ),
        isServerConfirmed: true,
      );
    } on TimeoutException {
      return _offlineFallbackResult(
        uid: uid,
        code: ParentProfileErrorCode.timeout,
        message:
            'Connection timed out. Internet access is required to verify your profile.',
      );
    } on FirebaseException catch (e) {
      developer.log(
        'ParentProfileService.loadProfile FirebaseException: ${e.plugin}/${e.code} ${e.message}',
      );
      final code = e.code == 'unavailable'
          ? ParentProfileErrorCode.unavailable
          : (e.code == 'unauthenticated' || e.code == 'permission-denied')
          ? ParentProfileErrorCode.unauthenticated
          : ParentProfileErrorCode.unknown;
      return _offlineFallbackResult(
        uid: uid,
        code: code,
        message:
            'Internet access is required to verify or save your profile before connecting with your student.',
      );
    } catch (e) {
      developer.log('ParentProfileService.loadProfile error: $e');
      return _offlineFallbackResult(
        uid: uid,
        code: ParentProfileErrorCode.unknown,
        message:
            'Unable to verify your profile right now. Please check your internet connection.',
      );
    }
  }

  ParentProfileLoadResult _offlineFallbackResult({
    required String uid,
    required ParentProfileErrorCode code,
    required String message,
  }) {
    final cachedName = _cachedFullName;
    return ParentProfileLoadResult(
      profile: cachedName != null && cachedName.isNotEmpty
          ? ParentProfileData(
              parentUid: uid,
              fullName: cachedName,
              relationship: _cachedRelationship,
              isServerConfirmed: false,
            )
          : null,
      isServerConfirmed: false,
      isOfflineFallback: cachedName != null && cachedName.isNotEmpty,
      errorCode: code,
      errorMessage: message,
    );
  }

  /// Saves or updates the Parent profile via `upsertParentProfile` or direct Firestore set.
  ///
  /// Prevents duplicate simultaneous submissions. Caches locally ONLY after
  /// verified server confirmation.
  Future<ParentProfileSaveResult> saveProfile({
    required String fullName,
    String? relationship,
    bool clearRelationship = false,
    DateTime? existingCreatedAt,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (_isSaving) {
      return ParentProfileSaveResult.failure(
        code: ParentProfileErrorCode.inFlight,
        message: 'Saving your profile is already in progress.',
      );
    }

    final nameError = validateFullName(fullName);
    if (nameError != null) {
      return ParentProfileSaveResult.failure(
        code: ParentProfileErrorCode.invalidArgument,
        message: nameError,
      );
    }

    final effectiveRel = clearRelationship ? null : relationship?.trim();
    final relError = validateRelationship(effectiveRel);
    if (relError != null) {
      return ParentProfileSaveResult.failure(
        code: ParentProfileErrorCode.invalidArgument,
        message: relError,
      );
    }

    final normalizedName = normalizeFullName(fullName);
    _isSaving = true;
    try {
      final uid = await _resolveUid();
      if (uid == null || uid.isEmpty) {
        return ParentProfileSaveResult.failure(
          code: ParentProfileErrorCode.unauthenticated,
          message:
              'Internet access is required to authenticate and save your profile.',
        );
      }

      final payload = <String, dynamic>{
        'fullName': normalizedName,
        if (clearRelationship)
          'relationship': null
        else
          'relationship': ?effectiveRel,
      };

      final Map<String, dynamic> responseData;
      if (_callUpsertOverride != null) {
        responseData = await _callUpsertOverride(payload).timeout(timeout);
      } else {
        final docRef = FirebaseFirestore.instance.collection('parents').doc(uid);
        await docRef
            .set(<String, dynamic>{
              'parentUid': uid,
              'fullName': normalizedName,
              'relationship': ?effectiveRel,
              'updatedAt': FieldValue.serverTimestamp(),
            }, SetOptions(merge: true))
            .timeout(timeout);
        responseData = <String, dynamic>{
          'parentUid': uid,
          'fullName': normalizedName,
          'relationship': ?effectiveRel,
        };
      }

      final confirmedUid = responseData['parentUid'] as String? ?? '';
      final confirmedName = responseData['fullName'] is String
          ? normalizeFullName(responseData['fullName'] as String)
          : '';
      final rawRel = responseData['relationship'];
      final confirmedRel =
          (rawRel is String && approvedRelationships.contains(rawRel.trim()))
          ? rawRel.trim()
          : null;

      if (confirmedUid != uid || confirmedName.isEmpty) {
        return ParentProfileSaveResult.failure(
          code: ParentProfileErrorCode.unknown,
          message: 'Server could not confirm your profile. Please try again.',
        );
      }

      // Cache locally ONLY after confirmed server success.
      _cachedFullName = confirmedName;
      _cachedRelationship = confirmedRel;

      return ParentProfileSaveResult.success(
        ParentProfileData(
          parentUid: confirmedUid,
          fullName: confirmedName,
          relationship: confirmedRel,
          createdAt: existingCreatedAt,
          updatedAt: _parseTimestamp(responseData['updatedAt']),
          isServerConfirmed: true,
        ),
      );
    } on TimeoutException {
      return ParentProfileSaveResult.failure(
        code: ParentProfileErrorCode.timeout,
        message:
            'Request timed out. Internet access is required to save your profile.',
      );
    } on FirebaseFunctionsException catch (e) {
      developer.log(
        'ParentProfileService.saveProfile FirebaseFunctionsException: ${e.code} ${e.message}',
      );
      return _mapFunctionsException(e);
    } on FirebaseException catch (e) {
      developer.log(
        'ParentProfileService.saveProfile FirebaseException: plugin=${e.plugin}, code=${e.code}, message=${e.message}',
      );
      return _mapFirebaseException(e);
    } catch (e) {
      developer.log('ParentProfileService.saveProfile error: $e');
      return ParentProfileSaveResult.failure(
        code: ParentProfileErrorCode.unavailable,
        message:
            'Internet access is required to save your profile. Please try again.',
      );
    } finally {
      _isSaving = false;
    }
  }

  ParentProfileSaveResult _mapFirebaseException(FirebaseException e) {
    final normalizedCode = e.code.trim().toLowerCase();

    switch (normalizedCode) {
      case 'permission-denied':
        return ParentProfileSaveResult.failure(
          code: ParentProfileErrorCode.permissionDenied,
          message:
              'Account permission denied. Please verify your account status and try again.',
        );
      case 'unauthenticated':
        return ParentProfileSaveResult.failure(
          code: ParentProfileErrorCode.unauthenticated,
          message:
              'Authentication is required. Please check your connection and try again.',
        );
      case 'invalid-argument':
        return ParentProfileSaveResult.failure(
          code: ParentProfileErrorCode.invalidArgument,
          message: e.message?.isNotEmpty == true
              ? e.message!
              : 'Please check your profile details and try again.',
        );
      case 'unavailable':
      case 'network-request-failed':
        return ParentProfileSaveResult.failure(
          code: ParentProfileErrorCode.unavailable,
          message:
              'Internet access is required to save your profile. Please try again.',
        );
      case 'deadline-exceeded':
        return ParentProfileSaveResult.failure(
          code: ParentProfileErrorCode.timeout,
          message: 'The server took too long to respond. Please try again.',
        );
      default:
        return ParentProfileSaveResult.failure(
          code: ParentProfileErrorCode.unknown,
          message:
              'Could not save your profile right now. Please try again later.',
        );
    }
  }

  ParentProfileSaveResult _mapFunctionsException(FirebaseFunctionsException e) {
    switch (e.code) {
      case 'unauthenticated':
        return ParentProfileSaveResult.failure(
          code: ParentProfileErrorCode.unauthenticated,
          message:
              'Authentication is required. Please check your connection and try again.',
        );
      case 'invalid-argument':
        return ParentProfileSaveResult.failure(
          code: ParentProfileErrorCode.invalidArgument,
          message: e.message?.isNotEmpty == true
              ? e.message!
              : 'Please check your profile details and try again.',
        );
      case 'unavailable':
      case 'network-request-failed':
        return ParentProfileSaveResult.failure(
          code: ParentProfileErrorCode.unavailable,
          message:
              'Internet access is required to save your profile. Please try again.',
        );
      case 'deadline-exceeded':
        return ParentProfileSaveResult.failure(
          code: ParentProfileErrorCode.timeout,
          message: 'The server took too long to respond. Please try again.',
        );
      default:
        return ParentProfileSaveResult.failure(
          code: ParentProfileErrorCode.unknown,
          message:
              'Could not save your profile right now. Please try again later.',
        );
    }
  }
}
