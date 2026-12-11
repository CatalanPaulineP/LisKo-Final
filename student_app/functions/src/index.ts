import { getApps, initializeApp } from "firebase-admin/app";

if (getApps().length === 0) {
  initializeApp();
}

export { approveLinkingRequest } from "./functions/approveLinkingRequest";
export { rejectLinkingRequest } from "./functions/rejectLinkingRequest";
export { unlinkParent } from "./functions/unlinkParent";
export { upsertStudentProfile } from "./functions/upsertStudentProfile";
export { upsertParentProfile } from "./functions/upsertParentProfile";
export { onEmergencyEventCreated } from "./functions/onEmergencyEventCreated";
export { reconcilePendingEmergencyEvents } from "./functions/reconcilePendingEmergencyEvents";
export { recordEmergencyEvent } from "./functions/recordEmergencyEvent";
export { markEmergencySeen } from "./functions/markEmergencySeen";
export { acknowledgeEmergencyCase } from "./functions/acknowledgeEmergencyCase";
export { resolveEmergencyCase } from "./functions/resolveEmergencyCase";
export { sendEmergencyQuickResponse } from "./functions/sendEmergencyQuickResponse";
export { registerFcmToken, unregisterFcmToken } from "./functions/registerFcmToken";
export { onPushOutboxCreated } from "./functions/onPushOutboxCreated";
export { onPushDeliveryCreated } from "./functions/onPushDeliveryCreated";
export { onPushRecoveryJobCreated } from "./functions/onPushRecoveryJobCreated";
export { markTripArrived } from "./functions/markTripArrived";
export { onTripUpdated } from "./functions/onTripUpdated";
export {
  getParentProfile,
  getParentAccountLinks,
  getLinkedStudents,
  getStudentTrips,
  getStudentEmergencyEvents,
  getStudentEmergencyCases,
} from "./functions/parentReadCallables";
