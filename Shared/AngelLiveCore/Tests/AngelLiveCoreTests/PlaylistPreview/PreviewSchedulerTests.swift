import Foundation
import Testing
@testable import AngelLiveCore

private actor FrameProbe: PreviewFrameProviding {
    let gate = AsyncTestGate()
    let cancelled = AsyncTestSignal()
    private(set) var calls = 0

    func frame(for input: PlaylistPreviewInput, limits: PreviewFrameLimits) async -> PreviewFrameResult {
        calls += 1
        await withTaskCancellationHandler {
            await gate.wait()
        } onCancel: { [cancelled] in Task { await cancelled.signal() } }
        return .init(.failure(.cancelled), received: 2048)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct PreviewSchedulerTests {
    let f = PreviewFixture()

    @Test func singleLineInputDoesNotProbeOrMergeScopedHeaders() async throws {
        let h = PlaylistPlatformServiceTests.Harness()
        let item = try h.addInstance()
        let service = PlaylistPlatformService(store: h.store, fetcher: h.fetcher, cacheDirectory: nil,
                                              previewPrivacy: f.privacy)
        let text = """
        #EXTM3U
        #EXTINF:-1,Channel
        #EXTVLCOPT:http-user-agent=fixture
        #KODIPROP:manifest_headers=X-Request=index&Host=other&Cookie=discard
        #KODIPROP:stream_headers=X-Request=media&X-Invalid=a%0D%0Ab
        https://example.invalid/live.m3u8
        #EXTINF:-1,Channel
        https://example.invalid/b.ts
        """
        let list = try M3UPlaylistParser.parse(text: text)
        let room = PlaylistPlatformService.roomId(for: list.channels[0])
        let key = ChannelKey(scope: f.privacy.scope, instanceID: item.id, roomID: room)
        #expect(try await service.cachedPreviewInput(for: key) == nil)
        h.fetcher.set(item.sourceURL, text)
        _ = try await service.refresh(instanceID: item.id)
        let input = try #require(await service.cachedPreviewInput(for: key))
        #expect(input.manifestHeaders == ["x-request": "index", "user-agent": "fixture"])
        #expect(input.streamHeaders == ["x-request": "media", "user-agent": "fixture"])
        let url = try #require(URL(string: list.channels[0].lines[1].url))
        try await service.recordSuccessfulPreviewLine(for: key, originalURL: url)
        let next = try #require(await service.cachedPreviewInput(for: key))
        #expect(next.url == url && next.identity != input.identity)
        #expect(h.fetcher.requestCount(item.sourceURL) == 1)
        for line in list.channels[0].lines { #expect(h.fetcher.requestCount(line.url) == 0) }
    }

    @Test func concurrentReservationAndMidnightPersistence() async throws {
        let suite = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let budget = PreviewBudget(persist: true, suite: suite)
        let start = Calendar.current.startOfDay(for: .now) + 100
        let first = try #require(await budget.reserve(instanceID: f.id, host: "a", at: start))
        #expect(await budget.reserve(instanceID: f.id, host: "b", at: start) == nil)
        #expect(await budget.reserve(instanceID: UUID(), host: "A.", at: start) == nil)
        let second = try #require(await budget.reserve(instanceID: UUID(), host: "b", at: start))
        #expect(await budget.claim(host: "a", for: second) == false)
        #expect(await budget.reserve(instanceID: UUID(), host: "c", at: start) == nil)
        await budget.settle(first, received: 4 << 20, at: start)
        await budget.settle(second, received: 4 << 20, at: start)
        async let a = budget.reserve(instanceID: UUID(), host: "a", at: start)
        async let b = budget.reserve(instanceID: UUID(), host: "b", at: start)
        let slots = await [a, b].compactMap { $0 }
        #expect(slots.count == 1)
        await budget.settle(try #require(slots.first), received: 4 << 20, at: start)
        #expect(await budget.remaining(at: start + 59) == 0)
        #expect(await budget.remaining(at: start + 60) == 12 << 20)
        for index in 1...22 {
            let time = start + Double(index) * 60
            let token = try #require(await budget.reserve(instanceID: f.id, host: "a", at: time))
            await budget.settle(token, received: 4 << 20, at: time)
        }
        let reopened = PreviewBudget(persist: true, suite: suite)
        #expect(await reopened.remaining(at: start + 2000) == 0)
        let tomorrow = try #require(Calendar.current.date(byAdding: .day, value: 1, to: start))
        #expect(await reopened.remaining(at: tomorrow) == 12 << 20)
    }

    @Test func partialReservationSettlesActualBytesOnlyOnce() async throws {
        let budget = PreviewBudget(minuteLimit: (4 << 20) + 1)
        let first = try #require(await budget.reserve(instanceID: UUID(), host: "a"))
        let second = try #require(await budget.reserve(instanceID: UUID(), host: "b"))
        #expect(second.limit == 1)
        await budget.settle(first, received: 2)
        await budget.settle(first, received: 2)
        #expect(await budget.remaining() == (4 << 20) - 2)
    }

    @Test func gatesAndDeterministicBackoff() {
        #expect(!PreviewNetwork(.wifi).permits(.off))
        #expect(PreviewNetwork(.wifi).permits(.wifiOnly))
        #expect(!PreviewNetwork(.wired).permits(.wifiOnly))
        #expect(PreviewNetwork(.wired).permits(.automatic))
        for path in [PreviewNetwork(.wifi, expensive: true), .init(.wired, constrained: true), .init(.cellular), .init(.unknown)] {
            #expect(!path.permits(.automatic))
        }
        var lease = PreviewDemandLease(identity: f.identity(), visibleFraction: 0.59)
        #expect(lease.delay(tv: false) == nil)
        lease.visibleFraction = 0.6
        #expect(lease.delay(tv: false) == .milliseconds(600))
        #expect(lease.delay(tv: true) == nil)
        lease.focused = true
        #expect(lease.delay(tv: true) == .milliseconds(800))
        var state = PreviewBackoff()
        let now = Date.now
        for duration in [300.0, 900.0, 3600.0] {
            state.record(.timeout, at: now)
            #expect(state.until == now + duration)
        }
        #expect(state.isolated)
        state.record(nil, at: now)
        for reason in [PreviewFrameFailure.budget, .offline, .cancelled] { state.record(reason, at: now) }
        #expect(state.until == now + 600 && state.failures == 0)
        state.record(.http(429, retryAfter: 7200), at: now)
        #expect(state.until == now + 7200)
        for reason in [PreviewFrameFailure.unsupported, .http(403, retryAfter: nil), .http(404, retryAfter: nil)] {
            state.record(reason, at: now)
            #expect(state.until == now + 86400)
        }
    }

    @Test(arguments: ["release", "buffer", "start", "power", "thermal", "background", "watch", "off", "account", "network"])
    func deduplicatesAndCancels(_ action: String) async throws {
        let dir = try GuideFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PreviewSnapshotStore(directory: dir, privacy: f.privacy)
        try await store.updateSettings(.init(liveStreamPreviewMode: .wifiOnly))
        let id = f.identity()
        let url = try #require(URL(string: "https://example.invalid/stream.ts"))
        let probe = FrameProbe()
        let budget = PreviewBudget()
        let scheduler = PreviewScheduler(store: store, budget: budget, immediate: true) { _ in
            PlaylistPreviewInput(identity: id, url: url)
        }
        await scheduler.connect(probe, observeSystem: false)
        await scheduler.updateNetwork(.init(.wifi))
        await scheduler.setPlayback(.playing(instanceID: f.id))
        let one = PreviewDemandLease(identity: id, visibleFraction: 1)
        let two = PreviewDemandLease(identity: id, visibleFraction: 1, hovering: true)
        await scheduler.update(one)
        await scheduler.update(two)
        #expect(await probe.calls == 0)
        await scheduler.setPlayback(.playing(instanceID: UUID()))
        await probe.gate.waitUntilEntered()
        await scheduler.release(one.id)
        #expect(await probe.calls == 1)
        var off: Task<Void, Error>?
        switch action {
        case "release": await scheduler.release(two.id)
        case "buffer": await scheduler.setPlayback(.buffering)
        case "start": await scheduler.setPlayback(.starting)
        case "power": await scheduler.setPower(lowPower: true, thermal: .nominal)
        case "thermal": await scheduler.setPower(lowPower: false, thermal: .serious)
        case "background": await scheduler.setForeground(false)
        case "watch":
            let image = try f.image()
            #expect(try await store.capture(id, kind: .watchSnapshot, generation: 0) { image })
        case "off": off = Task { try await store.updateSettings(.init()) }
        case "network": await scheduler.updateNetwork(.init(.cellular))
        default: await scheduler.invalidate()
        }
        await probe.cancelled.wait()
        await probe.gate.release()
        try await off?.value
        await scheduler.drain()
        #expect(await budget.inFlight == 0)
        #expect(await budget.remaining() == (12 << 20) - 2048)
        #expect(await probe.calls == 1)
    }
}
