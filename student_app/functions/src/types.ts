import { Timestamp } from "firebase-admin/firestore";

export type LinkingCodeStatus =
  | "active"
  | "redeemed"
  | "locked"
  | "expired"
  | "revoked";

export type AccountLinkStatus =
  | "pending"
  | "active"
  | "rejected"
  | "unlinked"
  | "expired";

export interface LinkingCodeDocument {
  codeHash: string;
  studentUid: string;
  status: LinkingCodeStatus;
  createdAt: Timestamp;
  expiresAt: Timestamp;
  failedAttempts: number;
  redeemedAt: Timestamp | null;
  redeemedByParentUid: string | null;
  attemptId: string | null;
}

export type ParentRelationship = "Parent" | "Guardian";

export interface AccountLinkDocument {
  pairId: string;
  studentUid: string;
  parentUid: string;
  status: AccountLinkStatus;
  attemptId: string;
  requestedAt: Timestamp;
  expiresAt: Timestamp;
  updatedAt: Timestamp;
  approvedAt: Timestamp | null;
  rejectedAt: Timestamp | null;
  unlinkedAt: Timestamp | null;
  unlinkedByUid: string | null;
  parentFullName?: string | null;
  parentRelationship?: ParentRelationship | null;
}

export interface StudentLinkStateDocument {
  studentUid: string;
  fullName?: string;
  campus?: string;
  activeParentUids: string[];
  pendingEmergencyEventIds?: string[];
  lastPendingEmergencyEventId?: string | null;
  activeEmergencyCaseIds?: string[];
  createdAt?: Timestamp;
  updatedAt: Timestamp;
}

export type EmergencyCaseStatus = "new" | "seen" | "acknowledged" | "resolved";

export type EmergencyEventType = "SOS" | "TIMEOUT_ESCALATION";

export interface EmergencyParentLinkSnapshot {
  parentUid: string;
  pairId: string;
  attemptId: string;
}

export type EmergencySnapshotProvenance =
  | "server_recorded_online"
  | "offline_delayed_unverified";

export type EmergencyNotificationEligibility =
  | "eligible"
  | "no_active_parents"
  | "suppressed_offline_unverifiable_event_time";

export type EmergencyPromotionStatus =
  | "pending"
  | "promoted"
  | "failed_permanent";

export interface EmergencyEventDocument {
  userId: string;
  installationId: string;
  deviceId: string;
  tripId: string;
  emergencyType: EmergencyEventType;
  triggeredAt: Timestamp;
  triggeredAtSource?: "client_reported";
  latitude?: number;
  longitude?: number;
  status: "active";
  tripLockRequired: boolean;
  parentSnapshotAt: Timestamp;
  snapshotPolicyVersion: 1;
  snapshotProvenance?: EmergencySnapshotProvenance;
  notificationEligibility?: EmergencyNotificationEligibility;
  parentLinkSnapshots?: EmergencyParentLinkSnapshot[];
  promotionStatus?: EmergencyPromotionStatus;
  promotionAttemptCount?: number;
  nextRetryAt?: Timestamp;
  promotionErrorCode?: string | null;
  promotedAt?: Timestamp | null;
  recordedAt: Timestamp;
}

export type ArrivalProvenance =
  | "server_recorded_online"
  | "offline_delayed_unverified";

export interface TripDocument {
  userId: string;
  installationId: string;
  destination: string;
  estimatedTravelMinutes: number;
  startedAt: Timestamp;
  expectedArrivalAt?: Timestamp;
  completedAt?: Timestamp;
  status: string;
  startLocationLat?: number;
  startLocationLng?: number;
  wasExtended?: boolean;
  arrivedAt?: Timestamp;
  clientReportedArrivalAt?: Timestamp;
  arrivalProvenance?: ArrivalProvenance;
  arrivalParentLinkSnapshots?: EmergencyParentLinkSnapshot[];
  arrivalSnapshotPolicyVersion?: 1;
  suppressedReason?: string | null;
  repairedAt?: Timestamp | null;
}

export interface MarkTripArrivedInput {
  tripId: string;
  clientReportedArrivalAtMs: number;
}

export interface MarkTripArrivedResponse {
  tripId: string;
  studentUid: string;
  status: "arrived";
  arrivedAt: number | null;
  repairedAt?: number | null;
  activeParentCount: number;
  repaired: boolean;
  outcome: "arrived" | "already_arrived" | "repaired_legacy_arrival";
}

export interface RecordEmergencyEventResponse {
  eventId: string;
  caseId?: string;
  studentUid: string;
  tripLockRequired: boolean;
  snapshotPolicyVersion: 1;
  snapshotProvenance?: EmergencySnapshotProvenance;
  notificationEligibility?: EmergencyNotificationEligibility;
  recordedAt: number;
  recordingOutcome: "recorded" | "already_recorded";
  repeatCount?: number;
  isRepeated?: boolean;
}

export interface EmergencyCaseDocument {
  caseId?: string;
  eventId: string;
  studentUid: string;
  tripId: string;
  emergencyType: EmergencyEventType | string;
  triggeredAt: Timestamp;
  latitude?: number | null;
  longitude?: number | null;
  status: EmergencyCaseStatus;
  tripLockRequired: boolean;
  parentSnapshotAt?: Timestamp | null;
  snapshotPolicyVersion?: 1 | null;
  snapshotProvenance?: EmergencySnapshotProvenance | null;
  notificationEligibility?: EmergencyNotificationEligibility | null;
  createdAt: Timestamp;
  updatedAt: Timestamp;
  seenAt: Timestamp | null;
  seenByParentUid: string | null;
  acknowledgedAt: Timestamp | null;
  acknowledgedByParentUid: string | null;
  resolvedAt: Timestamp | null;
  resolvedByParentUid: string | null;
  repeatCount?: number;
  lastRepeatedAt?: Timestamp | null;
  lastEventId?: string | null;
}

export interface EmergencyCaseTransitionResponse {
  caseId: string;
  eventId: string;
  studentUid: string;
  status: EmergencyCaseStatus;
  tripLockRequired: boolean;
  activeEmergencyCaseCount: number;
  updatedAt: number;
}

export interface ParentProfileDocument {
  parentUid: string;
  fullName: string;
  relationship: ParentRelationship | null;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

export interface RateLimitDocument {
  key: string;
  count: number;
  windowStart: Timestamp;
  windowExpiresAt: Timestamp;
  updatedAt: Timestamp;
}

export interface CreateLinkingCodeResponse {
  code: string;
  expiresAt: number;
}

export interface RedeemLinkingCodeResponse {
  pairId: string;
  studentUid: string;
  parentUid: string;
  attemptId: string;
  status: "pending";
  expiresAt: number;
}

export interface ApproveLinkingRequestResponse {
  pairId: string;
  studentUid: string;
  parentUid: string;
  status: "active";
  activeParentCount: number;
}

export interface RejectLinkingRequestResponse {
  pairId: string;
  studentUid: string;
  parentUid: string;
  status: "rejected";
}

export interface UnlinkParentResponse {
  pairId: string;
  studentUid: string;
  parentUid: string;
  status: "unlinked";
  activeParentCount: number;
}

export interface UpsertStudentProfileResponse {
  studentUid: string;
  fullName: string;
  campus: string;
  updatedAt: number;
}

export interface UpsertParentProfileResponse {
  parentUid: string;
  fullName: string;
  relationship: ParentRelationship | null;
  updatedAt: number;
}

export type EmergencyQuickResponseMessageType = "preset" | "custom";

export type EmergencyQuickResponsePresetKey =
  | "seen_sos"
  | "contacting_someone"
  | "coming_to_help"
  | "contacted_nearby";

export interface EmergencyQuickResponseDocument {
  responseId: string;
  caseId: string;
  eventId: string;
  studentUid: string;
  parentUid: string;
  parentNameSnapshot: string;
  messageType: EmergencyQuickResponseMessageType;
  presetKey: EmergencyQuickResponsePresetKey | null;
  body: string;
  clientRequestId: string;
  createdAt: Timestamp;
}

export interface SendEmergencyQuickResponseResponse {
  responseId: string;
  caseId: string;
  eventId: string;
  studentUid: string;
  parentUid: string;
  parentNameSnapshot: string;
  messageType: EmergencyQuickResponseMessageType;
  presetKey: EmergencyQuickResponsePresetKey | null;
  body: string;
  clientRequestId: string;
  createdAt: number;
  outcome: "created" | "already_recorded";
}

export type FcmTokenPlatform = "android" | "ios";

export type FcmTokenAppRole = "student" | "parent";

export type PushNotificationType =
  | "parent_quick_response"
  | "student_emergency_sos"
  | "student_emergency_timeout"
  | "student_safe_arrival";

export interface FcmTokenDocument {
  tokenHash: string;
  uid: string;
  appRole: FcmTokenAppRole;
  token: string;
  platform: FcmTokenPlatform;
  installationId: string;
  ownershipGeneration: number;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

export interface FcmTokenGenerationDocument {
  tokenHash: string;
  lastOwnershipGeneration: number;
  updatedAt: Timestamp;
}

export interface RegisterFcmTokenResponse {
  tokenHash: string;
  uid: string;
  appRole: FcmTokenAppRole;
  ownershipGeneration: number;
  recoveryJobId: string;
  updatedAt: number;
}

export interface UnregisterFcmTokenResponse {
  tokenHash: string;
  removed: boolean;
}

export type PushOutboxStatus =
  | "pending"
  | "waiting_for_token"
  | "dispatched"
  | "expired";

export interface PushOutboxDocument {
  outboxId?: string;
  notificationType?: PushNotificationType;
  senderRole?: FcmTokenAppRole;
  recipientRole?: FcmTokenAppRole;
  recipientUid?: string;
  parentUid?: string | null;
  tripId?: string | null;
  expectedPairId?: string | null;
  expectedLinkAttemptId?: string | null;
  responseId: string;
  caseId: string;
  eventId: string;
  studentUid: string;
  status: PushOutboxStatus;
  createdAt: Timestamp;
  expiresAt: Timestamp;
  updatedAt: Timestamp;
}

export type PushDeliveryStatus =
  | "pending"
  | "in_progress"
  | "authorized_sending"
  | "retry_pending"
  | "submitted_to_fcm"
  | "suppressed_emulator"
  | "permanent_failure"
  | "invalidated_rebound"
  | "suppressed_revoked"
  | "suppressed_resolved"
  | "expired";

export interface PushDeliveryDocument {
  outboxId?: string;
  notificationType?: PushNotificationType;
  recipientRole?: FcmTokenAppRole;
  recipientUid?: string;
  parentUid?: string | null;
  tripId?: string | null;
  expectedPairId?: string | null;
  expectedLinkAttemptId?: string | null;
  responseId: string;
  caseId: string;
  eventId: string;
  tokenHash: string;
  studentUid: string;
  expectedOwnershipGeneration: number;
  status: PushDeliveryStatus;
  attemptCount: number;
  activeAttemptId: string | null;
  leaseExpiresAt: Timestamp | null;
  lastErrorCode: string | null;
  submittedAt: Timestamp | null;
  createdAt: Timestamp;
  expiresAt: Timestamp;
  updatedAt: Timestamp;
}

export type PushRecoveryJobStatus =
  | "pending"
  | "in_progress"
  | "continued"
  | "completed"
  | "invalidated_rebound"
  | "expired"
  | "exhausted";

export interface PushRecoveryJobDocument {
  jobId: string;
  studentUid: string;
  recipientUid?: string;
  recipientRole?: FcmTokenAppRole;
  tokenHash: string;
  expectedOwnershipGeneration: number;
  sequence: number;
  cursorCreatedAt: Timestamp | null;
  cursorDocId: string | null;
  status: PushRecoveryJobStatus;
  activeAttemptId: string | null;
  leaseExpiresAt: Timestamp | null;
  attemptCount: number;
  nextJobId: string | null;
  createdAt: Timestamp;
  expiresAt: Timestamp;
  updatedAt: Timestamp;
}
