enum TripStatus { noActiveTrip, inProgress, safeArrival }

enum EmergencyStatus { newAlert, seen, acknowledged, resolved }

class ParentUpdate {
  const ParentUpdate({
    required this.id,
    required this.title,
    required this.description,
    required this.occurredAt,
    this.isSeen = false,
    this.tripId,
  });

  final String id;
  final String title;
  final String description;
  final DateTime occurredAt;
  final bool isSeen;
  final String? tripId;

  ParentUpdate copyWith({bool? isSeen}) {
    return ParentUpdate(
      id: id,
      title: title,
      description: description,
      occurredAt: occurredAt,
      isSeen: isSeen ?? this.isSeen,
      tripId: tripId,
    );
  }
}

class TripRecord {
  const TripRecord({
    required this.id,
    required this.destination,
    required this.startedAt,
    required this.expectedArrival,
    required this.lastLocation,
    this.arrivedAt,
  });

  final String id;
  final String destination;
  final DateTime startedAt;
  final DateTime expectedArrival;
  final String lastLocation;
  final DateTime? arrivedAt;

  TripRecord copyWith({DateTime? arrivedAt, bool clearArrivedAt = false}) {
    return TripRecord(
      id: id,
      destination: destination,
      startedAt: startedAt,
      expectedArrival: expectedArrival,
      lastLocation: lastLocation,
      arrivedAt: clearArrivedAt ? null : arrivedAt ?? this.arrivedAt,
    );
  }
}

class EmergencyRecord {
  const EmergencyRecord({
    required this.id,
    required this.type,
    required this.studentName,
    required this.triggeredAt,
    required this.location,
    required this.status,
    this.latitude,
    this.longitude,
    this.isDemo = false,
    this.seenAt,
    this.acknowledgedAt,
    this.resolvedAt,
  });

  final String id;
  final String type;
  final String studentName;
  final DateTime triggeredAt;
  final String location;
  final EmergencyStatus status;
  final double? latitude;
  final double? longitude;
  final bool isDemo;
  final DateTime? seenAt;
  final DateTime? acknowledgedAt;
  final DateTime? resolvedAt;

  bool get isUnresolved {
    return status == EmergencyStatus.newAlert ||
        status == EmergencyStatus.seen ||
        status == EmergencyStatus.acknowledged;
  }

  bool get hasValidCoordinates {
    final lat = latitude;
    final lng = longitude;
    return lat != null &&
        lng != null &&
        lat.isFinite &&
        lng.isFinite &&
        lat >= -90 &&
        lat <= 90 &&
        lng >= -180 &&
        lng <= 180;
  }

  EmergencyRecord copyWith({
    EmergencyStatus? status,
    double? latitude,
    double? longitude,
    bool? isDemo,
    DateTime? seenAt,
    DateTime? acknowledgedAt,
    DateTime? resolvedAt,
  }) {
    return EmergencyRecord(
      id: id,
      type: type,
      studentName: studentName,
      triggeredAt: triggeredAt,
      location: location,
      status: status ?? this.status,
      latitude: latitude ?? this.latitude,
      longitude: longitude ?? this.longitude,
      isDemo: isDemo ?? this.isDemo,
      seenAt: seenAt ?? this.seenAt,
      acknowledgedAt: acknowledgedAt ?? this.acknowledgedAt,
      resolvedAt: resolvedAt ?? this.resolvedAt,
    );
  }
}

class DemoParentData {
  DemoParentData()
    : now = DateTime.now(),
      updates = [],
      trips = [],
      emergencies = [] {
    updates
      ..add(
        ParentUpdate(
          id: 'update-trip-started',
          title: 'Trip Started',
          description: 'Alex started a trip to PUP Santa Maria.',
          occurredAt: now.subtract(const Duration(minutes: 28)),
          tripId: 'trip-current',
        ),
      )
      ..add(
        ParentUpdate(
          id: 'update-safe-arrival',
          title: 'Safe Arrival Confirmed',
          description: 'Alex arrived safely at PUP Santa Maria.',
          occurredAt: now.subtract(const Duration(days: 1, hours: 2)),
          isSeen: true,
          tripId: 'trip-yesterday',
        ),
      );

    trips
      ..add(
        TripRecord(
          id: 'trip-current',
          destination: 'PUP Santa Maria',
          startedAt: now.subtract(const Duration(minutes: 28)),
          expectedArrival: now.add(const Duration(minutes: 14)),
          lastLocation: 'National Highway, Santa Maria',
        ),
      )
      ..add(
        TripRecord(
          id: 'trip-yesterday',
          destination: 'PUP Santa Maria',
          startedAt: now.subtract(const Duration(days: 1, hours: 3)),
          expectedArrival: now.subtract(const Duration(days: 1, hours: 2)),
          arrivedAt: now.subtract(const Duration(days: 1, hours: 2)),
          lastLocation: 'PUP Santa Maria',
        ),
      )
      ..add(
        TripRecord(
          id: 'trip-two-days',
          destination: 'Santa Maria Town Center',
          startedAt: now.subtract(const Duration(days: 2, hours: 4)),
          expectedArrival: now.subtract(const Duration(days: 2, hours: 3)),
          arrivedAt: now.subtract(const Duration(days: 2, hours: 3)),
          lastLocation: 'Santa Maria Town Center',
        ),
      );

    emergencies
      ..add(
        EmergencyRecord(
          id: 'emergency-help',
          type: 'Need Help',
          studentName: studentName,
          triggeredAt: now.subtract(const Duration(minutes: 12)),
          location: 'Bocaue-Santa Maria Road, Santa Maria',
          status: EmergencyStatus.newAlert,
          latitude: 14.8058,
          longitude: 120.9575,
        ),
      )
      ..add(
        EmergencyRecord(
          id: 'emergency-distress',
          type: 'Send Distress Signal',
          studentName: studentName,
          triggeredAt: now.subtract(const Duration(days: 1, hours: 1)),
          location: 'PUP Santa Maria campus',
          status: EmergencyStatus.seen,
          latitude: 14.8694,
          longitude: 120.9991,
        ),
      )
      ..add(
        EmergencyRecord(
          id: 'emergency-widget',
          type: 'SOS Widget',
          studentName: studentName,
          triggeredAt: now.subtract(const Duration(days: 3)),
          location: 'Santa Maria, Bulacan',
          status: EmergencyStatus.acknowledged,
          latitude: 14.8181,
          longitude: 120.9592,
        ),
      )
      ..add(
        EmergencyRecord(
          id: 'emergency-timeout',
          type: 'Safety Check Timeout',
          studentName: studentName,
          triggeredAt: now.subtract(const Duration(days: 5)),
          location: 'Location unavailable',
          status: EmergencyStatus.resolved,
        ),
      )
      ..add(
        EmergencyRecord(
          id: 'emergency-demo-map',
          type: 'DEMO — Maps Preview',
          studentName: 'DEMO RECORD',
          triggeredAt: now.subtract(const Duration(minutes: 30)),
          location: 'DEMO LOCATION (sample only; not a student location)',
          status: EmergencyStatus.seen,
          latitude: 14.86942717,
          longitude: 120.9991396,
          isDemo: true,
        ),
      );
  }

  final DateTime now;
  final String studentName = 'Alex Santos';
  final String school = 'PUP Santa Maria';
  final String course = 'BS Information Technology';
  final List<ParentUpdate> updates;
  final List<TripRecord> trips;
  final List<EmergencyRecord> emergencies;

  bool isStudentLinked = true;
  TripStatus tripStatus = TripStatus.inProgress;
  bool tripNotificationsEnabled = true;
  bool arrivalNotificationsEnabled = true;
  bool emergencyNotificationsEnabled = true;

  EmergencyRecord? get activeEmergency {
    for (final emergency in emergencies) {
      if (emergency.isUnresolved) {
        return emergency;
      }
    }
    return null;
  }
}

String tripStatusLabel(TripStatus status) {
  return switch (status) {
    TripStatus.noActiveTrip => 'No active trip',
    TripStatus.inProgress => 'Trip in progress',
    TripStatus.safeArrival => 'Safe arrival confirmed',
  };
}

String emergencyStatusLabel(EmergencyStatus status) {
  return switch (status) {
    EmergencyStatus.newAlert => 'Pending',
    EmergencyStatus.seen => 'Seen',
    EmergencyStatus.acknowledged => 'Acknowledged',
    EmergencyStatus.resolved => 'Resolved',
  };
}
