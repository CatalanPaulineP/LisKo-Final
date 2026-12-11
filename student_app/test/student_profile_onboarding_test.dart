// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/test.dart';
import 'dart:async';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/main.dart';
import 'package:flutter_app/services/firebase_service.dart';
import 'package:flutter_app/services/student_profile_service.dart';
import 'package:flutter_app/widgets/inverted_header_scaffold.dart';

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupFirebaseCoreMocks();

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel(
            'dexterous.com/flutter/plugins/notification_channel',
          ),
          (MethodCall methodCall) async {
            return true;
          },
        );

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('id.flutter/background_service'),
          (MethodCall methodCall) async {
            return true;
          },
        );
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'walkthrough_completed_v2': true,
      'setup_completed': false,
    });
  });

  group('Student Profile Setup Onboarding Unit & Widget Tests', () {
    testWidgets('1. Incomplete profile requires Student Profile Setup step', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: InitialSafetySetupScreen()));
      await tester.pumpAndSettle();

      expect(find.text('Initial Safety Setup'), findsOneWidget);
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      expect(find.text('Student Profile Setup'), findsOneWidget);
      expect(find.text('Full Name'), findsOneWidget);
      expect(find.text('Save & Continue'), findsOneWidget);
    });

    testWidgets('2. Profile Setup validates input and rejects empty or invalid names', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: StudentProfileSetupScreen()));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Save & Continue'));
      await tester.pumpAndSettle();

      expect(find.text('Full name is required.'), findsOneWidget);
    });

    testWidgets('3. Complete server-confirmed profile auto-skips Profile Setup', (tester) async {
      final mockProfileService = StudentProfileService.forTesting(
        resolveUidOverride: () async => 'test_uid_123',
        fetchServerDocOverride: (uid) async => {
          'fullName': 'Juan Dela Cruz',
          'campus': 'PUP Santa Maria',
        },
        callUpsertOverride: (payload) async => {
          'studentUid': 'test_uid_123',
          'fullName': 'Juan Dela Cruz',
          'campus': 'PUP Santa Maria',
          'updatedAt': DateTime.now().millisecondsSinceEpoch,
        },
      );

      final loadResult = await mockProfileService.loadProfile();
      expect(loadResult.isServerConfirmed, isTrue);
      expect(loadResult.profile?.fullName, 'Juan Dela Cruz');
    });

    testWidgets('4. Existing Welcome Screen and Notification Permission steps remain intact', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: WelcomeScreen()));
      await tester.pumpAndSettle();

      expect(find.text('WELCOME TO LISKO'), findsOneWidget);
      expect(find.text('Get Started'), findsOneWidget);

      await tester.pumpWidget(const MaterialApp(home: NotificationPermissionScreen()));
      await tester.pumpAndSettle();

      expect(find.text('Enable Notifications'), findsOneWidget);
      expect(find.text('Allow'), findsOneWidget);
    });

    testWidgets('5. Edit Profile in Settings remains accessible via ParentAccountScreen', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: ParentAccountScreen()));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(StudentPageHeader, 'Parent / Guardian Account'), findsOneWidget);
      expect(find.text('Student Information'), findsOneWidget);
    });
  });

  group('StudentProfileService auth diagnostics', () {
    test('FirebaseService records FirebaseAuthException code', () async {
      final fs = FirebaseService.forTesting(
        authStateStreamOverride: () => Stream<String?>.value(null),
        signInAnonymouslyOverride: () async {
          throw FirebaseAuthException(code: 'network-request-failed');
        },
      )..configureAuthPolicy(allowSignIn: true);
      final uid = await fs.ensureAnonymousAuth();
      expect(uid, isNull);
      expect(fs.lastAuthErrorType, 'firebase_auth');
      expect(fs.lastAuthErrorCode, 'network-request-failed');
    });

    test('FirebaseService records TimeoutException', () async {
      final controller = StreamController<String?>();
      addTearDown(controller.close);
      final fs = FirebaseService.forTesting(
        authStateStreamOverride: () => controller.stream,
      )..configureAuthPolicy(allowSignIn: true);
      final uid = await fs.ensureAnonymousAuth(
        timeout: const Duration(milliseconds: 20),
      );
      expect(uid, isNull);
      expect(fs.lastAuthErrorType, 'timeout');
      expect(fs.lastAuthErrorCode, 'auth-timeout');
    });

    test('FirebaseService records unexpected exception', () async {
      final fs = FirebaseService.forTesting(
        authStateStreamOverride: () => Stream<String?>.value(null),
        signInAnonymouslyOverride: () async {
          throw StateError('boom');
        },
      )..configureAuthPolicy(allowSignIn: true);
      final uid = await fs.ensureAnonymousAuth();
      expect(uid, isNull);
      expect(fs.lastAuthErrorType, 'unknown');
      expect(fs.lastAuthErrorCode, 'StateError');
    });

    test('StudentProfileService returns unauthenticated on null UID', () async {
      final service = StudentProfileService.forTesting(
        fetchServerDocOverride: (_) async => null,
        callUpsertOverride: (_) async => <String, dynamic>{},
        resolveUidOverride: () async => null,
      );
      final res = await service.saveProfile(fullName: 'Juan Dela Cruz');
      expect(res.isSuccess, isFalse);
      expect(res.errorCode, StudentProfileErrorCode.unauthenticated);
    });

    test('StudentProfileService succeeds when auth and upsert succeed', () async {
      SharedPreferences.setMockInitialValues({});
      final service = StudentProfileService.forTesting(
        fetchServerDocOverride: (_) async => null,
        resolveUidOverride: () async => 'stu-123',
        callUpsertOverride: (payload) async => <String, dynamic>{
          'studentUid': 'stu-123',
          'fullName': payload['fullName'],
          'campus': 'PUP',
          'activeParentUids': <String>[],
        },
      );
      final res = await service.saveProfile(fullName: 'Juan Dela Cruz');
      expect(res.isSuccess, isTrue, reason: res.errorMessage);
      expect(res.profile?.fullName, 'Juan Dela Cruz');
    });

    test('StudentProfileService maps FirebaseException permission-denied', () async {
      final service = StudentProfileService.forTesting(
        fetchServerDocOverride: (_) async => null,
        resolveUidOverride: () async => 'stu-123',
        callUpsertOverride: (_) async {
          throw FirebaseException(
            plugin: 'cloud_firestore',
            code: 'permission-denied',
            message: 'App Check token is invalid',
          );
        },
      );
      final res = await service.saveProfile(fullName: 'Juan Dela Cruz');
      expect(res.isSuccess, isFalse);
      expect(res.errorCode, StudentProfileErrorCode.permissionDenied);
      expect(
        res.errorMessage,
        'Account permission denied. Please verify your account status and try again.',
      );
    });

    test('StudentProfileService maps FirebaseException unauthenticated', () async {
      final service = StudentProfileService.forTesting(
        fetchServerDocOverride: (_) async => null,
        resolveUidOverride: () async => 'stu-123',
        callUpsertOverride: (_) async {
          throw FirebaseException(
            plugin: 'cloud_firestore',
            code: 'unauthenticated',
            message: 'User session expired',
          );
        },
      );
      final res = await service.saveProfile(fullName: 'Juan Dela Cruz');
      expect(res.isSuccess, isFalse);
      expect(res.errorCode, StudentProfileErrorCode.unauthenticated);
      expect(
        res.errorMessage,
        'Authentication is required. Please check your connection and try again.',
      );
    });

    test('StudentProfileService maps FirebaseException unavailable', () async {
      final service = StudentProfileService.forTesting(
        fetchServerDocOverride: (_) async => null,
        resolveUidOverride: () async => 'stu-123',
        callUpsertOverride: (_) async {
          throw FirebaseException(
            plugin: 'cloud_firestore',
            code: 'unavailable',
            message: 'Network offline',
          );
        },
      );
      final res = await service.saveProfile(fullName: 'Juan Dela Cruz');
      expect(res.isSuccess, isFalse);
      expect(res.errorCode, StudentProfileErrorCode.unavailable);
      expect(
        res.errorMessage,
        'Internet access is required to save your profile and generate a linking code.',
      );
    });

    test('generateEmergencyEventId produces valid SOS request accepted by buildEmergencyEventRequest', () async {
      final fs = FirebaseService.forTesting(
        installationIdOverride: () async => 'install-test-123',
      );
      final eventId = FirebaseService.generateEmergencyEventId();
      final req = await fs.buildEmergencyEventRequest(
        eventId: eventId,
        deviceId: 'local_device',
        tripId: '',
        latitude: 0.0,
        longitude: 0.0,
        emergencyType: 'SOS',
        triggeredAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      expect(req.eventId, eventId);
      expect(req.emergencyType, 'SOS');
    });
  });
}
