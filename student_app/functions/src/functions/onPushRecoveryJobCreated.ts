import { getFirestore } from "firebase-admin/firestore";
import { onDocumentCreated } from "firebase-functions/v2/firestore";
import { COLLECTIONS, PUSH_DELIVERY_LIMITS } from "../config";
import { processPushRecoveryJob } from "../utils/pushDelivery";

export const onPushRecoveryJobCreated = onDocumentCreated(
  {
    document: `${COLLECTIONS.PUSH_RECOVERY_JOBS}/{jobId}`,
    region: "us-central1",
    retry: true,
    timeoutSeconds: PUSH_DELIVERY_LIMITS.WORKER_TIMEOUT_SECONDS,
  },
  async (event) => {
    const jobId = event.params.jobId;
    if (!jobId) return;
    await processPushRecoveryJob(getFirestore(), jobId);
  }
);
