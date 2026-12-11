import { DocumentReference, getFirestore, Timestamp } from "firebase-admin/firestore";
import { onCall } from "firebase-functions/v2/https";
import { COLLECTIONS, getCallableOptions } from "../config";
import { AccountLinkDocument, RejectLinkingRequestResponse } from "../types";
import { computePairId, safeStringEqual } from "../utils/crypto";
import { runOutcomeTransaction } from "../utils/transactions";
import {
  requireAuthenticatedUid,
  validateAttemptIdInput,
  validatePairIdInput,
} from "../utils/validation";

export const rejectLinkingRequest = onCall(
  getCallableOptions(),
  async (request): Promise<RejectLinkingRequestResponse> => {
    const callerUid = requireAuthenticatedUid(request);
    const pairId = validatePairIdInput(request.data);
    const attemptId = validateAttemptIdInput(request.data);

    const db = getFirestore();
    const linkRef = db
      .collection(COLLECTIONS.ACCOUNT_LINKS)
      .doc(pairId) as DocumentReference<AccountLinkDocument>;

    return runOutcomeTransaction<RejectLinkingRequestResponse>(db, async (tx) => {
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
          message: "Only the student can reject this linking request.",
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

      tx.update(linkRef, {
        status: "rejected",
        rejectedAt: now,
        updatedAt: now,
      });

      return {
        ok: true,
        data: {
          pairId,
          studentUid: linkData.studentUid,
          parentUid: linkData.parentUid,
          status: "rejected",
        },
      };
    });
  }
);
