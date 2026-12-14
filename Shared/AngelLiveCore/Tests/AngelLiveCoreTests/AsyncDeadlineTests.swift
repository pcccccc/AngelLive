import Foundation
import Testing
@testable import AngelLiveCore

@Suite("AsyncDeadline concurrency contracts")
struct AsyncDeadlineTests {
    private enum FixtureError: Error, Equatable {
        case deadlineExpired
        case operationFailed
    }

    @Test("Fast completion returns value immediately and cancels timer")
    func fastCompletionReturnsImmediately() async throws {
        let start = ContinuousClock.now
        let value = try await AsyncDeadline.run(
            timeout: .seconds(10),
            timeoutError: FixtureError.deadlineExpired
        ) {
            42
        }
        let elapsed = ContinuousClock.now - start
        #expect(value == 42)
        #expect(elapsed < .seconds(2))
    }

    @Test("Business error before deadline is rethrown untouched")
    func businessErrorPreserved() async {
        await #expect(throws: FixtureError.operationFailed) {
            try await AsyncDeadline.run(
                timeout: .seconds(10),
                timeoutError: FixtureError.deadlineExpired
            ) {
                throw FixtureError.operationFailed
            }
        }
    }

    @Test("Deadline expiration throws timeoutError and cancels cooperative operation")
    func deadlineCancelsCooperativeOperation() async throws {
        let probe = CancellationProbe()
        await #expect(throws: FixtureError.deadlineExpired) {
            try await AsyncDeadline.run(
                timeout: .milliseconds(40),
                timeoutError: FixtureError.deadlineExpired
            ) {
                await withTaskCancellationHandler {
                    await probe.markStartedAndWait()
                } onCancel: {
                    Task {
                        await probe.markCancelled()
                    }
                }
            }
        }
        #expect(await probe.waitUntilCancelled())
    }

    @Test("Deadline expiration unblocks caller even when operation ignores cancellation")
    func deadlineUnblocksNonCooperativeOperation() async throws {
        let blocker = UnresponsiveBlocker()
        defer {
            Task { await blocker.release() }
        }

        let start = ContinuousClock.now
        await #expect(throws: FixtureError.deadlineExpired) {
            try await AsyncDeadline.run(
                timeout: .milliseconds(40),
                timeoutError: FixtureError.deadlineExpired
            ) {
                await blocker.blockIgnoringCancellation()
                return "unreachable"
            }
        }
        let elapsed = ContinuousClock.now - start
        #expect(elapsed < .seconds(2))
    }

    @Test("Pre-cancelled caller throws CancellationError without starting operation")
    func preCancelledCallerSkipsOperation() async {
        let counter = InvocationCounter()
        let caller = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await AsyncDeadline.run(
                timeout: .seconds(5),
                timeoutError: FixtureError.deadlineExpired
            ) {
                await counter.increment()
                return 1
            }
        }

        await #expect(throws: CancellationError.self) {
            _ = try await caller.value
        }
        #expect(await counter.value == 0)
    }

    @Test("Mid-flight caller cancellation throws CancellationError and cancels underlying operation")
    func midFlightCallerCancellationPropagates() async throws {
        let probe = CancellationProbe()
        let caller = Task {
            try await AsyncDeadline.run(
                timeout: .seconds(10),
                timeoutError: FixtureError.deadlineExpired
            ) {
                await withTaskCancellationHandler {
                    await probe.markStartedAndWait()
                } onCancel: {
                    Task {
                        await probe.markCancelled()
                    }
                }
                return "done"
            }
        }

        #expect(await probe.waitUntilStarted())
        caller.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await caller.value
        }
        #expect(await probe.waitUntilCancelled())
    }

    @Test("Concurrent map preserves input order while executing out of order and propagates cancellation")
    func concurrentMapOrderAndCancellation() async throws {
        let inputs = [3, 1, 2, 0]
        let mapped = await AsyncDeadline.map(inputs) { item -> String in
            try? await Task.sleep(for: .milliseconds(Int64(item) * 10))
            return "item-\(item)"
        }
        #expect(mapped == ["item-3", "item-1", "item-2", "item-0"])
        #expect(await AsyncDeadline.map([Int]()) { $0 } == [])

        let probeA = CancellationProbe()
        let probeB = CancellationProbe()
        let task = Task {
            await AsyncDeadline.map([0, 1]) { index -> Int in
                let target = index == 0 ? probeA : probeB
                await withTaskCancellationHandler {
                    await target.markStartedAndWait()
                } onCancel: {
                    Task {
                        await target.markCancelled()
                    }
                }
                return index
            }
        }

        #expect(await probeA.waitUntilStarted())
        #expect(await probeB.waitUntilStarted())
        task.cancel()
        _ = await task.value
        #expect(await probeA.waitUntilCancelled())
        #expect(await probeB.waitUntilCancelled())
    }
}

private actor InvocationCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}

private actor UnresponsiveBlocker {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false

    func blockIgnoringCancellation() async {
        if released { return }
        await withCheckedContinuation { continuation in
            if released {
                continuation.resume()
            } else {
                self.continuation = continuation
            }
        }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

private actor CancellationProbe {
    private var started = false
    private var cancelled = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var cancelWaiters: [CheckedContinuation<Void, Never>] = []
    private var workWaiter: CheckedContinuation<Void, Never>?

    func markStartedAndWait() async {
        started = true
        for waiter in startWaiters { waiter.resume() }
        startWaiters.removeAll()
        if cancelled { return }
        await withCheckedContinuation { continuation in
            if cancelled {
                continuation.resume()
            } else {
                workWaiter = continuation
            }
        }
    }

    func markCancelled() {
        cancelled = true
        workWaiter?.resume()
        workWaiter = nil
        for waiter in cancelWaiters { waiter.resume() }
        cancelWaiters.removeAll()
    }

    func waitUntilStarted() async -> Bool {
        if started { return true }
        await withCheckedContinuation { continuation in
            if started {
                continuation.resume()
            } else {
                startWaiters.append(continuation)
            }
        }
        return started
    }

    func waitUntilCancelled() async -> Bool {
        if cancelled { return true }
        await withCheckedContinuation { continuation in
            if cancelled {
                continuation.resume()
            } else {
                cancelWaiters.append(continuation)
            }
        }
        return cancelled
    }
}
