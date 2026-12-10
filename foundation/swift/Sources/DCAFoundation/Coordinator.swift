import os

// 前提の照合、競合の解決、進行状態の確保を一つの同期区間で行う。Core の状態はこの型からだけ変える。
// Core が個別にロックや actor を使うと、await をまたいで照合と確保が離れる書き方を許してしまう。
public final class Coordinator<S: Sendable, K: Hashable & Sendable, E: Sendable>: Sendable {
    private final class Entry: Sendable {
        let kind: K
        let key: (any Hashable & Sendable)?
        let result: (any Sendable)?
        let hold: Hold?
        let task = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

        init(kind: K, key: (any Hashable & Sendable)?, result: (any Sendable)?, hold: Hold?) {
            self.kind = kind
            self.key = key
            self.result = result
            self.hold = hold
        }
    }

    private enum Step<R: Sendable> {
        case finished(Admission<R, E>)
        case launch(Entry, OperationResult<R, E>, Running<S>, Decision<S, K, R, E>)
    }

    private struct Inner {
        var state: S {
            didSet { projections.forEach { $0(state) } }
        }
        var entries: [Entry] = []
        var revoked: Set<ObjectIdentifier> = []
        var projections: [@Sendable (S) -> Void] = []
    }

    private let inner: OSAllocatedUnfairLock<Inner>
    private let scope: ExecutionScope
    private let policyOf: @Sendable (_ held: K, _ incoming: K) -> ConflictPolicy
    private let interruptionOf: @Sendable (K) -> Interruption

    public init(
        initial: S,
        scope: ExecutionScope,
        policy: @escaping @Sendable (_ held: K, _ incoming: K) -> ConflictPolicy,
        interruption: @escaping @Sendable (K) -> Interruption
    ) {
        inner = OSAllocatedUnfairLock(initialState: Inner(state: initial))
        self.scope = scope
        policyOf = policy
        interruptionOf = interruption
    }

    public var snapshot: S { inner.withLockUnchecked { $0.state } }

    // 公開する状態を、状態の変更と同じ同期区間で作り直す。区間の外で作ると、別の変更と順序が入れ替わる。
    public func project<V: Sendable>(_ view: @escaping @Sendable (S) -> V) -> Projection<V> {
        inner.withLockUnchecked { inner in
            let projection = Projection(view(inner.state))
            inner.projections.append { projection.publish(view($0)) }
            return projection
        }
    }

    public func isHeld(_ hold: Hold) -> Bool {
        inner.withLock { inner in
            !inner.revoked.contains(ObjectIdentifier(hold)) && inner.entries.contains { $0.hold === hold }
        }
    }

    @discardableResult
    public func release(_ hold: Hold, _ next: (S) -> S) -> Bool {
        inner.withLockUnchecked { inner in
            guard let index = inner.entries.firstIndex(where: { $0.hold === hold }) else { return false }
            inner.entries.remove(at: index)
            inner.state = next(inner.state)
            return true
        }
    }

    // 操作を始めずに状態だけを変える。照合と更新を、操作の受理と同じ同期区間で行う。
    public func update<R>(_ change: (S) -> (S, R)) -> R {
        inner.withLockUnchecked { inner in
            let (next, result) = change(inner.state)
            inner.state = next
            return result
        }
    }

    public func transact<R: Sendable>(_ decide: @escaping @Sendable (S) -> Decision<S, K, R, E>) -> Admission<R, E> {
        var superseded: [Entry] = []
        let step: Step<R> = inner.withLockUnchecked { inner in
            guard scope.isActive else { return .finished(.refused(.scopeEnded)) }
            let decision = decide(inner.state)
            let kind: K
            var key: (any Hashable & Sendable)?
            let consumes: Hold?
            switch decision {
            case let .reject(reason, change):
                inner.state = change(inner.state)
                return .finished(.rejected(reason))
            case let .start(startKind, startKey, _, _, startConsumes, _):
                kind = startKind
                key = startKey
                consumes = startConsumes
            case let .keep(keepKind, _, _, keepConsumes):
                kind = keepKind
                consumes = keepConsumes
            }
            let consumed = consumes.flatMap { entry(holding: $0, in: inner) }
            if consumes != nil, consumed == nil { return .finished(.refused(.stale)) }
            var replaced: [Entry] = []
            for held in inner.entries {
                if held === consumed { continue }
                switch policyOf(held.kind, kind) {
                case .rejectNew:
                    return .finished(.refused(.busy))
                case .join:
                    if held.kind == kind, sameKey(held.key, key), let shared = held.result as? OperationResult<R, E> {
                        return .finished(.joined(shared))
                    }
                    return .finished(.refused(.busy))
                case .enqueue:
                    guard let waitFor = held.result as? any Awaitable else { return .finished(.refused(.busy)) }
                    return .finished(enqueue(after: waitFor, decide))
                case .preferNew:
                    replaced.append(held)
                case .both:
                    break
                }
            }
            switch decision {
            case let .reject(reason, _):
                return .finished(.rejected(reason))
            case let .keep(keepKind, accepted, result, _):
                let hold = Hold()
                register(Entry(kind: keepKind, key: nil, result: nil, hold: hold), in: &inner, consuming: consumed, replacing: replaced)
                superseded = replaced
                inner.state = accepted(hold)
                return .finished(.accepted(OperationResult(.done(result(hold)))))
            case let .start(startKind, startKey, accepted, _, _, _):
                let result = OperationResult<R, E>()
                let entry = Entry(kind: startKind, key: startKey, result: result, hold: nil)
                register(entry, in: &inner, consuming: consumed, replacing: replaced)
                superseded = replaced
                inner.state = accepted
                let running = Running<S>(
                    settler: { [weak self] next in self?.settle(entry, next) ?? false },
                    finisher: { [weak self] next in self?.conclude(entry, next) ?? false }
                )
                return .launch(entry, result, running, decision)
            }
        }
        superseded.forEach { held in held.task.withLock { $0 }?.cancel() }
        switch step {
        case let .finished(admission):
            return admission
        case let .launch(entry, result, running, decision):
            launch(entry, result, running, decision)
            return .accepted(result)
        }
    }

    private func launch<R: Sendable>(_ entry: Entry, _ result: OperationResult<R, E>, _ running: Running<S>, _ decision: Decision<S, K, R, E>) {
        guard case let .start(kind, _, _, interrupted, _, run) = decision else { return }
        let interruption = interruptionOf(kind)
        let task = Task { [self] in
            var produced: R?
            do {
                if interruption == .runToCompletion {
                    produced = try await Task { try await run(running) }.value
                } else {
                    produced = try await run(running)
                }
            } catch {}
            finish(entry, result, produced, interruption, interrupted, running)
        }
        entry.task.withLock { $0 = task }
        let superseded = inner.withLock { inner in !inner.entries.contains { $0 === entry } }
        if superseded || !scope.register(ObjectIdentifier(entry), task) {
            task.cancel()
        }
    }

    // 保持を外すのと同じ同期区間で完了を知らせる。区間の外で先に知らせると、待っていた側の直後の操作が
    // 終わった操作と競合する。Swift では待っていた側が別の実行単位で再開するため、この誤りはテストで
    // ほとんど再現しない。順序はテストではなくこの構造で守る。
    private func finish<R: Sendable>(
        _ entry: Entry,
        _ result: OperationResult<R, E>,
        _ produced: R?,
        _ interruption: Interruption,
        _ interrupted: @Sendable (S, Bool) -> S,
        _ running: Running<S>
    ) {
        scope.unregister(ObjectIdentifier(entry))
        let sent = interruption == .keepUnknown && running.sent
        inner.withLockUnchecked { inner in
            let stillHeld = inner.entries.contains { $0 === entry }
            inner.entries.removeAll { $0 === entry }
            if produced == nil, stillHeld, interruption != .runToCompletion {
                inner.state = interrupted(inner.state, sent)
            }
            if let produced {
                result.complete(.done(produced))
            } else {
                result.complete(.interrupted)
            }
        }
    }

    // 順に実行する操作は、先の操作が終わってから前提を照合し直す。待つ間に前提が古くなるため。
    private func enqueue<R: Sendable>(after held: any Awaitable, _ decide: @escaping @Sendable (S) -> Decision<S, K, R, E>) -> Admission<R, E> {
        let result = OperationResult<R, E>()
        Task { [self] in
            await held.wait()
            switch transact(decide) {
            case let .refused(reason): result.complete(.refused(reason))
            case let .rejected(reason): result.complete(.rejected(reason))
            case let .accepted(next), let .joined(next), let .queued(next): result.complete(await next.value())
            }
        }
        return .queued(result)
    }

    private func entry(holding hold: Hold, in inner: Inner) -> Entry? {
        guard !inner.revoked.contains(ObjectIdentifier(hold)) else { return nil }
        return inner.entries.first { $0.hold === hold }
    }

    // 保持の消費と置き換えは、受理が確定した時点で、新しい操作の登録と同じ同期区間で行う。
    // 競合の判定中に確定すると、Busy や順番待ちで操作が始まらなくても、保持と置き換え対象が失われる。
    private func register(_ entry: Entry, in inner: inout Inner, consuming consumed: Entry?, replacing replaced: [Entry]) {
        if let consumed { inner.entries.removeAll { $0 === consumed } }
        for held in replaced {
            inner.entries.removeAll { $0 === held }
            if let hold = held.hold { inner.revoked.insert(ObjectIdentifier(hold)) }
            (held.result as? any Interruptible)?.interrupt()
        }
        inner.entries.append(entry)
    }

    private func conclude(_ entry: Entry, _ next: @Sendable (S) -> S) -> Bool {
        inner.withLockUnchecked { inner in
            guard inner.entries.contains(where: { $0 === entry }) else { return false }
            inner.entries.removeAll { $0 === entry }
            inner.state = next(inner.state)
            return true
        }
    }

    // 応答は、その操作がいまも保持されているときだけ反映する。破棄された操作の遅い応答は捨てる。
    private func settle(_ entry: Entry, _ next: @Sendable (S) -> S) -> Bool {
        inner.withLockUnchecked { inner in
            guard inner.entries.contains(where: { $0 === entry }) else { return false }
            inner.state = next(inner.state)
            return true
        }
    }
}

private func sameKey(_ lhs: (any Hashable & Sendable)?, _ rhs: (any Hashable & Sendable)?) -> Bool {
    switch (lhs, rhs) {
    case (nil, nil): true
    case let (lhs?, rhs?): AnyHashable(lhs) == AnyHashable(rhs)
    default: false
    }
}

protocol Awaitable: Sendable {
    func wait() async
}

protocol Interruptible: Sendable {
    func interrupt()
}

extension OperationResult: Awaitable, Interruptible {
    func wait() async {
        _ = await value()
    }

    func interrupt() {
        complete(.interrupted)
    }
}
