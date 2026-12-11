import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:parent_app/models/student_qr_payload.dart';
import 'package:parent_app/screens/link_student_screen.dart';
import 'package:parent_app/screens/parent_onboarding_flow.dart';
import 'package:parent_app/screens/parent_qr_scanner_screen.dart';

void main() {
  group('StudentQrPayload parsing tests', () {
    test('1. Valid QR payload parses correctly', () {
      const validJson =
          '{"type":"lisko_student","version":1,"studentUid":"test_student_uid_123"}';
      final payload = StudentQrPayload.parseRawJson(validJson);

      expect(payload.type, equals('lisko_student'));
      expect(payload.version, equals(1));
      expect(payload.studentUid, equals('test_student_uid_123'));
    });

    test('2. Invalid QR type throws FormatException', () {
      const invalidTypeJson =
          '{"type":"other_student","version":1,"studentUid":"test_uid"}';

      expect(
        () => StudentQrPayload.parseRawJson(invalidTypeJson),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('Invalid QR code type'),
          ),
        ),
      );
    });

    test('3. Unsupported QR version throws FormatException', () {
      const unsupportedVersionJson =
          '{"type":"lisko_student","version":2,"studentUid":"test_uid"}';

      expect(
        () => StudentQrPayload.parseRawJson(unsupportedVersionJson),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('Unsupported QR code version'),
          ),
        ),
      );
    });

    test('4. Missing or empty studentUid throws FormatException', () {
      const missingUidJson = '{"type":"lisko_student","version":1}';
      const emptyUidJson =
          '{"type":"lisko_student","version":1,"studentUid":"   "}';

      expect(
        () => StudentQrPayload.parseRawJson(missingUidJson),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('Invalid or missing Student ID'),
          ),
        ),
      );

      expect(
        () => StudentQrPayload.parseRawJson(emptyUidJson),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('Invalid or missing Student ID'),
          ),
        ),
      );
    });

    test('5. Malformed JSON throws FormatException', () {
      const malformedJson = 'not_a_valid_json_string';

      expect(
        () => StudentQrPayload.parseRawJson(malformedJson),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('Not a valid JSON payload'),
          ),
        ),
      );
    });

    test('6. Non-map JSON structure throws FormatException', () {
      const arrayJson = '[1, 2, 3]';

      expect(
        () => StudentQrPayload.parseRawJson(arrayJson),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('Invalid QR code payload structure'),
          ),
        ),
      );
    });
  });

  group('ParentQrScannerScreen UI and confirmation tests', () {
    testWidgets('Renders ParentQrScannerScreen title and scanner overlay', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: ParentQrScannerScreen(),
        ),
      );

      expect(find.text('Scan Student QR Code'), findsOneWidget);
      expect(
        find.text('Align your student’s LisKo QR code within the frame.'),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.flash_on_rounded), findsOneWidget);
      expect(find.byIcon(Icons.flip_camera_android_rounded), findsOneWidget);
    });

    testWidgets(
      'Duplicate scan prevention and confirmation UI pops with scanned Student UID',
      (tester) async {
        String? returnedResult;
        StudentQrPayload? completedPayload;

        int callbackCount = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) {
                return Scaffold(
                  body: ElevatedButton(
                    onPressed: () async {
                      final res = await Navigator.of(context).push<String>(
                        MaterialPageRoute(
                          builder: (_) => ParentQrScannerScreen(
                            onScanComplete: (payload) {
                              completedPayload = payload;
                              callbackCount++;
                            },
                          ),
                        ),
                      );
                      returnedResult = res;
                    },
                    child: const Text('Open Scanner'),
                  ),
                );
              },
            ),
          ),
        );

        // Open scanner screen
        await tester.tap(find.text('Open Scanner'));
        await tester.pumpAndSettle();

        expect(find.text('Scan Student QR Code'), findsOneWidget);

        // Simulate detecting a barcode via capture
        final state = tester.state<State>(
          find.byType(ParentQrScannerScreen),
        );

        const validRawJson =
            '{"type":"lisko_student","version":1,"studentUid":"scanned_uid_999"}';

        // Call the internal detection processor via dynamic state access for testing
        (state as dynamic).handleDetect(
          const BarcodeCapture(
            barcodes: [
              Barcode(
                rawValue: validRawJson,
                format: BarcodeFormat.qrCode,
              ),
            ],
          ),
        );

        await tester.pumpAndSettle();

        // Verify payload was parsed and callback invoked once
        expect(completedPayload, isNotNull);
        expect(completedPayload!.studentUid, equals('scanned_uid_999'));
        expect(callbackCount, equals(1));

        // Verify duplicate scan event is ignored
        (state as dynamic).handleDetect(
          const BarcodeCapture(
            barcodes: [
              Barcode(
                rawValue: validRawJson,
                format: BarcodeFormat.qrCode,
              ),
            ],
          ),
        );
        expect(callbackCount, equals(1));

        // Verify confirmation bottom sheet is displayed
        expect(find.text('Student QR Scanned'), findsOneWidget);
        expect(find.text('scanned_uid_999'), findsOneWidget);
        expect(
          find.text(
            'Note: Scanning verifies the Student ID. Accounts are not linked until the Student approves.',
          ),
          findsOneWidget,
        );

        // Tap "Use This Student ID"
        await tester.tap(find.text('Use This Student ID'));
        await tester.pumpAndSettle();

        // Verify screen popped returning the student UID
        expect(returnedResult, equals('scanned_uid_999'));
      },
    );
  });

  group('Integration buttons in LinkStudentScreen & Onboarding Flow', () {
    testWidgets(
      'LinkStudentScreen includes Scan Student QR Code button',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: LinkStudentScreen(),
          ),
        );

        expect(find.text('Scan Student QR Code'), findsOneWidget);
        expect(find.byIcon(Icons.qr_code_scanner_rounded).first, findsOneWidget);
      },
    );

    testWidgets(
      'ParentConnectStudentOnboardingScreen includes Scan Student QR Code button',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: ParentConnectStudentOnboardingScreen(
              onNext: () {},
            ),
          ),
        );

        expect(find.text('Scan Student QR Code'), findsOneWidget);
        expect(find.byIcon(Icons.qr_code_scanner_rounded), findsOneWidget);
      },
    );
  });
}
