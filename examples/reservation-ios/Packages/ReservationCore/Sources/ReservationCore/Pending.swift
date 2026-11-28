import EligibilityCore

struct RestingNotCreated: Sendable {
    let retry: RetryReservationCapability
    let lastDenial: CreateDenial?
}

struct CancelJob: Sendable {
    let record: ReservedRecord
    let trigger: ObjectIdentifier
    let resting: Pending?
}

struct CreateJob: Sendable {
    let request: RequestId
    let draft: ConfirmedDraftProof
    let trigger: ObjectIdentifier
    let resting: RestingNotCreated?
}

indirect enum Pending: Sendable {
    case creating(CreateJob)
    case checkingStatus(LookUpReservationCapability)
    case cancelling(CancelJob)
    case unknown(LookUpReservationCapability)
    case notCreated(RestingNotCreated)
    case soldOut(ConfirmedDraftProof)
    case registrationClosed(ConfirmedDraftProof)
    case eligibilityLost(ConfirmedDraftProof, ReverificationFailure)

    var view: ActiveRequest {
        switch self {
        case .creating(let job): return .creating(job.draft.booking)
        case .checkingStatus(let capability): return .checkingStatus(capability.draft.booking)
        case .cancelling(let job):
            return .cancelling(reservation: job.record.reservation, booking: job.record.booking, resting: job.resting?.view)
        case .unknown(let capability): return .unknown(capability)
        case .notCreated(let resting): return .notCreated(resting.retry, lastDenial: resting.lastDenial)
        case .soldOut(let draft): return .soldOut(draft.booking)
        case .registrationClosed(let draft): return .registrationClosed(draft.booking)
        case .eligibilityLost(let draft, let reason): return .eligibilityLost(draft.booking, reason)
        }
    }

    var blocksNewCreate: Bool {
        switch self {
        case .creating, .checkingStatus, .cancelling, .unknown: return true
        case .notCreated, .soldOut, .registrationClosed, .eligibilityLost: return false
        }
    }

    var blocksCancel: Bool {
        switch self {
        case .creating, .checkingStatus, .cancelling: return true
        case .unknown, .notCreated, .soldOut, .registrationClosed, .eligibilityLost: return false
        }
    }

    var withoutFinishedResult: Pending? {
        switch self {
        case .soldOut, .registrationClosed, .eligibilityLost: return nil
        case .creating, .checkingStatus, .cancelling, .unknown, .notCreated: return self
        }
    }

    func holdsCapability(_ capability: ObjectIdentifier) -> Bool {
        switch self {
        case .unknown(let check): return ObjectIdentifier(check) == capability
        case .notCreated(let resting): return ObjectIdentifier(resting.retry) == capability
        case .creating, .checkingStatus, .cancelling, .soldOut, .registrationClosed, .eligibilityLost: return false
        }
    }
}

extension Optional where Wrapped == Pending {
    func withClosedResult(_ draft: ConfirmedDraftProof) -> Pending? {
        switch self {
        case nil, .soldOut?, .registrationClosed?, .eligibilityLost?: return .registrationClosed(draft)
        case .notCreated?, .creating?, .checkingStatus?, .cancelling?, .unknown?: return self
        }
    }
}
