import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parent_app/models/parent_demo_data.dart';
import 'package:parent_app/screens/emergency_details_screen.dart';
import 'package:parent_app/screens/emergency_screen.dart';
import 'package:parent_app/screens/parent_home_screen.dart';
import 'package:parent_app/services/parent_emergency_lifecycle_service.dart';
import 'package:parent_app/services/parent_linking_service.dart';
import 'package:parent_app/services/parent_profile_service.dart';
import 'package:parent_app/services/parent_student_data_service.dart';
import 'package:parent_app/widgets/ui_helpers.dart';

ParentProfileService _confirmedProfileService() {
  return ParentProfileService.forTesting(
    resolveUidOverride: () async => 'parent-1',
    fetchServerDocOverride: (_) async => {
      'parentUid': 'parent-1',
      'fullName': 'Maria Parent',
      'relationship': 'Parent',
    },
    callUpsertOverride: (payload) async => {
      'parentUid': 'parent-1',
      'fullName': payload['fullName'],
      'relationship': payload['relationship'],
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
    },
  );
}

ParentAccountLinkRecord _activeLink(String pairId, String studentUid) {
  return ParentAccountLinkRecord(
    pairId: pairId,
    studentUid: studentUid,
    parentUid: 'parent-1',
    status: ParentLinkStatus.active,
    attemptId: 'att-$studentUid',
    approvedAt: DateTime(2026, 12, 7, 4, 0),
  );
}

LinkedStudentProfile _studentProfile(String uid, String name) {
  return LinkedStudentProfile(
    studentUid: uid,
    fullName: name,
    campus: 'PUP Santa Maria',
    activeParentUids: const ['parent-1'],
  );
}

RawFirestoreDoc _caseDoc({
  required String caseId,
  required String eventId,
  required String studentUid,
  String status = 'new',
  bool tripLockRequired = true,
  DateTime? triggeredAt,
  DateTime? seenAt,
  DateTime? acknowledgedAt,
  DateTime? resolvedAt,
}) {
  final base = triggeredAt ?? DateTime(2026, 12, 7, 5, 0);
  return RawFirestoreDoc(
    id: caseId,
    data: <String, dynamic>{
      'eventId': eventId,
      'studentUid': studentUid,
      'tripId': 'trip-1',
      'emergencyType': 'SOS',
      'triggeredAt': Timestamp.fromDate(base),
      'status': status,
      'tripLockRequired': tripLockRequired,
      'createdAt': Timestamp.fromDate(base),
      'updatedAt': Timestamp.fromDate(base),
      'latitude': 14.8172,
      'longitude': 120.9565,
      if (seenAt != null) 'seenAt': Timestamp.fromDate(seenAt),
      if (acknowledgedAt != null)
        'acknowledgedAt': Timestamp.fromDate(acknowledgedAt),
      if (resolvedAt != null) 'resolvedAt': Timestamp.fromDate(resolvedAt),
    },
  );
}

RawFirestoreDoc _eventDoc({
  required String id,
  required String userId,
  DateTime? triggeredAt,
}) {
  final base = triggeredAt ?? DateTime(2026, 12, 7, 5, 0);
  return RawFirestoreDoc(
    id: id,
    data: <String, dynamic>{
      'userId': userId,
      'installationId': 'inst-1',
      'deviceId': 'dev-1',
      'tripId': 'trip-1',
      'emergencyType': 'SOS',
      'triggeredAt': Timestamp.fromDate(base),
      'status': 'active',
      'latitude': 14.8172,
      'longitude': 120.9565,
    },
  );
}

Map<String, dynamic> _receipt({
  required String caseId,
  required String eventId,
  required String studentUid,
  required String status,
  int activeCount = 1,
}) => <String, dynamic>{
  'caseId': caseId,
  'eventId': eventId,
  'studentUid': studentUid,
  'status': status,
  'tripLockRequired': true,
  'activeEmergencyCaseCount': activeCount,
  'updatedAt': DateTime(2026, 12, 7, 5, 5).millisecondsSinceEpoch,
};

ParentEmergencyCaseRecord _caseRecord({
  String caseId = 'case_doc_1',
  String eventId = 'evt_raw_1',
  String studentUid = 'student-1',
  ParentEmergencyCaseStatus status = ParentEmergencyCaseStatus.newCase,
  String rawStatus = 'new',
  DateTime? seenAt,
  DateTime? acknowledgedAt,
  DateTime? resolvedAt,
}) {
  final base = DateTime(2026, 12, 7, 5, 0);
  return ParentEmergencyCaseRecord(
    caseId: caseId,
    eventId: eventId,
    studentUid: studentUid,
    tripId: 'trip-1',
    rawEmergencyType: 'SOS',
    emergencyType: StudentEmergencyType.sos,
    triggeredAt: base,
    rawStatus: rawStatus,
    status: status,
    tripLockRequired: true,
    createdAt: base,
    updatedAt: base,
    location: const StudentLocationCoordinates(
      latitude: 14.8172,
      longitude: 120.9565,
    ),
    seenAt: seenAt,
    acknowledgedAt: acknowledgedAt,
    resolvedAt: resolvedAt,
  );
}

StudentEmergencyRecord _eventRecord({
  String id = 'evt_raw_1',
  String userId = 'student-1',
}) {
  return StudentEmergencyRecord(
    id: id,
    userId: userId,
    tripId: 'trip-1',
    rawEmergencyType: 'SOS',
    emergencyType: StudentEmergencyType.sos,
    triggeredAt: DateTime(2026, 12, 7, 5, 0),
    rawStatus: 'active',
    location: const StudentLocationCoordinates(
      latitude: 14.8172,
      longitude: 120.9565,
    ),
  );
}

void _setTallViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  group('EmergencyDetailsScreen.live lifecycle progression & dialogs', () {
    testWidgets(
      'full sequential flow (new -> seen -> acknowledged -> resolved) with dialogs, no optimistic updates, and read-only resolved state',
      (tester) async {
        _setTallViewport(tester);
        final calls = <(String, Map<String, dynamic>)>[];
        final lifecycleService = ParentEmergencyLifecycleService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          callFunctionOverride: (name, payload) async {
            calls.add((name, Map<String, dynamic>.from(payload)));
            final status = switch (name) {
              'markEmergencySeen' => 'seen',
              'acknowledgeEmergencyCase' => 'acknowledged',
              'resolveEmergencyCase' => 'resolved',
              _ => 'unknown',
            };
            return _receipt(
              caseId: payload['caseId'] as String,
              eventId: 'evt_raw_1',
              studentUid: 'student-1',
              status: status,
              activeCount: status == 'resolved' ? 0 : 1,
            );
          },
        );

        final initialCase = _caseRecord(
          caseId: 'case_doc_99',
          eventId: 'evt_raw_1',
          status: ParentEmergencyCaseStatus.newCase,
          rawStatus: 'new',
        );
        final notifier =
            ValueNotifier<StudentDataSnapshot<ParentEmergencyCaseRecord>?>(
              StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
                studentUid: 'student-1',
                items: [initialCase],
                isFromCache: false,
              ),
            );
        addTearDown(notifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: EmergencyDetailsScreen.live(
              liveRecord: _eventRecord(id: 'evt_raw_1'),
              studentName: 'Juan Dela Cruz',
              school: 'PUP Santa Maria',
              liveCaseRecord: initialCase,
              liveCasesListenable: notifier,
              lifecycleService: lifecycleService,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Fix B Verification: Automatic Mark as Seen executes on screen load for new cases.
        expect(calls.length, 1);
        expect(calls.last.$1, 'markEmergencySeen');
        expect(calls.last.$2, {'caseId': 'case_doc_99'});

        // Trigger widget rebuild and verify NO duplicate markEmergencySeen call is made.
        await tester.pump();
        expect(calls.length, 1);

        // Backend stream emits 'seen'.
        final seenCase = _caseRecord(
          caseId: 'case_doc_99',
          eventId: 'evt_raw_1',
          status: ParentEmergencyCaseStatus.seen,
          rawStatus: 'seen',
          seenAt: DateTime(2026, 12, 7, 5, 1),
        );
        notifier.value = StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
          studentUid: 'student-1',
          items: [seenCase],
          isFromCache: false,
        );
        await tester.pump();

        // 2. Status SEEN -> only Acknowledge Emergency is visible.
        expect(find.text('SEEN'), findsOneWidget);
        expect(find.text('Acknowledge Emergency'), findsOneWidget);
        expect(find.text('Mark as Seen'), findsNothing);
        expect(find.text('Resolve Emergency'), findsNothing);

        // Tap Acknowledge -> Cancel makes zero calls.
        await tester.tap(find.text('Acknowledge Emergency'));
        await tester.pumpAndSettle();
        expect(find.text('Acknowledge Emergency?'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(calls.length, 1);

        // Tap Acknowledge -> Yes, Acknowledge invokes acknowledgeEmergencyCase.
        await tester.tap(find.text('Acknowledge Emergency'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Yes, Acknowledge'));
        await tester.pumpAndSettle();
        expect(calls.length, 2);
        expect(calls.last.$1, 'acknowledgeEmergencyCase');
        expect(calls.last.$2, {'caseId': 'case_doc_99'});

        // Still SEEN until stream confirms 'acknowledged'.
        expect(find.text('SEEN'), findsOneWidget);

        // Backend stream emits 'acknowledged'.
        final ackCase = _caseRecord(
          caseId: 'case_doc_99',
          eventId: 'evt_raw_1',
          status: ParentEmergencyCaseStatus.acknowledged,
          rawStatus: 'acknowledged',
          seenAt: DateTime(2026, 12, 7, 5, 1),
          acknowledgedAt: DateTime(2026, 12, 7, 5, 2),
        );
        notifier.value = StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
          studentUid: 'student-1',
          items: [ackCase],
          isFromCache: false,
        );
        await tester.pump();

        // 3. Status ACKNOWLEDGED -> only Resolve Emergency is visible.
        expect(find.text('ACKNOWLEDGED'), findsOneWidget);
        expect(find.text('Resolve Emergency'), findsOneWidget);
        expect(find.text('Mark as Seen'), findsNothing);
        expect(find.text('Acknowledge Emergency'), findsNothing);

        // Tap Resolve -> Cancel makes zero calls.
        await tester.tap(find.text('Resolve Emergency'));
        await tester.pumpAndSettle();
        expect(find.text('Resolve Emergency?'), findsOneWidget);
        expect(find.textContaining('Student trip lock'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(calls.length, 2);

        // Tap Resolve -> Yes, Resolve Emergency invokes resolveEmergencyCase.
        await tester.tap(find.text('Resolve Emergency'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Yes, Resolve Emergency'));
        await tester.pumpAndSettle();
        expect(calls.length, 3);
        expect(calls.last.$1, 'resolveEmergencyCase');
        expect(calls.last.$2, {'caseId': 'case_doc_99'});

        // Backend stream emits 'resolved'.
        final resolvedCase = _caseRecord(
          caseId: 'case_doc_99',
          eventId: 'evt_raw_1',
          status: ParentEmergencyCaseStatus.resolved,
          rawStatus: 'resolved',
          seenAt: DateTime(2026, 12, 7, 5, 1),
          acknowledgedAt: DateTime(2026, 12, 7, 5, 2),
          resolvedAt: DateTime(2026, 12, 7, 5, 5),
        );
        notifier.value = StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
          studentUid: 'student-1',
          items: [resolvedCase],
          isFromCache: false,
        );
        await tester.pump();

        // 4. Status RESOLVED -> visible, read-only, zero action buttons.
        expect(find.text('RESOLVED'), findsOneWidget);
        expect(find.text('This emergency has been resolved.'), findsOneWidget);
        expect(find.text('Mark as Seen'), findsNothing);
        expect(find.text('Acknowledge Emergency'), findsNothing);
        expect(find.text('Resolve Emergency'), findsNothing);
      },
    );

    testWidgets('unknown status renders safely read-only with no action buttons', (
      tester,
    ) async {
      _setTallViewport(tester);
      final unknownCase = _caseRecord(
        status: ParentEmergencyCaseStatus.unknown,
        rawStatus: 'future_status_v2',
      );
      final lifecycleService = ParentEmergencyLifecycleService.forTesting(
        resolveUidOverride: () async => 'parent-1',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: EmergencyDetailsScreen.live(
            liveRecord: _eventRecord(),
            studentName: 'Juan Dela Cruz',
            school: 'PUP Santa Maria',
            liveCaseRecord: unknownCase,
            lifecycleService: lifecycleService,
          ),
        ),
      );
      await tester.pump();

      expect(find.text('UNKNOWN'), findsOneWidget);
      expect(find.textContaining('future_status_v2'), findsOneWidget);
      expect(find.text('Mark as Seen'), findsNothing);
      expect(find.text('Acknowledge Emergency'), findsNothing);
      expect(find.text('Resolve Emergency'), findsNothing);
    });

    testWidgets(
      'callable failure does not advance status, restores button, allows manual retry, and blocks duplicate manual taps while in flight',
      (tester) async {
        _setTallViewport(tester);
        final manualRetryCompleter = Completer<Object?>();
        var totalCalls = 0;

        final lifecycleService = ParentEmergencyLifecycleService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          callFunctionOverride: (_, _) {
            totalCalls++;
            // First call is Fix B automatic markEmergencySeen -> fails transiently.
            if (totalCalls == 1) {
              return Future<Object?>.error(
                FirebaseFunctionsException(
                  code: 'unavailable',
                  message: 'Network unavailable.',
                ),
              );
            }
            // Second call is the manual retry -> stays in flight for double-tap test.
            return manualRetryCompleter.future;
          },
        );

        final initialCase = _caseRecord(
          caseId: 'case_err_1',
          status: ParentEmergencyCaseStatus.newCase,
          rawStatus: 'new',
        );
        final notifier =
            ValueNotifier<StudentDataSnapshot<ParentEmergencyCaseRecord>?>(
              StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
                studentUid: 'student-1',
                items: [initialCase],
                isFromCache: false,
              ),
            );
        addTearDown(notifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: EmergencyDetailsScreen.live(
              liveRecord: _eventRecord(),
              studentName: 'Juan Dela Cruz',
              school: 'PUP Santa Maria',
              liveCaseRecord: initialCase,
              liveCasesListenable: notifier,
              lifecycleService: lifecycleService,
            ),
          ),
        );
        // Automatic markEmergencySeen runs and fails -> status stays NEW and manual retry is available.
        await tester.pumpAndSettle();
        expect(totalCalls, 1);
        expect(find.text('NEW'), findsOneWidget);
        expect(find.text('Mark as Seen'), findsOneWidget);

        // Rapid manual double-tap sends only 1 retry request (totalCalls == 2).
        await tester.tap(find.byKey(const ValueKey('mark-emergency-seen-button')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('mark-emergency-seen-button')));
        await tester.pump();
        expect(totalCalls, 2);
        expect(find.text('Updating...'), findsOneWidget);

        // Backend rejects manual retry -> error SnackBar shown, status stays NEW, button restored.
        manualRetryCompleter.completeError(
          FirebaseFunctionsException(
            code: 'unavailable',
            message: 'Network unavailable.',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('NEW'), findsOneWidget);
        expect(find.text('Mark as Seen'), findsOneWidget);
        expect(find.textContaining('Unable to reach LisKo servers'), findsOneWidget);
      },
    );

    testWidgets(
      'permission-denied stream state disables actions and triggers revocation callback on callable denial',
      (tester) async {
        _setTallViewport(tester);
        var revocationCalls = 0;
        final lifecycleService = ParentEmergencyLifecycleService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          callFunctionOverride: (_, _) async {
            throw FirebaseFunctionsException(
              code: 'permission-denied',
              message: 'Only an active linked parent can mark this emergency as seen.',
            );
          },
        );

        final initialCase = _caseRecord(
          caseId: 'case_revoked_1',
          status: ParentEmergencyCaseStatus.newCase,
          rawStatus: 'new',
        );
        final notifier =
            ValueNotifier<StudentDataSnapshot<ParentEmergencyCaseRecord>?>(
              StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
                studentUid: 'student-1',
                items: [initialCase],
                isFromCache: false,
              ),
            );
        addTearDown(notifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: EmergencyDetailsScreen.live(
              liveRecord: _eventRecord(),
              studentName: 'Juan Dela Cruz',
              school: 'PUP Santa Maria',
              liveCaseRecord: initialCase,
              liveCasesListenable: notifier,
              lifecycleService: lifecycleService,
              onPermissionDeniedRevocation: () => revocationCalls++,
            ),
          ),
        );
        // Automatic markEmergencySeen fires once and triggers revocation callback.
        await tester.pumpAndSettle();
        expect(revocationCalls, 1);

        // While stream is still loaded, manual retry remains available.
        final retryButton = tester.widget<AppActionButton>(
          find.byKey(const ValueKey('mark-emergency-seen-button')),
        );
        expect(retryButton.onPressed, isNotNull);
        await tester.tap(find.byKey(const ValueKey('mark-emergency-seen-button')));
        await tester.pumpAndSettle();
        expect(revocationCalls, 2);

        // Stream permission-denied disables the action button.
        notifier.value = StudentDataSnapshot<ParentEmergencyCaseRecord>.error(
          studentUid: 'student-1',
          errorCode: StudentDataErrorCode.permissionDenied,
          errorMessage: 'Access to this student’s emergency cases is no longer authorized.',
        );
        await tester.pump();

        expect(
          find.textContaining('no longer authorized'),
          findsOneWidget,
        );
        final button = tester.widget<AppActionButton>(
          find.byKey(const ValueKey('mark-emergency-seen-button')),
        );
        expect(button.onPressed, isNull);
        await tester.tap(find.byKey(const ValueKey('mark-emergency-seen-button')));
        await tester.pump();
        expect(revocationCalls, 2);
      },
    );

    testWidgets(
      'auto mark-as-seen fires once on open and does not duplicate on rebuilds or repeated stream emissions',
      (tester) async {
        _setTallViewport(tester);
        final calls = <String>[];
        final lifecycleService = ParentEmergencyLifecycleService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          callFunctionOverride: (name, payload) async {
            calls.add('$name:${payload['caseId']}');
            return _receipt(
              caseId: payload['caseId'] as String,
              eventId: 'evt_raw_1',
              studentUid: 'student-1',
              status: 'seen',
            );
          },
        );

        final initialCase = _caseRecord(
          caseId: 'case_auto_once_1',
          status: ParentEmergencyCaseStatus.newCase,
          rawStatus: 'new',
        );
        final notifier =
            ValueNotifier<StudentDataSnapshot<ParentEmergencyCaseRecord>?>(
              StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
                studentUid: 'student-1',
                items: [initialCase],
                isFromCache: false,
              ),
            );
        addTearDown(notifier.dispose);

        Widget buildScreen(String school) => MaterialApp(
          home: EmergencyDetailsScreen.live(
            liveRecord: _eventRecord(),
            studentName: 'Juan Dela Cruz',
            school: school,
            liveCaseRecord: initialCase,
            liveCasesListenable: notifier,
            lifecycleService: lifecycleService,
          ),
        );

        await tester.pumpWidget(buildScreen('PUP Santa Maria'));
        await tester.pumpAndSettle();
        expect(calls, ['markEmergencySeen:case_auto_once_1']);

        // Trigger widget rebuild via didUpdateWidget and repeated stream emissions.
        await tester.pumpWidget(buildScreen('PUP Santa Maria Updated'));
        await tester.pump();
        notifier.value = StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
          studentUid: 'student-1',
          items: [initialCase],
          isFromCache: false,
        );
        await tester.pumpAndSettle();
        expect(calls, ['markEmergencySeen:case_auto_once_1']);
      },
    );

    testWidgets(
      'auto mark-as-seen does not fire for seen, acknowledged, resolved, or unknown cases',
      (tester) async {
        _setTallViewport(tester);
        final calls = <String>[];
        final lifecycleService = ParentEmergencyLifecycleService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          callFunctionOverride: (name, payload) async {
            calls.add('$name:${payload['caseId']}');
            return _receipt(
              caseId: payload['caseId'] as String,
              eventId: 'evt_raw_1',
              studentUid: 'student-1',
              status: 'seen',
            );
          },
        );

        final casesToTest = <(ParentEmergencyCaseStatus, String)>[
          (ParentEmergencyCaseStatus.seen, 'seen'),
          (ParentEmergencyCaseStatus.acknowledged, 'acknowledged'),
          (ParentEmergencyCaseStatus.resolved, 'resolved'),
          (ParentEmergencyCaseStatus.unknown, 'future_status'),
        ];

        for (final (status, rawStatus) in casesToTest) {
          final record = _caseRecord(
            caseId: 'case_no_auto_$rawStatus',
            status: status,
            rawStatus: rawStatus,
          );
          final notifier =
              ValueNotifier<StudentDataSnapshot<ParentEmergencyCaseRecord>?>(
                StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
                  studentUid: 'student-1',
                  items: [record],
                  isFromCache: false,
                ),
              );
          addTearDown(notifier.dispose);

          await tester.pumpWidget(
            MaterialApp(
              home: EmergencyDetailsScreen.live(
                key: ValueKey('details_$rawStatus'),
                liveRecord: _eventRecord(),
                studentName: 'Juan Dela Cruz',
                school: 'PUP Santa Maria',
                liveCaseRecord: record,
                liveCasesListenable: notifier,
                lifecycleService: lifecycleService,
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        expect(calls, isEmpty);
      },
    );

    testWidgets(
      'auto mark-as-seen does not fire while stream is loading or permission-denied, and fires once when loaded',
      (tester) async {
        _setTallViewport(tester);
        final calls = <String>[];
        final lifecycleService = ParentEmergencyLifecycleService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          callFunctionOverride: (name, payload) async {
            calls.add('$name:${payload['caseId']}');
            return _receipt(
              caseId: payload['caseId'] as String,
              eventId: 'evt_raw_1',
              studentUid: 'student-1',
              status: 'seen',
            );
          },
        );

        final initialCase = _caseRecord(
          caseId: 'case_gated_stream_1',
          status: ParentEmergencyCaseStatus.newCase,
          rawStatus: 'new',
        );
        final notifier =
            ValueNotifier<StudentDataSnapshot<ParentEmergencyCaseRecord>?>(
              StudentDataSnapshot<ParentEmergencyCaseRecord>.loading(
                studentUid: 'student-1',
              ),
            );
        addTearDown(notifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: EmergencyDetailsScreen.live(
              liveRecord: _eventRecord(),
              studentName: 'Juan Dela Cruz',
              school: 'PUP Santa Maria',
              liveCaseRecord: initialCase,
              liveCasesListenable: notifier,
              lifecycleService: lifecycleService,
            ),
          ),
        );
        await tester.pump();
        expect(calls, isEmpty);

        // Permission-denied error stream must also suppress auto mark-as-seen.
        notifier.value = StudentDataSnapshot<ParentEmergencyCaseRecord>.error(
          studentUid: 'student-1',
          errorCode: StudentDataErrorCode.permissionDenied,
          errorMessage: 'Access denied.',
        );
        await tester.pump();
        expect(calls, isEmpty);

        // Transitioning to a loaded snapshot with the new case triggers auto mark-as-seen once.
        notifier.value = StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
          studentUid: 'student-1',
          items: [initialCase],
          isFromCache: false,
        );
        await tester.pumpAndSettle();
        expect(calls, ['markEmergencySeen:case_gated_stream_1']);
      },
    );

    testWidgets('unmapped legacy event stays read-only with no lifecycle buttons', (
      tester,
    ) async {
      _setTallViewport(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: EmergencyDetailsScreen.live(
            liveRecord: _eventRecord(id: 'evt_legacy_1'),
            studentName: 'Juan Dela Cruz',
            school: 'PUP Santa Maria',
          ),
        ),
      );
      await tester.pump();

      expect(find.text('ACTIVE'), findsOneWidget);
      expect(find.textContaining('read-only'), findsOneWidget);
      expect(find.text('Mark as Seen'), findsNothing);
      expect(find.text('Acknowledge Emergency'), findsNothing);
      expect(find.text('Resolve Emergency'), findsNothing);
    });

    testWidgets('existing demo constructor remains unchanged', (tester) async {
      _setTallViewport(tester);
      final demoEmergency = EmergencyRecord(
        id: 'demo-1',
        type: 'SOS Alert',
        studentName: 'Demo Student',
        triggeredAt: DateTime(2026, 12, 7, 5, 0),
        location: 'Campus Gate',
        status: EmergencyStatus.seen,
        isDemo: true,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: EmergencyDetailsScreen(
            emergency: demoEmergency,
            school: 'PUP Santa Maria',
            course: 'BSIT',
            onEmergencyChanged: (_) {},
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Pending'), findsOneWidget);
      expect(find.text('Quick Response'), findsOneWidget);
      expect(find.text('Acknowledge Emergency'), findsOneWidget);
    });
  });

  group('EmergencyScreen & ParentHomeScreen lifecycle integration', () {
    testWidgets(
      'event-before-case asynchronous arrival shows one card with zero duplicates',
      (tester) async {
        final eventsSnapshot =
            StudentDataSnapshot<StudentEmergencyRecord>.loaded(
              studentUid: 'student-1',
              items: [_eventRecord(id: 'evt_async_1')],
              isFromCache: false,
            );
        final emptyCasesSnapshot =
            StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
              studentUid: 'student-1',
              items: const [],
              isFromCache: false,
            );

        // 1. Before case arrives: renders 1 legacy/pending event card.
        await tester.pumpWidget(
          MaterialApp(
            home: EmergencyScreen(
              emergencies: const [],
              onOpenEmergency: (_) {},
              studentName: 'Juan Dela Cruz',
              liveEmergenciesSnapshot: eventsSnapshot,
              liveEmergencyCasesSnapshot: emptyCasesSnapshot,
              isStudentLinked: true,
            ),
          ),
        );
        await tester.pump();

        expect(find.text('SOS Emergency Alert'), findsOneWidget);
        expect(find.text('ACTIVE'), findsOneWidget);

        // 2. Matching case arrives (caseId != eventId, linked via eventId):
        //    renders 1 authoritative case card and removes duplicate event card.
        final matchedCasesSnapshot =
            StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
              studentUid: 'student-1',
              items: [
                _caseRecord(
                  caseId: 'case_async_99',
                  eventId: 'evt_async_1',
                  status: ParentEmergencyCaseStatus.newCase,
                  rawStatus: 'new',
                ),
              ],
              isFromCache: false,
            );

        await tester.pumpWidget(
          MaterialApp(
            home: EmergencyScreen(
              emergencies: const [],
              onOpenEmergency: (_) {},
              studentName: 'Juan Dela Cruz',
              liveEmergenciesSnapshot: eventsSnapshot,
              liveEmergencyCasesSnapshot: matchedCasesSnapshot,
              isStudentLinked: true,
            ),
          ),
        );
        await tester.pump();

        expect(find.text('SOS Emergency Alert'), findsOneWidget);
        expect(find.text('NEW'), findsOneWidget);
        expect(find.text('ACTIVE'), findsNothing);
      },
    );

    testWidgets(
      'ParentHomeScreen maps event taps via eventId to exact caseId and cancels previous case stream on student switch',
      (tester) async {
        tester.view.physicalSize = const Size(900, 1800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        var studentACasesCancelled = false;
        final casesControllerA = StreamController<RawFirestoreQuerySnapshot>(
          onCancel: () => studentACasesCancelled = true,
        );
        final casesControllerB = StreamController<RawFirestoreQuerySnapshot>();
        final eventsControllerA = StreamController<RawFirestoreQuerySnapshot>();
        final eventsControllerB = StreamController<RawFirestoreQuerySnapshot>();
        final tripsControllerA = StreamController<RawFirestoreQuerySnapshot>();
        final tripsControllerB = StreamController<RawFirestoreQuerySnapshot>();

        addTearDown(() async {
          await casesControllerA.close();
          await casesControllerB.close();
          await eventsControllerA.close();
          await eventsControllerB.close();
          await tripsControllerA.close();
          await tripsControllerB.close();
        });

        final linking = ParentLinkingService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          watchLinksOverride: (_) => Stream.value(
            ParentLinksSnapshot(
              links: [
                _activeLink('pair-a', 'student-A'),
                _activeLink('pair-b', 'student-B'),
              ],
            ),
          ),
          watchStudentsOverride: (_) => Stream.value(
            LinkedStudentsSnapshot(
              students: [
                _studentProfile('student-A', 'Alice Student'),
                _studentProfile('student-B', 'Bob Student'),
              ],
            ),
          ),
        );

        final studentData = ParentStudentDataService.forTesting(
          watchQueryOverride: (spec) {
            if (spec.collection == 'trips') {
              return spec.studentUid == 'student-A'
                  ? tripsControllerA.stream
                  : tripsControllerB.stream;
            }
            return spec.studentUid == 'student-A'
                ? eventsControllerA.stream
                : eventsControllerB.stream;
          },
        );

        final calledCaseIds = <String>[];
        final lifecycle = ParentEmergencyLifecycleService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          watchQueryOverride: (spec) => spec.studentUid == 'student-A'
              ? casesControllerA.stream
              : casesControllerB.stream,
          callFunctionOverride: (name, payload) async {
            calledCaseIds.add('$name:${payload['caseId']}');
            return _receipt(
              caseId: payload['caseId'] as String,
              eventId: 'evt_a_raw',
              studentUid: 'student-A',
              status: 'seen',
            );
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ParentHomeScreen(
              uid: 'parent-1',
              profileService: _confirmedProfileService(),
              linkingService: linking,
              studentDataService: studentData,
              emergencyLifecycleService: lifecycle,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Emit Student A event + matching case with DISTINCT caseId vs eventId.
        tripsControllerA.add(
          const RawFirestoreQuerySnapshot(docs: [], isFromCache: false),
        );
        eventsControllerA.add(
          RawFirestoreQuerySnapshot(
            isFromCache: false,
            docs: [_eventDoc(id: 'evt_a_raw', userId: 'student-A')],
          ),
        );
        casesControllerA.add(
          RawFirestoreQuerySnapshot(
            isFromCache: false,
            docs: [
              _caseDoc(
                caseId: 'case_a_server_id',
                eventId: 'evt_a_raw',
                studentUid: 'student-A',
                status: 'new',
              ),
            ],
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Tap the Home tab's live emergency card (which uses _openLiveEmergency(event)).
        await tester.tap(find.text('SOS Emergency Alert').first);
        await tester.pumpAndSettle();

        // Opening EmergencyDetailsScreen automatically marks mapped case_a_server_id as seen once.
        expect(calledCaseIds, ['markEmergencySeen:case_a_server_id']);

        // Navigate back to Home and switch to Student B.
        Navigator.of(
          tester.element(find.byType(EmergencyDetailsScreen)),
        ).pop();
        await tester.pumpAndSettle();

        await tester.tap(find.text('Bob Student'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Student A's case stream was cancelled immediately.
        expect(studentACasesCancelled, isTrue);

        // Emit Student B empty state -> stale Student A alert is gone.
        tripsControllerB.add(
          const RawFirestoreQuerySnapshot(docs: [], isFromCache: false),
        );
        eventsControllerB.add(
          const RawFirestoreQuerySnapshot(docs: [], isFromCache: false),
        );
        casesControllerB.add(
          const RawFirestoreQuerySnapshot(docs: [], isFromCache: false),
        );
        await tester.pump();

        expect(find.text('SOS Emergency Alert'), findsNothing);
      },
    );
  });

  group('Step C2 audit regression tests', () {
    testWidgets(
      '1. snapshot becomes null after unlink/revocation: actions remain unavailable',
      (tester) async {
        _setTallViewport(tester);
        var callCount = 0;
        final lifecycleService = ParentEmergencyLifecycleService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          callFunctionOverride: (_, _) async {
            callCount++;
            return _receipt(
              caseId: 'case_unlink_1',
              eventId: 'evt_unlink_1',
              studentUid: 'student-1',
              status: 'seen',
            );
          },
        );
        final initialCase = _caseRecord(
          caseId: 'case_unlink_1',
          eventId: 'evt_unlink_1',
          studentUid: 'student-1',
          status: ParentEmergencyCaseStatus.newCase,
          rawStatus: 'new',
        );
        final notifier =
            ValueNotifier<StudentDataSnapshot<ParentEmergencyCaseRecord>?>(
              StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
                studentUid: 'student-1',
                items: [initialCase],
                isFromCache: false,
              ),
            );
        addTearDown(notifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: EmergencyDetailsScreen.live(
              liveRecord: _eventRecord(id: 'evt_unlink_1', userId: 'student-1'),
              studentName: 'Juan Dela Cruz',
              school: 'PUP Santa Maria',
              liveCaseRecord: initialCase,
              liveCasesListenable: notifier,
              lifecycleService: lifecycleService,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Mark as Seen'), findsOneWidget);
        expect(callCount, 1);

        // Simulate unlink/revocation clearing the notifier to null.
        notifier.value = null;
        await tester.pump();

        expect(find.text('Mark as Seen'), findsNothing);
        expect(find.text('Acknowledge Emergency'), findsNothing);
        expect(find.text('Resolve Emergency'), findsNothing);
        expect(
          find.text(
            'This emergency case is no longer available for status updates.',
          ),
          findsOneWidget,
        );
        expect(callCount, 1);
      },
    );

    testWidgets(
      '2. snapshot belongs to another Student: actions remain unavailable',
      (tester) async {
        _setTallViewport(tester);
        final lifecycleService = ParentEmergencyLifecycleService.forTesting(
          resolveUidOverride: () async => 'parent-1',
        );
        final initialCase = _caseRecord(
          caseId: 'case_shared_id',
          eventId: 'evt_shared',
          studentUid: 'student-A',
          status: ParentEmergencyCaseStatus.newCase,
          rawStatus: 'new',
        );
        final notifier =
            ValueNotifier<StudentDataSnapshot<ParentEmergencyCaseRecord>?>(
              StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
                studentUid: 'student-A',
                items: [initialCase],
                isFromCache: false,
              ),
            );
        addTearDown(notifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: EmergencyDetailsScreen.live(
              liveRecord: _eventRecord(id: 'evt_shared', userId: 'student-A'),
              studentName: 'Alice Student',
              school: 'PUP Santa Maria',
              liveCaseRecord: initialCase,
              liveCasesListenable: notifier,
              lifecycleService: lifecycleService,
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Mark as Seen'), findsOneWidget);

        // Snapshot switches to student-B (even with same caseId/eventId).
        notifier.value = StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
          studentUid: 'student-B',
          items: [
            _caseRecord(
              caseId: 'case_shared_id',
              eventId: 'evt_shared',
              studentUid: 'student-B',
              status: ParentEmergencyCaseStatus.newCase,
              rawStatus: 'new',
            ),
          ],
          isFromCache: false,
        );
        await tester.pump();

        expect(find.text('Mark as Seen'), findsNothing);
        expect(find.text('Acknowledge Emergency'), findsNothing);
        expect(find.text('Resolve Emergency'), findsNothing);
        expect(
          find.text(
            'This emergency case is no longer available for status updates.',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      '3. NEW -> SEEN then stream emits error: status remains SEEN and actions disabled',
      (tester) async {
        _setTallViewport(tester);
        final lifecycleService = ParentEmergencyLifecycleService.forTesting(
          resolveUidOverride: () async => 'parent-1',
        );
        final initialCase = _caseRecord(
          caseId: 'case_err_retain',
          studentUid: 'student-1',
          status: ParentEmergencyCaseStatus.newCase,
          rawStatus: 'new',
        );
        final notifier =
            ValueNotifier<StudentDataSnapshot<ParentEmergencyCaseRecord>?>(
              StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
                studentUid: 'student-1',
                items: [initialCase],
                isFromCache: false,
              ),
            );
        addTearDown(notifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: EmergencyDetailsScreen.live(
              liveRecord: _eventRecord(userId: 'student-1'),
              studentName: 'Juan Dela Cruz',
              school: 'PUP Santa Maria',
              liveCaseRecord: initialCase,
              liveCasesListenable: notifier,
              lifecycleService: lifecycleService,
            ),
          ),
        );
        await tester.pump();
        expect(find.text('NEW'), findsOneWidget);

        // Stream confirms progression to SEEN.
        notifier.value = StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
          studentUid: 'student-1',
          items: [
            _caseRecord(
              caseId: 'case_err_retain',
              studentUid: 'student-1',
              status: ParentEmergencyCaseStatus.seen,
              rawStatus: 'seen',
              seenAt: DateTime(2026, 12, 7, 5, 1),
            ),
          ],
          isFromCache: false,
        );
        await tester.pump();
        expect(find.text('SEEN'), findsOneWidget);
        expect(find.text('Acknowledge Emergency'), findsOneWidget);

        // Stream emits transient error for same student -> status stays SEEN, button disabled.
        notifier.value = StudentDataSnapshot<ParentEmergencyCaseRecord>.error(
          studentUid: 'student-1',
          errorCode: StudentDataErrorCode.unavailable,
          errorMessage: 'Temporary network interruption.',
        );
        await tester.pump();

        expect(find.text('SEEN'), findsOneWidget);
        expect(find.text('NEW'), findsNothing);
        expect(find.text('Temporary network interruption.'), findsOneWidget);
        final button = tester.widget<AppActionButton>(
          find.byKey(const ValueKey('acknowledge-emergency-button')),
        );
        expect(button.onPressed, isNull);
      },
    );

    testWidgets(
      '4. NEW -> SEEN then stream enters loading: status remains SEEN and actions disabled',
      (tester) async {
        _setTallViewport(tester);
        final lifecycleService = ParentEmergencyLifecycleService.forTesting(
          resolveUidOverride: () async => 'parent-1',
        );
        final initialCase = _caseRecord(
          caseId: 'case_load_retain',
          studentUid: 'student-1',
          status: ParentEmergencyCaseStatus.newCase,
          rawStatus: 'new',
        );
        final notifier =
            ValueNotifier<StudentDataSnapshot<ParentEmergencyCaseRecord>?>(
              StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
                studentUid: 'student-1',
                items: [initialCase],
                isFromCache: false,
              ),
            );
        addTearDown(notifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: EmergencyDetailsScreen.live(
              liveRecord: _eventRecord(userId: 'student-1'),
              studentName: 'Juan Dela Cruz',
              school: 'PUP Santa Maria',
              liveCaseRecord: initialCase,
              liveCasesListenable: notifier,
              lifecycleService: lifecycleService,
            ),
          ),
        );
        await tester.pump();

        // Stream confirms progression to SEEN.
        notifier.value = StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
          studentUid: 'student-1',
          items: [
            _caseRecord(
              caseId: 'case_load_retain',
              studentUid: 'student-1',
              status: ParentEmergencyCaseStatus.seen,
              rawStatus: 'seen',
              seenAt: DateTime(2026, 12, 7, 5, 1),
            ),
          ],
          isFromCache: false,
        );
        await tester.pump();
        expect(find.text('SEEN'), findsOneWidget);

        // Stream enters loading -> status stays SEEN, button disabled.
        notifier.value =
            StudentDataSnapshot<ParentEmergencyCaseRecord>.loading(
              studentUid: 'student-1',
            );
        await tester.pump();

        expect(find.text('SEEN'), findsOneWidget);
        expect(find.text('NEW'), findsNothing);
        final button = tester.widget<AppActionButton>(
          find.byKey(const ValueKey('acknowledge-emergency-button')),
        );
        expect(button.onPressed, isNull);
      },
    );

    testWidgets(
      '5. stale Student A stream emission after switching to Student B cannot become actionable',
      (tester) async {
        tester.view.physicalSize = const Size(900, 1800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final casesControllerA =
            StreamController<RawFirestoreQuerySnapshot>.broadcast();
        final casesControllerB =
            StreamController<RawFirestoreQuerySnapshot>.broadcast();
        final eventsControllerA =
            StreamController<RawFirestoreQuerySnapshot>.broadcast();
        final eventsControllerB =
            StreamController<RawFirestoreQuerySnapshot>.broadcast();
        final tripsControllerA =
            StreamController<RawFirestoreQuerySnapshot>.broadcast();
        final tripsControllerB =
            StreamController<RawFirestoreQuerySnapshot>.broadcast();

        addTearDown(() async {
          await casesControllerA.close();
          await casesControllerB.close();
          await eventsControllerA.close();
          await eventsControllerB.close();
          await tripsControllerA.close();
          await tripsControllerB.close();
        });

        final linking = ParentLinkingService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          watchLinksOverride: (_) => Stream.value(
            ParentLinksSnapshot(
              links: [
                _activeLink('pair-a', 'student-A'),
                _activeLink('pair-b', 'student-B'),
              ],
            ),
          ),
          watchStudentsOverride: (_) => Stream.value(
            LinkedStudentsSnapshot(
              students: [
                _studentProfile('student-A', 'Alice Student'),
                _studentProfile('student-B', 'Bob Student'),
              ],
            ),
          ),
        );

        final studentData = ParentStudentDataService.forTesting(
          watchQueryOverride: (spec) {
            if (spec.collection == 'trips') {
              return spec.studentUid == 'student-A'
                  ? tripsControllerA.stream
                  : tripsControllerB.stream;
            }
            return spec.studentUid == 'student-A'
                ? eventsControllerA.stream
                : eventsControllerB.stream;
          },
        );

        final lifecycle = ParentEmergencyLifecycleService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          watchQueryOverride: (spec) => spec.studentUid == 'student-A'
              ? casesControllerA.stream
              : casesControllerB.stream,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ParentHomeScreen(
              uid: 'parent-1',
              profileService: _confirmedProfileService(),
              linkingService: linking,
              studentDataService: studentData,
              emergencyLifecycleService: lifecycle,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Switch from Student A to Student B.
        await tester.tap(find.text('Bob Student'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Emit Student B empty state.
        tripsControllerB.add(
          const RawFirestoreQuerySnapshot(docs: [], isFromCache: false),
        );
        eventsControllerB.add(
          const RawFirestoreQuerySnapshot(docs: [], isFromCache: false),
        );
        casesControllerB.add(
          const RawFirestoreQuerySnapshot(docs: [], isFromCache: false),
        );
        await tester.pump();

        // Late stale emission arrives on Student A's broadcast streams.
        eventsControllerA.add(
          RawFirestoreQuerySnapshot(
            isFromCache: false,
            docs: [_eventDoc(id: 'evt_stale_a', userId: 'student-A')],
          ),
        );
        casesControllerA.add(
          RawFirestoreQuerySnapshot(
            isFromCache: false,
            docs: [
              _caseDoc(
                caseId: 'case_stale_a',
                eventId: 'evt_stale_a',
                studentUid: 'student-A',
                status: 'new',
              ),
            ],
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Student A's stale alert must NOT appear or become actionable.
        expect(find.text('SOS Emergency Alert'), findsNothing);
        expect(find.text('Mark as Seen'), findsNothing);
      },
    );

    testWidgets(
      '6. permission denial/unlink while callable is in flight leaves no stale action enabled after completion',
      (tester) async {
        _setTallViewport(tester);
        final completer = Completer<Object?>();
        var revocationCalls = 0;
        final lifecycleService = ParentEmergencyLifecycleService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          callFunctionOverride: (_, _) => completer.future,
        );
        final initialCase = _caseRecord(
          caseId: 'case_inflight_revoke',
          studentUid: 'student-1',
          status: ParentEmergencyCaseStatus.newCase,
          rawStatus: 'new',
        );
        final notifier =
            ValueNotifier<StudentDataSnapshot<ParentEmergencyCaseRecord>?>(
              StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
                studentUid: 'student-1',
                items: [initialCase],
                isFromCache: false,
              ),
            );
        addTearDown(notifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: EmergencyDetailsScreen.live(
              liveRecord: _eventRecord(userId: 'student-1'),
              studentName: 'Juan Dela Cruz',
              school: 'PUP Santa Maria',
              liveCaseRecord: initialCase,
              liveCasesListenable: notifier,
              lifecycleService: lifecycleService,
              onPermissionDeniedRevocation: () => revocationCalls++,
            ),
          ),
        );
        await tester.pump();

        // Start callable.
        await tester.tap(find.byKey(const ValueKey('mark-emergency-seen-button')));
        await tester.pump();
        expect(find.text('Updating...'), findsOneWidget);

        // While callable is in flight, Student is unlinked -> notifier becomes null.
        notifier.value = null;
        await tester.pump();

        // Callable completes with permission-denied.
        completer.completeError(
          FirebaseFunctionsException(
            code: 'permission-denied',
            message: 'Access revoked.',
          ),
        );
        await tester.pumpAndSettle();

        expect(revocationCalls, 1);
        expect(find.text('Mark as Seen'), findsNothing);
        expect(find.byKey(const ValueKey('mark-emergency-seen-button')), findsNothing);
        expect(
          find.text(
            'This emergency case is no longer available for status updates.',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      '7. multiple cases with overlapping eventIds across different Students do not mis-deduplicate',
      (tester) async {
        // Student B's event shares the exact same eventId string as Student A's case.
        final eventsSnapshot =
            StudentDataSnapshot<StudentEmergencyRecord>.loaded(
              studentUid: 'student-B',
              items: [
                _eventRecord(id: 'evt_overlap_1', userId: 'student-B'),
              ],
              isFromCache: false,
            );
        final casesSnapshot =
            StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
              studentUid: 'student-A',
              items: [
                _caseRecord(
                  caseId: 'case_a_overlap',
                  eventId: 'evt_overlap_1',
                  studentUid: 'student-A',
                  status: ParentEmergencyCaseStatus.newCase,
                  rawStatus: 'new',
                ),
              ],
              isFromCache: false,
            );

        await tester.pumpWidget(
          MaterialApp(
            home: EmergencyScreen(
              emergencies: const [],
              onOpenEmergency: (_) {},
              studentName: 'Bob Student',
              liveEmergenciesSnapshot: eventsSnapshot,
              liveEmergencyCasesSnapshot: casesSnapshot,
              isStudentLinked: true,
            ),
          ),
        );
        await tester.pump();

        // Both cards remain distinct because (student-A, evt_overlap_1) != (student-B, evt_overlap_1).
        expect(find.text('NEW'), findsOneWidget);
        expect(find.text('ACTIVE'), findsOneWidget);
      },
    );

    testWidgets(
      '8. callable succeeds before stream emits updated status: UI does not optimistically advance',
      (tester) async {
        _setTallViewport(tester);
        var callCount = 0;
        final lifecycleService = ParentEmergencyLifecycleService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          callFunctionOverride: (name, payload) async {
            callCount++;
            return _receipt(
              caseId: payload['caseId'] as String,
              eventId: 'evt_lag_1',
              studentUid: 'student-1',
              status: 'seen',
            );
          },
        );
        final initialCase = _caseRecord(
          caseId: 'case_lag_1',
          eventId: 'evt_lag_1',
          studentUid: 'student-1',
          status: ParentEmergencyCaseStatus.newCase,
          rawStatus: 'new',
        );
        final notifier =
            ValueNotifier<StudentDataSnapshot<ParentEmergencyCaseRecord>?>(
              StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
                studentUid: 'student-1',
                items: [initialCase],
                isFromCache: false,
              ),
            );
        addTearDown(notifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: EmergencyDetailsScreen.live(
              liveRecord: _eventRecord(id: 'evt_lag_1', userId: 'student-1'),
              studentName: 'Juan Dela Cruz',
              school: 'PUP Santa Maria',
              liveCaseRecord: initialCase,
              liveCasesListenable: notifier,
              lifecycleService: lifecycleService,
            ),
          ),
        );
        // Automatic markEmergencySeen succeeds immediately, but stream has NOT yet emitted 'seen'.
        await tester.pumpAndSettle();

        expect(callCount, 1);
        expect(find.text('Emergency marked as seen.'), findsOneWidget);
        // Must NOT optimistically advance to SEEN or show Acknowledge Emergency.
        expect(find.text('NEW'), findsOneWidget);
        expect(find.text('SEEN'), findsNothing);
        expect(find.text('Acknowledge Emergency'), findsNothing);
      },
    );

    testWidgets(
      '9. state changes while confirmation dialog is open: confirming sends zero callable requests',
      (tester) async {
        _setTallViewport(tester);
        var callCount = 0;
        final lifecycleService = ParentEmergencyLifecycleService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          callFunctionOverride: (_, _) async {
            callCount++;
            return _receipt(
              caseId: 'case_dialog_race',
              eventId: 'evt_dialog_race',
              studentUid: 'student-1',
              status: 'acknowledged',
            );
          },
        );
        final seenCase = _caseRecord(
          caseId: 'case_dialog_race',
          eventId: 'evt_dialog_race',
          studentUid: 'student-1',
          status: ParentEmergencyCaseStatus.seen,
          rawStatus: 'seen',
        );
        final notifier =
            ValueNotifier<StudentDataSnapshot<ParentEmergencyCaseRecord>?>(
              StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
                studentUid: 'student-1',
                items: [seenCase],
                isFromCache: false,
              ),
            );
        addTearDown(notifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: EmergencyDetailsScreen.live(
              liveRecord: _eventRecord(
                id: 'evt_dialog_race',
                userId: 'student-1',
              ),
              studentName: 'Juan Dela Cruz',
              school: 'PUP Santa Maria',
              liveCaseRecord: seenCase,
              liveCasesListenable: notifier,
              lifecycleService: lifecycleService,
            ),
          ),
        );
        await tester.pump();

        // Open Acknowledge confirmation dialog.
        await tester.tap(
          find.byKey(const ValueKey('acknowledge-emergency-button')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Acknowledge Emergency?'), findsOneWidget);

        // While dialog is open, another parent resolves the case on the backend.
        notifier.value = StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
          studentUid: 'student-1',
          items: [
            _caseRecord(
              caseId: 'case_dialog_race',
              eventId: 'evt_dialog_race',
              studentUid: 'student-1',
              status: ParentEmergencyCaseStatus.resolved,
              rawStatus: 'resolved',
              resolvedAt: DateTime(2026, 12, 7, 5, 5),
            ),
          ],
          isFromCache: false,
        );
        await tester.pump();

        // User confirms the stale dialog -> zero callable requests sent.
        await tester.tap(find.text('Yes, Acknowledge'));
        await tester.pumpAndSettle();

        expect(callCount, 0);
        expect(
          find.textContaining('No update was sent.'),
          findsOneWidget,
        );
      },
    );
  });
}
