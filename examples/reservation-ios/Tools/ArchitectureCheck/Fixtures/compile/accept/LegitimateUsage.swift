import CheckInCore
import EligibilityCore
import Kernel
import ReservationCore

func submit(core: ReservationCore, checkIn: CheckInCore) {
    _ = core.selectWorkshop(SessionId("pottery"))
    _ = core.toggleParticipant(ParticipantId("alice"))
    switch core.confirmWithoutQualification() {
    case .confirmed(let draft): _ = core.submit(draft)
    case .noWorkshop, .emptyParticipants, .qualificationRequired, .qualificationNotRequired, .eligibilityNotMet: break
    }
    switch core.snapshot.request {
    case .unknown(let capability)?: _ = core.checkStatus(capability)
    case .notCreated(let capability, _)?: _ = core.retry(capability)
    case .creating?, .checkingStatus?, .cancelling?, .soldOut?, .registrationClosed?, .eligibilityLost?, nil: break
    }
    for case .reserved(let record) in core.snapshot.reservations {
        _ = core.cancel(record.cancel)
        for admission in record.admissions { _ = checkIn.checkIn(admission) }
    }
}

func recoverReservation(core: ReservationCore, draft: ConfirmedDraftProof) async -> ReservedRecord? {
    guard case .accepted(let creation) = core.submit(draft),
          case .unknown(let capability)? = await creation.result(),
          case .accepted(let lookup) = core.checkStatus(capability),
          case .reserved(let record)? = await lookup.result() else {
        return nil
    }
    return record
}

func describe(_ result: Reverification) -> String {
    switch result {
    case .verified(let proofs): return "\(proofs.count)"
    case .failed(let reason):
        switch reason {
        case .notHeld, .expired, .unconfirmed, .targetMismatch: return "failed"
        }
    }
}
