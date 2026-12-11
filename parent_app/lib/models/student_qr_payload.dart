import 'dart:convert';

/// Representation of a scanned Student QR code JSON payload.
///
/// Expected format:
/// `{"type":"lisko_student","version":1,"studentUid":"ACTUAL_AUTH_UID"}`
class StudentQrPayload {
  const StudentQrPayload({
    required this.type,
    required this.version,
    required this.studentUid,
  });

  final String type;
  final int version;
  final String studentUid;

  static const String expectedType = 'lisko_student';
  static const int expectedVersion = 1;

  /// Parses and validates a raw QR string scan result.
  ///
  /// Throws [FormatException] with a descriptive user-facing message if the QR
  /// string is not valid JSON, has an unsupported type or version, or is missing
  /// a valid student UID.
  factory StudentQrPayload.parseRawJson(String rawJson) {
    final trimmed = rawJson.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('QR code content is empty.');
    }

    final dynamic jsonObject;
    try {
      jsonObject = jsonDecode(trimmed);
    } catch (_) {
      throw const FormatException('Invalid QR code format. Not a valid JSON payload.');
    }

    if (jsonObject is! Map<String, dynamic>) {
      throw const FormatException('Invalid QR code payload structure.');
    }

    final type = jsonObject['type'];
    if (type != expectedType) {
      throw FormatException(
        'Invalid QR code type "${type ?? 'unknown'}". Expected a LisKo Student QR code.',
      );
    }

    final version = jsonObject['version'];
    if (version is! num || version.toInt() != expectedVersion) {
      throw FormatException(
        'Unsupported QR code version "${version ?? 'unknown'}". Expected version $expectedVersion.',
      );
    }

    final studentUid = jsonObject['studentUid'];
    if (studentUid is! String || studentUid.trim().isEmpty) {
      throw const FormatException('Invalid or missing Student ID in QR code.');
    }

    return StudentQrPayload(
      type: expectedType,
      version: expectedVersion,
      studentUid: studentUid.trim(),
    );
  }

  /// Converts model back to JSON map for testing and serialization.
  Map<String, dynamic> toJson() => {
        'type': type,
        'version': version,
        'studentUid': studentUid,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is StudentQrPayload &&
          runtimeType == other.runtimeType &&
          type == other.type &&
          version == other.version &&
          studentUid == other.studentUid;

  @override
  int get hashCode => type.hashCode ^ version.hashCode ^ studentUid.hashCode;
}
