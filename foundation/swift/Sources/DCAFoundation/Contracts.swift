import os

public enum ConflictPolicy: String, Sendable, CaseIterable {
    case rejectNew = "RejectNew"
    case preferNew = "PreferNew"
    case both = "Both"
    case join = "Join"
    case enqueue = "Enqueue"
}

public enum Interruption: String, Sendable, CaseIterable {
    case release = "Release"
    case keepUnknown = "KeepUnknown"
    case runToCompletion = "RunToCompletion"
}

public enum Refusal: Sendable, Equatable {
    case busy
    case scopeEnded
    case stale
}

public enum Completion<R: Sendable, E: Sendable>: Sendable {
    case done(R)
    case interrupted
    case refused(Refusal)
    case rejected(E)
}

public enum Admission<R: Sendable, E: Sendable>: Sendable {
    case accepted(OperationResult<R, E>)
    case joined(OperationResult<R, E>)
    case queued(OperationResult<R, E>)
    case refused(Refusal)
    case rejected(E)
}

public final class Hold: Sendable {
    init() {}
}

public final class OperationResult<R: Sendable, E: Sendable>: Sendable {
    private struct Box {
        var completion: Completion<R, E>?
        var waiters: [CheckedContinuation<Completion<R, E>, Never>] = []
    }

    private let box = OSAllocatedUnfairLock(initialState: Box())

    init() {}

    init(_ completion: Completion<R, E>) {
        box.withLock { $0.completion = completion }
    }

    public func value() async -> Completion<R, E> {
        await withCheckedContinuation { continuation in
            let ready: Completion<R, E>? = box.withLock { box in
                if let completion = box.completion { return completion }
                box.waiters.append(continuation)
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }

    func complete(_ completion: Completion<R, E>) {
        let waiters: [CheckedContinuation<Completion<R, E>, Never>] = box.withLock { box in
            guard box.completion == nil else { return [] }
            box.completion = completion
            defer { box.waiters = [] }
            return box.waiters
        }
        waiters.forEach { $0.resume(returning: completion) }
    }
}

public enum Decision<S: Sendable, K: Hashable & Sendable, R: Sendable, E: Sendable> {
    case reject(E, change: (S) -> S = { $0 })
    case start(
        kind: K,
        key: (any Hashable & Sendable)?,
        accepted: S,
        interrupted: @Sendable (_ current: S, _ sent: Bool) -> S,
        consumes: Hold? = nil,
        run: @Sendable (Running<S>) async throws -> R
    )
    case keep(kind: K, accepted: (Hold) -> S, result: (Hold) -> R, consumes: Hold? = nil)
}

public final class Running<S: Sendable>: Sendable {
    private let sentFlag = OSAllocatedUnfairLock(initialState: false)
    private let settler: @Sendable (@Sendable (S) -> S) -> Bool
    private let finisher: @Sendable (@Sendable (S) -> S) -> Bool

    init(
        settler: @escaping @Sendable (@Sendable (S) -> S) -> Bool,
        finisher: @escaping @Sendable (@Sendable (S) -> S) -> Bool
    ) {
        self.settler = settler
        self.finisher = finisher
    }

    var sent: Bool { sentFlag.withLock { $0 } }

    public func markSent() {
        sentFlag.withLock { $0 = true }
    }

    @discardableResult
    public func settle(_ next: @escaping @Sendable (S) -> S) -> Bool {
        settler(next)
    }

    // 最後の反映は finish で行う。反映と保持の解除を同じ同期区間で行うので、反映された状態を見て始めた
    // 次の操作が、終わったはずのこの操作と競合しない。
    @discardableResult
    public func finish(_ next: @escaping @Sendable (S) -> S) -> Bool {
        finisher(next)
    }
}

public final class ExecutionScope: Sendable {
    private struct Tasks {
        var active = true
        var running: [ObjectIdentifier: Task<Void, Never>] = [:]
    }

    private let tasks = OSAllocatedUnfairLock(initialState: Tasks())

    public init() {}

    public var isActive: Bool { tasks.withLock { $0.active } }

    public func end() {
        let running = tasks.withLock { tasks in
            tasks.active = false
            defer { tasks.running = [:] }
            return Array(tasks.running.values)
        }
        running.forEach { $0.cancel() }
    }

    func register(_ id: ObjectIdentifier, _ task: Task<Void, Never>) -> Bool {
        tasks.withLock { tasks in
            guard tasks.active else { return false }
            tasks.running[id] = task
            return true
        }
    }

    func unregister(_ id: ObjectIdentifier) {
        _ = tasks.withLock { $0.running.removeValue(forKey: id) }
    }
}

// 公開する状態の射影。購読は購読時点の最新の値から始まり、以後の更新を順に受け取る。
public final class Projection<V: Sendable>: Sendable {
    private struct Subscribers {
        var value: V
        var continuations: [UInt64: AsyncStream<V>.Continuation] = [:]
        var lastId: UInt64 = 0
    }

    private let subscribers: OSAllocatedUnfairLock<Subscribers>

    init(_ initial: V) {
        subscribers = OSAllocatedUnfairLock(uncheckedState: Subscribers(value: initial))
    }

    public var value: V { subscribers.withLockUnchecked { $0.value } }

    public func updates() -> AsyncStream<V> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let id = subscribers.withLockUnchecked { subscribers -> UInt64 in
                subscribers.lastId += 1
                subscribers.continuations[subscribers.lastId] = continuation
                continuation.yield(subscribers.value)
                return subscribers.lastId
            }
            continuation.onTermination = { [weak self] _ in
                _ = self?.subscribers.withLockUnchecked { $0.continuations.removeValue(forKey: id) }
            }
        }
    }

    func publish(_ next: V) {
        subscribers.withLockUnchecked { subscribers in
            subscribers.value = next
            for continuation in subscribers.continuations.values { continuation.yield(next) }
        }
    }
}
