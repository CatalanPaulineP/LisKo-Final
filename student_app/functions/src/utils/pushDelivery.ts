import {
  DocumentReference,
  FieldPath,
  Firestore,
  Timestamp,
} from "firebase-admin/firestore";
import { getMessaging } from "firebase-admin/messaging";
import {
  COLLECTIONS,
  PUSH_DELIVERY_LIMITS,
  SUBCOLLECTIONS,
} from "../config";
import {
  AccountLinkDocument,
  EmergencyCaseDocument,
  FcmTokenAppRole,
  FcmTokenDocument,
  FcmTokenGenerationDocument,
  PushDeliveryDocument,
  PushDeliveryStatus,
  PushNotificationType,
  PushOutboxDocument,
  PushRecoveryJobDocument,
  StudentLinkStateDocument,
} from "../types";
import {
  computePairId,
  computePushRecoveryJobId,
  generateAttemptId,
  safeStringEqual,
} from "./crypto";

/**
 * Thrown when another worker currently holds an unexpired lease on a
 * delivery or recovery job. Throwing causes Eventarc (`retry: true`) to
 * redeliver with exponential backoff until the lease expires.
 */
export class LeaseContentionError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "LeaseContentionError";
  }
}

/**
 * Thrown on transient FCM failures so Eventarc retries the per-device delivery.
 */
export class TransientPushError extends Error {
  constructor(
    public readonly errorCode: string,
    message: string
  ) {
    super(message);
    this.name = "TransientPushError";
  }
}

export interface FcmSendPayload {
  token: string;
  title: string;
  body: string;
  channelId: string;
  tag: string;
  data: Record<string, string>;
}

function resolveOutboxRecipientUid(outbox: PushOutboxDocument): string {
  return outbox.recipientUid ?? outbox.studentUid;
}

function resolveOutboxRecipientRole(outbox: PushOutboxDocument): FcmTokenAppRole {
  return outbox.recipientRole ?? "student";
}

function resolveOutboxNotificationType(
  outbox: PushOutboxDocument
): PushNotificationType {
  return outbox.notificationType ?? "parent_quick_response";
}

function resolveDeliveryRecipientUid(delivery: PushDeliveryDocument): string {
  return delivery.recipientUid ?? delivery.studentUid;
}

function resolveDeliveryRecipientRole(
  delivery: PushDeliveryDocument
): FcmTokenAppRole {
  return delivery.recipientRole ?? "student";
}

function resolveDeliveryNotificationType(
  delivery: PushDeliveryDocument
): PushNotificationType {
  return delivery.notificationType ?? "parent_quick_response";
}

function resolveRecoveryRecipientUid(job: PushRecoveryJobDocument): string {
  return job.recipientUid ?? job.studentUid;
}

function resolveRecoveryRecipientRole(
  job: PushRecoveryJobDocument
): FcmTokenAppRole {
  return job.recipientRole ?? "student";
}

function isEmergencyNotificationType(type: PushNotificationType): boolean {
  return (
    type === "student_emergency_sos" || type === "student_emergency_timeout"
  );
}

/**
 * Builds a strictly generic lock-screen-safe FCM payload for each supported
 * notification type. Never includes Student name, phone number, destination,
 * precise location, or emergency message body.
 */
function buildGenericFcmPayload(
  delivery: PushDeliveryDocument,
  rawToken: string
): FcmSendPayload {
  const notificationType = resolveDeliveryNotificationType(delivery);
  const tag = delivery.outboxId ?? delivery.responseId;

  if (notificationType === "student_emergency_sos") {
    return {
      token: rawToken,
      title: PUSH_DELIVERY_LIMITS.PARENT_EMERGENCY_SOS_TITLE,
      body: PUSH_DELIVERY_LIMITS.PARENT_EMERGENCY_BODY,
      channelId: PUSH_DELIVERY_LIMITS.PARENT_EMERGENCY_CHANNEL_ID,
      tag,
      data: {
        type: "student_emergency_sos",
        studentUid: delivery.studentUid,
        caseId: delivery.caseId,
        eventId: delivery.eventId,
      },
    };
  }

  if (notificationType === "student_emergency_timeout") {
    return {
      token: rawToken,
      title: PUSH_DELIVERY_LIMITS.PARENT_EMERGENCY_TIMEOUT_TITLE,
      body: PUSH_DELIVERY_LIMITS.PARENT_EMERGENCY_BODY,
      channelId: PUSH_DELIVERY_LIMITS.PARENT_EMERGENCY_CHANNEL_ID,
      tag,
      data: {
        type: "student_emergency_timeout",
        studentUid: delivery.studentUid,
        caseId: delivery.caseId,
        eventId: delivery.eventId,
      },
    };
  }

  if (notificationType === "student_safe_arrival") {
    return {
      token: rawToken,
      title: PUSH_DELIVERY_LIMITS.PARENT_ARRIVAL_TITLE,
      body: PUSH_DELIVERY_LIMITS.PARENT_ARRIVAL_BODY,
      channelId: PUSH_DELIVERY_LIMITS.PARENT_ARRIVAL_CHANNEL_ID,
      tag,
      data: {
        type: "student_safe_arrival",
        studentUid: delivery.studentUid,
        tripId: delivery.tripId ?? "",
      },
    };
  }

  return {
    token: rawToken,
    title: PUSH_DELIVERY_LIMITS.NOTIFICATION_TITLE,
    body: PUSH_DELIVERY_LIMITS.NOTIFICATION_BODY,
    channelId: PUSH_DELIVERY_LIMITS.NOTIFICATION_CHANNEL_ID,
    tag: delivery.responseId,
    data: {
      type: "parent_quick_response",
      caseId: delivery.caseId,
      eventId: delivery.eventId,
      responseId: delivery.responseId,
    },
  };
}

function buildDeliveryDocument(
  outboxId: string,
  outbox: PushOutboxDocument,
  tokenHash: string,
  expectedOwnershipGeneration: number,
  now: Timestamp
): PushDeliveryDocument {
  const recipientUid = resolveOutboxRecipientUid(outbox);
  const recipientRole = resolveOutboxRecipientRole(outbox);
  const notificationType = resolveOutboxNotificationType(outbox);
  return {
    outboxId,
    notificationType,
    recipientRole,
    recipientUid,
    parentUid: outbox.parentUid ?? (recipientRole === "parent" ? recipientUid : null),
    tripId: outbox.tripId ?? null,
    expectedPairId: outbox.expectedPairId ?? null,
    expectedLinkAttemptId: outbox.expectedLinkAttemptId ?? null,
    responseId: outbox.responseId,
    caseId: outbox.caseId,
    eventId: outbox.eventId,
    tokenHash,
    studentUid: outbox.studentUid,
    expectedOwnershipGeneration,
    status: "pending",
    attemptCount: 0,
    activeAttemptId: null,
    leaseExpiresAt: null,
    lastErrorCode: null,
    submittedAt: null,
    createdAt: now,
    expiresAt: outbox.expiresAt,
    updatedAt: now,
  };
}

export type FcmSendOutcome =
  | { ok: true; messageId: string; suppressed?: false }
  | { ok: true; suppressed: true; reason: "suppressed_emulator" }
  | { ok: false; code: string; message: string; permanent: boolean };

export type MessagingSender = (
  payload: FcmSendPayload
) => Promise<FcmSendOutcome>;

const PERMANENT_FCM_ERROR_CODES = new Set([
  "messaging/registration-token-not-registered",
  "messaging/invalid-registration-token",
  "messaging/mismatched-credential",
  "messaging/invalid-argument",
]);

export function isPermanentFcmErrorCode(code: string): boolean {
  return PERMANENT_FCM_ERROR_CODES.has(code);
}

export const defaultMessagingSender: MessagingSender = async (
  payload: FcmSendPayload
): Promise<FcmSendOutcome> => {
  const isSilentPushEmulator =
    process.env.SILENT_PUSH_EMULATOR === "true" ||
    process.env.FUNCTIONS_EMULATOR === "true";

  if (isSilentPushEmulator) {
    console.log(
      `[EMULATOR-MOCK-FCM] Suppressing external FCM dispatch for type: ${payload.data?.type ?? "unknown"} (status: SUPPRESSED_EMULATOR)`
    );
    return { ok: true, suppressed: true, reason: "suppressed_emulator" };
  }

  try {
    const messageId = await getMessaging().send({
      token: payload.token,
      notification: {
        title: payload.title,
        body: payload.body,
      },
      data: payload.data,
      android: {
        priority: "high",
        notification: {
          channelId: payload.channelId,
          tag: payload.tag,
        },
      },
    });
    return { ok: true, messageId };
  } catch (err: unknown) {
    const code =
      typeof err === "object" &&
      err !== null &&
      "code" in err &&
      typeof (err as { code?: unknown }).code === "string"
        ? (err as { code: string }).code
        : "messaging/internal-error";
    const message =
      err instanceof Error ? err.message : "Unknown FCM messaging error";
    return {
      ok: false,
      code,
      message,
      permanent: isPermanentFcmErrorCode(code),
    };
  }
};

export interface PushWorkerOptions {
  nowProvider?: () => number;
  messagingSender?: MessagingSender;
  attemptIdProvider?: () => string;
  /** Optional test hook invoked right after claim and before pre-send revalidation. */
  beforePreSendCheck?: () => Promise<void>;
  /** Optional test hook invoked after each recovery page for fault injection. */
  afterRecoveryOutboxProcessed?: (processedCount: number) => Promise<void>;
}

/**
 * Fan-out worker for `push_outbox/{responseId}`.
 *
 * Implements the C4.5.2 write-then-recheck handshake to eliminate the
 * `waiting_for_token` lost-wakeup race with `registerFcmToken`.
 */
export async function processPushOutbox(
  db: Firestore,
  responseId: string,
  options: PushWorkerOptions = {}
): Promise<"dispatched" | "waiting_for_token" | "expired" | "noop"> {
  const nowMs = (options.nowProvider ?? Date.now)();
  const now = Timestamp.fromMillis(nowMs);
  const outboxRef = db
    .collection(COLLECTIONS.PUSH_OUTBOX)
    .doc(responseId) as DocumentReference<PushOutboxDocument>;

  const outboxSnap = await outboxRef.get();
  if (!outboxSnap.exists) return "noop";
  const outbox = outboxSnap.data()!;
  if (outbox.status === "dispatched" || outbox.status === "expired") {
    return "noop";
  }
  if (nowMs >= outbox.expiresAt.toMillis()) {
    await outboxRef.update({ status: "expired", updatedAt: now });
    return "expired";
  }

  const recipientUid = resolveOutboxRecipientUid(outbox);
  const recipientRole = resolveOutboxRecipientRole(outbox);

  const queryRecipientTokens = async () => {
    const snap = await db
      .collection(COLLECTIONS.FCM_TOKENS)
      .where("uid", "==", recipientUid)
      .get();
    return snap.docs
      .map((d) => d.data() as FcmTokenDocument)
      .filter((t) => (t.appRole ?? "student") === recipientRole);
  };

  let tokens = await queryRecipientTokens();

  if (tokens.length === 0) {
    // Step 1 of write-then-recheck: commit `waiting_for_token` first.
    await db.runTransaction(async (tx) => {
      const freshSnap = await tx.get(outboxRef);
      if (!freshSnap.exists) return;
      const fresh = freshSnap.data()!;
      if (fresh.status === "pending") {
        tx.update(outboxRef, {
          status: "waiting_for_token",
          updatedAt: Timestamp.fromMillis((options.nowProvider ?? Date.now)()),
        });
      }
    });

    // Step 2 of write-then-recheck: immediately re-query tokens to close
    // the lost-wakeup race with concurrent `registerFcmToken`.
    tokens = await queryRecipientTokens();
    if (tokens.length === 0) {
      return "waiting_for_token";
    }
  }

  for (const tokenDoc of tokens) {
    await createDeliveryIfAbsent(db, outboxRef, outbox, tokenDoc, now);
  }

  await db.runTransaction(async (tx) => {
    const freshSnap = await tx.get(outboxRef);
    if (!freshSnap.exists) return;
    const fresh = freshSnap.data()!;
    if (fresh.status === "pending" || fresh.status === "waiting_for_token") {
      tx.update(outboxRef, {
        status: "dispatched",
        updatedAt: Timestamp.fromMillis((options.nowProvider ?? Date.now)()),
      });
    }
  });

  return "dispatched";
}

export async function createDeliveryIfAbsent(
  db: Firestore,
  outboxRef: DocumentReference<PushOutboxDocument>,
  outbox: PushOutboxDocument,
  tokenDoc: FcmTokenDocument,
  now: Timestamp
): Promise<boolean> {
  const deliveryRef = outboxRef
    .collection(SUBCOLLECTIONS.PUSH_DELIVERIES)
    .doc(tokenDoc.tokenHash) as DocumentReference<PushDeliveryDocument>;

  return db.runTransaction(async (tx) => {
    const deliverySnap = await tx.get(deliveryRef);
    if (deliverySnap.exists) return false;

    const deliveryDoc = buildDeliveryDocument(
      outboxRef.id,
      outbox,
      tokenDoc.tokenHash,
      tokenDoc.ownershipGeneration,
      now
    );
    tx.create(deliveryRef, deliveryDoc);
    return true;
  });
}

/**
 * Per-device FCM delivery worker for
 * `push_outbox/{responseId}/deliveries/{tokenHash}`.
 *
 * - Atomically claims a 45s lease (`activeAttemptId`, `leaseExpiresAt`).
 * - Throws `LeaseContentionError` while another worker holds an active lease.
 * - Verifies token `uid` and `ownershipGeneration` both at claim time and
 *   immediately before calling FCM.
 * - Sends ONLY generic lock-screen notification text (never the message body).
 * - Cleans up permanently invalid tokens (generation-fenced).
 * - Rethrows `TransientPushError` so Eventarc retries automatically.
 */
export async function processPushDelivery(
  db: Firestore,
  responseId: string,
  tokenHash: string,
  options: PushWorkerOptions = {}
): Promise<
  | "submitted_to_fcm"
  | "suppressed_emulator"
  | "permanent_failure"
  | "invalidated_rebound"
  | "suppressed_revoked"
  | "suppressed_resolved"
  | "expired"
  | "noop"
> {
  const nowProvider = options.nowProvider ?? Date.now;
  const sender = options.messagingSender ?? defaultMessagingSender;
  const myAttemptId = (options.attemptIdProvider ?? generateAttemptId)();

  const deliveryRef = db
    .collection(COLLECTIONS.PUSH_OUTBOX)
    .doc(responseId)
    .collection(SUBCOLLECTIONS.PUSH_DELIVERIES)
    .doc(tokenHash) as DocumentReference<PushDeliveryDocument>;
  const tokenRef = db
    .collection(COLLECTIONS.FCM_TOKENS)
    .doc(tokenHash) as DocumentReference<FcmTokenDocument>;

  type ClaimResult =
    | { action: "noop" }
    | { action: "expired" }
    | { action: "invalidated_rebound" }
    | { action: "contention" }
    | {
        action: "claimed";
        delivery: PushDeliveryDocument;
        token: FcmTokenDocument;
      };

  // Phase 1: Atomic lease claim & token ownership/role/generation check.
  const claim = await db.runTransaction<ClaimResult>(async (tx) => {
    const nowMs = nowProvider();
    const now = Timestamp.fromMillis(nowMs);
    const [deliverySnap, tokenSnap] = await Promise.all([
      tx.get(deliveryRef),
      tx.get(tokenRef),
    ]);

    if (!deliverySnap.exists) return { action: "noop" };
    const delivery = deliverySnap.data()!;

    if (
      delivery.status === "submitted_to_fcm" ||
      delivery.status === "suppressed_emulator" ||
      delivery.status === "permanent_failure" ||
      delivery.status === "invalidated_rebound" ||
      delivery.status === "suppressed_revoked" ||
      delivery.status === "suppressed_resolved" ||
      delivery.status === "expired"
    ) {
      return { action: "noop" };
    }

    if (
      nowMs >= delivery.expiresAt.toMillis() ||
      delivery.attemptCount >= PUSH_DELIVERY_LIMITS.MAX_DELIVERY_ATTEMPTS
    ) {
      tx.update(deliveryRef, {
        status: "expired",
        activeAttemptId: null,
        leaseExpiresAt: null,
        updatedAt: now,
      });
      return { action: "expired" };
    }

    if (
      (delivery.status === "in_progress" ||
        delivery.status === "authorized_sending") &&
      delivery.leaseExpiresAt != null &&
      nowMs < delivery.leaseExpiresAt.toMillis()
    ) {
      return { action: "contention" };
    }

    const recipientUid = resolveDeliveryRecipientUid(delivery);
    const recipientRole = resolveDeliveryRecipientRole(delivery);

    if (!tokenSnap.exists) {
      tx.update(deliveryRef, {
        status: "invalidated_rebound",
        activeAttemptId: null,
        leaseExpiresAt: null,
        updatedAt: now,
      });
      return { action: "invalidated_rebound" };
    }

    const token = tokenSnap.data()!;
    if (
      token.uid !== recipientUid ||
      (token.appRole ?? "student") !== recipientRole ||
      token.ownershipGeneration !== delivery.expectedOwnershipGeneration
    ) {
      tx.update(deliveryRef, {
        status: "invalidated_rebound",
        activeAttemptId: null,
        leaseExpiresAt: null,
        updatedAt: now,
      });
      return { action: "invalidated_rebound" };
    }

    const nextAttemptCount = delivery.attemptCount + 1;
    const leaseExpiresAt = Timestamp.fromMillis(
      nowMs + PUSH_DELIVERY_LIMITS.LEASE_DURATION_MS
    );

    tx.update(deliveryRef, {
      status: "in_progress",
      attemptCount: nextAttemptCount,
      activeAttemptId: myAttemptId,
      leaseExpiresAt,
      updatedAt: now,
    });

    return {
      action: "claimed",
      delivery: {
        ...delivery,
        status: "in_progress",
        attemptCount: nextAttemptCount,
        activeAttemptId: myAttemptId,
        leaseExpiresAt,
      },
      token,
    };
  });

  if (claim.action === "contention") {
    throw new LeaseContentionError(
      `Delivery ${responseId}/${tokenHash} is currently leased by another worker.`
    );
  }
  if (claim.action !== "claimed") {
    return claim.action;
  }

  if (options.beforePreSendCheck) {
    await options.beforePreSendCheck();
  }

  // Phase 2: Committed delivery authorization linearization point.
  // Verifies token ownership/role/generation, expiry, and (for Parent recipients)
  // active Student-Parent membership, exact link incarnation (pairId + attemptId),
  // and non-resolved emergency state before transitioning atomically to
  // `authorized_sending` and invoking external FCM.
  type AuthResult =
    | { action: "authorized"; delivery: PushDeliveryDocument; token: FcmTokenDocument }
    | { action: "invalidated_rebound" }
    | { action: "suppressed_revoked" }
    | { action: "suppressed_resolved" }
    | { action: "expired" }
    | { action: "noop" };

  const authResult = await db.runTransaction<AuthResult>(async (tx) => {
    const nowMs = nowProvider();
    const now = Timestamp.fromMillis(nowMs);
    const [delSnap, tokSnap] = await Promise.all([
      tx.get(deliveryRef),
      tx.get(tokenRef),
    ]);

    if (!delSnap.exists) return { action: "noop" };
    const cur = delSnap.data()!;
    if (cur.status !== "in_progress" || cur.activeAttemptId !== myAttemptId) {
      return { action: "noop" };
    }

    const recipientUid = resolveDeliveryRecipientUid(cur);
    const recipientRole = resolveDeliveryRecipientRole(cur);
    const notificationType = resolveDeliveryNotificationType(cur);

    // Read Parent authorization documents BEFORE any writes in this transaction.
    let studentSnap = null;
    let linkSnap = null;
    let caseSnap = null;
    const rawExpectedPairId =
      typeof cur.expectedPairId === "string" ? cur.expectedPairId.trim() : "";
    const rawExpectedAttemptId =
      typeof cur.expectedLinkAttemptId === "string"
        ? cur.expectedLinkAttemptId.trim()
        : "";
    const canonicalPairId =
      cur.studentUid && recipientUid
        ? computePairId(cur.studentUid, recipientUid)
        : "";
    const hasMandatoryLinkIdentifiers =
      rawExpectedPairId.length > 0 &&
      rawExpectedAttemptId.length > 0 &&
      canonicalPairId.length > 0 &&
      safeStringEqual(rawExpectedPairId, canonicalPairId);

    if (recipientRole === "parent") {
      const studentRef = db
        .collection(COLLECTIONS.STUDENTS)
        .doc(cur.studentUid) as DocumentReference<StudentLinkStateDocument>;
      const linkRef = hasMandatoryLinkIdentifiers
        ? (db
            .collection(COLLECTIONS.ACCOUNT_LINKS)
            .doc(rawExpectedPairId) as DocumentReference<AccountLinkDocument>)
        : null;
      const caseRef =
        isEmergencyNotificationType(notificationType) &&
        cur.caseId &&
        cur.caseId.trim().length > 0
          ? (db
              .collection(COLLECTIONS.EMERGENCY_CASES)
              .doc(cur.caseId) as DocumentReference<EmergencyCaseDocument>)
          : null;

      [studentSnap, linkSnap, caseSnap] = await Promise.all([
        tx.get(studentRef),
        linkRef ? tx.get(linkRef) : Promise.resolve(null),
        caseRef ? tx.get(caseRef) : Promise.resolve(null),
      ]);
    }

    if (nowMs >= cur.expiresAt.toMillis()) {
      tx.update(deliveryRef, {
        status: "expired",
        activeAttemptId: null,
        leaseExpiresAt: null,
        updatedAt: now,
      });
      return { action: "expired" };
    }

    const preSendToken = tokSnap.exists ? tokSnap.data()! : null;
    if (
      preSendToken == null ||
      preSendToken.uid !== recipientUid ||
      (preSendToken.appRole ?? "student") !== recipientRole ||
      preSendToken.ownershipGeneration !== cur.expectedOwnershipGeneration
    ) {
      tx.update(deliveryRef, {
        status: "invalidated_rebound",
        activeAttemptId: null,
        leaseExpiresAt: null,
        updatedAt: now,
      });
      return { action: "invalidated_rebound" };
    }

    if (recipientRole === "parent") {
      const activeParents =
        studentSnap &&
        studentSnap.exists &&
        Array.isArray(studentSnap.data()?.activeParentUids)
          ? studentSnap.data()!.activeParentUids
          : [];
      const linkData = linkSnap && linkSnap.exists ? linkSnap.data()! : null;
      const hasActiveMembership = activeParents.includes(recipientUid);
      const hasActiveLink =
        hasMandatoryLinkIdentifiers &&
        linkData != null &&
        linkData.status === "active" &&
        linkData.pairId === rawExpectedPairId &&
        linkData.studentUid === cur.studentUid &&
        linkData.parentUid === recipientUid;
      const hasMatchingIncarnation =
        hasMandatoryLinkIdentifiers &&
        linkData != null &&
        typeof linkData.attemptId === "string" &&
        linkData.attemptId.trim().length > 0 &&
        safeStringEqual(linkData.attemptId, rawExpectedAttemptId);

      if (!hasActiveMembership || !hasActiveLink || !hasMatchingIncarnation) {
        tx.update(deliveryRef, {
          status: "suppressed_revoked",
          activeAttemptId: null,
          leaseExpiresAt: null,
          updatedAt: now,
        });
        return { action: "suppressed_revoked" };
      }

      if (isEmergencyNotificationType(notificationType)) {
        const caseData = caseSnap && caseSnap.exists ? caseSnap.data()! : null;
        if (caseData == null || caseData.status === "resolved") {
          tx.update(deliveryRef, {
            status: "suppressed_resolved",
            activeAttemptId: null,
            leaseExpiresAt: null,
            updatedAt: now,
          });
          return { action: "suppressed_resolved" };
        }
      }
    }

    tx.update(deliveryRef, {
      status: "authorized_sending",
      updatedAt: now,
    });
    return {
      action: "authorized",
      delivery: { ...cur, status: "authorized_sending" },
      token: preSendToken,
    };
  });

  if (authResult.action !== "authorized") {
    return authResult.action;
  }

  // Phase 3: External FCM send OUTSIDE any Firestore transaction.
  // Generic lock-screen notification only; never includes sensitive content.
  // An unlink or rebind occurring after Phase 2 commits cannot cancel an
  // already-authorized external FCM request, but opening the notification
  // still fails closed at Firestore rules.
  const sendResult = await sender(
    buildGenericFcmPayload(authResult.delivery, authResult.token.token)
  );

  const isOwnedInFlight = (cur: PushDeliveryDocument): boolean =>
    (cur.status === "authorized_sending" || cur.status === "in_progress") &&
    cur.activeAttemptId === myAttemptId;

  // Phase 4: Fenced post-send state transition (only if still activeAttemptId owner).
  if (sendResult.ok) {
    const isSuppressed = sendResult.suppressed === true;
    const finalStatus: PushDeliveryStatus = isSuppressed
      ? "suppressed_emulator"
      : "submitted_to_fcm";

    await db.runTransaction(async (tx) => {
      const snap = await tx.get(deliveryRef);
      if (!snap.exists) return;
      const cur = snap.data()!;
      if (!isOwnedInFlight(cur)) {
        return;
      }
      const now = Timestamp.fromMillis(nowProvider());
      tx.update(deliveryRef, {
        status: finalStatus,
        activeAttemptId: null,
        leaseExpiresAt: null,
        lastErrorCode: null,
        submittedAt: isSuppressed ? null : now,
        updatedAt: now,
      });
    });
    return finalStatus;
  }

  if (sendResult.permanent) {
    const genRef = db
      .collection(COLLECTIONS.FCM_TOKEN_GENERATIONS)
      .doc(tokenHash) as DocumentReference<FcmTokenGenerationDocument>;
    await db.runTransaction(async (tx) => {
      const [delSnap, tokSnap, genSnap] = await Promise.all([
        tx.get(deliveryRef),
        tx.get(tokenRef),
        tx.get(genRef),
      ]);
      if (!delSnap.exists) return;
      const cur = delSnap.data()!;
      if (!isOwnedInFlight(cur)) {
        return;
      }
      const now = Timestamp.fromMillis(nowProvider());
      tx.update(deliveryRef, {
        status: "permanent_failure",
        activeAttemptId: null,
        leaseExpiresAt: null,
        lastErrorCode: sendResult.code,
        updatedAt: now,
      });
      // Delete invalid token ONLY if ownership UID, role, and generation still
      // match so a stale delivery never deletes a newly rebound token. Persist
      // the monotonic generation watermark so a future re-registration never
      // resets ownershipGeneration to 1.
      if (tokSnap.exists) {
        const tok = tokSnap.data()!;
        const recipientUid = resolveDeliveryRecipientUid(cur);
        const recipientRole = resolveDeliveryRecipientRole(cur);
        if (
          tok.uid === recipientUid &&
          (tok.appRole ?? "student") === recipientRole &&
          tok.ownershipGeneration === cur.expectedOwnershipGeneration
        ) {
          const recordedGen =
            genSnap.exists &&
            typeof genSnap.data()!.lastOwnershipGeneration === "number" &&
            genSnap.data()!.lastOwnershipGeneration >= 1
              ? genSnap.data()!.lastOwnershipGeneration
              : 0;
          const preservedGen = Math.max(tok.ownershipGeneration, recordedGen);
          tx.delete(tokenRef);
          tx.set(genRef, {
            tokenHash,
            lastOwnershipGeneration: preservedGen,
            updatedAt: now,
          });
        }
      }
    });
    return "permanent_failure";
  }

  // Transient error: transition to retry_pending or expired, then rethrow if retryable.
  let shouldRetry = false;
  await db.runTransaction(async (tx) => {
    const snap = await tx.get(deliveryRef);
    if (!snap.exists) return;
    const cur = snap.data()!;
    if (!isOwnedInFlight(cur)) {
      return;
    }
    const nowMs = nowProvider();
    const now = Timestamp.fromMillis(nowMs);
    if (
      nowMs >= cur.expiresAt.toMillis() ||
      cur.attemptCount >= PUSH_DELIVERY_LIMITS.MAX_DELIVERY_ATTEMPTS
    ) {
      tx.update(deliveryRef, {
        status: "expired",
        activeAttemptId: null,
        leaseExpiresAt: null,
        lastErrorCode: sendResult.code,
        updatedAt: now,
      });
      shouldRetry = false;
    } else {
      tx.update(deliveryRef, {
        status: "retry_pending",
        activeAttemptId: null,
        leaseExpiresAt: null,
        lastErrorCode: sendResult.code,
        updatedAt: now,
      });
      shouldRetry = true;
    }
  });

  if (shouldRetry) {
    throw new TransientPushError(sendResult.code, sendResult.message);
  }
  return "expired";
}

/**
 * C4.5.5 fenced recovery job worker for `push_recovery_jobs/{jobId}`.
 *
 * - Atomically claims/reclaims a 45s lease (`activeAttemptId`, `leaseExpiresAt`).
 * - Throws `LeaseContentionError` when another worker owns an active lease.
 * - Processes at most 5 pages × 10 outboxes per invocation (no total-page ceiling).
 * - Uses cursor-independent deterministic continuation IDs.
 * - Finalizes parent job + continuation job atomically, fenced on
 *   `status === "in_progress" && activeAttemptId === myAttemptId`.
 */
export async function processPushRecoveryJob(
  db: Firestore,
  jobId: string,
  options: PushWorkerOptions = {}
): Promise<
  | "completed"
  | "continued"
  | "invalidated_rebound"
  | "expired"
  | "exhausted"
  | "stale_aborted"
  | "noop"
> {
  const nowProvider = options.nowProvider ?? Date.now;
  const myAttemptId = (options.attemptIdProvider ?? generateAttemptId)();

  const jobRef = db
    .collection(COLLECTIONS.PUSH_RECOVERY_JOBS)
    .doc(jobId) as DocumentReference<PushRecoveryJobDocument>;

  type JobClaimResult =
    | { action: "noop" }
    | { action: "expired" }
    | { action: "exhausted" }
    | { action: "invalidated_rebound" }
    | { action: "contention" }
    | { action: "claimed"; job: PushRecoveryJobDocument; token: FcmTokenDocument };

  // Phase 1: Atomic lease claim / reclaim.
  const claim = await db.runTransaction<JobClaimResult>(async (tx) => {
    const nowMs = nowProvider();
    const now = Timestamp.fromMillis(nowMs);
    const jobSnap = await tx.get(jobRef);
    if (!jobSnap.exists) return { action: "noop" };

    const job = jobSnap.data()!;
    if (
      job.status === "completed" ||
      job.status === "continued" ||
      job.status === "invalidated_rebound" ||
      job.status === "expired" ||
      job.status === "exhausted"
    ) {
      return { action: "noop" };
    }

    const tokenRef = db
      .collection(COLLECTIONS.FCM_TOKENS)
      .doc(job.tokenHash) as DocumentReference<FcmTokenDocument>;
    const tokenSnap = await tx.get(tokenRef);

    if (nowMs >= job.expiresAt.toMillis()) {
      tx.update(jobRef, {
        status: "expired",
        activeAttemptId: null,
        leaseExpiresAt: null,
        updatedAt: now,
      });
      return { action: "expired" };
    }

    const jobRecipientUid = resolveRecoveryRecipientUid(job);
    const jobRecipientRole = resolveRecoveryRecipientRole(job);

    if (
      !tokenSnap.exists ||
      tokenSnap.data()!.uid !== jobRecipientUid ||
      (tokenSnap.data()!.appRole ?? "student") !== jobRecipientRole ||
      tokenSnap.data()!.ownershipGeneration !== job.expectedOwnershipGeneration
    ) {
      tx.update(jobRef, {
        status: "invalidated_rebound",
        activeAttemptId: null,
        leaseExpiresAt: null,
        updatedAt: now,
      });
      return { action: "invalidated_rebound" };
    }

    if (
      job.status === "in_progress" &&
      job.leaseExpiresAt != null &&
      nowMs < job.leaseExpiresAt.toMillis()
    ) {
      return { action: "contention" };
    }

    const currentAttemptCount = job.attemptCount ?? 0;
    if (
      currentAttemptCount >= PUSH_DELIVERY_LIMITS.MAX_PUSH_RECOVERY_JOB_ATTEMPTS
    ) {
      tx.update(jobRef, {
        status: "exhausted",
        activeAttemptId: null,
        leaseExpiresAt: null,
        updatedAt: now,
      });
      return { action: "exhausted" };
    }

    const nextAttemptCount = currentAttemptCount + 1;
    const leaseExpiresAt = Timestamp.fromMillis(
      nowMs + PUSH_DELIVERY_LIMITS.LEASE_DURATION_MS
    );

    tx.update(jobRef, {
      status: "in_progress",
      activeAttemptId: myAttemptId,
      leaseExpiresAt,
      attemptCount: nextAttemptCount,
      updatedAt: now,
    });

    return {
      action: "claimed",
      job: {
        ...job,
        status: "in_progress",
        activeAttemptId: myAttemptId,
        leaseExpiresAt,
        attemptCount: nextAttemptCount,
      },
      token: tokenSnap.data()!,
    };
  });

  if (claim.action === "contention") {
    throw new LeaseContentionError(
      `Recovery job ${jobId} is currently leased by another worker.`
    );
  }
  if (claim.action !== "claimed") {
    return claim.action;
  }

  const job = claim.job;
  const recipientUid = resolveRecoveryRecipientUid(job);
  const recipientRole = resolveRecoveryRecipientRole(job);
  const tokenRef = db
    .collection(COLLECTIONS.FCM_TOKENS)
    .doc(job.tokenHash) as DocumentReference<FcmTokenDocument>;

  // Phase 2: Bounded page processing (max 5 pages × 10 records).
  let cursorCreatedAt: Timestamp | null = job.cursorCreatedAt;
  let cursorDocId: string | null = job.cursorDocId;
  let pagesProcessed = 0;
  let totalProcessed = 0;
  let hasMore = false;
  let reboundDetected = false;
  let expiredDetected = false;

  while (pagesProcessed < PUSH_DELIVERY_LIMITS.RECOVERY_MAX_PAGES_PER_INVOCATION) {
    const loopNowMs = nowProvider();
    if (loopNowMs >= job.expiresAt.toMillis()) {
      expiredDetected = true;
      break;
    }

    const currentTokSnap = await tokenRef.get();
    if (
      !currentTokSnap.exists ||
      currentTokSnap.data()!.uid !== recipientUid ||
      (currentTokSnap.data()!.appRole ?? "student") !== recipientRole ||
      currentTokSnap.data()!.ownershipGeneration !==
        job.expectedOwnershipGeneration
    ) {
      reboundDetected = true;
      break;
    }

    // Legacy C4.5 compatibility: Student recovery queries the existing
    // `(studentUid, status, createdAt)` index so pre-Phase-1 outboxes without
    // `recipientUid`/`recipientRole` continue recovering without migration.
    // Parent recovery queries `(recipientUid, recipientRole, status, createdAt)`.
    let query =
      recipientRole === "parent"
        ? db
            .collection(COLLECTIONS.PUSH_OUTBOX)
            .where("recipientUid", "==", recipientUid)
            .where("recipientRole", "==", "parent")
            .where("status", "in", ["pending", "waiting_for_token"])
            .orderBy("createdAt", "asc")
            .orderBy(FieldPath.documentId(), "asc")
            .limit(PUSH_DELIVERY_LIMITS.RECOVERY_PAGE_SIZE)
        : db
            .collection(COLLECTIONS.PUSH_OUTBOX)
            .where("studentUid", "==", recipientUid)
            .where("status", "in", ["pending", "waiting_for_token"])
            .orderBy("createdAt", "asc")
            .orderBy(FieldPath.documentId(), "asc")
            .limit(PUSH_DELIVERY_LIMITS.RECOVERY_PAGE_SIZE);

    if (cursorCreatedAt != null && cursorDocId != null) {
      query = query.startAfter(cursorCreatedAt, cursorDocId);
    }

    const pageSnap = await query.get();
    if (pageSnap.empty) {
      hasMore = false;
      break;
    }

    for (const outboxDocSnap of pageSnap.docs) {
      const outboxRef = outboxDocSnap.ref as DocumentReference<PushOutboxDocument>;
      const deliveryRef = outboxRef
        .collection(SUBCOLLECTIONS.PUSH_DELIVERIES)
        .doc(job.tokenHash) as DocumentReference<PushDeliveryDocument>;

      const itemOutcome = await db.runTransaction<"processed" | "rebound" | "skipped">(
        async (tx) => {
          const itemNowMs = nowProvider();
          const itemNow = Timestamp.fromMillis(itemNowMs);
          const [obSnap, tokSnap, delSnap] = await Promise.all([
            tx.get(outboxRef),
            tx.get(tokenRef),
            tx.get(deliveryRef),
          ]);

          if (!obSnap.exists) return "skipped";
          const ob = obSnap.data()!;
          if (ob.status === "dispatched" || ob.status === "expired") {
            return "skipped";
          }

          // Enforce strict role isolation on recovery.
          if (
            resolveOutboxRecipientRole(ob) !== recipientRole ||
            resolveOutboxRecipientUid(ob) !== recipientUid
          ) {
            return "skipped";
          }

          if (itemNowMs >= ob.expiresAt.toMillis()) {
            tx.update(outboxRef, { status: "expired", updatedAt: itemNow });
            return "processed";
          }

          if (
            !tokSnap.exists ||
            tokSnap.data()!.uid !== recipientUid ||
            (tokSnap.data()!.appRole ?? "student") !== recipientRole ||
            tokSnap.data()!.ownershipGeneration !==
              job.expectedOwnershipGeneration
          ) {
            return "rebound";
          }

          if (!delSnap.exists) {
            const deliveryDoc = buildDeliveryDocument(
              outboxRef.id,
              ob,
              job.tokenHash,
              job.expectedOwnershipGeneration,
              itemNow
            );
            tx.create(deliveryRef, deliveryDoc);
          }

          tx.update(outboxRef, { status: "dispatched", updatedAt: itemNow });
          return "processed";
        }
      );

      if (itemOutcome === "rebound") {
        reboundDetected = true;
        break;
      }

      totalProcessed++;
      if (options.afterRecoveryOutboxProcessed) {
        await options.afterRecoveryOutboxProcessed(totalProcessed);
      }
    }

    if (reboundDetected) break;

    const lastDoc = pageSnap.docs[pageSnap.docs.length - 1];
    const lastData = lastDoc.data() as PushOutboxDocument;
    cursorCreatedAt = lastData.createdAt;
    cursorDocId = lastDoc.id;
    pagesProcessed++;

    if (pageSnap.size < PUSH_DELIVERY_LIMITS.RECOVERY_PAGE_SIZE) {
      hasMore = false;
      break;
    }
    hasMore = true;
  }

  // Phase 3: Atomic fenced finalization (+ continuation job creation if hasMore).
  const nextSequence = job.sequence + 1;
  const nextJobId = computePushRecoveryJobId(
    recipientUid,
    job.tokenHash,
    job.expectedOwnershipGeneration,
    nextSequence
  );
  const nextJobRef = db
    .collection(COLLECTIONS.PUSH_RECOVERY_JOBS)
    .doc(nextJobId) as DocumentReference<PushRecoveryJobDocument>;

  return db.runTransaction<
    "completed" | "continued" | "invalidated_rebound" | "expired" | "stale_aborted"
  >(async (tx) => {
    const finNowMs = nowProvider();
    const finNow = Timestamp.fromMillis(finNowMs);

    const [curJobSnap, nextJobSnap] = await Promise.all([
      tx.get(jobRef),
      tx.get(nextJobRef),
    ]);

    if (!curJobSnap.exists) return "stale_aborted";
    const curJob = curJobSnap.data()!;

    // Stale-worker fence: ONLY the current activeAttemptId owner may finalize.
    if (
      curJob.status !== "in_progress" ||
      curJob.activeAttemptId !== myAttemptId
    ) {
      return "stale_aborted";
    }

    if (reboundDetected) {
      tx.update(jobRef, {
        status: "invalidated_rebound",
        activeAttemptId: null,
        leaseExpiresAt: null,
        updatedAt: finNow,
      });
      return "invalidated_rebound";
    }

    if (expiredDetected || finNowMs >= curJob.expiresAt.toMillis()) {
      tx.update(jobRef, {
        status: "expired",
        activeAttemptId: null,
        leaseExpiresAt: null,
        updatedAt: finNow,
      });
      return "expired";
    }

    if (hasMore) {
      if (!nextJobSnap.exists) {
        const nextJobDoc: PushRecoveryJobDocument = {
          jobId: nextJobId,
          studentUid: curJob.studentUid,
          recipientUid,
          recipientRole,
          tokenHash: curJob.tokenHash,
          expectedOwnershipGeneration: curJob.expectedOwnershipGeneration,
          sequence: nextSequence,
          cursorCreatedAt,
          cursorDocId,
          status: "pending",
          activeAttemptId: null,
          leaseExpiresAt: null,
          attemptCount: 0,
          nextJobId: null,
          createdAt: finNow,
          expiresAt: curJob.expiresAt,
          updatedAt: finNow,
        };
        tx.create(nextJobRef, nextJobDoc);
      }
      tx.update(jobRef, {
        status: "continued",
        activeAttemptId: null,
        leaseExpiresAt: null,
        nextJobId,
        updatedAt: finNow,
      });
      return "continued";
    }

    tx.update(jobRef, {
      status: "completed",
      activeAttemptId: null,
      leaseExpiresAt: null,
      updatedAt: finNow,
    });
    return "completed";
  });
}
