import Foundation
import Observation
import os
import Testing
@testable import AngelLiveCore

@Suite("Refresh strategy and caching", .serialized)
@MainActor
struct RefreshStrategyAndCachingTests {

    // MARK: - RefreshStrategy persistence & behavior

    @Test("RefreshStrategy defaults to balanced and persists across GeneralSettingModel instances")
    func refreshStrategyPersistenceAndCapabilities() throws {
        let suite = "RefreshStrategyTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let registrar = ObservationRegistrar()
        let first = GeneralSettingModel(defaults: defaults, changes: registrar)
        let second = GeneralSettingModel(defaults: defaults, changes: registrar)

        #expect(first.refreshStrategy == .balanced)
        #expect(RefreshStrategy.balanced.allowsColdStartAutoRefresh)
        #expect(!RefreshStrategy.balanced.allowsAutomaticReentryRefresh)
        #expect(RefreshStrategy.balanced.allowsPlaybackExitRoomRefresh)
        #expect(RefreshStrategy.balanced.showsStaleRefreshCue)

        first.refreshStrategy = .automatic
        #expect(second.refreshStrategy == .automatic)
        #expect(RefreshStrategy.automatic.allowsColdStartAutoRefresh)
        #expect(RefreshStrategy.automatic.allowsAutomaticReentryRefresh)
        #expect(RefreshStrategy.automatic.allowsPlaybackExitRoomRefresh)
        #expect(!RefreshStrategy.automatic.showsStaleRefreshCue)

        first.refreshStrategy = .manualOnly
        #expect(second.refreshStrategy == .manualOnly)
        #expect(!RefreshStrategy.manualOnly.allowsColdStartAutoRefresh)
        #expect(!RefreshStrategy.manualOnly.allowsAutomaticReentryRefresh)
        #expect(!RefreshStrategy.manualOnly.allowsPlaybackExitRoomRefresh)
        #expect(!RefreshStrategy.manualOnly.showsStaleRefreshCue)
    }

    // MARK: - AppFavoriteModel strategy, 5-minute TTL, refreshRoom, refreshPlugin, newlyLiveCount

    @Test("AppFavoriteModel honors balanced, automatic, and manualOnly across cold start, 5-minute TTL, and playback exit")
    func favoriteStrategiesAndFiveMinuteTTL() async throws {
        @MainActor final class ClockAndStrategy {
            var now = Date(timeIntervalSince1970: 2_000_000)
            var strategy: RefreshStrategy = .balanced
        }
        let env = ClockAndStrategy()
        let harness = FavoriteRefreshSessionTests.FavoriteSessionOperationHarness(defaultBehavior: .success("1"))
        let session = FavoriteRefreshSession(
            operation: FavoriteRefreshOperation { room, pluginId, allowNotFoundRetry in
                try await harness.run(room: room, pluginId: pluginId, allowNotFoundRetry: allowNotFoundRetry)
            },
            pathObserver: FavoriteRefreshSessionTests.FixedFavoritePath(status: .satisfied),
            pluginResolver: FavoritePluginIDResolver { $0.userName },
            failureCacheInvalidator: .none
        )
        let fixture = try FavoriteModelFixture()
        defer { fixture.cleanUp() }

        let roomA = makeSessionRoom(plugin: "source-a", id: "rA", state: "0")
        let roomB = makeSessionRoom(plugin: "source-b", id: "rB", state: "0")
        #expect(await fixture.store.save([roomA, roomB]))

        let model = fixture.makeModel(
            refreshSession: session,
            refreshNow: { env.now },
            refreshStrategyProvider: { env.strategy }
        )

        // 1. manualOnly with non-empty local cache: displays local cache, zero network requests on cold start or exit.
        env.strategy = .manualOnly
        await model.syncWithActor(reason: .coldStart)
        #expect(model.roomList.count == 2)
        #expect(await harness.totalCalls == 0)
        #expect(!model.shouldSync(reason: .pageAppear))
        let exitResultManual = await model.refreshRoomAfterPlaybackExit(roomA)
        #expect(exitResultManual == nil)
        #expect(await harness.totalCalls == 0)

        // 2. balanced cold start: refreshes both rooms.
        env.strategy = .balanced
        #expect(model.shouldSync(reason: .coldStart))
        await model.syncWithActor(reason: .coldStart)
        try await waitUntilCondition { model.lastFavoriteRefreshSummary != nil }
        #expect(await harness.callCount("rA") == 1)
        #expect(await harness.callCount("rB") == 1)
        #expect(!model.isFavoriteDataStale())
        #expect(!model.shouldShowStaleRefreshIndicator())

        // Within 5 minutes: zero requests, not stale.
        env.now.addTimeInterval(299)
        #expect(!model.isFavoriteDataStale())
        #expect(!model.shouldSync(reason: .pageAppear))
        #expect(!model.shouldShowStaleRefreshIndicator())

        // Past 5 minutes in balanced mode: still no automatic re-entry scan, but stale cue activates.
        env.now.addTimeInterval(2)
        #expect(model.isFavoriteDataStale())
        #expect(model.shouldShowStaleRefreshIndicator())
        #expect(!model.shouldSync(reason: .pageAppear))
        #expect(!model.shouldSync(reason: .foregroundReturn))

        // Playback exit in balanced mode refreshes ONLY the exited room.
        let exitResult = await model.refreshRoomAfterPlaybackExit(roomA)
        #expect(exitResult?.succeeded == true)
        #expect(await harness.callCount("rA") == 2)
        #expect(await harness.callCount("rB") == 1)

        // 3. Switch to automatic mode: only expired room (rB) refreshes, rA stays fresh from playback exit!
        env.strategy = .automatic
        #expect(!model.shouldShowStaleRefreshIndicator())
        #expect(model.shouldSync(reason: .pageAppear))
        await model.syncWithActor(reason: .pageAppear)
        try await waitUntilCondition { !model.hasActiveFavoriteRefresh && model.lastFavoriteRefreshSummary != nil }
        #expect(await harness.callCount("rA") == 2)
        #expect(await harness.callCount("rB") == 2)
    }

    @Test("refreshRoom, refreshPlugin, and newlyLiveCount track state transitions accurately")
    func singleRoomAndPluginRefreshWithNewlyLiveSignal() async throws {
        var now = Date(timeIntervalSince1970: 3_000_000)
        let harness = FavoriteRefreshSessionTests.FavoriteSessionOperationHarness([
            "r1": [.success("1"), .success("1")],
            "r2": [.success("0"), .success("1")],
            "r3": [.success("1")]
        ])
        let session = FavoriteRefreshSession(
            operation: FavoriteRefreshOperation { room, pluginId, allowNotFoundRetry in
                try await harness.run(room: room, pluginId: pluginId, allowNotFoundRetry: allowNotFoundRetry)
            },
            pathObserver: FavoriteRefreshSessionTests.FixedFavoritePath(status: .satisfied),
            pluginResolver: FavoritePluginIDResolver { $0.userName },
            failureCacheInvalidator: .none
        )
        let fixture = try FavoriteModelFixture()
        defer { fixture.cleanUp() }
        let model = fixture.makeModel(refreshSession: session, refreshNow: { now })

        // r1 starts already live ("1"); r2 & r3 start offline ("0")
        let r1 = makeSessionRoom(plugin: "source-a", id: "r1", state: "1")
        let r2 = makeSessionRoom(plugin: "source-a", id: "r2", state: "0")
        let r3 = makeSessionRoom(plugin: "source-b", id: "r3", state: "0")
        model.roomList = [r1, r2, r3]

        // Single room refresh on r3: offline -> live
        let single = await model.refreshRoom(r3)
        #expect(single.succeeded)
        #expect(single.didBecomeLive)
        #expect(single.didChangeState)
        #expect(model.roomList.first(where: { $0.roomId == "r3" })?.liveState == "1")
        #expect(await harness.callCount("r1") == 0)
        #expect(await harness.callCount("r2") == 0)
        #expect(await harness.callCount("r3") == 1)

        // Plugin refresh on source-a: r1 stays live (0 new), r2 stays offline (0 new)
        now.addTimeInterval(10)
        let firstPluginNew = await model.refreshPlugin("source-a")
        #expect(firstPluginNew == 0)
        #expect(!model.hasNewlyLiveRoomsFromLastRefresh)
        #expect(await harness.callCount("r1") == 1)
        #expect(await harness.callCount("r2") == 1)
        #expect(await harness.callCount("r3") == 1)

        // Second plugin refresh on source-a: r2 goes offline -> live (1 newly live!)
        now.addTimeInterval(10)
        let secondPluginNew = await model.refreshPlugin("source-a")
        #expect(secondPluginNew == 1)
        #expect(model.hasNewlyLiveRoomsFromLastRefresh)
        #expect(model.lastRefreshNewlyLiveCount == 1)
        #expect(model.refreshingPluginIds.isEmpty)

        // Relative time formatter checks
        #expect(FavoriteRefreshTimeFormatter.relativeText(since: now, now: now.addingTimeInterval(30)) == "刚刚")
        #expect(FavoriteRefreshTimeFormatter.relativeText(since: now, now: now.addingTimeInterval(125)) == "2 分钟前")
        #expect(FavoriteRefreshTimeFormatter.relativeText(since: now, now: now.addingTimeInterval(7_200)) == "2 小时前")
    }

    // MARK: - FavoriteRefreshSession two-phase priority & tiered concurrency

    @Test("FavoriteRefreshSession schedules pinned > previously live > top 10 > remaining offline and applies 8/2 vs 12/3 concurrency")
    func priorityOrderingAndTieredConcurrency() async throws {
        let recordedOrder = OSAllocatedUnfairLock(initialState: [String]())
        let session = FavoriteRefreshSession(
            operation: FavoriteRefreshOperation { room, _, _ in
                recordedOrder.withLock { $0.append(room.roomId) }
                return room
            },
            pathObserver: FavoriteRefreshSessionTests.FixedFavoritePath(status: .satisfied),
            pluginResolver: FavoritePluginIDResolver { _ in "source-a" },
            failureCacheInvalidator: .none,
            policy: FavoriteRefreshRequestPolicy(
                foregroundBudget: .seconds(2),
                totalBudget: .seconds(10),
                maximumConcurrentRequests: 1,
                maximumConcurrentRequestsPerPlugin: 1
            )
        )

        var rooms: [LiveModel] = []
        for idx in 0..<12 {
            var room = makeSessionRoom(plugin: "source-a", id: "r\(idx)", state: "0")
            if idx == 11 {
                room.pinnedAt = Date(timeIntervalSince1970: 100) // Tier 0: pinned (even at index 11!)
            } else if idx == 10 {
                room.liveState = LiveState.live.rawValue // Tier 1: previously live (at index 10!)
            }
            rooms.append(room)
        }
        let handle = await session.start(members: rooms, trigger: .automatic)
        for await _ in handle.events {}

        let order = recordedOrder.withLock { $0 }
        #expect(order.count == 12)
        #expect(order[0] == "r11") // pinned first
        #expect(order[1] == "r10") // previously live second
        #expect(Array(order[2..<12]) == (0..<10).map { "r\($0)" }) // top 10 next

        // Verify default tiered concurrency limits: automatic 8/2 vs manual 12/3.
        let defaultPolicy = FavoriteRefreshRequestPolicy.default
        #expect(defaultPolicy.concurrencyLimits(for: .automatic) == (8, 2))
        #expect(defaultPolicy.concurrencyLimits(for: .manual) == (12, 3))

        let manualHarness = FavoriteRefreshSessionTests.FavoriteSessionOperationHarness(defaultBehavior: .gatedSuccess("1"))
        let manualSession = FavoriteRefreshSession(
            operation: FavoriteRefreshOperation { room, pluginId, allowNotFoundRetry in
                try await manualHarness.run(room: room, pluginId: pluginId, allowNotFoundRetry: allowNotFoundRetry)
            },
            pathObserver: FavoriteRefreshSessionTests.FixedFavoritePath(status: .satisfied),
            pluginResolver: FavoritePluginIDResolver { $0.userName },
            failureCacheInvalidator: .none,
            policy: .default
        )
        let manualRooms = (0..<40).map { makeSessionRoom(plugin: "p\($0 % 4)", id: "m\($0)") }
        let manualHandle = await manualSession.start(members: manualRooms, trigger: .manual)
        let manualDrain = Task { for await _ in manualHandle.events {} }
        await manualHarness.waitUntilStarted(12)
        #expect(await manualHarness.maximumActive == 12)
        #expect(await manualHarness.maximumActivePerPlugin.values.allSatisfy { $0 == 3 })
        await manualHarness.releaseAll()
        await manualDrain.value
    }

    // MARK: - CategoryRoomListModel 3-minute cooldown

    @Test("CategoryRoomListModel honors 3-minute cache cooldown for loadIfNeeded while explicit refresh bypasses it")
    func categoryRoomListThreeMinuteCooldown() async {
        var now = Date(timeIntervalSince1970: 5_000_000)
        var calls = 0
        let model = CategoryRoomListModel(cacheCooldown: 180, now: { now }) { _ in
            calls += 1
            return [TestFixture.room("room-\(calls)")]
        }

        await model.loadIfNeeded()
        #expect(calls == 1)
        #expect(model.lastRefreshedAt == now)
        #expect(model.isCacheFresh)

        // Within 3 minutes: loadIfNeeded hits memory cache.
        now.addTimeInterval(179)
        await model.loadIfNeeded()
        #expect(calls == 1)

        // Explicit manual refresh bypasses cooldown.
        await model.load(refresh: true)
        #expect(calls == 2)
        #expect(model.lastRefreshedAt == now)

        // After 3 minutes: loadIfNeeded fetches again.
        now.addTimeInterval(180)
        #expect(!model.isCacheFresh)
        await model.loadIfNeeded()
        #expect(calls == 3)
    }

    // MARK: - PluginHomeFeedModel scoped refresh & 3-minute failure backoff

    @Test("PluginHomeFeedModel supports scoped selectedPluginId refresh and 3-minute failure backoff")
    func homeFeedScopedRefreshAndFailureBackoff() async throws {
        let dir = temporaryDirectoryURL()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PluginHomeFeedCacheStore(fileURL: dir.appendingPathComponent("home.json"))

        var now = Date(timeIntervalSince1970: 6_000_000)
        let requestedIds = OSAllocatedUnfairLock(initialState: [String]())
        let shouldFailB = OSAllocatedUnfairLock(initialState: true)
        let dto = try JSONDecoder().decode(PluginHomeFeedDTO.self, from: Data("""
        {"schemaVersion":1,"revision":"v1","ttlSeconds":60,"banners":[],"sections":[]}
        """.utf8))

        let service = PluginHomeFeedService { pluginId, _ in
            requestedIds.withLock { $0.append(pluginId) }
            if pluginId == "source-b", shouldFailB.withLock({ $0 }) {
                throw URLError(.timedOut)
            }
            return dto
        }
        let model = PluginHomeFeedModel(
            service: service,
            cacheStore: store,
            now: { now },
            platformProvider: { _ in
                [
                    LiveParseJSPlatform(pluginId: "source-a", liveTypes: [.placeholder], platformName: "A"),
                    LiveParseJSPlatform(pluginId: "source-b", liveTypes: [.placeholder], platformName: "B")
                ]
            }
        )

        // Initial refresh: source-a succeeds, source-b fails and records lastFailedAt.
        await model.refresh(installedPluginIds: ["source-a", "source-b"])
        #expect(model.lastFailedAt(for: "source-b") == now)
        #expect(model.lastFailedAt(for: "source-a") == nil)

        // After 100s (TTL 60s expired for A, but B still inside 180s backoff): only A refetches automatically.
        requestedIds.withLock { $0.removeAll() }
        now.addTimeInterval(100)
        await model.refresh(installedPluginIds: ["source-a", "source-b"])
        #expect(requestedIds.withLock { $0 } == ["source-a"])

        // Scoped force refresh when source-a is selected: ONLY source-a refreshes.
        model.selectPlatform(pluginId: "source-a")
        requestedIds.withLock { $0.removeAll() }
        await model.refresh(installedPluginIds: ["source-a", "source-b"], force: true, scopedToSelectedPlugin: true)
        #expect(requestedIds.withLock { $0 } == ["source-a"])

        // After 180s from failure: backoff expires for source-b and it retries automatically.
        shouldFailB.withLock { $0 = false }
        model.selectPlatform(pluginId: nil)
        requestedIds.withLock { $0.removeAll() }
        now.addTimeInterval(85)
        await model.refresh(installedPluginIds: ["source-a", "source-b"])
        #expect(Set(requestedIds.withLock { $0 }) == ["source-a", "source-b"])
        #expect(model.lastFailedAt(for: "source-b") == nil)
    }

    // MARK: - PluginSourceManager 15-minute index cache TTL

    @Test("PluginSourceManager caches remote indexes for 15 minutes unless force is true")
    func pluginSourceManagerFifteenMinuteIndexCache() async throws {
        let root = temporaryDirectoryURL()
        let suite = "PluginSourceCacheTests.\(UUID().uuidString)"
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            SourceCacheCountingURLProtocol.reset()
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }

        let sourceURL = "https://cache-test.example.invalid/index.json"
        let item = LiveParseRemotePluginItem(
            pluginId: "fixture.plugin",
            version: "1.0.0",
            platformName: "Fixture",
            zipURL: "https://cache-test.example.invalid/plugin.zip",
            sha256: String(repeating: "a", count: 64)
        )
        let data = try JSONEncoder().encode(LiveParseRemotePluginIndex(apiVersion: 1, generatedAt: nil, plugins: [item]))
        SourceCacheCountingURLProtocol.register(url: sourceURL, data: data)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SourceCacheCountingURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set([sourceURL], forKey: "AngelLive.PluginSource.URLs")
        var now = Date(timeIntervalSince1970: 7_000_000)
        let storage = try LiveParsePluginStorage(baseDirectory: root)
        let runtime = LiveParsePluginManager(storage: storage, session: session)
        let manager = PluginSourceManager(
            pluginManager: runtime,
            defaults: defaults,
            syncSourceChanges: false,
            now: { now }
        )

        // First load hits network.
        await manager.fetchAllSourceIndexes()
        #expect(SourceCacheCountingURLProtocol.count(for: sourceURL) == 1)
        #expect(manager.isSourceIndexCacheFresh(for: sourceURL))

        // Within 15 minutes: passive fetchAllSourceIndexes & refreshAvailableUpdates skip network.
        now.addTimeInterval(899)
        await manager.fetchAllSourceIndexes()
        await manager.refreshAvailableUpdates()
        #expect(SourceCacheCountingURLProtocol.count(for: sourceURL) == 1)

        // Explicit force: true bypasses 15-minute cache.
        await manager.refreshAvailableUpdates(force: true)
        #expect(SourceCacheCountingURLProtocol.count(for: sourceURL) == 2)

        // After 15 minutes: cache expires and passive refresh fetches again.
        now.addTimeInterval(900)
        #expect(!manager.isSourceIndexCacheFresh(for: sourceURL))
        await manager.refreshAvailableUpdates()
        #expect(SourceCacheCountingURLProtocol.count(for: sourceURL) == 3)
    }

    private func waitUntilCondition(_ predicate: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !predicate(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func makeSessionRoom(plugin: String, id: String, state: String = "0") -> LiveModel {
        LiveModel(
            userName: plugin,
            roomTitle: "Title \(id)",
            roomCover: "cover",
            userHeadImg: "avatar",
            liveType: LiveType(rawValue: "fixture-source")!,
            liveState: state,
            userId: "u-\(id)",
            roomId: id,
            liveWatchedCount: nil
        )
    }
}

private final class SourceCacheCountingURLProtocol: URLProtocol {
    private struct State: Sendable {
        var payloads: [String: Data] = [:]
        var counts: [String: Int] = [:]
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static func register(url: String, data: Data) {
        state.withLock { $0.payloads[url] = data }
    }

    static func count(for url: String) -> Int {
        state.withLock { $0.counts[url, default: 0] }
    }

    static func reset() {
        state.withLock { $0 = State() }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "cache-test.example.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let urlString = request.url?.absoluteString ?? ""
        let payload = Self.state.withLock { state -> Data? in
            state.counts[urlString, default: 0] += 1
            return state.payloads[urlString]
        }
        guard let payload, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
