import EligibilityCore
public import Kernel

// 構築は ReservationCore だけが行う。構造体にしないのは、コピーで内容を付け替えられないようにし、
// 操作の受付時に同一性（===）で「いま有効な発行物」と照合するため。
public final class ConfirmedDraftProof: IssuedEvidence {
    public let workshop: Workshop
    public let participants: [ParticipantId]
    public let basis: BookedBasis
    let proofs: [EligibilityProof]

    init(workshop: Workshop, participants: [ParticipantId], basis: BookedBasis, proofs: [EligibilityProof]) {
        self.workshop = workshop
        self.participants = participants
        self.basis = basis
        self.proofs = proofs
    }

    public var booking: Booking { Booking(workshop: workshop, participants: participants, basis: basis) }
}

public final class LookUpReservationCapability: IssuedEvidence {
    public let request: RequestId
    public let draft: ConfirmedDraftProof

    init(request: RequestId, draft: ConfirmedDraftProof) {
        self.request = request
        self.draft = draft
    }
}

public final class RetryReservationCapability: IssuedEvidence {
    public let draft: ConfirmedDraftProof

    init(draft: ConfirmedDraftProof) { self.draft = draft }
}

public final class CancelReservationCapability: IssuedEvidence {
    public let reservation: ReservationId

    init(reservation: ReservationId) { self.reservation = reservation }
}

// 成立時の事実だけを示し、現在も有効であることは示さない。資格の観測や資格の Proof は持たない。
public final class ReservationAdmissionProof: IssuedEvidence {
    public let reservation: ReservationId
    public let participant: ParticipantId
    public let session: SessionId
    public let start: EpochMillis
    public let basis: BookedBasis

    init(reservation: ReservationId, participant: ParticipantId, session: SessionId, start: EpochMillis, basis: BookedBasis) {
        self.reservation = reservation
        self.participant = participant
        self.session = session
        self.start = start
        self.basis = basis
    }
}

// 受け取った側は observedAt が自分の照会の区間に入る値だけを使う。過去の結果の再生は型では防げない。
public final class CurrentAdmissionProof: IssuedEvidence {
    public let record: ReservationAdmissionProof
    public let observedAt: EpochMillis

    init(record: ReservationAdmissionProof, observedAt: EpochMillis) {
        self.record = record
        self.observedAt = observedAt
    }
}
