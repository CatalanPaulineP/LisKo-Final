import { getApps, initializeApp } from "firebase-admin/app";
import { getFirestore, Timestamp } from "firebase-admin/firestore";

const PROJECT_ID = process.env.GCLOUD_PROJECT || "demo-lisko-rules-test";
const AUTH_EMULATOR_HOST = process.env.FIREBASE_AUTH_EMULATOR_HOST || "127.0.0.1:9199";
const FIRESTORE_EMULATOR_HOST = process.env.FIRESTORE_EMULATOR_HOST || "127.0.0.1:8180";

process.env.FIRESTORE_EMULATOR_HOST = FIRESTORE_EMULATOR_HOST;
process.env.FIREBASE_AUTH_EMULATOR_HOST = AUTH_EMULATOR_HOST;

if (getApps().length === 0) {
  initializeApp({ projectId: PROJECT_ID });
}

const adminDb = getFirestore();
jest.setTimeout(60000);

interface UserCred {
  uid: string;
  idToken: string;
}

async function createAnonUser(): Promise<UserCred> {
  const res = await fetch(
    `http://${AUTH_EMULATOR_HOST}/identitytoolkit.googleapis.com/v1/accounts:signUp?key=fake-api-key`,
    { method: "POST", headers: { "Content-Type": "application/json" }, body: "{}" }
  );
  if (!res.ok) throw new Error(`signUp failed: ${res.status}`);
  const j = (await res.json()) as { localId: string; idToken: string };
  return { uid: j.localId, idToken: j.idToken };
}

const BASE_DOC_URL = `http://${FIRESTORE_EMULATOR_HOST}/v1/projects/${PROJECT_ID}/databases/(default)/documents`;

async function fsGet(path: string, idToken: string): Promise<Response> {
  return fetch(`${BASE_DOC_URL}/${path}`, {
    headers: { Authorization: `Bearer ${idToken}` },
  });
}

async function fsPatch(
  path: string,
  fields: Record<string, unknown>,
  idToken: string,
  updateMask?: string[]
): Promise<Response> {
  const qs = updateMask && updateMask.length > 0
    ? "?" + updateMask.map((m) => `updateMask.fieldPaths=${encodeURIComponent(m)}`).join("&")
    : "";
  return fetch(`${BASE_DOC_URL}/${path}${qs}`, {
    method: "PATCH",
    headers: { "Content-Type": "application/json", Authorization: `Bearer ${idToken}` },
    body: JSON.stringify({ fields }),
  });
}

async function fsCommit(writes: unknown[], idToken: string): Promise<Response> {
  return fetch(`${BASE_DOC_URL}:commit`, {
    method: "POST",
    headers: { "Content-Type": "application/json", Authorization: `Bearer ${idToken}` },
    body: JSON.stringify({ writes }),
  });
}

function str(v: string) {
  return { stringValue: v };
}
function ts(iso: string) {
  return { timestampValue: iso };
}
function arr(values: unknown[]) {
  return { arrayValue: { values } };
}
function docName(path: string) {
  return `projects/${PROJECT_ID}/databases/(default)/documents/${path}`;
}

describe("LisKo Spark Firestore Rules (Emulator)", () => {
  const runId = Date.now();
  let student: UserCred;
  let linkedParent: UserCred;
  let unlinkedParent: UserCred;
  let unlinkedStudent: UserCred;
  const nowIso = new Date().toISOString();
  const futureIso = new Date(Date.now() + 3600 * 1000).toISOString();
  const tooFarFutureIso = new Date(Date.now() + 15 * 60 * 1000).toISOString();
  const qrExpiryIso = new Date(Date.now() + 5 * 60 * 1000).toISOString();

  beforeAll(async () => {
    student = await createAnonUser();
    linkedParent = await createAnonUser();
    unlinkedParent = await createAnonUser();
    unlinkedStudent = await createAnonUser();

    // Seed controlled pre-linked relationship via Admin SDK
    await adminDb.collection("students").doc(student.uid).set({
      studentUid: student.uid,
      fullName: "Juan Student",
      campus: "PUP",
      activeParentUids: [linkedParent.uid],
      activeEmergencyCaseIds: [],
      updatedAt: Timestamp.now(),
    });
    await adminDb.collection("students").doc(unlinkedStudent.uid).set({
      studentUid: unlinkedStudent.uid,
      fullName: "Solo Student",
      campus: "PUP",
      activeParentUids: [],
      activeEmergencyCaseIds: [],
      updatedAt: Timestamp.now(),
    });
    await adminDb.collection("parents").doc(linkedParent.uid).set({
      parentUid: linkedParent.uid,
      fullName: "Maria Parent",
      updatedAt: Timestamp.now(),
    });
    await adminDb.collection("parents").doc(unlinkedParent.uid).set({
      parentUid: unlinkedParent.uid,
      fullName: "Unlinked Parent",
      updatedAt: Timestamp.now(),
    });
    await adminDb.collection("account_links").doc(`pair_${runId}`).set({
      pairId: `pair_${runId}`,
      studentUid: student.uid,
      parentUid: linkedParent.uid,
      status: "active",
    });
  });

  test("1. Student reads own profile", async () => {
    const r = await fsGet(`students/${student.uid}`, student.idToken);
    expect(r.status).toBe(200);
  });

  test("2. Linked Parent reads Student profile", async () => {
    const r = await fsGet(`students/${student.uid}`, linkedParent.idToken);
    expect(r.status).toBe(200);
  });

  test("3. Unlinked Parent cannot read Student profile", async () => {
    const r = await fsGet(`students/${student.uid}`, unlinkedParent.idToken);
    expect(r.status).toBe(403);
  });

  test("4. Student cannot modify activeParentUids directly", async () => {
    const r = await fsPatch(
      `students/${student.uid}`,
      { activeParentUids: arr([str(linkedParent.uid), str(unlinkedParent.uid)]) },
      student.idToken,
      ["activeParentUids"]
    );
    expect(r.status).toBe(403);
  });

  function validTripPayload(studentUid: string, overrides: Record<string, unknown> = {}) {
    return {
      userId: str(studentUid),
      installationId: str("install_test_128"),
      destination: str("Campus"),
      estimatedTravelMinutes: { integerValue: 30 },
      startedAt: ts(nowIso),
      status: str("active"),
      ...overrides,
    };
  }

  // --- TRIP SECURITY TESTS (5.0A - 5.24) ---

  test("5.0A Authenticated Student can get/check a nonexistent trip document (PASS - 404 Not Found)", async () => {
    const r = await fsGet(`trips/trip_nonexistent_${runId}`, student.idToken);
    expect(r.status).toBe(404);
  });

  test("5.0B Unauthenticated user cannot get/check a nonexistent trip document (DENY)", async () => {
    const res = await fetch(`${BASE_DOC_URL}/trips/trip_nonexistent_${runId}`);
    expect(res.status).toBe(403);
  });

  test("5.0C Unrelated authenticated Student cannot get an existing trip document of another Student (DENY)", async () => {
    await fsPatch(
      `trips/trip_${runId}_unrelated_check`,
      validTripPayload(student.uid),
      student.idToken
    );
    const r = await fsGet(`trips/trip_${runId}_unrelated_check`, unlinkedStudent.idToken);
    expect(r.status).toBe(403);
  });

  test("5.0D Authenticated Student checks a nonexistent trip document, then creates a valid trip on the same ID", async () => {
    const tripId = `trips/trip_check_then_create_${runId}`;
    // 1. Existence check on nonexistent document -> 404 Not Found (Allowed by rules)
    const checkRes = await fsGet(tripId, student.idToken);
    expect(checkRes.status).toBe(404);

    // 2. Create valid trip on the same document ID -> 200 OK
    const createRes = await fsPatch(tripId, validTripPayload(student.uid), student.idToken);
    expect(createRes.status).toBe(200);

    // 3. Read back created trip -> 200 OK
    const readRes = await fsGet(tripId, student.idToken);
    expect(readRes.status).toBe(200);
  });

  test("5.1 Student creates a complete valid trip (PASS)", async () => {
    const r = await fsPatch(
      `trips/trip_${runId}_valid`,
      validTripPayload(student.uid),
      student.idToken
    );
    expect(r.status).toBe(200);
  });

  test("5.2 Student cannot create a trip for another UID (DENY)", async () => {
    const r = await fsPatch(
      `trips/trip_${runId}_bad_uid`,
      validTripPayload(unlinkedParent.uid),
      student.idToken
    );
    expect(r.status).toBe(403);
  });

  test("5.3 Missing installationId is denied (DENY)", async () => {
    const data = validTripPayload(student.uid);
    delete (data as Record<string, unknown>).installationId;
    const r = await fsPatch(`trips/trip_${runId}_no_inst`, data, student.idToken);
    expect(r.status).toBe(403);
  });

  test("5.4 Missing destination is denied (DENY)", async () => {
    const data = validTripPayload(student.uid);
    delete (data as Record<string, unknown>).destination;
    const r = await fsPatch(`trips/trip_${runId}_no_dest`, data, student.idToken);
    expect(r.status).toBe(403);
  });

  test("5.5 Missing estimatedTravelMinutes is denied (DENY)", async () => {
    const data = validTripPayload(student.uid);
    delete (data as Record<string, unknown>).estimatedTravelMinutes;
    const r = await fsPatch(`trips/trip_${runId}_no_min`, data, student.idToken);
    expect(r.status).toBe(403);
  });

  test("5.6 Missing startedAt is denied (DENY)", async () => {
    const data = validTripPayload(student.uid);
    delete (data as Record<string, unknown>).startedAt;
    const r = await fsPatch(`trips/trip_${runId}_no_start`, data, student.idToken);
    expect(r.status).toBe(403);
  });

  test("5.7 Zero or negative travel duration is denied (DENY)", async () => {
    const r = await fsPatch(
      `trips/trip_${runId}_zero_min`,
      validTripPayload(student.uid, { estimatedTravelMinutes: { integerValue: 0 } }),
      student.idToken
    );
    expect(r.status).toBe(403);
  });

  test("5.8 Invalid timestamp type is denied (DENY)", async () => {
    const r = await fsPatch(
      `trips/trip_${runId}_bad_ts`,
      validTripPayload(student.uid, { startedAt: str("not-a-timestamp") }),
      student.idToken
    );
    expect(r.status).toBe(403);
  });

  test("5.9 Invalid latitude or longitude is denied (DENY)", async () => {
    const r = await fsPatch(
      `trips/trip_${runId}_bad_lat`,
      validTripPayload(student.uid, { startLocationLat: { doubleValue: 100.0 } }),
      student.idToken
    );
    expect(r.status).toBe(403);
  });

  test("5.10 Exact 'Trip Extended' status succeeds (PASS)", async () => {
    const r = await fsPatch(
      `trips/trip_${runId}_ext_exact`,
      validTripPayload(student.uid, { status: str("Trip Extended") }),
      student.idToken
    );
    expect(r.status).toBe(200);
  });

  test("5.11 Unsupported status 'extended' is denied (DENY)", async () => {
    const r = await fsPatch(
      `trips/trip_${runId}_bad_ext1`,
      validTripPayload(student.uid, { status: str("extended") }),
      student.idToken
    );
    expect(r.status).toBe(403);
  });

  test("5.12 Unsupported status 'trip extended' is denied (DENY)", async () => {
    const r = await fsPatch(
      `trips/trip_${runId}_bad_ext2`,
      validTripPayload(student.uid, { status: str("trip extended") }),
      student.idToken
    );
    expect(r.status).toBe(403);
  });

  test("5.13 Student can update legitimate lifecycle fields (PASS)", async () => {
    const r = await fsPatch(
      `trips/trip_${runId}_valid`,
      {
        userId: str(student.uid),
        installationId: str("install_test_128"),
        destination: str("Campus"),
        startedAt: ts(nowIso),
        status: str("timeout_warning"),
        estimatedTravelMinutes: { integerValue: 45 },
        wasExtended: { booleanValue: true },
        updatedAt: ts(nowIso),
      },
      student.idToken,
      ["estimatedTravelMinutes", "status", "wasExtended", "updatedAt"]
    );
    expect(r.status).toBe(200);
  });

  test("5.14 Student cannot change userId on update (DENY)", async () => {
    const r = await fsPatch(
      `trips/trip_${runId}_valid`,
      {
        userId: str(unlinkedParent.uid),
        installationId: str("install_test_128"),
        destination: str("Campus"),
        startedAt: ts(nowIso),
        status: str("active"),
      },
      student.idToken,
      ["userId"]
    );
    expect(r.status).toBe(403);
  });

  test("5.15 Student cannot change installationId on update (DENY)", async () => {
    const r = await fsPatch(
      `trips/trip_${runId}_valid`,
      {
        userId: str(student.uid),
        installationId: str("install_CHANGED_128"),
        destination: str("Campus"),
        startedAt: ts(nowIso),
        status: str("active"),
      },
      student.idToken,
      ["installationId"]
    );
    expect(r.status).toBe(403);
  });

  test("5.16 Student cannot change destination on update (DENY)", async () => {
    const r = await fsPatch(
      `trips/trip_${runId}_valid`,
      {
        userId: str(student.uid),
        installationId: str("install_test_128"),
        destination: str("Home_CHANGED"),
        startedAt: ts(nowIso),
        status: str("active"),
      },
      student.idToken,
      ["destination"]
    );
    expect(r.status).toBe(403);
  });

  test("5.17 Student cannot change startedAt on update (DENY)", async () => {
    const r = await fsPatch(
      `trips/trip_${runId}_valid`,
      {
        userId: str(student.uid),
        installationId: str("install_test_128"),
        destination: str("Campus"),
        startedAt: ts(futureIso),
        status: str("active"),
      },
      student.idToken,
      ["startedAt"]
    );
    expect(r.status).toBe(403);
  });

  test("5.18 Another Student cannot update the trip (DENY)", async () => {
    const otherStudent = await createAnonUser();
    const r = await fsPatch(
      `trips/trip_${runId}_valid`,
      {
        userId: str(student.uid),
        installationId: str("install_test_128"),
        destination: str("Campus"),
        startedAt: ts(nowIso),
        status: str("cancelled"),
      },
      otherStudent.idToken,
      ["status"]
    );
    expect(r.status).toBe(403);
  });

  test("5.19 Valid arrivedAt and updatedAt updates succeed (PASS)", async () => {
    const r = await fsPatch(
      `trips/trip_${runId}_valid`,
      {
        userId: str(student.uid),
        installationId: str("install_test_128"),
        destination: str("Campus"),
        startedAt: ts(nowIso),
        status: str("arrived"),
        arrivedAt: ts(nowIso),
        updatedAt: ts(nowIso),
      },
      student.idToken,
      ["status", "arrivedAt", "updatedAt"]
    );
    expect(r.status).toBe(200);
  });

  test("5.23 Valid trip extension update succeeds (PASS)", async () => {
    const r = await fsPatch(
      `trips/trip_${runId}_valid`,
      {
        userId: str(student.uid),
        installationId: str("install_test_128"),
        destination: str("Campus"),
        startedAt: ts(nowIso),
        status: str("Trip Extended"),
        estimatedTravelMinutes: { integerValue: 60 },
        expectedArrivalAt: ts(futureIso),
        wasExtended: { booleanValue: true },
        updatedAt: ts(nowIso),
      },
      student.idToken,
      ["status", "estimatedTravelMinutes", "expectedArrivalAt", "wasExtended", "updatedAt"]
    );
    expect(r.status).toBe(200);
  });

  test("5.24 Invalid expectedArrivalAt update is denied (DENY)", async () => {
    const r = await fsPatch(
      `trips/trip_${runId}_valid`,
      {
        userId: str(student.uid),
        installationId: str("install_test_128"),
        destination: str("Campus"),
        startedAt: ts(nowIso),
        expectedArrivalAt: str("not-a-timestamp"),
      },
      student.idToken,
      ["expectedArrivalAt"]
    );
    expect(r.status).toBe(403);
  });

  test("5.20 Trip deletion is denied (DENY)", async () => {
    const res = await fetch(`${BASE_DOC_URL}/trips/trip_${runId}_valid`, {
      method: "DELETE",
      headers: { Authorization: `Bearer ${student.idToken}` },
    });
    expect(res.status).toBe(403);
  });

  test("5.21 Linked Parent can read Student trip (PASS)", async () => {
    const r = await fsGet(`trips/trip_${runId}_valid`, linkedParent.idToken);
    expect(r.status).toBe(200);
  });

  test("5.22 Unlinked Parent cannot read Student trip (DENY)", async () => {
    const r = await fsGet(`trips/trip_${runId}_valid`, unlinkedParent.idToken);
    expect(r.status).toBe(403);
  });

  test("8. Student creates valid emergency event and case atomically", async () => {
    const caseId = `case_${runId}_1`;
    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_events/${caseId}`),
            fields: {
              userId: str(student.uid),
              tripId: str("trip_1"),
              emergencyType: str("SOS"),
              triggeredAt: ts(nowIso),
              status: str("active"),
            },
          },
        },
        {
          update: {
            name: docName(`emergency_cases/${caseId}`),
            fields: {
              eventId: str(caseId),
              studentUid: str(student.uid),
              tripId: str("trip_1"),
              emergencyType: str("SOS"),
              status: str("new"),
              triggeredAt: ts(nowIso),
              createdAt: ts(nowIso),
              updatedAt: ts(nowIso),
            },
          },
        },
        {
          update: {
            name: docName(`students/${student.uid}`),
            fields: { activeEmergencyCaseIds: arr([str(caseId)]), updatedAt: ts(nowIso) },
          },
          updateMask: { fieldPaths: ["activeEmergencyCaseIds", "updatedAt"] },
        },
      ],
      student.idToken
    );
    expect(r.status).toBe(200);
  });

  test("9. Arbitrary emergency lock addition is denied", async () => {
    const r = await fsPatch(
      `students/${student.uid}`,
      { activeEmergencyCaseIds: arr([str(`case_${runId}_1`), str(`fake_${runId}`)]), updatedAt: ts(nowIso) },
      student.idToken,
      ["activeEmergencyCaseIds", "updatedAt"]
    );
    expect(r.status).toBe(403);
  });

  test("10. Emergency creation with mismatched event/case IDs is denied", async () => {
    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_events/ev_mism_${runId}`),
            fields: {
              userId: str(student.uid),
              tripId: str("trip_1"),
              emergencyType: str("SOS"),
              triggeredAt: ts(nowIso),
              status: str("active"),
            },
          },
        },
        {
          update: {
            name: docName(`emergency_cases/case_mism_${runId}`),
            fields: {
              eventId: str(`ev_mism_${runId}`),
              studentUid: str(student.uid),
              tripId: str("trip_1"),
              emergencyType: str("SOS"),
              status: str("new"),
              triggeredAt: ts(nowIso),
              createdAt: ts(nowIso),
              updatedAt: ts(nowIso),
            },
          },
        },
      ],
      student.idToken
    );
    expect(r.status).toBe(403);
  });

  test("11. Linked Parent marks case as seen", async () => {
    const r = await fsPatch(
      `emergency_cases/case_${runId}_1`,
      {
        status: str("seen"),
        seenAt: ts(nowIso),
        seenByParentUid: str(linkedParent.uid),
        updatedAt: ts(nowIso),
      },
      linkedParent.idToken,
      ["status", "seenAt", "seenByParentUid", "updatedAt"]
    );
    expect(r.status).toBe(200);
  });

  test("12. Linked Parent acknowledges case", async () => {
    const r = await fsPatch(
      `emergency_cases/case_${runId}_1`,
      {
        status: str("acknowledged"),
        acknowledgedAt: ts(nowIso),
        acknowledgedByParentUid: str(linkedParent.uid),
        updatedAt: ts(nowIso),
      },
      linkedParent.idToken,
      ["status", "acknowledgedAt", "acknowledgedByParentUid", "updatedAt"]
    );
    expect(r.status).toBe(200);
  });

  test("13. Linked Parent resolves case with matching lock removal", async () => {
    const caseId = `case_${runId}_1`;
    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_cases/${caseId}`),
            fields: {
              studentUid: str(student.uid),
              eventId: str(caseId),
              status: str("resolved"),
              resolvedAt: ts(nowIso),
              resolvedByParentUid: str(linkedParent.uid),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["status", "resolvedAt", "resolvedByParentUid", "updatedAt"] },
        },
        {
          update: {
            name: docName(`students/${student.uid}`),
            fields: { activeEmergencyCaseIds: arr([]), updatedAt: ts(nowIso) },
          },
          updateMask: { fieldPaths: ["activeEmergencyCaseIds", "updatedAt"] },
        },
      ],
      linkedParent.idToken
    );
    expect(r.status).toBe(200);
  });

  test("14. Parent cannot remove an unresolved case lock", async () => {
    const caseId = `case_${runId}_2`;
    const setupRes = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_events/${caseId}`),
            fields: {
              userId: str(student.uid),
              tripId: str("trip_1"),
              emergencyType: str("SOS"),
              triggeredAt: ts(nowIso),
              status: str("active"),
            },
          },
        },
        {
          update: {
            name: docName(`emergency_cases/${caseId}`),
            fields: {
              eventId: str(caseId),
              studentUid: str(student.uid),
              tripId: str("trip_1"),
              emergencyType: str("SOS"),
              status: str("new"),
              triggeredAt: ts(nowIso),
              createdAt: ts(nowIso),
              updatedAt: ts(nowIso),
            },
          },
        },
        {
          update: {
            name: docName(`students/${student.uid}`),
            fields: { activeEmergencyCaseIds: arr([str(caseId)]), updatedAt: ts(nowIso) },
          },
          updateMask: { fieldPaths: ["activeEmergencyCaseIds", "updatedAt"] },
        },
      ],
      student.idToken
    );
    expect(setupRes.status).toBe(200);

    const r = await fsPatch(
      `emergency_cases/${caseId}`,
      {
        status: str("resolved"),
        resolvedAt: ts(nowIso),
        resolvedByParentUid: str(linkedParent.uid),
        updatedAt: ts(nowIso),
      },
      linkedParent.idToken,
      ["status", "resolvedAt", "resolvedByParentUid", "updatedAt"]
    );
    expect(r.status).toBe(403);
  });

  test("15. Unlinked Parent cannot resolve a case", async () => {
    const r = await fsPatch(
      `emergency_cases/case_${runId}_2`,
      {
        status: str("resolved"),
        resolvedAt: ts(nowIso),
        resolvedByParentUid: str(unlinkedParent.uid),
        updatedAt: ts(nowIso),
      },
      unlinkedParent.idToken,
      ["status", "resolvedAt", "resolvedByParentUid", "updatedAt"]
    );
    expect(r.status).toBe(403);
  });

  test("16. Student cannot resolve a case", async () => {
    const r = await fsPatch(
      `emergency_cases/case_${runId}_2`,
      {
        status: str("resolved"),
        resolvedAt: ts(nowIso),
        resolvedByParentUid: str(student.uid),
        updatedAt: ts(nowIso),
      },
      student.idToken,
      ["status", "resolvedAt", "resolvedByParentUid", "updatedAt"]
    );
    expect(r.status).toBe(403);
  });

  test("16A. Unlinked Student can self-resolve own case and remove lock atomically", async () => {
    const caseId1 = `case_solo_${runId}_1`;
    const caseId2 = `case_solo_${runId}_2`;

    // Seed caseId2 in unlinkedStudent's activeEmergencyCaseIds and emergency_cases via Admin SDK
    await adminDb.collection("emergency_cases").doc(caseId2).set({
      eventId: caseId2,
      studentUid: unlinkedStudent.uid,
      tripId: "trip_1",
      emergencyType: "SOS",
      status: "new",
      triggeredAt: Timestamp.now(),
      createdAt: Timestamp.now(),
      updatedAt: Timestamp.now(),
    });
    await adminDb.collection("students").doc(unlinkedStudent.uid).update({
      activeEmergencyCaseIds: [caseId2],
      updatedAt: Timestamp.now(),
    });

    const setupRes = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_events/${caseId1}`),
            fields: {
              userId: str(unlinkedStudent.uid),
              tripId: str("trip_1"),
              emergencyType: str("SOS"),
              triggeredAt: ts(nowIso),
              status: str("active"),
            },
          },
        },
        {
          update: {
            name: docName(`emergency_cases/${caseId1}`),
            fields: {
              eventId: str(caseId1),
              studentUid: str(unlinkedStudent.uid),
              tripId: str("trip_1"),
              emergencyType: str("SOS"),
              status: str("new"),
              triggeredAt: ts(nowIso),
              createdAt: ts(nowIso),
              updatedAt: ts(nowIso),
            },
          },
        },
        {
          update: {
            name: docName(`students/${unlinkedStudent.uid}`),
            fields: { activeEmergencyCaseIds: arr([str(caseId2), str(caseId1)]), updatedAt: ts(nowIso) },
          },
          updateMask: { fieldPaths: ["activeEmergencyCaseIds", "updatedAt"] },
        },
      ],
      unlinkedStudent.idToken
    );
    expect(setupRes.status).toBe(200);

    const resolveRes = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_cases/${caseId1}`),
            fields: {
              studentUid: str(unlinkedStudent.uid),
              eventId: str(caseId1),
              status: str("resolved"),
              resolvedAt: ts(nowIso),
              resolvedByStudentUid: str(unlinkedStudent.uid),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["status", "resolvedAt", "resolvedByStudentUid", "updatedAt"] },
        },
        {
          update: {
            name: docName(`students/${unlinkedStudent.uid}`),
            fields: { activeEmergencyCaseIds: arr([str(caseId2)]), updatedAt: ts(nowIso) },
          },
          updateMask: { fieldPaths: ["activeEmergencyCaseIds", "updatedAt"] },
        },
      ],
      unlinkedStudent.idToken
    );
    expect(resolveRes.status).toBe(200);
  });

  test("16B. Student with active Parent cannot self-resolve case", async () => {
    const caseId = `case_linked_student_${runId}`;
    await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_events/${caseId}`),
            fields: {
              userId: str(student.uid),
              tripId: str("trip_1"),
              emergencyType: str("SOS"),
              triggeredAt: ts(nowIso),
              status: str("active"),
            },
          },
        },
        {
          update: {
            name: docName(`emergency_cases/${caseId}`),
            fields: {
              eventId: str(caseId),
              studentUid: str(student.uid),
              tripId: str("trip_1"),
              emergencyType: str("SOS"),
              status: str("new"),
              triggeredAt: ts(nowIso),
              createdAt: ts(nowIso),
              updatedAt: ts(nowIso),
            },
          },
        },
        {
          update: {
            name: docName(`students/${student.uid}`),
            fields: { activeEmergencyCaseIds: arr([str(caseId)]), updatedAt: ts(nowIso) },
          },
          updateMask: { fieldPaths: ["activeEmergencyCaseIds", "updatedAt"] },
        },
      ],
      student.idToken
    );

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_cases/${caseId}`),
            fields: {
              studentUid: str(student.uid),
              eventId: str(caseId),
              status: str("resolved"),
              resolvedAt: ts(nowIso),
              resolvedByStudentUid: str(student.uid),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["status", "resolvedAt", "resolvedByStudentUid", "updatedAt"] },
        },
        {
          update: {
            name: docName(`students/${student.uid}`),
            fields: { activeEmergencyCaseIds: arr([]), updatedAt: ts(nowIso) },
          },
          updateMask: { fieldPaths: ["activeEmergencyCaseIds", "updatedAt"] },
        },
      ],
      student.idToken
    );
    expect(r.status).toBe(403);
  });

  test("16C. Student cannot resolve another Student's emergency case", async () => {
    const caseId = `case_other_${runId}`;
    await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_events/${caseId}`),
            fields: {
              userId: str(unlinkedStudent.uid),
              tripId: str("trip_1"),
              emergencyType: str("SOS"),
              triggeredAt: ts(nowIso),
              status: str("active"),
            },
          },
        },
        {
          update: {
            name: docName(`emergency_cases/${caseId}`),
            fields: {
              eventId: str(caseId),
              studentUid: str(unlinkedStudent.uid),
              tripId: str("trip_1"),
              emergencyType: str("SOS"),
              status: str("new"),
              triggeredAt: ts(nowIso),
              createdAt: ts(nowIso),
              updatedAt: ts(nowIso),
            },
          },
        },
        {
          update: {
            name: docName(`students/${unlinkedStudent.uid}`),
            fields: { activeEmergencyCaseIds: arr([str(caseId)]), updatedAt: ts(nowIso) },
          },
          updateMask: { fieldPaths: ["activeEmergencyCaseIds", "updatedAt"] },
        },
      ],
      unlinkedStudent.idToken
    );

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_cases/${caseId}`),
            fields: {
              studentUid: str(unlinkedStudent.uid),
              eventId: str(caseId),
              status: str("resolved"),
              resolvedAt: ts(nowIso),
              resolvedByStudentUid: str(student.uid),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["status", "resolvedAt", "resolvedByStudentUid", "updatedAt"] },
        },
        {
          update: {
            name: docName(`students/${unlinkedStudent.uid}`),
            fields: { activeEmergencyCaseIds: arr([]), updatedAt: ts(nowIso) },
          },
          updateMask: { fieldPaths: ["activeEmergencyCaseIds", "updatedAt"] },
        },
      ],
      student.idToken
    );
    expect(r.status).toBe(403);
  });

  test("16D. Student cannot forge resolvedByStudentUid using another UID", async () => {
    const caseId = `case_forge_${runId}`;
    await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_events/${caseId}`),
            fields: {
              userId: str(unlinkedStudent.uid),
              tripId: str("trip_1"),
              emergencyType: str("SOS"),
              triggeredAt: ts(nowIso),
              status: str("active"),
            },
          },
        },
        {
          update: {
            name: docName(`emergency_cases/${caseId}`),
            fields: {
              eventId: str(caseId),
              studentUid: str(unlinkedStudent.uid),
              tripId: str("trip_1"),
              emergencyType: str("SOS"),
              status: str("new"),
              triggeredAt: ts(nowIso),
              createdAt: ts(nowIso),
              updatedAt: ts(nowIso),
            },
          },
        },
        {
          update: {
            name: docName(`students/${unlinkedStudent.uid}`),
            fields: { activeEmergencyCaseIds: arr([str(caseId)]), updatedAt: ts(nowIso) },
          },
          updateMask: { fieldPaths: ["activeEmergencyCaseIds", "updatedAt"] },
        },
      ],
      unlinkedStudent.idToken
    );

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_cases/${caseId}`),
            fields: {
              studentUid: str(unlinkedStudent.uid),
              eventId: str(caseId),
              status: str("resolved"),
              resolvedAt: ts(nowIso),
              resolvedByStudentUid: str(student.uid),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["status", "resolvedAt", "resolvedByStudentUid", "updatedAt"] },
        },
        {
          update: {
            name: docName(`students/${unlinkedStudent.uid}`),
            fields: { activeEmergencyCaseIds: arr([]), updatedAt: ts(nowIso) },
          },
          updateMask: { fieldPaths: ["activeEmergencyCaseIds", "updatedAt"] },
        },
      ],
      unlinkedStudent.idToken
    );
    expect(r.status).toBe(403);
  });

  test("16E. Student cannot remove an emergency lock without resolving matching case in same atomic batch", async () => {
    const caseId = `case_no_case_res_${runId}`;
    await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_events/${caseId}`),
            fields: {
              userId: str(unlinkedStudent.uid),
              tripId: str("trip_1"),
              emergencyType: str("SOS"),
              triggeredAt: ts(nowIso),
              status: str("active"),
            },
          },
        },
        {
          update: {
            name: docName(`emergency_cases/${caseId}`),
            fields: {
              eventId: str(caseId),
              studentUid: str(unlinkedStudent.uid),
              tripId: str("trip_1"),
              emergencyType: str("SOS"),
              status: str("new"),
              triggeredAt: ts(nowIso),
              createdAt: ts(nowIso),
              updatedAt: ts(nowIso),
            },
          },
        },
        {
          update: {
            name: docName(`students/${unlinkedStudent.uid}`),
            fields: { activeEmergencyCaseIds: arr([str(caseId)]), updatedAt: ts(nowIso) },
          },
          updateMask: { fieldPaths: ["activeEmergencyCaseIds", "updatedAt"] },
        },
      ],
      unlinkedStudent.idToken
    );

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`students/${unlinkedStudent.uid}`),
            fields: { activeEmergencyCaseIds: arr([]), updatedAt: ts(nowIso) },
          },
          updateMask: { fieldPaths: ["activeEmergencyCaseIds", "updatedAt"] },
        },
      ],
      unlinkedStudent.idToken
    );
    expect(r.status).toBe(403);
  });

  test("16F. Student cannot resolve a case while keeping its ID in activeEmergencyCaseIds", async () => {
    const caseId = `case_keep_lock_${runId}`;
    await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_events/${caseId}`),
            fields: {
              userId: str(unlinkedStudent.uid),
              tripId: str("trip_1"),
              emergencyType: str("SOS"),
              triggeredAt: ts(nowIso),
              status: str("active"),
            },
          },
        },
        {
          update: {
            name: docName(`emergency_cases/${caseId}`),
            fields: {
              eventId: str(caseId),
              studentUid: str(unlinkedStudent.uid),
              tripId: str("trip_1"),
              emergencyType: str("SOS"),
              status: str("new"),
              triggeredAt: ts(nowIso),
              createdAt: ts(nowIso),
              updatedAt: ts(nowIso),
            },
          },
        },
        {
          update: {
            name: docName(`students/${unlinkedStudent.uid}`),
            fields: { activeEmergencyCaseIds: arr([str(caseId)]), updatedAt: ts(nowIso) },
          },
          updateMask: { fieldPaths: ["activeEmergencyCaseIds", "updatedAt"] },
        },
      ],
      unlinkedStudent.idToken
    );

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_cases/${caseId}`),
            fields: {
              studentUid: str(unlinkedStudent.uid),
              eventId: str(caseId),
              status: str("resolved"),
              resolvedAt: ts(nowIso),
              resolvedByStudentUid: str(unlinkedStudent.uid),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["status", "resolvedAt", "resolvedByStudentUid", "updatedAt"] },
        },
      ],
      unlinkedStudent.idToken
    );
    expect(r.status).toBe(403);
  });

  test("16G. Student cannot self-resolve if the case is already resolved", async () => {
    const caseId = `case_already_res_${runId}`;
    await adminDb.collection("emergency_cases").doc(caseId).set({
      eventId: caseId,
      studentUid: unlinkedStudent.uid,
      tripId: "trip_1",
      emergencyType: "SOS",
      status: "resolved",
      resolvedAt: Timestamp.now(),
      resolvedByStudentUid: unlinkedStudent.uid,
      triggeredAt: Timestamp.now(),
      createdAt: Timestamp.now(),
      updatedAt: Timestamp.now(),
    });

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_cases/${caseId}`),
            fields: {
              studentUid: str(unlinkedStudent.uid),
              eventId: str(caseId),
              status: str("resolved"),
              resolvedAt: ts(nowIso),
              resolvedByStudentUid: str(unlinkedStudent.uid),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["status", "resolvedAt", "resolvedByStudentUid", "updatedAt"] },
        },
        {
          update: {
            name: docName(`students/${unlinkedStudent.uid}`),
            fields: { activeEmergencyCaseIds: arr([]), updatedAt: ts(nowIso) },
          },
          updateMask: { fieldPaths: ["activeEmergencyCaseIds", "updatedAt"] },
        },
      ],
      unlinkedStudent.idToken
    );
    expect(r.status).toBe(403);
  });

  test("16H. Student owner cannot change emergencyType during repeat metadata update", async () => {
    const caseId = `case_change_type_${runId}`;
    await adminDb.collection("emergency_cases").doc(caseId).set({
      eventId: caseId,
      caseId: caseId,
      studentUid: unlinkedStudent.uid,
      tripId: "trip_1",
      emergencyType: "SOS",
      status: "new",
      triggeredAt: Timestamp.now(),
      createdAt: Timestamp.now(),
      updatedAt: Timestamp.now(),
      repeatCount: 1,
      lastEventId: caseId,
    });

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_cases/${caseId}`),
            fields: {
              studentUid: str(unlinkedStudent.uid),
              eventId: str(caseId),
              emergencyType: str("TIMEOUT_ESCALATION"),
              status: str("new"),
              repeatCount: { integerValue: "2" },
              lastEventId: str("evt_2"),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["emergencyType", "repeatCount", "lastEventId", "updatedAt"] },
        },
      ],
      unlinkedStudent.idToken
    );
    expect(r.status).toBe(403);
  });

  test("17. Quick response authorization works", async () => {
    const caseId = `case_${runId}_2`;
    const okRes = await fsPatch(
      `emergency_cases/${caseId}/responses/resp_${runId}`,
      {
        caseId: str(caseId),
        parentUid: str(linkedParent.uid),
        body: str("I am coming to help."),
        messageType: str("preset"),
        presetKey: str("coming_to_help"),
        createdAt: ts(nowIso),
      },
      linkedParent.idToken
    );
    expect(okRes.status).toBe(200);

    const studentRead = await fsGet(`emergency_cases/${caseId}/responses/resp_${runId}`, student.idToken);
    expect(studentRead.status).toBe(200);

    const unlinkedWrite = await fsPatch(
      `emergency_cases/${caseId}/responses/resp_bad_${runId}`,
      {
        caseId: str(caseId),
        parentUid: str(unlinkedParent.uid),
        body: str("Bad"),
        messageType: str("custom"),
        createdAt: ts(nowIso),
      },
      unlinkedParent.idToken
    );
    expect(unlinkedWrite.status).toBe(403);
  });

  // ---------------------------------------------------------------------------
  // Phase 5.3L-3 QR Direct-Write Security Tests
  // ---------------------------------------------------------------------------

  test("18A. Parent can get own nonexistent QR pair document", async () => {
    const pairId = `link_${student.uid}_${unlinkedParent.uid}`;
    const r = await fsGet(
      `account_links/${pairId}`,
      unlinkedParent.idToken
    );
    expect(r.status).toBe(404);
  });

  test("18B. Another Parent cannot get someone else's nonexistent QR pair document", async () => {
    const pairId = `link_${student.uid}_${unlinkedParent.uid}`;
    const r = await fsGet(
      `account_links/${pairId}`,
      linkedParent.idToken
    );
    expect(r.status).toBe(403);
  });

  test("18. Valid Parent QR request creation succeeds", async () => {
    const pairId = `link_${student.uid}_${unlinkedParent.uid}`;
    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: {
              pairId: str(pairId),
              studentUid: str(student.uid),
              parentUid: str(unlinkedParent.uid),
              status: str("pending"),
              attemptId: str("12345678901234567890123456789012"),
              expiresAt: ts(qrExpiryIso),
              parentFullName: str("Unlinked Parent"),
              parentRelationship: str("Parent"),
            },
          },
          updateTransforms: [
            { fieldPath: "requestedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      unlinkedParent.idToken
    );
    expect(r.status).toBe(200);
  });

  test("18C. QR request creation with expiresAt > 10 minutes is denied (DENY)", async () => {
    const pairId = `link_${student.uid}_${unlinkedParent.uid}_invalid_exp`;
    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: {
              pairId: str(pairId),
              studentUid: str(student.uid),
              parentUid: str(unlinkedParent.uid),
              status: str("pending"),
              attemptId: str("12345678901234567890123456789012"),
              expiresAt: ts(tooFarFutureIso),
              parentFullName: str("Unlinked Parent"),
              parentRelationship: str("Parent"),
            },
          },
          updateTransforms: [
            { fieldPath: "requestedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      unlinkedParent.idToken
    );
    expect(r.status).toBe(403);
  });

  test("19. Student and Parent can read pending QR request; unlinked third party denied", async () => {
    const pairId = `link_${student.uid}_${unlinkedParent.uid}`;
    const sRead = await fsGet(`account_links/${pairId}`, student.idToken);
    expect(sRead.status).toBe(200);

    const pRead = await fsGet(`account_links/${pairId}`, unlinkedParent.idToken);
    expect(pRead.status).toBe(200);

    const other = await createAnonUser();
    const badRead = await fsGet(`account_links/${pairId}`, other.idToken);
    expect(badRead.status).toBe(403);
  });

  test("20. Student approves QR request through valid atomic WriteBatch", async () => {
    const pairId = `link_${student.uid}_${unlinkedParent.uid}`;
    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: {
              pairId: str(pairId),
              studentUid: str(student.uid),
              parentUid: str(unlinkedParent.uid),
              status: str("active"),
              attemptId: str("12345678901234567890123456789012"),
              expiresAt: ts(qrExpiryIso),
              requestedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["status", "approvedAt", "updatedAt"] },
          updateTransforms: [
            { fieldPath: "approvedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
        {
          update: {
            name: docName(`students/${student.uid}`),
            fields: {
              activeParentUids: arr([str(linkedParent.uid), str(unlinkedParent.uid)]),
            },
          },
          updateMask: { fieldPaths: ["activeParentUids", "updatedAt"] },
          updateTransforms: [
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      student.idToken
    );
    expect(r.status).toBe(200);
  });

  test("21. Approval without simultaneous Student document update is denied", async () => {
    const newStudent = await createAnonUser();
    await adminDb.collection("students").doc(newStudent.uid).set({
      studentUid: newStudent.uid,
      fullName: "Fresh Student",
      campus: "PUP",
      activeParentUids: [],
      activeEmergencyCaseIds: [],
      updatedAt: Timestamp.now(),
    });
    const pairId = `link_${newStudent.uid}_${unlinkedParent.uid}`;
    await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: {
              pairId: str(pairId),
              studentUid: str(newStudent.uid),
              parentUid: str(unlinkedParent.uid),
              status: str("pending"),
              attemptId: str("12345678901234567890123456789012"),
              expiresAt: ts(qrExpiryIso),
            },
          },
          updateTransforms: [
            { fieldPath: "requestedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      unlinkedParent.idToken
    );

    // Try approving link without updating students doc
    const badApprove = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: { status: str("active") },
          },
          updateMask: { fieldPaths: ["status", "approvedAt", "updatedAt"] },
          updateTransforms: [
            { fieldPath: "approvedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      newStudent.idToken
    );
    expect(badApprove.status).toBe(403);
  });

  test("22. Expired request approval is denied", async () => {
    const sExpired = await createAnonUser();
    await adminDb.collection("students").doc(sExpired.uid).set({
      studentUid: sExpired.uid,
      fullName: "Expired Student",
      campus: "PUP",
      activeParentUids: [],
      activeEmergencyCaseIds: [],
      updatedAt: Timestamp.now(),
    });
    const pairId = `link_${sExpired.uid}_${unlinkedParent.uid}`;
    await adminDb.collection("account_links").doc(pairId).set({
      pairId,
      studentUid: sExpired.uid,
      parentUid: unlinkedParent.uid,
      status: "pending",
      attemptId: "12345678901234567890123456789012",
      requestedAt: Timestamp.now(),
      expiresAt: Timestamp.fromDate(new Date(Date.now() - 1000)), // expired
      updatedAt: Timestamp.now(),
    });

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: { status: str("active") },
          },
          updateMask: { fieldPaths: ["status", "approvedAt", "updatedAt"] },
          updateTransforms: [
            { fieldPath: "approvedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
        {
          update: {
            name: docName(`students/${sExpired.uid}`),
            fields: { activeParentUids: arr([str(unlinkedParent.uid)]) },
          },
          updateMask: { fieldPaths: ["activeParentUids", "updatedAt"] },
          updateTransforms: [
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      sExpired.idToken
    );
    expect(r.status).toBe(403);
  });

  test("23. Parent cannot approve their own request", async () => {
    const sTest = await createAnonUser();
    await adminDb.collection("students").doc(sTest.uid).set({
      studentUid: sTest.uid,
      fullName: "Test Student",
      campus: "PUP",
      activeParentUids: [],
      activeEmergencyCaseIds: [],
      updatedAt: Timestamp.now(),
    });
    const pairId = `link_${sTest.uid}_${unlinkedParent.uid}`;
    await adminDb.collection("account_links").doc(pairId).set({
      pairId,
      studentUid: sTest.uid,
      parentUid: unlinkedParent.uid,
      status: "pending",
      attemptId: "12345678901234567890123456789012",
      requestedAt: Timestamp.now(),
      expiresAt: Timestamp.fromDate(new Date(Date.now() + 3600000)),
      updatedAt: Timestamp.now(),
    });

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: { status: str("active") },
          },
          updateMask: { fieldPaths: ["status", "approvedAt", "updatedAt"] },
          updateTransforms: [
            { fieldPath: "approvedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
        {
          update: {
            name: docName(`students/${sTest.uid}`),
            fields: { activeParentUids: arr([str(unlinkedParent.uid)]) },
          },
          updateMask: { fieldPaths: ["activeParentUids", "updatedAt"] },
          updateTransforms: [
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      unlinkedParent.idToken
    );
    expect(r.status).toBe(403);
  });

  test("24. Student can reject a pending request; Parent cannot reject", async () => {
    const sRej = await createAnonUser();
    await adminDb.collection("students").doc(sRej.uid).set({
      studentUid: sRej.uid,
      fullName: "Rej Student",
      campus: "PUP",
      activeParentUids: [],
      activeEmergencyCaseIds: [],
      updatedAt: Timestamp.now(),
    });
    const pairId = `link_${sRej.uid}_${unlinkedParent.uid}`;
    await adminDb.collection("account_links").doc(pairId).set({
      pairId,
      studentUid: sRej.uid,
      parentUid: unlinkedParent.uid,
      status: "pending",
      attemptId: "12345678901234567890123456789012",
      requestedAt: Timestamp.now(),
      expiresAt: Timestamp.fromDate(new Date(Date.now() + 3600000)),
      updatedAt: Timestamp.now(),
    });

    // Parent reject attempt -> denied
    const pRej = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: { status: str("rejected") },
          },
          updateMask: { fieldPaths: ["status", "rejectedAt", "updatedAt"] },
          updateTransforms: [
            { fieldPath: "rejectedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      unlinkedParent.idToken
    );
    expect(pRej.status).toBe(403);

    // Student reject attempt -> succeeds
    const sRejOk = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: {
              pairId: str(pairId),
              studentUid: str(sRej.uid),
              parentUid: str(unlinkedParent.uid),
              status: str("rejected"),
              attemptId: str("12345678901234567890123456789012"),
              expiresAt: ts(qrExpiryIso),
            },
          },
          updateMask: { fieldPaths: ["status", "rejectedAt", "updatedAt"] },
          updateTransforms: [
            { fieldPath: "rejectedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      sRej.idToken
    );
    expect(sRejOk.status).toBe(200);
  });

  test("25. Self-link request is denied", async () => {
    const pairId = `link_${student.uid}_${student.uid}`;
    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: {
              pairId: str(pairId),
              studentUid: str(student.uid),
              parentUid: str(student.uid),
              status: str("pending"),
              attemptId: str("12345678901234567890123456789012"),
              expiresAt: ts(qrExpiryIso),
            },
          },
          updateTransforms: [
            { fieldPath: "requestedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      student.idToken
    );
    expect(r.status).toBe(403);
  });

  test("26. Incorrect pair ID format is denied", async () => {
    const badPairId = `custom_pair_id_${runId}`;
    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${badPairId}`),
            fields: {
              pairId: str(badPairId),
              studentUid: str(student.uid),
              parentUid: str(unlinkedParent.uid),
              status: str("pending"),
              attemptId: str("12345678901234567890123456789012"),
              expiresAt: ts(qrExpiryIso),
            },
          },
          updateTransforms: [
            { fieldPath: "requestedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      unlinkedParent.idToken
    );
    expect(r.status).toBe(403);
  });

  test("27. Parent cannot directly create an active link", async () => {
    const pDirect = await createAnonUser();
    const pairId = `link_${student.uid}_${pDirect.uid}`;
    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: {
              pairId: str(pairId),
              studentUid: str(student.uid),
              parentUid: str(pDirect.uid),
              status: str("active"),
              attemptId: str("12345678901234567890123456789012"),
              expiresAt: ts(qrExpiryIso),
            },
          },
          updateTransforms: [
            { fieldPath: "requestedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      pDirect.idToken
    );
    expect(r.status).toBe(403);
  });

  test("28. Parent cannot overwrite an active link with pending status", async () => {
    const pairId = `pair_${runId}`;
    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: {
              pairId: str(pairId),
              studentUid: str(student.uid),
              parentUid: str(linkedParent.uid),
              status: str("pending"),
              attemptId: str("12345678901234567890123456789012"),
              expiresAt: ts(qrExpiryIso),
            },
          },
          updateTransforms: [
            { fieldPath: "requestedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      linkedParent.idToken
    );
    expect(r.status).toBe(403);
  });

  test("29. Reordering existing active Parent UIDs is denied", async () => {
    const sMulti = await createAnonUser();
    const p1 = await createAnonUser();
    const p2 = await createAnonUser();
    const pNew = await createAnonUser();
    await adminDb.collection("students").doc(sMulti.uid).set({
      studentUid: sMulti.uid,
      fullName: "Multi Student",
      campus: "PUP",
      activeParentUids: [p1.uid, p2.uid],
      activeEmergencyCaseIds: [],
      updatedAt: Timestamp.now(),
    });
    const pairId = `link_${sMulti.uid}_${pNew.uid}`;
    await adminDb.collection("account_links").doc(pairId).set({
      pairId,
      studentUid: sMulti.uid,
      parentUid: pNew.uid,
      status: "pending",
      attemptId: "12345678901234567890123456789012",
      requestedAt: Timestamp.now(),
      expiresAt: Timestamp.fromDate(new Date(Date.now() + 3600000)),
      updatedAt: Timestamp.now(),
    });

    // Student tries reordering [p2.uid, p1.uid, pNew.uid]
    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: { status: str("active") },
          },
          updateMask: { fieldPaths: ["status", "approvedAt", "updatedAt"] },
          updateTransforms: [
            { fieldPath: "approvedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
        {
          update: {
            name: docName(`students/${sMulti.uid}`),
            fields: { activeParentUids: arr([str(p2.uid), str(p1.uid), str(pNew.uid)]) },
          },
          updateMask: { fieldPaths: ["activeParentUids", "updatedAt"] },
          updateTransforms: [
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      sMulti.idToken
    );
    expect(r.status).toBe(403);
  });

  test("30. Duplicate Parent UID append is denied", async () => {
    const sDup = await createAnonUser();
    const p1 = await createAnonUser();
    await adminDb.collection("students").doc(sDup.uid).set({
      studentUid: sDup.uid,
      fullName: "Dup Student",
      campus: "PUP",
      activeParentUids: [p1.uid],
      activeEmergencyCaseIds: [],
      updatedAt: Timestamp.now(),
    });
    const pairId = `link_${sDup.uid}_${p1.uid}`;
    await adminDb.collection("account_links").doc(pairId).set({
      pairId,
      studentUid: sDup.uid,
      parentUid: p1.uid,
      status: "pending",
      attemptId: "12345678901234567890123456789012",
      requestedAt: Timestamp.now(),
      expiresAt: Timestamp.fromDate(new Date(Date.now() + 3600000)),
      updatedAt: Timestamp.now(),
    });

    // Try appending p1 again -> array size increases to 2 but duplicate
    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: { status: str("active") },
          },
          updateMask: { fieldPaths: ["status", "approvedAt", "updatedAt"] },
          updateTransforms: [
            { fieldPath: "approvedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
        {
          update: {
            name: docName(`students/${sDup.uid}`),
            fields: { activeParentUids: arr([str(p1.uid), str(p1.uid)]) },
          },
          updateMask: { fieldPaths: ["activeParentUids", "updatedAt"] },
          updateTransforms: [
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      sDup.idToken
    );
    expect(r.status).toBe(403);
  });

  test("31. Sixth active Parent is denied", async () => {
    const sMax = await createAnonUser();
    const p = await Promise.all([
      createAnonUser(),
      createAnonUser(),
      createAnonUser(),
      createAnonUser(),
      createAnonUser(),
      createAnonUser(),
    ]);
    await adminDb.collection("students").doc(sMax.uid).set({
      studentUid: sMax.uid,
      fullName: "Max Student",
      campus: "PUP",
      activeParentUids: [p[0].uid, p[1].uid, p[2].uid, p[3].uid, p[4].uid],
      activeEmergencyCaseIds: [],
      updatedAt: Timestamp.now(),
    });
    const pairId = `link_${sMax.uid}_${p[5].uid}`;
    await adminDb.collection("account_links").doc(pairId).set({
      pairId,
      studentUid: sMax.uid,
      parentUid: p[5].uid,
      status: "pending",
      attemptId: "12345678901234567890123456789012",
      requestedAt: Timestamp.now(),
      expiresAt: Timestamp.fromDate(new Date(Date.now() + 3600000)),
      updatedAt: Timestamp.now(),
    });

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: { status: str("active") },
          },
          updateMask: { fieldPaths: ["status", "approvedAt", "updatedAt"] },
          updateTransforms: [
            { fieldPath: "approvedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
        {
          update: {
            name: docName(`students/${sMax.uid}`),
            fields: {
              activeParentUids: arr([
                str(p[0].uid),
                str(p[1].uid),
                str(p[2].uid),
                str(p[3].uid),
                str(p[4].uid),
                str(p[5].uid),
              ]),
            },
          },
          updateMask: { fieldPaths: ["activeParentUids", "updatedAt"] },
          updateTransforms: [
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      sMax.idToken
    );
    expect(r.status).toBe(403);
  });

  test("32. QR approval preserves activeEmergencyCaseIds", async () => {
    const sLock = await createAnonUser();
    const pAdd = await createAnonUser();
    const cLock = `case_${runId}_qr_lock`;
    await adminDb.collection("students").doc(sLock.uid).set({
      studentUid: sLock.uid,
      fullName: "Lock QR Student",
      campus: "PUP",
      activeParentUids: [],
      activeEmergencyCaseIds: [cLock],
      updatedAt: Timestamp.now(),
    });
    await adminDb.collection("parents").doc(pAdd.uid).set({
      parentUid: pAdd.uid,
      fullName: "Add Parent",
      updatedAt: Timestamp.now(),
    });
    const pairId = `link_${sLock.uid}_${pAdd.uid}`;
    await adminDb.collection("account_links").doc(pairId).set({
      pairId,
      studentUid: sLock.uid,
      parentUid: pAdd.uid,
      status: "pending",
      attemptId: "12345678901234567890123456789012",
      requestedAt: Timestamp.now(),
      expiresAt: Timestamp.fromDate(new Date(Date.now() + 3600000)),
      updatedAt: Timestamp.now(),
    });

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: {
              pairId: str(pairId),
              studentUid: str(sLock.uid),
              parentUid: str(pAdd.uid),
              status: str("active"),
              attemptId: str("12345678901234567890123456789012"),
              expiresAt: ts(qrExpiryIso),
            },
          },
          updateMask: { fieldPaths: ["status", "approvedAt", "updatedAt"] },
          updateTransforms: [
            { fieldPath: "approvedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
        {
          update: {
            name: docName(`students/${sLock.uid}`),
            fields: { activeParentUids: arr([str(pAdd.uid)]) },
          },
          updateMask: { fieldPaths: ["activeParentUids", "updatedAt"] },
          updateTransforms: [
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      sLock.idToken
    );
    expect(r.status).toBe(200);

    // Verify lock was preserved
    const finalSnap = await adminDb.collection("students").doc(sLock.uid).get();
    expect(finalSnap.data()?.activeEmergencyCaseIds).toEqual([cLock]);
  });

  test("33. Parent cannot create request for nonexistent Student", async () => {
    const fakeStudentUid = `fake_student_${runId}`;
    const pairId = `link_${fakeStudentUid}_${unlinkedParent.uid}`;
    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: {
              pairId: str(pairId),
              studentUid: str(fakeStudentUid),
              parentUid: str(unlinkedParent.uid),
              status: str("pending"),
              attemptId: str("12345678901234567890123456789012"),
              expiresAt: ts(qrExpiryIso),
            },
          },
          updateTransforms: [
            { fieldPath: "requestedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      unlinkedParent.idToken
    );
    expect(r.status).toBe(403);
  });

  test("34. Parent cannot create request when Student already has 5 active Parents", async () => {
    const sFull = await createAnonUser();
    const p = await Promise.all([
      createAnonUser(),
      createAnonUser(),
      createAnonUser(),
      createAnonUser(),
      createAnonUser(),
    ]);
    await adminDb.collection("students").doc(sFull.uid).set({
      studentUid: sFull.uid,
      fullName: "Full Student",
      campus: "PUP",
      activeParentUids: [p[0].uid, p[1].uid, p[2].uid, p[3].uid, p[4].uid],
      activeEmergencyCaseIds: [],
      updatedAt: Timestamp.now(),
    });
    const pairId = `link_${sFull.uid}_${unlinkedParent.uid}`;
    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: {
              pairId: str(pairId),
              studentUid: str(sFull.uid),
              parentUid: str(unlinkedParent.uid),
              status: str("pending"),
              attemptId: str("12345678901234567890123456789012"),
              expiresAt: ts(qrExpiryIso),
            },
          },
          updateTransforms: [
            { fieldPath: "requestedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      unlinkedParent.idToken
    );
    expect(r.status).toBe(403);
  });

  test("35. Parent retry after rejection requires a new attempt ID", async () => {
    const sRetry = await createAnonUser();
    const pRetry = await createAnonUser();
    await adminDb.collection("students").doc(sRetry.uid).set({
      studentUid: sRetry.uid,
      fullName: "Retry Student",
      campus: "PUP",
      activeParentUids: [],
      activeEmergencyCaseIds: [],
      updatedAt: Timestamp.now(),
    });
    await adminDb.collection("parents").doc(pRetry.uid).set({
      parentUid: pRetry.uid,
      fullName: "Retry Parent",
      updatedAt: Timestamp.now(),
    });
    const pairId = `link_${sRetry.uid}_${pRetry.uid}`;
    const oldAttempt = "11111111111111111111111111111111";
    await adminDb.collection("account_links").doc(pairId).set({
      pairId,
      studentUid: sRetry.uid,
      parentUid: pRetry.uid,
      status: "rejected",
      attemptId: oldAttempt,
      requestedAt: Timestamp.now(),
      expiresAt: Timestamp.fromDate(new Date(Date.now() + 3600000)),
      updatedAt: Timestamp.now(),
    });

    // Retry with SAME attemptId -> denied
    const sameAttemptRes = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: {
              pairId: str(pairId),
              studentUid: str(sRetry.uid),
              parentUid: str(pRetry.uid),
              status: str("pending"),
              attemptId: str(oldAttempt),
              expiresAt: ts(qrExpiryIso),
            },
          },
          updateTransforms: [
            { fieldPath: "requestedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      pRetry.idToken
    );
    expect(sameAttemptRes.status).toBe(403);

    // Retry with NEW 32-char attemptId -> succeeds
    const newAttempt = "22222222222222222222222222222222";
    const okRetryRes = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: {
              pairId: str(pairId),
              studentUid: str(sRetry.uid),
              parentUid: str(pRetry.uid),
              status: str("pending"),
              attemptId: str(newAttempt),
              expiresAt: ts(qrExpiryIso),
            },
          },
          updateTransforms: [
            { fieldPath: "requestedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      pRetry.idToken
    );
    expect(okRetryRes.status).toBe(200);
  });

  test("35B. Parent relink retry after unlinking succeeds with fresh attempt ID", async () => {
    const sRelink = await createAnonUser();
    const pRelink = await createAnonUser();
    await adminDb.collection("students").doc(sRelink.uid).set({
      studentUid: sRelink.uid,
      fullName: "Relink Student",
      campus: "PUP",
      activeParentUids: [],
      activeEmergencyCaseIds: [],
      updatedAt: Timestamp.now(),
    });
    await adminDb.collection("parents").doc(pRelink.uid).set({
      parentUid: pRelink.uid,
      fullName: "Relink Parent",
      updatedAt: Timestamp.now(),
    });

    const pairId = `link_${sRelink.uid}_${pRelink.uid}`;
    const oldAttempt = "11111111111111111111111111111111";
    const unlinkedTime = Timestamp.now();

    await adminDb.collection("account_links").doc(pairId).set({
      pairId,
      studentUid: sRelink.uid,
      parentUid: pRelink.uid,
      status: "unlinked",
      attemptId: oldAttempt,
      requestedAt: unlinkedTime,
      expiresAt: Timestamp.fromDate(new Date(Date.now() + 600000)),
      updatedAt: unlinkedTime,
      unlinkedAt: unlinkedTime,
      unlinkedByUid: sRelink.uid,
    });

    // Reusing same attemptId -> denied
    const sameAttemptRes = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: {
              pairId: str(pairId),
              studentUid: str(sRelink.uid),
              parentUid: str(pRelink.uid),
              status: str("pending"),
              attemptId: str(oldAttempt),
              expiresAt: ts(qrExpiryIso),
              unlinkedAt: ts(unlinkedTime.toDate().toISOString()),
              unlinkedByUid: str(sRelink.uid),
            },
          },
          updateTransforms: [
            { fieldPath: "requestedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      pRelink.idToken
    );
    expect(sameAttemptRes.status).toBe(403);

    // Another parent attempting relink -> denied
    const otherParent = await createAnonUser();
    const wrongParentRes = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: {
              pairId: str(pairId),
              studentUid: str(sRelink.uid),
              parentUid: str(pRelink.uid),
              status: str("pending"),
              attemptId: str("33333333333333333333333333333333"),
              expiresAt: ts(qrExpiryIso),
              unlinkedAt: ts(unlinkedTime.toDate().toISOString()),
              unlinkedByUid: str(sRelink.uid),
            },
          },
          updateTransforms: [
            { fieldPath: "requestedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      otherParent.idToken
    );
    expect(wrongParentRes.status).toBe(403);

    // Relink with expiry > 10 minutes -> denied
    const farExpRes = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: {
              pairId: str(pairId),
              studentUid: str(sRelink.uid),
              parentUid: str(pRelink.uid),
              status: str("pending"),
              attemptId: str("44444444444444444444444444444444"),
              expiresAt: ts(tooFarFutureIso),
              unlinkedAt: ts(unlinkedTime.toDate().toISOString()),
              unlinkedByUid: str(sRelink.uid),
            },
          },
          updateTransforms: [
            { fieldPath: "requestedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      pRelink.idToken
    );
    expect(farExpRes.status).toBe(403);

    // Modifying unlinkedAt during relink -> denied
    const modUnlinkedAtRes = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: {
              pairId: str(pairId),
              studentUid: str(sRelink.uid),
              parentUid: str(pRelink.uid),
              status: str("pending"),
              attemptId: str("55555555555555555555555555555555"),
              expiresAt: ts(qrExpiryIso),
              unlinkedAt: ts(new Date().toISOString()),
              unlinkedByUid: str(sRelink.uid),
            },
          },
          updateTransforms: [
            { fieldPath: "requestedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      pRelink.idToken
    );
    expect(modUnlinkedAtRes.status).toBe(403);

    // Modifying unlinkedByUid during relink -> denied
    const modUnlinkedByRes = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: {
              pairId: str(pairId),
              studentUid: str(sRelink.uid),
              parentUid: str(pRelink.uid),
              status: str("pending"),
              attemptId: str("66666666666666666666666666666666"),
              expiresAt: ts(qrExpiryIso),
              unlinkedAt: ts(unlinkedTime.toDate().toISOString()),
              unlinkedByUid: str(pRelink.uid),
            },
          },
          updateTransforms: [
            { fieldPath: "requestedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      pRelink.idToken
    );
    expect(modUnlinkedByRes.status).toBe(403);

    // Modifying parentFullName metadata during relink -> denied
    const modMetadataRes = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: {
              pairId: str(pairId),
              studentUid: str(sRelink.uid),
              parentUid: str(pRelink.uid),
              status: str("pending"),
              attemptId: str("77777777777777777777777777777777"),
              expiresAt: ts(qrExpiryIso),
              unlinkedAt: ts(unlinkedTime.toDate().toISOString()),
              unlinkedByUid: str(sRelink.uid),
              parentFullName: str("Forged Parent Name"),
            },
          },
          updateTransforms: [
            { fieldPath: "requestedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      pRelink.idToken
    );
    expect(modMetadataRes.status).toBe(403);

    // Relink with fresh attemptId -> succeeds
    const newAttempt = "22222222222222222222222222222222";
    const okRelinkRes = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: {
              pairId: str(pairId),
              studentUid: str(sRelink.uid),
              parentUid: str(pRelink.uid),
              status: str("pending"),
              attemptId: str(newAttempt),
              expiresAt: ts(qrExpiryIso),
              unlinkedAt: ts(unlinkedTime.toDate().toISOString()),
              unlinkedByUid: str(sRelink.uid),
            },
          },
          updateTransforms: [
            { fieldPath: "requestedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      pRelink.idToken
    );
    expect(okRelinkRes.status).toBe(200);

    // Student approves newly relinked pending request -> succeeds
    const approveRes = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: {
              status: str("active"),
            },
          },
          updateMask: { fieldPaths: ["status", "approvedAt", "updatedAt"] },
          updateTransforms: [
            { fieldPath: "approvedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
        {
          update: {
            name: docName(`students/${sRelink.uid}`),
            fields: {
              activeParentUids: arr([str(pRelink.uid)]),
            },
          },
          updateMask: { fieldPaths: ["activeParentUids", "updatedAt"] },
          updateTransforms: [
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      sRelink.idToken
    );
    expect(approveRes.status).toBe(200);
  });

  test("36. Duplicate emergency case ID append is denied", async () => {
    const sDupLock = await createAnonUser();
    const cId = `case_${runId}_dup_lock`;
    await adminDb.collection("students").doc(sDupLock.uid).set({
      studentUid: sDupLock.uid,
      fullName: "Dup Lock Student",
      campus: "PUP",
      activeParentUids: [],
      activeEmergencyCaseIds: [cId],
      updatedAt: Timestamp.now(),
    });
    await adminDb.collection("emergency_cases").doc(cId).set({
      eventId: cId,
      studentUid: sDupLock.uid,
      emergencyType: "SOS",
      status: "new",
    });
    await adminDb.collection("emergency_events").doc(cId).set({
      userId: sDupLock.uid,
      emergencyType: "SOS",
      status: "active",
    });

    // Student tries appending cId AGAIN (duplicate lock) -> denied
    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`students/${sDupLock.uid}`),
            fields: { activeEmergencyCaseIds: arr([str(cId), str(cId)]) },
          },
          updateMask: { fieldPaths: ["activeEmergencyCaseIds"] },
          updateTransforms: [
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      sDupLock.idToken
    );
    expect(r.status).toBe(403);
  });

  test("37. Last Parent cannot be unlinked while pendingEmergencyEventIds is non-empty", async () => {
    const sPendingEmg = await createAnonUser();
    const pPendingEmg = await createAnonUser();
    const eId = `evt_${runId}_pending_emg`;
    await adminDb.collection("students").doc(sPendingEmg.uid).set({
      studentUid: sPendingEmg.uid,
      fullName: "Pending Event Student",
      campus: "PUP",
      activeParentUids: [pPendingEmg.uid],
      activeEmergencyCaseIds: [],
      pendingEmergencyEventIds: [eId],
      updatedAt: Timestamp.now(),
    });
    const pairId = `link_${sPendingEmg.uid}_${pPendingEmg.uid}`;
    await adminDb.collection("account_links").doc(pairId).set({
      pairId,
      studentUid: sPendingEmg.uid,
      parentUid: pPendingEmg.uid,
      status: "active",
      attemptId: "12345678901234567890123456789012",
      requestedAt: Timestamp.now(),
      expiresAt: Timestamp.fromDate(new Date(Date.now() + 600000)),
      updatedAt: Timestamp.now(),
    });

    const badUnlinkRes = await fsCommit(
      [
        {
          update: {
            name: docName(`account_links/${pairId}`),
            fields: {
              status: str("unlinked"),
              unlinkedByUid: str(sPendingEmg.uid),
            },
          },
          updateMask: { fieldPaths: ["status", "unlinkedAt", "unlinkedByUid", "updatedAt"] },
          updateTransforms: [
            { fieldPath: "unlinkedAt", setToServerValue: "REQUEST_TIME" },
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
        {
          update: {
            name: docName(`students/${sPendingEmg.uid}`),
            fields: { activeParentUids: arr([]) },
          },
          updateMask: { fieldPaths: ["activeParentUids", "updatedAt"] },
          updateTransforms: [
            { fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      ],
      sPendingEmg.idToken
    );
    expect(badUnlinkRes.status).toBe(403);
  });

  test("38. Simultaneous emergency event creation reuses unresolved case without creating duplicate cases", async () => {
    const sConcurrent = await createAnonUser();
    await adminDb.collection("students").doc(sConcurrent.uid).set({
      studentUid: sConcurrent.uid,
      fullName: "Concurrent Student",
      campus: "PUP",
      activeParentUids: [],
      activeEmergencyCaseIds: [],
      pendingEmergencyEventIds: [],
      updatedAt: Timestamp.now(),
    });

    const evtId1 = `evt_${runId}_conc_1`;
    const evtId2 = `evt_${runId}_conc_2`;

    await Promise.all([
      adminDb.runTransaction(async (tx) => {
        const studentSnap = await tx.get(adminDb.collection("students").doc(sConcurrent.uid));
        const activeIds = studentSnap.data()?.activeEmergencyCaseIds || [];
        const activeUnresolved = activeIds.length > 0 ? activeIds[0] : null;

        tx.set(adminDb.collection("emergency_events").doc(evtId1), {
          userId: sConcurrent.uid,
          emergencyType: "SOS",
          triggeredAt: Timestamp.now(),
          status: "active",
        });

        if (activeUnresolved) {
          tx.update(adminDb.collection("emergency_cases").doc(activeUnresolved), {
            updatedAt: Timestamp.now(),
            lastRepeatedAt: Timestamp.now(),
            lastEventId: evtId1,
            repeatCount: 2,
          });
        } else {
          tx.set(adminDb.collection("emergency_cases").doc(evtId1), {
            eventId: evtId1,
            caseId: evtId1,
            studentUid: sConcurrent.uid,
            emergencyType: "SOS",
            status: "new",
            createdAt: Timestamp.now(),
            updatedAt: Timestamp.now(),
            repeatCount: 1,
            lastEventId: evtId1,
          });
          tx.set(adminDb.collection("students").doc(sConcurrent.uid), {
            activeEmergencyCaseIds: [evtId1],
            updatedAt: Timestamp.now(),
          }, { merge: true });
        }
      }),
      adminDb.runTransaction(async (tx) => {
        const studentSnap = await tx.get(adminDb.collection("students").doc(sConcurrent.uid));
        const activeIds = studentSnap.data()?.activeEmergencyCaseIds || [];
        const activeUnresolved = activeIds.length > 0 ? activeIds[0] : null;

        tx.set(adminDb.collection("emergency_events").doc(evtId2), {
          userId: sConcurrent.uid,
          emergencyType: "SOS",
          triggeredAt: Timestamp.now(),
          status: "active",
        });

        if (activeUnresolved) {
          tx.update(adminDb.collection("emergency_cases").doc(activeUnresolved), {
            updatedAt: Timestamp.now(),
            lastRepeatedAt: Timestamp.now(),
            lastEventId: evtId2,
            repeatCount: 2,
          });
        } else {
          tx.set(adminDb.collection("emergency_cases").doc(evtId2), {
            eventId: evtId2,
            caseId: evtId2,
            studentUid: sConcurrent.uid,
            emergencyType: "SOS",
            status: "new",
            createdAt: Timestamp.now(),
            updatedAt: Timestamp.now(),
            repeatCount: 1,
            lastEventId: evtId2,
          });
          tx.set(adminDb.collection("students").doc(sConcurrent.uid), {
            activeEmergencyCaseIds: [evtId2],
            updatedAt: Timestamp.now(),
          }, { merge: true });
        }
      }),
    ]);

    const studentFinal = await adminDb.collection("students").doc(sConcurrent.uid).get();
    const activeCaseIds = studentFinal.data()?.activeEmergencyCaseIds || [];
    expect(activeCaseIds.length).toBe(1);

    const e1Snap = await adminDb.collection("emergency_events").doc(evtId1).get();
    const e2Snap = await adminDb.collection("emergency_events").doc(evtId2).get();
    expect(e1Snap.exists).toBe(true);
    expect(e2Snap.exists).toBe(true);

    const caseSnap = await adminDb.collection("emergency_cases").doc(activeCaseIds[0]).get();
    expect(caseSnap.data()?.repeatCount).toBe(2);
  });

  test("38A. First-time SOS creation succeeds via atomic transaction (PASS 200)", async () => {
    const sFirst = await createAnonUser();
    const evtId = `evt_${runId}_38a`;
    await adminDb.collection("students").doc(sFirst.uid).set({
      studentUid: sFirst.uid,
      fullName: "First SOS Student",
      campus: "PUP",
      activeParentUids: [],
      activeEmergencyCaseIds: [],
      updatedAt: Timestamp.now(),
    });

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_events/${evtId}`),
            fields: {
              userId: str(sFirst.uid),
              tripId: str("trip_38a"),
              emergencyType: str("SOS"),
              status: str("active"),
              triggeredAt: ts(nowIso),
            },
          },
        },
        {
          update: {
            name: docName(`emergency_cases/${evtId}`),
            fields: {
              eventId: str(evtId),
              caseId: str(evtId),
              studentUid: str(sFirst.uid),
              tripId: str("trip_38a"),
              emergencyType: str("SOS"),
              status: str("new"),
              repeatCount: { integerValue: "1" },
              lastEventId: str(evtId),
              triggeredAt: ts(nowIso),
              createdAt: ts(nowIso),
              updatedAt: ts(nowIso),
            },
          },
        },
        {
          update: {
            name: docName(`students/${sFirst.uid}`),
            fields: {
              activeEmergencyCaseIds: arr([str(evtId)]),
              activeParentUids: arr([]),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["activeEmergencyCaseIds", "activeParentUids", "updatedAt"] },
        },
      ],
      sFirst.idToken
    );
    expect(r.status).toBe(200);
  });

  test("38A_linkedParent. First-time SOS creation for LINKED Student (with activeParentUids = ['p1']) succeeds via atomic transaction (PASS 200)", async () => {
    const sLinked = await createAnonUser();
    const evtId = `evt_${runId}_38a_linked`;
    const parentUid = `parent_${runId}_linked_p1`;

    await adminDb.collection("students").doc(sLinked.uid).set({
      studentUid: sLinked.uid,
      fullName: "Linked SOS Student",
      campus: "PUP",
      activeParentUids: [parentUid],
      activeEmergencyCaseIds: [],
      updatedAt: Timestamp.now(),
    });

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_events/${evtId}`),
            fields: {
              userId: str(sLinked.uid),
              tripId: str("trip_38a_linked"),
              emergencyType: str("SOS"),
              status: str("active"),
              triggeredAt: ts(nowIso),
            },
          },
        },
        {
          update: {
            name: docName(`emergency_cases/${evtId}`),
            fields: {
              eventId: str(evtId),
              caseId: str(evtId),
              studentUid: str(sLinked.uid),
              tripId: str("trip_38a_linked"),
              emergencyType: str("SOS"),
              status: str("new"),
              repeatCount: { integerValue: "1" },
              lastEventId: str(evtId),
              triggeredAt: ts(nowIso),
              createdAt: ts(nowIso),
              updatedAt: ts(nowIso),
            },
          },
        },
        {
          update: {
            name: docName(`students/${sLinked.uid}`),
            fields: {
              activeEmergencyCaseIds: arr([str(evtId)]),
              activeParentUids: arr([str(parentUid)]),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["activeEmergencyCaseIds", "activeParentUids", "updatedAt"] },
        },
      ],
      sLinked.idToken
    );
    expect(r.status).toBe(200);
  });

  test("38B. Repeat SOS on existing unresolved case succeeds via atomic transaction (PASS 200)", async () => {
    const sRepeat = await createAnonUser();
    const initialCaseId = `case_${runId}_38b_init`;
    const repeatEvtId = `evt_${runId}_38b_repeat`;

    await adminDb.collection("students").doc(sRepeat.uid).set({
      studentUid: sRepeat.uid,
      fullName: "Repeat SOS Student",
      campus: "PUP",
      activeParentUids: [],
      activeEmergencyCaseIds: [initialCaseId],
      updatedAt: Timestamp.now(),
    });
    await adminDb.collection("emergency_cases").doc(initialCaseId).set({
      eventId: initialCaseId,
      caseId: initialCaseId,
      studentUid: sRepeat.uid,
      tripId: "trip_38b",
      emergencyType: "SOS",
      status: "new",
      repeatCount: 1,
      lastEventId: initialCaseId,
      triggeredAt: Timestamp.now(),
      createdAt: Timestamp.now(),
      updatedAt: Timestamp.now(),
    });

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_events/${repeatEvtId}`),
            fields: {
              userId: str(sRepeat.uid),
              tripId: str("trip_38b"),
              emergencyType: str("SOS"),
              status: str("active"),
              triggeredAt: ts(nowIso),
            },
          },
        },
        {
          update: {
            name: docName(`emergency_cases/${initialCaseId}`),
            fields: {
              repeatCount: { integerValue: "2" },
              lastEventId: str(repeatEvtId),
              lastRepeatedAt: ts(nowIso),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["updatedAt", "lastRepeatedAt", "repeatCount", "lastEventId"] },
        },
        {
          update: {
            name: docName(`students/${sRepeat.uid}`),
            fields: {
              activeEmergencyCaseIds: arr([str(initialCaseId)]),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["activeEmergencyCaseIds", "updatedAt"] },
        },
      ],
      sRepeat.idToken
    );
    expect(r.status).toBe(200);
  });

  test("38B_index2. Repeat SOS with active unresolved case at index 2 succeeds via atomic transaction (PASS 200)", async () => {
    const sRepeat2 = await createAnonUser();
    const caseId0 = `case_${runId}_38b_idx2_c0`;
    const caseId1 = `case_${runId}_38b_idx2_c1`;
    const targetCaseId = `case_${runId}_38b_idx2_target`;
    const repeatEvtId = `evt_${runId}_38b_idx2_repeat`;

    await adminDb.collection("students").doc(sRepeat2.uid).set({
      studentUid: sRepeat2.uid,
      fullName: "Index 2 Repeat Student",
      campus: "PUP",
      activeParentUids: [],
      activeEmergencyCaseIds: [caseId0, caseId1, targetCaseId],
      updatedAt: Timestamp.now(),
    });
    await adminDb.collection("emergency_cases").doc(targetCaseId).set({
      eventId: targetCaseId,
      caseId: targetCaseId,
      studentUid: sRepeat2.uid,
      tripId: "trip_38b_idx2",
      emergencyType: "SOS",
      status: "new",
      repeatCount: 1,
      lastEventId: targetCaseId,
      triggeredAt: Timestamp.now(),
      createdAt: Timestamp.now(),
      updatedAt: Timestamp.now(),
    });

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_events/${repeatEvtId}`),
            fields: {
              userId: str(sRepeat2.uid),
              tripId: str("trip_38b_idx2"),
              emergencyType: str("SOS"),
              status: str("active"),
              triggeredAt: ts(nowIso),
            },
          },
        },
        {
          update: {
            name: docName(`emergency_cases/${targetCaseId}`),
            fields: {
              repeatCount: { integerValue: "2" },
              lastEventId: str(repeatEvtId),
              lastRepeatedAt: ts(nowIso),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["updatedAt", "lastRepeatedAt", "repeatCount", "lastEventId"] },
        },
        {
          update: {
            name: docName(`students/${sRepeat2.uid}`),
            fields: {
              activeEmergencyCaseIds: arr([str(caseId0), str(caseId1), str(targetCaseId)]),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["activeEmergencyCaseIds", "updatedAt"] },
        },
      ],
      sRepeat2.idToken
    );
    expect(r.status).toBe(200);
  });

  test("38B_index3. Repeat SOS with active unresolved case at index 3 succeeds via atomic transaction (PASS 200)", async () => {
    const sRepeat3 = await createAnonUser();
    const caseId0 = `case_${runId}_38b_idx3_c0`;
    const caseId1 = `case_${runId}_38b_idx3_c1`;
    const caseId2 = `case_${runId}_38b_idx3_c2`;
    const targetCaseId = `case_${runId}_38b_idx3_target`;
    const repeatEvtId = `evt_${runId}_38b_idx3_repeat`;

    await adminDb.collection("students").doc(sRepeat3.uid).set({
      studentUid: sRepeat3.uid,
      fullName: "Index 3 Repeat Student",
      campus: "PUP",
      activeParentUids: [],
      activeEmergencyCaseIds: [caseId0, caseId1, caseId2, targetCaseId],
      updatedAt: Timestamp.now(),
    });
    await adminDb.collection("emergency_cases").doc(targetCaseId).set({
      eventId: targetCaseId,
      caseId: targetCaseId,
      studentUid: sRepeat3.uid,
      tripId: "trip_38b_idx3",
      emergencyType: "SOS",
      status: "new",
      repeatCount: 1,
      lastEventId: targetCaseId,
      triggeredAt: Timestamp.now(),
      createdAt: Timestamp.now(),
      updatedAt: Timestamp.now(),
    });

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_events/${repeatEvtId}`),
            fields: {
              userId: str(sRepeat3.uid),
              tripId: str("trip_38b_idx3"),
              emergencyType: str("SOS"),
              status: str("active"),
              triggeredAt: ts(nowIso),
            },
          },
        },
        {
          update: {
            name: docName(`emergency_cases/${targetCaseId}`),
            fields: {
              repeatCount: { integerValue: "2" },
              lastEventId: str(repeatEvtId),
              lastRepeatedAt: ts(nowIso),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["updatedAt", "lastRepeatedAt", "repeatCount", "lastEventId"] },
        },
        {
          update: {
            name: docName(`students/${sRepeat3.uid}`),
            fields: {
              activeEmergencyCaseIds: arr([str(caseId0), str(caseId1), str(caseId2), str(targetCaseId)]),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["activeEmergencyCaseIds", "updatedAt"] },
        },
      ],
      sRepeat3.idToken
    );
    expect(r.status).toBe(200);
  });

  test("38B_index4. Repeat SOS with active unresolved case at index 4 succeeds via atomic transaction (PASS 200)", async () => {
    const sRepeat4 = await createAnonUser();
    const caseId0 = `case_${runId}_38b_idx4_c0`;
    const caseId1 = `case_${runId}_38b_idx4_c1`;
    const caseId2 = `case_${runId}_38b_idx4_c2`;
    const caseId3 = `case_${runId}_38b_idx4_c3`;
    const targetCaseId = `case_${runId}_38b_idx4_target`;
    const repeatEvtId = `evt_${runId}_38b_idx4_repeat`;

    for (const cId of [caseId0, caseId1, caseId2, caseId3]) {
      await adminDb.collection("emergency_cases").doc(cId).set({
        eventId: cId,
        caseId: cId,
        studentUid: sRepeat4.uid,
        tripId: "trip_other",
        emergencyType: "SOS",
        status: "new",
        repeatCount: 1,
        lastEventId: cId,
        triggeredAt: Timestamp.now(),
        createdAt: Timestamp.now(),
        updatedAt: Timestamp.now(),
      });
    }

    await adminDb.collection("students").doc(sRepeat4.uid).set({
      studentUid: sRepeat4.uid,
      fullName: "Index 4 Repeat Student",
      campus: "PUP",
      activeParentUids: [],
      activeEmergencyCaseIds: [caseId0, caseId1, caseId2, caseId3, targetCaseId],
      updatedAt: Timestamp.now(),
    });
    await adminDb.collection("emergency_cases").doc(targetCaseId).set({
      eventId: targetCaseId,
      caseId: targetCaseId,
      studentUid: sRepeat4.uid,
      tripId: "trip_38b_idx4",
      emergencyType: "SOS",
      status: "new",
      repeatCount: 1,
      lastEventId: targetCaseId,
      triggeredAt: Timestamp.now(),
      createdAt: Timestamp.now(),
      updatedAt: Timestamp.now(),
    });

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_events/${repeatEvtId}`),
            fields: {
              userId: str(sRepeat4.uid),
              tripId: str("trip_38b_idx4"),
              emergencyType: str("SOS"),
              status: str("active"),
              triggeredAt: ts(nowIso),
            },
          },
        },
        {
          update: {
            name: docName(`emergency_cases/${targetCaseId}`),
            fields: {
              repeatCount: { integerValue: "2" },
              lastEventId: str(repeatEvtId),
              lastRepeatedAt: ts(nowIso),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["updatedAt", "lastRepeatedAt", "repeatCount", "lastEventId"] },
        },
        {
          update: {
            name: docName(`students/${sRepeat4.uid}`),
            fields: {
              studentUid: str(sRepeat4.uid),
              activeParentUids: arr([]),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["studentUid", "activeParentUids", "updatedAt"] },
        },
      ],
      sRepeat4.idToken
    );
    expect(r.status).toBe(200);
  });

  test("38B_index5. Repeat SOS with active unresolved case at index 5 succeeds via atomic transaction (PASS 200)", async () => {
    const sRepeat5 = await createAnonUser();
    const caseIds = Array.from({ length: 5 }, (_, i) => `case_${runId}_38b_idx5_c${i}`);
    const targetCaseId = `case_${runId}_38b_idx5_target`;
    const repeatEvtId = `evt_${runId}_38b_idx5_repeat`;

    for (const cId of caseIds) {
      await adminDb.collection("emergency_cases").doc(cId).set({
        eventId: cId,
        caseId: cId,
        studentUid: sRepeat5.uid,
        tripId: "trip_other",
        emergencyType: "SOS",
        status: "new",
        repeatCount: 1,
        lastEventId: cId,
        triggeredAt: Timestamp.now(),
        createdAt: Timestamp.now(),
        updatedAt: Timestamp.now(),
      });
    }

    await adminDb.collection("students").doc(sRepeat5.uid).set({
      studentUid: sRepeat5.uid,
      fullName: "Index 5 Repeat Student",
      campus: "PUP",
      activeParentUids: [],
      activeEmergencyCaseIds: [...caseIds, targetCaseId],
      updatedAt: Timestamp.now(),
    });
    await adminDb.collection("emergency_cases").doc(targetCaseId).set({
      eventId: targetCaseId,
      caseId: targetCaseId,
      studentUid: sRepeat5.uid,
      tripId: "trip_38b_idx5",
      emergencyType: "SOS",
      status: "new",
      repeatCount: 1,
      lastEventId: targetCaseId,
      triggeredAt: Timestamp.now(),
      createdAt: Timestamp.now(),
      updatedAt: Timestamp.now(),
    });

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_events/${repeatEvtId}`),
            fields: {
              userId: str(sRepeat5.uid),
              tripId: str("trip_38b_idx5"),
              emergencyType: str("SOS"),
              status: str("active"),
              triggeredAt: ts(nowIso),
              caseId: str(targetCaseId),
            },
          },
        },
        {
          update: {
            name: docName(`emergency_cases/${targetCaseId}`),
            fields: {
              repeatCount: { integerValue: "2" },
              lastEventId: str(repeatEvtId),
              lastRepeatedAt: ts(nowIso),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["updatedAt", "lastRepeatedAt", "repeatCount", "lastEventId"] },
        },
        {
          update: {
            name: docName(`students/${sRepeat5.uid}`),
            fields: {
              studentUid: str(sRepeat5.uid),
              activeParentUids: arr([]),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["studentUid", "activeParentUids", "updatedAt"] },
        },
      ],
      sRepeat5.idToken
    );
    expect(r.status).toBe(200);
  });

  test("38B_index9. Repeat SOS with active unresolved case at index 9 succeeds via atomic transaction (PASS 200)", async () => {
    const sRepeat9 = await createAnonUser();
    const caseIds = Array.from({ length: 9 }, (_, i) => `case_${runId}_38b_idx9_c${i}`);
    const targetCaseId = `case_${runId}_38b_idx9_target`;
    const repeatEvtId = `evt_${runId}_38b_idx9_repeat`;

    for (const cId of caseIds) {
      await adminDb.collection("emergency_cases").doc(cId).set({
        eventId: cId,
        caseId: cId,
        studentUid: sRepeat9.uid,
        tripId: "trip_other",
        emergencyType: "SOS",
        status: "new",
        repeatCount: 1,
        lastEventId: cId,
        triggeredAt: Timestamp.now(),
        createdAt: Timestamp.now(),
        updatedAt: Timestamp.now(),
      });
    }

    await adminDb.collection("students").doc(sRepeat9.uid).set({
      studentUid: sRepeat9.uid,
      fullName: "Index 9 Repeat Student",
      campus: "PUP",
      activeParentUids: [],
      activeEmergencyCaseIds: [...caseIds, targetCaseId],
      updatedAt: Timestamp.now(),
    });
    await adminDb.collection("emergency_cases").doc(targetCaseId).set({
      eventId: targetCaseId,
      caseId: targetCaseId,
      studentUid: sRepeat9.uid,
      tripId: "trip_38b_idx9",
      emergencyType: "SOS",
      status: "new",
      repeatCount: 1,
      lastEventId: targetCaseId,
      triggeredAt: Timestamp.now(),
      createdAt: Timestamp.now(),
      updatedAt: Timestamp.now(),
    });

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_events/${repeatEvtId}`),
            fields: {
              userId: str(sRepeat9.uid),
              tripId: str("trip_38b_idx9"),
              emergencyType: str("SOS"),
              status: str("active"),
              triggeredAt: ts(nowIso),
              caseId: str(targetCaseId),
            },
          },
        },
        {
          update: {
            name: docName(`emergency_cases/${targetCaseId}`),
            fields: {
              repeatCount: { integerValue: "2" },
              lastEventId: str(repeatEvtId),
              lastRepeatedAt: ts(nowIso),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["updatedAt", "lastRepeatedAt", "repeatCount", "lastEventId"] },
        },
        {
          update: {
            name: docName(`students/${sRepeat9.uid}`),
            fields: {
              studentUid: str(sRepeat9.uid),
              activeParentUids: arr([]),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["studentUid", "activeParentUids", "updatedAt"] },
        },
      ],
      sRepeat9.idToken
    );
    expect(r.status).toBe(200);
  });

  test("38C. Repeat SOS with case belonging to another Student is denied (DENY 403)", async () => {
    const sOwner = await createAnonUser();
    const sAttacker = await createAnonUser();
    const caseId = `case_${runId}_38c_other`;
    const repeatEvtId = `evt_${runId}_38c_attack`;

    await adminDb.collection("students").doc(sOwner.uid).set({
      studentUid: sOwner.uid,
      fullName: "Owner Student",
      campus: "PUP",
      activeParentUids: [],
      activeEmergencyCaseIds: [caseId],
      updatedAt: Timestamp.now(),
    });
    await adminDb.collection("emergency_cases").doc(caseId).set({
      eventId: caseId,
      caseId: caseId,
      studentUid: sOwner.uid,
      tripId: "trip_38c",
      emergencyType: "SOS",
      status: "new",
      repeatCount: 1,
      lastEventId: caseId,
      triggeredAt: Timestamp.now(),
      createdAt: Timestamp.now(),
      updatedAt: Timestamp.now(),
    });

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_events/${repeatEvtId}`),
            fields: {
              userId: str(sAttacker.uid),
              tripId: str("trip_38c"),
              emergencyType: str("SOS"),
              status: str("active"),
              triggeredAt: ts(nowIso),
            },
          },
        },
        {
          update: {
            name: docName(`emergency_cases/${caseId}`),
            fields: {
              repeatCount: { integerValue: "2" },
              lastEventId: str(repeatEvtId),
              lastRepeatedAt: ts(nowIso),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["updatedAt", "lastRepeatedAt", "repeatCount", "lastEventId"] },
        },
      ],
      sAttacker.idToken
    );
    expect(r.status).toBe(403);
  });

  test("38D. Repeat SOS against a resolved case is denied (DENY 403)", async () => {
    const sRes = await createAnonUser();
    const caseId = `case_${runId}_38d_resolved`;
    const repeatEvtId = `evt_${runId}_38d_repeat`;

    await adminDb.collection("students").doc(sRes.uid).set({
      studentUid: sRes.uid,
      fullName: "Resolved Student",
      campus: "PUP",
      activeParentUids: [],
      activeEmergencyCaseIds: [caseId],
      updatedAt: Timestamp.now(),
    });
    await adminDb.collection("emergency_cases").doc(caseId).set({
      eventId: caseId,
      caseId: caseId,
      studentUid: sRes.uid,
      tripId: "trip_38d",
      emergencyType: "SOS",
      status: "resolved",
      repeatCount: 1,
      lastEventId: caseId,
      triggeredAt: Timestamp.now(),
      createdAt: Timestamp.now(),
      updatedAt: Timestamp.now(),
    });

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_events/${repeatEvtId}`),
            fields: {
              userId: str(sRes.uid),
              tripId: str("trip_38d"),
              emergencyType: str("SOS"),
              status: str("active"),
              triggeredAt: ts(nowIso),
            },
          },
        },
        {
          update: {
            name: docName(`emergency_cases/${caseId}`),
            fields: {
              repeatCount: { integerValue: "2" },
              lastEventId: str(repeatEvtId),
              lastRepeatedAt: ts(nowIso),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["updatedAt", "lastRepeatedAt", "repeatCount", "lastEventId"] },
        },
      ],
      sRes.idToken
    );
    expect(r.status).toBe(403);
  });

  test("38E. Repeat SOS with mismatched trip ID is denied (DENY 403)", async () => {
    const sMis = await createAnonUser();
    const caseId = `case_${runId}_38e_trip_mis`;
    const repeatEvtId = `evt_${runId}_38e_repeat`;

    await adminDb.collection("students").doc(sMis.uid).set({
      studentUid: sMis.uid,
      fullName: "Mismatch Trip Student",
      campus: "PUP",
      activeParentUids: [],
      activeEmergencyCaseIds: [caseId],
      updatedAt: Timestamp.now(),
    });
    await adminDb.collection("emergency_cases").doc(caseId).set({
      eventId: caseId,
      caseId: caseId,
      studentUid: sMis.uid,
      tripId: "trip_correct_alpha",
      emergencyType: "SOS",
      status: "new",
      repeatCount: 1,
      lastEventId: caseId,
      triggeredAt: Timestamp.now(),
      createdAt: Timestamp.now(),
      updatedAt: Timestamp.now(),
    });

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_events/${repeatEvtId}`),
            fields: {
              userId: str(sMis.uid),
              tripId: str("trip_WRONG_beta"),
              emergencyType: str("SOS"),
              status: str("active"),
              triggeredAt: ts(nowIso),
            },
          },
        },
        {
          update: {
            name: docName(`emergency_cases/${caseId}`),
            fields: {
              repeatCount: { integerValue: "2" },
              lastEventId: str(repeatEvtId),
              lastRepeatedAt: ts(nowIso),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["updatedAt", "lastRepeatedAt", "repeatCount", "lastEventId"] },
        },
      ],
      sMis.idToken
    );
    expect(r.status).toBe(403);
  });

  test("38F. Repeat SOS with mismatched emergency type is denied (DENY 403)", async () => {
    const sTypeMis = await createAnonUser();
    const caseId = `case_${runId}_38f_type_mis`;
    const repeatEvtId = `evt_${runId}_38f_repeat`;

    await adminDb.collection("students").doc(sTypeMis.uid).set({
      studentUid: sTypeMis.uid,
      fullName: "Mismatch Type Student",
      campus: "PUP",
      activeParentUids: [],
      activeEmergencyCaseIds: [caseId],
      updatedAt: Timestamp.now(),
    });
    await adminDb.collection("emergency_cases").doc(caseId).set({
      eventId: caseId,
      caseId: caseId,
      studentUid: sTypeMis.uid,
      tripId: "trip_38f",
      emergencyType: "SOS",
      status: "new",
      repeatCount: 1,
      lastEventId: caseId,
      triggeredAt: Timestamp.now(),
      createdAt: Timestamp.now(),
      updatedAt: Timestamp.now(),
    });

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_events/${repeatEvtId}`),
            fields: {
              userId: str(sTypeMis.uid),
              tripId: str("trip_38f"),
              emergencyType: str("TIMEOUT_ESCALATION"),
              status: str("active"),
              triggeredAt: ts(nowIso),
            },
          },
        },
        {
          update: {
            name: docName(`emergency_cases/${caseId}`),
            fields: {
              repeatCount: { integerValue: "2" },
              lastEventId: str(repeatEvtId),
              lastRepeatedAt: ts(nowIso),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["updatedAt", "lastRepeatedAt", "repeatCount", "lastEventId"] },
        },
      ],
      sTypeMis.idToken
    );
    expect(r.status).toBe(403);
  });

  test("38G. Repeat SOS with incorrect lastEventId is denied (DENY 403)", async () => {
    const sBadLast = await createAnonUser();
    const caseId = `case_${runId}_38g_bad_last`;
    const repeatEvtId = `evt_${runId}_38g_repeat`;

    await adminDb.collection("students").doc(sBadLast.uid).set({
      studentUid: sBadLast.uid,
      fullName: "Bad Last Event Student",
      campus: "PUP",
      activeParentUids: [],
      activeEmergencyCaseIds: [caseId],
      updatedAt: Timestamp.now(),
    });
    await adminDb.collection("emergency_cases").doc(caseId).set({
      eventId: caseId,
      caseId: caseId,
      studentUid: sBadLast.uid,
      tripId: "trip_38g",
      emergencyType: "SOS",
      status: "new",
      repeatCount: 1,
      lastEventId: caseId,
      triggeredAt: Timestamp.now(),
      createdAt: Timestamp.now(),
      updatedAt: Timestamp.now(),
    });

    const r = await fsCommit(
      [
        {
          update: {
            name: docName(`emergency_events/${repeatEvtId}`),
            fields: {
              userId: str(sBadLast.uid),
              tripId: str("trip_38g"),
              emergencyType: str("SOS"),
              status: str("active"),
              triggeredAt: ts(nowIso),
            },
          },
        },
        {
          update: {
            name: docName(`emergency_cases/${caseId}`),
            fields: {
              repeatCount: { integerValue: "2" },
              lastEventId: str("evt_WRONG_LAST_EVENT_ID"),
              lastRepeatedAt: ts(nowIso),
              updatedAt: ts(nowIso),
            },
          },
          updateMask: { fieldPaths: ["updatedAt", "lastRepeatedAt", "repeatCount", "lastEventId"] },
        },
      ],
      sBadLast.idToken
    );
    expect(r.status).toBe(403);
  });
});
