import Kernel

extension CoreState {
    func rejection(forUnmatched trigger: ObjectIdentifier) -> Rejection {
        let duplicate: Bool
        switch request {
        case .creating(let job)?: duplicate = job.trigger == trigger
        case .checkingStatus(let capability)?: duplicate = ObjectIdentifier(capability) == trigger
        case .cancelling(let job)?: duplicate = job.trigger == trigger || job.resting?.holdsCapability(trigger) == true
        case .unknown?, .notCreated?, .soldOut?, .registrationClosed?, .eligibilityLost?, nil: duplicate = false
        }
        return duplicate ? .busy : .stale
    }

    mutating func record(_ creation: ReservationCreation, of job: CreateJob) {
        switch creation {
        case .reserved(let record): recordReserved(record)
        case .unknown(let capability): request = .unknown(capability)
        case .notCreated(let capability): request = .notCreated(RestingNotCreated(retry: capability, lastDenial: nil))
        case .soldOut: request = .soldOut(job.draft)
        case .denied(let denial): request = job.deniedBy(denial)
        }
    }

    mutating func record(_ lookup: ReservationLookup) {
        switch lookup {
        case .reserved(let record): recordReserved(record)
        case .unknown(let capability): request = .unknown(capability)
        case .notCreated(let capability): request = .notCreated(RestingNotCreated(retry: capability, lastDenial: nil))
        }
    }

    mutating func apply(_ observation: CancelObservation, to job: CancelJob) {
        let reservation = job.record.reservation
        request = job.resting
        switch observation {
        case .cancelled:
            replaceRecord(reservation, with: .cancelled(reservation: reservation, booking: job.record.booking))
        case .declined:
            replaceRecord(reservation, with: .reserved(job.record.withCancelFailure(.declined)))
        case .noResponse:
            replaceRecord(reservation, with: .reserved(job.record.withCancelFailure(.noResponse)))
        }
    }

    private mutating func recordReserved(_ record: ReservedRecord) {
        request = nil
        reservations.append(.reserved(record))
    }

    private mutating func replaceRecord(_ reservation: ReservationId, with replacement: ReservationRecord) {
        reservations = reservations.map { $0.reservation == reservation ? replacement : $0 }
    }
}

// Capability は参照で照合する。操作の結果として返す Capability と状態に記録する Capability を同じインスタンスにするため、結果を先に作ってから記録する。
extension CreateJob {
    func creation(after observation: CreateObservation) -> ReservationCreation {
        switch observation {
        case .created(let reservation): return .reserved(ReservedRecord(reserving: reservation, draft.booking))
        case .full: return .soldOut
        case .notCreated: return .notCreated(RetryReservationCapability(draft: draft))
        case .noResponse: return .unknown(LookUpReservationCapability(request: request, draft: draft))
        }
    }

    func deniedBy(_ denial: CreateDenial) -> Pending {
        if let resting { return .notCreated(RestingNotCreated(retry: resting.retry, lastDenial: denial)) }
        switch denial {
        case .registrationClosed: return .registrationClosed(draft)
        case .eligibilityLost(let reason): return .eligibilityLost(draft, reason)
        }
    }
}

extension LookUpReservationCapability {
    func lookup(after observation: LookupObservation) -> ReservationLookup {
        switch observation {
        case .found(let reservation): return .reserved(ReservedRecord(reserving: reservation, draft.booking))
        case .notCreated: return .notCreated(RetryReservationCapability(draft: draft))
        case .notFound, .failed: return .unknown(LookUpReservationCapability(request: request, draft: draft))
        }
    }
}

extension ReservedRecord {
    fileprivate init(reserving reservation: ReservationId, _ booking: Booking) {
        let admissions = booking.participants.map {
            ReservationAdmissionProof(
                reservation: reservation, participant: $0, session: booking.workshop.id,
                start: booking.workshop.start, basis: booking.basis
            )
        }
        self.init(
            reservation: reservation, booking: booking, cancel: CancelReservationCapability(reservation: reservation),
            lastCancelFailure: nil, admissions: admissions
        )
    }

    fileprivate func withCancelFailure(_ failure: CancelFailure) -> ReservedRecord {
        ReservedRecord(
            reservation: reservation, booking: booking, cancel: CancelReservationCapability(reservation: reservation),
            lastCancelFailure: failure, admissions: admissions
        )
    }
}
