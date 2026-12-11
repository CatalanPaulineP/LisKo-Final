import { isIP } from "net";
import { CallableRequest, HttpsError } from "firebase-functions/v2/https";
import {
  PROFILE_LIMITS,
  PUSH_DELIVERY_LIMITS,
  QUICK_RESPONSE_LIMITS,
  QUICK_RESPONSE_PRESETS,
} from "../config";
import {
  EmergencyEventType,
  EmergencyQuickResponseMessageType,
  EmergencyQuickResponsePresetKey,
  FcmTokenAppRole,
  FcmTokenPlatform,
  MarkTripArrivedInput,
  ParentRelationship,
} from "../types";

const SIX_DIGIT_CODE_REGEX = /^\d{6}$/;
const PAIR_ID_REGEX = /^[0-9a-f]{64}$/;
const ATTEMPT_ID_REGEX = /^[0-9a-f]{32}$/;
// eslint-disable-next-line no-control-regex
const CONTROL_CHAR_REGEX = /[\u0000-\u001F\u007F-\u009F]/;
const HAS_UNICODE_LETTER_REGEX = /\p{L}/u;
const VALID_FULL_NAME_REGEX = /^[\p{L} '.-]+$/u;
const CLIENT_REQUEST_ID_REGEX = /^[A-Za-z0-9_-]{8,128}$/;

/**
 * Enforces Firebase Authentication (Anonymous Auth UID) on every callable function.
 */
export function requireAuthenticatedUid(request: CallableRequest<unknown>): string {
  const uid = request.auth?.uid;
  if (typeof uid !== "string" || uid.trim().length === 0) {
    throw new HttpsError(
      "unauthenticated",
      "Authentication is required to perform this action."
    );
  }
  return uid;
}

function asRecord(data: unknown): Record<string, unknown> {
  if (data === null || typeof data !== "object" || Array.isArray(data)) {
    throw new HttpsError("invalid-argument", "Request payload must be an object.");
  }
  return data as Record<string, unknown>;
}

/**
 * Validates a 6-digit linking code input string.
 */
export function validateLinkingCodeInput(data: unknown): string {
  const payload = asRecord(data);
  const rawCode = payload.code;
  if (typeof rawCode !== "string") {
    throw new HttpsError("invalid-argument", "A 6-digit linking code string is required.");
  }
  const trimmed = rawCode.trim();
  if (!SIX_DIGIT_CODE_REGEX.test(trimmed)) {
    throw new HttpsError("invalid-argument", "Linking code must be exactly 6 numeric digits.");
  }
  return trimmed;
}

/**
 * Validates a SHA-256 hex pairId input string.
 */
export function validatePairIdInput(data: unknown): string {
  const payload = asRecord(data);
  const rawPairId = payload.pairId;
  if (typeof rawPairId !== "string") {
    throw new HttpsError("invalid-argument", "A valid pairId string is required.");
  }
  const trimmed = rawPairId.trim().toLowerCase();
  if (!PAIR_ID_REGEX.test(trimmed)) {
    throw new HttpsError("invalid-argument", "Invalid pairId format.");
  }
  return trimmed;
}

/**
 * Validates an attemptId input string.
 */
export function validateAttemptIdInput(data: unknown): string {
  const payload = asRecord(data);
  const rawAttemptId = payload.attemptId;
  if (typeof rawAttemptId !== "string") {
    throw new HttpsError("invalid-argument", "A valid attemptId string is required.");
  }
  const trimmed = rawAttemptId.trim().toLowerCase();
  if (!ATTEMPT_ID_REGEX.test(trimmed)) {
    throw new HttpsError("invalid-argument", "Invalid attemptId format.");
  }
  return trimmed;
}

/**
 * Validates an emergency caseId (matches originating emergency_events document ID).
 */
export function validateCaseIdInput(data: unknown): string {
  const payload = asRecord(data);
  const rawCaseId = payload.caseId;
  if (typeof rawCaseId !== "string") {
    throw new HttpsError("invalid-argument", "A valid caseId string is required.");
  }
  const trimmed = rawCaseId.trim();
  if (trimmed.length === 0 || trimmed.length > 128 || trimmed.includes("/")) {
    throw new HttpsError("invalid-argument", "Invalid caseId format.");
  }
  return trimmed;
}

export interface RecordEmergencyEventInput {
  eventId: string;
  installationId: string;
  deviceId: string;
  tripId: string;
  emergencyType: EmergencyEventType;
  triggeredAtMs: number;
  latitude?: number;
  longitude?: number;
}

/**
 * Validates the client-supplied, non-authoritative portion of an emergency event.
 * Snapshot and ownership fields are deliberately not accepted from the client.
 */
export function validateRecordEmergencyEventInput(
  data: unknown
): RecordEmergencyEventInput {
  const payload = asRecord(data);
  const allowedKeys = new Set([
    "eventId",
    "installationId",
    "deviceId",
    "tripId",
    "emergencyType",
    "triggeredAtMs",
    "latitude",
    "longitude",
  ]);
  if (Object.keys(payload).some((key) => !allowedKeys.has(key))) {
    throw new HttpsError(
      "invalid-argument",
      "Request contains unsupported or server-controlled fields."
    );
  }

  const eventId = typeof payload.eventId === "string" ? payload.eventId.trim() : "";
  if (
    eventId.length > 128 ||
    !/^evt_[A-Za-z0-9_-]{1,124}$/.test(eventId)
  ) {
    throw new HttpsError("invalid-argument", "Invalid emergency event ID.");
  }

  const installationId =
    typeof payload.installationId === "string"
      ? payload.installationId.trim()
      : "";
  const deviceId =
    typeof payload.deviceId === "string" ? payload.deviceId.trim() : "";
  const tripId = typeof payload.tripId === "string" ? payload.tripId.trim() : "";
  if (
    installationId.length === 0 ||
    installationId.length > 128 ||
    deviceId.length === 0 ||
    deviceId.length > 128 ||
    tripId.length > 128
  ) {
    throw new HttpsError("invalid-argument", "Invalid emergency event metadata.");
  }

  const emergencyType = payload.emergencyType;
  if (emergencyType !== "SOS" && emergencyType !== "TIMEOUT_ESCALATION") {
    throw new HttpsError("invalid-argument", "Invalid emergency event type.");
  }

  const triggeredAtMs = payload.triggeredAtMs;
  const earliestAcceptedTime = Date.UTC(2000, 0, 1);
  const latestAcceptedTime = Date.now() + 5 * 60 * 1000;
  if (
    typeof triggeredAtMs !== "number" ||
    !Number.isSafeInteger(triggeredAtMs) ||
    triggeredAtMs < earliestAcceptedTime ||
    triggeredAtMs > latestAcceptedTime
  ) {
    throw new HttpsError("invalid-argument", "Invalid emergency event timestamp.");
  }

  const hasLatitude = Object.prototype.hasOwnProperty.call(payload, "latitude");
  const hasLongitude = Object.prototype.hasOwnProperty.call(payload, "longitude");
  const latitude = payload.latitude;
  const longitude = payload.longitude;
  const bothCoordinatesOmitted = !hasLatitude && !hasLongitude;
  const bothCoordinatesNull =
    hasLatitude && hasLongitude && latitude === null && longitude === null;
  let validCoordinates: { latitude: number; longitude: number } | undefined;
  if (
    hasLatitude &&
    hasLongitude &&
    typeof latitude === "number" &&
    Number.isFinite(latitude) &&
    latitude >= -90 &&
    latitude <= 90 &&
    typeof longitude === "number" &&
    Number.isFinite(longitude) &&
    longitude >= -180 &&
    longitude <= 180
  ) {
    validCoordinates = { latitude, longitude };
  }
  if (
    !bothCoordinatesOmitted &&
    !bothCoordinatesNull &&
    !validCoordinates
  ) {
    throw new HttpsError("invalid-argument", "Invalid emergency coordinates.");
  }

  return {
    eventId,
    installationId,
    deviceId,
    tripId,
    emergencyType,
    triggeredAtMs,
    ...validCoordinates,
  };
}

/**
 * Validates and normalizes a Student or Parent Full Name input.
 * - Rejects control characters.
 * - Trims leading/trailing spaces and collapses internal whitespace.
 * - Enforces length [2, 80], at least one Unicode letter, and allowed characters only.
 */
export function validateFullNameInput(data: unknown): string {
  const payload = asRecord(data);
  const rawName = payload.fullName;
  if (typeof rawName !== "string") {
    throw new HttpsError("invalid-argument", "A fullName string is required.");
  }
  if (CONTROL_CHAR_REGEX.test(rawName)) {
    throw new HttpsError("invalid-argument", "Full name contains invalid control characters.");
  }
  const normalized = rawName.trim().replace(/\s+/g, " ");
  if (normalized.length < PROFILE_LIMITS.FULL_NAME_MIN_LENGTH) {
    throw new HttpsError(
      "invalid-argument",
      `Full name must be at least ${PROFILE_LIMITS.FULL_NAME_MIN_LENGTH} characters.`
    );
  }
  if (normalized.length > PROFILE_LIMITS.FULL_NAME_MAX_LENGTH) {
    throw new HttpsError(
      "invalid-argument",
      `Full name must be at most ${PROFILE_LIMITS.FULL_NAME_MAX_LENGTH} characters.`
    );
  }
  if (!HAS_UNICODE_LETTER_REGEX.test(normalized)) {
    throw new HttpsError("invalid-argument", "Full name must contain at least one letter.");
  }
  if (!VALID_FULL_NAME_REGEX.test(normalized)) {
    throw new HttpsError(
      "invalid-argument",
      "Full name may only contain letters, spaces, apostrophes, hyphens, and periods."
    );
  }
  return normalized;
}

/**
 * Validates an optional campus string input. Returns undefined when omitted or null.
 */
export function validateCampusInput(data: unknown): string | undefined {
  const payload = asRecord(data);
  if (!("campus" in payload) || payload.campus === undefined || payload.campus === null) {
    return undefined;
  }
  if (typeof payload.campus !== "string") {
    throw new HttpsError("invalid-argument", "Campus must be a string.");
  }
  if (CONTROL_CHAR_REGEX.test(payload.campus)) {
    throw new HttpsError("invalid-argument", "Campus contains invalid control characters.");
  }
  const normalized = payload.campus.trim().replace(/\s+/g, " ");
  if (normalized.length === 0) {
    throw new HttpsError("invalid-argument", "Campus cannot be empty.");
  }
  if (normalized.length > PROFILE_LIMITS.CAMPUS_MAX_LENGTH) {
    throw new HttpsError(
      "invalid-argument",
      `Campus must be at most ${PROFILE_LIMITS.CAMPUS_MAX_LENGTH} characters.`
    );
  }
  return normalized;
}

/**
 * Validates an optional parent relationship input.
 * - Omitted / undefined -> returns undefined (preserve existing on update, null on create)
 * - null -> returns null
 * - Approved string ("Parent" | "Guardian") -> returns approved value
 * - Any other value -> throws invalid-argument
 */
export function validateRelationshipInput(
  data: unknown
): ParentRelationship | null | undefined {
  const payload = asRecord(data);
  if (!("relationship" in payload) || payload.relationship === undefined) {
    return undefined;
  }
  if (payload.relationship === null) {
    return null;
  }
  if (typeof payload.relationship !== "string") {
    throw new HttpsError("invalid-argument", "Relationship must be Parent, Guardian, or null.");
  }
  const trimmed = payload.relationship.trim();
  if (
    !(PROFILE_LIMITS.APPROVED_RELATIONSHIPS as readonly string[]).includes(trimmed)
  ) {
    throw new HttpsError(
      "invalid-argument",
      "Relationship must be one of: Parent, Guardian."
    );
  }
  return trimmed as ParentRelationship;
}

function normalizeAndValidateIp(raw: unknown): string | null {
  if (typeof raw !== "string") {
    return null;
  }
  const trimmed = raw.trim();
  if (!trimmed) {
    return null;
  }
  const normalized = trimmed.startsWith("::ffff:")
    ? trimmed.slice("::ffff:".length)
    : trimmed;
  return isIP(normalized) !== 0 ? normalized : null;
}

/**
 * Extracts a trustworthy client IP strictly from server-side HTTP transport metadata (`request.rawRequest`).
 *
 * Security rules:
 * - NEVER reads IP addresses from `request.data`.
 * - NEVER trusts the leftmost `X-Forwarded-For` value (which is client-spoofable behind Cloud Run / GFE).
 *   When `X-Forwarded-For` is present, selects the rightmost valid IP appended by the trusted Google Front End.
 * - Falls back to `rawRequest.ip` / `rawRequest.socket.remoteAddress` only when `X-Forwarded-For` is absent.
 * - Returns `null` if no valid, trustworthy IP is available (never `"unknown"`).
 */
export function extractTrustedClientIp(request: CallableRequest<unknown>): string | null {
  const rawReq = request.rawRequest;
  if (!rawReq) {
    return null;
  }

  const xff = rawReq.headers?.["x-forwarded-for"];
  const rawXff = Array.isArray(xff) ? xff.join(",") : typeof xff === "string" ? xff : "";
  if (rawXff.trim().length > 0) {
    const hops = rawXff
      .split(",")
      .map((part) => part.trim())
      .filter((part) => part.length > 0);
    if (hops.length > 0) {
      // Rightmost hop is appended by Google Front End / Cloud Run; leftmost is client-spoofable.
      const rightmostHop = hops[hops.length - 1];
      return normalizeAndValidateIp(rightmostHop);
    }
  }

  const reqIp = normalizeAndValidateIp(rawReq.ip);
  if (reqIp) {
    return reqIp;
  }

  const remoteAddress = normalizeAndValidateIp(rawReq.socket?.remoteAddress);
  if (remoteAddress) {
    return remoteAddress;
  }

  return null;
}

export interface SendEmergencyQuickResponseInput {
  caseId: string;
  messageType: EmergencyQuickResponseMessageType;
  presetKey: EmergencyQuickResponsePresetKey | null;
  body: string;
  clientRequestId: string;
}

/**
 * Validates a Parent Quick Response callable payload.
 * Never accepts sender identity, student UID, or event ID from the client.
 */
export function validateSendEmergencyQuickResponseInput(
  data: unknown
): SendEmergencyQuickResponseInput {
  const payload = asRecord(data);
  const allowedKeys = new Set([
    "caseId",
    "messageType",
    "presetKey",
    "body",
    "clientRequestId",
  ]);
  for (const key of Object.keys(payload)) {
    if (!allowedKeys.has(key)) {
      throw new HttpsError(
        "invalid-argument",
        `Unexpected field in quick response payload: ${key}.`
      );
    }
  }

  const caseId = validateCaseIdInput(payload);

  const rawClientRequestId = payload.clientRequestId;
  if (typeof rawClientRequestId !== "string") {
    throw new HttpsError(
      "invalid-argument",
      "A valid clientRequestId string is required."
    );
  }
  const clientRequestId = rawClientRequestId.trim();
  if (!CLIENT_REQUEST_ID_REGEX.test(clientRequestId)) {
    throw new HttpsError(
      "invalid-argument",
      `clientRequestId must be ${QUICK_RESPONSE_LIMITS.CLIENT_REQUEST_ID_MIN_LENGTH}-${QUICK_RESPONSE_LIMITS.CLIENT_REQUEST_ID_MAX_LENGTH} characters of [A-Za-z0-9_-].`
    );
  }

  const rawMessageType = payload.messageType;
  if (rawMessageType !== "preset" && rawMessageType !== "custom") {
    throw new HttpsError(
      "invalid-argument",
      "messageType must be 'preset' or 'custom'."
    );
  }

  if (rawMessageType === "preset") {
    const rawPresetKey = payload.presetKey;
    if (
      typeof rawPresetKey !== "string" ||
      !Object.prototype.hasOwnProperty.call(QUICK_RESPONSE_PRESETS, rawPresetKey)
    ) {
      throw new HttpsError(
        "invalid-argument",
        "presetKey must be an approved quick response preset."
      );
    }
    const presetKey = rawPresetKey as EmergencyQuickResponsePresetKey;
    const canonicalBody = QUICK_RESPONSE_PRESETS[presetKey];

    if (payload.body !== undefined && payload.body !== null) {
      if (typeof payload.body !== "string") {
        throw new HttpsError("invalid-argument", "body must be a string.");
      }
      if (CONTROL_CHAR_REGEX.test(payload.body)) {
        throw new HttpsError(
          "invalid-argument",
          "Message body must not contain control characters."
        );
      }
      if (payload.body.trim() !== canonicalBody) {
        throw new HttpsError(
          "invalid-argument",
          "Preset message body does not match the selected preset."
        );
      }
    }

    return {
      caseId,
      messageType: "preset",
      presetKey,
      body: canonicalBody,
      clientRequestId,
    };
  }

  // Custom message validation
  if (payload.presetKey !== undefined && payload.presetKey !== null) {
    throw new HttpsError(
      "invalid-argument",
      "Custom messages must not include a presetKey."
    );
  }

  const rawBody = payload.body;
  if (typeof rawBody !== "string") {
    throw new HttpsError("invalid-argument", "Custom message body is required.");
  }
  if (CONTROL_CHAR_REGEX.test(rawBody)) {
    throw new HttpsError(
      "invalid-argument",
      "Message body must not contain control characters."
    );
  }
  const body = rawBody.trim();
  if (body.length === 0) {
    throw new HttpsError(
      "invalid-argument",
      "Message body must not be empty."
    );
  }
  if (body.length > QUICK_RESPONSE_LIMITS.MAX_BODY_LENGTH) {
    throw new HttpsError(
      "invalid-argument",
      `Message body must be at most ${QUICK_RESPONSE_LIMITS.MAX_BODY_LENGTH} characters.`
    );
  }

  return {
    caseId,
    messageType: "custom",
    presetKey: null,
    body,
    clientRequestId,
  };
}

export interface RegisterFcmTokenInput {
  token: string;
  platform: FcmTokenPlatform;
  installationId: string;
  appRole: FcmTokenAppRole;
}

export function validateRegisterFcmTokenInput(
  data: unknown
): RegisterFcmTokenInput {
  const payload = asRecord(data);
  const allowedKeys = new Set(["token", "platform", "installationId", "appRole"]);
  for (const key of Object.keys(payload)) {
    if (!allowedKeys.has(key)) {
      throw new HttpsError(
        "invalid-argument",
        `Unexpected field in registerFcmToken payload: ${key}.`
      );
    }
  }

  const rawToken = payload.token;
  if (typeof rawToken !== "string") {
    throw new HttpsError("invalid-argument", "A valid FCM token string is required.");
  }
  const token = rawToken.trim();
  if (
    token.length < PUSH_DELIVERY_LIMITS.TOKEN_MIN_LENGTH ||
    token.length > PUSH_DELIVERY_LIMITS.TOKEN_MAX_LENGTH ||
    CONTROL_CHAR_REGEX.test(token) ||
    /\s/.test(token)
  ) {
    throw new HttpsError("invalid-argument", "Invalid FCM token format.");
  }

  const rawPlatform = payload.platform;
  if (rawPlatform !== "android" && rawPlatform !== "ios") {
    throw new HttpsError(
      "invalid-argument",
      "platform must be 'android' or 'ios'."
    );
  }

  const rawInstallId = payload.installationId;
  const installationId =
    typeof rawInstallId === "string" ? rawInstallId.trim() : "";
  if (
    installationId.length === 0 ||
    installationId.length > PUSH_DELIVERY_LIMITS.INSTALLATION_ID_MAX_LENGTH ||
    CONTROL_CHAR_REGEX.test(installationId)
  ) {
    throw new HttpsError("invalid-argument", "Invalid installationId.");
  }

  let appRole: FcmTokenAppRole = "student";
  if (payload.appRole !== undefined) {
    if (payload.appRole !== "student" && payload.appRole !== "parent") {
      throw new HttpsError(
        "invalid-argument",
        "appRole must be 'student' or 'parent'."
      );
    }
    appRole = payload.appRole;
  }

  return { token, platform: rawPlatform, installationId, appRole };
}

export function validateUnregisterFcmTokenInput(data: unknown): string {
  const payload = asRecord(data);
  const allowedKeys = new Set(["token"]);
  for (const key of Object.keys(payload)) {
    if (!allowedKeys.has(key)) {
      throw new HttpsError(
        "invalid-argument",
        `Unexpected field in unregisterFcmToken payload: ${key}.`
      );
    }
  }
  const rawToken = payload.token;
  if (typeof rawToken !== "string") {
    throw new HttpsError("invalid-argument", "A valid FCM token string is required.");
  }
  const token = rawToken.trim();
  if (
    token.length < PUSH_DELIVERY_LIMITS.TOKEN_MIN_LENGTH ||
    token.length > PUSH_DELIVERY_LIMITS.TOKEN_MAX_LENGTH ||
    CONTROL_CHAR_REGEX.test(token) ||
    /\s/.test(token)
  ) {
    throw new HttpsError("invalid-argument", "Invalid FCM token format.");
  }
  return token;
}

export function validateMarkTripArrivedInput(
  data: unknown
): MarkTripArrivedInput {
  const payload = asRecord(data);
  const allowedKeys = new Set(["tripId", "clientReportedArrivalAtMs"]);
  for (const key of Object.keys(payload)) {
    if (!allowedKeys.has(key)) {
      throw new HttpsError(
        "invalid-argument",
        `Unexpected field in markTripArrived payload: ${key}.`
      );
    }
  }

  const rawTripId = payload.tripId;
  if (
    typeof rawTripId !== "string" ||
    rawTripId.trim().length === 0 ||
    rawTripId.trim().length > 128
  ) {
    throw new HttpsError(
      "invalid-argument",
      "A valid non-empty tripId string is required."
    );
  }
  const tripId = rawTripId.trim();

  const rawReportedMs = payload.clientReportedArrivalAtMs;
  const earliestAcceptedTime = Date.UTC(2000, 0, 1);
  const latestAcceptedTime = Date.now() + 5 * 60 * 1000;
  if (
    typeof rawReportedMs !== "number" ||
    !Number.isSafeInteger(rawReportedMs) ||
    rawReportedMs < earliestAcceptedTime ||
    rawReportedMs > latestAcceptedTime
  ) {
    throw new HttpsError(
      "invalid-argument",
      "clientReportedArrivalAtMs is required and must be a valid timestamp."
    );
  }

  return { tripId, clientReportedArrivalAtMs: rawReportedMs };
}
