import {
  callCallableFunction,
  createSyntheticUser,
  db,
  seedPendingLink,
  SyntheticAccount,
} from "./testHelpers";
import {
  ApproveLinkingRequestResponse,
  UnlinkParentResponse,
} from "../../src/types";
import { computePairId } from "../../src/utils/crypto";
import { COLLECTIONS } from "../../src/config";

describe("D. Unlinking Integration Tests", () => {
  let student: SyntheticAccount;
  let parent1: SyntheticAccount;
  let parent2: SyntheticAccount;
  let unrelatedUser: SyntheticAccount;

  beforeAll(async () => {
    student = await createSyntheticUser("student_unlink");
    parent1 = await createSyntheticUser("parent_unlink1");
    parent2 = await createSyntheticUser("parent_unlink2");
    unrelatedUser = await createSyntheticUser("unrelated_unlink");

    // Link Parent 1 and Parent 2 to Student
    for (const p of [parent1, parent2]) {
      const { pairId, attemptId } = await seedPendingLink(student.uid, p.uid);

      await callCallableFunction<ApproveLinkingRequestResponse>(
        "approveLinkingRequest",
        { pairId, attemptId },
        student.idToken
      );
    }
  });

  test("1. Student can unlink an active Parent", async () => {
    const pairId1 = computePairId(student.uid, parent1.uid);

    const unlinkRes = await callCallableFunction<UnlinkParentResponse>(
      "unlinkParent",
      { pairId: pairId1 },
      student.idToken
    );

    expect(unlinkRes.ok).toBe(true);
    if (unlinkRes.ok) {
      expect(unlinkRes.data.status).toBe("unlinked");
      expect(unlinkRes.data.activeParentCount).toBe(1); // Parent 2 remains

      // Verify Firestore link document status
      const linkSnap = await db
        .collection(COLLECTIONS.ACCOUNT_LINKS)
        .doc(pairId1)
        .get();
      expect(linkSnap.data()?.status).toBe("unlinked");
      expect(linkSnap.data()?.unlinkedByUid).toBe(student.uid);

      // Verify Student state
      const studentSnap = await db
        .collection(COLLECTIONS.STUDENTS)
        .doc(student.uid)
        .get();
      expect(studentSnap.data()?.activeParentUids).not.toContain(parent1.uid);
      expect(studentSnap.data()?.activeParentUids).toContain(parent2.uid);
    }
  });

  test("2. Linked Parent can unlink their own relationship", async () => {
    const pairId2 = computePairId(student.uid, parent2.uid);

    const unlinkRes = await callCallableFunction<UnlinkParentResponse>(
      "unlinkParent",
      { pairId: pairId2 },
      parent2.idToken // Parent unlinking self
    );

    expect(unlinkRes.ok).toBe(true);
    if (unlinkRes.ok) {
      expect(unlinkRes.data.status).toBe("unlinked");
      expect(unlinkRes.data.activeParentCount).toBe(0);

      const linkSnap = await db
        .collection(COLLECTIONS.ACCOUNT_LINKS)
        .doc(pairId2)
        .get();
      expect(linkSnap.data()?.status).toBe("unlinked");
      expect(linkSnap.data()?.unlinkedByUid).toBe(parent2.uid);
    }
  });

  test("3. Unrelated account cannot unlink a relationship", async () => {
    // Re-link parent1 for test
    const genRes = await callCallableFunction<CreateLinkingCodeResponse>(
      "createLinkingCode",
      {},
      student.idToken
    );
    expect(genRes.ok).toBe(true);
    if (!genRes.ok) return;
    const code = genRes.data.code;

    const redeemRes = await callCallableFunction<RedeemLinkingCodeResponse>(
      "redeemLinkingCode",
      { code },
      parent1.idToken
    );
    expect(redeemRes.ok).toBe(true);
    if (!redeemRes.ok) return;
    const { pairId, attemptId } = redeemRes.data;

    await callCallableFunction<ApproveLinkingRequestResponse>(
      "approveLinkingRequest",
      { pairId, attemptId },
      student.idToken
    );

    // Unrelated user attempts to unlink
    const badUnlink = await callCallableFunction<UnlinkParentResponse>(
      "unlinkParent",
      { pairId },
      unrelatedUser.idToken
    );

    expect(badUnlink.ok).toBe(false);
    if (!badUnlink.ok) {
      expect(badUnlink.code).toContain("permission_denied");
    }
  });

  test("4. Pending or already-unlinked relationships cannot be unlinked as active", async () => {
    const pairId1 = computePairId(student.uid, parent1.uid);

    // Unlink parent1
    await callCallableFunction<UnlinkParentResponse>(
      "unlinkParent",
      { pairId: pairId1 },
      student.idToken
    );

    // Attempt second unlink
    const secondUnlink = await callCallableFunction<UnlinkParentResponse>(
      "unlinkParent",
      { pairId: pairId1 },
      student.idToken
    );

    expect(secondUnlink.ok).toBe(false);
    if (!secondUnlink.ok) {
      expect(secondUnlink.code).toContain("failed_precondition");
    }
  });

  test("5. Last active Parent cannot be removed while unresolved emergency lock exists", async () => {
    const singleStudent = await createSyntheticUser("student_lock");
    const lastParent = await createSyntheticUser("parent_lock");

    // Link single parent
    const genRes = await callCallableFunction<CreateLinkingCodeResponse>(
      "createLinkingCode",
      {},
      singleStudent.idToken
    );
    expect(genRes.ok).toBe(true);
    if (!genRes.ok) return;
    const code = genRes.data.code;

    const redeemRes = await callCallableFunction<RedeemLinkingCodeResponse>(
      "redeemLinkingCode",
      { code },
      lastParent.idToken
    );
    expect(redeemRes.ok).toBe(true);
    if (!redeemRes.ok) return;
    const { pairId, attemptId } = redeemRes.data;

    await callCallableFunction<ApproveLinkingRequestResponse>(
      "approveLinkingRequest",
      { pairId, attemptId },
      singleStudent.idToken
    );

    // Add active emergency case lock to student state
    await db
      .collection(COLLECTIONS.STUDENTS)
      .doc(singleStudent.uid)
      .update({
        activeEmergencyCaseIds: ["emergency_case_lock_123"],
      });

    // Attempt to unlink last parent during emergency lock
    const lockedUnlink = await callCallableFunction<UnlinkParentResponse>(
      "unlinkParent",
      { pairId },
      singleStudent.idToken
    );

    expect(lockedUnlink.ok).toBe(false);
    if (!lockedUnlink.ok) {
      expect(lockedUnlink.code).toContain("failed_precondition");
      expect(lockedUnlink.message).toContain("emergency remains unresolved");
    }
  });

  test("6. Last active Parent CAN be removed when no emergency lock exists", async () => {
    const singleStudent = await createSyntheticUser("student_nolock");
    const lastParent = await createSyntheticUser("parent_nolock");

    const genRes = await callCallableFunction<CreateLinkingCodeResponse>(
      "createLinkingCode",
      {},
      singleStudent.idToken
    );
    expect(genRes.ok).toBe(true);
    if (!genRes.ok) return;
    const code = genRes.data.code;

    const redeemRes = await callCallableFunction<RedeemLinkingCodeResponse>(
      "redeemLinkingCode",
      { code },
      lastParent.idToken
    );
    expect(redeemRes.ok).toBe(true);
    if (!redeemRes.ok) return;
    const { pairId, attemptId } = redeemRes.data;

    await callCallableFunction<ApproveLinkingRequestResponse>(
      "approveLinkingRequest",
      { pairId, attemptId },
      singleStudent.idToken
    );

    // Ensure student state has NO emergency locks
    await db
      .collection(COLLECTIONS.STUDENTS)
      .doc(singleStudent.uid)
      .update({
        activeEmergencyCaseIds: [],
        pendingEmergencyEventIds: [],
      });

    const cleanUnlink = await callCallableFunction<UnlinkParentResponse>(
      "unlinkParent",
      { pairId },
      singleStudent.idToken
    );

    expect(cleanUnlink.ok).toBe(true);
    if (cleanUnlink.ok) {
      expect(cleanUnlink.data.status).toBe("unlinked");
      expect(cleanUnlink.data.activeParentCount).toBe(0);
    }
  });
});
