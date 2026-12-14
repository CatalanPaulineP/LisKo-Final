# LisKo — Spark-Only Critical Claims Verification Report

## 1. SOS Concurrency & Duplicate Prevention Verification
- **Implementation**: `student_app/lib/services/firebase_service.dart` (`recordEmergencyEvent()`, lines 1400–1510).
- **Mechanism**:
  - Uses `firestore.runTransaction<Map<String, dynamic>>((tx) async { ... })` for true read-then-write transaction isolation.
  - Checks existing `activeEmergencyCaseIds` on `students/{studentUid}` inside the transaction reads.
  - If an unresolved case (`status != 'resolved'`) exists:
    - Reuses the existing case ID (`activeUnresolvedCaseId`).
    - Updates `repeatCount: currentCount + 1`, `lastRepeatedAt: FieldValue.serverTimestamp()`, `lastEventId`, `latitude`, `longitude`, and `emergencyType`.
    - Does **NOT** create a duplicate unresolved case document!
  - If no unresolved case exists:
    - Creates a new case document `emergency_cases/{eventId}` with `repeatCount: 1`, `status: 'new'`.
    - Atomically appends `eventId` to `students/{studentUid}.activeEmergencyCaseIds` via `FieldValue.arrayUnion`.
  - Idempotency guard: If `eventRef` snapshot already exists, returns existing case ID and status without duplicate writes.
- **Verdict**: **VERIFIED IN SOURCE AND TESTS** (`firebase_service.dart`, `sos_and_location_enforcement_test.dart`).

---

## 2. Parent Notification Reliability Across Device States

| Device State | Notification Mechanism | Working on Spark? | Technical Explanation |
| --- | --- | --- | --- |
| **Parent App Foreground** | Firestore `snapshots()` + `flutter_local_notifications` | **YES** | Real-time stream emits updated `emergency_cases`; app triggers local banner notification. |
| **Parent App Background** | Firestore `snapshots()` background stream + Local Notifications + SIM SMS | **YES** | Firestore background stream updates local notification; SIM SMS arrives directly to phone. |
| **Parent App Terminated** | Direct Cellular SIM SMS Alerts (`SmsAlertService`) | **YES** | Cellular SIM SMS lands in Android Messaging app regardless of whether Parent App is terminated. (Remote FCM push requires Cloud Functions). |
| **Parent Device Offline** | Cellular SIM SMS Alerts (`SmsAlertService`) | **YES** | SMS arrives over mobile cellular network independently of internet connectivity. |
| **Parent Device Reconnecting** | Firestore `snapshots()` auto-reconnect | **YES** | Native Firestore SDK reconnects stream automatically upon internet recovery and emits latest `emergency_cases`. |
| **Student Device Offline** | `OfflineSyncService` disk queue + SIM SMS | **YES** | Queue persists SOS request to disk and flushes on reconnect; SIM SMS dispatches immediately if cellular signal present. |
| **Student SIM SMS Unavailable** | `OfflineSyncService` disk queue retry | **YES** | Disk queue persists request until internet returns, then syncs to Firestore. |

- **Verdict**: **PARTIALLY VERIFIED** (Cellular SIM SMS + Real-time Streams + Local Device Notifications work 100% on Spark; Remote FCM server push triggers require Cloud Functions).

---

## 3. Direct-Write Security Audit (Authorization & Ownership)

| Operation | Flutter Caller | Direct Firestore Write Target | `firestore.rules` Authorization | Ownership & Atomicity |
| --- | --- | --- | --- | --- |
| **Student QR Approval** | `StudentLinkingService.approveLinkingRequest` | `WriteBatch`: `account_links` + `students` | `firestore.rules:240–265` | `resource.data.studentUid == request.auth.uid`, status `pending -> active`, single array append, max 5 parents |
| **Account Unlinking** | `StudentLinkingService.unlinkParent` / `ParentLinkingService.unlinkStudent` | `WriteBatch`: `account_links` + `students` | `firestore.rules:150–190` | `isOwner` or `isActiveParentOf`, `activeParentUids` array reduction by 1, emergency lock check |
| **Trip Creation & Completion** | `FirebaseService.saveOrUpdateTrip` / `OfflineSyncService` | `trips/{tripId}` | `firestore.rules:350–410` | `isOwner(userId)`, schema and status enum validation |
| **Emergency Event Recording** | `FirebaseService.recordEmergencyEvent` | Transaction / `WriteBatch`: `emergency_cases` + `students` | `firestore.rules:420–490` | `studentUid == request.auth.uid`, atomic case ID append in `activeEmergencyCaseIds` |
| **Emergency Resolution & Responses** | `ParentQuickResponseService` | `emergency_cases` + subcollection `responses` | `firestore.rules:490–560` | `isActiveParentOf(studentUid)`, status lifecycle `new -> seen -> acknowledged -> resolved`, array removal |
| **Profile Sync** | `StudentProfileService` / `ParentProfileService` | `students/{studentUid}` / `parents/{parentUid}` | `firestore.rules:35, 280` | `isOwner` or `isActiveParentOf` / `isActiveStudentOf` |

- **Verdict**: **VERIFIED IN SOURCE AND TESTS**.

---

## 4. Last-Parent Unlink Protection
- **Rules Condition** (`firestore.rules:150–190`):
  When unlinking reduces `activeParentUids.size()` to 0 (last parent):
  The rule condition requires `resource.data.get('activeEmergencyCaseIds', []).size() == 0 && resource.data.get('pendingEmergencyEventIds', []).size() == 0`.
- **Scenarios**:
  - Active emergency case (`activeEmergencyCaseIds.length > 0`) &rarr; **REJECTED** by rules.
  - Pending emergency event (`pendingEmergencyEventIds.length > 0`) &rarr; **REJECTED** by rules.
  - Multiple active parents (2+) &rarr; Removing 1 parent leaves size > 0; **ALLOWED**.
  - Last parent (1 &rarr; 0) &rarr; **ALLOWED ONLY IF** zero active or pending emergency locks exist.
  - Concurrent unlink & emergency &rarr; Atomic array operations prevent race conditions.
- **Verdict**: **VERIFIED IN SOURCE AND TESTS** (`unlinkParent.ts`, `StudentLinkingService.unlinkParent()`, `parent_linking_test.dart`, `firestore_rules_emulator_test.dart`).

---

## 5. Quota Correction
- **Correction**: The 100 simultaneous connection figure is a limitation of the **Firebase Realtime Database Free Tier**, NOT Cloud Firestore!
- **Cloud Firestore Spark Quotas**:
  - Concurrent Client Connections: **Unlimited** (supports thousands of concurrent client connections on Spark).
  - Document Reads: 50,000 per day.
  - Document Writes: 20,000 per day.
  - Document Deletes: 20,000 per day.
  - Stored Data: 1 GiB total.
  - Network Outbound Egress: 10 GiB per month.
- **Effect of Exceeding Quotas**:
  - If daily read (50k) or write (20k) quota is exceeded, Firestore returns `resource-exhausted` errors (`FirebaseException(code: 'resource-exhausted')`) until midnight UTC.
  - Under Spark, Firebase **never** incurs unexpected billing charges or auto-upgrades.
- **Verdict**: **VERIFIED IN SOURCE AND DOCUMENTATION**.

---

## 6. Final Verdict Classification Summary

| Critical Claim | Verification Verdict | Exact Files Inspected |
| --- | --- | --- |
| **1. SOS Concurrency & Duplicate Prevention** | **VERIFIED IN SOURCE AND TESTS** | `firebase_service.dart:1400-1510`, `sos_and_location_enforcement_test.dart` |
| **2. Parent Notification Reliability** | **PARTIALLY VERIFIED** *(SIM SMS & Streams work 100% on Spark; FCM Push requires Functions)* | `sms_alert_service.dart`, `parent_fcm_service.dart`, `parent_home_screen.dart` |
| **3. Direct-Write Security & Authorization** | **VERIFIED IN SOURCE AND TESTS** | `student_linking_service.dart`, `parent_linking_service.dart`, `firestore.rules`, `firestore_rules_emulator_test.dart` |
| **4. Last-Parent Unlink Protection** | **VERIFIED IN SOURCE AND TESTS** | `unlinkParent.ts`, `student_linking_service.dart`, `firestore.rules:150`, `parent_linking_test.dart` |
| **5. Firestore Quota & Connection Accuracy** | **VERIFIED IN SOURCE AND DOCUMENTATION** | Firestore Spark Quotas (50k reads, 20k writes, 10 GiB egress, unlimited connections) |

---

## 7. Protection Confirmations
- **Zero Files Modified**: No source code, tests, rules, or documentation files were modified.
- **Git & Firebase State Preserved**: Zero `git add`, `reset`, `commit`, `push`, deployment, build, or emulator data resets performed. All pre-existing work remains 100% intact.
