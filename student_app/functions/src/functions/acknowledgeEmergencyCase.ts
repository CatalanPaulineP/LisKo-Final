import { DocumentReference, getFirestore, Timestamp } from "firebase-admin/firestore";
import { onCall } from "firebase-functions/v2/https";
import { COLLECTIONS, getCallableOptions } from "../config";
import {
  EmergencyCaseDocument,
  EmergencyCaseTransitionResponse,
  StudentLinkStateDocument,
} from "../types";
import { runOutcomeTransaction } from "../utils/transactions";
import { requireAuthenticatedUid, validateCaseIdInput } from "../utils/validation";

/**
 * Marks an emergency case as `acknowledged` by an authorized active linked Parent.
 *
 * - Never unlocks the Student (`activeEmergencyCaseIds` is untouched).
 * - Only transitions `seen` cases to `acknowledged`.
 * - Repeated calls on `acknowledged` cases return the original transition unchanged.
 * - Rejects Student self-calls and unlinked/revoked/unrelated callers.
 */
export const acknowledgeEmergencyCase = onCall(
  getCallableOptions(),
  async (request): Promise<EmergencyCaseTransitionResponse> => {
    const callerUid = requireAuthenticatedUid(request);
    const caseId = validateCaseIdInput(request.data);

    const db = getFirestore();
    const caseRef = db
      .collection(COLLECTIONS.EMERGENCY_CASES)
      .doc(caseId) as DocumentReference<EmergencyCaseDocument>;

    return runOutcomeTransaction<EmergencyCaseTransitionResponse>(db, async (tx) => {
      const now = Timestamp.fromMillis(Date.now());
      const caseSnap = await tx.get(caseRef);
      if (!caseSnap.exists) {
        return {
          ok: false,
          code: "not-found",
          message: "Emergency case not found.",
        };
      }

      const caseData = caseSnap.data()!;
      if (callerUid === caseData.studentUid) {
        return {
          ok: false,
          code: "permission-denied",
          message: "Students cannot acknowledge their own emergency.",
        };
      }

      const studentRef = db
        .collection(COLLECTIONS.STUDENTS)
        .doc(caseData.studentUid) as DocumentReference<StudentLinkStateDocument>;
      const studentSnap = await tx.get(studentRef);
      const studentData = studentSnap.exists ? studentSnap.data() : undefined;
      const activeParents = Array.isArray(studentData?.activeParentUids)
        ? studentData.activeParentUids
        : [];

      if (!activeParents.includes(callerUid)) {
        return {
          ok: false,
          code: "permission-denied",
          message: "Only an active linked parent can acknowledge this emergency.",
        };
      }

      const activeCases = Array.isArray(studentData?.activeEmergencyCaseIds)
        ? studentData.activeEmergencyCaseIds
        : [];

      if (caseData.status === "acknowledged") {
        return {
          ok: true,
          data: {
            caseId,
            eventId: caseData.eventId,
            studentUid: caseData.studentUid,
            status: "acknowledged",
            tripLockRequired: caseData.tripLockRequired,
            activeEmergencyCaseCount: activeCases.length,
            updatedAt: caseData.updatedAt.toMillis(),
          },
        };
      }

      if (caseData.status !== "seen") {
        return {
          ok: false,
          code: "failed-precondition",
          message: "Only a seen emergency case can be acknowledged.",
        };
      }

      tx.update(caseRef, {
        status: "acknowledged",
        acknowledgedAt: now,
        acknowledgedByParentUid: callerUid,
        updatedAt: now,
      });

      return {
        ok: true,
        data: {
          caseId,
          eventId: caseData.eventId,
          studentUid: caseData.studentUid,
          status: "acknowledged",
          tripLockRequired: caseData.tripLockRequired,
          activeEmergencyCaseCount: activeCases.length,
          updatedAt: now.toMillis(),
        },
      };
    });
  }
);
