import DCAFoundation
import Kernel
import KernelTestSupport
@testable import ReservationCore
import Testing

@Suite(.timeLimit(.minutes(1)))
struct ExecutionScopeTests {
    @Test func 実行スコープを終えると新しい操作を受け付けず下書きと予約を保持する() async {
        let f = Fixture(now: cancellable)
        let record = await f.reserve()
        let draft = f.confirmed(cooking)
        f.core.scope.end()

        #expect(rejection(f.core.submit(draft).acceptance) == .busy)
        #expect(rejection(f.core.cancel(record.cancel)) == .busy)
        guard case .confirmed(let kept) = f.snapshot.draft.confirmation else { Issue.record("下書きは確認済みのまま"); return }
        #expect(kept === draft)
        #expect(f.snapshot.reservations.count == 1)
        #expect(f.port.createCalls.count == 1)
        #expect(f.port.cancelCalls.count == 0)
    }

    @Test func 作成要求の送信後に実行スコープを終えると結果不明になり元のRequestIdを保つ() async throws {
        let f = Fixture()
        let response = Deferred<CreateObservation>()
        f.port.onCreate { _ in await response.wait() ?? .noResponse }
        guard case .accepted(let receipt) = f.core.submit(f.confirmed()) else { Issue.record("受け付けるはず"); return }
        await f.port.createCalls.waitUntil(count: 1)
        f.core.scope.end()

        #expect(await receipt.result() == nil)
        guard case .unknown(let capability)? = f.snapshot.request else { Issue.record("結果不明のはず"); return }
        #expect(capability.request == RequestId("req-1"))
        #expect(f.snapshot.reservations.isEmpty)
    }

    @Test func 照会中に実行スコープを終えると照会前の結果不明とCapabilityに戻る() async throws {
        let f = Fixture()
        f.port.onCreate { _ in .noResponse }
        guard case .accepted(let creation) = f.core.submit(f.confirmed()),
            case .unknown(let capability)? = await creation.result()
        else {
            Issue.record("作成の結果は不明のはず")
            return
        }
        let response = Deferred<LookupObservation>()
        f.port.onLookUp { _ in await response.wait() ?? .failed }
        guard case .accepted(let lookup) = f.core.checkStatus(capability) else { Issue.record("照会を受け付けるはず"); return }
        await f.port.lookUpCalls.waitUntil(count: 1)
        f.core.scope.end()

        #expect(await lookup.result() == nil)
        guard case .unknown(let restored)? = f.snapshot.request else { Issue.record("結果不明に戻るはず"); return }
        #expect(restored === capability)
    }
}
