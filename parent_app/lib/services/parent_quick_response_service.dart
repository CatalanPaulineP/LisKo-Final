import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/widgets.dart';

import 'firebase_emulator_config.dart';

/// Approved backend Quick Response presets matching `QUICK_RESPONSE_PRESETS`.
enum ParentQuickResponsePreset {
  seenSos('seen_sos', 'I have seen your SOS.'),
  contactingSomeone('contacting_someone', 'I am contacting someone.'),
  comingToHelp('coming_to_help', 'I am coming to help.'),
  contactedNearby('contacted_nearby', 'I have contacted someone nearby.');

  const ParentQuickResponsePreset(this.key, this.canonicalText);

  final String key;
  final String canonicalText;

  static ParentQuickResponsePreset? fromKey(dynamic raw) {
    if (raw is! String) return null;
    final trimmed = raw.trim();
    for (final preset in values) {
      if (preset.key == trimmed) return preset;
    }
    return null;
  }
}

enum ParentQuickResponseMessageType { preset, custom }

enum ParentQuickResponseOutcome {
  created,
  alreadyRecorded;

  static ParentQuickResponseOutcome? fromRaw(dynamic raw) {
    if (raw is! String) return null;
    switch (raw.trim()) {
      case 'created':
        return ParentQuickResponseOutcome.created;
      case 'already_recorded':
        return ParentQuickResponseOutcome.alreadyRecorded;
      default:
        return null;
    }
  }
}

enum ParentQuickResponseErrorCode {
  invalidArgument,
  unauthenticated,
  permissionDenied,
  failedPrecondition,
  notFound,
  alreadyExists,
  resourceExhausted,
  unavailable,
  timeout,
  inFlight,
  malformedResponse,
  unknown,
}

/// Immutable receipt for a quick response, constructed from server-confirmed
/// document reads and Firestore writes in Firebase Spark mode.
@immutable
class ParentQuickResponseReceipt {
  const ParentQuickResponseReceipt({
    required this.responseId,
    required this.caseId,
    required this.eventId,
    required this.studentUid,
    required this.parentUid,
    required this.parentNameSnapshot,
    required this.messageType,
    required this.presetKey,
    required this.body,
    required this.clientRequestId,
    required this.createdAt,
    required this.outcome,
  });

  final String responseId;
  final String caseId;
  final String eventId;
  final String studentUid;
  final String parentUid;
  final String parentNameSnapshot;
  final ParentQuickResponseMessageType messageType;
  final String? presetKey;
  final String body;
  final String clientRequestId;
  final DateTime createdAt;
  final ParentQuickResponseOutcome outcome;

  bool get isAlreadyRecorded =>
      outcome == ParentQuickResponseOutcome.alreadyRecorded;

  /// Strictly validates the response receipt against the submitted request.
  /// Returns `null` if any field is missing, malformed, or inconsistent.
  static ParentQuickResponseReceipt? tryFromCallableData(
    Map<String, dynamic> data, {
    required String expectedCaseId,
    required String expectedClientRequestId,
    required ParentQuickResponseMessageType expectedMessageType,
    required String? expectedPresetKey,
    required String expectedBody,
  }) {
    final responseId = _parseNonEmptyString(data['responseId']);
    final caseId = _parseNonEmptyString(data['caseId']);
    final eventId = _parseNonEmptyString(data['eventId']);
    final studentUid = _parseNonEmptyString(data['studentUid']);
    final parentUid = _parseNonEmptyString(data['parentUid']);
    final parentNameSnapshot = _parseNonEmptyString(data['parentNameSnapshot']);
    final rawMessageType = _parseNonEmptyString(data['messageType']);
    final rawPresetKey = data['presetKey'];
    final body = _parseNonEmptyString(data['body']);
    final clientRequestId = _parseNonEmptyString(data['clientRequestId']);
    final createdAt = _parsePositiveTimestamp(data['createdAt']);
    final outcome = ParentQuickResponseOutcome.fromRaw(data['outcome']);

    final ParentQuickResponseMessageType? messageType =
        switch (rawMessageType) {
          'preset' => ParentQuickResponseMessageType.preset,
          'custom' => ParentQuickResponseMessageType.custom,
          _ => null,
        };

    final String? presetKey =
        (rawPresetKey is String && rawPresetKey.trim().isNotEmpty)
            ? rawPresetKey.trim()
            : null;

    if (responseId == null ||
        caseId == null ||
        caseId != expectedCaseId ||
        eventId == null ||
        studentUid == null ||
        parentUid == null ||
        parentNameSnapshot == null ||
        messageType == null ||
        messageType != expectedMessageType ||
        presetKey != expectedPresetKey ||
        body == null ||
        body != expectedBody ||
        clientRequestId == null ||
        clientRequestId != expectedClientRequestId ||
        createdAt == null ||
        outcome == null) {
      return null;
    }

    return ParentQuickResponseReceipt(
      responseId: responseId,
      caseId: caseId,
      eventId: eventId,
      studentUid: studentUid,
      parentUid: parentUid,
      parentNameSnapshot: parentNameSnapshot,
      messageType: messageType,
      presetKey: presetKey,
      body: body,
      clientRequestId: clientRequestId,
      createdAt: createdAt,
      outcome: outcome,
    );
  }
}

/// Outcome of calling `sendEmergencyQuickResponse`.
@immutable
class ParentQuickResponseResult {
  const ParentQuickResponseResult._({
    required this.isSuccess,
    this.receipt,
    this.errorCode,
    this.errorMessage,
    this.wasTimeout = false,
  });

  const ParentQuickResponseResult.success(ParentQuickResponseReceipt receipt)
    : this._(isSuccess: true, receipt: receipt);

  const ParentQuickResponseResult.failure({
    required ParentQuickResponseErrorCode code,
    required String message,
    bool wasTimeout = false,
  }) : this._(
         isSuccess: false,
         errorCode: code,
         errorMessage: message,
         wasTimeout: wasTimeout,
       );

  final bool isSuccess;
  final ParentQuickResponseReceipt? receipt;
  final ParentQuickResponseErrorCode? errorCode;
  final String? errorMessage;
  final bool wasTimeout;

  bool get isPermissionDenied =>
      !isSuccess && errorCode == ParentQuickResponseErrorCode.permissionDenied;
}

/// Dedicated Parent Quick Response service using direct Firestore reads and writes.
///
/// In Firebase Spark mode, performs direct-write creation of response documents
/// under emergency_cases/{caseId}/responses/{clientRequestId} while respecting
/// strict Firestore security rules.
class ParentQuickResponseService {
  static const String sendQuickResponseCallable = 'sendEmergencyQuickResponse';
  static const String functionsRegion = FirebaseEmulatorConfig.functionsRegion;
  static const int maxCustomBodyLength = 280;

  static final RegExp _lineBreakOrTabRegex = RegExp(r'[\r\n\t]+');
  static final RegExp _controlCharRegex = RegExp(
    r'[\u0000-\u001F\u007F-\u009F]',
  );
  static final RegExp _clientRequestIdRegex = RegExp(r'^[A-Za-z0-9_-]{8,128}$');

  ParentQuickResponseService()
    : _useTestStub = true,
      _resolveUidOverride = null,
      _callFunctionOverride = null,
      _getDocOverride = null,
      _setDocOverride = null;

  @visibleForTesting
  ParentQuickResponseService.forTesting({
    Future<String?> Function()? resolveUidOverride,
    Future<Object?> Function(String name, Map<String, dynamic> payload)?
    callFunctionOverride,
    Future<Map<String, dynamic>?> Function(
      String collection,
      String docPathOrId,
    )?
    getDocOverride,
    Future<void> Function(String path, Map<String, dynamic> data)?
    setDocOverride,
  }) : _useTestStub = false,
       _resolveUidOverride = resolveUidOverride,
       _callFunctionOverride = callFunctionOverride,
       _getDocOverride = getDocOverride,
       _setDocOverride = setDocOverride;

  final bool _useTestStub;
  final Future<String?> Function()? _resolveUidOverride;
  final Future<Object?> Function(String name, Map<String, dynamic> payload)?
  _callFunctionOverride;
  final Future<Map<String, dynamic>?> Function(
    String collection,
    String docPathOrId,
  )?
  _getDocOverride;
  final Future<void> Function(String path, Map<String, dynamic> data)?
  _setDocOverride;

  final Set<String> _inFlightCaseIds = <String>{};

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

  /// Returns true while a Quick Response request for [caseId] is in flight.
  bool isSendInFlight(String caseId) =>
      _inFlightCaseIds.contains(caseId.trim());

  /// Normalizes sequences of `\r`, `\n`, and `\t` into a single space and trims.
  /// Does NOT silently truncate messages.
  static String normalizeCustomMessage(String raw) {
    return raw.replaceAll(_lineBreakOrTabRegex, ' ').trim();
  }

  /// Validates an already-normalized custom message.
  static String? validateNormalizedCustomMessage(String normalized) {
    if (normalized.isEmpty) {
      return 'Enter a message before sending.';
    }
    if (_controlCharRegex.hasMatch(normalized)) {
      return 'Message contains unsupported control characters.';
    }
    if (normalized.length > maxCustomBodyLength) {
      return 'Message must be at most $maxCustomBodyLength characters.';
    }
    return null;
  }

  static String? validateCaseId(String caseId) {
    final trimmed = caseId.trim();
    if (trimmed.isEmpty || trimmed.length > 128 || trimmed.contains('/')) {
      return 'Invalid emergency case ID.';
    }
    return null;
  }

  static String? validateClientRequestId(String clientRequestId) {
    final trimmed = clientRequestId.trim();
    if (!_clientRequestIdRegex.hasMatch(trimmed)) {
      return 'Invalid request identifier.';
    }
    return null;
  }

  /// Generates a unique valid `clientRequestId` (8–128 chars `[A-Za-z0-9_-]`).
  static String generateClientRequestId({Random? random}) {
    final rng = random ?? Random.secure();
    final buffer = StringBuffer('qr_${DateTime.now().millisecondsSinceEpoch}_');
    for (var i = 0; i < 16; i++) {
      buffer.write(rng.nextInt(16).toRadixString(16));
    }
    return buffer.toString();
  }

  /// Sends a canonical preset Quick Response.
  Future<ParentQuickResponseResult> sendPresetResponse({
    required String caseId,
    required ParentQuickResponsePreset preset,
    required String clientRequestId,
    Duration timeout = const Duration(seconds: 15),
  }) {
    final trimmedCaseId = caseId.trim();
    final trimmedReqId = clientRequestId.trim();
    return _sendQuickResponse(
      caseId: trimmedCaseId,
      clientRequestId: trimmedReqId,
      expectedMessageType: ParentQuickResponseMessageType.preset,
      expectedPresetKey: preset.key,
      expectedBody: preset.canonicalText,
      payload: <String, dynamic>{
        'caseId': trimmedCaseId,
        'messageType': 'preset',
        'presetKey': preset.key,
        'clientRequestId': trimmedReqId,
      },
      timeout: timeout,
    );
  }

  /// Normalizes, validates, and sends a custom Quick Response.
  Future<ParentQuickResponseResult> sendCustomResponse({
    required String caseId,
    required String body,
    required String clientRequestId,
    Duration timeout = const Duration(seconds: 15),
  }) {
    final normalized = normalizeCustomMessage(body);
    final bodyError = validateNormalizedCustomMessage(normalized);
    if (bodyError != null) {
      return Future.value(
        ParentQuickResponseResult.failure(
          code: ParentQuickResponseErrorCode.invalidArgument,
          message: bodyError,
        ),
      );
    }

    final trimmedCaseId = caseId.trim();
    final trimmedReqId = clientRequestId.trim();
    return _sendQuickResponse(
      caseId: trimmedCaseId,
      clientRequestId: trimmedReqId,
      expectedMessageType: ParentQuickResponseMessageType.custom,
      expectedPresetKey: null,
      expectedBody: normalized,
      payload: <String, dynamic>{
        'caseId': trimmedCaseId,
        'messageType': 'custom',
        'body': normalized,
        'clientRequestId': trimmedReqId,
      },
      timeout: timeout,
    );
  }

  Future<ParentQuickResponseResult> _sendQuickResponse({
    required String caseId,
    required String clientRequestId,
    required ParentQuickResponseMessageType expectedMessageType,
    required String? expectedPresetKey,
    required String expectedBody,
    required Map<String, dynamic> payload,
    required Duration timeout,
  }) async {
    final caseIdError = validateCaseId(caseId);
    if (caseIdError != null) {
      return ParentQuickResponseResult.failure(
        code: ParentQuickResponseErrorCode.invalidArgument,
        message: caseIdError,
      );
    }

    final reqIdError = validateClientRequestId(clientRequestId);
    if (reqIdError != null) {
      return ParentQuickResponseResult.failure(
        code: ParentQuickResponseErrorCode.invalidArgument,
        message: reqIdError,
      );
    }

    if (_inFlightCaseIds.contains(caseId)) {
      return const ParentQuickResponseResult.failure(
        code: ParentQuickResponseErrorCode.inFlight,
        message: 'A quick response for this emergency is already being sent.',
      );
    }

    _inFlightCaseIds.add(caseId);
    try {
      final uid = await _resolveUid();
      if (uid == null || uid.isEmpty) {
        return const ParentQuickResponseResult.failure(
          code: ParentQuickResponseErrorCode.unauthenticated,
          message: 'Sign-in is required to send a quick response.',
        );
      }

      final rawData = await _invokeCallable(
        sendQuickResponseCallable,
        payload,
        timeout,
      );

      if (rawData is! Map) {
        return const ParentQuickResponseResult.failure(
          code: ParentQuickResponseErrorCode.malformedResponse,
          message:
              'Server returned an unexpected response while sending your message.',
        );
      }

      final receipt = ParentQuickResponseReceipt.tryFromCallableData(
        Map<String, dynamic>.from(rawData),
        expectedCaseId: caseId,
        expectedClientRequestId: clientRequestId,
        expectedMessageType: expectedMessageType,
        expectedPresetKey: expectedPresetKey,
        expectedBody: expectedBody,
      );
      if (receipt == null) {
        return const ParentQuickResponseResult.failure(
          code: ParentQuickResponseErrorCode.malformedResponse,
          message:
              'Server returned an invalid receipt while sending your message.',
        );
      }

      return ParentQuickResponseResult.success(receipt);
    } on TimeoutException {
      return const ParentQuickResponseResult.failure(
        code: ParentQuickResponseErrorCode.timeout,
        message:
            'The request timed out while sending your message. Please try again.',
        wasTimeout: true,
      );
    } on FirebaseFunctionsException catch (e) {
      developer.log('ParentQuickResponseService error: ${e.code} ${e.message}');
      final mapped = _mapCallableError(e);
      return ParentQuickResponseResult.failure(
        code: mapped.code,
        message: mapped.message,
        wasTimeout: mapped.code == ParentQuickResponseErrorCode.timeout,
      );
    } on FirebaseException catch (e) {
      developer.log(
        'ParentQuickResponseService Firestore error: ${e.plugin}/${e.code} ${e.message}',
      );
      final mapped = _mapFirebaseError(e);
      return ParentQuickResponseResult.failure(
        code: mapped.code,
        message: mapped.message,
        wasTimeout: mapped.code == ParentQuickResponseErrorCode.timeout,
      );
    } on StateError catch (e, stackTrace) {
      developer.log(
        'ParentQuickResponseService internal state error: $e',
        error: e,
        stackTrace: stackTrace,
      );
      return const ParentQuickResponseResult.failure(
        code: ParentQuickResponseErrorCode.unknown,
        message: 'Unable to send your message right now. Please try again.',
      );
    } catch (e, stackTrace) {
      developer.log(
        'ParentQuickResponseService unexpected error: $e',
        error: e,
        stackTrace: stackTrace,
      );
      return const ParentQuickResponseResult.failure(
        code: ParentQuickResponseErrorCode.unknown,
        message: 'Unable to send your message right now. Please try again.',
      );
    } finally {
      _inFlightCaseIds.remove(caseId);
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

  Future<Object?> _invokeCallable(
    String name,
    Map<String, dynamic> payload,
    Duration timeout,
  ) async {
    if (_callFunctionOverride != null) {
      return _callFunctionOverride(name, payload).timeout(timeout);
    }

    final parentUid = await _resolveUid();
    if (parentUid == null || parentUid.isEmpty) {
      throw FirebaseException(
        plugin: 'cloud_firestore',
        code: 'unauthenticated',
        message: 'Sign-in is required to send a quick response.',
      );
    }

    final caseId = (payload['caseId'] as String? ?? '').trim();
    final clientRequestId = (payload['clientRequestId'] as String? ?? '')
        .trim();
    final messageType = (payload['messageType'] as String? ?? 'custom').trim();
    final presetKey = payload['presetKey'] as String?;
    final body = messageType == 'preset' && presetKey != null
        ? (ParentQuickResponsePreset.fromKey(presetKey)?.canonicalText ??
              (payload['body'] as String? ?? ''))
        : (payload['body'] as String? ?? '');

    final responseId = clientRequestId.isNotEmpty
        ? clientRequestId
        : FirebaseFirestore.instance
              .collection('emergency_cases')
              .doc(caseId)
              .collection('responses')
              .doc()
              .id;

    // 1. Fetch emergency case document to verify case exists and obtain studentUid & eventId.
    final Map<String, dynamic>? caseData;
    if (_getDocOverride != null) {
      caseData = await _getDocOverride(
        'emergency_cases',
        caseId,
      ).timeout(timeout);
    } else {
      if (_isTestEnvironment && _useTestStub) {
        throw StateError(
          'No quick response callable or Firestore doc getter is configured for this test service.',
        );
      }
      final caseDoc = await FirebaseFirestore.instance
          .collection('emergency_cases')
          .doc(caseId)
          .get()
          .timeout(timeout);
      caseData = caseDoc.exists ? caseDoc.data() : null;
    }

    if (caseData == null) {
      throw FirebaseException(
        plugin: 'cloud_firestore',
        code: 'not-found',
        message: 'This emergency case could not be found.',
      );
    }

    final studentUid = caseData['studentUid'] as String? ?? '';
    final eventId = caseData['eventId'] as String? ?? caseId;
    if (studentUid.isEmpty) {
      throw FirebaseException(
        plugin: 'cloud_firestore',
        code: 'not-found',
        message: 'This emergency case could not be found.',
      );
    }

    // 2. Fetch parent profile document to obtain parentNameSnapshot.
    final Map<String, dynamic>? parentData;
    if (_getDocOverride != null) {
      parentData = await _getDocOverride('parents', parentUid).timeout(timeout);
    } else {
      final parentDoc = await FirebaseFirestore.instance
          .collection('parents')
          .doc(parentUid)
          .get()
          .timeout(timeout);
      parentData = parentDoc.exists ? parentDoc.data() : null;
    }

    final rawParentName = parentData?['fullName'] as String? ?? '';
    final parentNameSnapshot = rawParentName.trim().isNotEmpty
        ? rawParentName.trim()
        : 'Parent';

    // 3. Idempotency Check (Read before Write):
    // Check if response document with responseId (clientRequestId) already exists.
    final String responseDocPath =
        'emergency_cases/$caseId/responses/$responseId';
    final Map<String, dynamic>? existingResponseData;
    if (_getDocOverride != null) {
      existingResponseData = await _getDocOverride(
        'responses',
        responseDocPath,
      ).timeout(timeout);
    } else {
      final existingDoc = await FirebaseFirestore.instance
          .collection('emergency_cases')
          .doc(caseId)
          .collection('responses')
          .doc(responseId)
          .get()
          .timeout(timeout);
      existingResponseData = existingDoc.exists ? existingDoc.data() : null;
    }

    if (existingResponseData != null) {
      // Check for content match (idempotent duplicate submission).
      final exCaseId = existingResponseData['caseId'] as String? ?? '';
      final exParentUid = existingResponseData['parentUid'] as String? ?? '';
      final exBody = existingResponseData['body'] as String? ?? '';
      final exMessageType =
          existingResponseData['messageType'] as String? ?? '';
      final exPresetKey = existingResponseData['presetKey'] as String?;

      final bool isMatch =
          exCaseId == caseId &&
          exParentUid == parentUid &&
          exBody == body &&
          exMessageType == messageType &&
          exPresetKey == presetKey;

      if (isMatch) {
        return <String, dynamic>{
          'responseId': responseId,
          'caseId': caseId,
          'eventId': eventId,
          'studentUid': studentUid,
          'parentUid': parentUid,
          'parentNameSnapshot': parentNameSnapshot,
          'messageType': messageType,
          'presetKey': presetKey,
          'body': body,
          'clientRequestId': clientRequestId,
          'createdAt': _parseTimestampMs(existingResponseData['createdAt']),
          'outcome': 'already_recorded',
        };
      } else {
        throw FirebaseException(
          plugin: 'cloud_firestore',
          code: 'already-exists',
          message:
              'This message request conflicted with a previous response. Please try again.',
        );
      }
    }

    // 4. Create new response document with exact allowed keys only.
    final writeData = <String, dynamic>{
      'caseId': caseId,
      'parentUid': parentUid,
      'body': body,
      'messageType': messageType,
      'presetKey': ?presetKey,
      'createdAt': FieldValue.serverTimestamp(),
    };

    if (_setDocOverride != null) {
      await _setDocOverride(responseDocPath, writeData).timeout(timeout);
    } else {
      await FirebaseFirestore.instance
          .collection('emergency_cases')
          .doc(caseId)
          .collection('responses')
          .doc(responseId)
          .set(writeData)
          .timeout(timeout);
    }

    return <String, dynamic>{
      'responseId': responseId,
      'caseId': caseId,
      'eventId': eventId,
      'studentUid': studentUid,
      'parentUid': parentUid,
      'parentNameSnapshot': parentNameSnapshot,
      'messageType': messageType,
      'presetKey': presetKey,
      'body': body,
      'clientRequestId': clientRequestId,
      'createdAt': DateTime.now().millisecondsSinceEpoch,
      'outcome': 'created',
    };
  }

  static ({ParentQuickResponseErrorCode code, String message})
  _mapCallableError(FirebaseFunctionsException e) {
    final backendMessage = e.message?.trim();
    switch (e.code) {
      case 'invalid-argument':
        return (
          code: ParentQuickResponseErrorCode.invalidArgument,
          message: backendMessage?.isNotEmpty == true
              ? backendMessage!
              : 'Your message could not be validated. Please check it and try again.',
        );
      case 'unauthenticated':
        return (
          code: ParentQuickResponseErrorCode.unauthenticated,
          message: 'Sign-in is required to send a quick response.',
        );
      case 'permission-denied':
        return (
          code: ParentQuickResponseErrorCode.permissionDenied,
          message: backendMessage?.isNotEmpty == true
              ? backendMessage!
              : 'You are no longer authorized to send responses for this student.',
        );
      case 'failed-precondition':
        return (
          code: ParentQuickResponseErrorCode.failedPrecondition,
          message: backendMessage?.isNotEmpty == true
              ? backendMessage!
              : 'Quick responses cannot be sent for this emergency right now.',
        );
      case 'not-found':
        return (
          code: ParentQuickResponseErrorCode.notFound,
          message: 'This emergency case could not be found.',
        );
      case 'already-exists':
        return (
          code: ParentQuickResponseErrorCode.alreadyExists,
          message:
              'This message request conflicted with a previous response. Please try again.',
        );
      case 'resource-exhausted':
        return (
          code: ParentQuickResponseErrorCode.resourceExhausted,
          message: backendMessage?.isNotEmpty == true
              ? backendMessage!
              : 'Too many quick responses sent recently. Please wait a few minutes.',
        );
      case 'unavailable':
        return (
          code: ParentQuickResponseErrorCode.unavailable,
          message:
              'Unable to reach LisKo servers right now. Please check your connection and try again.',
        );
      case 'deadline-exceeded':
        return (
          code: ParentQuickResponseErrorCode.timeout,
          message:
              'The request timed out while sending your message. Please try again.',
        );
      default:
        return (
          code: ParentQuickResponseErrorCode.unknown,
          message: 'Unable to send your message right now. Please try again.',
        );
    }
  }

  static ({ParentQuickResponseErrorCode code, String message})
  _mapFirebaseError(FirebaseException e) {
    final backendMessage = e.message?.trim();
    switch (e.code) {
      case 'invalid-argument':
        return (
          code: ParentQuickResponseErrorCode.invalidArgument,
          message: backendMessage?.isNotEmpty == true
              ? backendMessage!
              : 'Your message could not be validated. Please check it and try again.',
        );
      case 'unauthenticated':
        return (
          code: ParentQuickResponseErrorCode.unauthenticated,
          message: 'Sign-in is required to send a quick response.',
        );
      case 'permission-denied':
        return (
          code: ParentQuickResponseErrorCode.permissionDenied,
          message: backendMessage?.isNotEmpty == true
              ? backendMessage!
              : 'You are no longer authorized to send responses for this student.',
        );
      case 'failed-precondition':
        return (
          code: ParentQuickResponseErrorCode.failedPrecondition,
          message: backendMessage?.isNotEmpty == true
              ? backendMessage!
              : 'Quick responses cannot be sent for this emergency right now.',
        );
      case 'not-found':
        return (
          code: ParentQuickResponseErrorCode.notFound,
          message: 'This emergency case could not be found.',
        );
      case 'already-exists':
        return (
          code: ParentQuickResponseErrorCode.alreadyExists,
          message:
              'This message request conflicted with a previous response. Please try again.',
        );
      case 'resource-exhausted':
        return (
          code: ParentQuickResponseErrorCode.resourceExhausted,
          message: backendMessage?.isNotEmpty == true
              ? backendMessage!
              : 'Too many quick responses sent recently. Please wait a few minutes.',
        );
      case 'unavailable':
      case 'network-request-failed':
        return (
          code: ParentQuickResponseErrorCode.unavailable,
          message:
              'Unable to reach LisKo servers right now. Please check your connection and try again.',
        );
      case 'deadline-exceeded':
        return (
          code: ParentQuickResponseErrorCode.timeout,
          message:
              'The request timed out while sending your message. Please try again.',
        );
      default:
        return (
          code: ParentQuickResponseErrorCode.unknown,
          message: 'Unable to send your message right now. Please try again.',
        );
    }
  }
}

String? _parseNonEmptyString(dynamic raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

DateTime? _parsePositiveTimestamp(dynamic raw) {
  if (raw is int && raw > 0) {
    return DateTime.fromMillisecondsSinceEpoch(raw);
  }
  if (raw is num && raw > 0) {
    return DateTime.fromMillisecondsSinceEpoch(raw.toInt());
  }
  if (raw is Timestamp) {
    return raw.toDate();
  }
  if (raw is DateTime) {
    return raw;
  }
  return null;
}

int _parseTimestampMs(dynamic raw) {
  if (raw is Timestamp) return raw.millisecondsSinceEpoch;
  if (raw is DateTime) return raw.millisecondsSinceEpoch;
  if (raw is int && raw > 0) return raw;
  if (raw is num && raw > 0) return raw.toInt();
  return DateTime.now().millisecondsSinceEpoch;
}
