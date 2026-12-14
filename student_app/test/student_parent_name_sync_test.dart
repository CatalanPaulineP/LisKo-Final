// ==============================================================================
// LisKo — Student–Parent Profile Name Synchronization Tests
// File: test/student_parent_name_sync_test.dart
// ==============================================================================

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_app/services/student_linking_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Student–Parent Profile Name Synchronization Unit & Stream Tests', () {
    test('1. Parent latest fullName replaces copied account link name', () async {
      final service = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'student_uid_1',
        fetchParentDocOverride: (parentUid) async {
          if (parentUid == 'parent_uid_1') {
            return <String, dynamic>{
              'parentUid': 'parent_uid_1',
              'fullName': 'Updated Live Parent Name',
            };
          }
          return null;
        },
      );

      const record = AccountLinkRecord(
        pairId: 'link_student_uid_1_parent_uid_1',
        studentUid: 'student_uid_1',
        parentUid: 'parent_uid_1',
        status: AccountLinkStatus.active,
        attemptId: 'att_123',
        parentFullName: 'Stale Copied Parent Name',
      );

      final enriched = await service.enrichRecordsWithLiveNames([record]);
      expect(enriched.length, 1);
      expect(enriched.first.parentFullName, 'Updated Live Parent Name');
      expect(enriched.first.displayParentName, 'Updated Live Parent Name');
    });

    test('2. Student sees updated Parent name dynamically on refresh', () async {
      var currentParentName = 'Initial Parent Name';

      final service = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'student_uid_1',
        fetchParentDocOverride: (parentUid) async {
          return <String, dynamic>{
            'parentUid': parentUid,
            'fullName': currentParentName,
          };
        },
      );

      const record = AccountLinkRecord(
        pairId: 'link_student_uid_1_parent_uid_1',
        studentUid: 'student_uid_1',
        parentUid: 'parent_uid_1',
        status: AccountLinkStatus.active,
        attemptId: 'att_123',
        parentFullName: 'Old Copied Name',
      );

      final enriched1 = await service.enrichRecordsWithLiveNames([record]);
      expect(enriched1.first.parentFullName, 'Initial Parent Name');

      // Parent updates profile name
      currentParentName = 'Brand New Parent Name';

      final enriched2 = await service.enrichRecordsWithLiveNames([record]);
      expect(enriched2.first.parentFullName, 'Brand New Parent Name');
    });

    test('3. Multiple active Parents display their own correct names without cross-contamination', () async {
      final service = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'student_uid_1',
        fetchParentDocOverride: (parentUid) async {
          if (parentUid == 'parent_uid_1') {
            return <String, dynamic>{'fullName': 'Parent One'};
          }
          if (parentUid == 'parent_uid_2') {
            return <String, dynamic>{'fullName': 'Parent Two'};
          }
          return null;
        },
      );

      const records = [
        AccountLinkRecord(
          pairId: 'link_student_uid_1_parent_uid_1',
          studentUid: 'student_uid_1',
          parentUid: 'parent_uid_1',
          status: AccountLinkStatus.active,
          attemptId: 'att_1',
          parentFullName: 'Old Name 1',
        ),
        AccountLinkRecord(
          pairId: 'link_student_uid_1_parent_uid_2',
          studentUid: 'student_uid_1',
          parentUid: 'parent_uid_2',
          status: AccountLinkStatus.active,
          attemptId: 'att_2',
          parentFullName: 'Old Name 2',
        ),
      ];

      final enriched = await service.enrichRecordsWithLiveNames(records);
      expect(enriched.length, 2);
      expect(enriched[0].parentFullName, 'Parent One');
      expect(enriched[1].parentFullName, 'Parent Two');
    });

    test('4. Pending Parent link does not incorrectly execute active-profile resolution path', () async {
      var fetchCallCount = 0;
      final service = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'student_uid_1',
        fetchParentDocOverride: (parentUid) async {
          fetchCallCount++;
          return <String, dynamic>{'fullName': 'Should Not Be Fetched'};
        },
      );

      const record = AccountLinkRecord(
        pairId: 'link_student_uid_1_parent_uid_pending',
        studentUid: 'student_uid_1',
        parentUid: 'parent_uid_pending',
        status: AccountLinkStatus.pending,
        attemptId: 'att_pending',
        parentFullName: 'Copied Pending Name',
      );

      final enriched = await service.enrichRecordsWithLiveNames([record]);
      expect(fetchCallCount, 0); // Active resolution path skipped for pending link!
      expect(enriched.first.parentFullName, 'Copied Pending Name');
    });

    test('5. Missing Parent profile document falls back to account_links.parentFullName', () async {
      final service = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'student_uid_1',
        fetchParentDocOverride: (_) async => null, // Document missing
      );

      const record = AccountLinkRecord(
        pairId: 'link_student_uid_1_parent_uid_1',
        studentUid: 'student_uid_1',
        parentUid: 'parent_uid_1',
        status: AccountLinkStatus.active,
        attemptId: 'att_123',
        parentFullName: 'Fallback Copied Name',
      );

      final enriched = await service.enrichRecordsWithLiveNames([record]);
      expect(enriched.first.parentFullName, 'Fallback Copied Name');
    });

    test('6. Null or empty Parent fullName falls back to copied name', () async {
      final service = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'student_uid_1',
        fetchParentDocOverride: (_) async => <String, dynamic>{'fullName': '   '}, // Empty string
      );

      const record = AccountLinkRecord(
        pairId: 'link_student_uid_1_parent_uid_1',
        studentUid: 'student_uid_1',
        parentUid: 'parent_uid_1',
        status: AccountLinkStatus.active,
        attemptId: 'att_123',
        parentFullName: 'Copied Name Intact',
      );

      final enriched = await service.enrichRecordsWithLiveNames([record]);
      expect(enriched.first.parentFullName, 'Copied Name Intact');
    });

    test('7. Offline or permission/network failure does not crash screen and retains fallback', () async {
      final service = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'student_uid_1',
        fetchParentDocOverride: (_) async {
          throw Exception('Simulated Firestore permission error or network disconnect');
        },
      );

      const record = AccountLinkRecord(
        pairId: 'link_student_uid_1_parent_uid_1',
        studentUid: 'student_uid_1',
        parentUid: 'parent_uid_1',
        status: AccountLinkStatus.active,
        attemptId: 'att_123',
        parentFullName: 'Copied Name On Network Error',
      );

      final enriched = await service.enrichRecordsWithLiveNames([record]);
      expect(enriched.first.parentFullName, 'Copied Name On Network Error');
      expect(enriched.first.displayParentName, 'Copied Name On Network Error');
    });

    test('8. Reconnection retrieves latest Parent profile name after transient error', () async {
      var isNetworkError = true;

      final service = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'student_uid_1',
        fetchParentDocOverride: (_) async {
          if (isNetworkError) {
            throw Exception('Network offline');
          }
          return <String, dynamic>{'fullName': 'Reconnected Parent Name'};
        },
      );

      const record = AccountLinkRecord(
        pairId: 'link_student_uid_1_parent_uid_1',
        studentUid: 'student_uid_1',
        parentUid: 'parent_uid_1',
        status: AccountLinkStatus.active,
        attemptId: 'att_123',
        parentFullName: 'Copied Name Initial',
      );

      // Attempt 1: Offline -> returns fallback name
      final enriched1 = await service.enrichRecordsWithLiveNames([record]);
      expect(enriched1.first.parentFullName, 'Copied Name Initial');

      // Network reconnected
      isNetworkError = false;

      // Attempt 2: Online -> returns live parent name
      final enriched2 = await service.enrichRecordsWithLiveNames([record]);
      expect(enriched2.first.parentFullName, 'Reconnected Parent Name');
    });

    test('9. Removed or unlinked status stops active profile enrichment', () async {
      var fetchCallCount = 0;
      final service = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'student_uid_1',
        fetchParentDocOverride: (_) async {
          fetchCallCount++;
          return <String, dynamic>{'fullName': 'Live Name'};
        },
      );

      const recordUnlinked = AccountLinkRecord(
        pairId: 'link_student_uid_1_parent_uid_1',
        studentUid: 'student_uid_1',
        parentUid: 'parent_uid_1',
        status: AccountLinkStatus.unlinked,
        attemptId: 'att_123',
        parentFullName: 'Unlinked Parent Name',
      );

      final enriched = await service.enrichRecordsWithLiveNames([recordUnlinked]);
      expect(fetchCallCount, 0); // No fetch performed for unlinked relationship
      expect(enriched.first.parentFullName, 'Unlinked Parent Name');
    });

    test('10. AccountLinkRecord copyWith preserves all fields correctly', () {
      const original = AccountLinkRecord(
        pairId: 'link_s1_p1',
        studentUid: 's1',
        parentUid: 'p1',
        status: AccountLinkStatus.active,
        attemptId: 'att_original',
        parentFullName: 'Old Name',
        parentRelationship: 'Parent',
      );

      final updated = original.copyWith(parentFullName: 'New Name');
      expect(updated.pairId, 'link_s1_p1');
      expect(updated.studentUid, 's1');
      expect(updated.parentUid, 'p1');
      expect(updated.status, AccountLinkStatus.active);
      expect(updated.attemptId, 'att_original');
      expect(updated.parentFullName, 'New Name');
      expect(updated.parentRelationship, 'Parent');
    });

    test('11. Real-time parent profile snapshot update emits new fullName without account_links doc change', () async {
      final parentDocController = StreamController<Map<String, dynamic>?>();

      final service = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'student_uid_1',
        watchLinksOverride: (_) => Stream.value(
          const StudentLinksSnapshot(
            links: [
              AccountLinkRecord(
                pairId: 'link_student_uid_1_parent_uid_1',
                studentUid: 'student_uid_1',
                parentUid: 'parent_uid_1',
                status: AccountLinkStatus.active,
                attemptId: 'att_123',
                parentFullName: 'Initial Copied Name',
              ),
            ],
          ),
        ),
        fetchParentDocOverride: (_) async => <String, dynamic>{
          'parentUid': 'parent_uid_1',
          'fullName': 'Initial Live Name',
        },
        watchParentDocOverride: (parentUid) {
          if (parentUid == 'parent_uid_1') {
            return parentDocController.stream;
          }
          return const Stream.empty();
        },
      );

      final emittedSnapshots = <StudentLinksSnapshot>[];
      final sub = service.watchAccountLinks().listen(emittedSnapshots.add);

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(emittedSnapshots.isNotEmpty, isTrue);

      // Parent updates profile in Firestore while screen is open
      parentDocController.add(<String, dynamic>{
        'parentUid': 'parent_uid_1',
        'fullName': 'Live Updated Parent Name',
      });

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(emittedSnapshots.last.links.first.parentFullName, 'Live Updated Parent Name');

      await sub.cancel();
      await parentDocController.close();
    });

    test('12. Cancelling main account link stream cancels all active parent profile subscriptions', () async {
      var parentSubCancelled = false;
      final parentDocController = StreamController<Map<String, dynamic>?>(
        onCancel: () {
          parentSubCancelled = true;
        },
      );

      final service = StudentLinkingService.forTesting(
        resolveUidOverride: () async => 'student_uid_1',
        watchLinksOverride: (_) => Stream.value(
          const StudentLinksSnapshot(
            links: [
              AccountLinkRecord(
                pairId: 'link_student_uid_1_parent_uid_1',
                studentUid: 'student_uid_1',
                parentUid: 'parent_uid_1',
                status: AccountLinkStatus.active,
                attemptId: 'att_123',
                parentFullName: 'Initial Name',
              ),
            ],
          ),
        ),
        watchParentDocOverride: (_) => parentDocController.stream,
      );

      final sub = service.watchAccountLinks().listen((_) {});
      await Future<void>.delayed(const Duration(milliseconds: 20));

      await sub.cancel();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(parentSubCancelled, isTrue); // Parent doc subscription cleanly cancelled!
      await parentDocController.close();
    });
  });
}
