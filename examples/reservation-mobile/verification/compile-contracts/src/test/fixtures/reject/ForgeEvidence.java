package contracts.reject;

import example.checkin.core.CheckInRetryTicket;
import example.eligibility.core.EligibilityCertificate;
import example.eligibility.core.QualificationKind;
import example.kernel.ParticipantId;
import example.reservation.core.ConfirmedDraft;
import example.reservation.core.ReservationAdmission;
import example.reservation.core.RetryTicket;
import example.reservation.core.Workshop;
import java.util.List;

final class ForgeEvidence {
    ConfirmedDraft openDraft(Workshop workshop, List<ParticipantId> participants) {
        return new ConfirmedDraft.Open(workshop, participants); // VIOLATION [compiler.err.report.access]
    }

    ConfirmedDraft qualifiedDraft(Workshop workshop, List<ParticipantId> participants, QualificationKind kind, List<EligibilityCertificate> certificates) {
        return new ConfirmedDraft.Qualified(workshop, participants, kind, certificates); // VIOLATION [compiler.err.report.access]
    }

    RetryTicket reservationRetry(ConfirmedDraft draft) {
        return new RetryTicket(draft); // VIOLATION [compiler.err.report.access]
    }

    CheckInRetryTicket checkInRetry(ReservationAdmission admission) {
        return new CheckInRetryTicket(admission); // VIOLATION [compiler.err.report.access]
    }
}
