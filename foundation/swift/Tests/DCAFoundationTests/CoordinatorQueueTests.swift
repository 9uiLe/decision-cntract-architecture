import DCAFoundation
import Testing

@Suite(.timeLimit(.minutes(1)))
struct CoordinatorQueueTests {
    @Test func 順番待ちの判定中に実行スコープが終わっても_ScopeEnded_で完了する() async {
        let scope = ExecutionScope()
        let coordinator = Coordinator<Int, String, String>(
            initial: 0,
            scope: scope,
            policy: { _, _ in
                scope.end()
                return .enqueue
            },
            interruption: { _ in .release }
        )
        let active = coordinator.transact { _ in
            .start(kind: "A", key: nil, accepted: 0, interrupted: { now, _ in now }, run: { _ in
                try await Task.sleep(for: .seconds(60))
                return "a1"
            })
        }
        guard case .accepted = active else {
            Issue.record("先の操作が受理されなかった: \(active)")
            return
        }

        let queued = coordinator.transact { _ in
            .start(kind: "A", key: nil, accepted: 0, interrupted: { now, _ in now }, run: { _ in "a2" })
        }

        guard case let .queued(result) = queued else {
            Issue.record("順番待ちにならなかった: \(queued)")
            return
        }
        guard case .refused(.scopeEnded) = await result.value() else {
            Issue.record("ScopeEnded で完了しなかった")
            return
        }
    }
}
