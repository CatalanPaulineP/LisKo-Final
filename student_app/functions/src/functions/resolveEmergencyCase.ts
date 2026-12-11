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
 * Resolves an acknowledged emergency case by an authorized active linked Parent
 * and removes ONLY that case's lock IDs from the Student's emergency arrays.
 *
 * - Strictly rejects Student self-resolution and unlinked/pending/revoked/unrelated callers.
 * - Preserves all other unresolved emergency lock IDs (multi-emergency safe).
 * - Preserves historical `emergency_cases` and immutable `emergency_events` records.
 */
export const resolveEmergencyCase = onCall(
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
          message: "Students cannot resolve their own emergency.",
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
          message: "Only an active linked parent can resolve this emergency.",
        };
      }

      if (caseData.status === "resolved") {
        const currentActiveCases = Array.isArray(studentData?.activeEmergencyCaseIds)
          ? studentData.activeEmergencyCaseIds
          : [];
        const nextActiveCases = currentActiveCases.filter((id) => id !== caseId);
        const currentPending = Array.isArray(studentData?.pendingEmergencyEventIds)
          ? studentData.pendingEmergencyEventIds
          : [];
        const nextPending = currentPending.filter((id) => id !== caseId);

        // Idempotent: ensure stale lock ID is cleaned if somehow still present.
        if (
          studentSnap.exists &&
          (nextActiveCases.length !== currentActiveCases.length ||
            nextPending.length !== currentPending.length)
        ) {
          tx.set(
            studentRef,
            {
              studentUid: caseData.studentUid,
              activeEmergencyCaseIds: nextActiveCases,
              pendingEmergencyEventIds: nextPending,
              updatedAt: now,
            },
            { merge: true }
          );
        }
        return {
          ok: true,
          data: {
            caseId,
            eventId: caseData.eventId,
            studentUid: caseData.studentUid,
            status: "resolved",
            tripLockRequired: caseData.tripLockRequired,
            activeEmergencyCaseCount: nextActiveCases.length,
            updatedAt: caseData.updatedAt.toMillis(),
          },
        };
      }

      if (caseData.status !== "acknowledged") {
        return {
          ok: false,
          code: "failed-precondition",
          message: "Only an acknowledged emergency case can be resolved.",
        };
      }

      const currentActiveCases = Array.isArray(studentData?.activeEmergencyCaseIds)
        ? studentData.activeEmergencyCaseIds
        : [];
      const nextActiveCases = currentActiveCases.filter((id) => id !== caseId);
      const currentPending = Array.isArray(studentData?.pendingEmergencyEventIds)
        ? studentData.pendingEmergencyEventIds
        : [];
      const nextPending = currentPending.filter((id) => id !== caseId);

      tx.update(caseRef, {
        status: "resolved",
        resolvedAt: now,
        resolvedByParentUid: callerUid,
        updatedAt: now,
      });

      if (studentSnap.exists) {
        tx.set(
          studentRef,
          {
            studentUid: caseData.studentUid,
            activeEmergencyCaseIds: nextActiveCases,
            pendingEmergencyEventIds: nextPending,
            updatedAt: now,
          },
          { merge: true }
        );
      }

      return {
        ok: true,
        data: {
          caseId,
          eventId: caseData.eventId,
          studentUid: caseData.studentUid,
          status: "resolved",
          tripLockRequired: caseData.tripLockRequired,
          activeEmergencyCaseCount: nextActiveCases.length,
          updatedAt: now.toMillis(),
        },
      };
    });
  }
);
