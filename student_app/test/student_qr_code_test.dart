import 'dart:convert';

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
}
