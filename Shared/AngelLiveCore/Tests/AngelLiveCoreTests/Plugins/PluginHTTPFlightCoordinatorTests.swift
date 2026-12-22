import Foundation
import Testing

@testable import AngelLiveCore

@Suite("Plugin HTTP single-flight")
struct PluginHTTPFlightCoordinatorTests {
    @Test("two waiters share one real request and success cache")
    func joinsAndCachesSuccess() async throws {
        let coordinator = PluginHTTPFlightCoordinator()
        let operation = SharedHTTPTestOperation()
        let key = flightKey(revision: "r1")
        let first = Task {
            try await coordinator.execute(key: key, successTTL: 10, failureTTL: 0) {
                try await operation.runGated()
            }
        }
        await operation.waitUntilStarted(1)
        let second = Task {
            try await coordinator.execute(key: key, successTTL: 10, failureTTL: 0) {
                try await operation.runGated()
            }
        }
        await operation.release()
        _ = try await first.value
        _ = try await second.value
        _ = try await coordinator.execute(key: key, successTTL: 10, failureTTL: 0) {
            await operation.runImmediate()
        }

        #expect(await operation.calls == 1)
        let metrics = await coordinator.metrics()
        #expect(metrics.realRequests == 1)
        #expect(metrics.joinedFlights == 1)
        #expect(metrics.successCacheHits == 1)
    }

    @Test("failure cache is short-lived state and explicit invalidation removes it")
    func failureCacheInvalidation() async throws {
        let coordinator = PluginHTTPFlightCoordinator()
        let operation = SharedHTTPTestOperation()
        let key = flightKey(revision: "r1")
        await #expect(throws: PluginHTTPFlightFailure.self) {
            try await coordinator.execute(key: key, successTTL: 0, failureTTL: 10) {
                try await operation.runFailure()
            }
        }
        await #expect(throws: PluginHTTPFlightFailure.self) {
            try await coordinator.execute(key: key, successTTL: 0, failureTTL: 10) {
                await operation.runImmediate()
            }
        }
        #expect(await operation.calls == 1)

        await coordinator.invalidateFailures()
        _ = try await coordinator.execute(key: key, successTTL: 0, failureTTL: 10) {
            await operation.runImmediate()
        }
        #expect(await operation.calls == 2)
    }

    @Test("session revision is part of the cache key")
    func sessionRevisionSeparatesCache() async throws {
        let coordinator = PluginHTTPFlightCoordinator()
        let operation = SharedHTTPTestOperation()
        _ = try await coordinator.execute(key: flightKey(revision: "before"), successTTL: 10, failureTTL: 0) {
            await operation.runImmediate()
        }
        _ = try await coordinator.execute(key: flightKey(revision: "after"), successTTL: 10, failureTTL: 0) {
            await operation.runImmediate()
        }
        #expect(await operation.calls == 2)
    }

    @Test("cancelling one waiter does not cancel the shared network task")
    func waiterCancellationDoesNotCancelFlight() async throws {
        let coordinator = PluginHTTPFlightCoordinator()
        let operation = SharedHTTPTestOperation()
        let key = flightKey(revision: "r1")
        let first = Task {
            try await coordinator.execute(key: key, successTTL: 0, failureTTL: 0) {
                try await operation.runGated()
            }
        }
        await operation.waitUntilStarted(1)
        let second = Task {
            try await coordinator.execute(key: key, successTTL: 0, failureTTL: 0) {
                try await operation.runGated()
            }
        }
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        await operation.release()
        _ = try await second.value

        #expect(await operation.calls == 1)
        #expect(await operation.cancelled == false)
    }
}

private actor SharedHTTPTestOperation {
    private var waiter: CheckedContinuation<Void, Never>?
    private var startWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private(set) var calls = 0
    private(set) var cancelled = false

    func runGated() async throws -> PluginHTTPFlightSnapshot {
        calls += 1
        resumeStartWaiters()
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiter = $0 }
        } onCancel: {
            Task { await self.markCancelled() }
        }
        try Task.checkCancellation()
        return httpSnapshot()
    }

    func runImmediate() -> PluginHTTPFlightSnapshot {
        calls += 1
        return httpSnapshot()
    }

    func runFailure() throws -> PluginHTTPFlightSnapshot {
        calls += 1
        throw PluginHTTPFlightFailure(
            domain: NSURLErrorDomain,
            code: URLError.Code.cannotFindHost.rawValue,
            receivedHTTPResponse: false,
            message: "dns"
        )
    }

    func waitUntilStarted(_ target: Int) async {
        guard calls < target else { return }
        await withCheckedContinuation { startWaiters.append((target, $0)) }
    }

    func release() {
        waiter?.resume()
        waiter = nil
    }

    private func markCancelled() {
        cancelled = true
        waiter?.resume()
        waiter = nil
    }

    private func resumeStartWaiters() {
        let ready = startWaiters.filter { calls >= $0.0 }
        startWaiters.removeAll { calls >= $0.0 }
        ready.forEach { $0.1.resume() }
    }
}

private func flightKey(revision: String) -> PluginHTTPFlightKey {
    PluginHTTPFlightKey(
        pluginId: "plugin",
        sessionRevision: revision,
        method: "GET",
        singleFlightKey: "token"
    )
}

private func httpSnapshot() -> PluginHTTPFlightSnapshot {
    PluginHTTPFlightSnapshot(
        data: Data("ok".utf8),
        statusCode: 200,
        headers: [:],
        responseURL: "https://example.invalid/token"
    )
}
