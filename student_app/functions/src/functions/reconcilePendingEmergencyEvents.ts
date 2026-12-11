import { getFirestore } from "firebase-admin/firestore";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { reconcileDuePendingEmergencyEvents } from "../utils/emergencyPromotion";

/**
 * Scheduled due-event reconciler for pending emergency promotions.
 *
 * Processes a bounded batch of up to 20 due events (`promotionStatus == "pending"`
 * and `nextRetryAt <= now`) per invocation. Retryable failures advance
 * `nextRetryAt` with exponential backoff (capped at 15 minutes) so failing
 * items exit the due set and never starve newer emergencies.
 */
export const reconcilePendingEmergencyEvents = onSchedule(
  {
    schedule: "every 1 minutes",
    region: "us-central1",
    timeoutSeconds: 60,
  },
  async () => {
    await reconcileDuePendingEmergencyEvents(getFirestore());
  }
);
