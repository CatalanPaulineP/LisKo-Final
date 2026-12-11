import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parent_app/services/parent_auth_service.dart';

void main() {
  test('1. valid cached user is reused after successful reload()', () async {
    final existingUser = _FakeUser('existing-uid');
    final firebaseAuth = _FakeFirebaseAuth(currentUser: existingUser);
    final service = ParentAuthService(firebaseAuth: firebaseAuth);

    final user = await service.signInAnonymouslyIfNeeded();

    expect(identical(user, existingUser), isTrue);
    expect(existingUser.reloadCalls, 1);
    expect(firebaseAuth.signInCalls, 0);
  });

  test('2. user-not-found FirebaseAuthException triggers sign-out and anonymous sign-in', () async {
    final staleUser = _FakeUser(
      'stale-uid',
      onReload: () async {
        throw FirebaseAuthException(
          code: 'user-not-found',
          message: 'The user account has been deleted.',
        );
      },
    );
    final firebaseAuth = _FakeFirebaseAuth(currentUser: staleUser);
    final service = ParentAuthService(firebaseAuth: firebaseAuth);

    final user = await service.signInAnonymouslyIfNeeded();

    expect(user.uid, 'anonymous-uid');
    expect(staleUser.reloadCalls, 1);
    expect(firebaseAuth.signOutCalls, 1);
    expect(firebaseAuth.signInCalls, 1);
  });

  test('3. INVALID_REFRESH_TOKEN FirebaseAuthException triggers recovery', () async {
    final staleUser = _FakeUser(
      'stale-uid',
      onReload: () async {
        throw FirebaseAuthException(
          code: 'invalid-refresh-token',
          message: 'INVALID_REFRESH_TOKEN',
        );
      },
    );
    final firebaseAuth = _FakeFirebaseAuth(currentUser: staleUser);
    final service = ParentAuthService(firebaseAuth: firebaseAuth);

    final user = await service.signInAnonymouslyIfNeeded();

    expect(user.uid, 'anonymous-uid');
    expect(staleUser.reloadCalls, 1);
    expect(firebaseAuth.signOutCalls, 1);
    expect(firebaseAuth.signInCalls, 1);
  });

  test('4. PlatformException containing INVALID_REFRESH_TOKEN triggers recovery', () async {
    final staleUser = _FakeUser(
      'stale-uid',
      onReload: () async {
        throw PlatformException(
          code: 'ERROR_INVALID_TOKEN',
          message: 'An error occurred: INVALID_REFRESH_TOKEN',
        );
      },
    );
    final firebaseAuth = _FakeFirebaseAuth(currentUser: staleUser);
    final service = ParentAuthService(firebaseAuth: firebaseAuth);

    final user = await service.signInAnonymouslyIfNeeded();

    expect(user.uid, 'anonymous-uid');
    expect(staleUser.reloadCalls, 1);
    expect(firebaseAuth.signOutCalls, 1);
    expect(firebaseAuth.signInCalls, 1);
  });

  test('5. network failure preserves existing user without signing out', () async {
    final existingUser = _FakeUser(
      'existing-uid',
      onReload: () async {
        throw Exception('Network unreachable (SocketException)');
      },
    );
    final firebaseAuth = _FakeFirebaseAuth(currentUser: existingUser);
    final service = ParentAuthService(firebaseAuth: firebaseAuth);

    final user = await service.signInAnonymouslyIfNeeded();

    expect(identical(user, existingUser), isTrue);
    expect(existingUser.reloadCalls, 1);
    expect(firebaseAuth.signOutCalls, 0);
    expect(firebaseAuth.signInCalls, 0);
  });

  test('6. failed anonymous sign-in throws safe ParentAuthException', () async {
    final staleUser = _FakeUser(
      'stale-uid',
      onReload: () async {
        throw FirebaseAuthException(code: 'user-not-found');
      },
    );
    final firebaseAuth = _FakeFirebaseAuth(
      currentUser: staleUser,
      signInError: FirebaseAuthException(code: 'network-request-failed'),
    );
    final service = ParentAuthService(firebaseAuth: firebaseAuth);

    expect(
      () => service.signInAnonymouslyIfNeeded(),
      throwsA(isA<ParentAuthException>()),
    );
  });

  test('7. concurrent signInAnonymouslyIfNeeded calls share single in-flight operation', () async {
    final firebaseAuth = _FakeFirebaseAuth();
    final service = ParentAuthService(firebaseAuth: firebaseAuth);

    final results = await Future.wait([
      service.signInAnonymouslyIfNeeded(),
      service.signInAnonymouslyIfNeeded(),
      service.signInAnonymouslyIfNeeded(),
    ]);

    expect(results.length, 3);
    expect(results[0].uid, 'anonymous-uid');
    expect(identical(results[0], results[1]), isTrue);
    expect(identical(results[1], results[2]), isTrue);
    expect(firebaseAuth.signInCalls, 1);
  });

  test('8. only signs in when no user exists', () async {
    final firebaseAuth = _FakeFirebaseAuth();
    final service = ParentAuthService(firebaseAuth: firebaseAuth);

    final firstUser = await service.signInAnonymouslyIfNeeded();
    final secondUser = await service.signInAnonymouslyIfNeeded();

    expect(identical(firstUser, secondUser), isTrue);
    expect(firebaseAuth.signInCalls, 1);
  });
}

class _FakeFirebaseAuth implements FirebaseAuth {
  _FakeFirebaseAuth({this.currentUser, this.signInError});

  @override
  User? currentUser;

  int signInCalls = 0;
  int signOutCalls = 0;
  Object? signInError;

  @override
  Future<UserCredential> signInAnonymously() async {
    signInCalls++;
    if (signInError != null) {
      throw signInError!;
    }
    final user = _FakeUser('anonymous-uid');
    currentUser = user;
    return _FakeUserCredential(user);
  }

  @override
  Future<void> signOut() async {
    signOutCalls++;
    currentUser = null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeUser implements User {
  _FakeUser(this.uid, {this.onReload});

  @override
  final String uid;

  final Future<void> Function()? onReload;

  int reloadCalls = 0;

  @override
  Future<void> reload() async {
    reloadCalls++;
    if (onReload != null) {
      await onReload!();
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeUserCredential implements UserCredential {
  _FakeUserCredential(this.user);

  @override
  final User? user;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
