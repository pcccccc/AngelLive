import Foundation
import Testing
@testable import AngelLiveCore

@Suite("AsyncDeadline concurrency contracts", .timeLimit(.minutes(1)))
struct AsyncDeadlineTests {
    private enum FixtureError: Error, Equatable {
        case deadlineExpired
        case operationFailed
    }

    @Test("Fast completion returns value immediately and cancels timer")
    func fastCompletionReturnsImmediately() async throws {
        let timer = CancellationProbe()
        let value = try await AsyncDeadline.run(
            timeout: .seconds(10),
            timeoutError: { FixtureError.deadlineExpired },
            sleepUntil: timer.sleep
        ) {
            // The timer is armed but can never expire. Only the work can win.
            await timer.waitUntilStarted()
            return 42
        }
        #expect(value == 42)
        #expect(await timer.waitUntilCancelled())
    }

    @Test("Business error before deadline is rethrown untouched")
    func businessErrorPreserved() async {
        let timer = CancellationProbe()
        await #expect(throws: FixtureError.operationFailed) {
            try await AsyncDeadline.run(
                timeout: .seconds(10),
                timeoutError: { FixtureError.deadlineExpired },
                sleepUntil: timer.sleep
            ) {
                await timer.waitUntilStarted()
                throw FixtureError.operationFailed
            }
        }
        #expect(await timer.waitUntilCancelled())
    }

    @Test("Deadline expiration throws timeoutError and cancels cooperative operation")
    func deadlineCancelsCooperativeOperation() async throws {
        let probe = CancellationProbe()
        await #expect(throws: FixtureError.deadlineExpired) {
            try await AsyncDeadline.run(
                timeout: .milliseconds(40),
                timeoutError: FixtureError.deadlineExpired
            ) {
                await probe.suspendUntilCancelled()
                try Task.checkCancellation()
            }
        }
        #expect(await probe.waitUntilCancelled())
    }

    @Test("Deadline expiration unblocks caller even when operation ignores cancellation")
    func deadlineUnblocksNonCooperativeOperation() async throws {
        let blocker = AsyncTestGate()
        let finished = AsyncStream.makeStream(of: Bool.self)
        let timeout = Duration.milliseconds(40)
        let start = ContinuousClock.now
        await withTaskCancellationHandler {
            _ = await #expect(throws: FixtureError.deadlineExpired) {
                try await AsyncDeadline.run(
                    timeout: timeout,
                    timeoutError: { FixtureError.deadlineExpired },
                    sleepUntil: { deadline in
                        #expect((start...ContinuousClock.now).contains(deadline - timeout))
                        await blocker.waitUntilEntered()
                    }
                ) {
                    // This gate ignores cancellation. The test only releases it after run returns.
                    await blocker.wait()
                    finished.continuation.yield(Task.isCancelled)
                    return "late result"
                }
            }
        } onCancel: {
            // Release the deliberately non-cooperative task if the test itself times out.
            Task { await blocker.release() }
        }
        await blocker.release()
        #expect(await finished.stream.first(where: { _ in true }) == true)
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
        let timer = CancellationProbe()
        let caller = Task {
            try await AsyncDeadline.run(
                timeout: .seconds(10),
                timeoutError: { FixtureError.deadlineExpired },
                sleepUntil: timer.sleep
            ) {
                await probe.suspendUntilCancelled()
                return "done"
            }
        }

        await probe.waitUntilStarted()
        await timer.waitUntilStarted()
        caller.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await caller.value
        }
        #expect(await probe.waitUntilCancelled())
        #expect(await timer.waitUntilCancelled())
    }

    @Test("Concurrent map preserves input order while executing out of order and propagates cancellation")
    func concurrentMapOrderAndCancellation() async throws {
        let inputs = [3, 1, 2, 0]
        let finished = inputs.map { _ in AsyncStream.makeStream(of: Void.self) }
        let mapped = await AsyncDeadline.map(inputs) { item -> String in
            // Force 0 → 1 → 2 → 3 regardless of scheduling or input order.
            if item > 0 { for await _ in finished[item - 1].stream {} }
            finished[item].continuation.finish()
            return "item-\(item)"
        }
        #expect(mapped == ["item-3", "item-1", "item-2", "item-0"])
        #expect(await AsyncDeadline.map([Int]()) { $0 } == [])

        let probeA = CancellationProbe()
        let probeB = CancellationProbe()
        let task = Task {
            await AsyncDeadline.map([0, 1]) { index -> Int in
                let target = index == 0 ? probeA : probeB
                await target.suspendUntilCancelled()
                return index
            }
        }

        await probeA.waitUntilStarted()
        await probeB.waitUntilStarted()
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

/// Each event has a single observer. Finishing a stream before the observer starts is safe.
private struct CancellationProbe: Sendable {
    private let started = AsyncStream.makeStream(of: Void.self)
    private let cancelled = AsyncStream.makeStream(of: Bool.self)

    func sleep(until _: ContinuousClock.Instant) async throws {
        await suspendUntilCancelled()
        try Task.checkCancellation()
    }

    func suspendUntilCancelled() async {
        let suspension = AsyncStream.makeStream(of: Void.self)
        defer { suspension.continuation.finish() }
        started.continuation.finish()
        for await _ in suspension.stream {}
        cancelled.continuation.yield(Task.isCancelled)
    }

    func waitUntilStarted() async {
        for await _ in started.stream {}
    }

    func waitUntilCancelled() async -> Bool {
        await cancelled.stream.first(where: { _ in true }) == true
    }
}
