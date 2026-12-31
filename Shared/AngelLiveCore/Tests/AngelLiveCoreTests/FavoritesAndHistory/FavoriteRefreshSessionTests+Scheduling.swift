import Foundation
import Observation
import Testing

@testable import AngelLiveCore

extension FavoriteRefreshSessionTests {
    @Test("AppFavoriteModel applies a fast patch while a slow room retains its old state")
    @MainActor
    func appModelIncrementalMergeAndFreshness() async throws {
        let harness = FavoriteSessionOperationHarness([
            "fast": [.success("1")],
            "slow": [.gatedSuccess("2")]
        ])
        let session = makeSession(harness: harness, foregroundBudget: .milliseconds(30))
        let fixture = try FavoriteModelFixture()
        defer { fixture.cleanUp() }
        let model = fixture.makeModel(refreshSession: session)
        let fast = sessionRoom(plugin: "a", id: "fast", state: "0")
        let slow = sessionRoom(plugin: "b", id: "slow", state: "1")
        model.roomList = [fast, slow]

        await model.refreshStatesAndApply(members: model.roomList, trigger: .manual)
        try await waitUntil {
            model.roomList.first(where: { $0.roomId == "fast" })?.liveState == "1"
                && model.roomList.first(where: { $0.roomId == "slow" })?.liveState == "1"
                && !model.isFavoriteStatusRefreshing
                && model.pendingPluginIds == ["b"]
        }
        #expect(model.roomList.first(where: { $0.roomId == "fast" })?.liveState == "1")
        #expect(model.roomList.first(where: { $0.roomId == "slow" })?.liveState == "1")
        #expect(!model.isFavoriteStatusRefreshing)
        #expect(model.pendingPluginIds == ["b"])

        await harness.release("slow")
        try await waitUntil {
            model.roomList.first(where: { $0.roomId == "slow" })?.liveState == "2"
                && model.pendingPluginIds.isEmpty
        }
        #expect(model.pendingPluginIds.isEmpty)
    }

    @Test("A status change updates the room without invalidating favorite membership")
    @MainActor
    func statusPatchPreservesMembershipObservation() async throws {
        let harness = FavoriteSessionOperationHarness(["member": [.success("1")]])
        let fixture = try FavoriteModelFixture()
        defer { fixture.cleanUp() }
        let model = fixture.makeModel(refreshSession: makeSession(harness: harness))
        let member = sessionRoom(plugin: "source-a", id: "member", state: "0")
        model.roomList = [member]
        let initial = model.favoriteKeys
        #expect(initial == [model.favoriteKey(for: member)])
        try await confirmation(expectedCount: 0) { changed in
            let favorite = withObservationTracking {
                model.isFavorited(room: member)
            } onChange: { changed() }
            #expect(favorite)
            await model.refreshStatesAndApply(members: [member], trigger: .manual)
            try await waitUntil { model.lastFavoriteRefreshSummary != nil }
            #expect(model.roomList.first?.liveState == "1")
            #expect(model.favoriteKeys == initial)
        }
        try await confirmation { changed in
            _ = withObservationTracking { model.isFavorited(room: member) } onChange: { changed() }
            try await model.removeFavoriteRoom(room: member)
            #expect(!model.isFavorited(room: member))
            #expect(model.favoriteKeys.isEmpty)
        }
    }

    @Test("AppFavoriteModel coalesces concurrent automatic refresh callers")
    @MainActor
    func appModelCoalescesAutomaticRefresh() async throws {
        let harness = FavoriteSessionOperationHarness([
            "r1": [.gatedSuccess("1")]
        ])
        let timing = GatedForegroundTiming()
        let session = makeSession(harness: harness, timing: timing, foregroundBudget: .seconds(2))
        let fixture = try FavoriteModelFixture()
        defer { fixture.cleanUp() }
        let model = fixture.makeModel(refreshSession: session)
        let room = sessionRoom(plugin: "a", id: "r1", state: "0")
        model.roomList = [room]

        let first = Task {
            await model.refreshStatesAndApply(members: [room], trigger: .automatic)
        }
        await harness.waitUntilStarted(1)
        let generationID = model.currentFavoriteGenerationID
        let (entered, signal) = AsyncStream.makeStream(of: Void.self)
        let second = Task { @MainActor in
            signal.finish()
            await model.refreshStatesAndApply(members: [room], trigger: .automatic)
        }

        for await _ in entered {}
        #expect(await harness.callCount("r1") == 1)
        #expect(model.currentFavoriteGenerationID == generationID)

        await harness.release("r1")
        await timing.releaseSleep()
        await first.value
        await second.value
        #expect(await harness.callCount("r1") == 1)
    }

    @Test("automatic callers share a refresh even while plugin resolution is suspended", arguments: [false, true])
    @MainActor
    func appModelCoalescesDuringStartup(cancelFirstCaller: Bool) async throws {
        let gate = FavoriteStartupResolverGate()
        let harness = FavoriteSessionOperationHarness(defaultBehavior: .success("1"))
        let session = makeSession(harness: harness, resolver: FavoritePluginIDResolver(batch: { rooms in
            await gate.resolve(rooms)
        }))
        let fixture = try FavoriteModelFixture()
        defer { fixture.cleanUp() }
        let model = fixture.makeModel(refreshSession: session)
        let room = sessionRoom(plugin: "source-a", id: "r1")
        model.roomList = [room]

        let first = Task {
            await model.refreshStatesAndApply(members: [room], trigger: .automatic)
        }
        await gate.waitUntilEntered()
        #expect(model.currentFavoriteGenerationID == nil)
        if cancelFirstCaller { first.cancel() }

        let (entered, signal) = AsyncStream.makeStream(of: Void.self)
        let second = Task { @MainActor in
            signal.yield(())
            signal.finish()
            await model.refreshStatesAndApply(members: [room], trigger: .automatic)
        }
        for await _ in entered { break }
        await gate.release()
        await first.value
        await second.value

        #expect(await gate.calls == 1)
        #expect(await harness.callCount("r1") == 1)
        try await waitUntil { model.roomList.first?.liveState == "1" }
    }

    @Test("manual refresh during startup replaces the generation without waiting for old network work")
    @MainActor
    func appModelManualRefreshDuringStartup() async throws {
        let gate = FavoriteStartupResolverGate()
        let harness = FavoriteSessionOperationHarness([
            "old": [.gatedSuccess("1")],
            "new": [.success("2")]
        ])
        let session = makeSession(harness: harness, foregroundBudget: .seconds(60), resolver: FavoritePluginIDResolver(batch: { rooms in
            await gate.resolve(rooms)
        }))
        let fixture = try FavoriteModelFixture()
        defer { fixture.cleanUp() }
        let model = fixture.makeModel(refreshSession: session)
        let oldRoom = sessionRoom(plugin: "source-a", id: "old")
        let newRoom = sessionRoom(plugin: "source-a", id: "new")
        model.roomList = [oldRoom, newRoom]

        let automatic = Task {
            await model.refreshStatesAndApply(members: [oldRoom], trigger: .automatic)
        }
        await gate.waitUntilEntered()
        let (entered, signal) = AsyncStream.makeStream(of: Void.self)
        let manual = Task { @MainActor in
            signal.yield(())
            signal.finish()
            await model.refreshStatesAndApply(members: [newRoom], trigger: .manual)
        }
        for await _ in entered { break }
        await gate.release()

        // The old operation remains gated. The replacement must complete anyway.
        try await waitUntil { model.roomList.first(where: { $0.roomId == "new" })?.liveState == "2" }
        await session.cancel()
        await harness.release("old")
        await automatic.value
        await manual.value
        #expect(await gate.calls == 2)
        #expect(await harness.callCount("new") == 1)
        #expect(model.roomList.first(where: { $0.roomId == "old" })?.liveState == "0")
    }

    @Test("public refresh entry points merge a burst before loading members", arguments: [false, true])
    @MainActor
    func publicRefreshBurst(manual: Bool) async throws {
        let gate = FavoriteStartupResolverGate()
        let harness = FavoriteSessionOperationHarness(defaultBehavior: .success("1"))
        let session = makeSession(harness: harness, resolver: FavoritePluginIDResolver(batch: { await gate.resolve($0) }))
        let fixture = try FavoriteModelFixture()
        defer { fixture.cleanUp() }
        let model = fixture.makeModel(refreshSession: session)
        model.roomList = [sessionRoom(plugin: "source-a", id: "r1")]
        let (entered, signal) = AsyncStream.makeStream(of: Void.self)
        let callers = (0..<24).map { _ in
            Task { @MainActor in
                signal.yield(())
                if manual {
                    await model.pullToRefresh()
                } else {
                    await model.syncWithActor()
                }
            }
        }
        var entries = 0
        for await _ in entered {
            entries += 1
            if entries == callers.count { break }
        }
        signal.finish()
        await gate.waitUntilEntered()
        await gate.release()
        for caller in callers { await caller.value }
        #expect(await gate.calls == 1)
        #expect(await harness.callCount("r1") == 1)
    }

    @Test("automatic refresh stays shared after foreground finishes and after completion")
    @MainActor
    func automaticRefreshForegroundAndCompletion() async throws {
        let harness = FavoriteSessionOperationHarness(defaultBehavior: .gatedSuccess("1"))
        let session = makeSession(harness: harness, foregroundBudget: .milliseconds(10))
        let fixture = try FavoriteModelFixture()
        defer { fixture.cleanUp() }
        let model = fixture.makeModel(refreshSession: session)
        let room = sessionRoom(plugin: "source-a", id: "r1")
        model.roomList = [room]
        await model.refreshStatesAndApply(members: [room], trigger: .automatic)
        await harness.waitUntilStarted(1)
        for _ in 0..<24 {
            await model.refreshStatesAndApply(members: [room], trigger: .automatic)
        }
        #expect(await harness.callCount("r1") == 1)
        #expect(await harness.wasCancelled("r1") == false)
        await harness.release("r1")
        try await waitUntil { model.lastFavoriteRefreshSummary != nil && !model.hasActiveFavoriteRefresh }
        await model.refreshStatesAndApply(members: [room], trigger: .automatic)
        #expect(await harness.callCount("r1") == 1)
        #expect(!model.shouldSync())
    }

    @Test("freshness permits manual refresh, 5-minute expiry and changed membership")
    @MainActor
    func automaticRefreshFreshness() async throws {
        var now = Date(timeIntervalSince1970: 1_000)
        let harness = FavoriteSessionOperationHarness(defaultBehavior: .success("1"))
        let fixture = try FavoriteModelFixture()
        defer { fixture.cleanUp() }
        let model = fixture.makeModel(
            refreshSession: makeSession(harness: harness),
            refreshNow: { now },
            refreshStrategyProvider: { .automatic }
        )
        let room = sessionRoom(plugin: "source-a", id: "r1")
        model.roomList = [room]
        await model.refreshStatesAndApply(members: [room], trigger: .automatic)
        try await waitUntil { model.lastFavoriteRefreshSummary != nil }
        let firstGeneration = model.currentFavoriteGenerationID
        now.addTimeInterval(299)
        await model.refreshStatesAndApply(members: [room], trigger: .automatic)
        #expect(model.currentFavoriteGenerationID == firstGeneration)
        #expect(await harness.callCount("r1") == 1)
        await model.refreshStatesAndApply(members: [room], trigger: .manual)
        try await waitUntil { model.lastFavoriteRefreshSummary?.generationID != firstGeneration && !model.hasActiveFavoriteRefresh }
        #expect(await harness.callCount("r1") == 2)
        now.addTimeInterval(300)
        #expect(model.shouldSync())
        await model.refreshStatesAndApply(members: [room], trigger: .automatic)
        #expect(await harness.callCount("r1") == 3)
        let added = sessionRoom(plugin: "source-a", id: "r2")
        model.roomList = [room, added]
        #expect(model.shouldSync())
        await model.refreshStatesAndApply(members: [room, added], trigger: .automatic)
        #expect(await harness.callCount("r2") == 1)
        #expect(await harness.callCount("r1") == 3)
    }
}

private actor FavoriteStartupResolverGate {
    private(set) var calls = 0
    private let firstCall = AsyncTestGate()

    func resolve(_ rooms: [LiveModel]) async -> [FavoriteResolvedPlugin] {
        calls += 1
        if calls == 1 { await firstCall.wait() }
        return rooms.map { FavoriteResolvedPlugin(pluginId: $0.userName) }
    }

    func waitUntilEntered() async { await firstCall.waitUntilEntered() }
    func release() async { await firstCall.release() }
}
