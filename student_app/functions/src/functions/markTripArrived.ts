import {
  DocumentReference,
  getFirestore,
  Timestamp,
} from "firebase-admin/firestore";
import { onCall } from "firebase-functions/v2/https";
import {
  COLLECTIONS,
  EMERGENCY_PROMOTION_LIMITS,
  getCallableOptions,
} from "../config";
import {
  AccountLinkDocument,
  ArrivalProvenance,
  EmergencyParentLinkSnapshot,
  MarkTripArrivedResponse,
  StudentLinkStateDocument,
  TripDocument,
} from "../types";
import { computePairId } from "../utils/crypto";
import { runOutcomeTransaction } from "../utils/transactions";
import {
  requireAuthenticatedUid,
  validateMarkTripArrivedInput,
} from "../utils/validation";

export const markTripArrived = onCall(
  getCallableOptions(),
  async (request): Promise<MarkTripArrivedResponse> => {
    const studentUid = requireAuthenticatedUid(request);
    const { tripId, clientReportedArrivalAtMs } = validateMarkTripArrivedInput(
      request.data
    );

    const db = getFirestore();
    const tripRef = db
      .collection(COLLECTIONS.TRIPS)
      .doc(tripId) as DocumentReference<TripDocument>;
    const studentRef = db
      .collection(COLLECTIONS.STUDENTS)
      .doc(studentUid) as DocumentReference<StudentLinkStateDocument>;

    return runOutcomeTransaction<MarkTripArrivedResponse>(
      db,
      async (tx) => {
        const [tripSnap, studentSnap] = await Promise.all([
          tx.get(tripRef),
          tx.get(studentRef),
        ]);

        if (!tripSnap.exists) {
          return {
            ok: false,
            code: "not-found",
            message: "Trip document not found.",
          };
        }

        const trip = tripSnap.data()!;
        if (trip.userId !== studentUid) {
          return {
            ok: false,
            code: "permission-denied",
            message: "Trip document belongs to another Student.",
          };
        }

        // Idempotency check on already-arrived trips
        if (trip.status === "arrived") {
          if (trip.arrivedAt instanceof Timestamp) {
            return {
              ok: true,
              data: {
                tripId,
                studentUid,
                status: "arrived",
                arrivedAt: trip.arrivedAt.toMillis(),
                activeParentCount: Array.isArray(
                  trip.arrivalParentLinkSnapshots
                )
                  ? trip.arrivalParentLinkSnapshots.length
                  : 0,
                repaired: false,
                outcome: "already_arrived",
              },
            };
          }

          // Legacy Repair: Repair malformed arrived record without fabricating arrivedAt
          const repairTime = Timestamp.now();
          tx.update(tripRef, {
            repairedAt: repairTime,
            arrivalProvenance: "offline_delayed_unverified",
            arrivalParentLinkSnapshots: [],
            arrivalSnapshotPolicyVersion: 1,
            suppressedReason: "suppressed_legacy_repair",
          });

          return {
            ok: true,
            data: {
              tripId,
              studentUid,
              status: "arrived",
              arrivedAt: null,
              repairedAt: repairTime.toMillis(),
              activeParentCount: 0,
              repaired: true,
              outcome: "repaired_legacy_arrival",
            },
          };
        }

        // Verify trip status eligibility (non-terminal)
        if (
          [
            "completed",
            "cancelled",
            "expired",
            "help_requested",
            "manual sos",
          ].includes(trip.status)
        ) {
          return {
            ok: false,
            code: "failed-precondition",
            message: `Cannot mark arrival for a trip in ${trip.status} status.`,
          };
        }

        const serverNow = Timestamp.now();
        const serverNowMs = serverNow.toMillis();

        // Online/Offline Provenance Evaluation
        const isNotBeyondFutureSkew =
          clientReportedArrivalAtMs <=
          serverNowMs + EMERGENCY_PROMOTION_LIMITS.MAX_FUTURE_CLOCK_SKEW_MS;
        const isWithinOnlineWindow =
          serverNowMs - clientReportedArrivalAtMs <=
          EMERGENCY_PROMOTION_LIMITS.ONLINE_PROVENANCE_WINDOW_MS;
        const isOnlineContemporaneous =
          isNotBeyondFutureSkew && isWithinOnlineWindow;

        const effectiveArrivalMs = Math.min(
          serverNowMs,
          clientReportedArrivalAtMs
        );

        const studentData = studentSnap.exists
          ? studentSnap.data()
          : undefined;
        const activeParents = Array.isArray(studentData?.activeParentUids)
          ? [
              ...new Set(
                studentData!.activeParentUids.filter(
                  (u): u is string => typeof u === "string" && u.trim().length > 0
                )
              ),
            ]
          : [];

        const arrivalParentLinkSnapshots: EmergencyParentLinkSnapshot[] = [];
        if (isOnlineContemporaneous && activeParents.length > 0) {
          const linkChecks = await Promise.all(
            activeParents.map(async (parentUid) => {
              const pairId = computePairId(studentUid, parentUid);
              const linkRef = db
                .collection(COLLECTIONS.ACCOUNT_LINKS)
                .doc(pairId) as DocumentReference<AccountLinkDocument>;
              const linkSnap = await tx.get(linkRef);
              return { parentUid, pairId, linkSnap };
            })
          );

          for (const { parentUid, pairId, linkSnap } of linkChecks) {
            if (!linkSnap.exists) continue;
            const linkData = linkSnap.data()!;
            if (
              linkData.status === "active" &&
              linkData.pairId === pairId &&
              linkData.studentUid === studentUid &&
              linkData.parentUid === parentUid &&
              typeof linkData.attemptId === "string" &&
              linkData.attemptId.trim().length > 0 &&
              linkData.approvedAt instanceof Timestamp &&
              linkData.approvedAt.toMillis() <= effectiveArrivalMs
            ) {
              arrivalParentLinkSnapshots.push({
                parentUid,
                pairId,
                attemptId: linkData.attemptId.trim(),
              });
            }
          }
        }

        const arrivalProvenance: ArrivalProvenance = isOnlineContemporaneous
          ? "server_recorded_online"
          : "offline_delayed_unverified";
        const suppressedReason = !isOnlineContemporaneous
          ? "suppressed_offline_unverifiable_event_time"
          : arrivalParentLinkSnapshots.length === 0
            ? "no_active_parents"
            : null;

        tx.update(tripRef, {
          status: "arrived",
          completedAt: serverNow,
          arrivedAt: serverNow,
          clientReportedArrivalAt: Timestamp.fromMillis(
            clientReportedArrivalAtMs
          ),
          arrivalProvenance,
          arrivalParentLinkSnapshots,
          arrivalSnapshotPolicyVersion: 1,
          suppressedReason,
          repairedAt: null,
        });

        return {
          ok: true,
          data: {
            tripId,
            studentUid,
            status: "arrived",
            arrivedAt: serverNow.toMillis(),
            activeParentCount: arrivalParentLinkSnapshots.length,
            repaired: false,
            outcome: "arrived",
          },
        };
      }
    );
  }
);
