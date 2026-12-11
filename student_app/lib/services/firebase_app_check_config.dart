import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

class FirebaseAppCheckConfig {
  FirebaseAppCheckConfig._();

  static Future<void>? _activation;
  static bool _activated = false;

  static Future<void> activateIfSupported() {
    if (_activated || _isTestEnvironment) return Future<void>.value();
    return _activation ??= _activate();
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

  static Future<void> _activate() async {
    try {
      if (defaultTargetPlatform == TargetPlatform.android) {
        await FirebaseAppCheck.instance.activate(
          providerAndroid: kDebugMode
              ? const AndroidDebugProvider()
              : const AndroidPlayIntegrityProvider(),
        );
      } else if (defaultTargetPlatform == TargetPlatform.iOS) {
        await FirebaseAppCheck.instance.activate(
          providerApple: kDebugMode
              ? const AppleDebugProvider()
              : const AppleDeviceCheckProvider(),
        );
      }
      _activated = true;
    } finally {
      _activation = null;
    }
  }
}
