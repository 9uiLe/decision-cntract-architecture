import DCAFoundation
public import EligibilityCore
public import Kernel

private let cancellationWindowMillis: Int64 = 24 * 60 * 60 * 1000

// 外部要求は呼び出し元ではなく Core の実行スコープ（アプリの寿命）で実行する。画面や ViewModel が破棄されても要求を捨てず、
// 結果は snapshot にだけ反映する。状態は Coordinator からだけ変え、Port の呼び出しは同期区間の外で行う。
public final class ReservationCore: AdmissionSource {
    private typealias Step<Result: Sendable> = Decision<CoreState, Operation, Result, Rejection>

    private enum Readiness {
        case ready(EligibilityProof)
        case notReady
    }

    private enum CreatePermission: Sendable {
        case granted
        case denied(CreateDenial)
    }

    private let catalog: Catalog
    private let port: any ReservationPort
    private let eligibility: any EligibilityAuthority
    private let clock: any Clock
    private let newRequestId: @Sendable () -> RequestId
    private let timeout: any OperationTimeout
    let scope = ExecutionScope()
    private let coordinator: Coordinator<CoreState, Operation, Rejection>
    private let published: Projection<CoreSnapshot>

    init(
        catalog: Catalog,
        port: any ReservationPort,
        eligibility: any EligibilityAuthority,
        clock: any Clock,
        newRequestId: @escaping @Sendable () -> RequestId,
        timeout: any OperationTimeout
    ) {
        self.catalog = catalog
        self.port = port
        self.eligibility = eligibility
        self.clock = clock
        self.newRequestId = newRequestId
        self.timeout = timeout
        coordinator = Coordinator(
            initial: CoreState(), scope: scope, policy: ReservationCore.policy, interruption: ReservationCore.interruption
        )
        published = coordinator.project { state in
            CoreSnapshot(draft: state.draft, request: state.request?.view, reservations: state.reservations)
        }
    }

    public var snapshot: CoreSnapshot { published.value }

    public func snapshots() -> AsyncStream<CoreSnapshot> { published.updates() }

    public func registrationGate(for workshop: Workshop) -> TimeGate { isRegistrationClosed(workshop) ? .closed : .open }

    public func cancellationGate(for workshop: Workshop) -> TimeGate { isCancellationClosed(workshop) ? .closed : .open }

    public func selectWorkshop(_ session: SessionId) -> Acceptance {
        guard let workshop = catalog.workshops.first(where: { $0.id == session }) else {
            return .rejected(.unknownWorkshop)
        }
        mutate { state in
            if state.draft.workshop?.id == session { return }
            state.draft = Draft(workshop: workshop, participants: [], confirmation: .unconfirmed)
            state.request = state.request?.withoutFinishedResult
        }
        return .accepted
    }

    public func toggleParticipant(_ participant: ParticipantId) -> Acceptance {
        guard catalog.participants.contains(where: { $0.id == participant }) else { return .rejected(.unknownParticipant) }
        return mutate { state in
            guard let workshop = state.draft.workshop else { return .rejected(.unknownWorkshop) }
            var toggled = state.draft.participants
            if let index = toggled.firstIndex(of: participant) {
                toggled.remove(at: index)
            } else {
                toggled.append(participant)
            }
            state.draft = Draft(workshop: workshop, participants: toggled, confirmation: .unconfirmed)
            state.request = state.request?.withoutFinishedResult
            return .accepted
        }
    }

    public func requestEligibility() -> Acceptance {
        let draft = coordinator.snapshot.draft
        guard let workshop = draft.workshop else { return .rejected(.unknownWorkshop) }
        let kind: QualificationKind
        switch workshop.requirement {
        case .notRequired: return .rejected(.qualificationNotRequired)
        case .required(let required): kind = required
        }
        if draft.participants.isEmpty { return .rejected(.noParticipants) }
        for participant in draft.participants {
            guard case .notReady = readiness(of: eligibility.status(participant: participant, kind: kind), participant, kind) else {
                continue
            }
            _ = eligibility.request(participant: participant, kind: kind)
        }
        return .accepted
    }

    public func confirmWithoutQualification() -> ConfirmOutcome {
        mutate { state in
            guard let workshop = state.draft.workshop else { return .noWorkshop }
            switch workshop.requirement {
            case .required: return .qualificationRequired
            case .notRequired: break
            }
            if state.draft.participants.isEmpty { return .emptyParticipants }
            let confirmed = ConfirmedDraftProof(
                workshop: workshop, participants: state.draft.participants, basis: .withoutQualification, proofs: []
            )
            state.draft = Draft(workshop: workshop, participants: state.draft.participants, confirmation: .confirmed(confirmed))
            return .confirmed(confirmed)
        }
    }

    public func confirmQualified() -> ConfirmOutcome {
        mutate { state in
            guard let workshop = state.draft.workshop else { return .noWorkshop }
            let kind: QualificationKind
            switch workshop.requirement {
            case .notRequired: return .qualificationNotRequired
            case .required(let required): kind = required
            }
            let participants = state.draft.participants
            if participants.isEmpty { return .emptyParticipants }
            var proofs: [EligibilityProof] = []
            var notReady: [ParticipantId] = []
            for participant in participants {
                switch readiness(of: eligibility.status(participant: participant, kind: kind), participant, kind) {
                case .ready(let proof): proofs.append(proof)
                case .notReady: notReady.append(participant)
                }
            }
            if !notReady.isEmpty { return .eligibilityNotMet(notReady) }
            let confirmed = ConfirmedDraftProof(
                workshop: workshop, participants: participants, basis: .withQualification(kind), proofs: proofs
            )
            state.draft = Draft(workshop: workshop, participants: participants, confirmation: .confirmed(confirmed))
            return .confirmed(confirmed)
        }
    }

    public func submit(_ confirmed: ConfirmedDraftProof) -> ReservationOperation<ReservationCreation> {
        start { [self] state in
            guard case .confirmed(let current) = state.draft.confirmation, current === confirmed else {
                return .reject(state.rejection(forUnmatched: ObjectIdentifier(confirmed)))
            }
            if state.request?.blocksNewCreate == true { return .reject(.busy) }
            if isRegistrationClosed(confirmed.workshop) {
                return .reject(.registrationClosed, change: { $0.changed { $0.request = $0.request.withClosedResult(confirmed) } })
            }
            let job = CreateJob(request: newRequestId(), draft: confirmed, trigger: ObjectIdentifier(confirmed), resting: nil)
            return create(job, accepted: state.changed { state in
                state.draft = Draft(workshop: state.draft.workshop, participants: state.draft.participants, confirmation: .unconfirmed)
                state.request = .creating(job)
            })
        }
    }

    public func checkStatus(_ capability: LookUpReservationCapability) -> ReservationOperation<ReservationLookup> {
        start { [self] state in
            guard case .unknown(let held)? = state.request, held === capability else {
                return .reject(state.rejection(forUnmatched: ObjectIdentifier(capability)))
            }
            return .start(
                kind: .checkStatus,
                key: nil,
                accepted: state.changed { $0.request = .checkingStatus(capability) },
                interrupted: { current, _ in current.changed { $0.request = .unknown(capability) } },
                run: { [self] running in
                    let port = port
                    let observation = await timeout.observe(unconfirmed: .failed) { await port.lookUpReservation(request: capability.request) }
                    try Task.checkCancellation()
                    let lookup = capability.lookup(after: observation)
                    return running.finish { $0.changed { $0.record(lookup) } } ? lookup : nil
                }
            )
        }
    }

    public func retry(_ capability: RetryReservationCapability) -> ReservationOperation<ReservationCreation> {
        start { [self] state in
            guard case .notCreated(let resting)? = state.request, resting.retry === capability else {
                return .reject(state.rejection(forUnmatched: ObjectIdentifier(capability)))
            }
            if isRegistrationClosed(capability.draft.workshop) { return .reject(.registrationClosed) }
            let job = CreateJob(request: newRequestId(), draft: capability.draft, trigger: ObjectIdentifier(capability), resting: resting)
            return create(job, accepted: state.changed { $0.request = .creating(job) })
        }
    }

    public func cancel(_ capability: CancelReservationCapability) -> Acceptance {
        let admission = coordinator.transact { [self] state -> Step<Void> in
            let record = state.reservations.lazy.compactMap { record -> ReservedRecord? in
                guard case .reserved(let reserved) = record, reserved.cancel === capability else { return nil }
                return reserved
            }.first
            guard let record else { return .reject(state.rejection(forUnmatched: ObjectIdentifier(capability))) }
            if state.request?.blocksCancel == true { return .reject(.busy) }
            if isCancellationClosed(record.booking.workshop) { return .reject(.cancellationClosed) }
            let job = CancelJob(record: record, trigger: ObjectIdentifier(capability), resting: state.request)
            return .start(
                kind: .cancel,
                key: nil,
                accepted: state.changed { $0.request = .cancelling(job) },
                interrupted: { current, sent in
                    current.changed { state in
                        if sent { state.apply(.noResponse, to: job) } else { state.request = job.resting }
                    }
                },
                run: { [self] running in
                    let port = port
                    let observation = await timeout.observe(unconfirmed: .noResponse) {
                        running.markSent()
                        return await port.cancelReservation(job.record.reservation)
                    }
                    try Task.checkCancellation()
                    running.finish { $0.changed { $0.apply(observation, to: job) } }
                }
            )
        }
        switch admission {
        case .accepted, .joined, .queued: return .accepted
        case .rejected(let reason): return .rejected(reason)
        case .refused(let refusal): return .rejected(ReservationCore.rejection(of: refusal))
        }
    }

    public func admission(reservation: ReservationId, participant: ParticipantId) async -> AdmissionLookup {
        let record = coordinator.snapshot.reservations.first { $0.reservation == reservation }
        guard let record else { return .unavailable(.notReserved) }
        let reserved: ReservedRecord
        switch record {
        case .cancelled: return .unavailable(.cancelled)
        case .reserved(let value): reserved = value
        }
        guard let admission = reserved.admissions.first(where: { $0.participant == participant }) else {
            return .unavailable(.notIncluded)
        }
        let port = port
        switch await timeout.observe(unconfirmed: .failed, { await port.lookUpUsage(reservation) }) {
        case .active: return recheckedAdmission(admission)
        case .cancelled: return .unavailable(.cancelled)
        case .notFound: return .unavailable(.notReserved)
        case .failed: return .unconfirmed
        }
    }

    private func recheckedAdmission(_ admission: ReservationAdmissionProof) -> AdmissionLookup {
        let reservation = admission.reservation
        let observedAt = clock.now()
        let state = coordinator.snapshot
        guard let record = state.reservations.first(where: { $0.reservation == reservation }) else {
            return .unavailable(.notReserved)
        }
        switch record {
        case .cancelled:
            return .unavailable(.cancelled)
        case .reserved:
            if case .cancelling(let job)? = state.request, job.record.reservation == reservation { return .unconfirmed }
            return .valid(CurrentAdmissionProof(record: admission, observedAt: observedAt))
        }
    }

    private func mutate<Result>(_ change: (inout CoreState) -> Result) -> Result {
        coordinator.update { state in
            var next = state
            let result = change(&next)
            return (next, result)
        }
    }

    // 受付票は run の中ではなく Coordinator が知らせる完了で完了させる。中断した操作の受付票も、中断時の状態を反映して
    // 保持を外した後に完了する。
    private func start<Result: Sendable>(_ decide: @escaping @Sendable (CoreState) -> Step<Result?>) -> ReservationOperation<Result> {
        switch coordinator.transact(decide) {
        case .accepted(let operation), .joined(let operation), .queued(let operation):
            let receipt = OperationReceipt<Result>()
            Task {
                switch await operation.value() {
                case .done(let result): receipt.complete(result)
                case .interrupted, .refused, .rejected: receipt.complete(nil)
                }
            }
            return .accepted(receipt)
        case .rejected(let reason):
            return .rejected(reason)
        case .refused(let refusal):
            return .rejected(ReservationCore.rejection(of: refusal))
        }
    }

    // 送信と再試行は同じ判断を通る。資格の再確認から戻った後で、受付終了を判定し直す。
    private func create(_ job: CreateJob, accepted: CoreState) -> Step<ReservationCreation?> {
        .start(
            kind: .create,
            key: nil,
            accepted: accepted,
            interrupted: { current, sent in
                current.changed { state in
                    if sent {
                        state.record(job.creation(after: .noResponse), of: job)
                    } else if let resting = job.resting {
                        state.request = .notCreated(resting)
                    } else {
                        state.record(job.creation(after: .notCreated), of: job)
                    }
                }
            },
            run: { [self] running in
                let permission = await permitCreate(job.draft)
                try Task.checkCancellation()
                let creation: ReservationCreation
                switch permission {
                case .denied(let denial):
                    creation = .denied(denial)
                case .granted:
                    let port = port
                    let observation = await timeout.observe(unconfirmed: .noResponse) {
                        running.markSent()
                        return await port.createReservation(
                            request: job.request, session: job.draft.workshop.id, participants: job.draft.participants
                        )
                    }
                    try Task.checkCancellation()
                    creation = job.creation(after: observation)
                }
                return running.finish { $0.changed { $0.record(creation, of: job) } } ? creation : nil
            }
        )
    }

    private func permitCreate(_ draft: ConfirmedDraftProof) async -> CreatePermission {
        var checkedAt: EpochMillis?
        if !draft.proofs.isEmpty {
            let startedAt = clock.now()
            switch await eligibility.verify(draft.proofs) {
            case .verified(let proofs):
                let finishedAt = clock.now()
                if !proofs.coverExactly(draft) { return .denied(.eligibilityLost(.targetMismatch)) }
                guard let common = proofs.commonCheckedAt(from: startedAt, to: finishedAt) else {
                    return .denied(.eligibilityLost(.unconfirmed))
                }
                checkedAt = common
            case .failed(let reason):
                return .denied(.eligibilityLost(reason))
            }
        }
        let closedAtCheck = checkedAt.map { $0 >= draft.workshop.start } ?? false
        return closedAtCheck || isRegistrationClosed(draft.workshop) ? .denied(.registrationClosed) : .granted
    }

    private func readiness(of status: EligibilityStatus, _ participant: ParticipantId, _ kind: QualificationKind) -> Readiness {
        switch status {
        case .notChecked, .checking: return .notReady
        case .settled(let outcome): return readiness(ofOutcome: outcome, participant, kind)
        }
    }

    private func readiness(ofOutcome outcome: EligibilityOutcome, _ participant: ParticipantId, _ kind: QualificationKind)
        -> Readiness
    {
        switch outcome {
        case .eligible(let proof):
            return proof.participant == participant && proof.kind == kind ? .ready(proof) : .notReady
        case .notHeld, .expired, .unknown:
            return .notReady
        }
    }

    private func isRegistrationClosed(_ workshop: Workshop) -> Bool { clock.now() >= workshop.start }

    private func isCancellationClosed(_ workshop: Workshop) -> Bool {
        clock.now().value >= workshop.start.value - cancellationWindowMillis
    }
}

extension Array where Element == EligibilityProof {
    fileprivate func commonCheckedAt(from startedAt: EpochMillis, to finishedAt: EpochMillis) -> EpochMillis? {
        let times = Set(map(\.checkedAt))
        guard times.count == 1, let checkedAt = times.first else { return nil }
        return checkedAt >= startedAt && checkedAt <= finishedAt ? checkedAt : nil
    }

    fileprivate func coverExactly(_ draft: ConfirmedDraftProof) -> Bool {
        var kind: QualificationKind?
        if case .required(let required) = draft.workshop.requirement { kind = required }
        return count == draft.participants.count
            && Set(map(\.participant)) == Set(draft.participants)
            && allSatisfy { $0.kind == kind }
    }
}
