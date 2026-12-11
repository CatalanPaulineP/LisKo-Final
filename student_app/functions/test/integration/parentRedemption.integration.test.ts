import {
  createSyntheticUser,
  db,
  seedPendingLink,
  SyntheticAccount,
} from "./testHelpers";
import { COLLECTIONS } from "../../src/config";

describe("B. Parent QR Link Request Integration Tests", () => {
  let student: SyntheticAccount;
  let parent: SyntheticAccount;

  beforeAll(async () => {
    student = await createSyntheticUser("student_qr_redeem");
    parent = await createSyntheticUser("parent_qr_redeem");
  });

  test("1. Direct QR link request creates pending record without self-linking", async () => {
    const { pairId } = await seedPendingLink(student.uid, parent.uid);
    const linkSnap = await db
      .collection(COLLECTIONS.ACCOUNT_LINKS)
      .doc(pairId)
      .get();
    expect(linkSnap.exists).toBe(true);
    expect(linkSnap.data()?.status).toBe("pending");
    expect(linkSnap.data()?.studentUid).not.toBe(parent.uid);
  });
});
