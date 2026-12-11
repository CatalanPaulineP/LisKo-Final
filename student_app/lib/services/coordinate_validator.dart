// ==============================================================================
// Lisko Mobile Safety Application - Core Services
// File: lib/services/coordinate_validator.dart
//
// Role & Architectural Context:
// Shared geographic coordinate validation utility for Student App services
// (LocationService, LocalStorageService, SmsAlertService, FirebaseService).
//
// Validation Contract:
// - `CoordinateState.valid`: Both latitude and longitude are present, finite,
//   and within [-90.0, 90.0] and [-180.0, 180.0], explicitly including (0.0, 0.0).
// - `CoordinateState.unavailable`: Both latitude and longitude are null.
// - `CoordinateState.invalid`: Only one coordinate is present, either value is
//   non-finite (NaN / Infinity), or either value is outside geographic bounds.
// ==============================================================================

/// Classification of a geographic coordinate pair.
enum CoordinateState {
  /// Both coordinates are present, finite, and within valid geographic bounds.
  valid,

  /// Both coordinates are absent (null).
  unavailable,

  /// Partial pair, non-finite number (NaN/Infinity), or out-of-range bounds.
  invalid,
}

/// Structured validation result for a `(latitude, longitude)` pair.
class CoordinateValidationResult {
  const CoordinateValidationResult._({
    required this.state,
    this.latitude,
    this.longitude,
  });

  final CoordinateState state;
  final double? latitude;
  final double? longitude;

  bool get isValid => state == CoordinateState.valid;
  bool get isUnavailable => state == CoordinateState.unavailable;
  bool get isInvalid => state == CoordinateState.invalid;
}

/// Validates a `(latitude, longitude)` pair without rejecting genuine `(0, 0)`.
CoordinateValidationResult validateCoordinates(
  double? latitude,
  double? longitude,
) {
  if (latitude == null && longitude == null) {
    return const CoordinateValidationResult._(
      state: CoordinateState.unavailable,
    );
  }

  if (latitude == null || longitude == null) {
    return const CoordinateValidationResult._(state: CoordinateState.invalid);
  }

  if (!latitude.isFinite || !longitude.isFinite) {
    return const CoordinateValidationResult._(state: CoordinateState.invalid);
  }

  if (latitude < -90.0 ||
      latitude > 90.0 ||
      longitude < -180.0 ||
      longitude > 180.0) {
    return const CoordinateValidationResult._(state: CoordinateState.invalid);
  }

  return CoordinateValidationResult._(
    state: CoordinateState.valid,
    latitude: latitude,
    longitude: longitude,
  );
}
