import 'dart:async';

import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parent_app/services/firebase_app_check_config.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FirebaseAppCheckConfig.resetForTesting();
  });

  tearDown(() {
    FirebaseAppCheckConfig.resetForTesting();
  });

  group('FirebaseAppCheckConfig', () {
    test('1. selects AndroidDebugProvider on Android in debug mode', () async {
      AndroidAppCheckProvider? capturedAndroid;
      AppleAppCheckProvider? capturedApple;

      await FirebaseAppCheckConfig.activateIfSupportedForTesting(
        platformOverride: TargetPlatform.android,
        isDebugModeOverride: true,
        isEmulatorActiveOverride: false,
        isTestEnvironmentOverride: false,
        activateOverride: ({providerAndroid, providerApple}) async {
          capturedAndroid = providerAndroid;
          capturedApple = providerApple;
        },
      );

      expect(capturedAndroid, isA<AndroidDebugProvider>());
      expect(capturedApple, isNull);
      expect(FirebaseAppCheckConfig.isActivated, isTrue);
    });

    test(
      '2. selects AndroidPlayIntegrityProvider on Android in profile/release mode',
      () async {
        AndroidAppCheckProvider? capturedAndroid;
        AppleAppCheckProvider? capturedApple;

        await FirebaseAppCheckConfig.activateIfSupportedForTesting(
          platformOverride: TargetPlatform.android,
          isDebugModeOverride: false,
          isEmulatorActiveOverride: false,
          isTestEnvironmentOverride: false,
          activateOverride: ({providerAndroid, providerApple}) async {
            capturedAndroid = providerAndroid;
            capturedApple = providerApple;
          },
        );

        expect(capturedAndroid, isA<AndroidPlayIntegrityProvider>());
        expect(capturedApple, isNull);
        expect(FirebaseAppCheckConfig.isActivated, isTrue);
      },
    );

    test(
      '3. selects AppleDebugProvider in debug and AppleDeviceCheckProvider in release on iOS',
      () async {
        AppleAppCheckProvider? debugApple;
        await FirebaseAppCheckConfig.activateIfSupportedForTesting(
          platformOverride: TargetPlatform.iOS,
          isDebugModeOverride: true,
          isEmulatorActiveOverride: false,
          isTestEnvironmentOverride: false,
          activateOverride: ({providerAndroid, providerApple}) async {
            debugApple = providerApple;
          },
        );
        expect(debugApple, isA<AppleDebugProvider>());

        FirebaseAppCheckConfig.resetForTesting();

        AppleAppCheckProvider? releaseApple;
        await FirebaseAppCheckConfig.activateIfSupportedForTesting(
          platformOverride: TargetPlatform.iOS,
          isDebugModeOverride: false,
          isEmulatorActiveOverride: false,
          isTestEnvironmentOverride: false,
          activateOverride: ({providerAndroid, providerApple}) async {
            releaseApple = providerApple;
          },
        );
        expect(releaseApple, isA<AppleDeviceCheckProvider>());
      },
    );

    test('4. skips activation when Firebase Emulator mode is active', () async {
      var callCount = 0;

      await FirebaseAppCheckConfig.activateIfSupportedForTesting(
        platformOverride: TargetPlatform.android,
        isDebugModeOverride: true,
        isEmulatorActiveOverride: true,
        isTestEnvironmentOverride: false,
        activateOverride: ({providerAndroid, providerApple}) async {
          callCount++;
        },
      );

      expect(callCount, 0);
      expect(FirebaseAppCheckConfig.isActivated, isFalse);
    });

    test('5. skips activation automatically in Flutter test bindings', () async {
      var callCount = 0;

      // Do not pass isTestEnvironmentOverride -> uses real TestWidgetsFlutterBinding detection.
      await FirebaseAppCheckConfig.activateIfSupportedForTesting(
        platformOverride: TargetPlatform.android,
        isDebugModeOverride: true,
        isEmulatorActiveOverride: false,
        activateOverride: ({providerAndroid, providerApple}) async {
          callCount++;
        },
      );

      // Production zero-arg methods also skip safely in test bindings.
      await FirebaseAppCheckConfig.activateIfSupported();
      await FirebaseAppCheckConfig.activateForStartupSafely();

      expect(callCount, 0);
      expect(FirebaseAppCheckConfig.isActivated, isFalse);
    });

    test('6. repeated activation calls invoke the callback only once', () async {
      var callCount = 0;

      await FirebaseAppCheckConfig.activateIfSupportedForTesting(
        platformOverride: TargetPlatform.android,
        isDebugModeOverride: false,
        isEmulatorActiveOverride: false,
        isTestEnvironmentOverride: false,
        activateOverride: ({providerAndroid, providerApple}) async {
          callCount++;
        },
      );
      await FirebaseAppCheckConfig.activateIfSupportedForTesting(
        platformOverride: TargetPlatform.android,
        isDebugModeOverride: false,
        isEmulatorActiveOverride: false,
        isTestEnvironmentOverride: false,
        activateOverride: ({providerAndroid, providerApple}) async {
          callCount++;
        },
      );

      expect(callCount, 1);
      expect(FirebaseAppCheckConfig.isActivated, isTrue);
    });

    test(
      '7. concurrent activation calls coalesce and invoke the callback only once',
      () async {
        var callCount = 0;
        final completer = Completer<void>();

        final first = FirebaseAppCheckConfig.activateIfSupportedForTesting(
          platformOverride: TargetPlatform.android,
          isDebugModeOverride: true,
          isEmulatorActiveOverride: false,
          isTestEnvironmentOverride: false,
          activateOverride: ({providerAndroid, providerApple}) {
            callCount++;
            return completer.future;
          },
        );
        final second = FirebaseAppCheckConfig.activateIfSupportedForTesting(
          platformOverride: TargetPlatform.android,
          isDebugModeOverride: true,
          isEmulatorActiveOverride: false,
          isTestEnvironmentOverride: false,
          activateOverride: ({providerAndroid, providerApple}) {
            callCount++;
            return completer.future;
          },
        );

        expect(callCount, 1);
        completer.complete();
        await Future.wait([first, second]);

        expect(callCount, 1);
        expect(FirebaseAppCheckConfig.isActivated, isTrue);
      },
    );

    test(
      '8. failed activation resets in-flight state and allows retry',
      () async {
        var callCount = 0;

        await expectLater(
          FirebaseAppCheckConfig.activateIfSupportedForTesting(
            platformOverride: TargetPlatform.android,
            isDebugModeOverride: false,
            isEmulatorActiveOverride: false,
            isTestEnvironmentOverride: false,
            activateOverride: ({providerAndroid, providerApple}) async {
              callCount++;
              throw StateError('Transient App Check failure');
            },
          ),
          throwsA(isA<StateError>()),
        );

        expect(callCount, 1);
        expect(FirebaseAppCheckConfig.isActivated, isFalse);

        // Retry succeeds.
        await FirebaseAppCheckConfig.activateIfSupportedForTesting(
          platformOverride: TargetPlatform.android,
          isDebugModeOverride: false,
          isEmulatorActiveOverride: false,
          isTestEnvironmentOverride: false,
          activateOverride: ({providerAndroid, providerApple}) async {
            callCount++;
          },
        );

        expect(callCount, 2);
        expect(FirebaseAppCheckConfig.isActivated, isTrue);
      },
    );

    test(
      '9. startup activation exception is non-fatal and leaves isActivated false',
      () async {
        await FirebaseAppCheckConfig.activateForStartupSafelyForTesting(
          platformOverride: TargetPlatform.android,
          isDebugModeOverride: true,
          isEmulatorActiveOverride: false,
          isTestEnvironmentOverride: false,
          activateOverride: ({providerAndroid, providerApple}) async {
            throw Exception('Play Integrity unavailable');
          },
        );
        expect(FirebaseAppCheckConfig.isActivated, isFalse);
      },
    );

    test(
      '10. timeout releases in-flight guard so a second attempt starts fresh and succeeds',
      () async {
        var callCount = 0;
        final firstCompleter = Completer<void>();

        await FirebaseAppCheckConfig.activateForStartupSafelyForTesting(
          timeout: const Duration(milliseconds: 20),
          platformOverride: TargetPlatform.android,
          isDebugModeOverride: false,
          isEmulatorActiveOverride: false,
          isTestEnvironmentOverride: false,
          activateOverride: ({providerAndroid, providerApple}) {
            callCount++;
            return firstCompleter.future;
          },
        );

        expect(callCount, 1);
        expect(FirebaseAppCheckConfig.isActivated, isFalse);

        // Second call must start a fresh attempt (not reuse timed-out future).
        await FirebaseAppCheckConfig.activateIfSupportedForTesting(
          platformOverride: TargetPlatform.android,
          isDebugModeOverride: false,
          isEmulatorActiveOverride: false,
          isTestEnvironmentOverride: false,
          activateOverride: ({providerAndroid, providerApple}) async {
            callCount++;
          },
        );

        expect(callCount, 2);
        expect(FirebaseAppCheckConfig.isActivated, isTrue);
      },
    );

    test(
      '11. late completion of timed-out old attempt does not clear or overwrite newer in-flight attempt',
      () async {
        var callCount = 0;
        final firstCompleter = Completer<void>();
        final secondCompleter = Completer<void>();

        // Attempt 1 times out.
        await FirebaseAppCheckConfig.activateForStartupSafelyForTesting(
          timeout: const Duration(milliseconds: 20),
          platformOverride: TargetPlatform.android,
          isDebugModeOverride: false,
          isEmulatorActiveOverride: false,
          isTestEnvironmentOverride: false,
          activateOverride: ({providerAndroid, providerApple}) {
            callCount++;
            return firstCompleter.future;
          },
        );
        expect(callCount, 1);
        expect(FirebaseAppCheckConfig.isActivated, isFalse);

        // Attempt 2 starts and remains in flight.
        final secondAttempt =
            FirebaseAppCheckConfig.activateIfSupportedForTesting(
              platformOverride: TargetPlatform.android,
              isDebugModeOverride: false,
              isEmulatorActiveOverride: false,
              isTestEnvironmentOverride: false,
              activateOverride: ({providerAndroid, providerApple}) {
                callCount++;
                return secondCompleter.future;
              },
            );
        expect(callCount, 2);

        // Attempt 1 completes late -> must NOT mark activated prematurely or clear Attempt 2.
        firstCompleter.complete();
        await Future<void>.delayed(Duration.zero);
        expect(FirebaseAppCheckConfig.isActivated, isFalse);

        // A concurrent caller during Attempt 2 must still coalesce onto Attempt 2 (no 3rd call).
        final coalesced = FirebaseAppCheckConfig.activateIfSupportedForTesting(
          platformOverride: TargetPlatform.android,
          isDebugModeOverride: false,
          isEmulatorActiveOverride: false,
          isTestEnvironmentOverride: false,
          activateOverride: ({providerAndroid, providerApple}) async {
            callCount++;
          },
        );
        expect(callCount, 2);

        // Attempt 2 completes -> now activated.
        secondCompleter.complete();
        await Future.wait([secondAttempt, coalesced]);
        expect(callCount, 2);
        expect(FirebaseAppCheckConfig.isActivated, isTrue);
      },
    );

    test(
      '12. late failure of timed-out old attempt does not cause unhandled async error or disrupt retry',
      () async {
        final unhandledErrors = <Object>[];

        await runZonedGuarded(
          () async {
            final firstCompleter = Completer<void>();
            await FirebaseAppCheckConfig.activateForStartupSafelyForTesting(
              timeout: const Duration(milliseconds: 20),
              platformOverride: TargetPlatform.android,
              isDebugModeOverride: true,
              isEmulatorActiveOverride: false,
              isTestEnvironmentOverride: false,
              activateOverride: ({providerAndroid, providerApple}) =>
                  firstCompleter.future,
            );
            expect(FirebaseAppCheckConfig.isActivated, isFalse);

            // Second attempt succeeds.
            await FirebaseAppCheckConfig.activateIfSupportedForTesting(
              platformOverride: TargetPlatform.android,
              isDebugModeOverride: true,
              isEmulatorActiveOverride: false,
              isTestEnvironmentOverride: false,
              activateOverride: ({providerAndroid, providerApple}) async {},
            );
            expect(FirebaseAppCheckConfig.isActivated, isTrue);

            // Old timed-out attempt fails late.
            firstCompleter.completeError(
              StateError('Late failure from abandoned attempt'),
            );
            await Future<void>.delayed(const Duration(milliseconds: 20));
          },
          (error, _) {
            unhandledErrors.add(error);
          },
        );

        expect(unhandledErrors, isEmpty);
        expect(FirebaseAppCheckConfig.isActivated, isTrue);
      },
    );
  });
}
