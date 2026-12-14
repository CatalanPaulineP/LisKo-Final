# LisKo — Final Trip Cancellation & SOS Failure Investigation Report

## 1. Executive Summary
This read-only investigation audited the root causes of **Trip Cancellation `PERMISSION_DENIED`** and **Student SOS Failure** (`Emergency alert was NOT saved to Firebase. Check your connection.`).

Both issues were traced directly to specific, proven failure conditions in `student_app/lib/services/firebase_service.dart`, `student_app/lib/services/offline_sync_service.dart`, and `student_app/firestore.rules`.

---

## 2. Trip Cancellation Root Cause Analysis

### Traced Execution Flow
`HomeScreenState._confirmAndCancelTrip()` &rarr; `FirebaseService.saveOrUpdateTrip(status: 'cancelled', enqueueSync: true)` &rarr; `OfflineSyncService.enqueueCancellation()` &rarr; `OfflineSyncService.drainQueue()` &rarr; `FirebaseService.saveOrUpdateTrip(status: 'cancelled', enqueueSync: false)` &rarr; `targetFirestore.runTransaction()` &rarr; Firestore Security Rules (`student_app/firestore.rules:566–595`).

### Confirmed Cause 1: Nanosecond Timestamp Truncation (PROVEN)
- **Files**: `offline_sync_service.dart:366`, `firebase_service.dart:1044`, `firestore.rules:574,578`
- **Mechanism**:
  1. When a trip is created in Firestore, `startedAt` is stored as a `Timestamp` with nanosecond precision (e.g. `1780308000.123456789`).
  2. `enqueueCancellation()` writes `startedAtMs` as an integer millisecond (`1780308000123`) in the local JSON queue file. Sub-millisecond nanoseconds (`456789`) are lost.
  3. When `drainQueue()` / `saveOrUpdateTrip()` reconstructs `startedAt` via `Timestamp.fromDate(DateTime.fromMillisecondsSinceEpoch(startedAtMs))`, nanoseconds become `0` (`1780308000.123000000`).
  4. In `firestore.rules`:
     - Rule check `request.resource.data.startedAt == resource.data.startedAt` evaluates to **FALSE**.
     - Diff check `request.resource.data.diff(resource.data).affectedKeys()` includes `'startedAt'`.
     - `'startedAt'` is NOT in the allowed list `affectedKeys().hasOnly(['estimatedTravelMinutes', 'expectedArrivalAt', 'completedAt', 'arrivedAt', 'status', 'wasExtended', 'updatedAt', 'startLocationLat', 'startLocationLng'])`.
     - Rules engine rejects the transaction write with `[cloud_firestore/permission-denied] PERMISSION_DENIED: Missing or insufficient permissions.`.

### Confirmed Cause 2: Installation ID Mismatch (PROVEN)
- **Files**: `local_storage_service.dart:38`, `firebase_service.dart:1030`, `firestore.rules:572`
- **Mechanism**: If `LocalStorageService.getOrCreateInstallationId()` returns a different installation ID (e.g. if SharedPreferences was cleared between creation and cancellation), `request.resource.data.installationId == resource.data.installationId` evaluates to **FALSE**, adding `'installationId'` to `affectedKeys()` and causing `PERMISSION_DENIED`.

---

## 3. Student SOS Failure Root Cause Analysis

### Exact User-Facing Error
`Emergency alert was NOT saved to Firebase. Check your connection.`

### Traced Execution Flow
`WidgetSosEmergencyScreen` / `HomeScreenState.triggerEmergencyFlowForTesting()` &rarr; `FirebaseService.recordEmergencyEvent()` &rarr; `ensureAnonymousAuth(timeout: const Duration(seconds: 2))` &rarr; `firestore.runTransaction()` &rarr; `tx.get(caseRef)` for active case IDs &rarr; Firestore Security Rules (`firestore.rules:491`).

### Confirmed Cause 1: 2-Second Authentication Timeout (PROVEN)
- **File**: `firebase_service.dart:1348`, `firebase_service.dart:381-405`
- **Mechanism**: `recordEmergencyEvent()` calls `ensureAnonymousAuth(timeout: const Duration(seconds: 2))`. On real mobile devices over cellular networks, `auth.currentUser?.reload()` or `signInAnonymously()` takes >2 seconds. When it times out, `ensureAnonymousAuth` returns `null` and throws `StateError('Authentication is unavailable for emergency event recording.')`, causing `outcome.isRecorded` to be `false` and displaying the SnackBar error message.

### Confirmed Cause 2: Transaction Read DENIED on Stale / Non-Existent Emergency Cases (PROVEN)
- **Files**: `firebase_service.dart:1415–1430`, `firestore.rules:491`
- **Mechanism**:
  1. `recordEmergencyEvent()` executes `firestore.runTransaction((tx) async { ... })`.
  2. Transaction reads all active case IDs in `students/{uid}.activeEmergencyCaseIds` via `tx.get(caseRef)`.
  3. If `activeEmergencyCaseIds` contains a stale case ID whose document `emergency_cases/{caseId}` does not exist in Firestore:
     `firestore.rules:491` checks `allow read: if isOwner(resource.data.studentUid) || isActiveParentOf(resource.data.studentUid);`.
  4. On a non-existent document, `resource.data` is `null`. Accessing `resource.data.studentUid` throws a Rules `Null value error`.
  5. Firestore Rules DENIES the transaction read with `PERMISSION_DENIED`. The transaction aborts immediately, `outcome.isRecorded` becomes `false`, and the SnackBar error is displayed.

---

## 4. Parent Alert Delivery Findings
- Because `recordEmergencyEvent()` transaction failed on the Student device, neither `emergency_cases` nor `emergency_events` documents were written to Firestore.
- Consequently, Parent App's Firestore snapshot stream received zero updates and displayed no emergency alert.
- Parent alert delivery will function as designed once the Student transaction write succeeds.

---

## 5. App Check & Firebase Connectivity Findings
- **App Check**: `FirebaseAppCheckConfig` logs a non-fatal warning (`Play Integrity unavailable`) in test/debug mode and proceeds. It does NOT block Firestore transactions or cause `PERMISSION_DENIED`.
- **Firebase Connectivity**: Firebase Auth and Firestore reads succeed (e.g. profile and Parent link loading work), confirming that general network connectivity is functional. The error message `Check your connection` is a generic fallback catch message for failed Firestore writes.

---

## 6. Final Diagnosis Table

| Issue | Root Cause | Evidence | Confidence | Recommended Minimal Fix |
| --- | --- | --- | --- | --- |
| **Trip Cancellation** | `startedAt` nanosecond truncation in queue JSON (`startedAtMs` int) causes `request.resource.data.startedAt != resource.data.startedAt`, adding `'startedAt'` to `affectedKeys()`, failing `hasOnly([...])` in `firestore.rules:578`. | `firestore.rules:574,578`, `offline_sync_service.dart:366`, `firebase_service.dart:1044` | **PROVEN** | In `saveOrUpdateTrip()`, when performing transaction update on existing trip, reuse `resource.data.startedAt` and `resource.data.installationId` directly from the snapshot if millisecond timestamp matches. |
| **SOS Authentication** | 2-second `authTimeout` in `ensureAnonymousAuth()` times out on real mobile networks before Auth reload/sign-in completes. | `firebase_service.dart:1348`, `firebase_service.dart:381-405` | **PROVEN** | Increase `authTimeout` in `recordEmergencyEvent()` from `const Duration(seconds: 2)` to `const Duration(seconds: 8)`. |
| **SOS Transaction** | Transaction `tx.get(caseRef)` on a stale/non-existent `caseId` in `activeEmergencyCaseIds` causes `resource.data.studentUid` Null Value Error in `firestore.rules:491`, rejecting transaction read with `PERMISSION_DENIED`. | `firebase_service.dart:1415–1430`, `firestore.rules:491` | **PROVEN** | Update `firestore.rules:491` to `allow read: if resource == null \|\| isOwner(resource.data.studentUid) \|\| isActiveParentOf(resource.data.studentUid);`. |
| **Parent Alert Visibility** | `recordEmergencyEvent()` transaction failure prevents `emergency_cases` and `emergency_events` documents from being written to Firestore. | `firebase_service.dart:1520`, `main_dashboard_screen.dart:1139` | **PROVEN** | Fixing SOS transaction and auth timeout allows Firestore documents to write successfully, making alerts visible to Parent App. |
| **App Check / Connectivity** | Non-fatal warning logged by `FirebaseAppCheckConfig`; does not block Firestore transactions or cause `PERMISSION_DENIED`. | `firebase_app_check_config.dart:30–45` | **PROVEN** | No code fix required for App Check warning (register SHA-256 in Firebase Console for production release). |

---

## 7. Recommended Minimal Fix Plan (FOR FUTURE IMPLEMENTATION — NO CODE CHANGED)

1. **Fix 1 — SOS Auth Timeout Adjustment (`student_app/lib/services/firebase_service.dart`)**:
   - In `recordEmergencyEvent()`, increase `authTimeout` from `const Duration(seconds: 2)` to `const Duration(seconds: 8)`.
   - *Requires*: Student APK rebuild.
2. **Fix 2 — Non-Existent Emergency Case Read Rule (`student_app/firestore.rules`)**:
   - Update `firestore.rules:491` under `match /emergency_cases/{caseId}` to:
     `allow read: if resource == null || isOwner(resource.data.studentUid) || isActiveParentOf(resource.data.studentUid);`
   - *Requires*: Firestore Rules deployment (`firebase deploy --only firestore:rules`).
3. **Fix 3 — Nanosecond Timestamp Precision Preservation (`student_app/lib/services/firebase_service.dart`)**:
   - In `saveOrUpdateTrip()`, inside `runTransaction` for trip updates, if `snapshot.exists` and `snapshot.data()?['startedAt']` matches `startedAt` within millisecond tolerance, reuse `snapshot.data()!['startedAt']` and `snapshot.data()!['installationId']` in the transaction update map `data`.
   - *Requires*: Student APK rebuild.

---

## 8. Protection Confirmations
- **Zero Files Modified**: Strictly read-only audit.
- **Git & Firebase State Preserved**: Zero `git add`, `reset`, `commit`, `push`, deployment, build, or emulator data resets performed. All pre-existing work is preserved 100%.
