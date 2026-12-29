import Foundation
import SharedAssets
import Testing

@testable import AngelLiveCore

extension FavoriteRefreshSessionTests {
    @Test("未发送前台完成事件就取消会话时，模型也必须退出刷新态")
    @MainActor
    func cancelledSessionClearsForeground() async throws {
        let harness = FavoriteSessionOperationHarness(defaultBehavior: .gatedSuccess("1"))
        let session = makeSession(harness: harness, timing: GatedForegroundTiming())
        let fixture = try FavoriteModelFixture()
        defer { fixture.cleanUp() }
        let model = fixture.makeModel(refreshSession: session)
        model.roomList = [sessionRoom(plugin: "source-a", id: "member")]

        let refresh = Task { await model.pullToRefresh() }
        await harness.waitUntilStarted(1)
        try await waitUntil { model.isFavoriteStatusRefreshing }
        await session.cancel()
        await refresh.value
        try await waitUntil { !model.hasActiveFavoriteRefresh }
        #expect(!model.isFavoriteStatusRefreshing)
        #expect(model.favoriteForegroundPhase == .idle)
        #expect(model.pendingPluginIds.isEmpty)
        #expect(model.lastFavoriteRefreshTime == nil)
    }

    @Test("手点按钮到前台预算就停，后台、自动刷新和冷却复用不接管动画")
    @MainActor
    func manualRefreshStopsAtBudget() async throws {
        let harness = FavoriteSessionOperationHarness(defaultBehavior: .gatedSuccess("1"))
        let timing = GatedForegroundTiming()
        let fixture = try FavoriteModelFixture()
        defer { fixture.cleanUp() }
        let model = fixture.makeModel(refreshSession: makeSession(harness: harness, timing: timing))
        model.roomList = [sessionRoom(plugin: "source-a", id: "slow")]
        let page = FavoritePageState()
        let button = Task { await page.refreshFromButton(model) }
        await harness.waitUntilStarted(1)
        let request = try #require(page.manualRefresh)
        #expect(request.angle(at: request.startedAt.addingTimeInterval(0.25)) == 90)
        await page.refreshFromButton(model)
        #expect(page.manualRefresh == request)
        await timing.releaseSleep()
        await button.value
        #expect(page.manualRefresh == nil)
        #expect(model.hasActiveFavoriteRefresh)
        #expect(await harness.wasCancelled("slow") == false)
        await harness.releaseAll()
        try await waitUntil { !model.hasActiveFavoriteRefresh }
        await model.refreshStatesAndApply(members: model.roomList, trigger: .automatic)
        #expect(await harness.totalCalls == 1)
        #expect(page.manualRefresh == nil)
    }

    @Test("下拉反馈保留到 Halo 收尾，单房超时和空列表都能停转")
    @MainActor
    func pullCompletesWithControl() async throws {
        let harness = FavoriteSessionOperationHarness(defaultBehavior: .failure(.timeout))
        let fixture = try FavoriteModelFixture()
        defer { fixture.cleanUp() }
        let model = fixture.makeModel(refreshSession: makeSession(harness: harness))
        let page = FavoritePageState()
        model.roomList = [sessionRoom(plugin: "source-a", id: "timeout")]
        let request = page.beginManualRefresh()
        await AngelHaloRefreshPacing.run(
            minimumHoverDuration: .zero, successCollapseDelay: .zero, failureCollapseDelay: .zero,
            onWillComplete: { _ in #expect(page.manualRefresh == request) },
            operation: {
                await page.refresh(model)
                return .failure
            }
        )
        page.endManualRefresh(request)
        #expect(page.manualRefresh == nil)
        try await waitUntil { model.lastFavoriteRefreshSummary?.failed == 1 }
        #expect(!model.isFavoriteStatusRefreshing)
        model.roomList = []
        await page.refreshFromButton(model)
        #expect(page.manualRefresh == nil)
        #expect(await harness.totalCalls == 1)
    }

    @Test("取消按钮等待或切换分段立即归零，旧任务不能收掉后续下拉")
    @MainActor
    func cancelledButtonAndLateCompletion() async throws {
        let harness = FavoriteSessionOperationHarness(defaultBehavior: .gatedSuccess("1"))
        let fixture = try FavoriteModelFixture()
        defer { fixture.cleanUp() }
        let model = fixture.makeModel(refreshSession: makeSession(harness: harness, timing: GatedForegroundTiming()))
        model.roomList = [sessionRoom(plugin: "source-a", id: "slow")]
        let page = FavoritePageState()
        let button = Task { await page.refreshFromButton(model) }
        await harness.waitUntilStarted(1)
        #expect(page.manualRefresh != nil)
        button.cancel()
        try await waitUntil { page.manualRefresh == nil }
        let pull = page.beginManualRefresh()
        await harness.releaseAll()
        await button.value
        #expect(page.manualRefresh == pull)
        page.segment = .onDemand
        #expect(page.manualRefresh == nil)
        let next = page.beginManualRefresh()
        page.endManualRefresh(pull)
        #expect(page.manualRefresh == next)
        page.segment = .live
        #expect(page.manualRefresh == nil)
    }

    @Test("计时器暂停期间返回的房间不会被旧进度覆盖")
    func foregroundUsesLatestProgress() async {
        let harness = FavoriteSessionOperationHarness(defaultBehavior: .gatedSuccess("1"))
        let timing = SuspendedForegroundClock()
        let session = makeSession(harness: harness, timing: timing)
        let rooms = [sessionRoom(plugin: "source-a", id: "first"), sessionRoom(plugin: "source-b", id: "last")]
        let handle = await session.start(members: rooms, trigger: .manual)
        let firstReported = AsyncTestSignal()
        let pending = Task {
            var result: Set<String>?
            for await event in handle.events {
                if case .pluginProgress(_, "source-a", 1, 1) = event { await firstReported.signal() }
                if case .foregroundFinished(_, let plugins) = event { result = plugins }
            }
            return result
        }
        await timing.foreground.waitUntilEntered()
        await harness.release("first")
        await firstReported.wait()
        await timing.foreground.release()
        await handle.foregroundCompletion.value
        await harness.releaseAll()
        #expect(await pending.value == ["source-b"])
    }
}

private actor SuspendedForegroundClock: FavoriteRefreshTiming {
    let foreground = AsyncTestGate()
    private var reads = 0

    func now() async -> Duration {
        reads += 1
        // 首次读取是会话起点。两房均被挂起，第二次读取来自前台计时器。
        if reads == 2 { await foreground.wait() }
        return .zero
    }

    func sleep(for duration: Duration) async throws {}

    func withTimeout<Value: Sendable>(
        _ duration: Duration, operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await operation()
    }
}
