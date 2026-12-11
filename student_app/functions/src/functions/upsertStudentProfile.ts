import { DocumentReference, getFirestore, Timestamp } from "firebase-admin/firestore";
import { onCall } from "firebase-functions/v2/https";
import { COLLECTIONS, getCallableOptions, PROFILE_LIMITS } from "../config";
import {
  EmergencyCaseDocument,
  StudentLinkStateDocument,
  UpsertStudentProfileResponse,
} from "../types";
import { runOutcomeTransaction } from "../utils/transactions";
import {
  requireAuthenticatedUid,
  validateCampusInput,
  validateFullNameInput,
} from "../utils/validation";

export const upsertStudentProfile = onCall(
  getCallableOptions(),
  async (request): Promise<UpsertStudentProfileResponse> => {
    // Derive studentUid exclusively from verified Firebase Auth UID; never accept from client.
    const studentUid = requireAuthenticatedUid(request);
    const fullName = validateFullNameInput(request.data);
    const campusInput = validateCampusInput(request.data);

    const db = getFirestore();
    const studentRef = db
      .collection(COLLECTIONS.STUDENTS)
      .doc(studentUid) as DocumentReference<StudentLinkStateDocument>;

    return runOutcomeTransaction<UpsertStudentProfileResponse>(db, async (tx) => {
      const now = Timestamp.fromMillis(Date.now());
      const studentSnap = await tx.get(studentRef);
      const historicalCases = studentSnap.exists
        ? null
        : await tx.get(
            db
              .collection(COLLECTIONS.EMERGENCY_CASES)
              .where("studentUid", "==", studentUid)
          );
      const existing = studentSnap.exists ? studentSnap.data() : undefined;

      const activeParentUids = Array.isArray(existing?.activeParentUids)
        ? existing.activeParentUids
        : [];
      const activeEmergencyCaseIds = new Set(
        Array.isArray(existing?.activeEmergencyCaseIds)
          ? existing.activeEmergencyCaseIds
          : []
      );
      if (historicalCases) {
        for (const caseSnapshot of historicalCases.docs) {
          const emergencyCase =
            caseSnapshot.data() as EmergencyCaseDocument;
          if (
            emergencyCase.tripLockRequired === true &&
            emergencyCase.status !== "resolved"
          ) {
            activeEmergencyCaseIds.add(caseSnapshot.id);
          }
        }
      }
      const createdAt = existing?.createdAt ?? now;
      const campus =
        campusInput ?? existing?.campus ?? PROFILE_LIMITS.DEFAULT_CAMPUS;

      tx.set(
        studentRef,
        {
          studentUid,
          fullName,
          campus,
          activeParentUids,
          activeEmergencyCaseIds: [...activeEmergencyCaseIds],
          createdAt,
          updatedAt: now,
        },
        { merge: true }
      );

      return {
        ok: true,
        data: {
          studentUid,
          fullName,
          campus,
          updatedAt: now.toMillis(),
        },
      };
    });
  }
);
