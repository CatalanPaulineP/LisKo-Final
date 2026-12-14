import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/screens/main_dashboard_screen.dart';
import 'package:flutter_app/screens/student_emergency_details_screen.dart';
import 'package:flutter_app/services/student_emergency_lock_service.dart';
import 'package:flutter_app/services/student_linking_service.dart';
import 'package:flutter_app/widgets/parent_connection_required_modal.dart';
import 'package:flutter_app/widgets/set_trip_timer_bottom_sheet.dart';

class _FakeLinkingService extends StudentLinkingService {
  _FakeLinkingService({required this.activeParent});

  bool activeParent;

  @override
  Future<bool> verifyActiveParentLink({
    Duration timeout = const Duration(seconds: 5),
  }) async => activeParent;

  @override
  Future<ParentLinkVerificationState> checkActiveParentLinkState({
    Duration timeout = const Duration(seconds: 5),
  }) async => activeParent
      ? ParentLinkVerificationState.activeParentConfirmed
      : ParentLinkVerificationState.noActiveParentConfirmed;
}

class _FakeEmergencyLockService extends StudentEmergencyLockService {
  _FakeEmergencyLockService({
    required this.streamController,
    this.onSelfResolve,
  });

  final StreamController<StudentEmergencyLockState> streamController;
  final Future<StudentSelfResolutionResult> Function(String caseId)?
      onSelfResolve;
  final List<String> resolvedCaseIdsCalled = [];

  @override
  Future<StudentEmergencyLockState> cachedState({String? studentUid}) async {
    return StudentEmergencyLockState.unlocked;
  }

  @override
  Stream<StudentEmergencyLockState> watchLockForCurrentUser() {
    return streamController.stream;
  }

  @override
  Future<StudentSelfResolutionResult> selfResolveEmergencyCase({
    required String caseId,
    String? studentUid,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    resolvedCaseIdsCalled.add(caseId);
    if (onSelfResolve != null) {
      return onSelfResolve!(caseId);
    }
    return StudentSelfResolutionResult.success(caseId: caseId);
  }
}

StudentEmergencyLockState _makeLockedState({
  List<EmergencyCaseView>? cases,
  List<String>? activeCaseIds,
  List<String>? activeParentUids,
  bool isAuthoritative = true,
  bool fromCache = false,
}) {
  final effectiveCases =
      cases ??
      [
        EmergencyCaseView(
          caseId: 'case_sos_1',
          status: 'new',
          emergencyType: 'SOS',
          triggeredAt: DateTime(2026, 12, 14, 18, 30),
        ),
      ];
  return evaluateStudentEmergencyLock(
    cases: effectiveCases,
    activeLockCaseIds:
        activeCaseIds ?? effectiveCases.map((c) => c.caseId).toList(),
    activeParentUids: activeParentUids,
    isAuthoritativeServerRead: isAuthoritative,
    fromCache: fromCache,
  );
}

StudentEmergencyLockState _makeResolvedState({
  String caseId = 'case_sos_1',
  List<String> activeParentUids = const [],
}) {
  return evaluateStudentEmergencyLock(
    cases: [
      EmergencyCaseView(
        caseId: caseId,
        status: 'resolved',
        emergencyType: 'SOS',
        triggeredAt: DateTime(2026, 12, 14, 18, 30),
        resolvedAt: DateTime(2026, 12, 14, 18, 35),
      ),
    ],
    activeLockCaseIds: const [],
    activeParentUids: activeParentUids,
    isAuthoritativeServerRead: true,
    fromCache: false,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'walkthrough_completed_v2': true,
      'setup_completed': true,
    });
  });

  group('UX Repair A — Parent/Guardian Connection Floating Modal', () {
    testWidgets(
      '1-6. Tapping Set Up Trip without active Parent opens floating modal (not SnackBar), navigates to existing linking flow, dismisses back to Home, and creates no emergency lock',
      (tester) async {
        final lockController =
            StreamController<StudentEmergencyLockState>.broadcast();
        addTearDown(lockController.close);

        final fakeLinking = _FakeLinkingService(activeParent: false);
        final fakeLock = _FakeEmergencyLockService(
          streamController: lockController,
        );
        var linkingScreenOpenedCount = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: HomeScreen(
              linkingService: fakeLinking,
              emergencyLockService: fakeLock,
              parentLinkingScreenBuilder: (context) {
                linkingScreenOpenedCount++;
                return Scaffold(
                  appBar: AppBar(title: const Text('Parent Account Linking')),
                  body: Center(
                    child: ElevatedButton(
                      key: const ValueKey('simulate-link-complete'),
                      onPressed: () {
                        fakeLinking.activeParent = true;
                        Navigator.of(context).pop();
                      },
                      child: const Text('Finish Linking'),
                    ),
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Tap Set Up Trip without active Parent
        await tester.tap(find.text('SET UP TRIP'));
        await tester.pumpAndSettle();

        // 1 & 2: Floating modal opens, NOT the old bottom SnackBar
        expect(find.byType(ParentConnectionRequiredDialog), findsOneWidget);
        expect(find.byType(SnackBar), findsNothing);
        // 3: Explains missing Parent connection & why it is required
        expect(
          find.text('Parent/Guardian Connection Required'),
          findsOneWidget,
        );
        expect(
          find.textContaining('do not have an active Parent or Guardian'),
          findsOneWidget,
        );
        expect(find.text('Connect Parent/Guardian'), findsOneWidget);

        // 5: Dismissing returns cleanly to Student Home without creating any lock
        await tester.tap(
          find.byKey(const ValueKey('dismiss-parent-connection-modal-button')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(ParentConnectionRequiredDialog), findsNothing);
        // 6: No emergency lock banner created
        expect(find.text('Emergency Trip Lock Active'), findsNothing);

        // Wait past HomeStartButton's 350ms real-clock debounce before tapping again
        sleep(const Duration(milliseconds: 400));
        await tester.tap(find.text('SET UP TRIP'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('connect-parent-guardian-button')),
        );
        await tester.pumpAndSettle();

        // 4: Existing linking flow opened
        expect(linkingScreenOpenedCount, 1);
        expect(find.text('Parent Account Linking'), findsOneWidget);

        // 7: After successful Parent linking and returning to Home, Set Up Trip opens scheduler
        await tester.tap(find.byKey(const ValueKey('simulate-link-complete')));
        await tester.pumpAndSettle();
        sleep(const Duration(milliseconds: 400));
        await tester.tap(find.text('SET UP TRIP'));
        await tester.pumpAndSettle();
        expect(find.byType(ParentConnectionRequiredDialog), findsNothing);
        expect(find.byType(TripSchedulerSheet), findsOneWidget);
      },
    );
  });

  group('UX Repair B — Dedicated Emergency Details Screen & Self-Resolution', () {
    testWidgets(
      '8-11. Tapping active emergency banner navigates to Emergency Details (not generic Trip Temporarily Locked modal) and back navigation preserves state',
      (tester) async {
        final lockController =
            StreamController<StudentEmergencyLockState>.broadcast();
        addTearDown(lockController.close);

        final fakeLinking = _FakeLinkingService(activeParent: false);
        final fakeLock = _FakeEmergencyLockService(
          streamController: lockController,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: HomeScreen(
              linkingService: fakeLinking,
              emergencyLockService: fakeLock,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Emit active unlinked emergency lock
        lockController.add(
          _makeLockedState(activeParentUids: const [], isAuthoritative: true),
        );
        await tester.pumpAndSettle();

        expect(find.text('Emergency Trip Lock Active'), findsOneWidget);

        // 8 & 9: Tap banner -> dedicated Emergency Details screen, NOT generic modal
        await tester.tap(find.text('Emergency Trip Lock Active'));
        await tester.pumpAndSettle();

        expect(find.byType(StudentEmergencyDetailsScreen), findsOneWidget);
        expect(find.text('Emergency Details'), findsOneWidget);
        expect(find.text('Trip Temporarily Locked'), findsNothing);

        // 10: Displays real active emergency state and required explanation
        expect(
          find.text(
            'Your emergency alert is still active. Starting a new trip is temporarily restricted until this emergency is resolved.',
          ),
          findsOneWidget,
        );
        expect(find.text('Manual SOS'), findsOneWidget);
        expect(find.text('Unresolved'), findsOneWidget);
        expect(find.text('Not connected'), findsOneWidget);
        expect(find.text("I'm Safe — Resolve SOS"), findsOneWidget);

        // 11: Back navigation returns to Home without losing emergency state
        await tester.tap(
          find.byKey(const ValueKey('emergency-details-back-button')),
        );
        await tester.pumpAndSettle();

        expect(find.byType(StudentEmergencyDetailsScreen), findsNothing);
        expect(find.text('Emergency Trip Lock Active'), findsOneWidget);
      },
    );

    testWidgets(
      '12, 15, 16, 20, 21. Unlinked eligible Student confirms self-resolution, unlocks only after authoritative update, shows resolved state with no self-resolve button, and returns to unlocked Home',
      (tester) async {
        final lockController =
            StreamController<StudentEmergencyLockState>.broadcast();
        addTearDown(lockController.close);

        final fakeLinking = _FakeLinkingService(activeParent: false);
        final fakeLock = _FakeEmergencyLockService(
          streamController: lockController,
          onSelfResolve: (caseId) async {
            lockController.add(_makeResolvedState(caseId: caseId));
            return StudentSelfResolutionResult.success(caseId: caseId);
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: HomeScreen(
              linkingService: fakeLinking,
              emergencyLockService: fakeLock,
            ),
          ),
        );
        await tester.pumpAndSettle();

        lockController.add(
          _makeLockedState(activeParentUids: const [], isAuthoritative: true),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Emergency Trip Lock Active'));
        await tester.pumpAndSettle();

        // 15: Tapping Resolve requires confirmation dialog; Cancel does not resolve
        await tester.tap(
          find.byKey(const ValueKey('emergency-details-self-resolve-button')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Confirm You Are Safe'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('cancel-self-resolve-dialog-button')),
        );
        await tester.pumpAndSettle();
        expect(fakeLock.resolvedCaseIdsCalled, isEmpty);
        expect(find.text("I'm Safe — Resolve SOS"), findsOneWidget);

        // Confirm resolution
        await tester.tap(
          find.byKey(const ValueKey('emergency-details-self-resolve-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('confirm-self-resolve-dialog-button')),
        );
        await tester.pumpAndSettle();

        // 16 & 21: Existing selfResolveEmergencyCase called, resolved state shown, button gone
        expect(fakeLock.resolvedCaseIdsCalled, ['case_sos_1']);
        expect(find.text('Emergency Resolved'), findsOneWidget);
        expect(find.text("I'm Safe — Resolve SOS"), findsNothing);
        expect(find.text('Return to Home'), findsOneWidget);

        // 20: Returning to Home keeps lock cleared and does not recreate lock
        await tester.tap(
          find.byKey(const ValueKey('emergency-details-return-home-button')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Emergency Trip Lock Active'), findsNothing);
      },
    );

    testWidgets(
      '13. Linked Student does NOT see self-resolution button and sees Parent-resolution explanation',
      (tester) async {
        final notifier = ValueNotifier<StudentEmergencyLockState>(
          _makeLockedState(
            activeParentUids: const ['parent_uid_1'],
            isAuthoritative: true,
          ),
        );
        addTearDown(notifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: StudentEmergencyDetailsScreen(
              lockStateListenable: notifier,
              onSelfResolveCase: (_) async =>
                  const StudentSelfResolutionResult.success(
                    caseId: 'case_sos_1',
                  ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text("I'm Safe — Resolve SOS"), findsNothing);
        expect(
          find.byKey(const ValueKey('emergency-details-parent-required-card')),
          findsOneWidget,
        );
        expect(find.text('Connected'), findsOneWidget);
      },
    );

    testWidgets(
      '14. Offline or unverified server state does NOT authorize self-resolution',
      (tester) async {
        final notifier = ValueNotifier<StudentEmergencyLockState>(
          _makeLockedState(
            activeParentUids: null,
            isAuthoritative: false,
            fromCache: true,
          ),
        );
        addTearDown(notifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: StudentEmergencyDetailsScreen(
              lockStateListenable: notifier,
              onSelfResolveCase: (_) async =>
                  const StudentSelfResolutionResult.success(
                    caseId: 'case_sos_1',
                  ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text("I'm Safe — Resolve SOS"), findsNothing);
        expect(
          find.byKey(const ValueKey('emergency-details-unverified-card')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      '17 & 19. Failed resolution or concurrent Parent relinking race shows error and does NOT unlock',
      (tester) async {
        final notifier = ValueNotifier<StudentEmergencyLockState>(
          _makeLockedState(activeParentUids: const [], isAuthoritative: true),
        );
        addTearDown(notifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: StudentEmergencyDetailsScreen(
              lockStateListenable: notifier,
              onSelfResolveCase: (_) async =>
                  const StudentSelfResolutionResult.failure(
                    errorCode: StudentSelfResolutionErrorCode.parentLinked,
                    errorMessage:
                        'A Parent or Guardian is now connected and must resolve this emergency.',
                  ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('emergency-details-self-resolve-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('confirm-self-resolve-dialog-button')),
        );
        await tester.pumpAndSettle();

        // Error displayed and lock remains active (never optimistically unlocked)
        expect(
          find.byKey(const ValueKey('emergency-details-error-banner')),
          findsOneWidget,
        );
        expect(
          find.textContaining('Parent or Guardian is now connected'),
          findsOneWidget,
        );
        expect(find.text('Active Emergency Alert'), findsOneWidget);
        expect(find.text('Emergency Resolved'), findsNothing);
      },
    );

    testWidgets(
      '18. Multiple unresolved cases remain locked after resolving only one case',
      (tester) async {
        final case1 = EmergencyCaseView(
          caseId: 'case_1',
          status: 'new',
          emergencyType: 'SOS',
          triggeredAt: DateTime(2026, 12, 14, 18, 0),
        );
        final case2 = EmergencyCaseView(
          caseId: 'case_2',
          status: 'new',
          emergencyType: 'TIMEOUT_ESCALATION',
          triggeredAt: DateTime(2026, 12, 14, 18, 10),
        );
        final notifier = ValueNotifier<StudentEmergencyLockState>(
          _makeLockedState(
            cases: [case1, case2],
            activeCaseIds: const ['case_1', 'case_2'],
            activeParentUids: const [],
            isAuthoritative: true,
          ),
        );
        addTearDown(notifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: StudentEmergencyDetailsScreen(
              lockStateListenable: notifier,
              onSelfResolveCase: (caseId) async {
                // Only case_1 resolves; case_2 remains active!
                notifier.value = evaluateStudentEmergencyLock(
                  cases: [
                    EmergencyCaseView(
                      caseId: 'case_1',
                      status: 'resolved',
                      resolvedAt: DateTime(2026, 12, 14, 18, 15),
                    ),
                    case2,
                  ],
                  activeLockCaseIds: const ['case_2'],
                  activeParentUids: const [],
                  isAuthoritativeServerRead: true,
                );
                return StudentSelfResolutionResult.success(caseId: caseId);
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Unresolved (2 active)'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('emergency-details-self-resolve-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('confirm-self-resolve-dialog-button')),
        );
        await tester.pumpAndSettle();

        // Still locked because case_2 remains unresolved!
        expect(find.text('Active Emergency Alert'), findsOneWidget);
        expect(find.text('Safety Check Timeout'), findsOneWidget);
        expect(find.text('Unresolved'), findsOneWidget);
        expect(find.text('Emergency Resolved'), findsNothing);
      },
    );
  });
}
