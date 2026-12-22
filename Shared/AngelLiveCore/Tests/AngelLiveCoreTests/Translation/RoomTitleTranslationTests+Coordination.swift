import Foundation
import Testing
@testable import AngelLiveCore

extension RoomTitleTranslationTests {
    @Test
    func coordinatorKeepsSharedFlightUntilLastConsumerCancels() async throws {
        let coordinator = TranslationWorkCoordinator(maximumConcurrent: 1)
        let probe = CancellationProbe()
        let key = translationKey(revision: 1)
        let first = try requireLease(try await coordinator.acquire(key: key) {
            try await probe.run()
        })
        let second = try requireLease(try await coordinator.acquire(key: key) {
            Issue.record("Duplicate operation must not start")
            return "duplicate"
        })
        await probe.waitUntilStarted()

        await coordinator.release(key: key, flightID: first.flightID, consumerID: first.consumerID)
        await Task.yield()
        #expect(!(await probe.wasCancelled))
        await coordinator.release(key: key, flightID: second.flightID, consumerID: second.consumerID)
        await probe.waitUntilCancelled()
        #expect(await probe.wasCancelled)
    }

    @Test
    func coordinatorRejectsLateCompletionFromRetiredFlight() async throws {
        let coordinator = TranslationWorkCoordinator(maximumConcurrent: 2)
        let oldProbe = ManualValueProbe()
        let key = translationKey(revision: 2)
        let old = try requireLease(try await coordinator.acquire(key: key) {
            await oldProbe.value()
        })
        await oldProbe.waitUntilStarted()
        await coordinator.release(key: key, flightID: old.flightID, consumerID: old.consumerID)

        let replacement = try requireLease(try await coordinator.acquire(key: key) { "new" })
        let replacementValue = try await replacement.task.value
        await coordinator.complete(key: key, flightID: replacement.flightID, value: replacementValue)
        await oldProbe.resume(returning: "old")
        let oldValue = try await old.task.value
        await coordinator.complete(key: key, flightID: old.flightID, value: oldValue)

        let cached = try await coordinator.acquire(key: key) { "unexpected" }
        switch cached {
        case let .cached(value): #expect(value == "new")
        case .lease: Issue.record("Replacement value should remain cached")
        }
    }

    @Test
    func hostOwnershipIgnoresRetiredGeneration() {
        var ownership = RoomTranslationHostOwnership()
        let owner = UUID()
        let first = UUID()
        let replacement = UUID()
        ownership.install(owner: owner, generation: first)
        ownership.install(owner: owner, generation: replacement)
        #expect(!ownership.isCurrent(owner: owner, generation: first))
        #expect(ownership.isCurrent(owner: owner, generation: replacement))
        ownership.remove(owner: owner)
        #expect(!ownership.isCurrent(owner: owner, generation: replacement))
    }

    @Test
    func nativeExecutionCanMoveToAnotherHostWithoutAcceptingRetiredResult() throws {
        var state = RoomTranslationNativeExecutionState()
        let departingOwner = UUID()
        let survivingOwner = UUID()
        let sharedRequest = UUID()
        let unrelatedRequest = UUID()
        let retiredExecution = state.assign(requestID: sharedRequest, owner: departingOwner)
        let unrelatedExecution = state.assign(requestID: unrelatedRequest, owner: survivingOwner)

        let retiredRequests = state.retire(owner: departingOwner)
        #expect(retiredRequests == [sharedRequest])
        #expect(!state.isCurrent(requestID: sharedRequest, executionID: retiredExecution))
        #expect(state.isCurrent(requestID: unrelatedRequest, executionID: unrelatedExecution))

        let replacementExecution = state.assign(requestID: sharedRequest, owner: survivingOwner)
        #expect(!state.isCurrent(requestID: sharedRequest, executionID: retiredExecution))
        #expect(state.isCurrent(requestID: sharedRequest, executionID: replacementExecution))
    }
}

private actor CancellationProbe {
    private(set) var started = false
    private(set) var wasCancelled = false

    func run() async throws -> String {
        started = true
        do {
            try await Task.sleep(for: .seconds(60))
            return "unexpected"
        } catch {
            wasCancelled = true
            throw error
        }
    }

    func waitUntilStarted() async { while !started { await Task.yield() } }
    func waitUntilCancelled() async { while !wasCancelled { await Task.yield() } }
}

private actor ManualValueProbe {
    private var continuation: CheckedContinuation<String, Never>?
    private(set) var started = false

    func value() async -> String {
        started = true
        return await withCheckedContinuation { continuation = $0 }
    }

    func waitUntilStarted() async { while !started { await Task.yield() } }
    func resume(returning value: String) { continuation?.resume(returning: value); continuation = nil }
}

private func translationKey(revision: Int) -> RoomTranslationCacheKey {
    RoomTranslationCacheKey(
        original: "A neutral room title",
        sourceLanguage: "en",
        targetLanguage: "zh-Hans",
        engine: .apple,
        endpoint: "",
        model: "",
        configurationRevision: revision
    )
}

private func requireLease(_ acquisition: TranslationWorkCoordinator.Acquisition) throws -> TranslationWorkCoordinator.Lease {
    switch acquisition {
    case let .lease(lease): lease
    case .cached:
        throw RoomTranslationError.invalidResponse
    }
}
