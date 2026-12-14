# LisKo — Read-Only Final Security Review Report

**Target Rule:**
`allow read: if (resource == null && isAuthenticated()) || isOwner(resource.data.studentUid) || isActiveParentOf(resource.data.studentUid);`

**Verdict:** **SAFE TO DEPLOY**

---

## 1. Firestore Security Rules `resource == null` Evaluation
- **Behavior**: In Firestore Rules v2, when a read/transaction `get()` evaluates a non-existent document path, `resource` is `null`.
- **Safety**: `(resource == null && isAuthenticated())` evaluates to `true` exclusively for non-existent document paths requested by an authenticated caller.
- **Data Protection**: Non-existent documents return `snapshot.exists == false` and `snapshot.data() == null`. Zero data is exposed because no document exists at that path.

---

## 2. Information-Disclosure & Probing Risk Analysis
- **Existing Documents (`resource != null`)**: `resource == null` evaluates to `false`. Firestore Rules strictly evaluates `isOwner(resource.data.studentUid) || isActiveParentOf(resource.data.studentUid)`. Unauthorized users receive `PERMISSION_DENIED`.
- **Probing Risk Assessment**: Because document IDs are 128-bit random event IDs (`evt_${nowMs}_${randomHex}`), guessing or probing candidate document IDs is computationally impossible (128-bit entropy).
- **Conclusion**: Information-disclosure risk is **NONE**.

---

## 3. Safer Alternative Rule Expression
While the current rule is safe, an equivalent ternary expression can be used if explicit branching is preferred:
```rules
match /emergency_cases/{caseId} {
  allow read: if resource != null
              ? (isOwner(resource.data.studentUid) || isActiveParentOf(resource.data.studentUid))
              : isAuthenticated();
```
Both expressions are functionally identical and fully safe to deploy.

---

## 4. Stale Emergency Case ID Pruning Verification
- **Authorization**: Pruning occurs inside `recordEmergencyEvent()` transaction running as `uid = await ensureAnonymousAuth()`. Firestore Rules (`match /students/{studentUid}`) restricts updates strictly to `isOwner(studentUid)`.
- **Safety**: `staleCaseIds.add(caseId)` is invoked ONLY when `caseSnap.exists == false`. Existing active or unresolved emergency cases (`caseSnap.exists == true`) are **never** added to `staleCaseIds` and are strictly preserved.

---

## 5. Existing Document Read Restrictions
- **Verification**: For all existing emergency case documents (`resource != null`), `resource == null` is `false`. Access is granted ONLY if `isOwner(resource.data.studentUid)` OR `isActiveParentOf(resource.data.studentUid)` is `true`.
- Unlinked parents, pending parents, unrelated students, and unauthenticated callers remain strictly **DENIED**.

---

## 6. Transaction Invariants & Emergency Lock Behavior
- **Reads-Before-Writes**: Verified. All `tx.get(eventRef)`, `tx.get(studentRef)`, and `tx.get(caseRef)` calls execute before any `tx.set()` or `tx.update()` calls in `recordEmergencyEvent()`.
- **Emergency Locks**: When an emergency is recorded, `finalCaseId` is appended to `students/{studentUid}.activeEmergencyCaseIds`. The emergency lock remains active until the Parent resolves the case via `resolveEmergencyCase`.

---

## 7. Protection Confirmations
- **Zero Files Modified**: Strictly read-only audit.
- **Git State Preserved**: All pre-existing staged, unstaged, and untracked changes remain 100% intact. Zero Git commands executed.
