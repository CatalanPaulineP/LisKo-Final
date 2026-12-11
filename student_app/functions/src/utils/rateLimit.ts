import {
  DocumentReference,
  DocumentSnapshot,
  Firestore,
  Timestamp,
} from "firebase-admin/firestore";
import { COLLECTIONS } from "../config";
import { RateLimitDocument } from "../types";
import { computeQuickResponseRateLimitHash } from "./crypto";

export function studentGenerationBucketKey(studentUid: string): string {
  return `gen_uid_${studentUid}`;
}

export function redeemUidBucketKey(parentUid: string): string {
  return `redeem_uid_${parentUid}`;
}

export function redeemIpBucketKey(ipHash: string): string {
  return `redeem_ip_${ipHash}`;
}

export function emergencyResponseBucketKey(
  parentUid: string,
  caseId: string
): string {
  return `emerg_resp_${computeQuickResponseRateLimitHash(parentUid, caseId)}`;
}

export function getRateLimitRef(
  db: Firestore,
  bucketKey: string
): DocumentReference<RateLimitDocument> {
  return db
    .collection(COLLECTIONS.RATE_LIMITS)
    .doc(bucketKey) as DocumentReference<RateLimitDocument>;
}

/**
 * Returns the active count inside the current rate-limit window, or 0 if no bucket exists or the window expired.
 */
export function getActiveWindowCount(
  snap: DocumentSnapshot<RateLimitDocument>,
  nowMs: number
): number {
  if (!snap.exists) {
    return 0;
  }
  const data = snap.data();
  if (!data || !data.windowExpiresAt) {
    return 0;
  }
  if (nowMs >= data.windowExpiresAt.toMillis()) {
    return 0;
  }
  return typeof data.count === "number" ? data.count : 0;
}

export function isRateLimitExceeded(
  snap: DocumentSnapshot<RateLimitDocument>,
  nowMs: number,
  maxCount: number
): boolean {
  return getActiveWindowCount(snap, nowMs) >= maxCount;
}

/**
 * Builds the next RateLimitDocument state with count incremented by 1 within the active window,
 * or starting a fresh window with count = 1 if expired/absent.
 */
export function buildIncrementedRateLimit(
  bucketKey: string,
  snap: DocumentSnapshot<RateLimitDocument>,
  nowMs: number,
  windowMs: number
): RateLimitDocument {
  const now = Timestamp.fromMillis(nowMs);
  const existing = snap.exists ? snap.data() : undefined;
  const windowActive =
    existing !== undefined &&
    existing.windowExpiresAt !== undefined &&
    nowMs < existing.windowExpiresAt.toMillis();

  if (windowActive && existing) {
    return {
      key: bucketKey,
      count: (typeof existing.count === "number" ? existing.count : 0) + 1,
      windowStart: existing.windowStart,
      windowExpiresAt: existing.windowExpiresAt,
      updatedAt: now,
    };
  }

  return {
    key: bucketKey,
    count: 1,
    windowStart: now,
    windowExpiresAt: Timestamp.fromMillis(nowMs + windowMs),
    updatedAt: now,
  };
}
