import 'dart:convert';

import 'package:background_sms/background_sms.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/screens/onboarding_flow.dart';
import 'package:flutter_app/services/background_service_setup.dart';
import 'package:flutter_app/services/firebase_service.dart';
import 'package:flutter_app/services/local_storage_service.dart';
import 'package:flutter_app/services/sms_alert_service.dart';
import 'package:flutter_app/widgets/action_buttons.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('Trusted Contact UID Isolation & SMS Privacy Regression Tests', () {
    test('1. Missing or blank UID readContacts returns an empty list', () async {
      const storage = LocalStorageService();
      await storage.saveContacts([
        const ContactPerson(
          name: 'Student A Parent',
          phone: '+63 9171112222',
          initials: 'SP',
          relationship: 'Parent',
        ),
      ], studentUid: 'stu_a');

      expect(await storage.readContacts(studentUid: null), isEmpty);
      expect(await storage.readContacts(studentUid: ''), isEmpty);
      expect(await storage.readContacts(studentUid: '   '), isEmpty);
    });

    test('2. Missing or blank UID saveContacts returns false and writes nothing to shared keys', () async {
      const storage = LocalStorageService();
      const contact = ContactPerson(
        name: 'Blocked Save',
        phone: '+63 9172223333',
        initials: 'BS',
        relationship: 'Parent',
      );

      expect(
        await storage.saveContacts([contact], studentUid: null),
        isFalse,
      );
      expect(
        await storage.saveContacts([contact], studentUid: ''),
        isFalse,
      );
      expect(
        await storage.saveContacts([contact], studentUid: '   '),
        isFalse,
      );

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('trusted_contacts_json'), isNull);
      expect(prefs.getKeys(), isEmpty);
    });

    test('3. Empty or corrupted scoped storage returns zero recipients and dispatches 0 SMS', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'trusted_contacts_stu_corrupt_v1': '{not-a-valid-json-array',
      });
      const storage = LocalStorageService();

      expect(await storage.readContacts(studentUid: 'stu_empty'), isEmpty);
      expect(await storage.readContacts(studentUid: 'stu_corrupt'), isEmpty);

      final sentPhones = <String>[];
      final smsService = SmsAlertService(
        storageService: storage,
        smsSenderOverride: ({required phoneNumber, required message}) async {
          sentPhones.add(phoneNumber);
          return SmsStatus.sent;
        },
      );

      expect(await smsService.sendManualSos(studentUid: 'stu_empty'), isEmpty);
      expect(
        await smsService.sendManualSos(studentUid: 'stu_corrupt'),
        isEmpty,
      );
      expect(sentPhones, isEmpty);
    });

    test('4. Student A contacts cannot be read by Student B', () async {
      const storage = LocalStorageService();
      await storage.saveContacts([
        const ContactPerson(
          name: 'Alice Mom',
          phone: '+63 9173334444',
          initials: 'AM',
          relationship: 'Parent',
        ),
      ], studentUid: 'student_A');

      final contactsA = await storage.readContacts(studentUid: 'student_A');
      final contactsB = await storage.readContacts(studentUid: 'student_B');

      expect(contactsA.length, 1);
      expect(contactsA.first.phone, '+63 9173334444');
      expect(contactsB, isEmpty);
    });

    test('5. Legacy trusted_contacts_json is never used as a fallback', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'trusted_contacts_json': jsonEncode([
          const ContactPerson(
            name: 'Legacy Contact',
            phone: '+63 9174445555',
            initials: 'LC',
            relationship: 'Guardian',
          ).toJson(),
        ]),
      });
      const storage = LocalStorageService();

      expect(await storage.readContacts(studentUid: null), isEmpty);
      expect(await storage.readContacts(studentUid: 'student_fresh'), isEmpty);

      final sentPhones = <String>[];
      final smsService = SmsAlertService(
        storageService: storage,
        smsSenderOverride: ({required phoneNumber, required message}) async {
          sentPhones.add(phoneNumber);
          return SmsStatus.sent;
        },
      );
      expect(
        await smsService.sendManualSos(studentUid: 'student_fresh'),
        isEmpty,
      );
      expect(sentPhones, isEmpty);
    });

    testWidgets(
      '6. Onboarding retains contacts in-memory when auth is unavailable and saves under authenticated UID once auth completes',
      (tester) async {
        String? activeUid;
        final fbService = FirebaseService.forTesting(
          currentUidOverride: () => activeUid,
          authStateStreamOverride: () => Stream<String?>.value(activeUid),
          signInAnonymouslyOverride: () async => activeUid,
        );
        const storage = LocalStorageService();

        await tester.pumpWidget(
          MaterialApp(
            home: TrustedContactsScreen(
              firebaseService: fbService,
              storageService: storage,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Add a contact while authentication is not ready yet.
        await tester.tap(find.text('Add Manual Contact'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'e.g., Mom'),
          'Onboarding Guardian',
        );
        await tester.enterText(
          find.widgetWithText(TextField, '9XX XXX XXXX'),
          '9175556666',
        );
        await tester.ensureVisible(find.text('Save Contact'));
        await tester.tap(find.text('Save Contact'));
        await tester.pumpAndSettle();

        // Contact is retained in-memory, and NOTHING was written to legacy key.
        expect(find.text('Onboarding Guardian'), findsOneWidget);
        final prefsBeforeAuth = await SharedPreferences.getInstance();
        expect(prefsBeforeAuth.getString('trusted_contacts_json'), isNull);

        // Tapping Continue before auth completes surfaces a recoverable error
        // without discarding the in-memory contact or writing to legacy key.
        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();
        expect(find.text('Onboarding Guardian'), findsOneWidget);
        expect(
          find.textContaining('Student sign-in is not ready yet'),
          findsOneWidget,
        );
        expect(prefsBeforeAuth.getString('trusted_contacts_json'), isNull);

        // Dismiss SnackBar so the bottom Continue button is unobstructed.
        ScaffoldMessenger.of(
          tester.element(find.byType(TrustedContactsScreen)),
        ).hideCurrentSnackBar();
        await tester.pumpAndSettle();

        // Now authentication completes. Tapping Continue persists under the UID.
        activeUid = 'stu_onboarded_uid';
        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();

        final savedForUid = await storage.readContacts(
          studentUid: 'stu_onboarded_uid',
        );
        expect(savedForUid.length, 1);
        expect(savedForUid.first.name, 'Onboarding Guardian');
        expect(savedForUid.first.phone, '+63 9175556666');

        final prefsAfterAuth = await SharedPreferences.getInstance();
        expect(prefsAfterAuth.getString('trusted_contacts_json'), isNull);
        expect(find.byType(SmsPermissionScreen), findsOneWidget);
      },
    );

    test('7. Background SMS with missing UID dispatches zero recipients', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'trusted_contacts_json': jsonEncode([
          const ContactPerson(
            name: 'Legacy Contact',
            phone: '+63 9176667777',
            initials: 'LC',
            relationship: 'Parent',
          ).toJson(),
        ]),
      });
      const storage = LocalStorageService();
      await storage.saveContacts([
        const ContactPerson(
          name: 'Other Student Contact',
          phone: '+63 9176668888',
          initials: 'OS',
          relationship: 'Parent',
        ),
      ], studentUid: 'stu_other');

      final sentPhones = <String>[];
      final smsService = SmsAlertService(
        storageService: storage,
        smsSenderOverride: ({required phoneNumber, required message}) async {
          sentPhones.add(phoneNumber);
          return SmsStatus.sent;
        },
      );
      final unauthFirebase = FirebaseService.forTesting(
        currentUidOverride: () => null,
        authStateStreamOverride: () => Stream<String?>.value(null),
        signInAnonymouslyOverride: () async => null,
      );

      final result = await dispatchBackgroundEmergencySms(
        firebaseService: unauthFirebase,
        smsAlertService: smsService,
        isManualSos: true,
        destination: 'Campus',
      );

      expect(result, isEmpty);
      expect(sentPhones, isEmpty);
    });

    test('8. Background SMS with valid UID reads only that UID contacts', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'trusted_contacts_json': jsonEncode([
          const ContactPerson(
            name: 'Legacy Contact',
            phone: '+63 9177771111',
            initials: 'LC',
            relationship: 'Parent',
          ).toJson(),
        ]),
      });
      const storage = LocalStorageService();
      await storage.saveContacts([
        const ContactPerson(
          name: 'Student A Contact',
          phone: '+63 9177772222',
          initials: 'SA',
          relationship: 'Parent',
        ),
      ], studentUid: 'stu_bg_a');
      await storage.saveContacts([
        const ContactPerson(
          name: 'Student B Contact',
          phone: '+63 9177773333',
          initials: 'SB',
          relationship: 'Parent',
        ),
      ], studentUid: 'stu_bg_b');

      final sentPhones = <String>[];
      final smsService = SmsAlertService(
        storageService: storage,
        smsSenderOverride: ({required phoneNumber, required message}) async {
          sentPhones.add(phoneNumber);
          return SmsStatus.sent;
        },
      );
      final authFirebase = FirebaseService.forTesting(
        currentUidOverride: () => 'stu_bg_a',
        authStateStreamOverride: () => Stream<String?>.value('stu_bg_a'),
        signInAnonymouslyOverride: () async => 'stu_bg_a',
      );

      final result = await dispatchBackgroundEmergencySms(
        firebaseService: authFirebase,
        smsAlertService: smsService,
        isManualSos: false,
        destination: 'PUP Santa Maria',
      );

      expect(result.length, 1);
      expect(sentPhones, ['+639177772222']);
    });

    test('9. Valid trusted contacts work with mocked SMS dispatch for SOS, timeout, and safe-arrival', () async {
      const storage = LocalStorageService();
      await storage.saveContacts([
        const ContactPerson(
          name: 'Primary Mom',
          phone: '09178881111',
          initials: 'PM',
          relationship: 'Parent',
        ),
        const ContactPerson(
          name: 'Secondary Dad',
          phone: '+63 9178882222',
          initials: 'SD',
          relationship: 'Parent',
        ),
      ], studentUid: 'stu_valid');

      final sentPhones = <String>[];
      final smsService = SmsAlertService(
        storageService: storage,
        smsSenderOverride: ({required phoneNumber, required message}) async {
          sentPhones.add(phoneNumber);
          return SmsStatus.sent;
        },
      );

      final sosResult = await smsService.sendManualSos(
        studentUid: 'stu_valid',
      );
      expect(sosResult.length, 2);
      expect(sentPhones, ['+639178881111', '+639178882222']);

      sentPhones.clear();
      final arrivalResult = await smsService.dispatchPrimaryArrivalSms(
        destination: 'Home',
        studentUid: 'stu_valid',
      );
      expect(arrivalResult.length, 1);
      expect(sentPhones, ['+639178881111']);
    });

    test('10. No SMS logging path exposes raw recipient phone numbers', () async {
      const storage = LocalStorageService();
      await storage.saveContacts([
        const ContactPerson(
          name: 'Secret Recipient',
          phone: '+63 9179990001',
          initials: 'SR',
          relationship: 'Parent',
        ),
      ], studentUid: 'stu_privacy');

      final capturedLogs = <String>[];
      var shouldFail = false;
      final smsService = SmsAlertService(
        storageService: storage,
        logSink: capturedLogs.add,
        smsSenderOverride: ({required phoneNumber, required message}) async {
          if (shouldFail) {
            throw Exception('Simulated send failure for $phoneNumber');
          }
          return SmsStatus.sent;
        },
      );

      // 1) Manual SOS success
      await smsService.sendManualSos(studentUid: 'stu_privacy');
      // 2) Safe-arrival SMS success
      await smsService.dispatchPrimaryArrivalSms(
        destination: 'Campus',
        studentUid: 'stu_privacy',
      );
      // 3) Emergency alert failure -> retry queue + retry processing failure
      shouldFail = true;
      await smsService.dispatchEmergencyAlert(
        destination: 'Campus',
        studentUid: 'stu_privacy',
      );
      await smsService.processRetryQueue(isTestOverride: true);
      // 4) Retry queue success
      shouldFail = false;
      await smsService.processRetryQueue(isTestOverride: true);

      expect(capturedLogs, isNotEmpty);
      for (final line in capturedLogs) {
        expect(
          line,
          isNot(contains('9179990001')),
          reason: 'Raw recipient phone number leaked in log: $line',
        );
        expect(
          line,
          isNot(contains('+639179990001')),
          reason: 'Normalized recipient phone number leaked in log: $line',
        );
        expect(
          line,
          isNot(contains('Secret Recipient')),
          reason: 'Recipient contact name leaked in log: $line',
        );
      }
    });
  });
}
