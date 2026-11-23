import Kernel

extension CoreState {
    func rejection(forUnmatched trigger: ObjectIdentifier) -> Rejection {
        let duplicate: Bool
        switch request {
        case .creating(let job)?: duplicate = job.trigger == trigger
        case .checkingStatus(_, let ticket)?: duplicate = ObjectIdentifier(ticket) == trigger
        case .cancelling(let job)?: duplicate = job.trigger == trigger || job.resting?.holdsTicket(trigger) == true
        case .unknown?, .notCreated?, .soldOut?, .registrationClosed?, .eligibilityLost?, nil: duplicate = false
        }
        return duplicate ? .busy : .stale
    }

    mutating func apply(_ observation: CreateObservation, to job: CreateJob) -> ReservationCreation {
        switch observation {
        case .created(let reservation): return .reserved(recordReserved(reservation, job.draft.booking))
        case .full:
            request = .soldOut(job.draft)
            return .soldOut
        case .notCreated: return .notCreated(recordNotCreated(job.draft))
        case .noResponse: return .unknown(recordUnknown(job.request, job.draft))
        }
    }

    mutating func apply(_ observation: LookupObservation, to ticket: StatusCheckTicket) -> ReservationLookup {
        switch observation {
        case .found(let reservation): return .reserved(recordReserved(reservation, ticket.draft.booking))
        case .notCreated: return .notCreated(recordNotCreated(ticket.draft))
        case .notFound, .failed: return .unknown(recordUnknown(ticket.request, ticket.draft))
        }
    }

    private mutating func recordNotCreated(_ draft: ConfirmedDraft) -> RetryTicket {
        let ticket = RetryTicket(draft: draft)
        request = .notCreated(RestingNotCreated(retry: ticket, lastDenial: nil))
        return ticket
    }

    private mutating func recordUnknown(_ id: RequestId, _ draft: ConfirmedDraft) -> StatusCheckTicket {
        let ticket = StatusCheckTicket(request: id, draft: draft)
        request = .unknown(ticket)
        return ticket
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

    private mutating func recordReserved(_ reservation: ReservationId, _ booking: Booking) -> ReservedRecord {
        request = nil
        let admissions = booking.participants.map {
            ReservationAdmission(
                reservation: reservation, participant: $0, session: booking.workshop.id,
                start: booking.workshop.start, basis: booking.basis
            )
        }
        let record = ReservedRecord(
            reservation: reservation, booking: booking, cancel: CancelTicket(reservation: reservation),
            lastCancelFailure: nil, admissions: admissions
        )
        reservations.append(.reserved(record))
        return record
    }

    private mutating func replaceRecord(_ reservation: ReservationId, with replacement: ReservationRecord) {
        reservations = reservations.map { $0.reservation == reservation ? replacement : $0 }
    }
}

extension ReservedRecord {
    fileprivate func withCancelFailure(_ failure: CancelFailure) -> ReservedRecord {
        ReservedRecord(
            reservation: reservation, booking: booking, cancel: CancelTicket(reservation: reservation),
            lastCancelFailure: failure, admissions: admissions
        )
    }
}
