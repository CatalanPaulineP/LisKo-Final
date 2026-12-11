import 'dart:async';

import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'firebase_emulator_config.dart';

typedef AppCheckActivateCallback =
    Future<void> Function({
      AndroidAppCheckProvider? providerAndroid,
      AppleAppCheckProvider? providerApple,
    });

/// Centralized Firebase App Check activation helper for the LisKo Parent App.
///
/// - Uses [AndroidDebugProvider] in debug builds and
///   [AndroidPlayIntegrityProvider] in profile/release builds on Android.
/// - Supports future iOS builds with [AppleDebugProvider] in debug and
///   [AppleDeviceCheckProvider] otherwise.
/// - Skips activation in Flutter test bindings and when Firebase Emulator mode
///   is active.
/// - Never hardcodes or exposes App Check debug tokens.
class FirebaseAppCheckConfig {
  FirebaseAppCheckConfig._();

  static const Duration defaultStartupTimeout = Duration(seconds: 2);

  static Future<void>? _activation;
  static int _attemptId = 0;
  static bool _activated = false;

  @visibleForTesting
  static bool get isActivated => _activated;

  @visibleForTesting
  static void resetForTesting() {
    _activated = false;
    _activation = null;
    _attemptId = 0;
  }

  static bool get _isTestEnvironment {
    try {
      final bindingType = WidgetsBinding.instance.runtimeType.toString();
      return bindingType.contains('TestWidgetsFlutterBinding') ||
          bindingType.contains('AutomatedTestWidgetsFlutterBinding');
    } catch (_) {
      return false;
    }
  }

  /// Activates Firebase App Check once per isolate when supported.
  ///
  /// Concurrent calls coalesce onto the same in-flight future. If activation
  /// fails, the in-flight state is cleared so a subsequent retry can succeed.
  static Future<void> activateIfSupported() {
    return _activateIfSupportedInternal();
  }

  /// Startup-safe wrapper that activates App Check with a bounded timeout and
  /// catches exceptions/timeouts so App Check issues never prevent app launch.
  ///
  /// Note: A Dart timeout does not cancel an already-started native App Check
  /// activation call, but it releases the in-flight guard so future retries
  /// are not permanently blocked.
  static Future<void> activateForStartupSafely({
    Duration timeout = defaultStartupTimeout,
  }) {
    return _activateForStartupSafelyInternal(timeout: timeout);
  }

  @visibleForTesting
  static Future<void> activateIfSupportedForTesting({
    TargetPlatform? platformOverride,
    bool? isDebugModeOverride,
    bool? isEmulatorActiveOverride,
    bool? isTestEnvironmentOverride,
    AppCheckActivateCallback? activateOverride,
  }) {
    return _activateIfSupportedInternal(
      platformOverride: platformOverride,
      isDebugModeOverride: isDebugModeOverride,
      isEmulatorActiveOverride: isEmulatorActiveOverride,
      isTestEnvironmentOverride: isTestEnvironmentOverride,
      activateOverride: activateOverride,
    );
  }

  @visibleForTesting
  static Future<void> activateForStartupSafelyForTesting({
    Duration timeout = defaultStartupTimeout,
    TargetPlatform? platformOverride,
    bool? isDebugModeOverride,
    bool? isEmulatorActiveOverride,
    bool? isTestEnvironmentOverride,
    AppCheckActivateCallback? activateOverride,
  }) {
    return _activateForStartupSafelyInternal(
      timeout: timeout,
      platformOverride: platformOverride,
      isDebugModeOverride: isDebugModeOverride,
      isEmulatorActiveOverride: isEmulatorActiveOverride,
      isTestEnvironmentOverride: isTestEnvironmentOverride,
      activateOverride: activateOverride,
    );
  }

  static Future<void> _activateIfSupportedInternal({
    TargetPlatform? platformOverride,
    bool? isDebugModeOverride,
    bool? isEmulatorActiveOverride,
    bool? isTestEnvironmentOverride,
    AppCheckActivateCallback? activateOverride,
  }) {
    final isTestEnv = isTestEnvironmentOverride ?? _isTestEnvironment;
    final isEmulatorActive =
        isEmulatorActiveOverride ?? FirebaseEmulatorConfig.isConfigured;

    if (_activated || isTestEnv || isEmulatorActive) {
      return Future<void>.value();
    }

    final existing = _activation;
    if (existing != null) {
      return existing;
    }

    final attemptId = ++_attemptId;
    final attemptFuture = _activate(
      attemptId: attemptId,
      platform: platformOverride ?? defaultTargetPlatform,
      isDebugMode: isDebugModeOverride ?? kDebugMode,
      activateOverride: activateOverride,
    );
    _activation = attemptFuture;
    return attemptFuture;
  }

  static Future<void> _activateForStartupSafelyInternal({
    required Duration timeout,
    TargetPlatform? platformOverride,
    bool? isDebugModeOverride,
    bool? isEmulatorActiveOverride,
    bool? isTestEnvironmentOverride,
    AppCheckActivateCallback? activateOverride,
  }) async {
    final attemptFuture = _activateIfSupportedInternal(
      platformOverride: platformOverride,
      isDebugModeOverride: isDebugModeOverride,
      isEmulatorActiveOverride: isEmulatorActiveOverride,
      isTestEnvironmentOverride: isTestEnvironmentOverride,
      activateOverride: activateOverride,
    );

    try {
      await attemptFuture.timeout(timeout);
    } on TimeoutException catch (error) {
      if (identical(_activation, attemptFuture)) {
        _activation = null;
      }
      // Prevent unhandled async errors if the abandoned native/callback
      // future rejects later after timeout.
      unawaited(attemptFuture.catchError((Object _, StackTrace _) {}));
      debugPrint('Firebase App Check initialization notice: $error');
    } catch (error) {
      debugPrint('Firebase App Check initialization notice: $error');
    }
  }

  static Future<void> _activate({
    required int attemptId,
    required TargetPlatform platform,
    required bool isDebugMode,
    AppCheckActivateCallback? activateOverride,
  }) async {
    try {
      if (platform == TargetPlatform.android) {
        final provider = isDebugMode
            ? const AndroidDebugProvider()
            : const AndroidPlayIntegrityProvider();
        if (activateOverride != null) {
          await activateOverride(providerAndroid: provider);
        } else {
          await FirebaseAppCheck.instance.activate(providerAndroid: provider);
        }
      } else if (platform == TargetPlatform.iOS) {
        final provider = isDebugMode
            ? const AppleDebugProvider()
            : const AppleDeviceCheckProvider();
        if (activateOverride != null) {
          await activateOverride(providerApple: provider);
        } else {
          await FirebaseAppCheck.instance.activate(providerApple: provider);
        }
      }
      if (_attemptId == attemptId) {
        _activated = true;
      }
    } finally {
      if (_attemptId == attemptId) {
        _activation = null;
      }
    }
  }
}
