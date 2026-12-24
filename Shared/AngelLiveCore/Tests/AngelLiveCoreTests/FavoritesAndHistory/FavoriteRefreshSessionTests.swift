import Foundation
import Observation
import Testing

@testable import AngelLiveCore

@Suite("Favorite refresh session", .serialized)
struct FavoriteRefreshSessionTests {
    @Test("failure diagnostics are structured, bounded, and omit raw error messages")
    func structuredFailureDiagnostic() {
        let room = sessionRoom(
            plugin: "ignored",
            id: "room\n\"42\"",
            userId: String(repeating: "u", count: 200)
        )
        let failure = FavoriteRefreshFailure(
            kind: .authenticationRequired,
            underlyingError: FavoriteRefreshUnderlyingError(
                domain: "NSURLErrorDomain\nInjected",
                code: -1009
            ),
            standardCode: .authRequired,
            receivedHTTPResponse: false,
            attempts: 2,
            elapsed: .milliseconds(125),
            pluginId: "fixture.plugin"
        )
        let classified = favoriteRefreshFailure(from: failure, pluginId: "fixture.plugin")
        #expect(classified == failure)
        let diagnostic = FavoriteRefreshFailureDiagnostic(room: room, failure: classified)
        let line = diagnostic.logLine(
            generationID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            index: 1,
            total: 27
        )

        #expect(line.contains("index=1/27"))
        #expect(line.contains("pluginId=\"fixture.plugin\""))
        #expect(line.contains("roomFingerprint="))
        #expect(line.contains("kind=authenticationRequired"))
        #expect(line.contains("standardCode=AUTH_REQUIRED"))
        #expect(line.contains("underlyingDomain=\"NSURLErrorDomain\\nInjected\""))
        #expect(line.contains("underlyingCode=-1009"))
        #expect(line.contains("receivedHTTPResponse=false attempts=2"))
        #expect(diagnostic.elapsed == .milliseconds(125))
        #expect(line.contains("elapsed=\(failure.elapsed)"))
        #expect(!line.contains("收藏状态刷新失败"))
        #expect(!line.contains("room\n\"42\""))
        #expect(!line.contains(String(repeating: "u", count: 200)))
        #expect(line.count < 700)
    }

    @Test("fast result arrives before slow result and foreground budget does not cancel slow work")
    func incrementalResultAndForegroundBudget() async throws {
        let harness = FavoriteSessionOperationHarness([
            "fast": [.success("1")],
            "slow": [.gatedSuccess("2")]
        ])
        let timing = GatedForegroundTiming()
        let session = makeSession(harness: harness, timing: timing, foregroundBudget: .milliseconds(30))
        let handle = await session.start(
            members: [sessionRoom(plugin: "a", id: "fast"), sessionRoom(plugin: "b", id: "slow")],
            trigger: .automatic
        )
        let fastUpdated = AsyncTestSignal()
        let collector = Task {
            var events: [FavoriteRefreshEvent] = []
            for await event in handle.events {
                events.append(event)
                if case .roomUpdated(_, _, let room) = event, room.roomId == "fast" {
                    await fastUpdated.signal()
                }
            }
            return events
        }

        await harness.waitUntilStarted(2)
        await fastUpdated.wait()
        await timing.releaseSleep()
        await handle.foregroundCompletion.value
        #expect(await harness.wasCancelled("slow") == false)
        #expect(await harness.callCount("fast") == 1)
        #expect(await harness.callCount("slow") == 1)

        await harness.release("slow")
        let events = await collector.value
        let updatedIDs = events.compactMap { event -> String? in
            guard case .roomUpdated(_, _, let room) = event else { return nil }
            return room.roomId
        }
        #expect(updatedIDs.first == "fast")
        #expect(updatedIDs == ["fast", "slow"])
        #expect(events.contains { if case .foregroundFinished = $0 { true } else { false } })
    }

    @Test("DNS failure opens only its plugin circuit and preserves the other plugin")
    func strongFailureIsPluginScoped() async {
        let harness = FavoriteSessionOperationHarness([
            "a1": [.failure(.dns)],
            "b1": [.success("1")],
            "b2": [.success("1")]
        ], defaultBehavior: .success("1"))
        let session = makeSession(
            harness: harness,
            foregroundBudget: .seconds(1),
            globalLimit: 2,
            pluginLimit: 1
        )
        let rooms = (1...5).map { sessionRoom(plugin: "a", id: "a\($0)") }
            + (1...2).map { sessionRoom(plugin: "b", id: "b\($0)") }
        let handle = await session.start(members: rooms, trigger: .automatic)
        let events = await collectEvents(handle.events)
        let summary = completedSummary(in: events)

        #expect(await harness.totalCalls(forPlugin: "a") == 1)
        #expect(await harness.totalCalls(forPlugin: "b") == 2)
        #expect(summary?.succeeded == 2)
        #expect(summary?.skipped == 4)
        #expect(events.contains {
            if case .pluginUnavailable(_, "a", 4) = $0 { return true }
            return false
        })
    }

    @Test("one connection loss is suspect and the second opens the circuit")
    func connectionLossNeedsTwoFailures() async {
        let harness = FavoriteSessionOperationHarness([
            "r1": [.failure(.connectionLost)],
            "r2": [.failure(.connectionLost)]
        ], defaultBehavior: .success("1"))
        let session = makeSession(harness: harness, pluginLimit: 1)
        let rooms = (1...5).map { sessionRoom(plugin: "a", id: "r\($0)") }
        let events = await collectEvents((await session.start(members: rooms, trigger: .automatic)).events)

        #expect(await harness.totalCalls == 2)
        #expect(completedSummary(in: events)?.skipped == 3)
    }

    @Test("timeout and business failures never open the plugin network circuit")
    func nonCircuitFailuresRunEveryRoom() async {
        let harness = FavoriteSessionOperationHarness([
            "r1": [.failure(.timeout)],
            "r2": [.failure(.authenticationRequired)],
            "r3": [.failure(.notFound)],
            "r4": [.failure(.upstream)]
        ])
        let session = makeSession(harness: harness, pluginLimit: 1)
        let rooms = (1...4).map { sessionRoom(plugin: "a", id: "r\($0)") }
        let events = await collectEvents((await session.start(members: rooms, trigger: .automatic)).events)

        #expect(await harness.totalCalls == 4)
        #expect(completedSummary(in: events)?.skipped == 0)
        #expect(!events.contains { if case .pluginUnavailable = $0 { true } else { false } })
    }

    @Test("unsatisfied path starts no requests and keeps every room stale")
    func offlinePathSkipsNetwork() async {
        let harness = FavoriteSessionOperationHarness(defaultBehavior: .success("1"))
        let session = makeSession(harness: harness, path: .unsatisfied)
        let rooms = (1...6).map { sessionRoom(plugin: "a", id: "r\($0)") }
        let events = await collectEvents((await session.start(members: rooms, trigger: .automatic)).events)

        #expect(await harness.totalCalls == 0)
        #expect(completedSummary(in: events)?.skipped == 6)
        #expect(events.filter { if case .roomStale = $0 { true } else { false } }.count == 6)
    }

    @Test("URLSession device-offline evidence stops all remaining plugin queues")
    func runtimeOfflineFailureIsGlobalForGeneration() async {
        let harness = FavoriteSessionOperationHarness([
            "a1": [.failure(.deviceOffline)]
        ], defaultBehavior: .success("1"))
        let session = makeSession(harness: harness, globalLimit: 1, pluginLimit: 1)
        let rooms = [
            sessionRoom(plugin: "a", id: "a1"),
            sessionRoom(plugin: "a", id: "a2"),
            sessionRoom(plugin: "b", id: "b1"),
            sessionRoom(plugin: "b", id: "b2")
        ]
        let events = await collectEvents((await session.start(members: rooms, trigger: .automatic)).events)

        #expect(await harness.totalCalls == 1)
        #expect(completedSummary(in: events)?.skipped == 3)
    }

    @Test("global and per-plugin concurrency limits bound a 160-room refresh")
    func boundedConcurrency() async {
        let harness = FavoriteSessionOperationHarness(defaultBehavior: .gatedSuccess("1"))
        let session = makeSession(
            harness: harness,
            foregroundBudget: .seconds(2),
            globalLimit: FavoriteRefreshRequestPolicy.default.maximumConcurrentRequests,
            pluginLimit: FavoriteRefreshRequestPolicy.default.maximumConcurrentRequestsPerPlugin
        )
        let rooms = (0..<160).map {
            sessionRoom(plugin: "p\($0 % 4)", id: "r\($0)")
        }
        let handle = await session.start(members: rooms, trigger: .automatic)
        let collector = Task { await collectEvents(handle.events) }
        await harness.waitUntilStarted(20)

        #expect(await harness.maximumActive == 20)
        #expect(await harness.maximumActivePerPlugin.values.allSatisfy { $0 == 5 })
        #expect(await harness.totalCalls == 20)

        await harness.releaseAll()
        _ = await collector.value
        #expect(await harness.totalCalls == 160)
        #expect(await harness.maximumActive <= 20)
        #expect(await harness.maximumActivePerPlugin.values.allSatisfy { $0 <= 5 })
    }

    @Test("large refresh resolves plugin metadata once and buckets progress events")
    func largeRefreshUsesOneMetadataSnapshot() async {
        let resolverCounter = FavoriteBatchResolverCounter()
        let session = FavoriteRefreshSession(
            operation: FavoriteRefreshOperation { room, _, _ in room },
            pathObserver: FixedFavoritePath(status: .satisfied),
            pluginResolver: FavoritePluginIDResolver(batch: { rooms in
                await resolverCounter.resolve(rooms)
            }),
            failureCacheInvalidator: .none,
            policy: FavoriteRefreshRequestPolicy(
                foregroundBudget: .seconds(2),
                totalBudget: .seconds(20),
                maximumConcurrentRequests: 8,
                maximumConcurrentRequestsPerPlugin: 3
            )
        )
        let rooms = (0..<160).map { sessionRoom(plugin: "ignored", id: "r\($0)") }
        let handle = await session.start(members: rooms, trigger: .automatic)
        let events = await collectEvents(handle.events)

        #expect(await resolverCounter.callCount == 1)
        #expect(handle.pluginTotals == ["snapshot-plugin": 160])
        #expect(handle.pluginDisplayNames == ["snapshot-plugin": "Snapshot Plugin"])
        #expect(handle.roomKeys.count == 160)
        #expect(handle.roomKeys.allSatisfy { $0.contains("_u_") })
        let progressCount = events.reduce(into: 0) { count, event in
            if case .pluginProgress = event { count += 1 }
        }
        #expect(progressCount == 21)
    }

    @Test("a plugin success disables the compatibility NOT_FOUND retry for later rooms")
    func successfulPluginDisablesNotFoundRetry() async {
        let harness = FavoriteSessionOperationHarness([
            "r1": [.success("1")],
            "r2": [.failure(.notFound)]
        ])
        let session = makeSession(harness: harness, pluginLimit: 1)
        let rooms = [sessionRoom(plugin: "a", id: "r1"), sessionRoom(plugin: "a", id: "r2")]
        _ = await collectEvents((await session.start(members: rooms, trigger: .automatic)).events)

        #expect(await harness.notFoundRetryFlags == [true, false])
    }

    @Test("manual refresh invalidates failure cache and replaces the old generation")
    func manualRefreshCreatesNewGeneration() async {
        let harness = FavoriteSessionOperationHarness([
            "r1": [.gatedSuccess("2"), .success("1")]
        ])
        let invalidation = InvalidationCounter()
        let session = makeSession(
            harness: harness,
            invalidator: FavoriteHTTPFailureCacheInvalidator { await invalidation.increment() }
        )
        let room = sessionRoom(plugin: "a", id: "r1")
        let first = await session.start(members: [room], trigger: .automatic)
        await harness.waitUntilStarted(1)
        let second = await session.start(members: [room], trigger: .manual)
        let events = await collectEvents(second.events)

        #expect(first.generationID != second.generationID)
        #expect(await invalidation.count == 1)
        #expect(events.contains {
            if case .roomUpdated(let generation, _, let updated) = $0 {
                return generation == second.generationID && updated.liveState == "1"
            }
            return false
        })
        #expect(await harness.wasCancelled("r1"))
    }

    @Test("terminating the sole event consumer cancels session-owned work")
    func consumerTerminationCancelsWork() async throws {
        let harness = FavoriteSessionOperationHarness(defaultBehavior: .gatedSuccess("1"))
        let session = makeSession(harness: harness, foregroundBudget: .seconds(2))
        let handle = await session.start(
            members: [sessionRoom(plugin: "a", id: "r1")],
            trigger: .automatic
        )
        let consumer = Task {
            for await _ in handle.events {
                try Task.checkCancellation()
            }
        }
        await harness.waitUntilStarted(1)
        consumer.cancel()
        _ = await consumer.result

        for _ in 0..<100 where !(await harness.wasCancelled("r1")) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await harness.wasCancelled("r1"))
    }
}

private actor InvalidationCounter {
    private(set) var count = 0
    func increment() { count += 1 }
}

private actor FavoriteBatchResolverCounter {
    private(set) var callCount = 0

    func resolve(_ rooms: [LiveModel]) -> [FavoriteResolvedPlugin] {
        callCount += 1
        return rooms.map { _ in
            FavoriteResolvedPlugin(
                pluginId: "snapshot-plugin",
                displayName: "Snapshot Plugin",
                identityKey: .userId,
                preserveFavoriteRoomInfoOnRefresh: true
            )
        }
    }
}

private func collectEvents(_ stream: AsyncStream<FavoriteRefreshEvent>) async -> [FavoriteRefreshEvent] {
    var events: [FavoriteRefreshEvent] = []
    for await event in stream { events.append(event) }
    return events
}

private func completedSummary(in events: [FavoriteRefreshEvent]) -> FavoriteRefreshSummary? {
    events.compactMap { event in
        guard case .completed(_, let summary) = event else { return nil }
        return summary
    }.last
}
