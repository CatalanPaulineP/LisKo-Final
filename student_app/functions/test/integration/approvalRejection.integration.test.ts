import {
  callCallableFunction,
  createSyntheticUser,
  db,
  seedPendingLink,
  SyntheticAccount,
} from "./testHelpers";
import {
  ApproveLinkingRequestResponse,
  RejectLinkingRequestResponse,
} from "../../src/types";
import { generateAttemptId } from "../../src/utils/crypto";
import { COLLECTIONS } from "../../src/config";
import { Timestamp } from "firebase-admin/firestore";

describe("C. Student Approval & Rejection Integration Tests", () => {
  let student: SyntheticAccount;
  let parent: SyntheticAccount;
  let unrelatedStudent: SyntheticAccount;

  beforeAll(async () => {
    student = await createSyntheticUser("student_app");
    parent = await createSyntheticUser("parent_app");
    unrelatedStudent = await createSyntheticUser("student_unrelated");
  });

  test("1. Correct Student can approve a pending linking request", async () => {
    const { pairId, attemptId } = await seedPendingLink(student.uid, parent.uid);

    // Student approves
    const approveRes = await callCallableFunction<ApproveLinkingRequestResponse>(
      "approveLinkingRequest",
      { pairId, attemptId },
      student.idToken
    );

    expect(approveRes.ok).toBe(true);
    if (approveRes.ok) {
      expect(approveRes.data.status).toBe("active");
      expect(approveRes.data.activeParentCount).toBe(1);

      // Verify Firestore link document status
      const linkSnap = await db
        .collection(COLLECTIONS.ACCOUNT_LINKS)
        .doc(pairId)
        .get();
      expect(linkSnap.data()?.status).toBe("active");

      // Verify Student state document activeParentUids array
      const studentSnap = await db
        .collection(COLLECTIONS.STUDENTS)
        .doc(student.uid)
        .get();
      expect(studentSnap.data()?.activeParentUids).toContain(parent.uid);
    }
  });

  test("2. Correct Student can reject a pending linking request", async () => {
    const parent2 = await createSyntheticUser("parent_app2");
    const { pairId, attemptId } = await seedPendingLink(student.uid, parent2.uid);

    // Student rejects
    const rejectRes = await callCallableFunction<RejectLinkingRequestResponse>(
      "rejectLinkingRequest",
      { pairId, attemptId },
      student.idToken
    );

    expect(rejectRes.ok).toBe(true);
    if (rejectRes.ok) {
      expect(rejectRes.data.status).toBe("rejected");

      const linkSnap = await db
        .collection(COLLECTIONS.ACCOUNT_LINKS)
        .doc(pairId)
        .get();
      expect(linkSnap.data()?.status).toBe("rejected");
    }
  });

  test("3. Unrelated Student cannot approve or reject another Student's request", async () => {
    const parent3 = await createSyntheticUser("parent_app3");
    const { pairId, attemptId } = await seedPendingLink(student.uid, parent3.uid);

    // Unrelated student attempts approval
    const badApprove = await callCallableFunction<ApproveLinkingRequestResponse>(
      "approveLinkingRequest",
      { pairId, attemptId },
      unrelatedStudent.idToken
    );

    expect(badApprove.ok).toBe(false);
    if (!badApprove.ok) {
      expect(badApprove.code).toContain("permission_denied");
    }
  });

  test("4. Parent cannot approve their own pending request", async () => {
    const parent4 = await createSyntheticUser("parent_app4");
    const { pairId, attemptId } = await seedPendingLink(student.uid, parent4.uid);

    // Parent attempts to approve request self-service
    const badParentApprove = await callCallableFunction<ApproveLinkingRequestResponse>(
      "approveLinkingRequest",
      { pairId, attemptId },
      parent4.idToken
    );

    expect(badParentApprove.ok).toBe(false);
    if (!badParentApprove.ok) {
      expect(badParentApprove.code).toContain("permission_denied");
    }
  });

  test("5. Stale or mismatched attemptId is rejected", async () => {
    const parent5 = await createSyntheticUser("parent_app5");
    const { pairId } = await seedPendingLink(student.uid, parent5.uid);

    // Attempt approval with validly formatted but mismatched attemptId
    const mismatchedAttemptId = generateAttemptId();
    const badAttemptApprove = await callCallableFunction<ApproveLinkingRequestResponse>(
      "approveLinkingRequest",
      { pairId, attemptId: mismatchedAttemptId },
      student.idToken
    );

    expect(badAttemptApprove.ok).toBe(false);
    if (!badAttemptApprove.ok) {
      expect(badAttemptApprove.code).toContain("failed_precondition");
    }
  });

  test("6. Expired pending requests cannot be approved", async () => {
    const parent6 = await createSyntheticUser("parent_app6");
    const { pairId, attemptId } = await seedPendingLink(student.uid, parent6.uid);

    // Update expiresAt to past
    await db
      .collection(COLLECTIONS.ACCOUNT_LINKS)
      .doc(pairId)
      .update({
        expiresAt: Timestamp.fromMillis(Date.now() - 10000),
      });

    const expiredApprove = await callCallableFunction<ApproveLinkingRequestResponse>(
      "approveLinkingRequest",
      { pairId, attemptId },
      student.idToken
    );

    expect(expiredApprove.ok).toBe(false);
    if (!expiredApprove.ok) {
      expect(expiredApprove.code).toContain("failed_precondition");
    }
  });

  test("7. Maximum of 5 active Parents per Student is enforced", async () => {
    const multiStudent = await createSyntheticUser("student_multi");

    // Populate student state with 5 existing active parent UIDs
    const existingParents = [
      "parent_uid_1",
      "parent_uid_2",
      "parent_uid_3",
      "parent_uid_4",
      "parent_uid_5",
    ];

    await db
      .collection(COLLECTIONS.STUDENTS)
      .doc(multiStudent.uid)
      .set({
        studentUid: multiStudent.uid,
        activeParentUids: existingParents,
        updatedAt: Timestamp.now(),
      });

    const parent6 = await createSyntheticUser("parent_over_limit");
    const { pairId, attemptId } = await seedPendingLink(multiStudent.uid, parent6.uid);

    // Approving 6th parent should fail due to MAX 5 limit
    const overLimitApprove = await callCallableFunction<ApproveLinkingRequestResponse>(
      "approveLinkingRequest",
      { pairId, attemptId },
      multiStudent.idToken
    );

    expect(overLimitApprove.ok).toBe(false);
    if (!overLimitApprove.ok) {
      expect(overLimitApprove.code).toContain("failed_precondition");
    }
  });
});
