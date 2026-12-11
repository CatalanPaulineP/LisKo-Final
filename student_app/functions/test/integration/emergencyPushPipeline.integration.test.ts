import {
  callCallableFunction,
  createSyntheticUser,
  db,
  pollUntil,
  seedPendingLink,
  SyntheticAccount,
} from "./testHelpers";
import {
  ApproveLinkingRequestResponse,
  RecordEmergencyEventResponse,
} from "../../src/types";
import { COLLECTIONS, SUBCOLLECTIONS } from "../../src/config";
import { Timestamp } from "firebase-admin/firestore";
import { processEmergencyEventCreation } from "../../src/functions/onEmergencyEventCreated";
import { processPushDelivery, processPushOutbox } from "../../src/utils/pushDelivery";

jest.setTimeout(120000);

describe("E. Emergency Promotion & Push Pipeline Integration Tests", () => {
  let student: SyntheticAccount;
  let linkedParent: SyntheticAccount;
  let unlinkedParent: SyntheticAccount;
  let pairId: string;
  let attemptId: string;

  beforeAll(async () => {
    student = await createSyntheticUser("student_emg");
    linkedParent = await createSyntheticUser("parent_emg_linked");
    unlinkedParent = await createSyntheticUser("parent_emg_unlinked");

    // Link student and linkedParent via direct seed + approval
    const seed = await seedPendingLink(student.uid, linkedParent.uid);
    pairId = seed.pairId;
    attemptId = seed.attemptId;

    await callCallableFunction<ApproveLinkingRequestResponse>(
      "approveLinkingRequest",
      { pairId, attemptId },
      student.idToken
    );

    // Register FCM tokens for linkedParent and unlinkedParent
    for (const [p, role] of [
      [linkedParent, "parent"],
      [unlinkedParent, "parent"],
    ] as const) {
      const tokenHash = `token_hash_${p.uid}_123`;
      await db
        .collection(COLLECTIONS.FCM_TOKENS)
        .doc(tokenHash)
        .set({
          tokenHash,
          uid: p.uid,
          appRole: role,
          token: `fake_fcm_token_string_${p.uid}`,
          ownershipGeneration: 1,
          createdAt: Timestamp.now(),
          updatedAt: Timestamp.now(),
        });
    }
  });

  test("1. Eligible emergency event is promoted to emergency_cases and updates Student lock arrays", async () => {
    const eventId = `event_sos_${Date.now()}`;
    const nowMs = Date.now();
    const now = Timestamp.fromMillis(nowMs);

    const eventDoc = {
      eventId,
      userId: student.uid,
      tripId: `trip_${nowMs}`,
      emergencyType: "SOS",
      triggeredAt: now,
      status: "active",
      tripLockRequired: true,
      parentSnapshotAt: now,
      snapshotPolicyVersion: 1,
      snapshotProvenance: "server_recorded_online",
      notificationEligibility: "eligible",
      parentLinkSnapshots: [
        {
          pairId,
          attemptId,
          parentUid: linkedParent.uid,
        },
      ],
      promotionStatus: "pending",
      recordedAt: now,
      createdAt: now,
    };

    // Store event document
    await db
      .collection(COLLECTIONS.EMERGENCY_EVENTS)
      .doc(eventId)
      .set(eventDoc);

    // Process emergency promotion
    await processEmergencyEventCreation(eventId, eventDoc as any);

    // Verify emergency case created
    const caseSnap = await db
      .collection(COLLECTIONS.EMERGENCY_CASES)
      .doc(eventId)
      .get();
    expect(caseSnap.exists).toBe(true);
    expect(caseSnap.data()?.status).toBe("new");
    expect(caseSnap.data()?.studentUid).toBe(student.uid);

    // Verify Student lock arrays updated
    const studentSnap = await db
      .collection(COLLECTIONS.STUDENTS)
      .doc(student.uid)
      .get();
    expect(studentSnap.data()?.activeEmergencyCaseIds).toContain(eventId);
  });

  test("2. Emergency promotion creates push_outbox record ONLY for linked active Parents", async () => {
    const eventId = `event_sos_${Date.now()}`;
    const nowMs = Date.now();
    const now = Timestamp.fromMillis(nowMs);

    const eventDoc = {
      eventId,
      userId: student.uid,
      tripId: `trip_${nowMs}`,
      emergencyType: "SOS",
      triggeredAt: now,
      status: "active",
      tripLockRequired: true,
      parentSnapshotAt: now,
      snapshotPolicyVersion: 1,
      snapshotProvenance: "server_recorded_online",
      notificationEligibility: "eligible",
      parentLinkSnapshots: [
        {
          pairId,
          attemptId,
          parentUid: linkedParent.uid,
        },
      ],
      promotionStatus: "pending",
      recordedAt: now,
      createdAt: now,
    };

    await db
      .collection(COLLECTIONS.EMERGENCY_EVENTS)
      .doc(eventId)
      .set(eventDoc);

    await processEmergencyEventCreation(eventId, eventDoc as any);

    // Poll push_outbox for linked parent
    const outboxFound = await pollUntil(async () => {
      const snap = await db
        .collection(COLLECTIONS.PUSH_OUTBOX)
        .where("caseId", "==", eventId)
        .where("recipientUid", "==", linkedParent.uid)
        .get();
      return !snap.empty;
    });

    expect(outboxFound).toBe(true);

    // Verify unlinkedParent received NO push_outbox record
    const unlinkedOutboxSnap = await db
      .collection(COLLECTIONS.PUSH_OUTBOX)
      .where("caseId", "==", eventId)
      .where("recipientUid", "==", unlinkedParent.uid)
      .get();
    expect(unlinkedOutboxSnap.empty).toBe(true);
  });

  test("3. processPushOutbox creates delivery records and processPushDelivery suppresses FCM in emulator mode", async () => {
    const responseId = `outbox_resp_${Date.now()}`;
    const caseId = `case_${Date.now()}`;
    const eventId = `event_${Date.now()}`;
    const tokenHash = `token_hash_${linkedParent.uid}_123`;
    const now = Timestamp.now();

    // Create open emergency case document so processPushDelivery validates the active case
    await db
      .collection(COLLECTIONS.EMERGENCY_CASES)
      .doc(caseId)
      .set({
        eventId,
        studentUid: student.uid,
        emergencyType: "manual_sos",
        status: "new",
        tripLockRequired: true,
        createdAt: now,
        updatedAt: now,
      });

    // Create push_outbox record
    await db
      .collection(COLLECTIONS.PUSH_OUTBOX)
      .doc(responseId)
      .set({
        responseId,
        studentUid: student.uid,
        recipientUid: linkedParent.uid,
        recipientRole: "parent",
        notificationType: "student_emergency_sos",
        caseId,
        eventId,
        status: "pending",
        expectedPairId: pairId,
        expectedLinkAttemptId: attemptId,
        createdAt: now,
        expiresAt: Timestamp.fromMillis(Date.now() + 600000),
        updatedAt: now,
      });

    // Process push outbox fanout
    const fanoutResult = await processPushOutbox(db, responseId);
    expect(fanoutResult).toBe("dispatched");

    // Verify delivery document created
    const deliveryRef = db
      .collection(COLLECTIONS.PUSH_OUTBOX)
      .doc(responseId)
      .collection(SUBCOLLECTIONS.PUSH_DELIVERIES)
      .doc(tokenHash);
    const deliverySnap = await deliveryRef.get();
    expect(deliverySnap.exists).toBe(true);

    // Process push delivery
    const deliveryOutcome = await processPushDelivery(db, responseId, tokenHash);

    // Verify emulator mode suppresses actual FCM network call
    expect(deliveryOutcome).toBe("suppressed_emulator");

    const finalDeliverySnap = await deliveryRef.get();
    expect(finalDeliverySnap.data()?.status).toBe("suppressed_emulator");
  });

  test("6. recordEmergencyEvent handles repeated SOS by updating existing unresolved case and incrementing repeatCount", async () => {
    const student2 = await createSyntheticUser("student_emg_repeat");
    const genRes = await callCallableFunction<CreateLinkingCodeResponse>(
      "createLinkingCode",
      {},
      student2.idToken
    );
    if (!genRes.ok) return;
    const redeemRes = await callCallableFunction<RedeemLinkingCodeResponse>(
      "redeemLinkingCode",
      { code: genRes.data.code },
      linkedParent.idToken
    );
    if (!redeemRes.ok) return;
    await callCallableFunction<ApproveLinkingRequestResponse>(
      "approveLinkingRequest",
      { pairId: redeemRes.data.pairId, attemptId: redeemRes.data.attemptId },
      student2.idToken
    );

    const event1 = `evt_first_${Date.now()}`;
    const res1 = await callCallableFunction<RecordEmergencyEventResponse>(
      "recordEmergencyEvent",
      {
        eventId: event1,
        installationId: "inst_123",
        deviceId: "dev_123",
        tripId: "",
        emergencyType: "SOS",
        triggeredAtMs: Date.now(),
        latitude: 14.5995,
        longitude: 120.9842,
      },
      student2.idToken
    );

    expect(res1.ok).toBe(true);
    if (!res1.ok) return;
    expect(res1.data.eventId).toBe(event1);
    expect(res1.data.caseId).toBe(event1);
    expect(res1.data.repeatCount).toBe(1);
    expect(res1.data.isRepeated).toBe(false);

    // Verify emergency_cases document
    const caseSnap1 = await db
      .collection(COLLECTIONS.EMERGENCY_CASES)
      .doc(event1)
      .get();
    expect(caseSnap1.exists).toBe(true);
    expect(caseSnap1.data()?.repeatCount).toBe(1);
    expect(caseSnap1.data()?.latitude).toBe(14.5995);

    // Second SOS trigger while case 1 is unresolved
    const event2 = `evt_repeat_${Date.now()}`;
    const res2 = await callCallableFunction<RecordEmergencyEventResponse>(
      "recordEmergencyEvent",
      {
        eventId: event2,
        installationId: "inst_123",
        deviceId: "dev_123",
        tripId: "",
        emergencyType: "SOS",
        triggeredAtMs: Date.now(),
        latitude: 14.6000,
        longitude: 120.9850,
      },
      student2.idToken
    );

    expect(res2.ok).toBe(true);
    if (!res2.ok) return;
    expect(res2.data.eventId).toBe(event2);
    expect(res2.data.caseId).toBe(event1); // Reused original caseId!
    expect(res2.data.repeatCount).toBe(2);
    expect(res2.data.isRepeated).toBe(true);

    // Verify emergency_cases updated
    const caseSnap2 = await db
      .collection(COLLECTIONS.EMERGENCY_CASES)
      .doc(event1)
      .get();
    expect(caseSnap2.data()?.repeatCount).toBe(2);
    expect(caseSnap2.data()?.latitude).toBe(14.6000);
    expect(caseSnap2.data()?.lastEventId).toBe(event2);

    // Retrying event2 is idempotent
    const res2Retry = await callCallableFunction<RecordEmergencyEventResponse>(
      "recordEmergencyEvent",
      {
        eventId: event2,
        installationId: "inst_123",
        deviceId: "dev_123",
        tripId: "",
        emergencyType: "SOS",
        triggeredAtMs: Date.now(),
        latitude: 14.6000,
        longitude: 120.9850,
      },
      student2.idToken
    );
    expect(res2Retry.ok).toBe(true);
    if (!res2Retry.ok) return;
    expect(res2Retry.data.recordingOutcome).toBe("already_recorded");

    // Parent lifecycle: markSeen -> acknowledge -> resolve
    await callCallableFunction(
      "markEmergencySeen",
      { caseId: event1 },
      linkedParent.idToken
    );
    await callCallableFunction(
      "acknowledgeEmergencyCase",
      { caseId: event1 },
      linkedParent.idToken
    );
    const resResolve = await callCallableFunction(
      "resolveEmergencyCase",
      { caseId: event1 },
      linkedParent.idToken
    );
    expect(resResolve.ok).toBe(true);

    // Third SOS after resolution creates a NEW case
    const event3 = `evt_new_after_res_${Date.now()}`;
    const res3 = await callCallableFunction<RecordEmergencyEventResponse>(
      "recordEmergencyEvent",
      {
        eventId: event3,
        installationId: "inst_123",
        deviceId: "dev_123",
        tripId: "",
        emergencyType: "SOS",
        triggeredAtMs: Date.now(),
        latitude: 14.6010,
        longitude: 120.9860,
      },
      student2.idToken
    );

    expect(res3.ok).toBe(true);
    if (!res3.ok) return;
    expect(res3.data.eventId).toBe(event3);
    expect(res3.data.caseId).toBe(event3); // New caseId!
    expect(res3.data.repeatCount).toBe(1);
    expect(res3.data.isRepeated).toBe(false);
  });
});
