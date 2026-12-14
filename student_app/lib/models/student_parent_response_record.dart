import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

/// Immutable representation of a Parent Quick Response document synced from
/// `emergency_cases/{caseId}/responses/{responseId}`.
@immutable
class StudentParentResponseRecord {
  const StudentParentResponseRecord({
    required this.responseId,
    required this.caseId,
    required this.parentUid,
    required this.body,
    required this.messageType,
    this.presetKey,
    this.senderName,
    required this.createdAt,
  });

  final String responseId;
  final String caseId;
  final String parentUid;
  final String body;
  final String messageType;
  final String? presetKey;
  final String? senderName;
  final DateTime createdAt;

  StudentParentResponseRecord copyWith({String? senderName}) {
    return StudentParentResponseRecord(
      responseId: responseId,
      caseId: caseId,
      parentUid: parentUid,
      body: body,
      messageType: messageType,
      presetKey: presetKey,
      senderName: senderName ?? this.senderName,
      createdAt: createdAt,
    );
  }

  /// Safely parses a Firestore `emergency_cases/{caseId}/responses/{responseId}` map.
  /// Returns `null` if required fields are missing or malformed.
  static StudentParentResponseRecord? tryFromMap(
    Map<String, dynamic> data, {
    required String id,
  }) {
    final caseId = _parseNonEmptyString(data['caseId']);
    final parentUid = _parseNonEmptyString(data['parentUid']);
    final body = _parseNonEmptyString(data['body']);
    final messageType = _parseNonEmptyString(data['messageType']) ?? 'custom';
    final createdAt = _parseDateTime(data['createdAt']);

    if (id.trim().isEmpty ||
        caseId == null ||
        parentUid == null ||
        body == null ||
        createdAt == null) {
      return null;
    }

    return StudentParentResponseRecord(
      responseId: id.trim(),
      caseId: caseId,
      parentUid: parentUid,
      body: body,
      messageType: messageType,
      presetKey: _parseNonEmptyString(data['presetKey']),
      senderName: _parseNonEmptyString(data['senderName']),
      createdAt: createdAt,
    );
  }
}

String? _parseNonEmptyString(dynamic raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

DateTime? _parseDateTime(dynamic raw) {
  if (raw == null) return null;
  if (raw is Timestamp) return raw.toDate();
  if (raw is DateTime) return raw;
  if (raw is int) return DateTime.fromMillisecondsSinceEpoch(raw);
  if (raw is String) return DateTime.tryParse(raw);
  return null;
}
