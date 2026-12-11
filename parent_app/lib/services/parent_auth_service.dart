import 'dart:async';
import 'dart:developer' as developer;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'parent_fcm_service.dart';

class ParentAuthService {
  ParentAuthService({FirebaseAuth? firebaseAuth, ParentFcmService? fcmService})
    : _firebaseAuth = firebaseAuth ?? FirebaseAuth.instance,
      _fcmService = fcmService;

  final FirebaseAuth _firebaseAuth;
  final ParentFcmService? _fcmService;

  Future<User>? _signInInFlight;

  Future<User> signInAnonymouslyIfNeeded() {
    if (_signInInFlight != null) {
      debugPrint('[ParentAuth] Reusing in-flight sign-in request.');
      developer.log('[ParentAuth] Reusing in-flight sign-in request.');
      return _signInInFlight!;
    }

    final completer = Completer<User>();
    _signInInFlight = completer.future;

    _signInAnonymouslyCore().then((user) {
      completer.complete(user);
    }).catchError((Object error, StackTrace stackTrace) {
      completer.completeError(error, stackTrace);
    }).whenComplete(() {
      _signInInFlight = null;
    });

    return completer.future;
  }

  Future<User> _signInAnonymouslyCore() async {
    final currentUser = _firebaseAuth.currentUser;
    if (currentUser != null) {
      bool isStaleSession = false;
      try {
        debugPrint('[ParentAuth] Existing currentUser found: ${currentUser.uid}. Calling reload()...');
        developer.log('[ParentAuth] Existing currentUser found: ${currentUser.uid}. Calling reload()...');
        await currentUser.reload();
        final refreshedUser = _firebaseAuth.currentUser ?? currentUser;
        debugPrint('[ParentAuth] reload() succeeded. Current UID: ${refreshedUser.uid}');
        developer.log('[ParentAuth] reload() succeeded. Current UID: ${refreshedUser.uid}');
        return refreshedUser;
      } on FirebaseAuthException catch (e) {
        debugPrint('[ParentAuth] reload() FirebaseAuthException: code=${e.code}, msg=${e.message}');
        developer.log('[ParentAuth] reload() FirebaseAuthException: code=${e.code}, msg=${e.message}');
        if (_isConfirmedStaleAuthError(e.code, e.message)) {
          isStaleSession = true;
        }
      } on PlatformException catch (e) {
        debugPrint('[ParentAuth] reload() PlatformException: code=${e.code}, msg=${e.message}');
        developer.log('[ParentAuth] reload() PlatformException: code=${e.code}, msg=${e.message}');
        if (_isConfirmedStaleAuthError(e.code, e.message)) {
          isStaleSession = true;
        }
      } catch (e) {
        debugPrint('[ParentAuth] reload() generic catch: type=${e.runtimeType}, msg=$e');
        developer.log('[ParentAuth] reload() generic catch: type=${e.runtimeType}, msg=$e');
      }

      if (isStaleSession) {
        debugPrint('[ParentAuth] Stale session confirmed for ${currentUser.uid}. Signing out and signing in anonymously...');
        developer.log('[ParentAuth] Stale session confirmed for ${currentUser.uid}. Signing out and signing in anonymously...');
        try {
          await signOut();
        } catch (e) {
          debugPrint('[ParentAuth] signOut error during recovery: $e');
          developer.log('[ParentAuth] signOut error during recovery: $e');
        }

        try {
          final credential = await _firebaseAuth.signInAnonymously();
          final newUser = credential.user;
          debugPrint('[ParentAuth] Fresh anonymous sign-in succeeded! New UID: ${newUser?.uid}');
          developer.log('[ParentAuth] Fresh anonymous sign-in succeeded! New UID: ${newUser?.uid}');
          if (newUser == null) {
            throw const ParentAuthException();
          }
          return newUser;
        } on FirebaseAuthException catch (e) {
          debugPrint('[ParentAuth] signInAnonymously error during recovery: code=${e.code}, msg=${e.message}');
          developer.log('[ParentAuth] signInAnonymously error during recovery: code=${e.code}, msg=${e.message}');
          throw const ParentAuthException();
        }
      }

      debugPrint('[ParentAuth] Non-stale error during reload(). Preserving cached user: ${currentUser.uid}');
      developer.log('[ParentAuth] Non-stale error during reload(). Preserving cached user: ${currentUser.uid}');
      return currentUser;
    }

    try {
      debugPrint('[ParentAuth] No currentUser found. Executing fresh anonymous sign-in...');
      developer.log('[ParentAuth] No currentUser found. Executing fresh anonymous sign-in...');
      final credential = await _firebaseAuth.signInAnonymously();
      final user = credential.user;
      debugPrint('[ParentAuth] Fresh anonymous sign-in succeeded! UID: ${user?.uid}');
      developer.log('[ParentAuth] Fresh anonymous sign-in succeeded! UID: ${user?.uid}');
      if (user == null) {
        throw const ParentAuthException();
      }
      return user;
    } on FirebaseAuthException catch (e) {
      debugPrint('[ParentAuth] signInAnonymously error: code=${e.code}, msg=${e.message}');
      developer.log('[ParentAuth] signInAnonymously error: code=${e.code}, msg=${e.message}');
      throw const ParentAuthException();
    }
  }

  static bool _isConfirmedStaleAuthError(String code, String? message) {
    final normalizedCode = code.trim().toLowerCase();
    final normalizedMsg = (message ?? '').toLowerCase();

    if (normalizedCode == 'user-not-found' ||
        normalizedCode == 'user_not_found' ||
        normalizedCode == 'invalid_refresh_token' ||
        normalizedCode == 'invalid-refresh-token') {
      return true;
    }

    if (normalizedMsg.contains('invalid_refresh_token') ||
        normalizedMsg.contains('invalid-refresh-token') ||
        normalizedMsg.contains('user_not_found') ||
        normalizedMsg.contains('user-not-found')) {
      return true;
    }

    return false;
  }

  User? getCurrentUser() => _firebaseAuth.currentUser;

  String? getCurrentUid() => getCurrentUser()?.uid;

  Future<void> signOut() async {
    try {
      final fcm = _fcmService ?? ParentFcmService();
      await fcm.unregisterTokenOnSignOut();
    } catch (_) {}
    await _firebaseAuth.signOut();
  }
}

class ParentAuthException implements Exception {
  const ParentAuthException();

  @override
  String toString() => 'Unable to authenticate. Please try again.';
}
