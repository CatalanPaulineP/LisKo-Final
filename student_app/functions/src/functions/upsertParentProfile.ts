import {
  DocumentReference,
  getFirestore,
  Query,
  Timestamp,
} from "firebase-admin/firestore";
import { onCall } from "firebase-functions/v2/https";
import { COLLECTIONS, getCallableOptions } from "../config";
import {
  AccountLinkDocument,
  ParentProfileDocument,
  UpsertParentProfileResponse,
} from "../types";
import { runOutcomeTransaction } from "../utils/transactions";
import {
  requireAuthenticatedUid,
  validateFullNameInput,
  validateRelationshipInput,
} from "../utils/validation";

export const upsertParentProfile = onCall(
  getCallableOptions(),
  async (request): Promise<UpsertParentProfileResponse> => {
    // Derive parentUid exclusively from verified Firebase Auth UID; never accept from client.
    const parentUid = requireAuthenticatedUid(request);
    const fullName = validateFullNameInput(request.data);
    const relationshipInput = validateRelationshipInput(request.data);

    const db = getFirestore();
    const parentRef = db
      .collection(COLLECTIONS.PARENTS)
      .doc(parentUid) as DocumentReference<ParentProfileDocument>;
    const parentLinksQuery = db
      .collection(COLLECTIONS.ACCOUNT_LINKS)
      .where("parentUid", "==", parentUid) as Query<AccountLinkDocument>;

    return runOutcomeTransaction<UpsertParentProfileResponse>(db, async (tx) => {
      const now = Timestamp.fromMillis(Date.now());

      // Phase 1: All Firestore reads before any writes.
      const [parentSnap, linksSnap] = await Promise.all([
        tx.get(parentRef),
        tx.get(parentLinksQuery),
      ]);

      const existing = parentSnap.exists ? parentSnap.data() : undefined;
      const createdAt = existing?.createdAt ?? now;
      const relationship =
        relationshipInput !== undefined
          ? relationshipInput
          : (existing?.relationship ?? null);

      // Phase 2: Upsert owner-only parent profile document.
      tx.set(
        parentRef,
        {
          parentUid,
          fullName,
          relationship,
          createdAt,
          updatedAt: now,
        },
        { merge: true }
      );

      // Update display snapshots ONLY on pending and active relationships.
      // Rejected, expired, and unlinked historical records remain untouched.
      for (const linkDoc of linksSnap.docs) {
        const status = linkDoc.data().status;
        if (status === "pending" || status === "active") {
          tx.update(linkDoc.ref, {
            parentFullName: fullName,
            parentRelationship: relationship,
            updatedAt: now,
          });
        }
      }

      return {
        ok: true,
        data: {
          parentUid,
          fullName,
          relationship,
          updatedAt: now.toMillis(),
        },
      };
    });
  }
);
