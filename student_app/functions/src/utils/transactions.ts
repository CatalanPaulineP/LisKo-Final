import { Firestore, Transaction } from "firebase-admin/firestore";
import { FunctionsErrorCode, HttpsError } from "firebase-functions/v2/https";

export type TxOutcome<T> =
  | { ok: true; data: T }
  | { ok: false; code: FunctionsErrorCode; message: string };

/**
 * Executes a Firestore transaction using the return-then-throw pattern.
 *
 * Throwing an HttpsError directly inside `db.runTransaction` aborts and rolls back all
 * transactional writes (such as rate-limit increments, per-code failure counters, or
 * expired-request status transitions). Returning `{ ok: false, ... }` allows those
 * security writes to commit atomically before throwing the HttpsError to the caller.
 */
export async function runOutcomeTransaction<T>(
  db: Firestore,
  updateFunction: (tx: Transaction) => Promise<TxOutcome<T>>
): Promise<T> {
  const outcome = await db.runTransaction(updateFunction);
  if (!outcome.ok) {
    throw new HttpsError(outcome.code, outcome.message);
  }
  return outcome.data;
}
