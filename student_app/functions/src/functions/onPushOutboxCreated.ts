import { getFirestore } from "firebase-admin/firestore";
import { onDocumentCreated } from "firebase-functions/v2/firestore";
import { COLLECTIONS, PUSH_DELIVERY_LIMITS } from "../config";
import { processPushOutbox } from "../utils/pushDelivery";

export const onPushOutboxCreated = onDocumentCreated(
  {
    document: `${COLLECTIONS.PUSH_OUTBOX}/{responseId}`,
    region: "us-central1",
    retry: true,
    timeoutSeconds: PUSH_DELIVERY_LIMITS.WORKER_TIMEOUT_SECONDS,
  },
  async (event) => {
    const responseId = event.params.responseId;
    if (!responseId) return;
    await processPushOutbox(getFirestore(), responseId);
  }
);
