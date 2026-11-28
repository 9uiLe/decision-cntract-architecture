import DCAFoundation
import Kernel
import os
public import ReservationCore

private let opensBeforeStartMillis: Int64 = 30 * 60 * 1000
private let closesAfterStartMillis: Int64 = 15 * 60 * 1000

public final class CheckInCore: Sendable {
    private typealias Entries = [CheckInKey: ParticipantCheckIn]

    private enum Operation: Hashable, Sendable { case checkIn, checkStatus }

    private let source: any AdmissionSource
    private let port: any CheckInPort
    private let clock: any Clock
    private let newAttemptId: @Sendable () -> CheckInAttemptId
    private let timeout: any OperationTimeout
    let scope = ExecutionScope()
    private let coordinator: Coordinator<Entries, Operation, CheckInRejection>
    private let published: Projection<CheckInSnapshot>

    init(
        source: any AdmissionSource,
        port: any CheckInPort,
        clock: any Clock,
        newAttemptId: @escaping @Sendable () -> CheckInAttemptId,
        timeout: any OperationTimeout
    ) {
        self.source = source
        self.port = port
        self.clock = clock
        self.newAttemptId = newAttemptId
        self.timeout = timeout
        coordinator = Coordinator(initial: [:], scope: scope, policy: CheckInCore.policy, interruption: CheckInCore.interruption)
        published = coordinator.project { CheckInSnapshot(entries: $0) }
    }

    public var snapshot: CheckInSnapshot { published.value }

    public func snapshots() -> AsyncStream<CheckInSnapshot> { published.updates() }

    public func window(for admission: ReservationAdmissionProof) -> CheckInWindow { window(at: admission.start) }

    public func checkIn(_ admission: ReservationAdmissionProof) -> CheckInAcceptance {
        begin(CheckInKey(reservation: admission.reservation, participant: admission.participant), admission) { current in
            switch current {
            case nil, .notAdmitted?: return nil
            case .processing?: return .busy
            case .checkedIn?: return .alreadyCheckedIn
            case .unknown?, .notCreated?: return .unresolved
            }
        }
    }

    public func retry(_ capability: RetryCheckInCapability) -> CheckInAcceptance {
        let admission = capability.admission
        return begin(CheckInKey(reservation: admission.reservation, participant: admission.participant), admission) { current in
            switch current {
            case .notCreated(let held)?: return held === capability ? nil : .stale
            case .processing?: return .busy
            case nil, .checkedIn?, .unknown?, .notAdmitted?: return .stale
            }
        }
    }

    public func checkStatus(_ capability: LookUpCheckInCapability) -> CheckInAcceptance {
        let admission = capability.admission
        let key = CheckInKey(reservation: admission.reservation, participant: admission.participant)
        return transact { [self] entries in
            guard case .unknown(let held)? = entries[key], held === capability else {
                if case .processing? = entries[key] { return .reject(.busy) }
                return .reject(.stale)
            }
            return .start(
                kind: .checkStatus,
                key: key,
                accepted: entries.setting(key, .processing(.lookingUp)),
                interrupted: { current, _ in current.setting(key, .unknown(capability)) },
                run: { [self] running in
                    let port = port
                    let observation = await timeout.observe(unconfirmed: .failed) { await port.lookUpCheckIn(attempt: capability.attempt) }
                    try Task.checkCancellation()
                    let next: ParticipantCheckIn
                    switch observation {
                    case .found: next = .checkedIn
                    case .notCreated: next = .notCreated(RetryCheckInCapability(admission: admission))
                    case .notFound, .failed: next = .unknown(LookUpCheckInCapability(attempt: capability.attempt, admission: admission))
                    }
                    running.finish { $0.setting(key, next) }
                }
            )
        }
    }

    private func begin(
        _ key: CheckInKey,
        _ admission: ReservationAdmissionProof,
        _ precondition: @escaping @Sendable (ParticipantCheckIn?) -> CheckInRejection?
    ) -> CheckInAcceptance {
        transact { [self] entries in
            let current = entries[key]
            if let rejection = precondition(current) { return .reject(rejection) }
            switch window(at: admission.start) {
            case .notYetOpen: return .reject(.notYetOpen)
            case .closed: return .reject(.closed)
            case .open: break
            }
            let sent = OSAllocatedUnfairLock<LookUpCheckInCapability?>(initialState: nil)
            return .start(
                kind: .checkIn,
                key: key,
                accepted: entries.setting(key, .processing(.confirmingReservation)),
                interrupted: { now, _ in
                    if let capability = sent.withLock({ $0 }) { return now.setting(key, .unknown(capability)) }
                    if case .notCreated(let retry)? = current { return now.setting(key, .notCreated(retry)) }
                    return now.setting(key, .notAdmitted(.reservationUnconfirmed))
                },
                run: { [self] running in
                    try await proceed(key, requested: admission, running) { capability in
                        sent.withLock { $0 = capability }
                        running.markSent()
                    }
                }
            )
        }
    }

    private func transact(_ decide: @escaping @Sendable (Entries) -> Decision<Entries, Operation, Void, CheckInRejection>)
        -> CheckInAcceptance
    {
        switch coordinator.transact(decide) {
        case .accepted, .joined, .queued: return .accepted
        case .rejected(let reason): return .rejected(reason)
        case .refused(let refusal): return .rejected(CheckInCore.rejection(of: refusal))
        }
    }

    // 予約の照会を待つ間に受付時間が終わることがある。照会の後で、受付を作る前に時刻を判定し直す。
    private func proceed(
        _ key: CheckInKey,
        requested: ReservationAdmissionProof,
        _ running: Running<Entries>,
        onSending: @escaping @Sendable (LookUpCheckInCapability) -> Void
    ) async throws {
        let askedAt = clock.now()
        let lookup = await source.admission(reservation: key.reservation, participant: key.participant)
        try Task.checkCancellation()
        let answeredAt = clock.now()
        let current: CurrentAdmissionProof
        switch lookup {
        case .valid(let value): current = value
        case .unavailable(let reason): return deny(key, .reservationUnavailable(reason), running)
        case .unconfirmed: return deny(key, .reservationUnconfirmed, running)
        }
        let admission = current.record
        guard admission.isFor(key, requested) else { return deny(key, .wrongTarget, running) }
        guard current.observedAt >= askedAt, current.observedAt <= answeredAt else {
            return deny(key, .reservationUnconfirmed, running)
        }
        switch window(at: admission.start) {
        case .notYetOpen: return deny(key, .notYetOpen, running)
        case .closed: return deny(key, .closed, running)
        case .open: break
        }
        guard running.settle({ $0.setting(key, .processing(.recording)) }) else { return }
        let attempt = newAttemptId()
        let lookUpCapability = LookUpCheckInCapability(attempt: attempt, admission: admission)
        let port = port
        let observation = await timeout.observe(unconfirmed: .noResponse) {
            onSending(lookUpCapability)
            return await port.createCheckIn(attempt: attempt, reservation: key.reservation, participant: key.participant)
        }
        try Task.checkCancellation()
        let next: ParticipantCheckIn
        switch observation {
        case .recorded, .alreadyRecorded: next = .checkedIn
        case .notCreated: next = .notCreated(RetryCheckInCapability(admission: admission))
        case .noResponse: next = .unknown(lookUpCapability)
        }
        running.finish { $0.setting(key, next) }
    }

    private func deny(_ key: CheckInKey, _ denial: Denial, _ running: Running<Entries>) {
        running.finish { $0.setting(key, .notAdmitted(denial)) }
    }

    private func window(at start: EpochMillis) -> CheckInWindow {
        let now = clock.now().value
        if now < start.value - opensBeforeStartMillis { return .notYetOpen }
        if now >= start.value + closesAfterStartMillis { return .closed }
        return .open
    }

    // 予約と参加者の組ごとに独立して進める。同じ組の重複は受付の判断が Busy として断る。
    private static func policy(held: Operation, incoming: Operation) -> ConflictPolicy {
        switch held {
        case .checkIn, .checkStatus:
            switch incoming {
            case .checkIn, .checkStatus: return .both
            }
        }
    }

    private static func interruption(of operation: Operation) -> Interruption {
        switch operation {
        case .checkIn: return .keepUnknown
        case .checkStatus: return .release
        }
    }

    // 実行スコープはアプリの寿命と同じで、終えるのはテストだけ。公開する拒否の理由を増やさず、受け付けないことを Busy で表す。
    private static func rejection(of refusal: Refusal) -> CheckInRejection {
        switch refusal {
        case .busy, .scopeEnded: return .busy
        case .stale: return .stale
        }
    }
}

extension Dictionary where Key == CheckInKey, Value == ParticipantCheckIn {
    fileprivate func setting(_ key: CheckInKey, _ status: ParticipantCheckIn) -> Self {
        var next = self
        next[key] = status
        return next
    }
}

extension ReservationAdmissionProof {
    fileprivate func isFor(_ key: CheckInKey, _ requested: ReservationAdmissionProof) -> Bool {
        reservation == key.reservation && participant == key.participant && session == requested.session
    }
}
