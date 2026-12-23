import Foundation
import Observation
import Testing

@testable import AngelLiveCore

extension FavoriteRefreshSessionTests {
    enum SessionFailure: Sendable {
        case deviceOffline
        case dns
        case connectionLost
        case timeout
        case authenticationRequired
        case notFound
        case upstream

        func error(pluginId: String) -> FavoriteRefreshFailure {
            let source: any Error
            switch self {
            case .deviceOffline: source = URLError(.notConnectedToInternet)
            case .dns: source = URLError(.cannotFindHost)
            case .connectionLost: source = URLError(.networkConnectionLost)
            case .timeout: source = URLError(.timedOut)
            case .authenticationRequired:
                source = LiveParsePluginError.standardized(.init(code: .authRequired, message: "auth"))
            case .notFound:
                source = LiveParsePluginError.standardized(.init(code: .notFound, message: "not found"))
            case .upstream:
                source = LiveParsePluginError.standardized(.init(code: .upstream, message: "upstream"))
            }
            return favoriteRefreshFailure(from: source, pluginId: pluginId)
        }
    }

    actor FavoriteSessionOperationHarness {
        enum Behavior: Sendable {
            case success(String)
            case gatedSuccess(String)
            case replacement(userId: String, roomId: String, state: String)
            case gatedReplacement(userId: String, roomId: String, state: String)
            case failure(SessionFailure)
        }

        private var behaviors: [String: [Behavior]]
        private let defaultBehavior: Behavior
        private var waiters: [String: CheckedContinuation<Void, Never>] = [:]
        private var cancelledIDs: Set<String> = []
        private var releasedIDs: Set<String> = []
        private var releaseFutureWaiters = false
        private var startWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
        private(set) var callsByRoom: [String: Int] = [:]
        private(set) var active = 0
        private(set) var maximumActive = 0
        private(set) var activePerPlugin: [String: Int] = [:]
        private(set) var maximumActivePerPlugin: [String: Int] = [:]
        private(set) var notFoundRetryFlags: [Bool] = []

        init(
            _ behaviors: [String: [Behavior]] = [:],
            defaultBehavior: Behavior = .success("1")
        ) {
            self.behaviors = behaviors
            self.defaultBehavior = defaultBehavior
        }

        var totalCalls: Int { callsByRoom.values.reduce(0, +) }

        func callCount(_ roomId: String) -> Int { callsByRoom[roomId, default: 0] }

        func totalCalls(forPlugin pluginId: String) -> Int {
            callsByRoom.filter { $0.key.hasPrefix(pluginId) }.values.reduce(0, +)
        }

        func wasCancelled(_ roomId: String) -> Bool { cancelledIDs.contains(roomId) }

        func run(room: LiveModel, pluginId: String, allowNotFoundRetry: Bool) async throws -> LiveModel {
            callsByRoom[room.roomId, default: 0] += 1
            notFoundRetryFlags.append(allowNotFoundRetry)
            active += 1
            maximumActive = max(maximumActive, active)
            activePerPlugin[pluginId, default: 0] += 1
            maximumActivePerPlugin[pluginId] = max(
                maximumActivePerPlugin[pluginId, default: 0],
                activePerPlugin[pluginId, default: 0]
            )
            resumeStartWaitersIfNeeded()
            defer {
                active -= 1
                activePerPlugin[pluginId, default: 1] -= 1
            }

            let behavior: Behavior
            if var queue = behaviors[room.roomId], !queue.isEmpty {
                behavior = queue.removeFirst()
                behaviors[room.roomId] = queue
            } else {
                behavior = defaultBehavior
            }

            switch behavior {
            case .success(let state):
                var result = room
                result.liveState = state
                return result
            case .gatedSuccess(let state):
                try await wait(room.roomId)
                var result = room
                result.liveState = state
                return result
            case .replacement(let userId, let roomId, let state):
                return LiveModel(
                    userName: room.userName,
                    roomTitle: room.roomTitle,
                    roomCover: room.roomCover,
                    userHeadImg: room.userHeadImg,
                    liveType: room.liveType,
                    liveState: state,
                    userId: userId,
                    roomId: roomId,
                    liveWatchedCount: room.liveWatchedCount,
                    identityUpdatedAt: room.identityUpdatedAt
                )
            case .gatedReplacement(let userId, let roomId, let state):
                try await wait(room.roomId)
                return LiveModel(
                    userName: room.userName,
                    roomTitle: room.roomTitle,
                    roomCover: room.roomCover,
                    userHeadImg: room.userHeadImg,
                    liveType: room.liveType,
                    liveState: state,
                    userId: userId,
                    roomId: roomId,
                    liveWatchedCount: room.liveWatchedCount,
                    identityUpdatedAt: room.identityUpdatedAt
                )
            case .failure(let failure):
                throw failure.error(pluginId: pluginId)
            }
        }

        func waitUntilStarted(_ count: Int) async {
            guard totalCalls < count else { return }
            await withCheckedContinuation { continuation in
                startWaiters.append((count, continuation))
            }
        }

        func release(_ roomId: String) {
            releasedIDs.insert(roomId)
            waiters.removeValue(forKey: roomId)?.resume()
        }

        func releaseAll() {
            releaseFutureWaiters = true
            let continuations = Array(waiters.values)
            releasedIDs.formUnion(waiters.keys)
            waiters.removeAll()
            continuations.forEach { $0.resume() }
        }

        private func wait(_ roomId: String) async throws {
            try Task.checkCancellation()
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if releaseFutureWaiters || releasedIDs.contains(roomId) || cancelledIDs.contains(roomId) {
                        continuation.resume()
                    } else {
                        waiters[roomId] = continuation
                    }
                }
            } onCancel: {
                Task { await self.cancel(roomId) }
            }
            try Task.checkCancellation()
        }

        private func cancel(_ roomId: String) {
            cancelledIDs.insert(roomId)
            waiters.removeValue(forKey: roomId)?.resume()
        }

        private func resumeStartWaitersIfNeeded() {
            var remaining: [(Int, CheckedContinuation<Void, Never>)] = []
            for waiter in startWaiters {
                if totalCalls >= waiter.0 {
                    waiter.1.resume()
                } else {
                    remaining.append(waiter)
                }
            }
            startWaiters = remaining
        }
    }

    actor GatedForegroundTiming: FavoriteRefreshTiming {
        private var elapsed: Duration = .zero
        private var released = false
        private var sleepWaiter: CheckedContinuation<Void, Error>?

        func now() async -> Duration { elapsed }

        func sleep(for duration: Duration) async throws {
            if released {
                elapsed += duration
                return
            }
            try Task.checkCancellation()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    if released {
                        continuation.resume()
                    } else if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        sleepWaiter = continuation
                    }
                }
            } onCancel: {
                Task { await self.cancelSleepWaiter() }
            }
            elapsed += duration
        }

        func withTimeout<Value: Sendable>(
            _ duration: Duration,
            operation: @escaping @Sendable () async throws -> Value
        ) async throws -> Value {
            try await operation()
        }

        func releaseSleep() {
            released = true
            sleepWaiter?.resume()
            sleepWaiter = nil
        }

        private func cancelSleepWaiter() {
            sleepWaiter?.resume(throwing: CancellationError())
            sleepWaiter = nil
        }
    }

    struct FixedFavoritePath: FavoriteNetworkPathObserving {
        let status: FavoriteNetworkPathStatus
        func currentStatus() async -> FavoriteNetworkPathStatus { status }
    }

    func makeSession(
        harness: FavoriteSessionOperationHarness,
        timing: (any FavoriteRefreshTiming)? = nil,
        foregroundBudget: Duration = .seconds(1),
        globalLimit: Int = 8,
        pluginLimit: Int = 3,
        path: FavoriteNetworkPathStatus = .satisfied,
        invalidator: FavoriteHTTPFailureCacheInvalidator = .none,
        resolver: FavoritePluginIDResolver = FavoritePluginIDResolver { $0.userName }
    ) -> FavoriteRefreshSession {
        FavoriteRefreshSession(
            operation: FavoriteRefreshOperation { room, pluginId, allowRetry in
                try await harness.run(
                    room: room,
                    pluginId: pluginId,
                    allowNotFoundRetry: allowRetry
                )
            },
            timing: timing,
            pathObserver: FixedFavoritePath(status: path),
            pluginResolver: resolver,
            failureCacheInvalidator: invalidator,
            policy: FavoriteRefreshRequestPolicy(
                foregroundBudget: foregroundBudget,
                totalBudget: .seconds(20),
                maximumConcurrentRequests: globalLimit,
                maximumConcurrentRequestsPerPlugin: pluginLimit
            )
        )
    }

    func sessionRoom(
        plugin: String,
        id: String,
        state: String? = "0",
        userId: String? = nil
    ) -> LiveModel {
        LiveModel(
            userName: plugin,
            roomTitle: id,
            roomCover: "cover",
            userHeadImg: "avatar",
            liveType: LiveType(rawValue: "fixture-source")!,
            liveState: state,
            userId: userId ?? "user-\(id)",
            roomId: id,
            liveWatchedCount: nil
        )
    }

    @MainActor
    func waitUntil(
        attempts: Int = 100,
        _ predicate: () -> Bool
    ) async throws {
        for _ in 0..<attempts {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("condition did not become true")
    }
}
