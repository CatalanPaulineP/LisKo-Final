import { DocumentReference, getFirestore, Timestamp } from "firebase-admin/firestore";
import { onCall } from "firebase-functions/v2/https";
import {
  COLLECTIONS,
  getCallableOptions,
  PUSH_DELIVERY_LIMITS,
} from "../config";
import {
  FcmTokenDocument,
  FcmTokenGenerationDocument,
  PushRecoveryJobDocument,
  RegisterFcmTokenResponse,
  UnregisterFcmTokenResponse,
} from "../types";
import { computePushRecoveryJobId, hashFcmToken } from "../utils/crypto";
import { runOutcomeTransaction } from "../utils/transactions";
import {
  requireAuthenticatedUid,
  validateRegisterFcmTokenInput,
  validateUnregisterFcmTokenInput,
} from "../utils/validation";

/**
 * Registers or refreshes a Student FCM token under server-only `fcm_tokens/{tokenHash}`.
 *
 * - Derives `uid` exclusively from verified Firebase Auth UID.
 * - Increments `ownershipGeneration` whenever an existing device token is
 *   rebound from a previous UID to a new UID, invalidating stale deliveries.
 * - Atomically creates a root `push_recovery_jobs/{jobId}` (sequence 0) to
 *   drain any fresh `waiting_for_token` / `pending` outboxes for this Student.
 */
export const registerFcmToken = onCall(
  getCallableOptions(),
  async (request): Promise<RegisterFcmTokenResponse> => {
    const uid = requireAuthenticatedUid(request);
    const input = validateRegisterFcmTokenInput(request.data);
    const tokenHash = hashFcmToken(input.token);

    const db = getFirestore();
    const tokenRef = db
      .collection(COLLECTIONS.FCM_TOKENS)
      .doc(tokenHash) as DocumentReference<FcmTokenDocument>;
    const genRef = db
      .collection(COLLECTIONS.FCM_TOKEN_GENERATIONS)
      .doc(tokenHash) as DocumentReference<FcmTokenGenerationDocument>;

    return runOutcomeTransaction<RegisterFcmTokenResponse>(db, async (tx) => {
      const nowMs = Date.now();
      const now = Timestamp.fromMillis(nowMs);
      const [tokenSnap, genSnap] = await Promise.all([
        tx.get(tokenRef),
        tx.get(genRef),
      ]);

      const recordedGen =
        genSnap.exists &&
        typeof genSnap.data()!.lastOwnershipGeneration === "number" &&
        genSnap.data()!.lastOwnershipGeneration >= 1
          ? genSnap.data()!.lastOwnershipGeneration
          : 0;

      let ownershipGeneration: number;
      let createdAt = now;
      if (tokenSnap.exists) {
        const existing = tokenSnap.data()!;
        const existingRole = existing.appRole ?? "student";
        if (existing.uid === uid && existingRole !== input.appRole) {
          return {
            ok: false,
            code: "failed-precondition",
            message:
              "FCM token is already registered under a different appRole; unregister it first.",
          };
        }
        createdAt = existing.createdAt ?? now;
        const existingGen =
          typeof existing.ownershipGeneration === "number" &&
          existing.ownershipGeneration >= 1
            ? existing.ownershipGeneration
            : 1;
        const prevGen = Math.max(existingGen, recordedGen);
        ownershipGeneration = existing.uid === uid ? prevGen : prevGen + 1;
      } else {
        // New registration lifecycle (first registration, re-registration after
        // unregister, or re-registration after invalid-token cleanup): advance
        // monotonically past any previously persisted generation so recovery
        // job IDs never collide with already-completed jobs.
        ownershipGeneration = recordedGen + 1;
      }

      const recoveryJobId = computePushRecoveryJobId(
        uid,
        tokenHash,
        ownershipGeneration,
        0
      );
      const recoveryJobRef = db
        .collection(COLLECTIONS.PUSH_RECOVERY_JOBS)
        .doc(recoveryJobId) as DocumentReference<PushRecoveryJobDocument>;
      const recoveryJobSnap = await tx.get(recoveryJobRef);

      const tokenDoc: FcmTokenDocument = {
        tokenHash,
        uid,
        appRole: input.appRole,
        token: input.token,
        platform: input.platform,
        installationId: input.installationId,
        ownershipGeneration,
        createdAt,
        updatedAt: now,
      };
      tx.set(tokenRef, tokenDoc);
      tx.set(genRef, {
        tokenHash,
        lastOwnershipGeneration: ownershipGeneration,
        updatedAt: now,
      });

      if (!recoveryJobSnap.exists) {
        const jobDoc: PushRecoveryJobDocument = {
          jobId: recoveryJobId,
          studentUid: uid,
          recipientUid: uid,
          recipientRole: input.appRole,
          tokenHash,
          expectedOwnershipGeneration: ownershipGeneration,
          sequence: 0,
          cursorCreatedAt: null,
          cursorDocId: null,
          status: "pending",
          activeAttemptId: null,
          leaseExpiresAt: null,
          attemptCount: 0,
          nextJobId: null,
          createdAt: now,
          expiresAt: Timestamp.fromMillis(
            nowMs + PUSH_DELIVERY_LIMITS.FRESHNESS_WINDOW_MS
          ),
          updatedAt: now,
        };
        tx.create(recoveryJobRef, jobDoc);
      }

      return {
        ok: true,
        data: {
          tokenHash,
          uid,
          appRole: input.appRole,
          ownershipGeneration,
          recoveryJobId,
          updatedAt: nowMs,
        },
      };
    });
  }
);

/**
 * Unregisters an FCM token only if it is currently owned by the authenticated caller.
 */
export const unregisterFcmToken = onCall(
  getCallableOptions(),
  async (request): Promise<UnregisterFcmTokenResponse> => {
    const uid = requireAuthenticatedUid(request);
    const token = validateUnregisterFcmTokenInput(request.data);
    const tokenHash = hashFcmToken(token);

    const db = getFirestore();
    const tokenRef = db
      .collection(COLLECTIONS.FCM_TOKENS)
      .doc(tokenHash) as DocumentReference<FcmTokenDocument>;
    const genRef = db
      .collection(COLLECTIONS.FCM_TOKEN_GENERATIONS)
      .doc(tokenHash) as DocumentReference<FcmTokenGenerationDocument>;

    return runOutcomeTransaction<UnregisterFcmTokenResponse>(db, async (tx) => {
      const now = Timestamp.fromMillis(Date.now());
      const [snap, genSnap] = await Promise.all([
        tx.get(tokenRef),
        tx.get(genRef),
      ]);
      if (!snap.exists) {
        return { ok: true, data: { tokenHash, removed: false } };
      }
      const existing = snap.data()!;
      if (existing.uid !== uid) {
        return {
          ok: false,
          code: "permission-denied",
          message: "Not authorized to unregister this FCM token.",
        };
      }
      const existingGen =
        typeof existing.ownershipGeneration === "number" &&
        existing.ownershipGeneration >= 1
          ? existing.ownershipGeneration
          : 1;
      const recordedGen =
        genSnap.exists &&
        typeof genSnap.data()!.lastOwnershipGeneration === "number" &&
        genSnap.data()!.lastOwnershipGeneration >= 1
          ? genSnap.data()!.lastOwnershipGeneration
          : 0;
      const preservedGen = Math.max(existingGen, recordedGen);

      tx.delete(tokenRef);
      tx.set(genRef, {
        tokenHash,
        lastOwnershipGeneration: preservedGen,
        updatedAt: now,
      });
      return { ok: true, data: { tokenHash, removed: true } };
    });
  }
);
