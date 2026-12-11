import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parent_app/models/parent_demo_data.dart';
import 'package:parent_app/screens/emergency_details_screen.dart';
import 'package:parent_app/services/parent_emergency_lifecycle_service.dart';
import 'package:parent_app/services/parent_quick_response_service.dart';
import 'package:parent_app/services/parent_student_data_service.dart';
import 'package:parent_app/widgets/ui_helpers.dart';

void _setTallViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

StudentEmergencyRecord _eventRecord({
  String id = 'evt_qr_1',
  String userId = 'student-1',
}) {
  return StudentEmergencyRecord(
    id: id,
    userId: userId,
    tripId: 'trip-1',
    rawEmergencyType: 'SOS',
    emergencyType: StudentEmergencyType.sos,
    triggeredAt: DateTime(2026, 12, 7, 7, 0),
    rawStatus: 'active',
    location: const StudentLocationCoordinates(
      latitude: 14.8195,
      longitude: 120.9583,
    ),
  );
}

ParentEmergencyCaseRecord _caseRecord({
  String caseId = 'evt_qr_1',
  String eventId = 'evt_qr_1',
  String studentUid = 'student-1',
  ParentEmergencyCaseStatus status = ParentEmergencyCaseStatus.seen,
  String rawStatus = 'seen',
}) {
  final ts = DateTime(2026, 12, 7, 7, 0);
  return ParentEmergencyCaseRecord(
    caseId: caseId,
    eventId: eventId,
    studentUid: studentUid,
    tripId: 'trip-1',
    rawEmergencyType: 'SOS',
    emergencyType: StudentEmergencyType.sos,
    triggeredAt: ts,
    rawStatus: rawStatus,
    status: status,
    tripLockRequired: true,
    createdAt: ts,
    updatedAt: ts,
    location: const StudentLocationCoordinates(
      latitude: 14.8195,
      longitude: 120.9583,
    ),
  );
}

Map<String, dynamic> _validReceipt({
  required String caseId,
  required String clientRequestId,
  String studentUid = 'student-1',
  String parentUid = 'parent-1',
  String messageType = 'preset',
  String? presetKey = 'coming_to_help',
  String body = 'I am coming to help.',
  String outcome = 'created',
}) {
  return <String, dynamic>{
    'responseId': 'resp_$clientRequestId',
    'caseId': caseId,
    'eventId': caseId,
    'studentUid': studentUid,
    'parentUid': parentUid,
    'parentNameSnapshot': 'Maria Santos',
    'messageType': messageType,
    'presetKey': presetKey,
    'body': body,
    'clientRequestId': clientRequestId,
    'createdAt': DateTime(2026, 12, 7, 7, 5).millisecondsSinceEpoch,
    'outcome': outcome,
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ParentQuickResponseService', () {
    test(
      '1. sends canonical preset request with exact callable name, region us-central1, allowed keys, and no ownership fields',
      () async {
        expect(ParentQuickResponseService.functionsRegion, 'us-central1');
        String? calledName;
        Map<String, dynamic>? calledPayload;

        final service = ParentQuickResponseService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          callFunctionOverride: (name, payload) async {
            calledName = name;
            calledPayload = Map<String, dynamic>.from(payload);
            return _validReceipt(
              caseId: payload['caseId'] as String,
              clientRequestId: payload['clientRequestId'] as String,
              presetKey: 'coming_to_help',
              body: 'I am coming to help.',
            );
          },
        );

        final reqId = ParentQuickResponseService.generateClientRequestId();
        final result = await service.sendPresetResponse(
          caseId: 'evt_case_1',
          preset: ParentQuickResponsePreset.comingToHelp,
          clientRequestId: reqId,
        );

        expect(result.isSuccess, isTrue);
        expect(calledName, 'sendEmergencyQuickResponse');
        expect(calledPayload!.keys.toSet(), {
          'caseId',
          'messageType',
          'presetKey',
          'clientRequestId',
        });
        expect(calledPayload!.containsKey('parentUid'), isFalse);
        expect(calledPayload!.containsKey('studentUid'), isFalse);
        expect(calledPayload!.containsKey('eventId'), isFalse);
        expect(calledPayload!.containsKey('parentNameSnapshot'), isFalse);
        expect(calledPayload!['presetKey'], 'coming_to_help');
        expect(result.receipt!.body, 'I am coming to help.');
        expect(result.receipt!.parentNameSnapshot, 'Maria Santos');
      },
    );

    test(
      '2. normalizes newlines/tabs in custom messages, enforces 280-char boundary without truncation, and rejects control chars',
      () async {
        Map<String, dynamic>? lastPayload;
        final service = ParentQuickResponseService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          callFunctionOverride: (name, payload) async {
            lastPayload = Map<String, dynamic>.from(payload);
            return _validReceipt(
              caseId: payload['caseId'] as String,
              clientRequestId: payload['clientRequestId'] as String,
              messageType: 'custom',
              presetKey: null,
              body: payload['body'] as String,
            );
          },
        );

        // Newlines and tabs normalized to single space.
        final normRes = await service.sendCustomResponse(
          caseId: 'evt_1',
          body: '  Stay inside\n\r\tnear the guard.  ',
          clientRequestId: 'req_custom_0001',
        );
        expect(normRes.isSuccess, isTrue);
        expect(lastPayload!.keys.toSet(), {
          'caseId',
          'messageType',
          'body',
          'clientRequestId',
        });
        expect(lastPayload!['body'], 'Stay inside near the guard.');

        // Exact 280 chars allowed.
        final exact280 = 'A' * 280;
        final res280 = await service.sendCustomResponse(
          caseId: 'evt_1',
          body: exact280,
          clientRequestId: 'req_custom_0280',
        );
        expect(res280.isSuccess, isTrue);
        expect(lastPayload!['body'], exact280);

        // 281 chars rejected locally (NOT silently truncated).
        final res281 = await service.sendCustomResponse(
          caseId: 'evt_1',
          body: 'B' * 281,
          clientRequestId: 'req_custom_0281',
        );
        expect(res281.isSuccess, isFalse);
        expect(res281.errorCode, ParentQuickResponseErrorCode.invalidArgument);

        // Unsupported control character rejected locally.
        final resCtrl = await service.sendCustomResponse(
          caseId: 'evt_1',
          body: 'Bad\u0000null',
          clientRequestId: 'req_custom_ctrl',
        );
        expect(resCtrl.isSuccess, isFalse);
        expect(resCtrl.errorCode, ParentQuickResponseErrorCode.invalidArgument);
      },
    );

    test(
      '3. rejects unauthenticated caller, blocks concurrent duplicate sends, and releases guard in finally',
      () async {
        // Missing authentication.
        final unauthService = ParentQuickResponseService.forTesting(
          resolveUidOverride: () async => null,
        );
        final unauthRes = await unauthService.sendPresetResponse(
          caseId: 'evt_1',
          preset: ParentQuickResponsePreset.seenSos,
          clientRequestId: 'req_unauth_0001',
        );
        expect(unauthRes.isSuccess, isFalse);
        expect(
          unauthRes.errorCode,
          ParentQuickResponseErrorCode.unauthenticated,
        );

        // Concurrent duplicate send guard.
        final completer = Completer<Object?>();
        var callCount = 0;
        final service = ParentQuickResponseService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          callFunctionOverride: (_, _) {
            callCount++;
            return completer.future;
          },
        );

        final firstFuture = service.sendPresetResponse(
          caseId: 'evt_1',
          preset: ParentQuickResponsePreset.seenSos,
          clientRequestId: 'req_conc_0001',
        );
        await Future<void>.delayed(Duration.zero);
        expect(service.isSendInFlight('evt_1'), isTrue);

        final duplicateRes = await service.sendPresetResponse(
          caseId: 'evt_1',
          preset: ParentQuickResponsePreset.seenSos,
          clientRequestId: 'req_conc_0001',
        );
        expect(duplicateRes.isSuccess, isFalse);
        expect(duplicateRes.errorCode, ParentQuickResponseErrorCode.inFlight);
        expect(callCount, 1);

        completer.complete(
          _validReceipt(
            caseId: 'evt_1',
            clientRequestId: 'req_conc_0001',
            presetKey: 'seen_sos',
            body: 'I have seen your SOS.',
          ),
        );
        final firstRes = await firstFuture;
        expect(firstRes.isSuccess, isTrue);
        expect(service.isSendInFlight('evt_1'), isFalse);
      },
    );

    test(
      '4. validates backend receipts strictly and maps Firebase errors, timeouts, and rate limits',
      () async {
        // Malformed / mismatched receipt rejected.
        final badReceiptService = ParentQuickResponseService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          callFunctionOverride: (_, _) async => _validReceipt(
            caseId: 'wrong_case_id',
            clientRequestId: 'req_bad_0001',
            presetKey: 'seen_sos',
            body: 'I have seen your SOS.',
          ),
        );
        final badRes = await badReceiptService.sendPresetResponse(
          caseId: 'evt_1',
          preset: ParentQuickResponsePreset.seenSos,
          clientRequestId: 'req_bad_0001',
        );
        expect(badRes.isSuccess, isFalse);
        expect(
          badRes.errorCode,
          ParentQuickResponseErrorCode.malformedResponse,
        );

        // Idempotent already_recorded accepted.
        final idempService = ParentQuickResponseService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          callFunctionOverride: (_, payload) async => _validReceipt(
            caseId: payload['caseId'] as String,
            clientRequestId: payload['clientRequestId'] as String,
            presetKey: 'seen_sos',
            body: 'I have seen your SOS.',
            outcome: 'already_recorded',
          ),
        );
        final idempRes = await idempService.sendPresetResponse(
          caseId: 'evt_1',
          preset: ParentQuickResponsePreset.seenSos,
          clientRequestId: 'req_idemp_0001',
        );
        expect(idempRes.isSuccess, isTrue);
        expect(idempRes.receipt!.isAlreadyRecorded, isTrue);

        // Error mapping across Firebase codes.
        final cases = <(String, ParentQuickResponseErrorCode)>[
          (
            'resource-exhausted',
            ParentQuickResponseErrorCode.resourceExhausted,
          ),
          ('permission-denied', ParentQuickResponseErrorCode.permissionDenied),
          (
            'failed-precondition',
            ParentQuickResponseErrorCode.failedPrecondition,
          ),
          ('unavailable', ParentQuickResponseErrorCode.unavailable),
          ('deadline-exceeded', ParentQuickResponseErrorCode.timeout),
          ('already-exists', ParentQuickResponseErrorCode.alreadyExists),
          ('not-found', ParentQuickResponseErrorCode.notFound),
        ];

        for (final (firebaseCode, expectedCode) in cases) {
          final errService = ParentQuickResponseService.forTesting(
            resolveUidOverride: () async => 'parent-1',
            callFunctionOverride: (_, _) async {
              throw FirebaseFunctionsException(
                code: firebaseCode,
                message: 'Backend $firebaseCode',
              );
            },
          );
          final res = await errService.sendPresetResponse(
            caseId: 'evt_1',
            preset: ParentQuickResponsePreset.seenSos,
            clientRequestId: 'req_err_0001',
          );
          expect(res.isSuccess, isFalse);
          expect(res.errorCode, expectedCode);
        }

        // Local TimeoutException mapped cleanly.
        final timeoutService = ParentQuickResponseService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          callFunctionOverride: (_, _) => Completer<Object?>().future,
        );
        final timeoutRes = await timeoutService.sendPresetResponse(
          caseId: 'evt_1',
          preset: ParentQuickResponsePreset.seenSos,
          clientRequestId: 'req_timeout_01',
          timeout: const Duration(milliseconds: 20),
        );
        expect(timeoutRes.isSuccess, isFalse);
        expect(timeoutRes.errorCode, ParentQuickResponseErrorCode.timeout);
        expect(timeoutRes.wasTimeout, isTrue);
      },
    );

    test(
      '9. Direct Firestore: successful preset & custom send writes allowed keys only, fetches studentUid/eventId/parentName, and returns created receipt',
      () async {
        final docs = <String, Map<String, dynamic>>{
          'emergency_cases/case_df_1': {
            'studentUid': 'student_abc_1',
            'eventId': 'event_xyz_1',
          },
          'parents/parent-1': {'fullName': 'Pedro Santos'},
        };

        Map<String, dynamic>? writtenData;
        String? writtenPath;

        final service = ParentQuickResponseService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          getDocOverride: (col, docId) async {
            if (col == 'responses') {
              return docs[docId];
            }
            return docs['$col/$docId'];
          },
          setDocOverride: (path, data) async {
            writtenPath = path;
            writtenData = Map<String, dynamic>.from(data);
            docs['responses/$path'] = writtenData!;
          },
        );

        final reqId = 'req_df_preset_01';
        final res = await service.sendPresetResponse(
          caseId: 'case_df_1',
          preset: ParentQuickResponsePreset.comingToHelp,
          clientRequestId: reqId,
        );

        expect(res.isSuccess, isTrue);
        expect(res.receipt!.outcome, ParentQuickResponseOutcome.created);
        expect(res.receipt!.studentUid, 'student_abc_1');
        expect(res.receipt!.eventId, 'event_xyz_1');
        expect(res.receipt!.parentNameSnapshot, 'Pedro Santos');
        expect(writtenPath, 'emergency_cases/case_df_1/responses/$reqId');

        // Verify writeData keys strictly conform to Firestore Rules (no disallowed keys)
        expect(writtenData!.keys.toSet(), {
          'caseId',
          'parentUid',
          'body',
          'messageType',
          'presetKey',
          'createdAt',
        });
        expect(writtenData!['parentUid'], 'parent-1');
        expect(writtenData!['caseId'], 'case_df_1');
        expect(writtenData!['presetKey'], 'coming_to_help');
      },
    );

    test(
      '10. Direct Firestore: duplicate retry with same clientRequestId returns alreadyRecorded without overwriting',
      () async {
        final docs = <String, Map<String, dynamic>>{
          'emergency_cases/case_df_2': {
            'studentUid': 'student_abc_2',
            'eventId': 'event_xyz_2',
          },
          'parents/parent-1': {'fullName': 'Pedro Santos'},
          'emergency_cases/case_df_2/responses/req_df_idemp_01': {
            'caseId': 'case_df_2',
            'parentUid': 'parent-1',
            'body': 'I am coming to help.',
            'messageType': 'preset',
            'presetKey': 'coming_to_help',
            'createdAt': DateTime(2026, 12, 8, 10, 0).millisecondsSinceEpoch,
          },
        };

        var writeCalls = 0;

        final service = ParentQuickResponseService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          getDocOverride: (col, docId) async {
            if (col == 'responses') {
              return docs[docId];
            }
            return docs['$col/$docId'];
          },
          setDocOverride: (path, data) async {
            writeCalls++;
          },
        );

        final res = await service.sendPresetResponse(
          caseId: 'case_df_2',
          preset: ParentQuickResponsePreset.comingToHelp,
          clientRequestId: 'req_df_idemp_01',
        );

        expect(res.isSuccess, isTrue);
        expect(res.receipt!.isAlreadyRecorded, isTrue);
        expect(writeCalls, 0); // No overwrite
      },
    );

    test(
      '11. Direct Firestore: conflicting request ID rejects write with alreadyExists error',
      () async {
        final docs = <String, Map<String, dynamic>>{
          'emergency_cases/case_df_3': {
            'studentUid': 'student_abc_3',
            'eventId': 'event_xyz_3',
          },
          'parents/parent-1': {'fullName': 'Pedro Santos'},
          'emergency_cases/case_df_3/responses/req_df_conflict_01': {
            'caseId': 'case_df_3',
            'parentUid': 'parent-1',
            'body': 'Different message body.',
            'messageType': 'custom',
            'createdAt': DateTime(2026, 12, 8, 10, 0).millisecondsSinceEpoch,
          },
        };

        final service = ParentQuickResponseService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          getDocOverride: (col, docId) async {
            if (col == 'responses') {
              return docs[docId];
            }
            return docs['$col/$docId'];
          },
        );

        final res = await service.sendPresetResponse(
          caseId: 'case_df_3',
          preset: ParentQuickResponsePreset.seenSos,
          clientRequestId: 'req_df_conflict_01',
        );

        expect(res.isSuccess, isFalse);
        expect(res.errorCode, ParentQuickResponseErrorCode.alreadyExists);
      },
    );

    test(
      '12. Direct Firestore: missing emergency case or missing studentUid returns notFound error',
      () async {
        final service = ParentQuickResponseService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          getDocOverride: (col, docId) async => null,
        );

        final res = await service.sendPresetResponse(
          caseId: 'nonexistent_case',
          preset: ParentQuickResponsePreset.seenSos,
          clientRequestId: 'req_missing_01',
        );

        expect(res.isSuccess, isFalse);
        expect(res.errorCode, ParentQuickResponseErrorCode.notFound);
      },
    );

    test(
      '13. Direct Firestore: permission-denied on response set returns permissionDenied error',
      () async {
        final docs = <String, Map<String, dynamic>>{
          'emergency_cases/case_perm_1': {
            'studentUid': 'student_perm_1',
            'eventId': 'event_perm_1',
          },
          'parents/parent-1': {'fullName': 'Pedro Santos'},
        };

        final service = ParentQuickResponseService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          getDocOverride: (col, docId) async {
            if (col == 'responses') return docs[docId];
            return docs['$col/$docId'];
          },
          setDocOverride: (path, data) async {
            throw FirebaseException(
              plugin: 'cloud_firestore',
              code: 'permission-denied',
              message: 'Not authorized for this student.',
            );
          },
        );

        final res = await service.sendPresetResponse(
          caseId: 'case_perm_1',
          preset: ParentQuickResponsePreset.comingToHelp,
          clientRequestId: 'req_perm_01',
        );

        expect(res.isSuccess, isFalse);
        expect(res.errorCode, ParentQuickResponseErrorCode.permissionDenied);
        expect(res.isPermissionDenied, isTrue);
      },
    );
  });

  group('EmergencyDetailsScreen live Quick Response UI', () {
    testWidgets(
      '5. live preset & custom send wait for valid receipt (no optimistic success), disable button in flight, and leave lifecycle buttons unaffected',
      (tester) async {
        _setTallViewport(tester);
        final pendingSend = Completer<Object?>();
        final sentPayloads = <Map<String, dynamic>>[];

        final quickService = ParentQuickResponseService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          callFunctionOverride: (name, payload) {
            sentPayloads.add(Map<String, dynamic>.from(payload));
            if (sentPayloads.length == 1) {
              return pendingSend.future;
            }
            return Future.value(
              _validReceipt(
                caseId: payload['caseId'] as String,
                clientRequestId: payload['clientRequestId'] as String,
                messageType: 'custom',
                presetKey: null,
                body: payload['body'] as String,
              ),
            );
          },
        );
        final lifecycleService = ParentEmergencyLifecycleService.forTesting(
          resolveUidOverride: () async => 'parent-1',
        );

        final activeCase = _caseRecord(
          caseId: 'evt_live_1',
          status: ParentEmergencyCaseStatus.seen,
          rawStatus: 'seen',
        );
        final notifier =
            ValueNotifier<StudentDataSnapshot<ParentEmergencyCaseRecord>?>(
              StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
                studentUid: 'student-1',
                items: [activeCase],
                isFromCache: false,
              ),
            );
        addTearDown(notifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: EmergencyDetailsScreen.live(
              liveRecord: _eventRecord(id: 'evt_live_1'),
              studentName: 'Juan Dela Cruz',
              school: 'PUP Santa Maria',
              liveCaseRecord: activeCase,
              liveCasesListenable: notifier,
              lifecycleService: lifecycleService,
              quickResponseService: quickService,
            ),
          ),
        );
        await tester.pump();

        // Lifecycle button (Acknowledge Emergency) is present alongside Quick Response.
        expect(find.text('Acknowledge Emergency'), findsOneWidget);
        expect(find.text('Quick Response'), findsOneWidget);

        // Select preset and tap Send -> in flight, button disabled, NO optimistic confirmation.
        await tester.tap(find.text('I am coming to help.'));
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('send-quick-response-button')),
        );
        await tester.pump();

        expect(find.text('Sending...'), findsOneWidget);
        expect(
          tester
              .widget<AppActionButton>(
                find.byKey(const ValueKey('send-quick-response-button')),
              )
              .onPressed,
          isNull,
        );
        expect(
          find.byKey(const ValueKey('confirmed-quick-response-card')),
          findsNothing,
        );

        // Backend returns valid receipt -> confirmed card appears, status remains SEEN.
        pendingSend.complete(
          _validReceipt(
            caseId: 'evt_live_1',
            clientRequestId: sentPayloads.first['clientRequestId'] as String,
            presetKey: 'coming_to_help',
            body: 'I am coming to help.',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Quick response sent.'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('confirmed-quick-response-card')),
          findsOneWidget,
        );
        expect(find.text('SEEN'), findsOneWidget);
        expect(find.text('Acknowledge Emergency'), findsOneWidget);

        // Send a custom message -> generates a DIFFERENT clientRequestId and normalizes newlines.
        await tester.tap(find.text('Write a Custom Message'));
        await tester.pump();
        await tester.enterText(
          find.byKey(const ValueKey('live-custom-quick-response-field')),
          'Stay at\nthe gate.',
        );
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('send-quick-response-button')),
        );
        await tester.pumpAndSettle();

        expect(sentPayloads.length, 2);
        expect(sentPayloads[1]['messageType'], 'custom');
        expect(sentPayloads[1]['body'], 'Stay at the gate.');
        expect(
          sentPayloads[1]['clientRequestId'],
          isNot(sentPayloads[0]['clientRequestId']),
        );
      },
    );

    testWidgets(
      '6. retry after failure reuses exact clientRequestId; editing draft generates a new clientRequestId',
      (tester) async {
        _setTallViewport(tester);
        final requestIds = <String>[];
        var attempt = 0;

        final quickService = ParentQuickResponseService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          callFunctionOverride: (_, payload) async {
            attempt++;
            final reqId = payload['clientRequestId'] as String;
            requestIds.add(reqId);
            if (attempt == 1) {
              throw FirebaseFunctionsException(
                code: 'unavailable',
                message: 'Network drop',
              );
            }
            return _validReceipt(
              caseId: payload['caseId'] as String,
              clientRequestId: reqId,
              messageType: 'custom',
              presetKey: null,
              body: payload['body'] as String,
              outcome: attempt == 2 ? 'already_recorded' : 'created',
            );
          },
        );

        final activeCase = _caseRecord(caseId: 'evt_retry_1');
        final notifier =
            ValueNotifier<StudentDataSnapshot<ParentEmergencyCaseRecord>?>(
              StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
                studentUid: 'student-1',
                items: [activeCase],
                isFromCache: false,
              ),
            );
        addTearDown(notifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: EmergencyDetailsScreen.live(
              liveRecord: _eventRecord(id: 'evt_retry_1'),
              studentName: 'Juan Dela Cruz',
              school: 'PUP Santa Maria',
              liveCaseRecord: activeCase,
              liveCasesListenable: notifier,
              quickResponseService: quickService,
            ),
          ),
        );
        await tester.pump();

        await tester.tap(find.text('Write a Custom Message'));
        await tester.pump();
        await tester.enterText(
          find.byKey(const ValueKey('live-custom-quick-response-field')),
          'Calling you now.',
        );
        await tester.pump();

        // Attempt 1 fails -> draft preserved, same clientRequestId retained.
        await tester.tap(
          find.byKey(const ValueKey('send-quick-response-button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Unable to reach LisKo servers'),
          findsWidgets,
        );

        // Attempt 2 retries unchanged draft -> MUST reuse exact same clientRequestId.
        await tester.tap(
          find.byKey(const ValueKey('send-quick-response-button')),
        );
        await tester.pumpAndSettle();
        expect(requestIds.length, 2);
        expect(requestIds[1], requestIds[0]);
        expect(find.text('Quick response already recorded.'), findsOneWidget);

        // New draft -> MUST generate a brand-new clientRequestId.
        await tester.tap(find.text('Write a Custom Message'));
        await tester.pump();
        await tester.enterText(
          find.byKey(const ValueKey('live-custom-quick-response-field')),
          'On my way.',
        );
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('send-quick-response-button')),
        );
        await tester.pumpAndSettle();

        expect(requestIds.length, 3);
        expect(requestIds[2], isNot(requestIds[0]));
      },
    );

    testWidgets(
      '7. Student switch / revocation during in-flight send prevents stale UI update, triggers revocation callback, and resolved/unknown cases hide Quick Response',
      (tester) async {
        _setTallViewport(tester);
        final completer = Completer<Object?>();
        var revocationCalls = 0;

        final quickService = ParentQuickResponseService.forTesting(
          resolveUidOverride: () async => 'parent-1',
          callFunctionOverride: (_, _) => completer.future,
        );

        final activeCase = _caseRecord(
          caseId: 'evt_switch_1',
          studentUid: 'student-A',
        );
        final notifier =
            ValueNotifier<StudentDataSnapshot<ParentEmergencyCaseRecord>?>(
              StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
                studentUid: 'student-A',
                items: [activeCase],
                isFromCache: false,
              ),
            );
        addTearDown(notifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: EmergencyDetailsScreen.live(
              liveRecord: _eventRecord(id: 'evt_switch_1', userId: 'student-A'),
              studentName: 'Alice Student',
              school: 'PUP Santa Maria',
              liveCaseRecord: activeCase,
              liveCasesListenable: notifier,
              quickResponseService: quickService,
              onPermissionDeniedRevocation: () => revocationCalls++,
            ),
          ),
        );
        await tester.pump();

        await tester.tap(find.text('I have seen your SOS.'));
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('send-quick-response-button')),
        );
        await tester.pump();

        // Student switches to student-B while send is in flight.
        notifier.value = StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
          studentUid: 'student-B',
          items: const [],
          isFromCache: false,
        );
        await tester.pump();

        // Send completes with permission-denied -> revocation callback fires, no stale UI shown.
        completer.completeError(
          FirebaseFunctionsException(
            code: 'permission-denied',
            message: 'Revoked.',
          ),
        );
        await tester.pumpAndSettle();

        expect(revocationCalls, 1);
        expect(
          find.byKey(const ValueKey('confirmed-quick-response-card')),
          findsNothing,
        );
        expect(find.text('Quick Response'), findsNothing);

        // Resolved case also hides Quick Response.
        notifier.value = StudentDataSnapshot<ParentEmergencyCaseRecord>.loaded(
          studentUid: 'student-A',
          items: [
            _caseRecord(
              caseId: 'evt_switch_1',
              studentUid: 'student-A',
              status: ParentEmergencyCaseStatus.resolved,
              rawStatus: 'resolved',
            ),
          ],
          isFromCache: false,
        );
        await tester.pump();
        expect(find.text('RESOLVED'), findsOneWidget);
        expect(find.text('Quick Response'), findsNothing);
      },
    );

    testWidgets(
      '8. demo constructor remains unchanged and displays demo-only SnackBar',
      (tester) async {
        _setTallViewport(tester);
        final demoEmergency = EmergencyRecord(
          id: 'demo-1',
          type: 'SOS Alert',
          studentName: 'Demo Student',
          triggeredAt: DateTime(2026, 12, 7, 7, 0),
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

        await tester.tap(find.text('I have seen your SOS.'));
        await tester.pump();
        await tester.tap(find.text('Send Selected Message'));
        await tester.pumpAndSettle();

        expect(
          find.text('Demo only — no message was sent to the student.'),
          findsOneWidget,
        );
      },
    );
  });
}
