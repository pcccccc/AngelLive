import Foundation

@MainActor
protocol DanmakuSessionTransport: AnyObject {
    var delegate: (any WebSocketConnectionDelegate)? { get set }
    func connect()
    func disconnect()
}

extension WebSocketConnection: DanmakuSessionTransport {}
extension HTTPPollingDanmakuConnection: DanmakuSessionTransport {}

/// Owns the room's plan request and its single transport. Transport-level backoff stays
/// with the connection so a reconnect can reuse the same attempt and delegate.
@MainActor
public final class DanmakuSessionCoordinator {
    public enum StartResult {
        case started(Task<Void, Never>)
        case alreadyActive
        case unsupported
    }

    /// Object identity is the attempt token, including when a room is opened again.
    private final class Attempt: WebSocketConnectionDelegate {
        enum Phase { case loading, connected, disconnected }
        let room: LiveModel
        weak var delegate: (any WebSocketConnectionDelegate)?
        var phase = Phase.loading
        var task: Task<Void, Never>?
        var transport: (any DanmakuSessionTransport)?

        init(room: LiveModel, delegate: any WebSocketConnectionDelegate) {
            self.room = room
            self.delegate = delegate
        }

        func webSocketDidConnect() {
            phase = .connected
            delegate?.webSocketDidConnect()
        }

        func webSocketDidDisconnect(error: Error?) {
            phase = .disconnected
            delegate?.webSocketDidDisconnect(error: error)
        }

        func webSocketIsReconnecting(attempt: Int, maxAttempts: Int) {
            phase = .loading
            delegate?.webSocketIsReconnecting(attempt: attempt, maxAttempts: maxAttempts)
        }

        func webSocketDidReceiveMessage(_ message: DanmakuDisplayMessage) {
            delegate?.webSocketDidReceiveMessage(message)
        }
    }

    typealias PlanLoader = @MainActor (LiveParseJSPlatform, LiveModel) async throws -> LiveParseDanmakuPlan
    typealias TransportFactory = @MainActor (LiveModel, LiveParseJSPlatform, LiveParseDanmakuPlan) -> any DanmakuSessionTransport

    private let resolvePlatform: @MainActor (LiveType) -> LiveParseJSPlatform?
    private let loadPlan: PlanLoader
    private let makeTransport: TransportFactory
    private var attempt: Attempt?

    public var isLoading: Bool { attempt?.phase == .loading && attempt?.task?.isCancelled != true }
    public var isConnected: Bool { attempt?.phase == .connected }

    public convenience init() {
        self.init(resolvePlatform: SandboxPluginCatalog.platform(for:), loadPlan: { platform, room in
            try await LiveParseJSPlatformManager.getDanmakuPlan(
                platform: platform, roomId: room.roomId, userId: room.userId
            )
        }, makeTransport: { room, platform, plan in
            if plan.prefersHTTPPolling {
                return HTTPPollingDanmakuConnection(
                    parameters: plan.legacyParameters, headers: plan.headers, liveType: room.liveType,
                    pluginId: platform.pluginId, roomId: room.roomId, userId: room.userId, danmakuPlan: plan
                )
            }
            return WebSocketConnection(
                parameters: plan.legacyParameters, headers: plan.headers, liveType: room.liveType,
                pluginId: platform.pluginId, roomId: room.roomId, userId: room.userId, danmakuPlan: plan
            )
        })
    }

    init(resolvePlatform: @escaping @MainActor (LiveType) -> LiveParseJSPlatform?,
         loadPlan: @escaping PlanLoader, makeTransport: @escaping TransportFactory) {
        self.resolvePlatform = resolvePlatform
        self.loadPlan = loadPlan
        self.makeTransport = makeTransport
    }

    @discardableResult
    public func start(
        for room: LiveModel,
        supported: Bool,
        delegate: any WebSocketConnectionDelegate,
        isCurrent: @escaping @MainActor () -> Bool,
        onResolving: @escaping @MainActor () -> Void = {},
        onCancelled: @escaping @MainActor () -> Void = {},
        onFailure: @escaping @MainActor (Error) -> Void
    ) -> StartResult {
        guard supported else {
            disconnect()
            return .unsupported
        }
        if let attempt, attempt.room == room, isLoading || isConnected {
            return .alreadyActive
        }

        disconnect()
        let next = Attempt(room: room, delegate: delegate)
        attempt = next
        let abandon: @MainActor () -> Void = { [weak self] in
            guard let self, self.attempt === next else { return }
            self.disconnect()
            if isCurrent() { onCancelled() }
        }
        let task = Task { [weak self, resolvePlatform, loadPlan] in
            await withTaskCancellationHandler {
                defer {
                    next.task = nil
                    // A resolution that exits before installing a transport must release the loading guard.
                    if next.transport == nil { abandon() }
                }
                guard !Task.isCancelled, self?.attempt === next, isCurrent() else { return }
                onResolving()
                do {
                    guard let platform = resolvePlatform(room.liveType) else {
                        throw NSError(domain: "danmu.platform", code: -1, userInfo: [
                            NSLocalizedDescriptionKey: "未找到平台映射：\(room.liveType.rawValue)"
                        ])
                    }
                    let plan = try await loadPlan(platform, room)
                    try Task.checkCancellation()
                    guard let self, self.attempt === next, isCurrent() else { return }
                    let transport = self.makeTransport(room, platform, plan)
                    next.transport = transport
                    transport.delegate = next
                    transport.connect()
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled, let self, self.attempt === next, isCurrent() else { return }
                    // Release the attempt before the host receives a retryable failure.
                    self.attempt = nil
                    onFailure(error)
                }
            } onCancel: {
                // A plugin may still be suspended after cancellation.
                Task { @MainActor in abandon() }
            }
        }
        next.task = task
        return .started(task)
    }

    public func disconnect() {
        guard let old = attempt else { return }
        attempt = nil
        old.delegate = nil
        old.task?.cancel()
        old.task = nil
        old.transport?.delegate = nil
        old.transport?.disconnect()
        old.transport = nil
    }

    isolated deinit {
        disconnect()
    }
}
