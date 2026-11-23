import Kernel
import KernelTestSupport
import Testing

@Suite(.timeLimit(.minutes(1)))
struct StoreTests {
    @Test func 購読は現在の値から始まり以後の更新を順に受け取る() async {
        let store = Store<Int, Int>(1) { $0 }
        var iterator = store.updates().makeAsyncIterator()
        #expect(await iterator.next() == 1)
        store.mutate { $0 = 2 }
        #expect(await iterator.next() == 2)
        store.mutate { $0 = 3 }
        #expect(await iterator.next() == 3)
    }

    @Test func 途中から購読した側は購読時点の最新値から始まる() async {
        let store = Store<Int, Int>(1) { $0 }
        store.mutate { $0 = 5 }
        var iterator = store.updates().makeAsyncIterator()
        #expect(await iterator.next() == 5)
    }

    @Test func 購読のキャンセルと更新が競合しても両方が完了する() async {
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    for _ in 0..<200 {
                        let store = Store(0) { $0 }
                        let (ready, readiness) = AsyncStream.makeStream(of: Void.self)
                        let subscriber = Task {
                            var iterator = store.updates().makeAsyncIterator()
                            let initial = await iterator.next()
                            readiness.yield()
                            _ = await iterator.next()
                            return initial
                        }
                        var signal = ready.makeAsyncIterator()
                        _ = await signal.next()
                        await Task.yield()
                        async let update: Void = store.mutate { $0 = 1 }
                        subscriber.cancel()
                        #expect(await subscriber.value == 0)
                        await update
                        #expect(store.snapshot == 1)
                    }
                }
            }
        }
    }

    @Test func 並行して更新しても購読者が受け取る値は逆順にならない() async {
        let store = Store(0) { $0 }
        let updates = store.updates()
        let target = 1_000
        let subscriber = Task {
            var last = 0
            for await value in updates {
                #expect(value >= last)
                if value == target { return true }
                last = value
            }
            return false
        }
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<10 {
                group.addTask {
                    for _ in 0..<100 { store.mutate { $0 += 1 } }
                }
            }
        }
        #expect(await subscriber.value)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct OperationTimeoutTests {
    @Test func 時間切れの前に終わった操作は結果を返す() async {
        let timeout = ManualTimeout()
        let result = await timeout.run { 7 }
        #expect(result == 7)
    }

    @Test func 手動で時間切れにすると応答待ちの操作は結果なしになる() async {
        let timeout = ManualTimeout()
        let gate = Gate()
        async let result: Int? = timeout.run {
            await gate.wait()
            return 1
        }
        await gate.waitUntilWaiting()
        timeout.expire()
        #expect(await result == nil)
    }

    @Test(arguments: [true, false])
    func 協調しない応答は手動で解放し期限が先なら遅い応答を捨てる(deadlineFirst: Bool) async {
        let timeout = ManualTimeout()
        let response = NonCooperativeResponse()
        let cancellation = Deferred<Bool>()
        let finished = Store(false) { $0 }
        let operation = Task {
            let result = await timeout.run {
                await withTaskCancellationHandler {
                    await response.wait()
                } onCancel: {
                    cancellation.complete(true)
                }
            }
            finished.mutate { $0 = true }
            return result
        }
        await response.waitUntilStarted()
        if deadlineFirst {
            timeout.expire()
            #expect(await cancellation.wait() == true)
            #expect(await response.isWaiting)
            #expect(!finished.snapshot)
        }
        await response.release(7)
        let result = await operation.value
        if !deadlineFirst { timeout.expire() }
        #expect(result == (deadlineFirst ? nil : 7))
        #expect(finished.snapshot)
        #expect(!(await response.isWaiting))
    }

    @Test func 呼び出し元がキャンセルした後の応答は観測の結果にしない() async {
        let timeout = ManualTimeout()
        let response = NonCooperativeResponse()
        let operation = Task { await timeout.run { await response.wait() } }
        await response.waitUntilStarted()
        operation.cancel()
        await response.release(7)
        #expect(await operation.value == nil)
    }
}

private final class Gate: Sendable {
    private let stream: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation
    private let waiting: AsyncStream<Void>
    private let signalWaiting: AsyncStream<Void>.Continuation

    init() {
        (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        (waiting, signalWaiting) = AsyncStream.makeStream(of: Void.self)
    }

    func wait() async {
        signalWaiting.yield()
        for await _ in stream { return }
    }

    func waitUntilWaiting() async {
        for await _ in waiting { return }
    }
}

private actor NonCooperativeResponse {
    private var response: CheckedContinuation<Int, Never>?
    private var starting: CheckedContinuation<Void, Never>?

    var isWaiting: Bool { response != nil }

    func wait() async -> Int {
        await withCheckedContinuation {
            response = $0
            starting?.resume()
            starting = nil
        }
    }

    func waitUntilStarted() async {
        if response == nil { await withCheckedContinuation { starting = $0 } }
    }

    func release(_ value: Int) {
        response?.resume(returning: value)
        response = nil
    }
}
