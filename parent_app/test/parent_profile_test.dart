import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parent_app/screens/link_student_screen.dart';
import 'package:parent_app/screens/parent_home_screen.dart';
import 'package:parent_app/screens/parent_profile_screen.dart';
import 'package:parent_app/services/parent_linking_service.dart';
import 'package:parent_app/services/parent_profile_service.dart';

void main() {
  group('ParentProfileService unit tests', () {
    test('1. Successful profile save normalizes fullName, saves relationship, and caches', () async {
      Map<String, dynamic>? capturedPayload;
      final service = ParentProfileService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        fetchServerDocOverride: (_) async => null,
        callUpsertOverride: (payload) async {
          capturedPayload = payload;
          return {
            'parentUid': 'parent_uid_1',
            'fullName': payload['fullName'],
            'relationship': payload['relationship'],
            'updatedAt': DateTime.now().millisecondsSinceEpoch,
          };
        },
      );

      final result = await service.saveProfile(
        fullName: '  Elena   Reyes  ',
        relationship: 'Parent',
      );

      expect(result.isSuccess, isTrue);
      expect(capturedPayload, {'fullName': 'Elena Reyes', 'relationship': 'Parent'});
      expect(result.profile?.parentUid, 'parent_uid_1');
      expect(result.profile?.fullName, 'Elena Reyes');
      expect(result.profile?.relationship, 'Parent');
      expect(result.profile?.isServerConfirmed, isTrue);
      expect(service.cachedFullName, 'Elena Reyes');
      expect(service.cachedRelationship, 'Parent');
    });

    test('2. Invalid Full Name and relationship validation reject bad inputs without calling backend', () async {
      var called = false;
      final service = ParentProfileService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        fetchServerDocOverride: (_) async => null,
        callUpsertOverride: (_) async {
          called = true;
          return {};
        },
      );

      for (final badName in ['', 'A', '12345', 'Elena\nReyes', 'Elena <script>', 'A' * 81]) {
        final res = await service.saveProfile(fullName: badName);
        expect(res.isSuccess, isFalse);
        expect(res.errorCode, ParentProfileErrorCode.invalidArgument);
      }

      final badRel = await service.saveProfile(
        fullName: 'Elena Reyes',
        relationship: 'Neighbor',
      );
      expect(badRel.isSuccess, isFalse);
      expect(badRel.errorCode, ParentProfileErrorCode.invalidArgument);
      expect(called, isFalse);
    });

    test('3. Save failure does NOT cache unconfirmed name and returns error', () async {
      final service = ParentProfileService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        fetchServerDocOverride: (_) async => null,
        callUpsertOverride: (_) async {
          throw FirebaseFunctionsException(
            code: 'unavailable',
            message: 'Offline',
          );
        },
      );

      final res = await service.saveProfile(fullName: 'Elena Reyes');
      expect(res.isSuccess, isFalse);
      expect(res.errorCode, ParentProfileErrorCode.unavailable);
      expect(service.cachedFullName, isNull);
    });

    test('3b. FirebaseException permission-denied maps to ParentProfileErrorCode.permissionDenied', () async {
      final service = ParentProfileService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        fetchServerDocOverride: (_) async => null,
        callUpsertOverride: (_) async {
          throw FirebaseException(
            plugin: 'cloud_firestore',
            code: 'permission-denied',
            message: 'App Check token is invalid',
          );
        },
      );

      final res = await service.saveProfile(fullName: 'Elena Reyes');
      expect(res.isSuccess, isFalse);
      expect(res.errorCode, ParentProfileErrorCode.permissionDenied);
      expect(
        res.errorMessage,
        'Account permission denied. Please verify your account status and try again.',
      );
      expect(service.cachedFullName, isNull);
    });

    test('3c. FirebaseException unauthenticated maps to ParentProfileErrorCode.unauthenticated', () async {
      final service = ParentProfileService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        fetchServerDocOverride: (_) async => null,
        callUpsertOverride: (_) async {
          throw FirebaseException(
            plugin: 'cloud_firestore',
            code: 'unauthenticated',
            message: 'User session expired',
          );
        },
      );

      final res = await service.saveProfile(fullName: 'Elena Reyes');
      expect(res.isSuccess, isFalse);
      expect(res.errorCode, ParentProfileErrorCode.unauthenticated);
      expect(
        res.errorMessage,
        'Authentication is required. Please check your connection and try again.',
      );
      expect(service.cachedFullName, isNull);
    });

    test('3d. FirebaseException unavailable maps to ParentProfileErrorCode.unavailable', () async {
      final service = ParentProfileService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        fetchServerDocOverride: (_) async => null,
        callUpsertOverride: (_) async {
          throw FirebaseException(
            plugin: 'cloud_firestore',
            code: 'unavailable',
            message: 'Network offline',
          );
        },
      );

      final res = await service.saveProfile(fullName: 'Elena Reyes');
      expect(res.isSuccess, isFalse);
      expect(res.errorCode, ParentProfileErrorCode.unavailable);
      expect(
        res.errorMessage,
        'Internet access is required to save your profile. Please try again.',
      );
      expect(service.cachedFullName, isNull);
    });

    test('4. Duplicate simultaneous save submissions are prevented', () async {
      final completer = Completer<Map<String, dynamic>>();
      var callCount = 0;
      final service = ParentProfileService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        fetchServerDocOverride: (_) async => null,
        callUpsertOverride: (_) {
          callCount++;
          return completer.future;
        },
      );

      final firstFuture = service.saveProfile(fullName: 'Elena Reyes');
      final secondResult = await service.saveProfile(fullName: 'Elena Reyes');
      expect(secondResult.isSuccess, isFalse);
      expect(secondResult.errorCode, ParentProfileErrorCode.inFlight);
      expect(callCount, 1);

      completer.complete({
        'parentUid': 'parent_uid_1',
        'fullName': 'Elena Reyes',
        'relationship': null,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      });
      final firstResult = await firstFuture;
      expect(firstResult.isSuccess, isTrue);
    });

    test('5. Returning Parent profile load returns server-confirmed profile', () async {
      final service = ParentProfileService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        fetchServerDocOverride: (_) async => {
          'parentUid': 'parent_uid_1',
          'fullName': 'Elena Reyes',
          'relationship': 'Guardian',
        },
        callUpsertOverride: (_) async => {},
      );

      final loadRes = await service.loadProfile();
      expect(loadRes.isServerConfirmed, isTrue);
      expect(loadRes.profile?.fullName, 'Elena Reyes');
      expect(loadRes.profile?.relationship, 'Guardian');
      expect(ParentProfileService.canProceedToConnectStudent(loadRes.profile), isTrue);
    });

    test('8. Cached-only profile on offline load does NOT unlock Connect with Your Student', () async {
      final service = ParentProfileService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        initialCachedFullName: 'Cached Parent',
        initialCachedRelationship: 'Parent',
        fetchServerDocOverride: (_) async {
          throw FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
        },
        callUpsertOverride: (_) async => {},
      );

      final loadRes = await service.loadProfile();
      expect(loadRes.isServerConfirmed, isFalse);
      expect(loadRes.isOfflineFallback, isTrue);
      expect(loadRes.profile?.fullName, 'Cached Parent');
      expect(ParentProfileService.canProceedToConnectStudent(loadRes.profile), isFalse);
    });
  });

  group('Parent App profile navigation & Settings widget tests', () {
    testWidgets('6. First-time Parent routes to Full Name screen and navigates to Connect with Your Student only after server save', (tester) async {
      var shouldFailSave = true;
      final service = ParentProfileService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        fetchServerDocOverride: (_) async => null,
        callUpsertOverride: (payload) async {
          if (shouldFailSave) {
            throw FirebaseFunctionsException(code: 'unavailable', message: 'Offline');
          }
          return {
            'parentUid': 'parent_uid_1',
            'fullName': payload['fullName'],
            'relationship': payload['relationship'],
            'updatedAt': DateTime.now().millisecondsSinceEpoch,
          };
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ParentHomeScreen(uid: 'parent_uid_1', profileService: service),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Link Student Account'));
      await tester.pumpAndSettle();

      // Dedicated Full Name screen appears
      expect(find.byType(ParentProfileScreen), findsOneWidget);
      expect(find.text('Your Profile'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Elena Reyes');
      await tester.tap(find.text('Parent'));
      await tester.pumpAndSettle();

      // Failed save keeps user on ParentProfileScreen
      final listScrollable = find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ).first;
      await tester.scrollUntilVisible(
        find.text('Save and Continue'),
        200,
        scrollable: listScrollable,
      );
      await tester.tap(find.text('Save and Continue'));
      await tester.pumpAndSettle();
      expect(find.byType(ParentProfileScreen), findsOneWidget);
      expect(find.byType(LinkStudentScreen), findsNothing);

      // Successful save navigates to Connect with Your Student
      shouldFailSave = false;
      await tester.scrollUntilVisible(
        find.text('Save and Continue'),
        200,
        scrollable: listScrollable,
      );
      await tester.tap(find.text('Save and Continue'));
      await tester.pumpAndSettle();
      expect(find.byType(LinkStudentScreen), findsOneWidget);
      expect(find.text('Connect with your student'), findsOneWidget);
      expect(find.text('Elena Reyes'), findsOneWidget);
    });

    testWidgets('7. Returning Parent with confirmed profile skips Full Name screen and opens Connect with Your Student directly', (tester) async {
      final service = ParentProfileService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        fetchServerDocOverride: (_) async => {
          'parentUid': 'parent_uid_1',
          'fullName': 'Elena Reyes',
          'relationship': 'Parent',
        },
        callUpsertOverride: (_) async => {},
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ParentHomeScreen(uid: 'parent_uid_1', profileService: service),
        ),
      );
      await tester.pumpAndSettle();

      // Home header displays saved Parent name
      expect(find.text('Elena Reyes'), findsOneWidget);

      await tester.tap(find.text('Link Student Account'));
      await tester.pumpAndSettle();

      // Skipped ParentProfileScreen and went directly to LinkStudentScreen
      expect(find.byType(ParentProfileScreen), findsNothing);
      expect(find.byType(LinkStudentScreen), findsOneWidget);
      expect(find.text('Connect with your student'), findsOneWidget);
    });

    testWidgets('9, 10, 11, 12. Settings Edit Profile edits name & relationship, retains confirmed profile on failure, and preserves settings & UID', (tester) async {
      var shouldFail = false;
      var savedName = 'Elena Reyes';
      String? savedRel = 'Parent';

      final service = ParentProfileService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        fetchServerDocOverride: (_) async => {
          'parentUid': 'parent_uid_1',
          'fullName': savedName,
          'relationship': savedRel,
        },
        callUpsertOverride: (payload) async {
          if (shouldFail) {
            throw FirebaseFunctionsException(code: 'unavailable', message: 'Offline');
          }
          savedName = payload['fullName'] as String;
          savedRel = payload['relationship'] as String?;
          return {
            'parentUid': 'parent_uid_1',
            'fullName': savedName,
            'relationship': savedRel,
            'updatedAt': DateTime.now().millisecondsSinceEpoch,
          };
        },
      );

      final linkingService = ParentLinkingService.forTesting(
        resolveUidOverride: () async => 'parent_uid_1',
        watchLinksOverride: (_) => Stream.value(
          ParentLinksSnapshot(
            links: [
              ParentAccountLinkRecord(
                pairId: 'pair_1',
                studentUid: 'student_1',
                parentUid: 'parent_uid_1',
                status: ParentLinkStatus.active,
                attemptId: 'att_1',
              ),
            ],
          ),
        ),
        watchStudentsOverride: (_) => Stream.value(
          const LinkedStudentsSnapshot(
            students: [
              LinkedStudentProfile(
                studentUid: 'student_1',
                fullName: 'Juan Dela Cruz',
                campus: 'PUP Santa Maria',
                activeParentUids: ['parent_uid_1'],
              ),
            ],
          ),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ParentHomeScreen(
            uid: 'parent_uid_1',
            profileService: service,
            linkingService: linkingService,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Profile & Settings'));
      await tester.pumpAndSettle();

      expect(find.text('Elena Reyes'), findsOneWidget);
      expect(find.text('Development UID'), findsOneWidget);
      expect(find.text('parent_uid_1'), findsOneWidget);

      // Failed edit retains last confirmed profile
      shouldFail = true;
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Unsaved Name');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(find.text('Edit Profile'), findsOneWidget); // stays open with error
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Elena Reyes'), findsOneWidget); // retained!

      // Successful edit updates name & relationship to Guardian
      shouldFail = false;
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Elena R. Santos');
      await tester.tap(find.widgetWithText(ChoiceChip, 'Guardian'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();

      expect(find.text('Elena R. Santos'), findsOneWidget);
      expect(find.text('Guardian • Anonymous app session'), findsOneWidget);
      // UID preserved & linked student intact
      expect(find.text('parent_uid_1'), findsOneWidget);
      expect(find.text('Juan Dela Cruz'), findsOneWidget);

      // Back to Home -> Home header also updated
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Elena R. Santos'), findsOneWidget);
    });
  });
}
