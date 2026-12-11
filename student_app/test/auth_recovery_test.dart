import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_app/services/firebase_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Student App Firebase Auth Recovery Unit Tests', () {
    test(
      '1. Valid cached session: reuses existing UID without signing out or re-authenticating',
      () async {
        int signOutCount = 0;
        int signInCount = 0;
        int reloadCount = 0;
        String? currentUid = 'valid_cached_uid';

        final service = FirebaseService.forTesting(
          currentUidOverride: () => currentUid,
          reloadOverride: () async {
            reloadCount++;
          },
          signOutOverride: () async {
            signOutCount++;
            currentUid = null;
          },
          signInAnonymouslyOverride: () async {
            signInCount++;
            return 'new_anonymous_uid';
          },
        );
        service.configureAuthPolicy(allowSignIn: true);

        final uid = await service.ensureAnonymousAuth();

        expect(uid, 'valid_cached_uid');
        expect(reloadCount, 1);
        expect(signOutCount, 0);
        expect(signInCount, 0);
      },
    );

    test(
      '2. Invalid refresh token (INVALID_REFRESH_TOKEN): signs out stale session and performs exactly one anonymous sign-in',
      () async {
        int signOutCount = 0;
        int signInCount = 0;
        int reloadCount = 0;
        String? currentUid = 'stale_cached_uid';

        final service = FirebaseService.forTesting(
          currentUidOverride: () => currentUid,
          reloadOverride: () async {
            reloadCount++;
            throw FirebaseAuthException(
              code: 'invalid-refresh-token',
              message: 'The user token has been revoked.',
            );
          },
          signOutOverride: () async {
            signOutCount++;
            currentUid = null;
          },
          signInAnonymouslyOverride: () async {
            signInCount++;
            currentUid = 'fresh_anonymous_uid';
            return currentUid;
          },
        );
        service.configureAuthPolicy(allowSignIn: true);

        final uid = await service.ensureAnonymousAuth();

        expect(uid, 'fresh_anonymous_uid');
        expect(reloadCount, 1);
        expect(signOutCount, 1);
        expect(signInCount, 1);
      },
    );

    test(
      '3. Wrapped PlatformException containing INVALID_REFRESH_TOKEN: performs sign-out and fresh sign-in',
      () async {
        int signOutCount = 0;
        int signInCount = 0;
        int reloadCount = 0;
        String? currentUid = 'stale_platform_uid';

        final service = FirebaseService.forTesting(
          currentUidOverride: () => currentUid,
          reloadOverride: () async {
            reloadCount++;
            throw PlatformException(
              code: 'INVALID_REFRESH_TOKEN',
              message:
                  'An internal error has occurred [ INVALID_REFRESH_TOKEN ]',
            );
          },
          signOutOverride: () async {
            signOutCount++;
            currentUid = null;
          },
          signInAnonymouslyOverride: () async {
            signInCount++;
            currentUid = 'recovered_platform_uid';
            return currentUid;
          },
        );
        service.configureAuthPolicy(allowSignIn: true);

        final uid = await service.ensureAnonymousAuth();

        expect(uid, 'recovered_platform_uid');
        expect(reloadCount, 1);
        expect(signOutCount, 1);
        expect(signInCount, 1);
      },
    );

    test(
      '4. Transient network/timeout error: retains cached UID without signing out or re-authenticating',
      () async {
        int signOutCount = 0;
        int signInCount = 0;
        int reloadCount = 0;
        String? currentUid = 'cached_offline_uid';

        final service = FirebaseService.forTesting(
          currentUidOverride: () => currentUid,
          reloadOverride: () async {
            reloadCount++;
            throw FirebaseAuthException(
              code: 'network-request-failed',
              message: 'A network error has occurred.',
            );
          },
          signOutOverride: () async {
            signOutCount++;
            currentUid = null;
          },
          signInAnonymouslyOverride: () async {
            signInCount++;
            return 'unintended_new_uid';
          },
        );
        service.configureAuthPolicy(allowSignIn: true);

        final uid = await service.ensureAnonymousAuth();

        expect(uid, 'cached_offline_uid');
        expect(reloadCount, 1);
        expect(signOutCount, 0);
        expect(signInCount, 0);
      },
    );

    test(
      '5. Concurrent calls during recovery: exactly one sign-out and one anonymous sign-in executed',
      () async {
        int signOutCount = 0;
        int signInCount = 0;
        int reloadCount = 0;
        String? currentUid = 'stale_concurrent_uid';

        final service = FirebaseService.forTesting(
          currentUidOverride: () => currentUid,
          reloadOverride: () async {
            reloadCount++;
            await Future.delayed(const Duration(milliseconds: 50));
            throw FirebaseAuthException(
              code: 'invalid-refresh-token',
              message: 'Token revoked.',
            );
          },
          signOutOverride: () async {
            signOutCount++;
            currentUid = null;
          },
          signInAnonymouslyOverride: () async {
            signInCount++;
            await Future.delayed(const Duration(milliseconds: 50));
            currentUid = 'concurrent_recovered_uid';
            return currentUid;
          },
        );
        service.configureAuthPolicy(allowSignIn: true);

        final results = await Future.wait([
          service.ensureAnonymousAuth(),
          service.ensureAnonymousAuth(),
          service.ensureAnonymousAuth(),
        ]);

        expect(results[0], 'concurrent_recovered_uid');
        expect(results[1], 'concurrent_recovered_uid');
        expect(results[2], 'concurrent_recovered_uid');
        expect(reloadCount, 1);
        expect(signOutCount, 1);
        expect(signInCount, 1);
      },
    );

    test(
      '6. Android FirebaseAuthException code unknown with INVALID_REFRESH_TOKEN message: performs sign-out and fresh sign-in',
      () async {
        int signOutCount = 0;
        int signInCount = 0;
        int reloadCount = 0;
        String? currentUid = 'oppo_stale_uid';

        final service = FirebaseService.forTesting(
          currentUidOverride: () => currentUid,
          reloadOverride: () async {
            reloadCount++;
            throw FirebaseAuthException(
              code: 'unknown',
              message:
                  'An internal error has occurred. [ INVALID_REFRESH_TOKEN ]',
            );
          },
          signOutOverride: () async {
            signOutCount++;
            currentUid = null;
          },
          signInAnonymouslyOverride: () async {
            signInCount++;
            currentUid = 'oppo_recovered_uid';
            return currentUid;
          },
        );
        service.configureAuthPolicy(allowSignIn: true);

        final uid = await service.ensureAnonymousAuth();

        expect(uid, 'oppo_recovered_uid');
        expect(reloadCount, 1);
        expect(signOutCount, 1);
        expect(signInCount, 1);
      },
    );
  });
}
