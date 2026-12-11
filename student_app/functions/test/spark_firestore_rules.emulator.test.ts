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
  const nowIso = new Date().toISOString();
  const futureIso = new Date(Date.now() + 3600 * 1000).toISOString();

  beforeAll(async () => {
    student = await createAnonUser();
    linkedParent = await createAnonUser();
    unlinkedParent = await createAnonUser();

    // Seed controlled pre-linked relationship via Admin SDK
    await adminDb.collection("students").doc(student.uid).set({
      studentUid: student.uid,
      fullName: "Juan Student",
      campus: "PUP",
      activeParentUids: [linkedParent.uid],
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

  // --- TRIP SECURITY TESTS (5.1 - 5.22) ---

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
              expiresAt: ts(futureIso),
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
              expiresAt: ts(futureIso),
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
              expiresAt: ts(futureIso),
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
              expiresAt: ts(futureIso),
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
              expiresAt: ts(futureIso),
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
              expiresAt: ts(futureIso),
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
              expiresAt: ts(futureIso),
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
              expiresAt: ts(futureIso),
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
              expiresAt: ts(futureIso),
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
              expiresAt: ts(futureIso),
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
              expiresAt: ts(futureIso),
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
              expiresAt: ts(futureIso),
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
              expiresAt: ts(futureIso),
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
});
