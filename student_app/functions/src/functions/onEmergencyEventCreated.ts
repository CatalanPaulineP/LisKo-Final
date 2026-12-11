import { getFirestore } from "firebase-admin/firestore";
import { onDocumentCreated } from "firebase-functions/v2/firestore";
import { COLLECTIONS, PUSH_DELIVERY_LIMITS } from "../config";
import {
  promoteEmergencyEvent,
  RawEmergencyEventData,
  recordRetryablePromotionFailure,
} from "../utils/emergencyPromotion";

export { RawEmergencyEventData };

/**
 * Idempotently promotes `emergency_events/{eventId}` into
 * `emergency_cases/{eventId}`, updates Student lock arrays under Option A,
 * creates deterministic Parent FCM outboxes strictly from the immutable
 * event-time `parentLinkSnapshots`, and marks `promotionStatus = "promoted"`.
 */
export async function processEmergencyEventCreation(
  eventId: string,
  eventData: RawEmergencyEventData
): Promise<void> {
  const db = getFirestore();
  try {
    await promoteEmergencyEvent(db, eventId, {}, eventData);
  } catch (error) {
    await recordRetryablePromotionFailure(db, eventId, error);
    throw error;
  }
}

export const onEmergencyEventCreated = onDocumentCreated(
  {
    document: `${COLLECTIONS.EMERGENCY_EVENTS}/{eventId}`,
    region: "us-central1",
    retry: true,
    timeoutSeconds: PUSH_DELIVERY_LIMITS.WORKER_TIMEOUT_SECONDS,
  },
  async (event) => {
    const snap = event.data;
    if (!snap) return;
    await processEmergencyEventCreation(
      event.params.eventId,
      snap.data() as RawEmergencyEventData
    );
  }
);
