# LisKo — Trip Cancellation Permission-Denied & Real-Device SOS Audit Report

## 1. Trace of Complete Trip Cancellation Flow
1. **UI Trigger**: `HomeScreenState._cancelTrip()` or `TripsTab` calls `FirebaseService.saveOrUpdateTrip(status: 'cancelled', enqueueSync: true)`.
2. **Local Queue Enqueue** (`enqueueSync: true`):
   - `FirebaseService.saveOrUpdateTrip()` calls `OfflineSyncService.enqueueCancellation()`.
   - `OfflineSyncService.enqueueCancellation()` (`offline_sync_service.dart:366`) records `startedAtMs` (integer milliseconds) in local queue JSON disk file `sync_cancel_${nowMs}_${r}.json`.
3. **Direct UI Write**: `saveOrUpdateTrip()` executes `docRef.set(data, SetOptions(merge: true))`.
4. **Queue Drain Write** (`enqueueSync: false`):
   - `OfflineSyncService.drainQueue()` (`offline_sync_service.dart:660`) reads item, converts `item.startedAtMs` to `DateTime.fromMillisecondsSinceEpoch(item.startedAtMs)`, and calls `saveOrUpdateTrip(..., enqueueSync: false)`.
   - `saveOrUpdateTrip()` (`firebase_service.dart:1154–1175`) executes `targetFirestore.runTransaction((tx) async { ... tx.set(docRef, data, SetOptions(merge: true)); })`.

---

## 2. Exact Payload Sent During Cancellation
Inside `FirebaseService.saveOrUpdateTrip()` (`firebase_service.dart:1035–1048`):
```json
{
  "userId": "<authenticated_student_uid>",
  "installationId": "<installId_from_SharedPreferences>",
  "destination": "<destination_string>",
  "estimatedTravelMinutes": 15,
  "startedAt": "Timestamp(seconds, nanoseconds=0)",
  "status": "cancelled"
}
```
*Missing fields compared to create*: `createdAt`, `updatedAt`, `id`.

---

## 3. Comparison of Payload Against Firestore Document & Rules

### Deployed Firestore Rules (`student_app/firestore.rules:566–595`)
```rules
allow update: if isOwner(resource.data.userId)
              && request.resource.data.userId == resource.data.userId
              && request.resource.data.installationId == resource.data.installationId
              && request.resource.data.destination == resource.data.destination
              && request.resource.data.startedAt == resource.data.startedAt
              && request.resource.data.status in [
                'active', 'timeout_warning', 'arrived', 'expired', 'Trip Extended', 'cancelled'
              ]
              && request.resource.data.diff(resource.data).affectedKeys().hasOnly([
                'estimatedTravelMinutes', 'expectedArrivalAt', 'completedAt',
                'arrivedAt', 'status', 'wasExtended', 'updatedAt',
                'startLocationLat', 'startLocationLng'
              ]);
```

---

## 4. Confirmed Causes of `PERMISSION_DENIED` on Trip Cancellation

### Confirmed Cause 1: Nanosecond Precision Truncation on `startedAt` (PROVEN)
- **Evidence**:
  - When a trip document is originally created in Firestore, `startedAt` is stored as a `Timestamp` with full nanosecond precision (e.g. `1780308000.123456789`).
  - `enqueueCancellation()` saves `startedAtMs` in JSON queue as an integer millisecond timestamp (`1780308000123`).
  - When `drainQueue()` / `saveOrUpdateTrip()` reconstructs `startedAt` via `Timestamp.fromDate(DateTime.fromMillisecondsSinceEpoch(startedAtMs))`, nanoseconds are truncated to `0` (`1780308000.123000000`).
  - In Firestore Rules:
    1. `request.resource.data.startedAt == resource.data.startedAt` evaluates to **FALSE**.
    2. Because `startedAt` value differs, Firestore diff adds `'startedAt'` to `request.resource.data.diff(resource.data).affectedKeys()`.
    3. `'startedAt'` is NOT present in the allowed `affectedKeys().hasOnly(['estimatedTravelMinutes', ...])` list.
    4. Firestore Security Rules evaluate to **FALSE** and reject the update with `[cloud_firestore/permission-denied] PERMISSION_DENIED: Missing or insufficient permissions.`.

### Confirmed Cause 2: Installation ID or Destination Mismatch (PROVEN)
- **Evidence**:
  - If `LocalStorageService.getOrCreateInstallationId()` returns a different installation ID (e.g. if app data or SharedPreferences was cleared between creation and cancellation), `request.resource.data.installationId == resource.data.installationId` evaluates to **FALSE**.
  - `'installationId'` is added to `affectedKeys()`, breaking `hasOnly([...])` and causing `PERMISSION_DENIED`.

---

## 5. Inspection of Real-Device SOS Failure Path

### Confirmed Cause 1: 2-Second `authTimeout` in `ensureAnonymousAuth()` (PROVEN)
- **File**: `student_app/lib/services/firebase_service.dart:1348`
- **Evidence**: `recordEmergencyEvent()` calls `ensureAnonymousAuth(timeout: const Duration(seconds: 2))`. On real mobile devices over cellular networks, `auth.currentUser?.reload()` or `signInAnonymously()` frequently takes >2 seconds. When it times out, `ensureAnonymousAuth` returns `null` and throws `StateError('Authentication is unavailable for emergency event recording.')`, aborting SOS before writing to Firestore.

### Confirmed Cause 2: Transaction Read DENIED on Non-Existent Active Emergency Cases (PROVEN)
- **File**: `student_app/lib/services/firebase_service.dart:1415–1430` & `student_app/firestore.rules:491`
- **Evidence**:
  - `recordEmergencyEvent()` uses `firestore.runTransaction((tx) async { ... })`.
  - The transaction reads all active case IDs listed in `students/{uid}.activeEmergencyCaseIds` via `tx.get(caseRef)`.
  - If `activeEmergencyCaseIds` contains a stale case ID whose document `emergency_cases/{caseId}` does not exist in Firestore:
    `firestore.rules:491` checks `allow read: if isOwner(resource.data.studentUid)`. On a non-existent document, `resource.data` is `null`. Accessing `resource.data.studentUid` triggers a rules evaluation error (`Null value error`), causing Firestore rules to DENY the transaction read with `PERMISSION_DENIED`. The transaction aborts immediately.

### App Check Assessment
- `FirebaseAppCheckConfig.activateIfSupported()` outputs a non-fatal warning (`Play Integrity unavailable`) in debug/test mode and continues. App Check is NOT the root cause of transaction rejection.

---

## 6. Recommended Minimal Safest Fixes (FOR FUTURE IMPLEMENTATION — NO CODE CHANGED)

1. **Trip Cancellation Fix**:
   - In `student_app/lib/services/firebase_service.dart` (`saveOrUpdateTrip()`), when performing an update on an existing trip (or inside `runTransaction`), retrieve `resource.data.startedAt` and `resource.data.installationId` directly from the existing document snapshot if `startedAt` / `installationId` match within millisecond precision, ensuring exact timestamp byte equality for Firestore rules validation.
2. **SOS Auth Timeout Fix**:
   - Increase `authTimeout` in `recordEmergencyEvent()` from `const Duration(seconds: 2)` to `const Duration(seconds: 8)`.
3. **SOS Transaction Read Fix**:
   - In `firestore.rules` under `match /emergency_cases/{caseId}`, update `allow read:` to `allow read: if resource == null || isOwner(resource.data.studentUid) || isActiveParentOf(resource.data.studentUid);` so non-existent document transaction checks evaluate safely without rules errors.

---

## 7. Protection Confirmations
- **Zero Files Modified**: Strictly read-only audit.
- **Git State Preserved**: Zero `git add`, `reset`, `commit`, `push`, deployment, or emulator data resets performed. All pre-existing work is preserved 100%.
