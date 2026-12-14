import {
  DocumentReference,
  FieldPath,
  Firestore,
  Timestamp,
} from "firebase-admin/firestore";
import {
  COLLECTIONS,
  EMERGENCY_PROMOTION_LIMITS,
  EMERGENCY_SNAPSHOT_POLICY_VERSION,
  PUSH_DELIVERY_LIMITS,
} from "../config";
import {
  EmergencyCaseDocument,
  EmergencyEventDocument,
  EmergencyNotificationEligibility,
  EmergencyParentLinkSnapshot,
  EmergencySnapshotProvenance,
  PushNotificationType,
  PushOutboxDocument,
  StudentLinkStateDocument,
} from "../types";
import { computeEmergencyParentOutboxId, computePairId } from "./crypto";

export interface RawEmergencyEventData {
  userId?: unknown;
  tripId?: unknown;
  emergencyType?: unknown;
  triggeredAt?: unknown;
  latitude?: unknown;
  longitude?: unknown;
  tripLockRequired?: unknown;
  parentSnapshotAt?: unknown;
  snapshotPolicyVersion?: unknown;
  snapshotProvenance?: unknown;
  notificationEligibility?: unknown;
  parentLinkSnapshots?: unknown;
  promotionStatus?: unknown;
  promotionAttemptCount?: unknown;
  nextRetryAt?: unknown;
  recordedAt?: unknown;
}

export interface EmergencyPromotionOptions {
  nowProvider?: () => number;
  /** Optional test hook invoked inside the promotion transaction before writes. */
  beforeTransactionCommit?: (eventId: string) => Promise<void>;
}

export type EmergencyPromotionOutcome =
  | "promoted"
  | "already_promoted"
  | "failed_permanent"
  | "noop";

export interface EmergencyReconciliationSummary {
  scanned: number;
  promoted: number;
  alreadyPromoted: number;
  failedPermanent: number;
  retryScheduled: number;
}

function parseOptionalCoordinate(value: unknown): number | null {
  if (typeof value === "number" && Number.isFinite(value)) {
    return value;
  }
  return null;
}

function extractValidPairedCoordinates(
  rawLat: unknown,
  rawLng: unknown
): { latitude: number; longitude: number } | null {
  const lat = parseOptionalCoordinate(rawLat);
  const lng = parseOptionalCoordinate(rawLng);
  if (lat === null || lng === null) return null;
  if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return null;
  return { latitude: lat, longitude: lng };
}

export function computeEmergencyPromotionBackoffMs(attemptCount: number): number {
  const exponent = Math.max(0, attemptCount - 1);
  const delay = EMERGENCY_PROMOTION_LIMITS.RETRY_BASE_DELAY_MS * Math.pow(2, exponent);
  return Math.min(delay, EMERGENCY_PROMOTION_LIMITS.RETRY_MAX_DELAY_MS);
}

interface ValidatedEventForPromotion {
  studentUid: string;
  tripId: string;
  emergencyType: string;
  triggeredAt: Timestamp;
  coords: { latitude: number; longitude: number } | null;
  tripLockRequired: boolean;
  parentSnapshotAt: Timestamp;
  snapshotProvenance: EmergencySnapshotProvenance | null;
  notificationEligibility: EmergencyNotificationEligibility | null;
  parentLinkSnapshots: EmergencyParentLinkSnapshot[];
  hasManagedPromotionState: boolean;
}

function validateEventForPromotion(
  eventId: string,
  data: RawEmergencyEventData
): { ok: true; value: ValidatedEventForPromotion } | { ok: false; code: string } {
  if (!eventId || !eventId.trim()) {
    return { ok: false, code: "invalid_event_id" };
  }
  const studentUid = typeof data.userId === "string" ? data.userId.trim() : "";
  if (!studentUid) {
    return { ok: false, code: "missing_user_id" };
  }
  if (
    data.snapshotPolicyVersion !== EMERGENCY_SNAPSHOT_POLICY_VERSION ||
    typeof data.tripLockRequired !== "boolean" ||
    !(data.parentSnapshotAt instanceof Timestamp) ||
    !(data.recordedAt instanceof Timestamp)
  ) {
    return { ok: false, code: "missing_trusted_snapshot" };
  }

  let snapshotProvenance: EmergencySnapshotProvenance | null = null;
  if (data.snapshotProvenance !== undefined) {
    if (
      data.snapshotProvenance !== "server_recorded_online" &&
      data.snapshotProvenance !== "offline_delayed_unverified"
    ) {
      return { ok: false, code: "invalid_snapshot_provenance" };
    }
    snapshotProvenance = data.snapshotProvenance;
  }

  let notificationEligibility: EmergencyNotificationEligibility | null = null;
  if (data.notificationEligibility !== undefined) {
    if (
      data.notificationEligibility !== "eligible" &&
      data.notificationEligibility !== "no_active_parents" &&
      data.notificationEligibility !==
        "suppressed_offline_unverifiable_event_time"
    ) {
      return { ok: false, code: "invalid_notification_eligibility" };
    }
    notificationEligibility = data.notificationEligibility;
  }

  const parentLinkSnapshots: EmergencyParentLinkSnapshot[] = [];
  if (data.parentLinkSnapshots !== undefined) {
    if (!Array.isArray(data.parentLinkSnapshots)) {
      return { ok: false, code: "malformed_parent_link_snapshots" };
    }
    const seenParents = new Set<string>();
    for (const item of data.parentLinkSnapshots) {
      if (typeof item !== "object" || item === null) {
        return { ok: false, code: "malformed_parent_link_snapshots" };
      }
      const rec = item as Record<string, unknown>;
      const parentUid =
        typeof rec.parentUid === "string" ? rec.parentUid.trim() : "";
      const pairId = typeof rec.pairId === "string" ? rec.pairId.trim() : "";
      const attemptId =
        typeof rec.attemptId === "string" ? rec.attemptId.trim() : "";
      if (
        !parentUid ||
        !pairId ||
        !attemptId ||
        pairId !== computePairId(studentUid, parentUid)
      ) {
        return { ok: false, code: "malformed_parent_link_snapshots" };
      }
      if (!seenParents.has(parentUid)) {
        seenParents.add(parentUid);
        parentLinkSnapshots.push({ parentUid, pairId, attemptId });
      }
    }
  }

  const tripId = typeof data.tripId === "string" ? data.tripId.trim() : "";
  const emergencyType =
    typeof data.emergencyType === "string" &&
    data.emergencyType.trim().length > 0
      ? data.emergencyType.trim()
      : "SOS";
  const triggeredAt =
    data.triggeredAt instanceof Timestamp
      ? data.triggeredAt
      : Timestamp.fromMillis(Date.now());
  const coords = extractValidPairedCoordinates(data.latitude, data.longitude);
  const hasManagedPromotionState = data.promotionStatus !== undefined;

  return {
    ok: true,
    value: {
      studentUid,
      tripId,
      emergencyType,
      triggeredAt,
      coords,
      tripLockRequired: data.tripLockRequired,
      parentSnapshotAt: data.parentSnapshotAt,
      snapshotProvenance,
      notificationEligibility,
      parentLinkSnapshots,
      hasManagedPromotionState,
    },
  };
}

function buildParentEmergencyOutbox(
  outboxId: string,
  eventId: string,
  validated: ValidatedEventForPromotion,
  snap: EmergencyParentLinkSnapshot,
  now: Timestamp,
  nowMs: number
): PushOutboxDocument {
  const notificationType: PushNotificationType =
    validated.emergencyType === "TIMEOUT_ESCALATION"
      ? "student_emergency_timeout"
      : "student_emergency_sos";
  return {
    outboxId,
    notificationType,
    senderRole: "student",
    recipientRole: "parent",
    recipientUid: snap.parentUid,
    parentUid: snap.parentUid,
    tripId: validated.tripId || null,
    expectedPairId: snap.pairId,
    expectedLinkAttemptId: snap.attemptId,
    responseId: outboxId,
    caseId: eventId,
    eventId,
    studentUid: validated.studentUid,
    status: "pending",
    createdAt: now,
    expiresAt: Timestamp.fromMillis(
      nowMs + PUSH_DELIVERY_LIMITS.FRESHNESS_WINDOW_MS
    ),
    updatedAt: now,
  };
}

async function markPermanentPromotionFailure(
  db: Firestore,
  eventRef: DocumentReference<EmergencyEventDocument>,
  errorCode: string,
  nowProvider: () => number
): Promise<void> {
  await db.runTransaction(async (tx) => {
    const snap = await tx.get(eventRef);
    if (!snap.exists) return;
    const cur = snap.data()!;
    // Preserve legacy documents that do not participate in Phase 2 promotion
    // state tracking, and never overwrite an already-promoted event.
    if (cur.promotionStatus !== "pending") return;
    tx.update(eventRef, {
      promotionStatus: "failed_permanent",
      promotionErrorCode: errorCode,
    });
  });
}

export async function recordRetryablePromotionFailure(
  db: Firestore,
  eventId: string,
  error: unknown,
  nowProvider: () => number = Date.now
): Promise<void> {
  const eventRef = db
    .collection(COLLECTIONS.EMERGENCY_EVENTS)
    .doc(eventId) as DocumentReference<EmergencyEventDocument>;
  const errorCode =
    typeof error === "object" &&
    error !== null &&
    "code" in error &&
    typeof (error as { code?: unknown }).code === "string"
      ? (error as { code: string }).code
      : "transient_promotion_error";

  await db.runTransaction(async (tx) => {
    const snap = await tx.get(eventRef);
    if (!snap.exists) return;
    const cur = snap.data()!;
    // Guard: never overwrite a concurrently promoted or permanently failed event.
    if (cur.promotionStatus !== "pending") return;

    const nowMs = nowProvider();
    const nextAttemptCount = (cur.promotionAttemptCount ?? 0) + 1;
    const delayMs = computeEmergencyPromotionBackoffMs(nextAttemptCount);
    tx.update(eventRef, {
      promotionAttemptCount: nextAttemptCount,
      nextRetryAt: Timestamp.fromMillis(nowMs + delayMs),
      promotionErrorCode: errorCode,
    });
  });
}

/**
 * Shared atomic, idempotent emergency promoter used by both
 * `onEmergencyEventCreated` and `reconcilePendingEmergencyEvents`.
 *
 * Atomically creates `emergency_cases/{eventId}`, updates Student lock arrays
 * according to the immutable Option A `tripLockRequired` snapshot, creates
 * deterministic Parent FCM outboxes (`emg_${sha256(...)}`) strictly from
 * `parentLinkSnapshots` for online-contemporaneous emergencies, and transitions
 * `promotionStatus` from `pending` -> `promoted`.
 */
export async function promoteEmergencyEvent(
  db: Firestore,
  eventId: string,
  options: EmergencyPromotionOptions = {},
  fallbackEventData?: RawEmergencyEventData
): Promise<EmergencyPromotionOutcome> {
  const nowProvider = options.nowProvider ?? Date.now;
  const eventRef = db
    .collection(COLLECTIONS.EMERGENCY_EVENTS)
    .doc(eventId) as DocumentReference<EmergencyEventDocument>;
  const caseRef = db
    .collection(COLLECTIONS.EMERGENCY_CASES)
    .doc(eventId) as DocumentReference<EmergencyCaseDocument>;

  // Preliminary read (outside transaction) only to validate permanent errors
  // cleanly and identify studentUid + deterministic outbox refs.
  const preEventSnap = await eventRef.get();
  const rawData: RawEmergencyEventData | undefined = preEventSnap.exists
    ? (preEventSnap.data() as unknown as RawEmergencyEventData)
    : fallbackEventData;
  if (!rawData) {
    return "noop";
  }

  if (rawData.promotionStatus !== undefined && rawData.promotionStatus !== "pending") {
    return rawData.promotionStatus === "promoted" ? "already_promoted" : "failed_permanent";
  }

  const validation = validateEventForPromotion(eventId, rawData);
  if (!validation.ok) {
    if (preEventSnap.exists && rawData.promotionStatus === "pending") {
      await markPermanentPromotionFailure(
        db,
        eventRef,
        validation.code,
        nowProvider
      );
      return "failed_permanent";
    }
    console.warn(
      "Emergency event has no trusted Parent snapshot; preserving it without creating a case.",
      { eventId, studentUid: typeof rawData.userId === "string" ? rawData.userId : "" }
    );
    return "noop";
  }

  const validated = validation.value;
  const studentRef = db
    .collection(COLLECTIONS.STUDENTS)
    .doc(validated.studentUid) as DocumentReference<StudentLinkStateDocument>;

  const eligibleSnapshots =
    validated.snapshotProvenance === "server_recorded_online" &&
    validated.notificationEligibility !==
      "suppressed_offline_unverifiable_event_time"
      ? validated.parentLinkSnapshots
      : [];

  return db.runTransaction<EmergencyPromotionOutcome>(async (tx) => {
    const nowMs = nowProvider();
    const now = Timestamp.fromMillis(nowMs);

    // READ PHASE: All tx.get() calls must complete before ANY tx.set/update/create calls!
    const txEventSnap = await tx.get(eventRef);
    const caseSnap = await tx.get(caseRef);
    const studentSnap = await tx.get(studentRef);

    const actualCaseId = caseSnap.exists
      ? (caseSnap.data()?.caseId as string | undefined) ||
        (caseSnap.data()?.eventId as string | undefined) ||
        eventId
      : eventId;

    const outboxTargets = eligibleSnapshots.map((snap) => {
      const outboxId = computeEmergencyParentOutboxId(actualCaseId, snap.parentUid);
      const outboxRef = db
        .collection(COLLECTIONS.PUSH_OUTBOX)
        .doc(outboxId) as DocumentReference<PushOutboxDocument>;
      return { snap, outboxId, outboxRef };
    });

    const outboxSnaps = await Promise.all(
      outboxTargets.map((t) => tx.get(t.outboxRef))
    );

    if (options.beforeTransactionCommit) {
      await options.beforeTransactionCommit(eventId);
    }

    const txEventData = txEventSnap.exists
      ? (txEventSnap.data() as unknown as RawEmergencyEventData)
      : rawData;
    const isManagedPending =
      txEventSnap.exists && txEventData.promotionStatus === "pending";

    if (txEventSnap.exists && txEventData.promotionStatus === "failed_permanent") {
      return "failed_permanent";
    }

    if (txEventSnap.exists && txEventData.promotionStatus !== "pending") {
      return "already_promoted";
    }

    const studentData = studentSnap.exists ? studentSnap.data() : undefined;
    const currentPending = Array.isArray(studentData?.pendingEmergencyEventIds)
      ? studentData.pendingEmergencyEventIds
      : [];
    const nextPending = currentPending.filter((id) => id !== eventId);

    // WRITE PHASE: Strictly after ALL reads above!

    if (caseSnap.exists) {
      const caseData = caseSnap.data()!;
      if (studentSnap.exists) {
        const currentActive = Array.isArray(studentData?.activeEmergencyCaseIds)
          ? studentData.activeEmergencyCaseIds
          : [];
        const shouldBeActive =
          caseData.tripLockRequired === true && caseData.status !== "resolved";
        const nextActive = shouldBeActive
          ? currentActive.includes(eventId)
            ? currentActive
            : [...currentActive, eventId]
          : currentActive.filter((id) => id !== eventId);
        const lockArraysChanged =
          nextPending.length !== currentPending.length ||
          nextActive.length !== currentActive.length;
        if (lockArraysChanged) {
          tx.set(
            studentRef,
            {
              studentUid: validated.studentUid,
              pendingEmergencyEventIds: nextPending,
              activeEmergencyCaseIds: nextActive,
              updatedAt: now,
            },
            { merge: true }
          );
        }
      }

      // If case is not resolved, idempotently ensure any missing Parent outboxes exist.
      if (caseData.status !== "resolved") {
        for (let i = 0; i < outboxTargets.length; i++) {
          if (!outboxSnaps[i].exists) {
            const { snap, outboxId, outboxRef } = outboxTargets[i];
            tx.create(
              outboxRef,
              buildParentEmergencyOutbox(outboxId, actualCaseId, validated, snap, now, nowMs)
            );
          }
        }
      }

      if (isManagedPending) {
        tx.update(eventRef, {
          promotionStatus: "promoted",
          promotedAt: now,
          promotionErrorCode: null,
        });
        return "promoted";
      }
      return "already_promoted";
    }

    // Create case, update Student locks, create deterministic Parent outboxes,
    // and mark event promoted in a single atomic transaction.
    const caseDoc: EmergencyCaseDocument = {
      eventId,
      studentUid: validated.studentUid,
      tripId: validated.tripId,
      emergencyType: validated.emergencyType,
      triggeredAt: validated.triggeredAt,
      ...(validated.coords
        ? {
            latitude: validated.coords.latitude,
            longitude: validated.coords.longitude,
          }
        : {}),
      status: "new",
      tripLockRequired: validated.tripLockRequired,
      parentSnapshotAt: validated.parentSnapshotAt,
      snapshotPolicyVersion: EMERGENCY_SNAPSHOT_POLICY_VERSION,
      ...(validated.snapshotProvenance
        ? { snapshotProvenance: validated.snapshotProvenance }
        : {}),
      ...(validated.notificationEligibility
        ? { notificationEligibility: validated.notificationEligibility }
        : {}),
      createdAt: now,
      updatedAt: now,
      seenAt: null,
      seenByParentUid: null,
      acknowledgedAt: null,
      acknowledgedByParentUid: null,
      resolvedAt: null,
      resolvedByParentUid: null,
    };

    tx.set(caseRef, caseDoc);

    if (studentSnap.exists) {
      const currentActiveCases = Array.isArray(studentData?.activeEmergencyCaseIds)
        ? studentData.activeEmergencyCaseIds
        : [];
      const nextActiveCases =
        validated.tripLockRequired && !currentActiveCases.includes(eventId)
          ? [...currentActiveCases, eventId]
          : currentActiveCases;

      tx.set(
        studentRef,
        {
          studentUid: validated.studentUid,
          pendingEmergencyEventIds: nextPending,
          activeEmergencyCaseIds: nextActiveCases,
          updatedAt: now,
        },
        { merge: true }
      );
    }

    for (let i = 0; i < outboxTargets.length; i++) {
      if (!outboxSnaps[i].exists) {
        const { snap, outboxId, outboxRef } = outboxTargets[i];
        tx.create(
          outboxRef,
          buildParentEmergencyOutbox(outboxId, actualCaseId, validated, snap, now, nowMs)
        );
      }
    }

    if (isManagedPending) {
      tx.update(eventRef, {
        promotionStatus: "promoted",
        promotedAt: now,
        promotionErrorCode: null,
      });
    }

    return "promoted";
  });
}

/**
 * Starvation-free bounded due-event reconciler for pending emergency promotions.
 *
 * Queries at most `RECONCILIATION_BATCH_SIZE` (20) due events ordered by
 * `(nextRetryAt ASC, __name__ ASC)` without holding a cursor over mutating
 * fields. Retryable failures advance `nextRetryAt` into the future so failing
 * items immediately exit the due set and cannot starve newer emergencies.
 * Imposes NO arbitrary 10-minute cutoff on valid emergency events.
 */
export async function reconcileDuePendingEmergencyEvents(
  db: Firestore,
  options: EmergencyPromotionOptions = {}
): Promise<EmergencyReconciliationSummary> {
  const nowProvider = options.nowProvider ?? Date.now;
  const now = Timestamp.fromMillis(nowProvider());

  const dueSnap = await db
    .collection(COLLECTIONS.EMERGENCY_EVENTS)
    .where("promotionStatus", "==", "pending")
    .where("nextRetryAt", "<=", now)
    .orderBy("nextRetryAt", "asc")
    .orderBy(FieldPath.documentId(), "asc")
    .limit(EMERGENCY_PROMOTION_LIMITS.RECONCILIATION_BATCH_SIZE)
    .get();

  const summary: EmergencyReconciliationSummary = {
    scanned: dueSnap.size,
    promoted: 0,
    alreadyPromoted: 0,
    failedPermanent: 0,
    retryScheduled: 0,
  };

  for (const docSnap of dueSnap.docs) {
    try {
      const outcome = await promoteEmergencyEvent(db, docSnap.id, options);
      if (outcome === "promoted") {
        summary.promoted++;
      } else if (outcome === "already_promoted") {
        summary.alreadyPromoted++;
      } else if (outcome === "failed_permanent") {
        summary.failedPermanent++;
      }
    } catch (error) {
      await recordRetryablePromotionFailure(db, docSnap.id, error, nowProvider);
      summary.retryScheduled++;
    }
  }

  return summary;
}
