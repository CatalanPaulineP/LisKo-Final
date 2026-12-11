import {
  createSyntheticUser,
  db,
  seedPendingLink,
  SyntheticAccount,
} from "./testHelpers";
import { COLLECTIONS } from "../../src/config";

describe("A. QR-Based Pending Link Creation Integration Tests", () => {
  let student: SyntheticAccount;
  let parent: SyntheticAccount;

  beforeAll(async () => {
    student = await createSyntheticUser("student_qr");
    parent = await createSyntheticUser("parent_qr");
  });

  test("1. Seeding a pending QR link request creates valid account_links record", async () => {
    const { pairId, attemptId } = await seedPendingLink(student.uid, parent.uid);
    expect(pairId).toBe(`link_${student.uid}_${parent.uid}`);
    expect(attemptId).toBeDefined();

    const linkSnap = await db
      .collection(COLLECTIONS.ACCOUNT_LINKS)
      .doc(pairId)
      .get();
    expect(linkSnap.exists).toBe(true);
    expect(linkSnap.data()?.status).toBe("pending");
    expect(linkSnap.data()?.studentUid).toBe(student.uid);
    expect(linkSnap.data()?.parentUid).toBe(parent.uid);
  });
});
