import { getFirestore } from "firebase-admin/firestore";
import { onDocumentCreated } from "firebase-functions/v2/firestore";
import { COLLECTIONS, PUSH_DELIVERY_LIMITS, SUBCOLLECTIONS } from "../config";
import { processPushDelivery } from "../utils/pushDelivery";

export const onPushDeliveryCreated = onDocumentCreated(
  {
    document: `${COLLECTIONS.PUSH_OUTBOX}/{responseId}/${SUBCOLLECTIONS.PUSH_DELIVERIES}/{tokenHash}`,
    region: "us-central1",
    retry: true,
    timeoutSeconds: PUSH_DELIVERY_LIMITS.WORKER_TIMEOUT_SECONDS,
  },
  async (event) => {
    const responseId = event.params.responseId;
    const tokenHash = event.params.tokenHash;
    if (!responseId || !tokenHash) return;
    await processPushDelivery(getFirestore(), responseId, tokenHash);
  }
);
