import * as admin from "firebase-admin";
import http from "http";
import fs from "fs";
import path from "path";
import { computePairId, generateAttemptId } from "../../src/utils/crypto";
import { COLLECTIONS } from "../../src/config";
import { Timestamp } from "firebase-admin/firestore";
import { AccountLinkDocument, ParentRelationship } from "../../src/types";

export const PROJECT_ID = "lisko-25162";
export const AUTH_EMULATOR_HOST = "127.0.0.1:9099";
export const FIRESTORE_EMULATOR_HOST = "127.0.0.1:8080";
export const FUNCTIONS_EMULATOR_HOST = "127.0.0.1:5001";

// Helper to read local secrets from functions/.secret.local if present
export function getLocalHmacSecrets(): { codeSecret: string; ipSecret: string } {
  const secretPath = path.join(__dirname, "../../.secret.local");
  let codeSecret = process.env.LINKING_CODE_HMAC_SECRET || "test_linking_code_secret_12345";
  let ipSecret = process.env.IP_HASH_HMAC_SECRET || "test_ip_hash_secret_67890";

  if (fs.existsSync(secretPath)) {
    const content = fs.readFileSync(secretPath, "utf8");
    const codeMatch = content.match(/LINKING_CODE_HMAC_SECRET=([^\r\n]+)/);
    const ipMatch = content.match(/IP_HASH_HMAC_SECRET=([^\r\n]+)/);
    if (codeMatch && codeMatch[1]) codeSecret = codeMatch[1].trim();
    if (ipMatch && ipMatch[1]) ipSecret = ipMatch[1].trim();
  }

  return { codeSecret, ipSecret };
}

const { codeSecret, ipSecret } = getLocalHmacSecrets();

process.env.FIREBASE_AUTH_EMULATOR_HOST = AUTH_EMULATOR_HOST;
process.env.FIRESTORE_EMULATOR_HOST = FIRESTORE_EMULATOR_HOST;
process.env.FUNCTIONS_EMULATOR = "true";
process.env.LINKING_CODE_HMAC_SECRET = codeSecret;
process.env.IP_HASH_HMAC_SECRET = ipSecret;
process.env.NODE_ENV = "test";
process.env.GCLOUD_PROJECT = PROJECT_ID;

// Initialize admin app if not already initialized
if (admin.apps.length === 0) {
  admin.initializeApp({
    projectId: PROJECT_ID,
  });
}

export const db = admin.firestore();
export const auth = admin.auth();

export interface SyntheticAccount {
  uid: string;
  email: string;
  idToken: string;
}

export type CallableResult<T> =
  | { ok: true; data: T }
  | { ok: false; code: string; message: string };

/**
 * Creates a synthetic user directly via the Auth Emulator REST endpoint
 * and acquires an idToken for authenticated callable function requests.
 */
export async function createSyntheticUser(prefix: string): Promise<SyntheticAccount> {
  const randomSuffix = Math.floor(Math.random() * 1000000);
  const email = `${prefix}_${Date.now()}_${randomSuffix}@synthetic.lisko.test`;
  const password = "TestPassword123!";

  // 1. Create user via admin SDK
  const userRecord = await auth.createUser({
    email,
    password,
    displayName: `Synthetic ${prefix}`,
  });

  // 2. Exchange credentials for an idToken via Auth Emulator REST API
  const idToken = await signInWithPassword(email, password);

  return {
    uid: userRecord.uid,
    email,
    idToken,
  };
}

/**
 * Signs in a user using the Auth Emulator REST API to get a valid ID Token.
 */
function signInWithPassword(email: string, password: string): Promise<string> {
  return new Promise((resolve, reject) => {
    const postData = JSON.stringify({
      email,
      password,
      returnSecureToken: true,
    });

    const req = http.request(
      `http://${AUTH_EMULATOR_HOST}/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=fake-emulator-key`,
      {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "Content-Length": Buffer.byteLength(postData),
        },
      },
      (res) => {
        let body = "";
        res.on("data", (chunk) => (body += chunk));
        res.on("end", () => {
          try {
            const parsed = JSON.parse(body);
            if (parsed.idToken) {
              resolve(parsed.idToken);
            } else {
              reject(new Error(`Failed to sign in synthetic user: ${body}`));
            }
          } catch (e) {
            reject(e);
          }
        });
      }
    );

    req.on("error", reject);
    req.write(postData);
    req.end();
  });
}

/**
 * Invokes a Cloud Function callable endpoint on the Functions Emulator.
 */
export function callCallableFunction<T>(
  functionName: string,
  data: unknown,
  idToken?: string
): Promise<CallableResult<T>> {
  return new Promise((resolve, reject) => {
    const postData = JSON.stringify({ data });

    const headers: Record<string, string> = {
      "Content-Type": "application/json",
      "Content-Length": String(Buffer.byteLength(postData)),
    };

    if (idToken) {
      headers["Authorization"] = `Bearer ${idToken}`;
    }

    const req = http.request(
      `http://${FUNCTIONS_EMULATOR_HOST}/${PROJECT_ID}/us-central1/${functionName}`,
      {
        method: "POST",
        headers,
      },
      (res) => {
        let body = "";
        res.on("data", (chunk) => (body += chunk));
        res.on("end", () => {
          try {
            const parsed = JSON.parse(body);
            if (parsed.result !== undefined) {
              resolve({ ok: true, data: parsed.result as T });
            } else if (parsed.error) {
              const statusStr =
                typeof parsed.error.status === "string"
                  ? parsed.error.status.toLowerCase()
                  : "error";
              resolve({
                ok: false,
                code: statusStr,
                message: parsed.error.message || "Callable execution error",
              });
            } else {
              resolve({ ok: true, data: parsed as T });
            }
          } catch (e) {
            reject(new Error(`Failed to parse response from ${functionName}: ${body}`));
          }
        });
      }
    );

    req.on("error", reject);
    req.write(postData);
    req.end();
  });
}

/**
 * Bounded polling helper to wait for asynchronous trigger processing in Firestore.
 */
export async function pollUntil(
  checkFn: () => Promise<boolean>,
  timeoutMs = 5000,
  intervalMs = 150
): Promise<boolean> {
  const start = Date.now();
  while (Date.now() - start < timeoutMs) {
    const matched = await checkFn();
    if (matched) return true;
    await new Promise((resolve) => setTimeout(resolve, intervalMs));
  }
  return false;
}

/**
 * Seeds a pending AccountLinkDocument directly into Firestore for integration testing
 * without depending on legacy 6-digit linking calls.
 */
export async function seedPendingLink(
  studentUid: string,
  parentUid: string,
  parentFullName = "Elena Reyes",
  parentRelationship: ParentRelationship = "Parent"
): Promise<{ pairId: string; attemptId: string }> {
  const pairId = computePairId(studentUid, parentUid);
  const attemptId = generateAttemptId();
  const now = Timestamp.now();
  const expiresAt = Timestamp.fromMillis(Date.now() + 24 * 60 * 60 * 1000);

  const docData: AccountLinkDocument = {
    pairId,
    studentUid,
    parentUid,
    status: "pending",
    attemptId,
    requestedAt: now,
    expiresAt,
    updatedAt: now,
    parentFullName,
    parentRelationship,
    approvedAt: null,
    rejectedAt: null,
    unlinkedAt: null,
    unlinkedByUid: null,
  };

  await db.collection(COLLECTIONS.ACCOUNT_LINKS).doc(pairId).set(docData);
  return { pairId, attemptId };
}

