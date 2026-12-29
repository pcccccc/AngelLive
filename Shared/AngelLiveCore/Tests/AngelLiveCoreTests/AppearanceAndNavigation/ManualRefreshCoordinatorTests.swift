import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Manual refresh coordination")
@MainActor
struct ManualRefreshCoordinatorTests {
    @Test("concurrent pull-to-refresh and toolbar/shortcut triggers coalesce into one request")
    func coalescesConcurrentManualTriggers() async {
        let coordinator = ManualRefreshCoordinator()
        let gate = CoordinatorGate()
        var startedCount = 0

        let toolbarTask = coordinator.trigger {
            startedCount += 1
            await gate.wait(index: 0)
        }
        await gate.waitForEntered(1)
        #expect(coordinator.isRefreshing)
        #expect(startedCount == 1)

        // Simulates a concurrent trackpad `.refreshable` pull and a `⌘R` shortcut while running.
        let pullRefreshTask = Task { @MainActor in
            await coordinator.refresh {
                startedCount += 1
                await gate.wait(index: 1)
            }
        }
        let shortcutTask = coordinator.trigger {
            startedCount += 1
            await gate.wait(index: 2)
        }

        await Task.yield()
        #expect(startedCount == 1)
        #expect(coordinator.isRefreshing)

        gate.release(index: 0)
        await toolbarTask.value
        await pullRefreshTask.value
        await shortcutTask.value

        #expect(startedCount == 1)
        #expect(!coordinator.isRefreshing)
    }

    @Test("cancelling the `.refreshable` caller task does not abort the active manual refresh")
    func shieldsActiveRefreshFromCallerCancellation() async {
        let coordinator = ManualRefreshCoordinator()
        let gate = CoordinatorGate()
        var completed = false

        let refreshableTask = Task { @MainActor in
            await coordinator.refresh {
                await gate.wait(index: 0)
                completed = true
            }
        }
        await gate.waitForEntered(1)
        #expect(coordinator.isRefreshing)

        // SwiftUI redraws can cancel the `.refreshable` closure's task mid-flight.
        refreshableTask.cancel()
        await Task.yield()
        #expect(coordinator.isRefreshing)
        #expect(!completed)

        gate.release(index: 0)
        await refreshableTask.value
        #expect(completed)
        #expect(!coordinator.isRefreshing)
    }

    @Test("fast cache hit or no-op returns immediately and settles refreshing state")
    func fastNoOpSettlesCleanly() async {
        let coordinator = ManualRefreshCoordinator()
        var runs = 0

        await coordinator.refresh {
            runs += 1
        }
        #expect(runs == 1)
        #expect(!coordinator.isRefreshing)

        await coordinator.refresh {
            runs += 1
        }
        #expect(runs == 2)
        #expect(!coordinator.isRefreshing)
    }

    @Test("cancelling a stalled generation lets a replacement refresh own isRefreshing cleanly")
    func cancelAndRestartRespectsGenerationOwnership() async {
        let coordinator = ManualRefreshCoordinator()
        let gate = CoordinatorGate()

        let first = coordinator.trigger {
            await gate.wait(index: 0)
        }
        await gate.waitForEntered(1)
        coordinator.cancel()
        #expect(!coordinator.isRefreshing)

        let second = coordinator.trigger {
            await gate.wait(index: 1)
        }
        await gate.waitForEntered(2)
        #expect(coordinator.isRefreshing)

        // Old task exits after the new generation already started; it must not clear isRefreshing.
        gate.release(index: 0)
        await first.value
        #expect(coordinator.isRefreshing)

        gate.release(index: 1)
        await second.value
        #expect(!coordinator.isRefreshing)
    }

    @Test("SearchRequestModel.refresh preserves visible rooms, coalesces concurrent pulls, and resets to page 1")
    func searchRequestRefreshKeepsRoomsAndCoalesces() async {
        let gate = SearchRefreshGate()
        let model = SearchRequestModel(fetch: gate.fetch)

        model.submit(input: "fixture-query", kind: .keyword, pluginID: "source-a")
        let initial = model.pendingTask
        await gate.waitForStarted(1)
        gate.finish(0, .success([TestFixture.room("room-1", liveType: LiveType(rawValue: "source-a")!)]))
        await initial?.value

        model.loadMore()
        let pageTwo = model.pendingTask
        await gate.waitForStarted(2)
        #expect(model.isLoadingMore)
        gate.finish(1, .success([TestFixture.room("room-2", liveType: LiveType(rawValue: "source-a")!)]))
        await pageTwo?.value
        #expect(!model.isLoadingMore)
        #expect(model.rooms.map(\.roomId) == ["room-1", "room-2"])

        let firstPull = Task { @MainActor in await model.refresh() }
        await gate.waitForStarted(3)
        // Existing rooms stay mounted while refreshing and pagination indicator stays false.
        #expect(model.isLoading)
        #expect(!model.isLoadingMore)
        #expect(model.rooms.map(\.roomId) == ["room-1", "room-2"])

        // Second concurrent refresh joins without issuing another request; cancelling caller does not abort it.
        let secondPull = Task { @MainActor in await model.refresh() }
        await Task.yield()
        #expect(gate.requests.count == 3)
        firstPull.cancel()
        await Task.yield()
        #expect(model.isLoading)

        gate.finish(2, .success([TestFixture.room("room-fresh", liveType: LiveType(rawValue: "source-a")!)]))
        await firstPull.value
        await secondPull.value

        #expect(!model.isLoading)
        #expect(model.rooms.map(\.roomId) == ["room-fresh"])
        #expect(gate.requests.map(\.page) == [1, 2, 1])
    }

    @Test("PluginHomeCategoryModel coalesces concurrent refreshes and survives caller cancellation")
    func homeCategoryRefreshCoalescesAndSurvivesCallerCancellation() async {
        let gate = CategoryRefreshGate()
        let route = PluginHomeCategoryRoute(
            pluginId: "fixture.plugin",
            liveType: LiveType(rawValue: "fixture.plugin")!,
            category: LiveCategoryModel(id: "cat-1", parentId: "root", title: "分类", icon: ""),
            fallbackTitle: "分类"
        )
        let model = PluginHomeCategoryModel(route: route) { _, page in
            try await gate.fetch(page: page)
        }

        let first = Task { @MainActor in await model.load(refresh: true) }
        await gate.waitForStarted(1)
        let second = Task { @MainActor in await model.load(refresh: true) }
        await Task.yield()
        #expect(gate.pages == [1])

        first.cancel()
        await Task.yield()
        #expect(model.isLoading)

        gate.finish(0, .success([TestFixture.room("cat-room", liveType: LiveType(rawValue: "fixture.plugin")!)]))
        await first.value
        await second.value

        #expect(!model.isLoading)
        #expect(model.rooms.map(\.roomId) == ["cat-room"])
        #expect(gate.pages == [1])
    }
}

@MainActor
private final class CoordinatorGate {
    private var entered = 0
    private var continuations: [Int: CheckedContinuation<Void, Never>] = [:]
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func wait(index: Int) async {
        entered += 1
        let ready = waiters.filter { $0.0 <= entered }
        waiters.removeAll { $0.0 <= entered }
        ready.forEach { $0.1.resume() }
        await withCheckedContinuation { continuation in
            continuations[index] = continuation
        }
    }

    func waitForEntered(_ count: Int) async {
        if entered >= count { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }

    func release(index: Int) {
        continuations.removeValue(forKey: index)?.resume()
    }
}

@MainActor
private final class SearchRefreshGate {
    private(set) var requests: [RoomSearchRequest] = []
    private var continuations: [Int: CheckedContinuation<[LiveModel], any Error>] = [:]
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func fetch(_ request: RoomSearchRequest) async throws -> [LiveModel] {
        let index = requests.count
        requests.append(request)
        let ready = waiters.filter { $0.0 <= requests.count }
        waiters.removeAll { $0.0 <= requests.count }
        ready.forEach { $0.1.resume() }
        return try await withCheckedThrowingContinuation { continuations[index] = $0 }
    }

    func waitForStarted(_ count: Int) async {
        if requests.count >= count { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }

    func finish(_ index: Int, _ result: Result<[LiveModel], any Error>) {
        continuations.removeValue(forKey: index)?.resume(with: result)
    }
}

@MainActor
private final class CategoryRefreshGate {
    private(set) var pages: [Int] = []
    private var continuations: [Int: CheckedContinuation<[LiveModel], any Error>] = [:]
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func fetch(page: Int) async throws -> [LiveModel] {
        let index = pages.count
        pages.append(page)
        let ready = waiters.filter { $0.0 <= pages.count }
        waiters.removeAll { $0.0 <= pages.count }
        ready.forEach { $0.1.resume() }
        return try await withCheckedThrowingContinuation { continuations[index] = $0 }
    }

    func waitForStarted(_ count: Int) async {
        if pages.count >= count { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }

    func finish(_ index: Int, _ result: Result<[LiveModel], any Error>) {
        continuations.removeValue(forKey: index)?.resume(with: result)
    }
}
