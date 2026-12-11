import { defineSecret } from "firebase-functions/params";
import { CallableOptions, HttpsError } from "firebase-functions/v2/https";

/**
 * Separate secrets for linking-code HMAC hashing and client-IP HMAC hashing.
 * Production secrets must be provisioned in Firebase Secret Manager (out of scope for Step 4.2A).
 * Local emulator reads values from functions/.secret.local.
 */
export const LINKING_CODE_HMAC_SECRET = defineSecret("LINKING_CODE_HMAC_SECRET");
export const IP_HASH_HMAC_SECRET = defineSecret("IP_HASH_HMAC_SECRET");

export const COLLECTIONS = {
  LINKING_CODES: "linking_codes",
  ACCOUNT_LINKS: "account_links",
  STUDENTS: "students",
  PARENTS: "parents",
  RATE_LIMITS: "linking_rate_limits",
  EMERGENCY_EVENTS: "emergency_events",
  EMERGENCY_CASES: "emergency_cases",
  FCM_TOKENS: "fcm_tokens",
  FCM_TOKEN_GENERATIONS: "fcm_token_generations",
  PUSH_OUTBOX: "push_outbox",
  PUSH_RECOVERY_JOBS: "push_recovery_jobs",
  TRIPS: "trips",
} as const;

export const SUBCOLLECTIONS = {
  EMERGENCY_CASE_RESPONSES: "responses",
  PUSH_DELIVERIES: "deliveries",
} as const;

export const PUSH_DELIVERY_LIMITS = {
  FRESHNESS_WINDOW_MS: 10 * 60 * 1000, // 10 minutes
  // Kept above the 30-second function timeout so timeout-stranded workers
  // cannot be reclaimed while a prior invocation may still be executing.
  // A timeout can therefore delay recovery by up to the remaining lease period.
  LEASE_DURATION_MS: 45 * 1000,
  WORKER_TIMEOUT_SECONDS: 30,
  MAX_DELIVERY_ATTEMPTS: 5,
  MAX_PUSH_RECOVERY_JOB_ATTEMPTS: 5,
  RECOVERY_PAGE_SIZE: 10,
  RECOVERY_MAX_PAGES_PER_INVOCATION: 5,
  TOKEN_MIN_LENGTH: 20,
  TOKEN_MAX_LENGTH: 4096,
  INSTALLATION_ID_MAX_LENGTH: 128,
  NOTIFICATION_CHANNEL_ID: "lisko_parent_response_v1",
  NOTIFICATION_TITLE: "Parent Response Received",
  NOTIFICATION_BODY: "Open LisKo to view your parent's message.",
  PARENT_EMERGENCY_CHANNEL_ID: "lisko_student_emergency_v1",
  PARENT_EMERGENCY_SOS_TITLE: "Emergency Alert",
  PARENT_EMERGENCY_TIMEOUT_TITLE: "Safety Check Escalated",
  PARENT_EMERGENCY_BODY: "Open LisKo Parent to view emergency details.",
  PARENT_ARRIVAL_CHANNEL_ID: "lisko_student_arrival_v1",
  PARENT_ARRIVAL_TITLE: "Safe Arrival Confirmed",
  PARENT_ARRIVAL_BODY: "Open LisKo Parent to view trip status.",
  SAFE_ARRIVAL_EXPIRY_WINDOW_MS: 24 * 60 * 60 * 1000,
} as const;

export const EMERGENCY_SNAPSHOT_POLICY_VERSION = 1 as const;

export const EMERGENCY_PROMOTION_LIMITS = {
  // Server-recorded submission classification window (not cryptographic proof of
  // physical event time).
  ONLINE_PROVENANCE_WINDOW_MS: 2 * 60 * 1000, // 2 minutes
  MAX_FUTURE_CLOCK_SKEW_MS: 60 * 1000, // 60 seconds
  RECONCILIATION_BATCH_SIZE: 20,
  RETRY_BASE_DELAY_MS: 30 * 1000, // 30 seconds
  RETRY_MAX_DELAY_MS: 15 * 60 * 1000, // 15 minutes
} as const;

export const QUICK_RESPONSE_PRESETS = {
  seen_sos: "I have seen your SOS.",
  contacting_someone: "I am contacting someone.",
  coming_to_help: "I am coming to help.",
  contacted_nearby: "I have contacted someone nearby.",
} as const;

export const QUICK_RESPONSE_LIMITS = {
  MAX_BODY_LENGTH: 280,
  CLIENT_REQUEST_ID_MIN_LENGTH: 8,
  CLIENT_REQUEST_ID_MAX_LENGTH: 128,
  RATE_LIMIT_WINDOW_MS: 5 * 60 * 1000, // 5 minutes
  MAX_RESPONSES_PER_WINDOW: 10,
  DEFAULT_PARENT_NAME: "Parent/Guardian",
} as const;

export const PROFILE_LIMITS = {
  FULL_NAME_MIN_LENGTH: 2,
  FULL_NAME_MAX_LENGTH: 80,
  CAMPUS_MAX_LENGTH: 120,
  DEFAULT_CAMPUS: "PUP Santa Maria",
  APPROVED_RELATIONSHIPS: ["Parent", "Guardian"] as const,
} as const;

export const SECURITY_LIMITS = {
  CODE_LENGTH: 6,
  CODE_TTL_MS: 10 * 60 * 1000, // 10 minutes
  REQUEST_APPROVAL_TTL_MS: 10 * 60 * 1000, // 10 minutes
  MAX_ACTIVE_PARENTS_PER_STUDENT: 5,
  MAX_CODE_GENERATION_RETRIES: 5,
  STUDENT_GENERATION_WINDOW_MS: 60 * 60 * 1000, // 60 minutes
  MAX_GENERATIONS_PER_STUDENT_WINDOW: 5,
  REDEEM_UID_WINDOW_MS: 10 * 60 * 1000, // 10 minutes
  MAX_REDEEM_FAILURES_PER_UID_WINDOW: 5,
  REDEEM_IP_WINDOW_MS: 10 * 60 * 1000, // 10 minutes
  MAX_REDEEM_FAILURES_PER_IP_WINDOW: 15,
  MAX_FAILED_ATTEMPTS_PER_CODE: 5,
} as const;

export function isEmulatorEnvironment(): boolean {
  return process.env.FUNCTIONS_EMULATOR === "true";
}

function allowLocalEnvSecretFallback(): boolean {
  return isEmulatorEnvironment() || process.env.NODE_ENV === "test";
}

function readSecretValue(
  secret: typeof LINKING_CODE_HMAC_SECRET | typeof IP_HASH_HMAC_SECRET,
  envKey: "LINKING_CODE_HMAC_SECRET" | "IP_HASH_HMAC_SECRET"
): string {
  const fromSecretParam = secret.value();
  if (fromSecretParam) {
    return fromSecretParam;
  }
  if (allowLocalEnvSecretFallback()) {
    return process.env[envKey] || "";
  }
  return "";
}

/**
 * Shared Cloud Functions v2 callable options.
 * Enforces App Check in production; relaxes App Check only when running in the local Functions Emulator.
 */
export function getCallableOptions(
  secrets: Array<typeof LINKING_CODE_HMAC_SECRET | typeof IP_HASH_HMAC_SECRET> = []
): CallableOptions {
  return {
    enforceAppCheck: !isEmulatorEnvironment(),
    secrets,
  };
}

/**
 * Retrieves the linking-code HMAC secret for callables that only bind LINKING_CODE_HMAC_SECRET
 * (e.g., createLinkingCode). Secret separation against IP_HASH_HMAC_SECRET is enforced by
 * getSeparatedHmacSecrets() in callables that bind both secrets.
 */
export function getLinkingCodeHmacSecret(): string {
  const codeSecret = readSecretValue(LINKING_CODE_HMAC_SECRET, "LINKING_CODE_HMAC_SECRET");
  if (!codeSecret) {
    throw new HttpsError(
      "internal",
      "Server configuration error: linking code secret is not configured."
    );
  }
  return codeSecret;
}

/**
 * Retrieves both distinct secrets (used by redeemLinkingCode) and verifies separation.
 */
export function getSeparatedHmacSecrets(): {
  linkingCodeSecret: string;
  ipHashSecret: string;
} {
  const linkingCodeSecret = readSecretValue(
    LINKING_CODE_HMAC_SECRET,
    "LINKING_CODE_HMAC_SECRET"
  );
  const ipHashSecret = readSecretValue(IP_HASH_HMAC_SECRET, "IP_HASH_HMAC_SECRET");

  if (!linkingCodeSecret || !ipHashSecret) {
    throw new HttpsError(
      "internal",
      "Server configuration error: required HMAC secrets are not configured."
    );
  }

  if (linkingCodeSecret === ipHashSecret) {
    throw new HttpsError(
      "internal",
      "Server configuration error: linking code secret and IP hash secret must be distinct."
    );
  }

  return { linkingCodeSecret, ipHashSecret };
}
