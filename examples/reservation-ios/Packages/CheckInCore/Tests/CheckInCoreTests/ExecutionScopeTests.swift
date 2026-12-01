@testable import CheckInCore
import DCAFoundation
import Kernel
import KernelTestSupport
import ReservationCore
import Testing

@Suite(.timeLimit(.minutes(1)))
struct ExecutionScopeTests {
    @Test func 受付作成の送信後に実行スコープを終えると結果不明に元の試行を保ち以降の照会を受け付けない() async {
        let w = World(now: start - 10 * minute)
        let record = await w.reserve([alice])
        let response = Deferred<CheckInCreateObservation>()
        w.checkIns.onCreate { _ in await response.wait() ?? .noResponse }
        #expect(w.checkIn.checkIn(w.admission(record, alice)) == .accepted)
        await w.checkIns.createCalls.waitUntil(count: 1)
        w.checkIn.scope.end()

        await w.settled(record, alice, where: isUnknown)
        guard case .unknown(let capability)? = w.status(record, alice) else { Issue.record("結果不明のはず"); return }
        #expect(w.checkIns.createCalls.calls == [capability.attempt])
        #expect(w.checkIn.checkStatus(capability) == .rejected(.busy))
        #expect(w.checkIns.lookUpCalls.count == 0)
    }

    @Test func 再試行の予約確認中に実行スコープを終えると受付を要求せず未成立と再試行のCapabilityを保つ() async {
        let w = World(now: start - 10 * minute)
        let record = await w.reserve([alice])
        w.checkIns.onCreate { _ in .notCreated }
        #expect(w.checkIn.checkIn(w.admission(record, alice)) == .accepted)
        await w.settled(record, alice, where: isNotCreated)
        guard case .notCreated(let retry)? = w.status(record, alice) else { Issue.record("未成立のはず"); return }
        let confirmation = Deferred<AdmissionLookup?>()
        w.source.setHook { _, _ in await confirmation.wait() ?? nil }
        #expect(w.checkIn.retry(retry) == .accepted)
        await w.source.calls.waitUntil(count: 2)
        w.checkIn.scope.end()

        await w.settled(record, alice, where: isNotCreated)
        guard case .notCreated(let kept)? = w.status(record, alice) else { Issue.record("未成立に戻るはず"); return }
        #expect(kept === retry)
        #expect(w.checkIns.createCalls.count == 1)
    }
}
