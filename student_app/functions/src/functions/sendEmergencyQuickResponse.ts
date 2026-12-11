import { DocumentReference, getFirestore, Timestamp } from "firebase-admin/firestore";
import { onCall } from "firebase-functions/v2/https";
import {
  COLLECTIONS,
  getCallableOptions,
  PUSH_DELIVERY_LIMITS,
  QUICK_RESPONSE_LIMITS,
  SUBCOLLECTIONS,
} from "../config";
import {
  EmergencyCaseDocument,
  EmergencyQuickResponseDocument,
  ParentProfileDocument,
  PushOutboxDocument,
  SendEmergencyQuickResponseResponse,
  StudentLinkStateDocument,
} from "../types";
import { computeQuickResponseId } from "../utils/crypto";
import {
  buildIncrementedRateLimit,
  emergencyResponseBucketKey,
  getRateLimitRef,
  isRateLimitExceeded,
} from "../utils/rateLimit";
import { runOutcomeTransaction } from "../utils/transactions";
import {
  requireAuthenticatedUid,
  SendEmergencyQuickResponseInput,
  validateSendEmergencyQuickResponseInput,
} from "../utils/validation";

function matchesExistingResponse(
  existing: EmergencyQuickResponseDocument,
  input: SendEmergencyQuickResponseInput,
  parentUid: string,
  studentUid: string,
  eventId: string
): boolean {
  return (
    existing.caseId === input.caseId &&
    existing.eventId === eventId &&
    existing.studentUid === studentUid &&
    existing.parentUid === parentUid &&
    existing.messageType === input.messageType &&
    existing.presetKey === input.presetKey &&
    existing.body === input.body &&
    existing.clientRequestId === input.clientRequestId
  );
}

function toReceipt(
  doc: EmergencyQuickResponseDocument,
  outcome: SendEmergencyQuickResponseResponse["outcome"]
): SendEmergencyQuickResponseResponse {
  return {
    responseId: doc.responseId,
    caseId: doc.caseId,
    eventId: doc.eventId,
    studentUid: doc.studentUid,
    parentUid: doc.parentUid,
    parentNameSnapshot: doc.parentNameSnapshot,
    messageType: doc.messageType,
    presetKey: doc.presetKey,
    body: doc.body,
    clientRequestId: doc.clientRequestId,
    createdAt: doc.createdAt.toMillis(),
    outcome,
  };
}

/**
 * Persists a server-authorized Parent Quick Response under
 * `emergency_cases/{caseId}/responses/{responseId}`.
 *
 * - Derives `parentUid` exclusively from verified Firebase Auth UID.
 * - Derives `studentUid`, `eventId`, and `parentNameSnapshot` from authoritative backend docs.
 * - Verifies active Parent membership on `students/{studentUid}.activeParentUids`.
 * - Rejects Student self-send, missing/revoked links, and resolved cases.
 * - Enforces deterministic idempotency without consuming rate-limit quota on replay.
 * - Enforces per-Parent, per-Case rate limit (10 responses per 5 minutes).
 * - Never mutates emergency lifecycle status or Student trip-lock arrays.
 */
export const sendEmergencyQuickResponse = onCall(
  getCallableOptions(),
  async (request): Promise<SendEmergencyQuickResponseResponse> => {
    const parentUid = requireAuthenticatedUid(request);
    const input = validateSendEmergencyQuickResponseInput(request.data);

    const db = getFirestore();
    const responseId = computeQuickResponseId(
      input.caseId,
      parentUid,
      input.clientRequestId
    );
    const bucketKey = emergencyResponseBucketKey(parentUid, input.caseId);

    const caseRef = db
      .collection(COLLECTIONS.EMERGENCY_CASES)
      .doc(input.caseId) as DocumentReference<EmergencyCaseDocument>;
    const responseRef = caseRef
      .collection(SUBCOLLECTIONS.EMERGENCY_CASE_RESPONSES)
      .doc(responseId) as DocumentReference<EmergencyQuickResponseDocument>;
    const parentProfileRef = db
      .collection(COLLECTIONS.PARENTS)
      .doc(parentUid) as DocumentReference<ParentProfileDocument>;
    const rateLimitRef = getRateLimitRef(db, bucketKey);

    return runOutcomeTransaction<SendEmergencyQuickResponseResponse>(
      db,
      async (tx) => {
        const nowMs = Date.now();
        const now = Timestamp.fromMillis(nowMs);

        // Phase 1A: Initial parallel reads (all reads before any writes).
        const [caseSnap, responseSnap, parentProfileSnap, rateLimitSnap] =
          await Promise.all([
            tx.get(caseRef),
            tx.get(responseRef),
            tx.get(parentProfileRef),
            tx.get(rateLimitRef),
          ]);

        if (!caseSnap.exists) {
          return {
            ok: false,
            code: "not-found",
            message: "Emergency case not found.",
          };
        }

        const caseData = caseSnap.data()!;
        const studentUid =
          typeof caseData.studentUid === "string"
            ? caseData.studentUid.trim()
            : "";
        if (!studentUid) {
          return {
            ok: false,
            code: "failed-precondition",
            message: "Emergency case is missing an authoritative student owner.",
          };
        }

        if (parentUid === studentUid) {
          return {
            ok: false,
            code: "permission-denied",
            message: "Students cannot send Parent Quick Responses.",
          };
        }

        const eventId =
          typeof caseData.eventId === "string" &&
          caseData.eventId.trim().length > 0
            ? caseData.eventId.trim()
            : input.caseId;

        // Phase 1B: Read authoritative Student document (still before any writes).
        const studentRef = db
          .collection(COLLECTIONS.STUDENTS)
          .doc(studentUid) as DocumentReference<StudentLinkStateDocument>;
        const studentSnap = await tx.get(studentRef);
        const studentData = studentSnap.exists ? studentSnap.data() : undefined;
        const activeParents = Array.isArray(studentData?.activeParentUids)
          ? studentData.activeParentUids
          : [];

        if (!activeParents.includes(parentUid)) {
          return {
            ok: false,
            code: "permission-denied",
            message:
              "Only an active linked parent can send a quick response for this emergency.",
          };
        }

        // Idempotency check BEFORE rate-limit check so retries do not consume quota.
        if (responseSnap.exists) {
          const existing = responseSnap.data()!;
          if (
            !matchesExistingResponse(
              existing,
              input,
              parentUid,
              studentUid,
              eventId
            )
          ) {
            return {
              ok: false,
              code: "already-exists",
              message:
                "A quick response with this clientRequestId already exists with different content.",
            };
          }
          return {
            ok: true,
            data: toReceipt(existing, "already_recorded"),
          };
        }

        if (caseData.status === "resolved") {
          return {
            ok: false,
            code: "failed-precondition",
            message:
              "Cannot send a quick response to a resolved emergency case.",
          };
        }

        if (
          isRateLimitExceeded(
            rateLimitSnap,
            nowMs,
            QUICK_RESPONSE_LIMITS.MAX_RESPONSES_PER_WINDOW
          )
        ) {
          return {
            ok: false,
            code: "resource-exhausted",
            message:
              "Quick response rate limit exceeded. Please wait a few minutes before sending another message.",
          };
        }

        const rawParentName = parentProfileSnap.exists
          ? parentProfileSnap.data()?.fullName
          : undefined;
        const parentNameSnapshot =
          typeof rawParentName === "string" && rawParentName.trim().length > 0
            ? rawParentName.trim()
            : QUICK_RESPONSE_LIMITS.DEFAULT_PARENT_NAME;

        const responseDoc: EmergencyQuickResponseDocument = {
          responseId,
          caseId: input.caseId,
          eventId,
          studentUid,
          parentUid,
          parentNameSnapshot,
          messageType: input.messageType,
          presetKey: input.presetKey,
          body: input.body,
          clientRequestId: input.clientRequestId,
          createdAt: now,
        };

        const outboxRef = db
          .collection(COLLECTIONS.PUSH_OUTBOX)
          .doc(responseId) as DocumentReference<PushOutboxDocument>;
        const outboxDoc: PushOutboxDocument = {
          responseId,
          caseId: input.caseId,
          eventId,
          studentUid,
          status: "pending",
          createdAt: now,
          expiresAt: Timestamp.fromMillis(
            nowMs + PUSH_DELIVERY_LIMITS.FRESHNESS_WINDOW_MS
          ),
          updatedAt: now,
        };

        // Phase 2: Atomic writes (never mutate emergency_cases or students).
        tx.create(responseRef, responseDoc);
        tx.create(outboxRef, outboxDoc);
        tx.set(
          rateLimitRef,
          buildIncrementedRateLimit(
            bucketKey,
            rateLimitSnap,
            nowMs,
            QUICK_RESPONSE_LIMITS.RATE_LIMIT_WINDOW_MS
          )
        );

        return {
          ok: true,
          data: toReceipt(responseDoc, "created"),
        };
      }
    );
  }
);
