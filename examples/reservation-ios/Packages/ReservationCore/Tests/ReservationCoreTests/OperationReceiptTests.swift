import Kernel
import KernelTestSupport
@testable import ReservationCore
import Testing

@Suite(.timeLimit(.minutes(1)))
struct OperationReceiptTests {
    @Test func 照会の期限後に同じ要求を照会でき最初の操作は元の結果を返し続ける() async throws {
        let f = Fixture()
        f.port.onCreate { _ in .noResponse }
        let firstLookUp = Deferred<LookupObservation>()
        f.port.onLookUp { _ in await firstLookUp.wait() ?? .failed }
        let creation = try #require(receipt(f.core.submit(f.confirmed())))
        guard case .unknown(let first)? = await creation.result() else {
            Issue.record("作成の結果は不明のはず")
            return
        }
        let expired = try #require(receipt(f.core.checkStatus(first)))
        await f.port.lookUpCalls.waitUntil(count: 1)
        f.timeout.expire()
        guard case .unknown(let second)? = await expired.result() else {
            Issue.record("最初の照会の結果は不明のはず")
            return
        }
        #expect(second !== first)
        f.port.onLookUp { _ in .found(ReservationId("r-1")) }
        let recovered = try #require(receipt(f.core.checkStatus(second)))
        guard case .reserved(let record)? = await recovered.result() else {
            Issue.record("二度目の照会で成立するはず")
            return
        }
        firstLookUp.complete(.notCreated)
        guard case .unknown(let retained)? = await expired.result() else {
            Issue.record("最初の照会の結果は変わらないはず")
            return
        }
        #expect(retained === second)
        #expect(f.snapshot.reservations.map(\.reservation) == [record.reservation])
        #expect(f.snapshot.request == nil)
    }

    @Test func 一人が待機を中断しても送信が続き他の待機者が成立を受け取る() async throws {
        let f = Fixture()
        let response = Deferred<CreateObservation>()
        f.port.onCreate { _ in await response.wait() ?? .noResponse }
        let creation = try #require(receipt(f.core.submit(f.confirmed())))
        await f.port.createCalls.waitUntil(count: 1)

        let started = Deferred<Bool>()
        let waiter = Task {
            started.complete(true)
            return await creation.result()
        }
        _ = await started.wait()
        waiter.cancel()
        #expect(await waiter.value == nil)
        guard case .creating? = f.snapshot.request else {
            Issue.record("待機の中断後も作成中のはず")
            return
        }

        async let other = creation.result()
        response.complete(.created(ReservationId("r-1")))
        guard case .reserved(let record)? = await other else {
            Issue.record("別の待機者は成立を受け取るはず")
            return
        }
        #expect(record.reservation == ReservationId("r-1"))
        #expect(f.port.createCalls.count == 1)
    }

    @Test func 登録前からキャンセルされた待機は完了を待たない() async {
        let receipt = OperationReceipt<Int>()
        let gate = Deferred<Bool>()
        let waiter = Task {
            _ = await gate.wait()
            return await receipt.result()
        }
        waiter.cancel()
        gate.complete(true)
        #expect(await waiter.value == nil)
        receipt.complete(42)
        #expect(await receipt.result() == 42)
    }

    @Test func 完了後の待機は最初に保存した終端だけを受け取る() async {
        let receipt = OperationReceipt<Int>()
        receipt.complete(nil)
        receipt.complete(42)
        #expect(await receipt.result() == nil)
        #expect(await receipt.result() == nil)
    }

    @Test func 完了と同時に一つの待機をキャンセルしても他の待機は完了する() async {
        for _ in 0..<100 {
            let receipt = OperationReceipt<Int>()
            let cancelled = Task { await receipt.result() }
            let other = Task { await receipt.result() }
            await Task.yield()
            async let complete: Void = receipt.complete(42)
            cancelled.cancel()
            await complete
            let result = await cancelled.value
            #expect(result == nil || result == 42)
            #expect(await other.value == 42)
            #expect(await receipt.result() == 42)
        }
    }

    private func receipt<Result>(_ operation: ReservationOperation<Result>) -> OperationReceipt<Result>? {
        guard case .accepted(let value) = operation else { return nil }
        return value
    }
}
