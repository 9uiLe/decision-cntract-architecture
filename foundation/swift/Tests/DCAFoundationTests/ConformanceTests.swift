import DCAFoundation
import Foundation
import os
import Testing

@Suite(.timeLimit(.minutes(2)))
struct ConformanceTests {
    @Test func 言語に依存しない適合シナリオをすべて満たす() async throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("conformance/scenarios.json")
        let scenarios = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        var failures: [String] = []
        for scenario in scenarios {
            let name = scenario["name"] as? String ?? "?"
            do {
                try await Harness(scenario).run()
            } catch {
                failures.append("\(name): \(error)")
            }
        }
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }
}

struct Mismatch: Error, CustomStringConvertible {
    let description: String
}

final class Gate: Sendable {
    private struct State {
        var open = false
        var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func open() {
        let waiters = state.withLock { state in
            state.open = true
            defer { state.waiters = [:] }
            return Array(state.waiters.values)
        }
        waiters.forEach { $0.resume() }
    }

    func wait() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let resumeNow: Bool = state.withLockUnchecked { state in
                    if state.open { return true }
                    state.waiters[id] = continuation
                    return false
                }
                if resumeNow { continuation.resume() }
                if Task.isCancelled, let waiter = state.withLockUnchecked({ $0.waiters.removeValue(forKey: id) }) {
                    waiter.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            if let waiter = state.withLockUnchecked({ $0.waiters.removeValue(forKey: id) }) {
                waiter.resume(throwing: CancellationError())
            }
        }
    }
}

final class Counter: Sendable {
    private let value = OSAllocatedUnfairLock(initialState: 0)
    func increment() { value.withLock { $0 += 1 } }
    func reset() { value.withLock { $0 = 0 } }
    var current: Int { value.withLock { $0 } }
}

final class Harness: @unchecked Sendable {
    private let scenario: [String: Any]
    private let policies: [String: ConflictPolicy]
    private let interruptions: [String: Interruption]
    private var scope = ExecutionScope()
    private var coordinator: Coordinator<[String], String, String>
    private var gates: [String: Gate] = [:]
    private var afterGates: [String: Gate] = [:]
    private var results: [String: OperationResult<String, String>] = [:]
    private let holds = OSAllocatedUnfairLock<[String: Hold]>(initialState: [:])
    private let portCalls = Counter()

    init(_ scenario: [String: Any]) throws {
        self.scenario = scenario
        policies = try (scenario["policies"] as? [String: String] ?? [:]).mapValues {
            guard let policy = ConflictPolicy(rawValue: $0) else { throw Mismatch(description: "不明な方針 \($0)") }
            return policy
        }
        interruptions = try (scenario["interruption"] as? [String: String] ?? [:]).mapValues {
            guard let interruption = Interruption(rawValue: $0) else { throw Mismatch(description: "不明な中断の扱い \($0)") }
            return interruption
        }
        coordinator = Coordinator(initial: [], scope: scope, policy: { _, _ in .both }, interruption: { _ in .release })
        reset()
    }

    private func reset() {
        scope.end()
        scope = ExecutionScope()
        let policies = policies
        let interruptions = interruptions
        coordinator = Coordinator(
            initial: [],
            scope: scope,
            policy: { held, incoming in policies["\(held)>\(incoming)"] ?? .both },
            interruption: { interruptions[$0] ?? .release }
        )
        gates = [:]
        afterGates = [:]
        results = [:]
        holds.withLock { $0 = [:] }
        portCalls.reset()
    }

    func run() async throws {
        defer { scope.end() }
        if let parallel = scenario["parallel"] as? [String: Any] {
            try await self.parallel(parallel)
        }
        if let steps = scenario["steps"] as? [[String: Any]] {
            for _ in 0..<(scenario["repeat"] as? Int ?? 1) {
                reset()
                for step in steps { try await self.step(step) }
            }
        }
    }

    private func start(
        _ id: String, kind: String, key: String?, gate: Gate, sentFirst: Bool, consumes: Hold?,
        finishing: Bool = false, after: Gate? = nil
    ) -> Admission<String, String> {
        let portCalls = portCalls
        return coordinator.transact { log in
            .start(
                kind: kind,
                key: key,
                accepted: log,
                interrupted: { now, sent in now + ["\(id):\(sent ? "unknown" : "released")"] },
                consumes: consumes,
                run: { running in
                    portCalls.increment()
                    if sentFirst { running.markSent() }
                    try await gate.wait()
                    if finishing { running.finish { $0 + [id] } } else { running.settle { $0 + [id] } }
                    if let after { try await after.wait() }
                    return id
                }
            )
        }
    }

    private func keep(_ id: String, kind: String, consumes: Hold? = nil) -> Admission<Hold, String> {
        let holds = holds
        return coordinator.transact { log in
            .keep(kind: kind, accepted: { hold in holds.withLock { $0[id] = hold }; return log }, result: { $0 }, consumes: consumes)
        }
    }

    private func step(_ step: [String: Any]) async throws {
        if let id = step["start"] as? String {
            let gate = Gate()
            gates[id] = gate
            if step["hold"] as? Bool != true { gate.open() }
            let consumes = (step["consumes"] as? String).flatMap { name in holds.withLock { $0[name] } }
            let after = Gate()
            afterGates[id] = after
            if step["hold_after"] as? Bool != true { after.open() }
            let admission = start(id, kind: step["kind"] as! String, key: step["key"] as? String, gate: gate,
                                  sentFirst: step["sent_before_hold"] as? Bool == true, consumes: consumes,
                                  finishing: step["finish"] as? Bool == true, after: after)
            try check(step["expect"] as? String, label(admission), "start \(id)")
            if let result = admission.result { results[id] = result }
        } else if let id = step["keep"] as? String {
            let consumes = (step["consumes"] as? String).flatMap { name in holds.withLock { $0[name] } }
            try check(step["expect"] as? String, label(keep(id, kind: step["kind"] as! String, consumes: consumes)), "keep \(id)")
        } else if let id = step["release_after"] as? String {
            afterGates[id]?.open()
        } else if let id = step["release"] as? String {
            gates[id]?.open()
        } else if step["end_scope"] != nil {
            scope.end()
        } else if let id = step["await"] as? String {
            guard let result = results[id] else { throw Mismatch(description: "await \(id): 結果がない") }
            let expected = step["expect"] as? String ?? ""
            let completion = try await withTimeout { await result.value() }
            let actual: String = switch completion {
            case let .done(value): expected.hasPrefix("done:") ? "done:\(value)" : "done"
            case .interrupted: "interrupted"
            case let .refused(reason): "refused:\(label(reason))"
            case let .rejected(reason): "rejected:\(reason)"
            }
            try check(expected, actual, "await \(id)")
        } else if let expected = step["expect_log"] as? [String] {
            let deadline = ContinuousClock.now + .seconds(5)
            while coordinator.snapshot != expected, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            try check(expected.description, coordinator.snapshot.description, "log")
        } else if let expected = step["expect_port_calls"] as? Int {
            let deadline = ContinuousClock.now + .seconds(5)
            while portCalls.current < expected, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            try await Task.sleep(for: .milliseconds(50))
            try check(String(expected), String(portCalls.current), "port calls")
        }
    }

    private func parallel(_ spec: [String: Any]) async throws {
        let expected = spec["expect"] as? [String: Int] ?? [:]
        for round in 0..<(spec["rounds"] as? Int ?? 1) {
            reset()
            let gate = Gate()
            if spec["hold"] as? Bool != true { gate.open() }
            let operation = spec["operation"] as? String
            let kind = spec["kind"] as! String
            let key = spec["key"] as? String
            let labels = await withTaskGroup(of: String.self) { group in
                for caller in 1...(spec["callers"] as? Int ?? 1) {
                    group.addTask { [self] in
                        switch operation {
                        case "start": label(start("p\(caller)", kind: kind, key: key, gate: gate, sentFirst: false, consumes: nil))
                        case "update": coordinator.update { log in (log + ["p\(caller)"], "updated") }
                        default: label(keep("p\(caller)", kind: kind))
                        }
                    }
                }
                return await group.reduce(into: [String]()) { $0.append($1) }
            }
            gate.open()
            let counts = Dictionary(labels.map { ($0, 1) }, uniquingKeysWith: +)
            if let size = expected["log_size"] {
                try check(String(size), String(coordinator.snapshot.count), "round \(round): log size")
            }
            for (name, count) in expected where name != "port_calls" && name != "log_size" {
                try check(String(count), String(counts[name] ?? 0), "round \(round): \(name) \(counts)")
            }
            if let calls = expected["port_calls"] {
                try await Task.sleep(for: .milliseconds(50))
                try check(String(calls), String(portCalls.current), "round \(round): port calls")
            }
        }
    }

    private func check(_ expected: String?, _ actual: String, _ context: String) throws {
        guard expected == actual else { throw Mismatch(description: "\(context): expected \(expected ?? "nil") but was \(actual)") }
    }

    private func withTimeout<T: Sendable>(_ body: @escaping @Sendable () async -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { await body() }
            group.addTask { try await Task.sleep(for: .seconds(5)); return nil }
            guard let first = try await group.next(), let value = first else { throw Mismatch(description: "時間切れ") }
            group.cancelAll()
            return value
        }
    }
}

private func label<R, E>(_ admission: Admission<R, E>) -> String {
    switch admission {
    case let .rejected(reason): "rejected:\(reason)"
    case .accepted: "accepted"
    case .joined: "joined"
    case .queued: "queued"
    case let .refused(reason): label(reason)
    }
}

private func label(_ refusal: Refusal) -> String {
    switch refusal {
    case .busy: "busy"
    case .scopeEnded: "scope_ended"
    case .stale: "stale"
    }
}

private extension Admission {
    var result: OperationResult<R, E>? {
        switch self {
        case let .accepted(result), let .joined(result), let .queued(result): result
        case .refused, .rejected: nil
        }
    }
}
