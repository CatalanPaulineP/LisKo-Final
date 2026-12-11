import {
  DocumentReference,
  FieldPath,
  Firestore,
  getFirestore,
  Timestamp,
} from "firebase-admin/firestore";
import { HttpsError, onCall } from "firebase-functions/v2/https";
import { COLLECTIONS, getCallableOptions } from "../config";
import { AccountLinkDocument, ParentProfileDocument, StudentLinkStateDocument } from "../types";
import { computePairId } from "../utils/crypto";
import { requireAuthenticatedUid } from "../utils/validation";

const DEFAULT_PAGE_LIMIT = 20;
const MAX_PAGE_LIMIT = 50;

interface PageCursor {
  sortAtMs: number;
  docId: string;
}

function asOptionalRecord(data: unknown): Record<string, unknown> {
  if (data === undefined || data === null) return {};
  if (typeof data !== "object" || Array.isArray(data)) {
    throw new HttpsError("invalid-argument", "Request payload must be an object.");
  }
  return data as Record<string, unknown>;
}

function validateAllowedKeys(
  payload: Record<string, unknown>,
  allowed: Set<string>,
  fnName: string
): void {
  for (const key of Object.keys(payload)) {
    if (!allowed.has(key)) {
      throw new HttpsError(
        "invalid-argument",
        `Unexpected field in ${fnName} payload: ${key}.`
      );
    }
  }
}

function parseLimit(raw: unknown): number {
  if (raw === undefined || raw === null) return DEFAULT_PAGE_LIMIT;
  if (typeof raw !== "number" || !Number.isInteger(raw) || raw < 1 || raw > MAX_PAGE_LIMIT) {
    throw new HttpsError(
      "invalid-argument",
      `limit must be an integer between 1 and ${MAX_PAGE_LIMIT}.`
    );
  }
  return raw;
}

function parseStudentUid(raw: unknown): string {
  if (typeof raw !== "string" || raw.trim().length === 0 || raw.trim().length > 128) {
    throw new HttpsError("invalid-argument", "A valid studentUid is required.");
  }
  return raw.trim();
}

function parseCursor(raw: unknown): PageCursor | null {
  if (raw === undefined || raw === null) return null;
  if (typeof raw !== "object" || Array.isArray(raw)) {
    throw new HttpsError("invalid-argument", "Invalid pagination cursor.");
  }
  const rec = raw as Record<string, unknown>;
  const sortAtMs = rec.sortAtMs;
  const docId = rec.docId;
  if (
    typeof sortAtMs !== "number" ||
    !Number.isFinite(sortAtMs) ||
    typeof docId !== "string" ||
    docId.trim().length === 0
  ) {
    throw new HttpsError("invalid-argument", "Invalid pagination cursor.");
  }
  return { sortAtMs, docId: docId.trim() };
}

function toMillis(raw: unknown): number | null {
  if (raw instanceof Timestamp) return raw.toMillis();
  if (typeof raw === "number" && Number.isFinite(raw)) return raw;
  return null;
}

/**
 * Authoritative active-link check matching existing Parent-facing callables:
 * requires both `students/{studentUid}.activeParentUids` membership AND an
 * active `account_links/{pairId}` record.
 */
async function requireActiveParentLink(
  db: Firestore,
  parentUid: string,
  studentUid: string
): Promise<void> {
  if (parentUid === studentUid) {
    throw new HttpsError("permission-denied", "Not authorized for this student.");
  }
  const pairId = computePairId(studentUid, parentUid);
  const studentRef = db
    .collection(COLLECTIONS.STUDENTS)
    .doc(studentUid) as DocumentReference<StudentLinkStateDocument>;
  const linkRef = db
    .collection(COLLECTIONS.ACCOUNT_LINKS)
    .doc(pairId) as DocumentReference<AccountLinkDocument>;

  const [studentSnap, linkSnap] = await Promise.all([
    studentRef.get(),
    linkRef.get(),
  ]);

  if (!studentSnap.exists || !linkSnap.exists) {
    throw new HttpsError(
      "permission-denied",
      "Active parent-student link is required."
    );
  }

  const studentData = studentSnap.data()!;
  const activeParents = Array.isArray(studentData.activeParentUids)
    ? studentData.activeParentUids
    : [];
  const linkData = linkSnap.data()!;

  if (
    !activeParents.includes(parentUid) ||
    linkData.status !== "active" ||
    linkData.studentUid !== studentUid ||
    linkData.parentUid !== parentUid
  ) {
    throw new HttpsError(
      "permission-denied",
      "Active parent-student link is required."
    );
  }
}

export const getParentProfile = onCall(
  { ...getCallableOptions(), region: "us-central1" },
  async (request) => {
    const parentUid = requireAuthenticatedUid(request);
    const payload = asOptionalRecord(request.data);
    validateAllowedKeys(payload, new Set(), "getParentProfile");

    const db = getFirestore();
    const snap = await db
      .collection(COLLECTIONS.PARENTS)
      .doc(parentUid)
      .get();

    if (!snap.exists) {
      return { exists: false, profile: null };
    }
    const data = snap.data() as ParentProfileDocument;
    return {
      exists: true,
      profile: {
        parentUid: data.parentUid ?? parentUid,
        fullName: typeof data.fullName === "string" ? data.fullName : "",
        relationship: data.relationship ?? null,
        createdAt: toMillis(data.createdAt),
        updatedAt: toMillis(data.updatedAt),
      },
    };
  }
);

export const getParentAccountLinks = onCall(
  { ...getCallableOptions(), region: "us-central1" },
  async (request) => {
    const parentUid = requireAuthenticatedUid(request);
    const payload = asOptionalRecord(request.data);
    validateAllowedKeys(payload, new Set(["limit"]), "getParentAccountLinks");
    const limit = parseLimit(payload.limit);

    const db = getFirestore();
    const snap = await db
      .collection(COLLECTIONS.ACCOUNT_LINKS)
      .where("parentUid", "==", parentUid)
      .limit(limit)
      .get();

    const links = snap.docs.map((doc) => {
      const d = doc.data();
      return {
        pairId: typeof d.pairId === "string" ? d.pairId : doc.id,
        studentUid: typeof d.studentUid === "string" ? d.studentUid : "",
        parentUid: typeof d.parentUid === "string" ? d.parentUid : parentUid,
        status: typeof d.status === "string" ? d.status : "unknown",
        attemptId: typeof d.attemptId === "string" ? d.attemptId : null,
        requestedAt: toMillis(d.requestedAt),
        expiresAt: toMillis(d.expiresAt),
        updatedAt: toMillis(d.updatedAt),
        approvedAt: toMillis(d.approvedAt),
        rejectedAt: toMillis(d.rejectedAt),
        unlinkedAt: toMillis(d.unlinkedAt),
        unlinkedByUid: typeof d.unlinkedByUid === "string" ? d.unlinkedByUid : null,
        parentFullName: typeof d.parentFullName === "string" ? d.parentFullName : null,
        parentRelationship:
          typeof d.parentRelationship === "string" ? d.parentRelationship : null,
      };
    });

    return { links };
  }
);

export const getLinkedStudents = onCall(
  { ...getCallableOptions(), region: "us-central1" },
  async (request) => {
    const parentUid = requireAuthenticatedUid(request);
    const payload = asOptionalRecord(request.data);
    validateAllowedKeys(payload, new Set(["limit"]), "getLinkedStudents");
    const limit = parseLimit(payload.limit);

    const db = getFirestore();
    const snap = await db
      .collection(COLLECTIONS.STUDENTS)
      .where("activeParentUids", "array-contains", parentUid)
      .limit(limit)
      .get();

    const students = snap.docs.map((doc) => {
      const d = doc.data();
      return {
        studentUid: typeof d.studentUid === "string" ? d.studentUid : doc.id,
        fullName: typeof d.fullName === "string" ? d.fullName : "",
        campus: typeof d.campus === "string" ? d.campus : "",
        activeParentUids: Array.isArray(d.activeParentUids)
          ? d.activeParentUids.filter((u): u is string => typeof u === "string")
          : [],
        updatedAt: toMillis(d.updatedAt),
      };
    });

    return { students };
  }
);

export const getStudentTrips = onCall(
  { ...getCallableOptions(), region: "us-central1" },
  async (request) => {
    const parentUid = requireAuthenticatedUid(request);
    const payload = asOptionalRecord(request.data);
    validateAllowedKeys(
      payload,
      new Set(["studentUid", "limit", "cursor"]),
      "getStudentTrips"
    );
    const studentUid = parseStudentUid(payload.studentUid);
    const limit = parseLimit(payload.limit);
    const cursor = parseCursor(payload.cursor);

    const db = getFirestore();
    await requireActiveParentLink(db, parentUid, studentUid);

    let query = db
      .collection("trips")
      .where("userId", "==", studentUid)
      .orderBy("startedAt", "desc")
      .orderBy(FieldPath.documentId(), "desc")
      .limit(limit + 1);

    if (cursor) {
      query = query.startAfter(Timestamp.fromMillis(cursor.sortAtMs), cursor.docId);
    }

    const snap = await query.get();
    const hasMore = snap.docs.length > limit;
    const pageDocs = hasMore ? snap.docs.slice(0, limit) : snap.docs;

    const items = pageDocs.map((doc) => {
      const d = doc.data();
      return {
        id: doc.id,
        userId: typeof d.userId === "string" ? d.userId : studentUid,
        destination: typeof d.destination === "string" ? d.destination : "",
        estimatedTravelMinutes:
          typeof d.estimatedTravelMinutes === "number" ? d.estimatedTravelMinutes : 0,
        startedAt: toMillis(d.startedAt),
        expectedArrivalAt: toMillis(d.expectedArrivalAt),
        completedAt: toMillis(d.completedAt),
        arrivedAt: toMillis(d.arrivedAt),
        status: typeof d.status === "string" ? d.status : "unknown",
        wasExtended: d.wasExtended === true,
      };
    });

    const lastDoc = pageDocs.length > 0 ? pageDocs[pageDocs.length - 1] : null;
    const lastSortMs = lastDoc ? toMillis(lastDoc.data().startedAt) : null;
    const nextCursor =
      hasMore && lastDoc && lastSortMs != null
        ? { sortAtMs: lastSortMs, docId: lastDoc.id }
        : null;

    return { items, nextCursor, hasMore };
  }
);

export const getStudentEmergencyEvents = onCall(
  { ...getCallableOptions(), region: "us-central1" },
  async (request) => {
    const parentUid = requireAuthenticatedUid(request);
    const payload = asOptionalRecord(request.data);
    validateAllowedKeys(
      payload,
      new Set(["studentUid", "limit", "cursor"]),
      "getStudentEmergencyEvents"
    );
    const studentUid = parseStudentUid(payload.studentUid);
    const limit = parseLimit(payload.limit);
    const cursor = parseCursor(payload.cursor);

    const db = getFirestore();
    await requireActiveParentLink(db, parentUid, studentUid);

    let query = db
      .collection(COLLECTIONS.EMERGENCY_EVENTS)
      .where("userId", "==", studentUid)
      .orderBy("triggeredAt", "desc")
      .orderBy(FieldPath.documentId(), "desc")
      .limit(limit + 1);

    if (cursor) {
      query = query.startAfter(Timestamp.fromMillis(cursor.sortAtMs), cursor.docId);
    }

    const snap = await query.get();
    const hasMore = snap.docs.length > limit;
    const pageDocs = hasMore ? snap.docs.slice(0, limit) : snap.docs;

    const items = pageDocs.map((doc) => {
      const d = doc.data();
      return {
        id: doc.id,
        userId: typeof d.userId === "string" ? d.userId : studentUid,
        tripId: typeof d.tripId === "string" ? d.tripId : "",
        emergencyType: typeof d.emergencyType === "string" ? d.emergencyType : "SOS",
        triggeredAt: toMillis(d.triggeredAt),
        status: typeof d.status === "string" ? d.status : "active",
        latitude: typeof d.latitude === "number" ? d.latitude : null,
        longitude: typeof d.longitude === "number" ? d.longitude : null,
      };
    });

    const lastDoc = pageDocs.length > 0 ? pageDocs[pageDocs.length - 1] : null;
    const lastSortMs = lastDoc ? toMillis(lastDoc.data().triggeredAt) : null;
    const nextCursor =
      hasMore && lastDoc && lastSortMs != null
        ? { sortAtMs: lastSortMs, docId: lastDoc.id }
        : null;

    return { items, nextCursor, hasMore };
  }
);

export const getStudentEmergencyCases = onCall(
  { ...getCallableOptions(), region: "us-central1" },
  async (request) => {
    const parentUid = requireAuthenticatedUid(request);
    const payload = asOptionalRecord(request.data);
    validateAllowedKeys(
      payload,
      new Set(["studentUid", "limit", "cursor"]),
      "getStudentEmergencyCases"
    );
    const studentUid = parseStudentUid(payload.studentUid);
    const limit = parseLimit(payload.limit);
    const cursor = parseCursor(payload.cursor);

    const db = getFirestore();
    await requireActiveParentLink(db, parentUid, studentUid);

    let query = db
      .collection(COLLECTIONS.EMERGENCY_CASES)
      .where("studentUid", "==", studentUid)
      .orderBy("createdAt", "desc")
      .orderBy(FieldPath.documentId(), "desc")
      .limit(limit + 1);

    if (cursor) {
      query = query.startAfter(Timestamp.fromMillis(cursor.sortAtMs), cursor.docId);
    }

    const snap = await query.get();
    const hasMore = snap.docs.length > limit;
    const pageDocs = hasMore ? snap.docs.slice(0, limit) : snap.docs;

    const items = pageDocs.map((doc) => {
      const d = doc.data();
      return {
        caseId: doc.id,
        eventId: typeof d.eventId === "string" ? d.eventId : doc.id,
        studentUid: typeof d.studentUid === "string" ? d.studentUid : studentUid,
        tripId: typeof d.tripId === "string" ? d.tripId : "",
        emergencyType: typeof d.emergencyType === "string" ? d.emergencyType : "SOS",
        triggeredAt: toMillis(d.triggeredAt),
        status: typeof d.status === "string" ? d.status : "unknown",
        tripLockRequired: d.tripLockRequired === true,
        latitude: typeof d.latitude === "number" ? d.latitude : null,
        longitude: typeof d.longitude === "number" ? d.longitude : null,
        createdAt: toMillis(d.createdAt),
        updatedAt: toMillis(d.updatedAt),
        seenAt: toMillis(d.seenAt),
        seenByParentUid:
          typeof d.seenByParentUid === "string" ? d.seenByParentUid : null,
        acknowledgedAt: toMillis(d.acknowledgedAt),
        acknowledgedByParentUid:
          typeof d.acknowledgedByParentUid === "string"
            ? d.acknowledgedByParentUid
            : null,
        resolvedAt: toMillis(d.resolvedAt),
        resolvedByParentUid:
          typeof d.resolvedByParentUid === "string" ? d.resolvedByParentUid : null,
        parentSnapshotAt: toMillis(d.parentSnapshotAt),
        snapshotPolicyVersion:
          typeof d.snapshotPolicyVersion === "number"
            ? d.snapshotPolicyVersion
            : null,
      };
    });

    const lastDoc = pageDocs.length > 0 ? pageDocs[pageDocs.length - 1] : null;
    const lastSortMs = lastDoc ? toMillis(lastDoc.data().createdAt) : null;
    const nextCursor =
      hasMore && lastDoc && lastSortMs != null
        ? { sortAtMs: lastSortMs, docId: lastDoc.id }
        : null;

    return { items, nextCursor, hasMore };
  }
);
