import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Danmaku session coordinator")
@MainActor
struct DanmakuSessionCoordinatorTests {
    @Test(.timeLimit(.minutes(1)))
    func cancellationClearsCurrentAttemptWhileResolverIsStillSuspended() async throws {
        let loader = DeferredSessionPlans()
        let fixture = SessionFixture(load: { _, room in await loader.load(room.roomId) })
        let (cancelled, signal) = AsyncStream<Void>.makeStream()
        var cancellation = cancelled.makeAsyncIterator()
        let task = try started(fixture.start("a", onCancelled: { signal.finish() }))
        await loader.waitForRequest("a")
        task.cancel()
        _ = await cancellation.next()
        #expect(fixture.cancellations == ["a"])
        #expect(!fixture.coordinator.isLoading)
        #expect(!fixture.coordinator.isConnected)
        loader.resolve("a", plan: websocketPlan)
        await task.value
        #expect(fixture.transports.isEmpty)
        #expect(fixture.failures.isEmpty)
    }

    @Test func cancelledTaskCannotInstallLatePlanAndCanRetry() async throws {
        let loader = DeferredSessionPlans()
        let fixture = SessionFixture(load: { _, room in await loader.load(room.roomId) })
        let first = try started(fixture.start("a"))
        await loader.waitForRequest("a")
        #expect(isAlreadyActive(fixture.start("a")))
        first.cancel()
        #expect(!fixture.coordinator.isLoading)
        let retry = try started(fixture.start("a"))
        await loader.waitForRequest("a", count: 2)
        loader.resolve("a", plan: websocketPlan)
        await first.value
        #expect(fixture.coordinator.isLoading)
        #expect(fixture.transports.isEmpty)
        #expect(fixture.cancellations.isEmpty)
        loader.resolve("a", plan: websocketPlan)
        await retry.value
        #expect(fixture.transports.count == 1)
        #expect(fixture.failures.isEmpty)
        fixture.coordinator.disconnect()
    }

    @Test func cancellationErrorReleasesLoadingAndAllowsRetry() async throws {
        var calls = 0
        let fixture = SessionFixture(load: { _, _ in
            calls += 1
            if calls == 1 { throw CancellationError() }
            return websocketPlan
        })
        let first = try started(fixture.start("a"))
        await first.value
        #expect(!fixture.coordinator.isLoading)
        #expect(!fixture.coordinator.isConnected)
        #expect(fixture.failures.isEmpty)
        #expect(fixture.cancellations == ["a"])
        let retry = try started(fixture.start("a"))
        await retry.value
        #expect(fixture.transports.count == 1)
        fixture.coordinator.disconnect()
    }

    @Test func switchingModesDetachesBeforeDisconnectAndIgnoresRetiredCallbacks() async throws {
        var plans = [websocketPlan, pollingPlan, websocketPlan]
        let fixture = SessionFixture(load: { _, _ in plans.removeFirst() })
        let a = try started(fixture.start("a"))
        await a.value
        let old = try #require(fixture.transports.first)
        let retired = try #require(old.delegate)
        retired.webSocketDidConnect()
        #expect(fixture.coordinator.isConnected)
        #expect(isAlreadyActive(fixture.start("a")))
        retired.webSocketIsReconnecting(attempt: 1, maxAttempts: 0)
        #expect(fixture.coordinator.isLoading)
        #expect(isAlreadyActive(fixture.start("a")))
        retired.webSocketDidDisconnect(error: nil)
        #expect(!fixture.coordinator.isLoading)
        #expect(!fixture.coordinator.isConnected)
        let b = try started(fixture.start("a"))
        #expect(old.events == ["delegate-set", "connect", "delegate-cleared", "disconnect"])
        await b.value
        let current = try #require(fixture.transports.last)
        #expect(current.kind == .httpPolling)
        current.delegate?.webSocketDidConnect()
        let connectedCount = fixture.delegate.connected
        retired.webSocketDidDisconnect(error: nil)
        retired.webSocketIsReconnecting(attempt: 2, maxAttempts: 0)
        retired.webSocketDidConnect()
        #expect(fixture.delegate.connected == connectedCount)
        #expect(fixture.delegate.disconnected == 1)
        #expect(fixture.delegate.reconnecting == [1])
        #expect(fixture.coordinator.isConnected)
        current.delegate?.webSocketDidDisconnect(error: nil)
        let again = try started(fixture.start("a"))
        #expect(current.events == ["delegate-set", "connect", "delegate-cleared", "disconnect"])
        await again.value
        #expect(fixture.transports.last?.kind == .websocket)
        fixture.coordinator.disconnect()
    }

    @Test func lateRoomAPlanCannotClearOrReplaceRoomB() async throws {
        let loader = DeferredSessionPlans()
        let fixture = SessionFixture(load: { _, room in await loader.load(room.roomId) })
        let a = try started(fixture.start("a"))
        await loader.waitForRequest("a")
        let b = try started(fixture.start("b"))
        await loader.waitForRequest("b")
        loader.resolve("a", plan: websocketPlan)
        await a.value
        #expect(fixture.coordinator.isLoading)
        #expect(fixture.transports.isEmpty)
        loader.resolve("b", plan: pollingPlan)
        await b.value
        let transport = try #require(fixture.transports.first)
        #expect(transport.kind == .httpPolling)
        transport.delegate?.webSocketDidConnect()
        #expect(fixture.coordinator.isConnected)
        #expect(fixture.failures.isEmpty)
        fixture.coordinator.disconnect()
    }

    @Test func staleRoomExitsBeforeResolvingAndAfterPlan() async throws {
        var resolutions = 0
        let loader = DeferredSessionPlans()
        let fixture = SessionFixture(load: { _, room in await loader.load(room.roomId) })
        let first = try started(fixture.start("a", isCurrent: { false }, onResolving: { resolutions += 1 }))
        await first.value
        #expect(resolutions == 0)
        #expect(!fixture.coordinator.isLoading)
        fixture.currentRoomID = "a"
        let second = try started(fixture.start(
            "a", isCurrent: { fixture.currentRoomID == "a" }, onResolving: { resolutions += 1 }
        ))
        await loader.waitForRequest("a")
        fixture.currentRoomID = "b"
        loader.resolve("a", plan: websocketPlan)
        await second.value
        #expect(resolutions == 1)
        #expect(!fixture.coordinator.isLoading)
        #expect(fixture.transports.isEmpty)
        #expect(fixture.failures.isEmpty)
    }

    @Test func unsupportedAndMissingPlatformResetState() async throws {
        let fixture = SessionFixture(load: { _, _ in websocketPlan })
        let active = try started(fixture.start("a"))
        await active.value
        let transport = try #require(fixture.transports.first)
        transport.delegate?.webSocketDidConnect()
        guard case .unsupported = fixture.start("a", supported: false) else {
            Issue.record("Expected unsupported")
            return
        }
        #expect(!fixture.coordinator.isLoading)
        #expect(!fixture.coordinator.isConnected)
        #expect(Array(transport.events.suffix(2)) == ["delegate-cleared", "disconnect"])
        #expect(fixture.failures.isEmpty)

        let missing = SessionFixture(resolve: { _ in nil }, load: { _, _ in
            Issue.record("Missing platform must not load a plan")
            return websocketPlan
        })
        let task = try started(missing.start("a"))
        await task.value
        #expect(missing.failures.count == 1)
        #expect(missing.failures.first.map { ($0 as NSError).domain } == "danmu.platform")
        #expect(!missing.coordinator.isLoading)
        #expect(!missing.coordinator.isConnected)
        #expect(missing.transports.isEmpty)
    }
}

private let websocketPlan = LiveParseDanmakuPlan(args: [:], transport: .init(kind: .websocket))
private let pollingPlan = LiveParseDanmakuPlan(args: [:], transport: .init(kind: .httpPolling))

private func isAlreadyActive(_ result: DanmakuSessionCoordinator.StartResult) -> Bool {
    if case .alreadyActive = result { return true }
    return false
}

@MainActor
private func started(_ result: DanmakuSessionCoordinator.StartResult) throws -> Task<Void, Never> {
    guard case let .started(task) = result else {
        Issue.record("Expected a new session attempt")
        throw CancellationError()
    }
    return task
}

@MainActor
private final class SessionFixture {
    let delegate = SessionDelegate()
    var transports: [SessionTransport] = []
    var failures: [Error] = []
    var cancellations: [String] = []
    var currentRoomID: String?
    private(set) var coordinator: DanmakuSessionCoordinator!

    init(resolve: @escaping @MainActor (LiveType) -> LiveParseJSPlatform? = { _ in
        LiveParseJSPlatform(pluginId: "fixture.plugin", liveTypes: ["fixture.plugin"])
    }, load: @escaping DanmakuSessionCoordinator.PlanLoader) {
        coordinator = DanmakuSessionCoordinator(resolvePlatform: resolve, loadPlan: load, makeTransport: { [weak self] _, _, plan in
            let transport = SessionTransport(kind: plan.prefersHTTPPolling ? .httpPolling : .websocket)
            self?.transports.append(transport)
            return transport
        })
    }

    func start(
        _ id: String,
        supported: Bool = true,
        isCurrent: @escaping @MainActor () -> Bool = { true },
        onResolving: @escaping @MainActor () -> Void = {},
        onCancelled: @escaping @MainActor () -> Void = {}
    ) -> DanmakuSessionCoordinator.StartResult {
        let room = LiveModel(
            userName: "", roomTitle: "", roomCover: "", userHeadImg: "", liveType: "fixture.plugin",
            liveState: nil, userId: "", roomId: id, liveWatchedCount: nil
        )
        return coordinator.start(
            for: room, supported: supported, delegate: delegate, isCurrent: isCurrent,
            onResolving: onResolving,
            onCancelled: { [weak self] in
                self?.cancellations.append(id)
                onCancelled()
            },
            onFailure: { [weak self] in self?.failures.append($0) }
        )
    }
}

@MainActor
private final class SessionTransport: DanmakuSessionTransport {
    let kind: LiveParseDanmakuTransportPlan.Kind
    var events: [String] = []
    var delegate: (any WebSocketConnectionDelegate)? {
        didSet { events.append(delegate == nil ? "delegate-cleared" : "delegate-set") }
    }
    init(kind: LiveParseDanmakuTransportPlan.Kind) { self.kind = kind }
    func connect() { events.append("connect") }
    func disconnect() { events.append("disconnect") }
}

@MainActor
private final class SessionDelegate: WebSocketConnectionDelegate {
    var connected = 0
    var disconnected = 0
    var reconnecting: [Int] = []
    func webSocketDidConnect() { connected += 1 }
    func webSocketDidDisconnect(error: Error?) { disconnected += 1 }
    func webSocketIsReconnecting(attempt: Int, maxAttempts: Int) { reconnecting.append(attempt) }
    func webSocketDidReceiveMessage(_ message: DanmakuDisplayMessage) {}
}

@MainActor
private final class DeferredSessionPlans {
    private var requests: [String: [CheckedContinuation<LiveParseDanmakuPlan, Never>]] = [:]
    private var counts: [String: Int] = [:]
    private var waiters: [(String, Int, CheckedContinuation<Void, Never>)] = []

    func load(_ id: String) async -> LiveParseDanmakuPlan {
        await withCheckedContinuation { continuation in
            requests[id, default: []].append(continuation)
            counts[id, default: 0] += 1
            let ready = waiters.filter { (counts[$0.0] ?? 0) >= $0.1 }
            waiters.removeAll { (counts[$0.0] ?? 0) >= $0.1 }
            ready.forEach { $0.2.resume() }
        }
    }
    func waitForRequest(_ id: String, count: Int = 1) async {
        if (counts[id] ?? 0) >= count { return }
        await withCheckedContinuation { waiters.append((id, count, $0)) }
    }
    func resolve(_ id: String, plan: LiveParseDanmakuPlan) {
        requests[id]?.removeFirst().resume(returning: plan)
    }
}
