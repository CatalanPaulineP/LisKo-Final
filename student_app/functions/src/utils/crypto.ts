import { createHash, createHmac, randomBytes, randomInt, timingSafeEqual } from "crypto";
import { SECURITY_LIMITS } from "../config";

/**
 * Generates a cryptographically secure 6-digit numeric linking code (000000–999999).
 */
export function generateSixDigitCode(): string {
  return randomInt(0, 1_000_000)
    .toString()
    .padStart(SECURITY_LIMITS.CODE_LENGTH, "0");
}

/**
 * Generates a cryptographically secure 128-bit hex attempt ID.
 */
export function generateAttemptId(): string {
  return randomBytes(16).toString("hex");
}

/**
 * Computes the deterministic SHA-256 pair ID using the approved length-prefixed canonical tuple:
 *   `${studentUid.length}:${studentUid}|${parentUid.length}:${parentUid}`
 */
export function computePairId(studentUid: string, parentUid: string): string {
  if (!studentUid || !parentUid) {
    throw new Error("Both studentUid and parentUid must be non-empty strings.");
  }
  const canonicalTuple = `${studentUid.length}:${studentUid}|${parentUid.length}:${parentUid}`;
  return createHash("sha256").update(canonicalTuple, "utf8").digest("hex");
}

/**
 * Computes HMAC-SHA256 hash of a 6-digit linking code using the dedicated linking-code secret.
 */
export function hashLinkingCode(code: string, secret: string): string {
  if (!secret) {
    throw new Error("Linking code HMAC secret must be non-empty.");
  }
  return createHmac("sha256", secret).update(code, "utf8").digest("hex");
}

/**
 * Computes HMAC-SHA256 hash of a normalized server-observed client IP using the dedicated IP-hash secret.
 */
export function hashClientIp(ip: string, secret: string): string {
  if (!secret) {
    throw new Error("IP hash HMAC secret must be non-empty.");
  }
  const normalizedIp = ip.trim().toLowerCase();
  return createHmac("sha256", secret).update(normalizedIp, "utf8").digest("hex");
}

/**
 * Constant-time string comparison to avoid timing side-channels on attempt IDs or hashes.
 */
export function safeStringEqual(a: string, b: string): boolean {
  const bufA = Buffer.from(a, "utf8");
  const bufB = Buffer.from(b, "utf8");
  if (bufA.length !== bufB.length) {
    return false;
  }
  return timingSafeEqual(bufA, bufB);
}

/**
 * Computes a deterministic SHA-256 response ID from the length-prefixed canonical tuple:
 *   `${caseId.length}:${caseId}|${parentUid.length}:${parentUid}|${clientRequestId.length}:${clientRequestId}`
 */
export function computeQuickResponseId(
  caseId: string,
  parentUid: string,
  clientRequestId: string
): string {
  if (!caseId || !parentUid || !clientRequestId) {
    throw new Error("caseId, parentUid, and clientRequestId must be non-empty strings.");
  }
  const canonicalTuple =
    `${caseId.length}:${caseId}|${parentUid.length}:${parentUid}|${clientRequestId.length}:${clientRequestId}`;
  return createHash("sha256").update(canonicalTuple, "utf8").digest("hex");
}

/**
 * Computes a deterministic SHA-256 hash for a per-Parent, per-Case rate-limit bucket.
 */
export function computeQuickResponseRateLimitHash(
  parentUid: string,
  caseId: string
): string {
  if (!parentUid || !caseId) {
    throw new Error("Both parentUid and caseId must be non-empty strings.");
  }
  const canonicalTuple = `${parentUid.length}:${parentUid}|${caseId.length}:${caseId}`;
  return createHash("sha256").update(canonicalTuple, "utf8").digest("hex");
}

/**
 * Computes a deterministic SHA-256 hash of a raw FCM registration token so the
 * raw token is never exposed in document paths or logs.
 */
export function hashFcmToken(token: string): string {
  if (!token) {
    throw new Error("FCM token must be a non-empty string.");
  }
  return createHash("sha256").update(token, "utf8").digest("hex");
}

/**
 * Computes a cursor-independent deterministic SHA-256 recovery job ID from:
 *   (studentUid, tokenHash, expectedOwnershipGeneration, sequence)
 *
 * Deliberately excludes cursor values so concurrent or retried workers can
 * never spawn divergent continuation jobs for the same sequence number.
 */
export function computePushRecoveryJobId(
  studentUid: string,
  tokenHash: string,
  expectedOwnershipGeneration: number,
  sequence: number
): string {
  if (!studentUid || !tokenHash) {
    throw new Error("studentUid and tokenHash must be non-empty strings.");
  }
  const canonicalTuple =
    `${studentUid.length}:${studentUid}|${tokenHash.length}:${tokenHash}|${expectedOwnershipGeneration}|${sequence}`;
  return createHash("sha256").update(canonicalTuple, "utf8").digest("hex");
}

/**
 * Computes a deterministic Parent emergency push outbox ID using the
 * established length-prefixed SHA-256 convention:
 *   `emg_${sha256(`${eventId.length}:${eventId}|${parentUid.length}:${parentUid}`)}`
 */
export function computeEmergencyParentOutboxId(
  eventId: string,
  parentUid: string
): string {
  if (!eventId || !parentUid) {
    throw new Error("Both eventId and parentUid must be non-empty strings.");
  }
  const canonicalTuple = `${eventId.length}:${eventId}|${parentUid.length}:${parentUid}`;
  return `emg_${createHash("sha256").update(canonicalTuple, "utf8").digest("hex")}`;
}

/**
 * Computes a deterministic Parent safe arrival push outbox ID using the
 * established length-prefixed SHA-256 convention:
 *   `arr_${sha256(`${tripId.length}:${tripId}|${parentUid.length}:${parentUid}`)}`
 */
export function computeSafeArrivalOutboxId(
  tripId: string,
  parentUid: string
): string {
  if (!tripId || !parentUid) {
    throw new Error("Both tripId and parentUid must be non-empty strings.");
  }
  const canonicalTuple = `${tripId.length}:${tripId}|${parentUid.length}:${parentUid}`;
  return `arr_${createHash("sha256").update(canonicalTuple, "utf8").digest("hex")}`;
}
