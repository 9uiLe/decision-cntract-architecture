import os

// 初回配信と状態更新は同じロックで順序を保つ。購読キャンセルが通知と競合しても、
// キャンセル側は購読者のロックだけを取り、通知はそのロックの外で行う。
public final class Store<State: Sendable, Snapshot: Sendable>: Sendable {
    private struct Inner: Sendable {
        var state: State
        var snapshot: Snapshot
    }

    private struct Subscribers: Sendable {
        var continuations: [UInt64: AsyncStream<Snapshot>.Continuation] = [:]
        var lastId: UInt64 = 0
    }

    private let inner: OSAllocatedUnfairLock<Inner>
    private let subscribers = OSAllocatedUnfairLock(initialState: Subscribers())
    private let project: @Sendable (State) -> Snapshot

    public init(_ initial: State, project: @escaping @Sendable (State) -> Snapshot) {
        self.project = project
        inner = OSAllocatedUnfairLock(initialState: Inner(state: initial, snapshot: project(initial)))
    }

    public var snapshot: Snapshot { inner.withLock { $0.snapshot } }

    public func read<R: Sendable>(_ body: @Sendable (State) -> R) -> R {
        inner.withLock { body($0.state) }
    }

    public func mutate<R: Sendable>(_ body: @Sendable (inout State) -> R) -> R {
        let project = project
        return inner.withLock { inner in
            let result = body(&inner.state)
            inner.snapshot = project(inner.state)
            let continuations = subscribers.withLock { Array($0.continuations.values) }
            for continuation in continuations { continuation.yield(inner.snapshot) }
            return result
        }
    }

    public func updates() -> AsyncStream<Snapshot> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let id = inner.withLock { inner -> UInt64 in
                let id = subscribers.withLock { subscribers in
                    subscribers.lastId += 1
                    subscribers.continuations[subscribers.lastId] = continuation
                    return subscribers.lastId
                }
                continuation.yield(inner.snapshot)
                return id
            }
            continuation.onTermination = { [weak self] _ in
                _ = self?.subscribers.withLock { $0.continuations.removeValue(forKey: id) }
            }
        }
    }
}
