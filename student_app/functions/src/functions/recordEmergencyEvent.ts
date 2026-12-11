import {
  DocumentData,
  DocumentReference,
  FieldValue,
  getFirestore,
  Timestamp,
} from "firebase-admin/firestore";
import { onCall } from "firebase-functions/v2/https";
import {
  COLLECTIONS,
  EMERGENCY_PROMOTION_LIMITS,
  EMERGENCY_SNAPSHOT_POLICY_VERSION,
  getCallableOptions,
} from "../config";
import {
  AccountLinkDocument,
  EmergencyCaseDocument,
  EmergencyEventDocument,
  EmergencyNotificationEligibility,
  EmergencyParentLinkSnapshot,
  EmergencySnapshotProvenance,
  RecordEmergencyEventResponse,
  StudentLinkStateDocument,
} from "../types";
import { computePairId } from "../utils/crypto";
import { runOutcomeTransaction } from "../utils/transactions";
import {
  requireAuthenticatedUid,
  validateRecordEmergencyEventInput,
} from "../utils/validation";

function toReceipt(
  eventId: string,
  caseId: string,
  studentUid: string,
  eventData: DocumentData,
  recordingOutcome: RecordEmergencyEventResponse["recordingOutcome"],
  repeatCount: number = 1,
  isRepeated: boolean = false
): RecordEmergencyEventResponse | null {
  if (
    typeof eventData.tripLockRequired !== "boolean" ||
    eventData.snapshotPolicyVersion !== EMERGENCY_SNAPSHOT_POLICY_VERSION ||
    !(eventData.parentSnapshotAt instanceof Timestamp) ||
    !(eventData.recordedAt instanceof Timestamp)
  ) {
    return null;
  }

  return {
    eventId,
    caseId,
    studentUid,
    tripLockRequired: eventData.tripLockRequired,
    snapshotPolicyVersion: EMERGENCY_SNAPSHOT_POLICY_VERSION,
    ...(eventData.snapshotProvenance
      ? {
          snapshotProvenance:
            eventData.snapshotProvenance as EmergencySnapshotProvenance,
        }
      : {}),
    ...(eventData.notificationEligibility
      ? {
          notificationEligibility:
            eventData.notificationEligibility as EmergencyNotificationEligibility,
        }
      : {}),
    recordedAt: eventData.recordedAt.toMillis(),
    recordingOutcome,
    repeatCount,
    isRepeated,
  };
}

export const recordEmergencyEvent = onCall(
  getCallableOptions(),
  async (request): Promise<RecordEmergencyEventResponse> => {
    const studentUid = requireAuthenticatedUid(request);
    const input = validateRecordEmergencyEventInput(request.data);
    const db = getFirestore();
    const eventRef = db
      .collection(COLLECTIONS.EMERGENCY_EVENTS)
      .doc(input.eventId) as DocumentReference<EmergencyEventDocument>;
    const studentRef = db
      .collection(COLLECTIONS.STUDENTS)
      .doc(studentUid) as DocumentReference<StudentLinkStateDocument>;

    return runOutcomeTransaction<RecordEmergencyEventResponse>(
      db,
      async (tx) => {
        const [eventSnap, studentSnap] = await Promise.all([
          tx.get(eventRef),
          tx.get(studentRef),
        ]);

        if (eventSnap.exists) {
          const existing = eventSnap.data()!;
          if (existing.userId !== studentUid) {
            return {
              ok: false,
              code: "permission-denied",
              message: "Emergency event ID belongs to another Student.",
            };
          }
          // Idempotency: Exact trigger event ID already recorded
          const receipt = toReceipt(
            input.eventId,
            input.eventId,
            studentUid,
            existing,
            "already_recorded"
          );
          if (!receipt) {
            return {
              ok: false,
              code: "failed-precondition",
              message:
                "Existing emergency event has no trusted snapshot receipt.",
            };
          }
          return { ok: true, data: receipt };
        }

        if (!studentSnap.exists) {
          return {
            ok: false,
            code: "failed-precondition",
            message:
              "Student profile is missing; emergency recording was not committed.",
          };
        }

        const studentData = studentSnap.data()!;
        const activeParents = Array.isArray(studentData.activeParentUids)
          ? [
              ...new Set(
                studentData.activeParentUids.filter(
                  (uid): uid is string =>
                    typeof uid === "string" && uid.trim().length > 0
                )
              ),
            ]
          : [];

        const candidateCaseIds = Array.isArray(studentData.activeEmergencyCaseIds)
          ? [
              ...new Set(
                studentData.activeEmergencyCaseIds.filter(
                  (id): id is string =>
                    typeof id === "string" && id.trim().length > 0
                )
              ),
            ]
          : [];

        // Transaction reads phase: read all candidate case documents
        const candidateCaseSnaps = await Promise.all(
          candidateCaseIds.map((caseId) =>
            tx.get(
              db.collection(COLLECTIONS.EMERGENCY_CASES).doc(caseId) as DocumentReference<EmergencyCaseDocument>
            )
          )
        );

        // Find active unresolved case
        let activeUnresolvedCaseRef: DocumentReference<EmergencyCaseDocument> | null = null;
        let activeUnresolvedCaseData: EmergencyCaseDocument | null = null;
        let activeUnresolvedCaseId: string | null = null;
        const staleResolvedCaseIds: string[] = [];

        for (let i = 0; i < candidateCaseSnaps.length; i++) {
          const snap = candidateCaseSnaps[i];
          const caseId = candidateCaseIds[i];
          if (!snap.exists) continue;
          const data = snap.data()!;
          if (data.status === "resolved") {
            staleResolvedCaseIds.push(caseId);
          } else if (!activeUnresolvedCaseId) {
            activeUnresolvedCaseId = caseId;
            activeUnresolvedCaseRef = snap.ref as DocumentReference<EmergencyCaseDocument>;
            activeUnresolvedCaseData = data;
          }
        }

        const serverReceivedAtMs = Date.now();
        const recordedAt = Timestamp.fromMillis(serverReceivedAtMs);

        // Server-recorded submission provenance classification
        const isNotBeyondFutureSkew =
          input.triggeredAtMs <=
          serverReceivedAtMs +
            EMERGENCY_PROMOTION_LIMITS.MAX_FUTURE_CLOCK_SKEW_MS;
        const isWithinOnlineWindow =
          serverReceivedAtMs - input.triggeredAtMs <=
          EMERGENCY_PROMOTION_LIMITS.ONLINE_PROVENANCE_WINDOW_MS;
        const isOnlineContemporaneous =
          isNotBeyondFutureSkew && isWithinOnlineWindow;

        const parentLinkSnapshots: EmergencyParentLinkSnapshot[] = [];
        if (isOnlineContemporaneous && activeParents.length > 0) {
          const effectiveEventMs = Math.min(
            serverReceivedAtMs,
            input.triggeredAtMs
          );
          const linkChecks = await Promise.all(
            activeParents.map(async (parentUid) => {
              const pairId = computePairId(studentUid, parentUid);
              const linkRef = db
                .collection(COLLECTIONS.ACCOUNT_LINKS)
                .doc(pairId) as DocumentReference<AccountLinkDocument>;
              const linkSnap = await tx.get(linkRef);
              return { parentUid, pairId, linkSnap };
            })
          );

          for (const { parentUid, pairId, linkSnap } of linkChecks) {
            if (!linkSnap.exists) continue;
            const linkData = linkSnap.data()!;
            if (
              linkData.status !== "active" ||
              linkData.pairId !== pairId ||
              linkData.studentUid !== studentUid ||
              linkData.parentUid !== parentUid ||
              typeof linkData.attemptId !== "string" ||
              linkData.attemptId.trim().length === 0 ||
              !(linkData.approvedAt instanceof Timestamp) ||
              linkData.approvedAt.toMillis() > effectiveEventMs
            ) {
              continue;
            }
            parentLinkSnapshots.push({
              parentUid,
              pairId,
              attemptId: linkData.attemptId.trim(),
            });
          }
        }

        const snapshotProvenance: EmergencySnapshotProvenance =
          isOnlineContemporaneous
            ? "server_recorded_online"
            : "offline_delayed_unverified";
        const tripLockRequired =
          isOnlineContemporaneous && parentLinkSnapshots.length > 0;
        const notificationEligibility: EmergencyNotificationEligibility =
          !isOnlineContemporaneous
            ? "suppressed_offline_unverifiable_event_time"
            : parentLinkSnapshots.length > 0
              ? "eligible"
              : "no_active_parents";

        // Create immutable emergency_events/{eventId} document
        const eventDocument: EmergencyEventDocument = {
          userId: studentUid,
          installationId: input.installationId,
          deviceId: input.deviceId,
          tripId: input.tripId,
          emergencyType: input.emergencyType,
          triggeredAt: Timestamp.fromMillis(input.triggeredAtMs),
          triggeredAtSource: "client_reported",
          ...(input.latitude !== undefined && input.longitude !== undefined
            ? {
                latitude: input.latitude,
                longitude: input.longitude,
              }
            : {}),
          status: "active",
          tripLockRequired,
          parentSnapshotAt: recordedAt,
          snapshotPolicyVersion: EMERGENCY_SNAPSHOT_POLICY_VERSION,
          snapshotProvenance,
          notificationEligibility,
          parentLinkSnapshots,
          promotionStatus: "promoted",
          promotionAttemptCount: 0,
          nextRetryAt: recordedAt,
          promotionErrorCode: null,
          promotedAt: recordedAt,
          recordedAt,
        };

        tx.create(eventRef, eventDocument);

        let finalCaseId: string;
        let repeatCount: number;
        let isRepeated: boolean;

        if (activeUnresolvedCaseId && activeUnresolvedCaseData && activeUnresolvedCaseRef) {
          // REPEATED SOS TRIGGER: Update existing unresolved active case
          finalCaseId = activeUnresolvedCaseId;
          const currentCount = typeof activeUnresolvedCaseData.repeatCount === "number" && activeUnresolvedCaseData.repeatCount > 0
            ? activeUnresolvedCaseData.repeatCount
            : 1;
          repeatCount = currentCount + 1;
          isRepeated = true;

          const updatePayload: Partial<EmergencyCaseDocument> = {
            updatedAt: recordedAt,
            lastRepeatedAt: recordedAt,
            repeatCount,
            lastEventId: input.eventId,
            ...(input.latitude !== undefined && input.longitude !== undefined
              ? {
                  latitude: input.latitude,
                  longitude: input.longitude,
                }
              : {}),
          };

          tx.update(activeUnresolvedCaseRef, updatePayload as DocumentData);
        } else {
          // FIRST SOS TRIGGER: Create new emergency_cases/{caseId}
          finalCaseId = input.eventId;
          repeatCount = 1;
          isRepeated = false;

          const newCaseRef = db
            .collection(COLLECTIONS.EMERGENCY_CASES)
            .doc(finalCaseId) as DocumentReference<EmergencyCaseDocument>;

          const caseDoc: EmergencyCaseDocument = {
            eventId: input.eventId,
            caseId: finalCaseId,
            studentUid,
            tripId: input.tripId,
            emergencyType: input.emergencyType,
            triggeredAt: Timestamp.fromMillis(input.triggeredAtMs),
            ...(input.latitude !== undefined && input.longitude !== undefined
              ? {
                  latitude: input.latitude,
                  longitude: input.longitude,
                }
              : {}),
            status: "new",
            tripLockRequired,
            parentSnapshotAt: recordedAt,
            snapshotPolicyVersion: EMERGENCY_SNAPSHOT_POLICY_VERSION,
            snapshotProvenance,
            notificationEligibility,
            createdAt: recordedAt,
            updatedAt: recordedAt,
            seenAt: null,
            seenByParentUid: null,
            acknowledgedAt: null,
            acknowledgedByParentUid: null,
            resolvedAt: null,
            resolvedByParentUid: null,
            repeatCount: 1,
            lastRepeatedAt: null,
            lastEventId: input.eventId,
          };

          tx.create(newCaseRef, caseDoc);
        }

        // Clean up Student active/pending arrays
        const currentActive = candidateCaseIds.filter((id) => !staleResolvedCaseIds.includes(id));
        if (!currentActive.includes(finalCaseId) && tripLockRequired) {
          currentActive.push(finalCaseId);
        }

        const studentUpdatePayload: DocumentData = {
          activeEmergencyCaseIds: currentActive,
          updatedAt: recordedAt,
        };

        if (tripLockRequired) {
          studentUpdatePayload.pendingEmergencyEventIds = FieldValue.arrayUnion(input.eventId);
          studentUpdatePayload.lastPendingEmergencyEventId = input.eventId;
        }

        tx.update(studentRef, studentUpdatePayload);

        return {
          ok: true,
          data: {
            eventId: input.eventId,
            caseId: finalCaseId,
            studentUid,
            tripLockRequired,
            snapshotPolicyVersion: EMERGENCY_SNAPSHOT_POLICY_VERSION,
            snapshotProvenance,
            notificationEligibility,
            recordedAt: recordedAt.toMillis(),
            recordingOutcome: "recorded",
            repeatCount,
            isRepeated,
          },
        };
      }
    );
  }
);
