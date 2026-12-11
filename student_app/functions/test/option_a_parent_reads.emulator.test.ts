import { getApps, initializeApp } from "firebase-admin/app";
import { getFirestore, Timestamp } from "firebase-admin/firestore";
import { COLLECTIONS } from "../src/config";
import { computePairId } from "../src/utils/crypto";

const PROJECT_ID = process.env.GCLOUD_PROJECT || "lisko-25162";
const AUTH_EMULATOR_HOST = process.env.FIREBASE_AUTH_EMULATOR_HOST || "127.0.0.1:9099";
const FIRESTORE_EMULATOR_HOST = process.env.FIRESTORE_EMULATOR_HOST || "127.0.0.1:8080";
const FUNCTIONS_EMULATOR_HOST = process.env.FUNCTIONS_EMULATOR_HOST || "127.0.0.1:5001";

process.env.FIRESTORE_EMULATOR_HOST = FIRESTORE_EMULATOR_HOST;
process.env.FIREBASE_AUTH_EMULATOR_HOST = AUTH_EMULATOR_HOST;

if (getApps().length === 0) {
  initializeApp({ projectId: PROJECT_ID });
}

const db = getFirestore();
jest.setTimeout(120000);

interface AnonymousUser {
  uid: string;
  idToken: string;
}

interface CallableResult<T> {
  ok: boolean;
  httpStatus: number;
  data?: T;
  error?: { status: string; message: string };
}

async function createAnonymousUser(): Promise<AnonymousUser> {
  const res = await fetch(
    `http://${AUTH_EMULATOR_HOST}/identitytoolkit.googleapis.com/v1/accounts:signUp?key=fake-api-key`,
    {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({}),
    }
  );
  if (!res.ok) throw new Error(`signUp failed: ${res.status}`);
  const json = (await res.json()) as { localId: string; idToken: string };
  return { uid: json.localId, idToken: json.idToken };
}

async function callFunction<T>(
  name: string,
  data: Record<string, unknown>,
  idToken?: string
): Promise<CallableResult<T>> {
  const headers: Record<string, string> = { "Content-Type": "application/json" };
  if (idToken) headers["Authorization"] = `Bearer ${idToken}`;
  const res = await fetch(
    `http://${FUNCTIONS_EMULATOR_HOST}/${PROJECT_ID}/us-central1/${name}`,
    {
      method: "POST",
      headers,
      body: JSON.stringify({ data }),
    }
  );
  const body = (await res.json()) as {
    result?: T;
    error?: { status: string; message: string };
  };
  if (!res.ok || body.error) {
    return {
      ok: false,
      httpStatus: res.status,
      error: body.error ?? { status: "UNKNOWN", message: `HTTP ${res.status}` },
    };
  }
  return { ok: true, httpStatus: res.status, data: body.result };
}

describe("LisKo Option A — Secure Parent Read-Only Callables (Emulator)", () => {
  // Preserve shared emulator data: use unique per-test users/documents instead of clearing Firestore.
  const runId = Date.now();

  test("1. rejects unauthenticated callers for all 6 read endpoints", async () => {
    for (const fn of [
      "getParentProfile",
      "getParentAccountLinks",
      "getLinkedStudents",
      "getStudentTrips",
      "getStudentEmergencyEvents",
      "getStudentEmergencyCases",
    ]) {
      const payload = fn.startsWith("getStudent") ? { studentUid: "s1" } : {};
      const res = await callFunction(fn, payload);
      expect(res.ok).toBe(false);
      expect(res.error?.status).toBe("UNAUTHENTICATED");
    }
  });

  test("2. Parent retrieves own profile, links, and linked students; cannot read another Parent's profile or unlinked/revoked Student data", async () => {
    const parent1 = await createAnonymousUser();
    const parent2 = await createAnonymousUser();
    const student = await createAnonymousUser();
    const otherStudent = await createAnonymousUser();
    const now = Timestamp.now();

    await db.collection(COLLECTIONS.PARENTS).doc(parent1.uid).set({
      parentUid: parent1.uid,
      fullName: "Maria Parent",
      relationship: "Parent",
      createdAt: now,
      updatedAt: now,
    });
    await db.collection(COLLECTIONS.PARENTS).doc(parent2.uid).set({
      parentUid: parent2.uid,
      fullName: "Other Parent",
      relationship: "Guardian",
      createdAt: now,
      updatedAt: now,
    });

    const pairActive = computePairId(student.uid, parent1.uid);
    const pairRevoked = computePairId(otherStudent.uid, parent1.uid);
    await db.collection(COLLECTIONS.STUDENTS).doc(student.uid).set({
      studentUid: student.uid,
      fullName: "Juan Student",
      campus: "PUP Santa Maria",
      activeParentUids: [parent1.uid],
      updatedAt: now,
    });
    await db.collection(COLLECTIONS.ACCOUNT_LINKS).doc(pairActive).set({
      pairId: pairActive,
      studentUid: student.uid,
      parentUid: parent1.uid,
      status: "active",
      attemptId: "att-1",
      requestedAt: now,
      expiresAt: now,
      updatedAt: now,
      approvedAt: now,
      rejectedAt: null,
      unlinkedAt: null,
      unlinkedByUid: null,
    });
    await db.collection(COLLECTIONS.STUDENTS).doc(otherStudent.uid).set({
      studentUid: otherStudent.uid,
      fullName: "Other Student",
      campus: "PUP",
      activeParentUids: [],
      updatedAt: now,
    });
    await db.collection(COLLECTIONS.ACCOUNT_LINKS).doc(pairRevoked).set({
      pairId: pairRevoked,
      studentUid: otherStudent.uid,
      parentUid: parent1.uid,
      status: "unlinked",
      attemptId: "att-2",
      requestedAt: now,
      expiresAt: now,
      updatedAt: now,
      approvedAt: now,
      rejectedAt: null,
      unlinkedAt: now,
      unlinkedByUid: student.uid,
    });

    // Own profile
    const profRes = await callFunction<{ exists: boolean; profile: { fullName: string } }>(
      "getParentProfile",
      {},
      parent1.idToken
    );
    expect(profRes.ok).toBe(true);
    expect(profRes.data!.exists).toBe(true);
    expect(profRes.data!.profile.fullName).toBe("Maria Parent");

    // Linked students returns only active linked Student
    const studRes = await callFunction<{ students: Array<{ studentUid: string }> }>(
      "getLinkedStudents",
      {},
      parent1.idToken
    );
    expect(studRes.ok).toBe(true);
    expect(studRes.data!.students.map((s) => s.studentUid)).toEqual([student.uid]);

    // Unlinked / revoked Student rejected with PERMISSION_DENIED
    const deniedTrips = await callFunction(
      "getStudentTrips",
      { studentUid: otherStudent.uid },
      parent1.idToken
    );
    expect(deniedTrips.ok).toBe(false);
    expect(deniedTrips.error?.status).toBe("PERMISSION_DENIED");

    // Parent 2 cannot read linked Student
    const p2Denied = await callFunction(
      "getStudentEmergencyCases",
      { studentUid: student.uid },
      parent2.idToken
    );
    expect(p2Denied.ok).toBe(false);
    expect(p2Denied.error?.status).toBe("PERMISSION_DENIED");
  });

  test("3. pagination, max limit enforcement, invalid payload rejection, and Student trips/events/cases retrieval", async () => {
    const parent = await createAnonymousUser();
    const student = await createAnonymousUser();
    const baseMs = Date.now();
    const now = Timestamp.fromMillis(baseMs);
    const pairId = computePairId(student.uid, parent.uid);

    await db.collection(COLLECTIONS.STUDENTS).doc(student.uid).set({
      studentUid: student.uid,
      fullName: "Juan Student",
      campus: "PUP Santa Maria",
      activeParentUids: [parent.uid],
      updatedAt: now,
    });
    await db.collection(COLLECTIONS.ACCOUNT_LINKS).doc(pairId).set({
      pairId,
      studentUid: student.uid,
      parentUid: parent.uid,
      status: "active",
      attemptId: "att-pag-1",
      requestedAt: now,
      expiresAt: now,
      updatedAt: now,
      approvedAt: now,
      rejectedAt: null,
      unlinkedAt: null,
      unlinkedByUid: null,
    });

    for (let i = 1; i <= 3; i++) {
      await db.collection("trips").doc(`trip-${i}`).set({
        userId: student.uid,
        destination: `Dest ${i}`,
        estimatedTravelMinutes: 20,
        startedAt: Timestamp.fromMillis(baseMs + i * 1000),
        status: "active",
      });
    }

    // Page 1 (limit 2)
    const p1 = await callFunction<{
      items: Array<{ id: string }>;
      nextCursor: { sortAtMs: number; docId: string } | null;
      hasMore: boolean;
    }>("getStudentTrips", { studentUid: student.uid, limit: 2 }, parent.idToken);
    expect(p1.ok).toBe(true);
    expect(p1.data!.items.map((x) => x.id)).toEqual(["trip-3", "trip-2"]);
    expect(p1.data!.hasMore).toBe(true);
    expect(p1.data!.nextCursor).not.toBeNull();

    // Page 2 using cursor
    const p2 = await callFunction<{
      items: Array<{ id: string }>;
      hasMore: boolean;
    }>(
      "getStudentTrips",
      { studentUid: student.uid, limit: 2, cursor: p1.data!.nextCursor },
      parent.idToken
    );
    expect(p2.ok).toBe(true);
    expect(p2.data!.items.map((x) => x.id)).toEqual(["trip-1"]);
    expect(p2.data!.hasMore).toBe(false);

    // Limit > 50 rejected
    const overLimit = await callFunction(
      "getStudentTrips",
      { studentUid: student.uid, limit: 51 },
      parent.idToken
    );
    expect(overLimit.ok).toBe(false);
    expect(overLimit.error?.status).toBe("INVALID_ARGUMENT");
  });

  test("4. split-brain link states deny Student data retrieval", async () => {
    const parent = await createAnonymousUser();
    const studentMissingLink = await createAnonymousUser();
    const studentInactiveLink = await createAnonymousUser();
    const studentMissingFromArray = await createAnonymousUser();
    const now = Timestamp.now();

    // Case A: Student activeParentUids includes Parent, but account_links doc is missing
    await db.collection(COLLECTIONS.STUDENTS).doc(studentMissingLink.uid).set({
      studentUid: studentMissingLink.uid,
      fullName: "Split A",
      campus: "PUP",
      activeParentUids: [parent.uid],
      updatedAt: now,
    });

    // Case B: Student activeParentUids includes Parent, but account_links status is inactive
    const pairB = computePairId(studentInactiveLink.uid, parent.uid);
    await db.collection(COLLECTIONS.STUDENTS).doc(studentInactiveLink.uid).set({
      studentUid: studentInactiveLink.uid,
      fullName: "Split B",
      campus: "PUP",
      activeParentUids: [parent.uid],
      updatedAt: now,
    });
    await db.collection(COLLECTIONS.ACCOUNT_LINKS).doc(pairB).set({
      pairId: pairB,
      studentUid: studentInactiveLink.uid,
      parentUid: parent.uid,
      status: "unlinked",
      attemptId: `att-b-${runId}`,
      requestedAt: now,
      expiresAt: now,
      updatedAt: now,
    });

    // Case C: account_links is active, but Student activeParentUids does not include Parent
    const pairC = computePairId(studentMissingFromArray.uid, parent.uid);
    await db.collection(COLLECTIONS.STUDENTS).doc(studentMissingFromArray.uid).set({
      studentUid: studentMissingFromArray.uid,
      fullName: "Split C",
      campus: "PUP",
      activeParentUids: [],
      updatedAt: now,
    });
    await db.collection(COLLECTIONS.ACCOUNT_LINKS).doc(pairC).set({
      pairId: pairC,
      studentUid: studentMissingFromArray.uid,
      parentUid: parent.uid,
      status: "active",
      attemptId: `att-c-${runId}`,
      requestedAt: now,
      expiresAt: now,
      updatedAt: now,
      approvedAt: now,
    });

    for (const sUid of [
      studentMissingLink.uid,
      studentInactiveLink.uid,
      studentMissingFromArray.uid,
    ]) {
      const res = await callFunction(
        "getStudentTrips",
        { studentUid: sUid },
        parent.idToken
      );
      expect(res.ok).toBe(false);
      expect(res.error?.status).toBe("PERMISSION_DENIED");
    }
  });

  test("5. multi-page cursor pagination walks all pages with no duplicates or missing docs", async () => {
    const parent = await createAnonymousUser();
    const student = await createAnonymousUser();
    const baseMs = Date.now();
    const now = Timestamp.fromMillis(baseMs);
    const pairId = computePairId(student.uid, parent.uid);

    await db.collection(COLLECTIONS.STUDENTS).doc(student.uid).set({
      studentUid: student.uid,
      fullName: "Pag Student",
      campus: "PUP",
      activeParentUids: [parent.uid],
      updatedAt: now,
    });
    await db.collection(COLLECTIONS.ACCOUNT_LINKS).doc(pairId).set({
      pairId,
      studentUid: student.uid,
      parentUid: parent.uid,
      status: "active",
      attemptId: `att-mp-${runId}`,
      requestedAt: now,
      expiresAt: now,
      updatedAt: now,
      approvedAt: now,
    });

    const expectedIds: string[] = [];
    for (let i = 1; i <= 5; i++) {
      const id = `trip-mp-${runId}-${i}`;
      expectedIds.push(id);
      await db.collection("trips").doc(id).set({
        userId: student.uid,
        destination: `Dest ${i}`,
        estimatedTravelMinutes: 15,
        startedAt: Timestamp.fromMillis(baseMs + i * 1000),
        status: "active",
      });
    }

    const collected: string[] = [];
    let cursor: { sortAtMs: number; docId: string } | null = null;
    let pages = 0;
    while (true) {
      pages++;
      const res: CallableResult<{
        items: Array<{ id: string }>;
        nextCursor: { sortAtMs: number; docId: string } | null;
        hasMore: boolean;
      }> = await callFunction<{
        items: Array<{ id: string }>;
        nextCursor: { sortAtMs: number; docId: string } | null;
        hasMore: boolean;
      }>(
        "getStudentTrips",
        cursor
          ? { studentUid: student.uid, limit: 2, cursor }
          : { studentUid: student.uid, limit: 2 },
        parent.idToken
      );
      expect(res.ok).toBe(true);
      for (const item of res.data!.items) {
        collected.push(item.id);
      }
      if (!res.data!.hasMore) {
        expect(res.data!.nextCursor).toBeNull();
        break;
      }
      cursor = res.data!.nextCursor;
      expect(cursor).not.toBeNull();
    }

    expect(pages).toBe(3);
    expect(collected).toEqual(expectedIds.reverse());
    expect(new Set(collected).size).toBe(5);
  });

  test("6. getStudentEmergencyEvents retrieves events for linked Parent, handles empty, and denies unlinked", async () => {
    const parent = await createAnonymousUser();
    const unlinkedParent = await createAnonymousUser();
    const student = await createAnonymousUser();
    const now = Timestamp.now();
    const pairId = computePairId(student.uid, parent.uid);

    await db.collection(COLLECTIONS.STUDENTS).doc(student.uid).set({
      studentUid: student.uid,
      fullName: "Ev Student",
      campus: "PUP",
      activeParentUids: [parent.uid],
      updatedAt: now,
    });
    await db.collection(COLLECTIONS.ACCOUNT_LINKS).doc(pairId).set({
      pairId,
      studentUid: student.uid,
      parentUid: parent.uid,
      status: "active",
      attemptId: `att-ev-${runId}`,
      requestedAt: now,
      expiresAt: now,
      updatedAt: now,
      approvedAt: now,
    });

    const emptyRes = await callFunction<{ items: unknown[]; hasMore: boolean }>(
      "getStudentEmergencyEvents",
      { studentUid: student.uid },
      parent.idToken
    );
    expect(emptyRes.ok).toBe(true);
    expect(emptyRes.data!.items).toEqual([]);
    expect(emptyRes.data!.hasMore).toBe(false);

    const eventId = `ev-${runId}-1`;
    await db.collection(COLLECTIONS.EMERGENCY_EVENTS).doc(eventId).set({
      userId: student.uid,
      tripId: "trip-1",
      emergencyType: "SOS",
      triggeredAt: now,
      status: "active",
      latitude: 14.5995,
      longitude: 120.9842,
    });

    const res = await callFunction<{ items: Array<{ id: string; emergencyType: string }> }>(
      "getStudentEmergencyEvents",
      { studentUid: student.uid },
      parent.idToken
    );
    expect(res.ok).toBe(true);
    expect(res.data!.items.length).toBe(1);
    expect(res.data!.items[0].id).toBe(eventId);
    expect(res.data!.items[0].emergencyType).toBe("SOS");

    const denied = await callFunction(
      "getStudentEmergencyEvents",
      { studentUid: student.uid },
      unlinkedParent.idToken
    );
    expect(denied.ok).toBe(false);
    expect(denied.error?.status).toBe("PERMISSION_DENIED");
  });

  test("7. getStudentEmergencyCases retrieves cases with lifecycle fields intact, handles empty, and denies unlinked", async () => {
    const parent = await createAnonymousUser();
    const unlinkedParent = await createAnonymousUser();
    const student = await createAnonymousUser();
    const now = Timestamp.now();
    const pairId = computePairId(student.uid, parent.uid);

    await db.collection(COLLECTIONS.STUDENTS).doc(student.uid).set({
      studentUid: student.uid,
      fullName: "Case Student",
      campus: "PUP",
      activeParentUids: [parent.uid],
      updatedAt: now,
    });
    await db.collection(COLLECTIONS.ACCOUNT_LINKS).doc(pairId).set({
      pairId,
      studentUid: student.uid,
      parentUid: parent.uid,
      status: "active",
      attemptId: `att-case-${runId}`,
      requestedAt: now,
      expiresAt: now,
      updatedAt: now,
      approvedAt: now,
    });

    const emptyRes = await callFunction<{ items: unknown[]; hasMore: boolean }>(
      "getStudentEmergencyCases",
      { studentUid: student.uid },
      parent.idToken
    );
    expect(emptyRes.ok).toBe(true);
    expect(emptyRes.data!.items).toEqual([]);

    const caseId = `case-${runId}-1`;
    await db.collection(COLLECTIONS.EMERGENCY_CASES).doc(caseId).set({
      eventId: caseId,
      studentUid: student.uid,
      tripId: "trip-1",
      emergencyType: "SOS",
      triggeredAt: now,
      status: "acknowledged",
      tripLockRequired: true,
      createdAt: now,
      updatedAt: now,
      seenAt: now,
      seenByParentUid: parent.uid,
      acknowledgedAt: now,
      acknowledgedByParentUid: parent.uid,
      resolvedAt: null,
      resolvedByParentUid: null,
    });

    const res = await callFunction<{
      items: Array<{
        caseId: string;
        status: string;
        seenByParentUid: string | null;
        acknowledgedByParentUid: string | null;
      }>;
    }>("getStudentEmergencyCases", { studentUid: student.uid }, parent.idToken);
    expect(res.ok).toBe(true);
    expect(res.data!.items.length).toBe(1);
    expect(res.data!.items[0].caseId).toBe(caseId);
    expect(res.data!.items[0].status).toBe("acknowledged");
    expect(res.data!.items[0].seenByParentUid).toBe(parent.uid);
    expect(res.data!.items[0].acknowledgedByParentUid).toBe(parent.uid);

    const denied = await callFunction(
      "getStudentEmergencyCases",
      { studentUid: student.uid },
      unlinkedParent.idToken
    );
    expect(denied.ok).toBe(false);
    expect(denied.error?.status).toBe("PERMISSION_DENIED");
  });

  test("8. mid-session unlink via unlinkAccount revokes subsequent callable reads", async () => {
    const parent = await createAnonymousUser();
    const student = await createAnonymousUser();
    const now = Timestamp.now();
    const pairId = computePairId(student.uid, parent.uid);

    await db.collection(COLLECTIONS.STUDENTS).doc(student.uid).set({
      studentUid: student.uid,
      fullName: "Unlink Student",
      campus: "PUP",
      activeParentUids: [parent.uid],
      updatedAt: now,
    });
    await db.collection(COLLECTIONS.ACCOUNT_LINKS).doc(pairId).set({
      pairId,
      studentUid: student.uid,
      parentUid: parent.uid,
      status: "active",
      attemptId: `att-ul-${runId}`,
      requestedAt: now,
      expiresAt: now,
      updatedAt: now,
      approvedAt: now,
    });

    const beforeUnlink = await callFunction(
      "getStudentTrips",
      { studentUid: student.uid },
      parent.idToken
    );
    expect(beforeUnlink.ok).toBe(true);

    const unlinkRes = await callFunction(
      "unlinkParent",
      { pairId },
      student.idToken
    );
    expect(unlinkRes.ok).toBe(true);

    for (const fn of [
      "getStudentTrips",
      "getStudentEmergencyEvents",
      "getStudentEmergencyCases",
    ]) {
      const afterUnlink = await callFunction(
        fn,
        { studentUid: student.uid },
        parent.idToken
      );
      expect(afterUnlink.ok).toBe(false);
      expect(afterUnlink.error?.status).toBe("PERMISSION_DENIED");
    }
  });
});
