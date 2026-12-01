package contracts.reject;

import example.checkin.core.RetryCheckInCapability;
import example.eligibility.core.EligibilityProof;
import example.eligibility.core.QualificationKind;
import example.kernel.ParticipantId;
import example.reservation.core.ConfirmedDraftProof;
import example.reservation.core.ReservationAdmissionProof;
import example.reservation.core.RetryReservationCapability;
import example.reservation.core.Workshop;
import java.util.List;

final class ForgeEvidence {
    ConfirmedDraftProof openDraft(Workshop workshop, List<ParticipantId> participants) {
        return new ConfirmedDraftProof.Open(workshop, participants); // VIOLATION [compiler.err.report.access]
    }

    ConfirmedDraftProof qualifiedDraft(Workshop workshop, List<ParticipantId> participants, QualificationKind kind, List<EligibilityProof> proofs) {
        return new ConfirmedDraftProof.Qualified(workshop, participants, kind, proofs); // VIOLATION [compiler.err.report.access]
    }

    RetryReservationCapability reservationRetry(ConfirmedDraftProof draft) {
        return new RetryReservationCapability(draft); // VIOLATION [compiler.err.report.access]
    }

    RetryCheckInCapability checkInRetry(ReservationAdmissionProof admission) {
        return new RetryCheckInCapability(admission); // VIOLATION [compiler.err.report.access]
    }
}
