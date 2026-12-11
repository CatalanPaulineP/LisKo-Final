import {
  DocumentReference,
  getFirestore,
  Timestamp,
} from "firebase-admin/firestore";
import { onDocumentUpdated } from "firebase-functions/v2/firestore";
import { COLLECTIONS, PUSH_DELIVERY_LIMITS } from "../config";
import {
  PushOutboxDocument,
  TripDocument,
} from "../types";
import { computeSafeArrivalOutboxId } from "../utils/crypto";

export const onTripUpdated = onDocumentUpdated(
  {
    document: "trips/{tripId}",
    region: "us-central1",
  },
  async (event) => {
    const snap = event.data;
    if (!snap) return;

    const before = snap.before.data() as TripDocument;
    const after = snap.after.data() as TripDocument;
    const tripId = event.params.tripId;

    // Genuine transition guard: Only fire when entering 'arrived' status
    if (before.status === "arrived" || after.status !== "arrived") {
      return;
    }

    const snapshots = after.arrivalParentLinkSnapshots;
    const arrivedAt = after.arrivedAt;
    const studentUid = after.userId;

    if (
      !Array.isArray(snapshots) ||
      snapshots.length === 0 ||
      !(arrivedAt instanceof Timestamp) ||
      typeof studentUid !== "string" ||
      studentUid.trim().length === 0
    ) {
      return;
    }

    const db = getFirestore();
    const expiresAt = Timestamp.fromMillis(
      arrivedAt.toMillis() + PUSH_DELIVERY_LIMITS.SAFE_ARRIVAL_EXPIRY_WINDOW_MS
    );

    for (const snapshot of snapshots) {
      if (
        typeof snapshot.parentUid !== "string" ||
        typeof snapshot.pairId !== "string" ||
        typeof snapshot.attemptId !== "string"
      ) {
        continue;
      }

      const parentUid = snapshot.parentUid.trim();
      const pairId = snapshot.pairId.trim();
      const attemptId = snapshot.attemptId.trim();

      const outboxId = computeSafeArrivalOutboxId(tripId, parentUid);
      const outboxRef = db
        .collection(COLLECTIONS.PUSH_OUTBOX)
        .doc(outboxId) as DocumentReference<PushOutboxDocument>;

      await db.runTransaction(async (tx) => {
        const outboxSnap = await tx.get(outboxRef);
        if (outboxSnap.exists) return;

        const outboxDoc: PushOutboxDocument = {
          outboxId,
          notificationType: "student_safe_arrival",
          senderRole: "student",
          recipientRole: "parent",
          recipientUid: parentUid,
          parentUid,
          studentUid,
          tripId,
          expectedPairId: pairId,
          expectedLinkAttemptId: attemptId,
          responseId: outboxId,
          caseId: tripId,
          eventId: tripId,
          status: "pending",
          createdAt: arrivedAt,
          expiresAt,
          updatedAt: arrivedAt,
        };

        tx.create(outboxRef, outboxDoc);
      });
    }
  }
);
