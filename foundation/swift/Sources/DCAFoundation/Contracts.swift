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

public enum Completion<R: Sendable>: Sendable {
    case done(R)
    case interrupted
    case refused(Refusal)
}

public enum Admission<R: Sendable>: Sendable {
    case accepted(OperationResult<R>)
    case joined(OperationResult<R>)
    case queued(OperationResult<R>)
    case refused(Refusal)
}

public final class Hold: Sendable {
    init() {}
}

public final class OperationResult<R: Sendable>: Sendable {
    private struct Box {
        var completion: Completion<R>?
        var waiters: [CheckedContinuation<Completion<R>, Never>] = []
    }

    private let box = OSAllocatedUnfairLock(initialState: Box())

    init() {}

    init(_ completion: Completion<R>) {
        box.withLock { $0.completion = completion }
    }

    public func value() async -> Completion<R> {
        await withCheckedContinuation { continuation in
            let ready: Completion<R>? = box.withLock { box in
                if let completion = box.completion { return completion }
                box.waiters.append(continuation)
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }

    func complete(_ completion: Completion<R>) {
        let waiters: [CheckedContinuation<Completion<R>, Never>] = box.withLock { box in
            guard box.completion == nil else { return [] }
            box.completion = completion
            defer { box.waiters = [] }
            return box.waiters
        }
        waiters.forEach { $0.resume(returning: completion) }
    }
}

public enum Decision<S: Sendable, K: Hashable & Sendable, R: Sendable> {
    case refuse(Refusal)
    case start(
        kind: K,
        key: (any Hashable & Sendable)?,
        accepted: S,
        interrupted: @Sendable (_ current: S, _ sent: Bool) -> S,
        consumes: Hold? = nil,
        run: @Sendable (Running<S>) async throws -> R
    )
    case keep(kind: K, accepted: (Hold) -> S, result: (Hold) -> R)
}

public final class Running<S: Sendable>: Sendable {
    private let sentFlag = OSAllocatedUnfairLock(initialState: false)
    private let settler: @Sendable (@Sendable (S) -> S) -> Bool

    init(settler: @escaping @Sendable (@Sendable (S) -> S) -> Bool) {
        self.settler = settler
    }

    var sent: Bool { sentFlag.withLock { $0 } }

    public func markSent() {
        sentFlag.withLock { $0 = true }
    }

    @discardableResult
    public func settle(_ next: @escaping @Sendable (S) -> S) -> Bool {
        settler(next)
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
