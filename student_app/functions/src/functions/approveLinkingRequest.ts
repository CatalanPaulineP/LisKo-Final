import { DocumentReference, getFirestore, Timestamp } from "firebase-admin/firestore";
import { onCall } from "firebase-functions/v2/https";
import { COLLECTIONS, getCallableOptions, SECURITY_LIMITS } from "../config";
import {
  AccountLinkDocument,
  ApproveLinkingRequestResponse,
  StudentLinkStateDocument,
} from "../types";
import { computePairId, safeStringEqual } from "../utils/crypto";
import { runOutcomeTransaction } from "../utils/transactions";
import {
  requireAuthenticatedUid,
  validateAttemptIdInput,
  validatePairIdInput,
} from "../utils/validation";

export const approveLinkingRequest = onCall(
  getCallableOptions(),
  async (request): Promise<ApproveLinkingRequestResponse> => {
    const callerUid = requireAuthenticatedUid(request);
    const pairId = validatePairIdInput(request.data);
    const attemptId = validateAttemptIdInput(request.data);

    const db = getFirestore();
    const linkRef = db
      .collection(COLLECTIONS.ACCOUNT_LINKS)
      .doc(pairId) as DocumentReference<AccountLinkDocument>;

    return runOutcomeTransaction<ApproveLinkingRequestResponse>(db, async (tx) => {
      const nowMs = Date.now();
      const now = Timestamp.fromMillis(nowMs);

      const linkSnap = await tx.get(linkRef);
      if (!linkSnap.exists) {
        return {
          ok: false,
          code: "not-found",
          message: "Linking request not found.",
        };
      }

      const linkData = linkSnap.data()!;
      if (linkData.studentUid !== callerUid) {
        return {
          ok: false,
          code: "permission-denied",
          message: "Only the student can approve this linking request.",
        };
      }

      if (
        linkData.studentUid === linkData.parentUid ||
        pairId !== computePairId(linkData.studentUid, linkData.parentUid)
      ) {
        return {
          ok: false,
          code: "failed-precondition",
          message: "Invalid account link integrity.",
        };
      }

      const studentRef = db
        .collection(COLLECTIONS.STUDENTS)
        .doc(linkData.studentUid) as DocumentReference<StudentLinkStateDocument>;
      const studentSnap = await tx.get(studentRef);

      if (linkData.status !== "pending") {
        return {
          ok: false,
          code: "failed-precondition",
          message: "Linking request is not pending.",
        };
      }

      if (!safeStringEqual(linkData.attemptId, attemptId)) {
        return {
          ok: false,
          code: "failed-precondition",
          message: "Stale or mismatched attempt ID.",
        };
      }

      if (nowMs >= linkData.expiresAt.toMillis()) {
        tx.update(linkRef, {
          status: "expired",
          updatedAt: now,
        });
        return {
          ok: false,
          code: "failed-precondition",
          message: "Linking request has expired.",
        };
      }

      const studentData = studentSnap.exists ? studentSnap.data() : undefined;
      const currentActiveParents = Array.isArray(studentData?.activeParentUids)
        ? [...new Set(studentData.activeParentUids)]
        : [];

      const alreadyActive = currentActiveParents.includes(linkData.parentUid);
      if (
        !alreadyActive &&
        currentActiveParents.length >= SECURITY_LIMITS.MAX_ACTIVE_PARENTS_PER_STUDENT
      ) {
        return {
          ok: false,
          code: "failed-precondition",
          message: "Maximum of 5 active parents per student reached.",
        };
      }

      const nextActiveParents = alreadyActive
        ? currentActiveParents
        : [...currentActiveParents, linkData.parentUid];

      tx.update(linkRef, {
        status: "active",
        approvedAt: now,
        updatedAt: now,
      });

      tx.set(
        studentRef,
        {
          studentUid: linkData.studentUid,
          activeParentUids: nextActiveParents,
          updatedAt: now,
        },
        { merge: true }
      );

      return {
        ok: true,
        data: {
          pairId,
          studentUid: linkData.studentUid,
          parentUid: linkData.parentUid,
          status: "active",
          activeParentCount: nextActiveParents.length,
        },
      };
    });
  }
);
