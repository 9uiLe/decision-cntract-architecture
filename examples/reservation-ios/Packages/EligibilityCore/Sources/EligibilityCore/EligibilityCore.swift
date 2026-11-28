import DCAFoundation
public import Kernel

// 期限の判定は status と verify の二か所に限り、利用する Core には複製させない。
public final class EligibilityCore: EligibilityAuthority {
    private struct Entry: Sendable {
        let operation: UInt64
        let phase: Phase

        var isChecking: Bool {
            if case .checking = phase { return true }
            return false
        }
    }

    private enum Phase: Sendable {
        case checking
        case settled(EligibilityOutcome)
    }

    private struct State: Sendable {
        var lastOperation: UInt64 = 0
        var entries: [EligibilityKey: Entry] = [:]

        func settling(_ key: EligibilityKey, _ operation: UInt64, _ observation: QualificationObservation, at checkedAt: EpochMillis)
            -> State
        {
            var next = self
            next.entries[key] = Entry(operation: operation, phase: .settled(EligibilityCore.outcome(of: key, observation, at: checkedAt)))
            return next
        }
    }

    private enum Operation: Hashable, Sendable { case check }

    private let port: any EligibilityPort
    private let clock: any Clock
    private let timeout: any OperationTimeout
    let scope = ExecutionScope()
    private let coordinator: Coordinator<State, Operation, EligibilityRequestRejection>
    private let published: Projection<EligibilitySnapshot>

    init(port: any EligibilityPort, clock: any Clock, timeout: any OperationTimeout) {
        self.port = port
        self.clock = clock
        self.timeout = timeout
        coordinator = Coordinator(
            initial: State(), scope: scope, policy: EligibilityCore.policy, interruption: EligibilityCore.interruption
        )
        published = coordinator.project { state in EligibilityCore.snapshot(of: state.entries, at: clock.now()) }
    }

    // 期限は読み取る時刻で判定する。購読で受けた値は再読込の合図にとどめ、表示する値はこの読み取りから得る。
    public var snapshot: EligibilitySnapshot {
        EligibilityCore.snapshot(of: coordinator.snapshot.entries, at: clock.now())
    }

    private static func snapshot(of entries: [EligibilityKey: Entry], at now: EpochMillis) -> EligibilitySnapshot {
        EligibilitySnapshot(statuses: entries.mapValues { status(of: $0, at: now) })
    }

    public func snapshots() -> AsyncStream<EligibilitySnapshot> { published.updates() }

    public func status(participant: ParticipantId, kind: QualificationKind) -> EligibilityStatus {
        let entry = coordinator.snapshot.entries[EligibilityKey(participant: participant, kind: kind)]
        return EligibilityCore.status(of: entry, at: clock.now())
    }

    public func request(participant: ParticipantId, kind: QualificationKind) -> EligibilityRequestAcceptance {
        let key = EligibilityKey(participant: participant, kind: kind)
        let admission = coordinator.transact { [self] state -> Decision<State, Operation, Void, EligibilityRequestRejection> in
            if state.entries[key]?.isChecking == true { return .reject(.busy) }
            var accepted = state
            accepted.lastOperation += 1
            let operation = accepted.lastOperation
            accepted.entries[key] = Entry(operation: operation, phase: .checking)
            return .start(
                kind: .check,
                key: key,
                accepted: accepted,
                interrupted: { [self] current, _ in current.settling(key, operation, .unavailable, at: clock.now()) },
                run: { [self] running in
                    let observation = await fetch(key)
                    try Task.checkCancellation()
                    let checkedAt = clock.now()
                    running.finish { $0.settling(key, operation, observation, at: checkedAt) }
                }
            )
        }
        switch admission {
        case .accepted, .joined, .queued: return .accepted
        case .rejected(let reason): return .rejected(reason)
        case .refused(let refusal): return .rejected(EligibilityCore.rejection(of: refusal))
        }
    }

    public func verify(_ certificates: [EligibilityCertificate]) async -> Reverification {
        let keys = certificates.map { EligibilityKey(participant: $0.participant, kind: $0.kind) }
        if Set(keys).count != keys.count { return .failed(.targetMismatch) }
        let previous = coordinator.snapshot.entries
        var observations: [QualificationObservation] = []
        for key in keys { observations.append(await fetch(key)) }
        let decidedAt = clock.now()
        let observed = observations
        coordinator.update { state in
            var next = state
            for (index, key) in keys.enumerated() {
                let current = next.entries[key]
                guard current?.operation == previous[key]?.operation, current?.isChecking != true else { continue }
                next.lastOperation += 1
                next.entries[key] = Entry(
                    operation: next.lastOperation,
                    phase: .settled(EligibilityCore.outcome(of: key, observed[index], at: decidedAt))
                )
            }
            return (next, ())
        }
        var refreshed: [EligibilityCertificate] = []
        for (index, certificate) in certificates.enumerated() {
            if decidedAt >= certificate.expiresAt { return .failed(.expired) }
            switch observations[index] {
            case .held(let expiresAt):
                if decidedAt >= expiresAt { return .failed(.expired) }
                refreshed.append(EligibilityCertificate(
                    participant: certificate.participant, kind: certificate.kind, checkedAt: decidedAt, expiresAt: expiresAt
                ))
            case .notHeld:
                return .failed(.notHeld)
            case .unavailable:
                return .failed(.unconfirmed)
            }
        }
        return .verified(refreshed)
    }

    private func fetch(_ key: EligibilityKey) async -> QualificationObservation {
        let port = port
        return await timeout.observe(unconfirmed: .unavailable) {
            await port.fetchQualification(participant: key.participant, kind: key.kind)
        }
    }

    // (参加者, 資格の種別) ごとに独立して確認する。同じ組の重複は受付の判断が Busy として断る。
    private static func policy(held: Operation, incoming: Operation) -> ConflictPolicy {
        switch (held, incoming) {
        case (.check, .check): return .both
        }
    }

    private static func interruption(of operation: Operation) -> Interruption {
        switch operation {
        case .check: return .release
        }
    }

    // 実行スコープはアプリの寿命と同じで、終えるのはテストだけ。公開する拒否の理由を増やさず、受け付けないことを Busy で表す。
    private static func rejection(of refusal: Refusal) -> EligibilityRequestRejection {
        switch refusal {
        case .busy, .stale, .scopeEnded: return .busy
        }
    }

    private static func outcome(of key: EligibilityKey, _ observation: QualificationObservation, at checkedAt: EpochMillis)
        -> EligibilityOutcome
    {
        switch observation {
        case .held(let expiresAt):
            guard checkedAt < expiresAt else { return .expired }
            return .eligible(EligibilityCertificate(
                participant: key.participant, kind: key.kind, checkedAt: checkedAt, expiresAt: expiresAt
            ))
        case .notHeld: return .notHeld
        case .unavailable: return .unknown
        }
    }

    private static func status(of entry: Entry?, at now: EpochMillis) -> EligibilityStatus {
        guard let entry else { return .notChecked }
        switch entry.phase {
        case .checking:
            return .checking
        case .settled(let outcome):
            if case .eligible(let certificate) = outcome, now >= certificate.expiresAt { return .settled(.expired) }
            return .settled(outcome)
        }
    }
}
