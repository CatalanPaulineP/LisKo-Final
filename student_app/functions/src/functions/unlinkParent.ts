import { DocumentReference, getFirestore, Timestamp } from "firebase-admin/firestore";
import { onCall } from "firebase-functions/v2/https";
import { COLLECTIONS, getCallableOptions } from "../config";
import {
  AccountLinkDocument,
  StudentLinkStateDocument,
  UnlinkParentResponse,
} from "../types";
import { computePairId } from "../utils/crypto";
import { runOutcomeTransaction } from "../utils/transactions";
import { requireAuthenticatedUid, validatePairIdInput } from "../utils/validation";

export const unlinkParent = onCall(
  getCallableOptions(),
  async (request): Promise<UnlinkParentResponse> => {
    const callerUid = requireAuthenticatedUid(request);
    const pairId = validatePairIdInput(request.data);

    const db = getFirestore();
    const linkRef = db
      .collection(COLLECTIONS.ACCOUNT_LINKS)
      .doc(pairId) as DocumentReference<AccountLinkDocument>;

    return runOutcomeTransaction<UnlinkParentResponse>(db, async (tx) => {
      const nowMs = Date.now();
      const now = Timestamp.fromMillis(nowMs);

      const linkSnap = await tx.get(linkRef);
      if (!linkSnap.exists) {
        return {
          ok: false,
          code: "not-found",
          message: "Account link not found.",
        };
      }

      const linkData = linkSnap.data()!;
      if (callerUid !== linkData.studentUid && callerUid !== linkData.parentUid) {
        return {
          ok: false,
          code: "permission-denied",
          message: "Not authorized to unlink this account pair.",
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

      if (linkData.status !== "active") {
        return {
          ok: false,
          code: "failed-precondition",
          message: "Account link is not active.",
        };
      }

      const studentData = studentSnap.exists ? studentSnap.data() : undefined;
      const currentActiveParents = Array.isArray(studentData?.activeParentUids)
        ? studentData.activeParentUids
        : [];
      const nextActiveParents = currentActiveParents.filter(
        (uid) => uid !== linkData.parentUid
      );

      const activeEmergencyCases = Array.isArray(studentData?.activeEmergencyCaseIds)
        ? studentData.activeEmergencyCaseIds
        : [];
      const pendingEmergencyEvents = Array.isArray(studentData?.pendingEmergencyEventIds)
        ? studentData.pendingEmergencyEventIds
        : [];

      // Block unlinking if it would remove the last active Parent while a qualifying
      // unresolved or pending emergency lock exists (applies to both Student and Parent callers).
      if (
        nextActiveParents.length === 0 &&
        (activeEmergencyCases.length > 0 || pendingEmergencyEvents.length > 0)
      ) {
        return {
          ok: false,
          code: "failed-precondition",
          message:
            "Cannot unlink the last active parent while an emergency remains unresolved.",
        };
      }

      tx.update(linkRef, {
        status: "unlinked",
        unlinkedAt: now,
        unlinkedByUid: callerUid,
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
          status: "unlinked",
          activeParentCount: nextActiveParents.length,
        },
      };
    });
  }
);
