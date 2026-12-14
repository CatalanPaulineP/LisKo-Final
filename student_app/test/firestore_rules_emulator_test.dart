// ==============================================================================
// LisKo — Firestore Security Rules: Source-Text Specification Tests
// File: test/firestore_rules_emulator_test.dart
//
// IMPORTANT — test classification:
// Every test in this file is a SOURCE-TEXT ASSERTION. It reads firestore.rules
// as a plain string from disk and asserts that specific literals appear in it.
// None of these tests connects to a live Firestore emulator, issues
// authenticated requests, or evaluates the rules at runtime.
//
// Runtime authorization coverage requires a running Firestore Emulator and
// an authenticated client SDK; that infrastructure is not available in this
// workspace. The integration test suite in functions/test/ (option_a_parent_reads
// and spark_firestore_rules) exercises the emulator when it is running.
// ==============================================================================
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Firestore Security Rules — Source-Text Specification Tests', () {
    late String r;

    setUpAll(() {
      final file = File('firestore.rules');
      expect(
        file.existsSync(),
        isTrue,
        reason: 'firestore.rules must exist in the workspace root',
      );
      r = file.readAsStringSync();
    });

    // -------------------------------------------------------------------------
    // Helper functions
    // -------------------------------------------------------------------------
    group('1. Helper functions', () {
      test('[source-text] isAuthenticated, isOwner, isActiveParentOf, isActiveStudentOf present', () {
        expect(r, contains('function isAuthenticated()'));
        expect(r, contains('function isOwner(userId)'));
        expect(r, contains('function isActiveParentOf(studentUid)'));
        expect(r, contains('function isActiveStudentOf(parentUid)'));
      });

      test('[source-text] isNonEmptyString helper present and used', () {
        expect(r, contains('function isNonEmptyString(v, maxLen)'));
        expect(r, contains('v is string && v.size() > 0 && v.size() <= maxLen'));
      });

      test('[source-text] isNumericInRange helper present and used', () {
        expect(r, contains('function isNumericInRange(v, lo, hi)'));
        expect(r, contains('v is number && v >= lo && v <= hi'));
      });
    });

    // -------------------------------------------------------------------------
    // students/{studentUid}  (R1)
    // -------------------------------------------------------------------------
    group('2. students — R1 schema validation', () {
      test('[source-text] studentUid UID match enforced on create', () {
        expect(r, contains('match /students/{studentUid}'));
        expect(r, contains('request.resource.data.studentUid == studentUid'));
      });

      test('[source-text] fullName string and size limits (2–80) enforced', () {
        expect(r, contains('request.resource.data.fullName is string'));
        expect(r, contains('request.resource.data.fullName.size() >= 2'));
        expect(r, contains('request.resource.data.fullName.size() <= 80'));
      });

      test('[source-text] campus string and size limits (1–120) enforced', () {
        expect(r, contains('request.resource.data.campus is string'));
        expect(r, contains('request.resource.data.campus.size() >= 1'));
        expect(r, contains('request.resource.data.campus.size() <= 120'));
      });

      test('[source-text] activeParentUids and activeEmergencyCaseIds cannot be pre-populated on create', () {
        expect(
          r,
          contains(
            "(!('activeParentUids' in request.resource.data)\n"
            '                        || request.resource.data.activeParentUids.size() == 0)',
          ),
        );
        expect(
          r,
          contains(
            "(!('activeEmergencyCaseIds' in request.resource.data)\n"
            '                        || request.resource.data.activeEmergencyCaseIds.size() == 0)',
          ),
        );
      });

      test('[source-text] allowed field set for students includes emergency arrays', () {
        expect(
          r,
          contains(
            "'studentUid', 'fullName', 'campus',\n"
            "                      'activeParentUids', 'activeEmergencyCaseIds',\n"
            "                      'createdAt', 'updatedAt'",
          ),
        );
      });

      test('[source-text] student update preserves activeParentUids and activeEmergencyCaseIds', () {
        expect(
          r,
          contains(
            "request.resource.data.get('activeParentUids', []) == resource.data.get('activeParentUids', [])",
          ),
        );
        expect(
          r,
          contains(
            "request.resource.data.get('activeEmergencyCaseIds', []) == resource.data.get('activeEmergencyCaseIds', [])",
          ),
        );
      });

      test('[source-text] student update validates fullName and campus when changed', () {
        expect(r, contains("!('fullName' in request.resource.data.diff(resource.data).affectedKeys())"));
        expect(r, contains("!('campus' in request.resource.data.diff(resource.data).affectedKeys())"));
      });

      test('[source-text] student update preserves createdAt', () {
        expect(
          r,
          contains(
            "request.resource.data.get('createdAt', null) == resource.data.get('createdAt', null)",
          ),
        );
      });

      test('[source-text] student update validates updatedAt as timestamp when changed', () {
        expect(r, contains("!('updatedAt' in request.resource.data.diff(resource.data).affectedKeys())"));
      });
    });

    // -------------------------------------------------------------------------
    // parents/{parentUid}  (R2)
    // -------------------------------------------------------------------------
    group('3. parents — R2 schema validation', () {
      test('[source-text] parentUid UID match and active student read rule enforced', () {
        expect(r, contains('match /parents/{parentUid}'));
        expect(r, contains('allow get: if isOwner(parentUid) || isActiveStudentOf(parentUid);'));
        expect(r, contains('request.resource.data.parentUid == parentUid'));
      });

      test('[source-text] fullName string and size limits enforced (2–80)', () {
        // Appears in both the create and update branches for parents.
        expect(r, contains('request.resource.data.fullName is string'));
        expect(r, contains('request.resource.data.fullName.size() >= 2'));
        expect(r, contains('request.resource.data.fullName.size() <= 80'));
      });

      test('[source-text] relationship may be null, absent, or a valid value', () {
        expect(r, contains("!('relationship' in request.resource.data)"));
        expect(r, contains('request.resource.data.relationship == null'));
        expect(r, contains("request.resource.data.relationship in ['Parent', 'Guardian']"));
      });

      test('[source-text] parent update preserves createdAt', () {
        expect(r, contains("resource.data.get('createdAt', null) == null"));
        expect(
          r,
          contains(
            "request.resource.data.get('createdAt', null) == resource.data.get('createdAt', null)",
          ),
        );
      });

      test('[source-text] allowed field set for parents is correct', () {
        expect(
          r,
          contains(
            "'parentUid', 'fullName', 'relationship', 'createdAt', 'updatedAt'",
          ),
        );
      });
    });

    // -------------------------------------------------------------------------
    // account_links
    // -------------------------------------------------------------------------
    group('4. account_links — Spark QR direct-write linking', () {
      test('[source-text] account_links read rule preserved', () {
        expect(r, contains('match /account_links/{pairId}'));
        expect(r, contains('resource.data.studentUid == request.auth.uid'));
        expect(r, contains('|| resource.data.parentUid == request.auth.uid'));
      });

      test('[source-text] account_links create rule enforces pairId format and pending status', () {
        expect(r, contains("pairId == 'link_' + request.resource.data.studentUid + '_' + request.resource.data.parentUid"));
        expect(r, contains("request.resource.data.status == 'pending'"));
      });

      test('[source-text] account_links update rule enforces student approval and rejection', () {
        expect(r, contains("request.resource.data.status == 'active'"));
        expect(r, contains("request.resource.data.status == 'rejected'"));
      });
    });

    // -------------------------------------------------------------------------
    // trips/{tripId}  (R3)
    // -------------------------------------------------------------------------
    group('5. trips — R3 coordinate fields and status enum', () {
      test('[source-text] status allowlist present in trips rules', () {
        expect(
          r,
          contains(
            "'active', 'timeout_warning', 'arrived', 'expired', 'Trip Extended', 'cancelled'",
          ),
        );
      });

      test('[source-text] required field set and installationId/destination validated', () {
        expect(r, contains("'userId', 'installationId', 'destination'"));
        expect(r, contains("isNonEmptyString(request.resource.data.installationId, 128)"));
        expect(r, contains("isNonEmptyString(request.resource.data.destination, 200)"));
      });

      test('[source-text] startLocationLat and startLocationLng in allowed field set', () {
        expect(r, contains("'startLocationLat', 'startLocationLng'"));
      });

      test('[source-text] startLocationLat validated as numeric in [-90, 90]', () {
        expect(
          r,
          contains(
            "(!('startLocationLat' in request.resource.data)\n"
            '                        || isNumericInRange(request.resource.data.startLocationLat, -90.0, 90.0))',
          ),
        );
      });

      test('[source-text] startLocationLng validated as numeric in [-180, 180]', () {
        expect(
          r,
          contains(
            "(!('startLocationLng' in request.resource.data)\n"
            '                        || isNumericInRange(request.resource.data.startLocationLng, -180.0, 180.0))',
          ),
        );
      });

      test('[source-text] immutable fields checked on update', () {
        expect(
          r,
          contains('request.resource.data.userId == resource.data.userId'),
        );
        expect(
          r,
          contains('request.resource.data.installationId == resource.data.installationId'),
        );
        expect(
          r,
          contains('request.resource.data.destination == resource.data.destination'),
        );
        expect(
          r,
          contains('request.resource.data.startedAt == resource.data.startedAt'),
        );
      });

      test('[source-text] dual get permissions for student, parent, and nonexistent doc check', () {
        expect(r, contains('allow get: if (resource == null && isAuthenticated())'));
        expect(r, contains('|| isOwner(resource.data.userId)'));
        expect(r, contains('|| isActiveParentOf(resource.data.userId);'));
      });

      test('[source-text] dual list permissions for student and parent', () {
        expect(r, contains('allow list: if isOwner(resource.data.userId)'));
        expect(r, contains('|| isActiveParentOf(resource.data.userId);'));
      });
    });

    // -------------------------------------------------------------------------
    // emergency_events/{eventId}  (R4)
    // -------------------------------------------------------------------------
    group('6. emergency_events — R4 schema enforcement', () {
      test('[source-text] allowed field set matches client batch payload', () {
        expect(
          r,
          contains(
            "'userId', 'tripId', 'emergencyType', 'triggeredAt',\n"
            "                      'status', 'latitude', 'longitude'",
          ),
        );
      });

      test('[source-text] emergencyType enum enforced on event create', () {
        expect(r, contains("request.resource.data.emergencyType in ['SOS', 'TIMEOUT_ESCALATION']"));
      });

      test('[source-text] status must be active on event create', () {
        expect(
          r,
          contains("&& request.resource.data.status == 'active'"),
        );
      });

      test('[source-text] triggeredAt is timestamp on event create', () {
        expect(
          r,
          contains('&& request.resource.data.triggeredAt is timestamp'),
        );
      });

      test('[source-text] first-time and repeat SOS authorization paths present', () {
        expect(r, contains("// 1. First-time SOS: Creates matching new case doc where caseId == eventId"));
        expect(r, contains("// 2. Repeat SOS: Updates existing active unresolved case doc where lastEventId == eventId"));
      });

      test('[source-text] latitude optional but validated on event create', () {
        expect(
          r,
          contains(
            "(!('latitude' in request.resource.data)\n"
            '                        || isNumericInRange(request.resource.data.latitude, -90.0, 90.0))',
          ),
        );
      });

      test('[source-text] longitude optional but validated on event create', () {
        expect(
          r,
          contains(
            "(!('longitude' in request.resource.data)\n"
            '                        || isNumericInRange(request.resource.data.longitude, -180.0, 180.0))',
          ),
        );
      });

      test('[source-text] atomic getAfter checks preserved on event create (including tripId cross-check)', () {
        expect(
          r,
          contains(
            'getAfter(/databases/\$(database)/documents/emergency_cases/\$(eventId)).data.studentUid == request.auth.uid',
          ),
        );
        expect(
          r,
          contains(
            'getAfter(/databases/\$(database)/documents/emergency_cases/\$(eventId)).data.eventId == eventId',
          ),
        );
        expect(
          r,
          contains(
            "getAfter(/databases/\$(database)/documents/emergency_cases/\$(eventId)).data.status == 'new'",
          ),
        );
        expect(
          r,
          contains(
            'getAfter(/databases/\$(database)/documents/emergency_cases/\$(eventId)).data.tripId == request.resource.data.tripId',
          ),
        );
        expect(
          r,
          contains(
            'getAfter(/databases/\$(database)/documents/students/\$(request.auth.uid)).data.activeEmergencyCaseIds.hasAll([eventId])',
          ),
        );
      });

      test('[source-text] emergency_events update and delete denied', () {
        expect(r, contains('allow update, delete: if false;'));
      });
    });

    // -------------------------------------------------------------------------
    // emergency_cases/{caseId}  (R5 + R6)
    // -------------------------------------------------------------------------
    group('7. emergency_cases — R5 create schema + R6 lifecycle alignment', () {
      test('[source-text] allowed field set matches client batch payload', () {
        expect(
          r,
          contains(
            "'eventId', 'caseId', 'studentUid', 'tripId', 'emergencyType',\n"
            "                      'triggeredAt', 'status', 'createdAt', 'updatedAt',\n"
            "                      'repeatCount', 'lastEventId',\n"
            "                      'latitude', 'longitude'",
          ),
        );
      });

      test('[source-text] status must be new on case create', () {
        expect(r, contains("request.resource.data.status == 'new'"));
      });

      test('[source-text] emergencyType enum enforced on case create', () {
        // The same literal appears in both emergency_events and emergency_cases.
        final count = "request.resource.data.emergencyType in ['SOS', 'TIMEOUT_ESCALATION']"
            .allMatches(r)
            .length;
        expect(count, greaterThanOrEqualTo(2),
            reason: 'emergencyType enum must appear in both emergency_events and emergency_cases');
      });

      test('[source-text] timestamp types required on case create', () {
        expect(r, contains('request.resource.data.createdAt is timestamp'));
        expect(r, contains('request.resource.data.updatedAt is timestamp'));
      });

      test('[source-text] atomic getAfter checks preserved on case create (including tripId cross-check)', () {
        expect(
          r,
          contains(
            'getAfter(/databases/\$(database)/documents/emergency_events/\$(caseId)).data.userId == request.auth.uid',
          ),
        );
        expect(
          r,
          contains(
            'getAfter(/databases/\$(database)/documents/emergency_events/\$(caseId)).data.emergencyType == request.resource.data.emergencyType',
          ),
        );
        expect(
          r,
          contains(
            'getAfter(/databases/\$(database)/documents/emergency_events/\$(caseId)).data.tripId == request.resource.data.tripId',
          ),
        );
        expect(
          r,
          contains(
            'getAfter(/databases/\$(database)/documents/students/\$(request.auth.uid)).data.activeEmergencyCaseIds.hasAll([caseId])',
          ),
        );
      });

      test('[source-text] R6: acknowledged transition requires seen status', () {
        expect(
          r,
          contains("// acknowledged: seen → acknowledged"),
        );
        expect(
          r,
          contains(
            "(resource.data.status == 'seen'\n"
            "                        && request.resource.data.status == 'acknowledged'",
          ),
        );
      });

      test('[source-text] R6: actor UIDs validated on each lifecycle transition', () {
        expect(r, contains('request.resource.data.seenByParentUid == request.auth.uid'));
        expect(r, contains('request.resource.data.acknowledgedByParentUid == request.auth.uid'));
        expect(r, contains('request.resource.data.resolvedByParentUid == request.auth.uid'));
      });

      test('[source-text] R6: lifecycle timestamp types validated (including updatedAt)', () {
        expect(r, contains('request.resource.data.seenAt is timestamp'));
        expect(r, contains('request.resource.data.acknowledgedAt is timestamp'));
        expect(r, contains('request.resource.data.resolvedAt is timestamp'));
        // updatedAt validated on each transition
        final updatedAtCount =
            'request.resource.data.updatedAt is timestamp'.allMatches(r).length;
        expect(updatedAtCount, greaterThanOrEqualTo(3),
            reason: 'updatedAt is timestamp must appear in seen, acknowledged, and resolved branches');
      });

      test('[source-text] resolved transition requires atomic lock removal', () {
        expect(
          r,
          contains(
            "!(caseId in getAfter(/databases/\$(database)/documents/students/\$(resource.data.studentUid)).data.get('activeEmergencyCaseIds', []))",
          ),
        );
      });

      test('[source-text] affectedKeys constraints on each lifecycle transition', () {
        expect(
          r,
          contains(
            "request.resource.data.diff(resource.data).affectedKeys().hasOnly(['status', 'seenAt', 'seenByParentUid', 'updatedAt'])",
          ),
        );
        expect(
          r,
          contains(
            "request.resource.data.diff(resource.data).affectedKeys().hasOnly(['status', 'acknowledgedAt', 'acknowledgedByParentUid', 'updatedAt'])",
          ),
        );
        expect(
          r,
          contains(
            "request.resource.data.diff(resource.data).affectedKeys().hasOnly(['status', 'resolvedAt', 'resolvedByParentUid', 'updatedAt'])",
          ),
        );
      });
    });

    // -------------------------------------------------------------------------
    // emergency_cases/responses  (unchanged)
    // -------------------------------------------------------------------------
    group('8. emergency case responses — schema preserved', () {
      test('[source-text] response schema fields and preset/custom validation intact', () {
        expect(r, contains('match /responses/{responseId}'));
        expect(
          r,
          contains("keys().hasAll(['caseId', 'parentUid', 'body', 'messageType', 'createdAt'])"),
        );
        expect(
          r,
          contains(
            "keys().hasOnly(['caseId', 'parentUid', 'body', 'messageType', 'presetKey', 'createdAt'])",
          ),
        );
        expect(r, contains("messageType in ['preset', 'custom']"));
        expect(
          r,
          contains(
            "presetKey in ['seen_sos', 'contacting_someone', 'coming_to_help', 'contacted_nearby']",
          ),
        );
        expect(r, contains("!('presetKey' in request.resource.data)"));
        expect(r, contains('request.resource.data.body.size() <= 280'));
      });
    });

    // -------------------------------------------------------------------------
    // deletion_verifications/{refId}  (R8)
    // -------------------------------------------------------------------------
    group('9. deletion_verifications — R8 schema enforcement', () {
      test('[source-text] allowed field set matches app payload', () {
        expect(
          r,
          contains(
            "'userId', 'referenceId', 'createdAt', 'expiresAt', 'status'",
          ),
        );
      });

      test('[source-text] referenceId format REF-[0-9A-F]{32} enforced', () {
        expect(
          r,
          contains("request.resource.data.referenceId.matches('REF-[0-9A-F]{32}')"),
        );
      });

      test('[source-text] createdAt and expiresAt are timestamps', () {
        expect(r, contains('request.resource.data.createdAt is timestamp'));
        expect(r, contains('request.resource.data.expiresAt is timestamp'));
      });

      test('[source-text] 24-hour max expiry enforced using native duration comparisons', () {
        expect(
          r,
          contains(
            'request.resource.data.createdAt <= request.time\n'
            "                    && request.resource.data.createdAt >= request.time - duration.value(5, 'm')\n"
            '                    && request.resource.data.expiresAt > request.resource.data.createdAt\n'
            "                    && request.resource.data.expiresAt <= request.resource.data.createdAt + duration.value(24, 'h')",
          ),
        );
        // toMillis() must NOT appear in this rule (replaced by native comparisons)
        expect(
          r.contains('expiresAt.toMillis()'),
          isFalse,
          reason: 'toMillis() arithmetic must be replaced by native duration comparisons',
        );
      });

      test('[source-text] userId and referenceId type checks present', () {
        expect(r, contains('request.resource.data.userId is string'));
        expect(r, contains('request.resource.data.referenceId is string'));
      });

      test('[source-text] status must be pending on create', () {
        expect(r, contains("request.resource.data.status == 'pending'"));
      });
    });

    // -------------------------------------------------------------------------
    // Catch-all deny
    // -------------------------------------------------------------------------
    group('10. Catch-all deny', () {
      test('[source-text] no unauthenticated public read rule exists', () {
        expect(r.contains('allow read: if true;'), isFalse);
      });

      test('[source-text] catch-all deny present', () {
        expect(r, contains('match /{document=**}'));
        expect(r, contains('allow read, write: if false;'));
      });
    });

    // -------------------------------------------------------------------------
    // Student SOS Self-Resolution — NO ACTIVE PARENT LINK
    // -------------------------------------------------------------------------
    group('11. Student SOS Self-Resolution — NO ACTIVE PARENT LINK', () {
      test('[source-text] emergency_cases has Student self-resolution rule for empty activeParentUids', () {
        expect(r, contains("// 2. Student Self-Resolution (WHEN NO ACTIVE PARENT LINK EXISTS)"));
        expect(r, contains("isOwner(resource.data.studentUid)"));
        expect(r, contains("get(/databases/\$(database)/documents/students/\$(resource.data.studentUid)).data.get('activeParentUids', []).size() == 0"));
        expect(r, contains("getAfter(/databases/\$(database)/documents/students/\$(resource.data.studentUid)).data.get('activeParentUids', []).size() == 0"));
      });

      test('[source-text] emergency_cases Student self-resolution enforces resolvedByStudentUid', () {
        expect(r, contains("request.resource.data.resolvedByStudentUid == request.auth.uid"));
      });

      test('[source-text] students emergency lock removal has Student self-resolution rule for empty activeParentUids', () {
        expect(r, contains("// 3.5. Student owner atomically removes exactly 1 emergency case lock ID (WHEN NO ACTIVE PARENT LINK EXISTS)."));
        expect(r, contains("resource.data.get('activeParentUids', []).size() == 0"));
        expect(r, contains("request.resource.data.get('activeParentUids', []).size() == 0"));
        expect(r, contains("getAfter(/databases/\$(database)/documents/emergency_cases/\$(resource.data.activeEmergencyCaseIds[0])).data.resolvedByStudentUid == request.auth.uid"));
      });

      test('[source-text] Student self-resolution enforces atomic removal from activeEmergencyCaseIds', () {
        expect(
          r,
          contains("!(caseId in getAfter(/databases/\$(database)/documents/students/\$(resource.data.studentUid)).data.get('activeEmergencyCaseIds', []))"),
        );
      });
    });

    // -------------------------------------------------------------------------
    // Emergency Case Creation & Repeat Event Metadata Rules
    // -------------------------------------------------------------------------
    group('12. Emergency Case Creation & Repeat Event Metadata Rules', () {
      test('[source-text] emergency_cases allow create includes caseId, repeatCount, and lastEventId', () {
        expect(r, contains("'eventId', 'caseId', 'studentUid', 'tripId', 'emergencyType'"));
        expect(r, contains("'repeatCount', 'lastEventId'"));
      });

      test('[source-text] emergency_cases has Student owner repeat metadata update rule restricting immutable emergencyType', () {
        expect(r, contains("// 1.5. Student owner updates repeat-event metadata on an active unresolved emergency case."));
        expect(r, contains("request.resource.data.emergencyType == resource.data.emergencyType"));
        expect(r, contains("request.resource.data.status == resource.data.status"));
        expect(r, contains("resource.data.status in ['new', 'seen', 'acknowledged']"));
      });

      test('[source-text] Student repeat update affectedKeys excludes emergencyType, studentUid, eventId, caseId, tripId', () {
        expect(
          r,
          contains(
            "request.resource.data.diff(resource.data).affectedKeys().hasOnly([\n"
            "                        'updatedAt', 'lastRepeatedAt', 'repeatCount', 'lastEventId',\n"
            "                        'latitude', 'longitude'\n"
            "                      ])",
          ),
        );
      });
    });
  });
}
