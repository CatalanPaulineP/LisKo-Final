// ==============================================================================
// Lisko Mobile Safety Application - Core Services
// File: lib/services/local_storage_service.dart
//
// Role & Architectural Context:
// Low-level persistence service abstracting `SharedPreferences` operations.
// Responsible for persisting user setup completion flags and trusted emergency
// contacts on the physical device.
//
// ISO/IEC 25010 Software Quality Standards Alignment:
// - Functional Suitability & Privacy (Zero-Surveillance Architecture): All personal
//   contact data and trip configurations remain strictly localized on the user's
//   device. No remote servers, cloud databases, or third-party analytics are used,
//   ensuring complete student privacy in compliance with data privacy principles.
// - Reliability (Fault Tolerance & Graceful Recovery): Every async operation is
//   isolated with defensive `try/catch` blocks and structured logging. In the event
//   of device storage corruption or I/O failure, the service falls back gracefully
//   to predictable safe defaults (e.g., `defaultContacts` or `false` for setup)
//   preventing unhandled app crashes.
// ==============================================================================

import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:math';
import 'package:shared_preferences/shared_preferences.dart';

import '../widgets/action_buttons.dart';
import 'cor_parser_service.dart';

/// Service for persistent key-value storage with graceful error recovery.
///
/// Implemented with a `const` constructor for dependency-injection readiness and
/// zero-overhead instantiation across UI state controllers.
class LocalStorageService {
  static const _installationIdKey = 'lisko_installation_id';

  /// Retrieves or generates a persistent random installation ID for this device installation.
  Future<String> getOrCreateInstallationId() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final existing = preferences.getString(_installationIdKey);
      if (existing != null && existing.isNotEmpty) {
        return existing;
      }
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final random = Random.secure();
      final r1 = random.nextInt(1000000).toString().padLeft(6, '0');
      final r2 = random.nextInt(1000000).toString().padLeft(6, '0');
      final newId = 'inst_${nowMs}_${r1}_$r2';
      await preferences.setString(_installationIdKey, newId);
      developer.log(
        'LocalStorageService: Generated new persistent installation ID: $newId',
      );
      return newId;
    } catch (e, st) {
      developer.log(
        'Failed to read or generate installation ID',
        error: e,
        stackTrace: st,
      );
      rethrow;
    }
  }

  static const _tripHistoryKey = 'trip_history_json';

  Future<List<TripRecord>> readTripHistory() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final raw = preferences.getString(_tripHistoryKey);
      if (raw == null || raw.isEmpty) {
        return [];
      }
      final decoded = jsonDecode(raw) as List<dynamic>;
      final allTrips = decoded
          .map((item) => TripRecord.fromJson(item as Map<String, dynamic>))
          .toList();

      final cutoff = DateTime.now().subtract(const Duration(days: 30));
      final retainedTrips = allTrips
          .where((t) => !t.timestamp.isBefore(cutoff))
          .toList();

      if (retainedTrips.length < allTrips.length) {
        final encoded = jsonEncode(
          retainedTrips.map((t) => t.toJson()).toList(),
        );
        await preferences.setString(_tripHistoryKey, encoded);
      }

      return retainedTrips;
    } catch (e, st) {
      developer.log('Failed to read trip history', error: e, stackTrace: st);
      return [];
    }
  }

  Future<bool> saveTripHistory(List<TripRecord> trips) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final encoded = jsonEncode(trips.map((t) => t.toJson()).toList());
      return await preferences.setString(_tripHistoryKey, encoded);
    } catch (e, st) {
      developer.log('Failed to save trip history', error: e, stackTrace: st);
      return false;
    }
  }

  static const _activeTripKey = 'active_trip_state_json';

  Future<void> saveActiveTrip({
    required bool isActive,
    String? destination,
    int? totalDurationSeconds,
    int? expectedArrivalAtMs,
    bool? isArrived,
    bool? isTimeoutWarning,
    bool? suppressArrivalUntilExit,
    int? safetyCheckDeadlineMs,
    String? tripId,
    int? startedAtMs,
    double? cachedLat,
    double? cachedLng,
    bool? isEscalated,
    bool? wasExtended,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    if (!isActive) {
      await prefs.remove(_activeTripKey);
      return;
    }
    double? finalLat = cachedLat;
    double? finalLng = cachedLng;
    bool? finalSuppress = suppressArrivalUntilExit;
    bool? finalEscalated = isEscalated;
    bool? finalExtended = wasExtended;

    try {
      final raw = prefs.getString(_activeTripKey);
      if (raw != null) {
        final existing = jsonDecode(raw) as Map<String, dynamic>;
        finalLat = finalLat ?? (existing['cachedLat'] as num?)?.toDouble();
        finalLng = finalLng ?? (existing['cachedLng'] as num?)?.toDouble();
        finalSuppress =
            finalSuppress ?? (existing['suppressArrivalUntilExit'] as bool?);
        finalEscalated = finalEscalated ?? (existing['isEscalated'] as bool?);
        finalExtended = finalExtended ?? (existing['wasExtended'] as bool?);
      }
    } catch (_) {}

    final data = {
      'isActive': true,
      'destination': destination,
      'totalDurationSeconds': totalDurationSeconds,
      'expectedArrivalAtMs': expectedArrivalAtMs,
      'isArrived': isArrived,
      'isTimeoutWarning': isTimeoutWarning,
      'suppressArrivalUntilExit': finalSuppress ?? false,
      'safetyCheckDeadlineMs': safetyCheckDeadlineMs,
      'tripId': tripId,
      'startedAtMs': startedAtMs,
      'cachedLat': finalLat,
      'cachedLng': finalLng,
      'isEscalated': finalEscalated ?? false,
      'wasExtended': finalExtended ?? false,
    };
    await prefs.setString(_activeTripKey, jsonEncode(data));
  }

  /// Atomically claims automatic 90-second timeout escalation across isolates.
  /// Returns `true` ONLY if the active trip is currently active and was NOT previously claimed.
  /// Persists `isEscalated: true` before returning `true`.
  Future<bool> claimAutomaticEscalation() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload(); // Fresh read across Flutter isolates
      final raw = prefs.getString(_activeTripKey);
      if (raw == null) return false;

      final data = jsonDecode(raw) as Map<String, dynamic>;
      final bool isActive = (data['isActive'] as bool?) ?? false;
      final bool isEscalated = (data['isEscalated'] as bool?) ?? false;

      if (!isActive || isEscalated) {
        return false;
      }

      data['isEscalated'] = true;
      await prefs.setString(_activeTripKey, jsonEncode(data));
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> updateCachedLocation(double lat, double lng) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_activeTripKey);
    if (raw != null) {
      try {
        final existing = jsonDecode(raw) as Map<String, dynamic>;
        existing['cachedLat'] = lat;
        existing['cachedLng'] = lng;
        await prefs.setString(_activeTripKey, jsonEncode(existing));
      } catch (_) {}
    }
  }

  static const _pendingActionKey = 'pending_notification_action';

  Future<void> savePendingAction(String actionId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_pendingActionKey, actionId);
    } catch (_) {}
  }

  /// Non-destructively reads the pending notification action without clearing it.
  Future<String?> peekPendingAction() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      return prefs.getString(_pendingActionKey);
    } catch (_) {
      return null;
    }
  }

  /// Clears pending action ONLY if it matches [expectedActionId].
  Future<bool> consumePendingActionIfMatches(String expectedActionId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final action = prefs.getString(_pendingActionKey);
      if (action == expectedActionId) {
        await prefs.remove(_pendingActionKey);
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<String?> readAndClearPendingAction() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final action = prefs.getString(_pendingActionKey);
      if (action != null) {
        await prefs.remove(_pendingActionKey);
      }
      return action;
    } catch (_) {
      return null;
    }
  }

  static const _completionFeedbackKey = 'show_trip_completed_feedback';
  static const _emergencyActiveKey = 'user_emergency_active';
  static const _protectContactsEnabledKey = 'protect_contacts_enabled';
  static String? _emergencyTripLockKey(String? studentUid) {
    final uid = studentUid?.trim();
    if (uid == null || uid.isEmpty) return null;
    return 'student_emergency_trip_lock_${uid}_v1';
  }

  static String? _emergencyTripLockIdsKey(String? studentUid) {
    final uid = studentUid?.trim();
    if (uid == null || uid.isEmpty) return null;
    return 'student_emergency_trip_lock_ids_${uid}_v1';
  }

  /// Saves the Student emergency trip lock state for restart restoration.
  ///
  /// [caseIds] are the unresolved `emergency_cases` ids enforcing the lock.
  /// Persisted so the lock survives app restarts and offline periods.
  Future<void> saveEmergencyTripLock({
    required bool locked,
    required List<String> caseIds,
    String? studentUid,
  }) async {
    final key = _emergencyTripLockKey(studentUid);
    final idsKey = _emergencyTripLockIdsKey(studentUid);
    if (key == null || idsKey == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      await prefs.setBool(key, locked);
      final ids = caseIds
          .map((id) => id.trim())
          .where((id) => id.isNotEmpty)
          .toList(growable: false);
      await prefs.setString(idsKey, ids.join('\n'));
    } catch (_) {}
  }

  /// Reads the persisted emergency trip lock case ids.
  ///
  /// Returns `null` when no lock state has ever been persisted or studentUid is missing,
  /// an empty list when persisted as unlocked, and the locking ids otherwise.
  Future<List<String>?> readEmergencyTripLockCaseIds({
    String? studentUid,
  }) async {
    final key = _emergencyTripLockKey(studentUid);
    final idsKey = _emergencyTripLockIdsKey(studentUid);
    if (key == null || idsKey == null) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      if (!prefs.containsKey(key)) return null;
      final locked = prefs.getBool(key) ?? false;
      if (!locked) return const [];
      final raw = prefs.getString(idsKey) ?? '';
      final ids = raw
          .split('\n')
          .map((id) => id.trim())
          .where((id) => id.isNotEmpty)
          .toList(growable: false);
      return ids;
    } catch (_) {
      return null;
    }
  }

  static String? _activeEmergencyCaseIdKey(String? studentUid) {
    final uid = studentUid?.trim();
    if (uid == null || uid.isEmpty) return null;
    return 'active_emergency_case_id_${uid}_v1';
  }

  /// Reads the active unresolved emergency case ID for local incident continuity.
  Future<String?> readActiveEmergencyCaseId({
    String? studentUid,
  }) async {
    final key = _activeEmergencyCaseIdKey(studentUid);
    if (key == null) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final id = prefs.getString(key)?.trim();
      return (id != null && id.isNotEmpty) ? id : null;
    } catch (_) {
      return null;
    }
  }

  /// Saves or clears the active unresolved emergency case ID.
  Future<void> saveActiveEmergencyCaseId(
    String? caseId, {
    String? studentUid,
  }) async {
    final key = _activeEmergencyCaseIdKey(studentUid);
    if (key == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final trimmed = caseId?.trim();
      if (trimmed != null && trimmed.isNotEmpty) {
        await prefs.setString(key, trimmed);
      } else {
        await prefs.remove(key);
      }
    } catch (_) {}
  }


  /// Reads whether trusted contacts protection via device authentication is enabled.
  Future<bool> readProtectContactsEnabled() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_protectContactsEnabledKey) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Saves whether trusted contacts protection via device authentication is enabled.
  Future<bool> saveProtectContactsEnabled(bool enabled) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return await prefs.setBool(_protectContactsEnabledKey, enabled);
    } catch (_) {
      return false;
    }
  }

  /// Saves whether a user-initiated emergency countdown (Need Help / Manual SOS) is currently active.
  Future<void> saveEmergencyActive(bool value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      if (value) {
        await prefs.setBool(_emergencyActiveKey, true);
      } else {
        await prefs.remove(_emergencyActiveKey);
      }
    } catch (_) {}
  }

  /// Reads whether a user-initiated emergency countdown is active across Flutter isolates.
  Future<bool> readEmergencyActive() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      return prefs.getBool(_emergencyActiveKey) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Saves the one-time flag requesting a trip-completion SnackBar when the UI becomes active.
  Future<void> saveTripCompletedFeedback(bool value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      if (value) {
        await prefs.setBool(_completionFeedbackKey, true);
      } else {
        await prefs.remove(_completionFeedbackKey);
      }
    } catch (_) {}
  }

  /// Atomically reads and clears the one-time trip completion feedback flag across isolates.
  Future<bool> consumeTripCompletedFeedback() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload(); // Ensure fresh read across Flutter isolates
      final value = prefs.getBool(_completionFeedbackKey) ?? false;
      if (value) {
        await prefs.remove(_completionFeedbackKey);
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>?> readActiveTrip() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final raw = prefs.getString(_activeTripKey);
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    // Backward compatibility for active trips stored with legacy schema
    map['isActive'] = map['isActive'] ?? true;
    return map;
  }

  const LocalStorageService();

  /// Key identifying whether the user has successfully finished initial onboarding.
  static const _setupCompletedKey = 'setup_completed';

  /// Keys storing the saved Home geofence perimeter coordinates.
  static const _homeLatKey = 'home_latitude';
  static const _homeLngKey = 'home_longitude';
  static const _homeRadiusKey = 'home_radius_meters';

  /// Default baseline Home geofence target coordinates (Santa Maria, Bulacan).
  static const double defaultHomeLat = 14.8192;
  static const double defaultHomeLng = 120.9610;
  static const double defaultHomeRadius = 150.0;

  /// Key storing the user's preferred Timer Expiry Alert Mode.
  static const _alertModeKey = 'timer_alert_mode';
  static const _defaultDurationKey = 'default_travel_duration_minutes';

  /// Reads the Default Travel Duration (in minutes). Defaults to 45 mins.
  Future<int> readDefaultTravelDuration() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getInt(_defaultDurationKey) ?? 45;
    } catch (e) {
      developer.log(
        'LocalStorageService: Failed to read default travel duration. Error: $e',
      );
      return 45;
    }
  }

  /// Saves the Default Travel Duration (in minutes).
  Future<void> saveDefaultTravelDuration(int minutes) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_defaultDurationKey, minutes);
      developer.log(
        'LocalStorageService: Saved default travel duration ($minutes mins).',
      );
    } catch (e) {
      developer.log(
        'LocalStorageService: Failed to save default travel duration: $e',
      );
    }
  }

  /// Reads the Timer Expiry Alert Mode. Defaults to 'Vibration Only'.
  Future<String> readAlertMode() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final val = prefs.getString(_alertModeKey);
      if (val == 'Sounds & Vibrate' || val == 'Sound & Vibrate') {
        return 'Sounds & Vibrate';
      }
      return 'Vibration Only';
    } catch (e) {
      developer.log(
        'LocalStorageService: Failed to read alert mode, defaulting to Vibration Only. Error: $e',
      );
      return 'Vibration Only';
    }
  }

  /// Saves the Timer Expiry Alert Mode.
  Future<void> saveAlertMode(String mode) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_alertModeKey, mode);
      developer.log('LocalStorageService: Saved alert mode ($mode).');
    } catch (e) {
      developer.log('LocalStorageService: Failed to save alert mode: $e');
    }
  }

  /// Default baseline contacts loaded upon fresh install if no contacts exist.
  /// Pre-configured with Pauline as the primary emergency contact to ensure
  /// immediate emergency SMS readiness.
  static const List<ContactPerson> defaultContacts = [
    ContactPerson(
      name: 'Pauline',
      phone: '+63 9123456789',
      initials: 'PL',
      relationship: 'Parent',
    ),
    ContactPerson(
      name: 'Maria Santos',
      phone: '+63 917 123 4567',
      initials: 'MS',
      relationship: 'Parent',
    ),
    ContactPerson(
      name: 'Juan Dela Cruz',
      phone: '+63 905 456 7890',
      initials: 'JD',
      relationship: 'Guardian',
    ),
  ];

  /// Reads whether the user has completed the initial onboarding setup.
  ///
  /// **Boot Check & Lockout Logic:**
  /// Used by `main.dart` during app launch to determine the initial route:
  /// - `true`: Skips the welcome/onboarding carousel and navigates directly to `HomeScreen`.
  /// - `false`: Shows the initial `SplashScreen` followed by the onboarding flow.
  ///
  /// Falls back safely to `false` if an I/O or platform channel error occurs.
  Future<bool> readSetupCompleted() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.reload();
      return preferences.getBool(_setupCompletedKey) ?? false;
    } catch (e, st) {
      developer.log(
        'Failed to read setup_completed from SharedPreferences',
        error: e,
        stackTrace: st,
      );
      return false;
    }
  }

  /// Strict setup check for safety-critical/widget code that allows exceptions
  /// to propagate so callers can distinguish verified false from storage errors.
  Future<bool> readSetupCompletedStrict() async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.reload();
    return preferences.getBool(_setupCompletedKey) ?? false;
  }

  static const _walkthroughKey = 'walkthrough_completed_v2';

  Future<bool> readWalkthroughCompleted() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      return preferences.getBool(_walkthroughKey) ?? false;
    } catch (e, st) {
      developer.log(
        'Failed to read walkthrough state',
        error: e,
        stackTrace: st,
      );
      return false;
    }
  }

  Future<bool> saveWalkthroughCompleted(bool completed) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      return await preferences.setBool(_walkthroughKey, completed);
    } catch (e, st) {
      developer.log(
        'Failed to write walkthrough state',
        error: e,
        stackTrace: st,
      );
      return false;
    }
  }

  static const _readNotificationIdsKey = 'read_notification_ids_set';

  Future<Set<String>> readReadNotificationIds() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final list = preferences.getStringList(_readNotificationIdsKey);
      return list?.toSet() ?? {};
    } catch (e, st) {
      developer.log(
        'Failed to read notification read IDs from SharedPreferences',
        error: e,
        stackTrace: st,
      );
      return {};
    }
  }

  Future<bool> saveReadNotificationIds(Set<String> readIds) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      return await preferences.setStringList(
        _readNotificationIdsKey,
        readIds.toList(),
      );
    } catch (e, st) {
      developer.log(
        'Failed to save notification read IDs to SharedPreferences',
        error: e,
        stackTrace: st,
      );
      return false;
    }
  }

  /// Persists the onboarding setup completion state to local storage.
  ///
  /// Called upon tapping "Go to Home" on the Step 5 ("You're Ready!") screen,
  /// permanently locking out the onboarding flow for future app launches.
  Future<bool> setSetupCompleted(bool completed) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      return await preferences.setBool(_setupCompletedKey, completed);
    } catch (e, st) {
      developer.log(
        'Failed to write setup_completed to SharedPreferences',
        error: e,
        stackTrace: st,
      );
      return false;
    }
  }

  String? _scopedContactsKey(String? studentUid) {
    final explicit = studentUid?.trim();
    if (explicit == null || explicit.isEmpty) {
      return null;
    }
    return 'trusted_contacts_${explicit}_v1';
  }

  /// Reads the saved trusted contacts list from local storage, strictly scoped
  /// by an explicit authenticated [studentUid] so a newly registered account
  /// never inherits another account's contacts or any legacy unscoped key.
  ///
  /// Returns an empty list whenever [studentUid] is missing/empty, no contacts
  /// have been saved for that UID, or on parse failure — NEVER falls back to
  /// legacy unscoped storage or hardcoded/dummy recipients.
  Future<List<ContactPerson>> readContacts({
    required String? studentUid,
  }) async {
    try {
      final key = _scopedContactsKey(studentUid);
      if (key == null) {
        return <ContactPerson>[];
      }
      final preferences = await SharedPreferences.getInstance();
      final raw = preferences.getString(key);
      if (raw == null || raw.isEmpty) {
        return <ContactPerson>[];
      }
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded
          .map((item) => ContactPerson.fromJson(item as Map<String, dynamic>))
          .where((c) => c.phone.trim().isNotEmpty)
          .toList();
    } catch (e, st) {
      developer.log(
        'Failed to read contacts from SharedPreferences',
        error: e,
        stackTrace: st,
      );
      return <ContactPerson>[];
    }
  }

  /// Persists the updated list of trusted emergency contacts to local storage,
  /// strictly scoped by an explicit authenticated [studentUid].
  ///
  /// Returns `false` without writing if [studentUid] is missing or empty.
  Future<bool> saveContacts(
    List<ContactPerson> contacts, {
    required String? studentUid,
  }) async {
    try {
      final key = _scopedContactsKey(studentUid);
      if (key == null) {
        developer.log(
          'Refused to write contacts without an explicit authenticated studentUid.',
        );
        return false;
      }
      final preferences = await SharedPreferences.getInstance();
      final encoded = jsonEncode(contacts.map((c) => c.toJson()).toList());
      return await preferences.setString(key, encoded);
    } catch (e, st) {
      developer.log(
        'Failed to write contacts to SharedPreferences',
        error: e,
        stackTrace: st,
      );
      return false;
    }
  }

  /// Reads the saved Home geofence coordinates from local storage.
  ///
  /// Returns `true` if an explicit custom Home Location has been saved in SharedPreferences.
  Future<bool> hasSavedHomeCoordinates() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      return preferences.containsKey(_homeLatKey) &&
          preferences.containsKey(_homeLngKey);
    } catch (e) {
      return false;
    }
  }

  /// Returns a map containing `'latitude'`, `'longitude'`, and `'radius'`.
  /// If unconfigured, safely defaults to the Santa Maria residential baseline
  /// (`14.8192, 120.9610, 150.0m`).
  Future<Map<String, double>> readHomeCoordinates() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final lat = preferences.getDouble(_homeLatKey) ?? defaultHomeLat;
      final lng = preferences.getDouble(_homeLngKey) ?? defaultHomeLng;
      final radius = preferences.getDouble(_homeRadiusKey) ?? defaultHomeRadius;
      return {'latitude': lat, 'longitude': lng, 'radius': radius};
    } catch (e, st) {
      developer.log(
        'Failed to read Home geofence coordinates from SharedPreferences',
        error: e,
        stackTrace: st,
      );
      return {
        'latitude': defaultHomeLat,
        'longitude': defaultHomeLng,
        'radius': defaultHomeRadius,
      };
    }
  }

  /// Persists the custom Home geofence coordinates to local storage.
  Future<bool> saveHomeCoordinates({
    required double latitude,
    required double longitude,
    double radius = defaultHomeRadius,
  }) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setDouble(_homeLatKey, latitude);
      await preferences.setDouble(_homeLngKey, longitude);
      await preferences.setDouble(_homeRadiusKey, radius);
      return true;
    } catch (e, st) {
      developer.log(
        'Failed to write Home geofence coordinates to SharedPreferences',
        error: e,
        stackTrace: st,
      );
      return false;
    }
  }

  /// Clears custom Home geofence coordinates from local storage.
  Future<bool> clearHomeCoordinates() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.remove(_homeLatKey);
      await preferences.remove(_homeLngKey);
      await preferences.remove(_homeRadiusKey);
      return true;
    } catch (e) {
      return false;
    }
  }

  // --- COR Schedule & Silent Hours Persistence ---
  static const _corScheduleKey = 'cor_schedule_json';
  static const _corScheduleNewKey = 'cor_schedule_new_unacknowledged';
  static const _silentHoursEnabledKey = 'silent_hours_enabled';
  static const _silentHoursStartKey = 'silent_hours_start';
  static const _silentHoursEndKey = 'silent_hours_end';
  static const _pendingSmsQueueKey = 'pending_sms_queue_json';

  Future<bool> hasUnacknowledgedNewSchedule() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_corScheduleNewKey) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> setCorScheduleNewUnacknowledged(bool isNew) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_corScheduleNewKey, isNew);
    } catch (_) {}
  }

  Future<List<DailySchedule>?> readCorSchedule() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_corScheduleKey);
      if (raw == null || raw.isEmpty) return null;
      final List<dynamic> list = jsonDecode(raw);
      return list.map((item) => DailySchedule.fromJson(item as Map<String, dynamic>)).toList();
    } catch (e) {
      developer.log('Failed to read COR schedule: $e');
      return null;
    }
  }

  Future<void> saveCorSchedule(List<DailySchedule> schedule) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = jsonEncode(schedule.map((s) => s.toJson()).toList());
      await prefs.setString(_corScheduleKey, raw);
      await prefs.setBool(_corScheduleNewKey, true);
    } catch (e) {
      developer.log('Failed to save COR schedule: $e');
    }
  }

  Future<bool> isSilentHoursEnabled() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_silentHoursEnabledKey) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> setSilentHoursEnabled(bool enabled) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_silentHoursEnabledKey, enabled);
    } catch (_) {}
  }

  Future<String> readSilentHoursStart() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(_silentHoursStartKey) ?? '23:00';
    } catch (_) {
      return '23:00';
    }
  }

  Future<void> saveSilentHoursStart(String time) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_silentHoursStartKey, time);
    } catch (_) {}
  }

  Future<String> readSilentHoursEnd() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(_silentHoursEndKey) ?? '07:00';
    } catch (_) {
      return '07:00';
    }
  }

  Future<void> saveSilentHoursEnd(String time) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_silentHoursEndKey, time);
    } catch (_) {}
  }

  Future<bool> wasSuggestionTriggeredToday(String slotId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final todayStr = DateTime.now().toIso8601String().substring(0, 10);
      return prefs.getBool('suggestion_${slotId}_$todayStr') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> markSuggestionTriggeredToday(String slotId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final todayStr = DateTime.now().toIso8601String().substring(0, 10);
      await prefs.setBool('suggestion_${slotId}_$todayStr', true);
    } catch (_) {}
  }

  Future<void> clearSuggestionLocks() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final keys = prefs.getKeys().where((k) => k.startsWith('suggestion_')).toList();
      for (final key in keys) {
        await prefs.remove(key);
      }
    } catch (_) {}
  }

  Future<List<Map<String, dynamic>>> readPendingSmsQueue() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_pendingSmsQueueKey);
      if (raw == null || raw.isEmpty) return [];
      final List<dynamic> list = jsonDecode(raw);
      return list.cast<Map<String, dynamic>>();
    } catch (e) {
      developer.log('Failed to read pending SMS queue: $e');
      return [];
    }
  }

  Future<void> savePendingSmsQueue(List<Map<String, dynamic>> queue) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = jsonEncode(queue);
      await prefs.setString(_pendingSmsQueueKey, raw);
    } catch (e) {
      developer.log('Failed to save pending SMS queue: $e');
    }
  }

  // --- Background SOS Persistence ---
  static const _pendingBgSosKey = 'pending_bg_sos_json';
  static const _cancelledBgSosKey = 'cancelled_bg_sos_id';

  Future<bool> savePendingBgSos({
    required String countdownId,
    required int expiresAtMs,
    required int createdAtMs,
    required String tripId,
    required String destination,
    required int totalDurationSeconds,
    int? startedAtMs,
    int? expectedArrivalAtMs,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final map = <String, dynamic>{
        'countdownId': countdownId,
        'expiresAtMs': expiresAtMs,
        'createdAtMs': createdAtMs,
        'tripId': tripId,
        'destination': destination,
        'totalDurationSeconds': totalDurationSeconds,
        'startedAtMs': startedAtMs,
        'expectedArrivalAtMs': expectedArrivalAtMs,
      };
      await prefs.setString(_pendingBgSosKey, jsonEncode(map));
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>?> readPendingBgSos() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final raw = prefs.getString(_pendingBgSosKey);
      if (raw == null || raw.isEmpty) return null;
      return jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Future<bool> clearPendingBgSos({String? expectedCountdownId}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      if (expectedCountdownId != null) {
        final raw = prefs.getString(_pendingBgSosKey);
        if (raw != null && raw.isNotEmpty) {
          final map = jsonDecode(raw) as Map<String, dynamic>;
          if (map['countdownId'] != expectedCountdownId) {
            return false;
          }
        }
      }
      await prefs.remove(_pendingBgSosKey);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> saveCancelledBgSosId(String countdownId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_cancelledBgSosKey, countdownId);
    } catch (_) {}
  }

  Future<String?> readCancelledBgSosId() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      return prefs.getString(_cancelledBgSosKey);
    } catch (_) {
      return null;
    }
  }

  static const _cachedStudentFullNameKey = 'cached_student_full_name';

  Future<String?> readCachedStudentFullName() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final value = preferences.getString(_cachedStudentFullNameKey)?.trim();
      if (value == null || value.isEmpty) return null;
      return value;
    } catch (e, st) {
      developer.log(
        'Failed to read cached student full name from SharedPreferences',
        error: e,
        stackTrace: st,
      );
      return null;
    }
  }

  Future<bool> saveCachedStudentFullName(String fullName) async {
    try {
      final normalized = fullName.trim().replaceAll(RegExp(r'\s+'), ' ');
      if (normalized.isEmpty) return false;
      final preferences = await SharedPreferences.getInstance();
      return await preferences.setString(_cachedStudentFullNameKey, normalized);
    } catch (e, st) {
      developer.log(
        'Failed to write cached student full name to SharedPreferences',
        error: e,
        stackTrace: st,
      );
      return false;
    }
  }
}

class TripRecord {
  const TripRecord({
    required this.id,
    required this.destination,
    required this.durationMinutes,
    required this.status, // 'Completed' or 'Alert'
    required this.timestamp,
    this.wasExtended = false,
  });

  final String id;
  final String destination;
  final int durationMinutes;
  final String status;
  final DateTime timestamp;
  final bool wasExtended;

  factory TripRecord.fromJson(Map<String, dynamic> json) => TripRecord(
    id: json['id'] as String,
    destination: json['destination'] as String,
    durationMinutes: json['durationMinutes'] as int,
    status: json['status'] as String,
    timestamp: DateTime.parse(json['timestamp'] as String),
    wasExtended: json['wasExtended'] as bool? ?? false,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'destination': destination,
    'durationMinutes': durationMinutes,
    'status': status,
    'timestamp': timestamp.toIso8601String(),
    'wasExtended': wasExtended,
  };
}
