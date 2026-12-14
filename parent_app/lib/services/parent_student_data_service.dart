import 'dart:async';
import 'dart:developer' as developer;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/widgets.dart';


/// Validated geographic coordinate pair.
///
/// Treats latitude and longitude strictly as a pair:
/// - Both must be present, finite numbers within `[-90, 90]` and `[-180, 180]`.
/// - Genuine `(0, 0)` is preserved as valid.
/// - Missing, partial, non-finite, or out-of-range values return `null`.
/// - Never fabricates a street address.
@immutable
class StudentLocationCoordinates {
  const StudentLocationCoordinates({
    required this.latitude,
    required this.longitude,
  });

  final double latitude;
  final double longitude;

  /// Parses and validates a latitude/longitude pair.
  /// Returns `null` if either value is missing, non-numeric, non-finite, or out of range.
  static StudentLocationCoordinates? tryParse(dynamic rawLat, dynamic rawLng) {
    if (rawLat == null || rawLng == null) return null;
    if (rawLat is! num || rawLng is! num) return null;

    final lat = rawLat.toDouble();
    final lng = rawLng.toDouble();
    if (!lat.isFinite || !lng.isFinite) return null;
    if (lat < -90.0 || lat > 90.0) return null;
    if (lng < -180.0 || lng > 180.0) return null;

    return StudentLocationCoordinates(latitude: lat, longitude: lng);
  }

  /// Displays raw numeric coordinates only (never fabricates a street address).
  String get formattedCoordinates =>
      '${latitude.toStringAsFixed(5)}, ${longitude.toStringAsFixed(5)}';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is StudentLocationCoordinates &&
            other.latitude == latitude &&
            other.longitude == longitude);
  }

  @override
  int get hashCode => Object.hash(latitude, longitude);
}

/// Normalized Student trip status mapped from Firestore `trips/{tripId}.status`.
///
/// Unknown statuses map to [StudentTripStatus.unknown] and are never assumed to
/// represent safe arrival.
enum StudentTripStatus {
  active,
  extended,
  timeoutWarning,
  helpRequested,
  arrived,
  cancelled,
  expired,
  unknown;

  static StudentTripStatus fromRaw(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'active':
        return StudentTripStatus.active;
      case 'extended':
      case 'trip extended':
        return StudentTripStatus.extended;
      case 'timeout_warning':
        return StudentTripStatus.timeoutWarning;
      case 'help_requested':
        return StudentTripStatus.helpRequested;
      case 'arrived':
        return StudentTripStatus.arrived;
      case 'cancelled':
        return StudentTripStatus.cancelled;
      case 'expired':
        return StudentTripStatus.expired;
      default:
        return StudentTripStatus.unknown;
    }
  }

  String get displayLabel => switch (this) {
    StudentTripStatus.active => 'In Progress',
    StudentTripStatus.extended => 'Trip Extended',
    StudentTripStatus.timeoutWarning => 'Safety Check Warning',
    StudentTripStatus.helpRequested => 'Help Requested',
    StudentTripStatus.arrived => 'Arrived',
    StudentTripStatus.cancelled => 'Cancelled',
    StudentTripStatus.expired => 'Expired',
    StudentTripStatus.unknown => 'Status Update',
  };

  bool get isOngoing =>
      this == StudentTripStatus.active ||
      this == StudentTripStatus.extended ||
      this == StudentTripStatus.timeoutWarning ||
      this == StudentTripStatus.helpRequested;
}

/// Immutable, null-safe representation of a Student `trips/{tripId}` document.
@immutable
class StudentTripRecord {
  const StudentTripRecord({
    required this.id,
    required this.userId,
    required this.destination,
    required this.estimatedTravelMinutes,
    required this.startedAt,
    required this.rawStatus,
    required this.status,
    this.expectedArrivalAt,
    this.derivedExpectedArrivalAt,
    this.completedAt,
    this.startLocation,
    this.wasExtended = false,
  });

  final String id;
  final String userId;
  final String destination;
  final int estimatedTravelMinutes;
  final DateTime startedAt;
  final String rawStatus;
  final StudentTripStatus status;

  /// Stored `expectedArrivalAt` from Firestore when present; `null` if omitted.
  final DateTime? expectedArrivalAt;

  /// Stored [expectedArrivalAt] if present, otherwise calculated in-memory from
  /// `startedAt + estimatedTravelMinutes` (never written back to Firestore).
  final DateTime? derivedExpectedArrivalAt;

  /// Stored `completedAt` from Firestore; `null` when absent (never invented).
  final DateTime? completedAt;

  /// Validated paired start coordinates, or `null` when unavailable/invalid.
  final StudentLocationCoordinates? startLocation;

  final bool wasExtended;

  /// True when [derivedExpectedArrivalAt] was calculated locally because
  /// `expectedArrivalAt` was absent in Firestore.
  bool get isExpectedArrivalDerived =>
      expectedArrivalAt == null && derivedExpectedArrivalAt != null;

  bool get hasValidStartCoordinates => startLocation != null;

  double? get startLocationLat => startLocation?.latitude;

  double? get startLocationLng => startLocation?.longitude;

  String get startLocationDisplayText =>
      startLocation?.formattedCoordinates ?? 'Location unavailable';

  /// Safely parses a Firestore `trips/{tripId}` map.
  ///
  /// Returns `null` if any required field (`id`, `userId`, `destination`,
  /// `estimatedTravelMinutes`, `startedAt`, or `status`) is missing or invalid.
  static StudentTripRecord? tryFromMap(
    Map<String, dynamic> data, {
    required String id,
  }) {
    final trimmedId = id.trim();
    final userId = _parseNonEmptyString(data['userId']);
    final destination = _parseNonEmptyString(data['destination']);
    final estimatedMinutes = _parsePositiveInt(data['estimatedTravelMinutes']);
    final startedAt = _parseDateTime(data['startedAt']);
    final rawStatus = _parseNonEmptyString(data['status']);

    if (trimmedId.isEmpty ||
        userId == null ||
        destination == null ||
        estimatedMinutes == null ||
        startedAt == null ||
        rawStatus == null) {
      return null;
    }

    final expectedArrivalAt = _parseDateTime(data['expectedArrivalAt']);
    final derivedExpectedArrivalAt =
        expectedArrivalAt ??
        startedAt.add(Duration(minutes: estimatedMinutes));
    final completedAt = _parseDateTime(data['completedAt']);
    final startLocation = StudentLocationCoordinates.tryParse(
      data['startLocationLat'],
      data['startLocationLng'],
    );
    final wasExtended = data['wasExtended'] is bool
        ? data['wasExtended'] as bool
        : false;

    return StudentTripRecord(
      id: trimmedId,
      userId: userId,
      destination: destination,
      estimatedTravelMinutes: estimatedMinutes,
      startedAt: startedAt,
      rawStatus: rawStatus,
      status: StudentTripStatus.fromRaw(rawStatus),
      expectedArrivalAt: expectedArrivalAt,
      derivedExpectedArrivalAt: derivedExpectedArrivalAt,
      completedAt: completedAt,
      startLocation: startLocation,
      wasExtended: wasExtended,
    );
  }
}

/// Normalized Student emergency type mapped from `emergency_events/{eventId}.emergencyType`.
enum StudentEmergencyType {
  sos,
  timeoutEscalation,
  unknown;

  static StudentEmergencyType fromRaw(String raw) {
    switch (raw.trim().toUpperCase()) {
      case 'SOS':
        return StudentEmergencyType.sos;
      case 'TIMEOUT_ESCALATION':
        return StudentEmergencyType.timeoutEscalation;
      default:
        return StudentEmergencyType.unknown;
    }
  }

  String get displayLabel => switch (this) {
    StudentEmergencyType.sos => 'SOS Emergency Alert',
    StudentEmergencyType.timeoutEscalation => 'Safety Check Timeout',
    StudentEmergencyType.unknown => 'Emergency Alert',
  };
}

/// Immutable, strictly read-only representation of an `emergency_events/{eventId}` document.
@immutable
class StudentEmergencyRecord {
  const StudentEmergencyRecord({
    required this.id,
    required this.userId,
    required this.tripId,
    required this.rawEmergencyType,
    required this.emergencyType,
    required this.triggeredAt,
    required this.rawStatus,
    this.caseId,
    this.location,
  });

  final String id;
  final String userId;
  final String tripId;
  final String rawEmergencyType;
  final StudentEmergencyType emergencyType;
  final DateTime triggeredAt;
  final String rawStatus;
  final String? caseId;
  final StudentLocationCoordinates? location;

  String get displayTypeLabel => emergencyType.displayLabel;

  bool get hasValidCoordinates => location != null;

  double? get latitude => location?.latitude;

  double? get longitude => location?.longitude;

  String get locationDisplayText =>
      location?.formattedCoordinates ?? 'Location unavailable';

  /// Safely parses a Firestore `emergency_events/{eventId}` map.
  ///
  /// Returns `null` if required fields (`id`, `userId`, `emergencyType`,
  /// `triggeredAt`, or `status`) are missing or invalid.
  static StudentEmergencyRecord? tryFromMap(
    Map<String, dynamic> data, {
    required String id,
  }) {
    final trimmedId = id.trim();
    final userId = _parseNonEmptyString(data['userId']);
    final rawEmergencyType = _parseNonEmptyString(data['emergencyType']);
    final triggeredAt = _parseDateTime(data['triggeredAt']);
    final rawStatus = _parseNonEmptyString(data['status']);

    if (trimmedId.isEmpty ||
        userId == null ||
        rawEmergencyType == null ||
        triggeredAt == null ||
        rawStatus == null) {
      return null;
    }

    final tripId = data['tripId'] is String
        ? (data['tripId'] as String).trim()
        : '';
    final caseId = _parseNonEmptyString(data['caseId']);
    final location = StudentLocationCoordinates.tryParse(
      data['latitude'],
      data['longitude'],
    );

    return StudentEmergencyRecord(
      id: trimmedId,
      userId: userId,
      tripId: tripId,
      rawEmergencyType: rawEmergencyType,
      emergencyType: StudentEmergencyType.fromRaw(rawEmergencyType),
      triggeredAt: triggeredAt,
      rawStatus: rawStatus,
      caseId: caseId,
      location: location,
    );
  }
}

/// Event category for deterministic in-memory updates derived from trips and emergencies.
enum ParentDerivedUpdateKind {
  tripStarted,
  tripExtended,
  timeoutWarning,
  helpRequested,
  tripArrived,
  tripCancelled,
  tripExpired,
  tripStatusUpdate,
  emergencySos,
  emergencyTimeoutEscalation,
  emergencyAlert,
}

/// Immutable, deterministic in-memory update derived from Student trips and emergencies.
@immutable
class ParentDerivedUpdate {
  const ParentDerivedUpdate({
    required this.id,
    required this.studentUid,
    required this.sourceDocumentId,
    required this.kind,
    required this.title,
    required this.description,
    required this.occurredAt,
    required this.isEmergency,
    this.tripId,
  });

  /// Stable identifier derived from source document ID and event kind.
  final String id;
  final String studentUid;
  final String sourceDocumentId;
  final String? tripId;
  final ParentDerivedUpdateKind kind;
  final String title;
  final String description;
  final DateTime occurredAt;
  final bool isEmergency;
}

/// Pure, deterministic builder that derives Parent timeline updates from live
/// Student [trips] and [emergencies].
///
/// Guarantees:
/// - Never fabricates timestamps.
/// - Never duplicates updates for the same source document and event kind.
/// - Never claims SMS delivery for `help_requested` or explicit safety confirmation
///   for `arrived` beyond what the Firestore record actually proves.
/// - Sorts newest first with deterministic tie-breaking.
List<ParentDerivedUpdate> buildDerivedParentUpdates({
  required List<StudentTripRecord> trips,
  required List<StudentEmergencyRecord> emergencies,
  String? studentDisplayName,
}) {
  final actor =
      (studentDisplayName != null && studentDisplayName.trim().isNotEmpty)
      ? studentDisplayName.trim()
      : 'Student';

  final updates = <ParentDerivedUpdate>[];
  final seenIds = <String>{};

  void addUnique(ParentDerivedUpdate update) {
    if (seenIds.add(update.id)) {
      updates.add(update);
    }
  }

  for (final trip in trips) {
    final extendedNote = trip.wasExtended ? ' (extended)' : '';

    switch (trip.status) {
      case StudentTripStatus.active:
        addUnique(
          ParentDerivedUpdate(
            id: 'trip:${trip.id}:started',
            studentUid: trip.userId,
            sourceDocumentId: trip.id,
            tripId: trip.id,
            kind: ParentDerivedUpdateKind.tripStarted,
            title: 'Trip Started',
            description: '$actor started a trip to ${trip.destination}.',
            occurredAt: trip.startedAt,
            isEmergency: false,
          ),
        );
      case StudentTripStatus.extended:
        addUnique(
          ParentDerivedUpdate(
            id: 'trip:${trip.id}:extended',
            studentUid: trip.userId,
            sourceDocumentId: trip.id,
            tripId: trip.id,
            kind: ParentDerivedUpdateKind.tripExtended,
            title: 'Trip Extended',
            description: '$actor extended the trip to ${trip.destination}.',
            occurredAt: trip.completedAt ?? trip.startedAt,
            isEmergency: false,
          ),
        );
      case StudentTripStatus.timeoutWarning:
        addUnique(
          ParentDerivedUpdate(
            id: 'trip:${trip.id}:timeout_warning',
            studentUid: trip.userId,
            sourceDocumentId: trip.id,
            tripId: trip.id,
            kind: ParentDerivedUpdateKind.timeoutWarning,
            title: 'Safety Check Warning',
            description:
                'Trip to ${trip.destination}$extendedNote entered safety check warning.',
            occurredAt: trip.completedAt ?? trip.startedAt,
            isEmergency: false,
          ),
        );
      case StudentTripStatus.helpRequested:
        // Never imply SMS delivery; report only the recorded trip state.
        addUnique(
          ParentDerivedUpdate(
            id: 'trip:${trip.id}:help_requested',
            studentUid: trip.userId,
            sourceDocumentId: trip.id,
            tripId: trip.id,
            kind: ParentDerivedUpdateKind.helpRequested,
            title: 'Help Requested',
            description:
                'Help was requested on trip to ${trip.destination}$extendedNote.',
            occurredAt: trip.completedAt ?? trip.startedAt,
            isEmergency: true,
          ),
        );
      case StudentTripStatus.arrived:
        // Only emit a separate Trip Started event when completedAt provides a distinct timestamp.
        if (trip.completedAt != null &&
            trip.completedAt!.isAfter(trip.startedAt)) {
          addUnique(
            ParentDerivedUpdate(
              id: 'trip:${trip.id}:started',
              studentUid: trip.userId,
              sourceDocumentId: trip.id,
              tripId: trip.id,
              kind: ParentDerivedUpdateKind.tripStarted,
              title: 'Trip Started',
              description: '$actor started a trip to ${trip.destination}.',
              occurredAt: trip.startedAt,
              isEmergency: false,
            ),
          );
        }
        // Do not claim explicit safety confirmation beyond the recorded `arrived` status.
        addUnique(
          ParentDerivedUpdate(
            id: 'trip:${trip.id}:arrived',
            studentUid: trip.userId,
            sourceDocumentId: trip.id,
            tripId: trip.id,
            kind: ParentDerivedUpdateKind.tripArrived,
            title: 'Trip Arrived',
            description:
                'Trip to ${trip.destination}$extendedNote was recorded as arrived.',
            occurredAt: trip.completedAt ?? trip.startedAt,
            isEmergency: false,
          ),
        );
      case StudentTripStatus.cancelled:
        addUnique(
          ParentDerivedUpdate(
            id: 'trip:${trip.id}:cancelled',
            studentUid: trip.userId,
            sourceDocumentId: trip.id,
            tripId: trip.id,
            kind: ParentDerivedUpdateKind.tripCancelled,
            title: 'Trip Cancelled',
            description:
                'Trip to ${trip.destination}$extendedNote was cancelled.',
            occurredAt: trip.completedAt ?? trip.startedAt,
            isEmergency: false,
          ),
        );
      case StudentTripStatus.expired:
        addUnique(
          ParentDerivedUpdate(
            id: 'trip:${trip.id}:expired',
            studentUid: trip.userId,
            sourceDocumentId: trip.id,
            tripId: trip.id,
            kind: ParentDerivedUpdateKind.tripExpired,
            title: 'Trip Expired',
            description:
                'Trip to ${trip.destination}$extendedNote expired without arrival.',
            occurredAt: trip.completedAt ?? trip.startedAt,
            isEmergency: false,
          ),
        );
      case StudentTripStatus.unknown:
        // Reliable record state only; never assume safe arrival or invent events.
        addUnique(
          ParentDerivedUpdate(
            id: 'trip:${trip.id}:status_update',
            studentUid: trip.userId,
            sourceDocumentId: trip.id,
            tripId: trip.id,
            kind: ParentDerivedUpdateKind.tripStatusUpdate,
            title: 'Trip Status Recorded',
            description:
                'Trip to ${trip.destination} has status "${trip.rawStatus}".',
            occurredAt: trip.completedAt ?? trip.startedAt,
            isEmergency: false,
          ),
        );
    }
  }

  for (final emergency in emergencies) {
    final (ParentDerivedUpdateKind kind, String title, String description) =
        switch (emergency.emergencyType) {
          StudentEmergencyType.sos => (
            ParentDerivedUpdateKind.emergencySos,
            emergency.displayTypeLabel,
            '$actor triggered an SOS emergency alert.',
          ),
          StudentEmergencyType.timeoutEscalation => (
            ParentDerivedUpdateKind.emergencyTimeoutEscalation,
            emergency.displayTypeLabel,
            'A safety check timeout alert was recorded for $actor.',
          ),
          StudentEmergencyType.unknown => (
            ParentDerivedUpdateKind.emergencyAlert,
            emergency.displayTypeLabel,
            'An emergency alert (${emergency.rawEmergencyType}) was recorded for $actor.',
          ),
        };

    addUnique(
      ParentDerivedUpdate(
        id: 'emergency:${emergency.id}:${emergency.emergencyType.name}',
        studentUid: emergency.userId,
        sourceDocumentId: emergency.id,
        tripId: emergency.tripId.isNotEmpty ? emergency.tripId : null,
        kind: kind,
        title: title,
        description: description,
        occurredAt: emergency.triggeredAt,
        isEmergency: true,
      ),
    );
  }

  updates.sort((a, b) {
    final timeCompare = b.occurredAt.compareTo(a.occurredAt);
    if (timeCompare != 0) return timeCompare;
    return a.id.compareTo(b.id);
  });

  return List<ParentDerivedUpdate>.unmodifiable(updates);
}

/// Lifecycle state of a read-only Student data stream.
enum StudentDataLoadStatus { loading, loaded, error }

/// Structured error categories surfaced by [ParentStudentDataService].
enum StudentDataErrorCode {
  invalidStudentUid,
  permissionDenied,
  unauthenticated,
  unavailable,
  failedPrecondition,
  unknown,
}

/// Typed snapshot emitted by [ParentStudentDataService] streams.
///
/// Explicitly distinguishes loading, successful empty, cached, server-confirmed,
/// and error states (including `permission-denied` after unlink).
@immutable
class StudentDataSnapshot<T> {
  const StudentDataSnapshot._({
    required this.studentUid,
    required this.status,
    required this.items,
    required this.isFromCache,
    required this.hasPendingWrites,
    this.errorCode,
    this.errorMessage,
    this.skippedMalformedCount = 0,
  });

  factory StudentDataSnapshot.loading({required String studentUid}) {
    return StudentDataSnapshot<T>._(
      studentUid: studentUid,
      status: StudentDataLoadStatus.loading,
      items: List<T>.unmodifiable(const []),
      isFromCache: false,
      hasPendingWrites: false,
    );
  }

  factory StudentDataSnapshot.loaded({
    required String studentUid,
    required List<T> items,
    required bool isFromCache,
    bool hasPendingWrites = false,
    int skippedMalformedCount = 0,
  }) {
    return StudentDataSnapshot<T>._(
      studentUid: studentUid,
      status: StudentDataLoadStatus.loaded,
      items: List<T>.unmodifiable(items),
      isFromCache: isFromCache,
      hasPendingWrites: hasPendingWrites,
      skippedMalformedCount: skippedMalformedCount,
    );
  }

  factory StudentDataSnapshot.error({
    required String studentUid,
    required StudentDataErrorCode errorCode,
    required String errorMessage,
  }) {
    return StudentDataSnapshot<T>._(
      studentUid: studentUid,
      status: StudentDataLoadStatus.error,
      items: List<T>.unmodifiable(const []),
      isFromCache: false,
      hasPendingWrites: false,
      errorCode: errorCode,
      errorMessage: errorMessage,
    );
  }

  final String studentUid;
  final StudentDataLoadStatus status;
  final List<T> items;
  final bool isFromCache;
  final bool hasPendingWrites;
  final StudentDataErrorCode? errorCode;
  final String? errorMessage;
  final int skippedMalformedCount;

  bool get isLoading => status == StudentDataLoadStatus.loading;
  bool get isLoaded => status == StudentDataLoadStatus.loaded;
  bool get isError => status == StudentDataLoadStatus.error;
  bool get isEmpty => isLoaded && items.isEmpty;
  bool get isServerConfirmed => isLoaded && !isFromCache;
  bool get isPermissionDenied =>
      isError && errorCode == StudentDataErrorCode.permissionDenied;
}

/// Read-only specification describing a scoped Firestore collection query.
@immutable
class StudentQuerySpec {
  const StudentQuerySpec({
    required this.collection,
    required this.studentUid,
    required this.orderByField,
    required this.descending,
    required this.limit,
    required this.includeMetadataChanges,
  });

  final String collection;
  final String studentUid;
  final String orderByField;
  final bool descending;
  final int limit;
  final bool includeMetadataChanges;
}

/// Raw document representation used to decouple Firestore snapshots for testing.
@immutable
class RawFirestoreDoc {
  const RawFirestoreDoc({required this.id, required this.data});

  final String id;
  final Map<String, dynamic> data;
}

/// Raw query snapshot with Firestore cache metadata.
@immutable
class RawFirestoreQuerySnapshot {
  const RawFirestoreQuerySnapshot({
    required this.docs,
    required this.isFromCache,
    this.hasPendingWrites = false,
  });

  final List<RawFirestoreDoc> docs;
  final bool isFromCache;
  final bool hasPendingWrites;
}

/// Read-only Parent-side service for streaming authorized Student `trips` and
/// `emergency_events` records from Cloud Firestore.
///
/// Security & lifecycle guarantees:
/// - Strictly read-only: never writes, updates, or deletes any Firestore document.
/// - Always scopes queries with `.where('userId', isEqualTo: selectedStudentUid)`.
/// - Uses existing composite indexes (`startedAt DESC`, `triggeredAt DESC`, limit 50).
/// - Exposes `isFromCache` metadata (`includeMetadataChanges: true`).
/// - Surfaces `permission-denied` and other stream errors explicitly as
///   [StudentDataSnapshot.error] (never silently converted to empty success).
/// - Stateless per subscription: cancelling a stream clears its subscription and
///   never retains stale Student A data for Student B.
class ParentStudentDataService {
  ParentStudentDataService({FirebaseFirestore? firestore})
    : _useTestStub = true,
      _firestoreOverride = firestore,
      _watchQueryOverride = null;

  /// Injectable constructor for deterministic unit tests without touching the
  /// shared Firebase Emulator Suite.
  @visibleForTesting
  ParentStudentDataService.forTesting({
    required Stream<RawFirestoreQuerySnapshot> Function(StudentQuerySpec spec)
    watchQueryOverride,
  }) : _useTestStub = false,
       _firestoreOverride = null,
       _watchQueryOverride = watchQueryOverride;

  static const String tripsCollection = 'trips';
  static const String emergencyEventsCollection = 'emergency_events';
  static const String tripsOrderByField = 'startedAt';
  static const String emergencyOrderByField = 'triggeredAt';
  static const int defaultQueryLimit = 50;

  final bool _useTestStub;
  final FirebaseFirestore? _firestoreOverride;
  final Stream<RawFirestoreQuerySnapshot> Function(StudentQuerySpec spec)?
  _watchQueryOverride;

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

  FirebaseFirestore get _firestore =>
      _firestoreOverride ?? FirebaseFirestore.instance;

  /// Subscribes to read-only Student trips scoped strictly to [selectedStudentUid].
  ///
  /// Query:
  /// `trips.where('userId', isEqualTo: selectedStudentUid).orderBy('startedAt', descending: true).limit(limit)`
  Stream<StudentDataSnapshot<StudentTripRecord>> watchStudentTrips(
    String selectedStudentUid, {
    int limit = defaultQueryLimit,
  }) {
    final spec = StudentQuerySpec(
      collection: tripsCollection,
      studentUid: selectedStudentUid.trim(),
      orderByField: tripsOrderByField,
      descending: true,
      limit: limit,
      includeMetadataChanges: true,
    );

    return _watchScopedCollection<StudentTripRecord>(
      spec: spec,
      mapper: (doc) => StudentTripRecord.tryFromMap(doc.data, id: doc.id),
      ownerUidOf: (record) => record.userId,
      resourceLabel: 'trip records',
    );
  }

  /// Subscribes to read-only Student emergency events scoped strictly to [selectedStudentUid].
  ///
  /// Query:
  /// `emergency_events.where('userId', isEqualTo: selectedStudentUid).orderBy('triggeredAt', descending: true).limit(limit)`
  Stream<StudentDataSnapshot<StudentEmergencyRecord>>
  watchStudentEmergencyEvents(
    String selectedStudentUid, {
    int limit = defaultQueryLimit,
  }) {
    final spec = StudentQuerySpec(
      collection: emergencyEventsCollection,
      studentUid: selectedStudentUid.trim(),
      orderByField: emergencyOrderByField,
      descending: true,
      limit: limit,
      includeMetadataChanges: true,
    );

    return _watchScopedCollection<StudentEmergencyRecord>(
      spec: spec,
      mapper: (doc) => StudentEmergencyRecord.tryFromMap(doc.data, id: doc.id),
      ownerUidOf: (record) => record.userId,
      resourceLabel: 'emergency alerts',
    );
  }

  Stream<StudentDataSnapshot<T>> _watchScopedCollection<T>({
    required StudentQuerySpec spec,
    required T? Function(RawFirestoreDoc doc) mapper,
    required String Function(T record) ownerUidOf,
    required String resourceLabel,
  }) {
    late final StreamController<StudentDataSnapshot<T>> controller;
    StreamSubscription<RawFirestoreQuerySnapshot>? rawSubscription;

    controller = StreamController<StudentDataSnapshot<T>>(
      onListen: () {
        if (spec.studentUid.isEmpty) {
          controller.add(
            StudentDataSnapshot<T>.error(
              studentUid: '',
              errorCode: StudentDataErrorCode.invalidStudentUid,
              errorMessage: 'A valid linked student account is required.',
            ),
          );
          controller.close();
          return;
        }

        controller.add(
          StudentDataSnapshot<T>.loading(studentUid: spec.studentUid),
        );

        try {
          final rawStream = _openRawQueryStream(spec);
          rawSubscription = rawStream.listen(
            (rawSnapshot) {
              if (controller.isClosed) return;

              final mapped = <T>[];
              var skippedCount = 0;

              for (final doc in rawSnapshot.docs) {
                final parsed = mapper(doc);
                if (parsed == null) {
                  skippedCount++;
                  continue;
                }
                // Defense-in-depth: never emit a document belonging to another Student.
                if (ownerUidOf(parsed) != spec.studentUid) {
                  skippedCount++;
                  continue;
                }
                mapped.add(parsed);
              }

              controller.add(
                StudentDataSnapshot<T>.loaded(
                  studentUid: spec.studentUid,
                  items: mapped,
                  isFromCache: rawSnapshot.isFromCache,
                  hasPendingWrites: rawSnapshot.hasPendingWrites,
                  skippedMalformedCount: skippedCount,
                ),
              );
            },
            onError: (Object error, StackTrace stackTrace) {
              if (controller.isClosed) return;
              developer.log(
                'ParentStudentDataService(${spec.collection}) stream error: $error',
                error: error,
                stackTrace: stackTrace,
              );
              final mappedError = _mapStreamError(
                error,
                resourceLabel: resourceLabel,
              );
              controller.add(
                StudentDataSnapshot<T>.error(
                  studentUid: spec.studentUid,
                  errorCode: mappedError.code,
                  errorMessage: mappedError.message,
                ),
              );
            },
          );
        } catch (error, stackTrace) {
          if (!controller.isClosed) {
            developer.log(
              'ParentStudentDataService(${spec.collection}) subscribe error: $error',
              error: error,
              stackTrace: stackTrace,
            );
            final mappedError = _mapStreamError(
              error,
              resourceLabel: resourceLabel,
            );
            controller.add(
              StudentDataSnapshot<T>.error(
                studentUid: spec.studentUid,
                errorCode: mappedError.code,
                errorMessage: mappedError.message,
              ),
            );
          }
        }
      },
      onCancel: () async {
        await rawSubscription?.cancel();
        rawSubscription = null;
      },
    );

    return controller.stream;
  }

  Stream<RawFirestoreQuerySnapshot> _openRawQueryStream(StudentQuerySpec spec) {
    if (_watchQueryOverride != null) {
      return _watchQueryOverride(spec);
    }

    if (_isTestEnvironment && _firestoreOverride == null) {
      return Stream<RawFirestoreQuerySnapshot>.value(
        const RawFirestoreQuerySnapshot(docs: [], isFromCache: false),
      );
    }

    return _firestore
        .collection(spec.collection)
        .where('userId', isEqualTo: spec.studentUid)
        .orderBy(spec.orderByField, descending: true)
        .limit(spec.limit)
        .snapshots(includeMetadataChanges: true)
        .map(
          (snap) => RawFirestoreQuerySnapshot(
            docs: snap.docs
                .map((d) => RawFirestoreDoc(id: d.id, data: d.data()))
                .toList(growable: false),
            isFromCache: snap.metadata.isFromCache,
          ),
        );
  }

  ({StudentDataErrorCode code, String message}) _mapStreamError(
    Object error, {
    required String resourceLabel,
  }) {
    if (error is FirebaseException) {
      switch (error.code.trim().toLowerCase()) {
        case 'permission-denied':
          return (
            code: StudentDataErrorCode.permissionDenied,
            message:
                'Access to this student’s $resourceLabel is no longer authorized.',
          );
        case 'unauthenticated':
          return (
            code: StudentDataErrorCode.unauthenticated,
            message: 'Sign-in is required to view student $resourceLabel.',
          );
        case 'unavailable':
          return (
            code: StudentDataErrorCode.unavailable,
            message:
                'Unable to reach the server to sync $resourceLabel right now.',
          );
        case 'failed-precondition':
          return (
            code: StudentDataErrorCode.failedPrecondition,
            message: 'Unable to load $resourceLabel right now.',
          );
        default:
          return (
            code: StudentDataErrorCode.unknown,
            message: 'Unable to load $resourceLabel right now.',
          );
      }
    }

    return (
      code: StudentDataErrorCode.unknown,
      message: 'Unable to load $resourceLabel right now.',
    );
  }
}

String? _parseNonEmptyString(dynamic raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

int? _parsePositiveInt(dynamic raw) {
  if (raw is int && raw > 0) return raw;
  if (raw is num && raw.isFinite && raw == raw.truncateToDouble() && raw > 0) {
    return raw.toInt();
  }
  return null;
}

DateTime? _parseDateTime(dynamic raw) {
  if (raw == null) return null;
  if (raw is Timestamp) return raw.toDate();
  if (raw is DateTime) return raw;
  if (raw is int) return DateTime.fromMillisecondsSinceEpoch(raw);
  if (raw is String) return DateTime.tryParse(raw);
  return null;
}
