import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

/// Centralized development-only Firebase Emulator Suite configuration.
///
/// Disabled by default (`USE_FIREBASE_EMULATORS=false`) and never active in
/// release builds. When enabled via `--dart-define=USE_FIREBASE_EMULATORS=true`,
/// routes Auth, Firestore, and Cloud Functions (`us-central1`) to the local
/// Firebase Emulator Suite once per isolate before any Firebase service is used.
class FirebaseEmulatorConfig {
  FirebaseEmulatorConfig._();

  static const bool useFirebaseEmulators = bool.fromEnvironment(
    'USE_FIREBASE_EMULATORS',
    defaultValue: false,
  );

  /// Emulator host address. Defaults to `10.0.2.2` (Android Emulator host loopback).
  /// For a physical Android device on the same LAN, pass
  /// `--dart-define=FIREBASE_EMULATOR_HOST=<YOUR_LAN_IP>` at build/run time.
  static const String emulatorHost = String.fromEnvironment(
    'FIREBASE_EMULATOR_HOST',
    defaultValue: '10.0.2.2',
  );

  static const String projectId = 'lisko-25162';
  static const String functionsRegion = 'us-central1';

  static const int authPort = 9099;
  static const int firestorePort = 8080;
  static const int functionsPort = 5001;

  static bool _configured = false;
  static Future<void>? _configureInFlight;

  /// Returns whether emulator configuration has been applied in this isolate.
  static bool get isConfigured => _configured;

  /// Returns whether this isolate is configured to run against emulators.
  static bool get isEnabled => useFirebaseEmulators && !kReleaseMode;

  /// Returns the Cloud Functions instance bound to [functionsRegion].
  static FirebaseFunctions get functions =>
      FirebaseFunctions.instanceFor(region: functionsRegion);

  /// Connects Auth, Firestore, and Cloud Functions to the local Firebase
  /// Emulator Suite when [useFirebaseEmulators] is `true` in non-release builds.
  ///
  /// Safe to call multiple times; guarantees each service is configured at most once.
  static Future<void> configureIfEnabled() {
    if (!useFirebaseEmulators || kReleaseMode || _configured) {
      return Future<void>.value();
    }
    return _configureInFlight ??= _configureOnce();
  }

  static Future<void> _configureOnce() async {
    try {
      await FirebaseAuth.instance.useAuthEmulator(
        emulatorHost,
        authPort,
        automaticHostMapping: false,
      );
      FirebaseFirestore.instance.useFirestoreEmulator(
        emulatorHost,
        firestorePort,
        automaticHostMapping: false,
      );
      functions.useFunctionsEmulator(
        emulatorHost,
        functionsPort,
        automaticHostMapping: false,
      );
      _configured = true;
      debugPrint(
        '[FirebaseEmulatorConfig] Connected ($projectId) to '
        'Auth=$emulatorHost:$authPort, '
        'Firestore=$emulatorHost:$firestorePort, '
        'Functions($functionsRegion)=$emulatorHost:$functionsPort',
      );
    } finally {
      _configureInFlight = null;
    }
  }
}
