import 'dart:convert';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_app/screens/parent_account_screen.dart';
import 'package:flutter_app/services/student_linking_service.dart';
import 'package:flutter_app/services/student_profile_service.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Student QR Code Generation & Payload Tests', () {
    test('1. StudentLinkingService.buildQrPayload constructs valid JSON with studentUid only', () {
      const studentUid = 'student_test_uid_123';
      final payloadString = StudentLinkingService.buildQrPayload(studentUid);

      expect(payloadString, isNotEmpty);
      final decoded = jsonDecode(payloadString) as Map<String, dynamic>;

      expect(decoded['type'], 'lisko_student');
      expect(decoded['version'], 1);
      expect(decoded['studentUid'], 'student_test_uid_123');

      // Crucial privacy check: no names, phone numbers, or private data present
      expect(decoded.containsKey('fullName'), isFalse);
      expect(decoded.containsKey('phone'), isFalse);
      expect(decoded.containsKey('emergencyContacts'), isFalse);
      expect(decoded.length, 3);
    });

    test('2. Empty or whitespace studentUid produces empty payload string', () {
      expect(StudentLinkingService.buildQrPayload(''), '');
      expect(StudentLinkingService.buildQrPayload('   '), '');
    });

    testWidgets('3. ParentAccountScreen renders My Student QR Code card and QrImageView', (tester) async {
      final mockProfileService = StudentProfileService.forTesting(
        resolveUidOverride: () async => 'student_test_uid_123',
        fetchServerDocOverride: (_) async => {
          'studentUid': 'student_test_uid_123',
          'fullName': 'Juan Dela Cruz',
          'campus': 'PUP Santa Maria',
        },
        callUpsertOverride: (payload) async => payload,
      );

      final mockLinkingService = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'student_test_uid_123',
        watchLinksOverride: (_) => Stream.value(const StudentLinksSnapshot(links: [])),
        watchStudentDocOverride: (_) => Stream.value(
          const StudentDocSnapshot(
            studentUid: 'student_test_uid_123',
            exists: true,
            fullName: 'Juan Dela Cruz',
            campus: 'PUP Santa Maria',
          ),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ParentAccountScreen(
            profileService: mockProfileService,
            linkingService: mockLinkingService,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('My Student QR Code'), findsOneWidget);
      expect(
        find.text(
          'Show this QR code to your Parent or Guardian. They can scan it using the LisKo Parent App to request a connection.',
        ),
        findsOneWidget,
      );

      final qrFinder = find.byType(QrImageView);
      expect(qrFinder, findsOneWidget);
    });

    testWidgets('4. Missing authentication displays safe fallback message instead of QrImageView', (tester) async {
      final mockProfileService = StudentProfileService.forTesting(
        resolveUidOverride: () async => null,
        fetchServerDocOverride: (_) async => null,
        callUpsertOverride: (payload) async => payload,
      );

      final mockLinkingService = StudentLinkingService.forTesting(
        resolveUidOverride: () async => null,
        watchLinksOverride: (_) => Stream.value(const StudentLinksSnapshot(links: [])),
        watchStudentDocOverride: (_) => const Stream.empty(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ParentAccountScreen(
            profileService: mockProfileService,
            linkingService: mockLinkingService,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('My Student QR Code'), findsOneWidget);
      expect(
        find.text('Sign-in is required to display your Student QR code.'),
        findsOneWidget,
      );
      expect(find.byType(QrImageView), findsNothing);
    });
  });

  group('StudentLinkingService Expiration & Approval Validation Tests', () {
    test('5. approveLinkingRequest succeeds for unexpired pending request when using override', () async {
      final now = DateTime(2026, 6, 1, 10, 0);
      final service = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'student_123',
        nowOverride: () => now,
        callFunctionOverride: (name, payload) async => {
          'pairId': payload['pairId'],
          'status': 'active',
          'activeParentCount': 1,
        },
      );

      final result = await service.approveLinkingRequest(
        pairId: 'link_student_123_parent_456',
        attemptId: 'att_123',
      );

      expect(result.isSuccess, isTrue);
      expect(result.status, AccountLinkStatus.active);
    });

    test('6. approveLinkingRequest handles expired request in callFunctionOverride', () async {
      final now = DateTime(2026, 6, 1, 10, 15);
      final service = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'student_123',
        nowOverride: () => now,
        callFunctionOverride: (name, payload) async {
          throw FirebaseFunctionsException(
            code: 'failed-precondition',
            message: 'Connection request has expired.',
          );
        },
      );

      final result = await service.approveLinkingRequest(
        pairId: 'link_student_123_parent_456',
        attemptId: 'att_123',
      );

      expect(result.isSuccess, isFalse);
      expect(result.errorCode, StudentLinkingErrorCode.failedPrecondition);
      expect(result.errorMessage, contains('expired'));
    });

    test('7. computePairId matches authoritative Node crypto.ts SHA-256 test vectors', () {
      final pairId1 = StudentLinkingService.computePairId('student_123', 'parent_456');
      expect(pairId1, '6a6f401f43f315de97806714f0f40fe6aecfd42cdf6f636c90639aeee287b48a');
      expect(pairId1.length, 64);
      expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(pairId1), isTrue);

      final pairId2 = StudentLinkingService.computePairId(
        '5ExOI7a024UmYwbqApgI5hSm2rG3',
        'P9a2kB401xY7cZ3m8N5vQ1234567',
      );
      expect(pairId2, '0bf29d07eb2535ffe947cfc83f7420496475ef7c5a5125fd2c8495b19c1b8d7f');
      expect(pairId2.length, 64);
      expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(pairId2), isTrue);
    });

    test('8. computePairId throws ArgumentError for empty studentUid or parentUid', () {
      expect(() => StudentLinkingService.computePairId('', 'parent_123'), throwsArgumentError);
      expect(() => StudentLinkingService.computePairId('student_123', '  '), throwsArgumentError);
    });
  });
}
