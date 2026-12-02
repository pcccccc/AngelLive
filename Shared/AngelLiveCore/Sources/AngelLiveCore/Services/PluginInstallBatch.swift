import Foundation
import Observation

/// An install operation owned by the source manager. The queue and its result
/// survive management-page navigation so iOS callers can render one consistent
/// installation status.
@MainActor
@Observable
public final class PluginInstallBatch {
    public enum Outcome: Equatable, Sendable {
        case installed
        case failed(String)
        case cancelled
    }

    public private(set) var pluginIds: [String] = []
    public private(set) var displayNames: [String: String] = [:]
    public private(set) var outcomes: [String: Outcome] = [:]
    public private(set) var currentPluginId: String?
    public private(set) var isRunning = false

    @available(*, deprecated, message: "Use remainingCount for the batch summary and per-plugin installation progress for the ring.")
    public var completedCount: Int { outcomes.count }
    public var remainingCount: Int { isRunning ? pluginIds.count - outcomes.count : 0 }
    public var successCount: Int { outcomes.values.filter { $0 == .installed }.count }
    public var failedPluginIds: [String] {
        pluginIds.filter { if case .failed = outcomes[$0] { true } else { false } }
    }
    public var cancelledCount: Int {
        outcomes.values.filter { $0 == .cancelled }.count
    }

    @ObservationIgnored private let operation = PluginBatchOperation<Outcome?>()

    public init() {}

    public func clearResult() {
        guard !isRunning else { return }
        pluginIds = []
        displayNames = [:]
        outcomes = [:]
        currentPluginId = nil
    }

    func isPending(_ pluginId: String) -> Bool {
        isRunning && outcomes[pluginId] == nil && pluginIds.contains(pluginId)
    }

    func cancel(_ pluginId: String) {
        guard isPending(pluginId) else { return }
        if currentPluginId == pluginId {
            operation.cancel()
        } else {
            outcomes[pluginId] = .cancelled
        }
    }

    enum Preparation {
        case ready(requiresLogin: Bool)
        case finished(Outcome)
    }

    enum ConsentDenialPolicy {
        case cancelBatch
        case skipLoginPlugins
    }

    /// Stage first, then ask once about every pending login plugin.
    @discardableResult
    func run(
        pluginIds: [String],
        displayNames: [String: String] = [:],
        knownLoginPluginIds: Set<String> = [],
        consentDenialPolicy: ConsentDenialPolicy = .cancelBatch,
        requestLoginConsent: (@MainActor ([String]) async -> Bool)? = nil,
        prepare: (@MainActor (String) async -> Preparation)? = nil,
        install: @escaping @MainActor (String) async -> Outcome
    ) async -> Int {
        guard !isRunning, !pluginIds.isEmpty else { return 0 }

        var seen = Set<String>()
        let snapshot = pluginIds.filter { seen.insert($0).inserted }
        guard !snapshot.isEmpty else { return 0 }

        self.pluginIds = snapshot
        self.displayNames = displayNames.filter { seen.contains($0.key) }
        outcomes = [:]
        currentPluginId = nil
        isRunning = true
        defer {
            cancelPending()
            currentPluginId = nil
            isRunning = false
        }

        var requiresLogin = knownLoginPluginIds
        if let prepare {
            let completed = await processPending { id in
                switch await prepare(id) {
                case .ready(let needsLogin):
                    if needsLogin { requiresLogin.insert(id) }
                    return nil
                case .finished(let outcome):
                    return outcome
                }
            }
            guard completed else { return successCount }
        }
        guard !Task.isCancelled else { return 0 }
        let loginIds = snapshot.filter { outcomes[$0] == nil && requiresLogin.contains($0) }
        if !loginIds.isEmpty, let requestLoginConsent {
            let approved = await requestLoginConsent(loginIds)
            guard !Task.isCancelled else { return 0 }
            if !approved {
                switch consentDenialPolicy {
                case .cancelBatch:
                    return 0
                case .skipLoginPlugins:
                    for id in loginIds { outcomes[id] = .cancelled }
                }
            }
        }

        _ = await processPending { id in await install(id) }
        return successCount
    }

    /// A nil outcome leaves a successfully prepared item pending for activation.
    private func processPending(_ perform: @escaping @MainActor (String) async -> Outcome?) async -> Bool {
        defer { currentPluginId = nil }
        for id in pluginIds where outcomes[id] == nil {
            guard !Task.isCancelled else { return false }
            currentPluginId = id
            let outcome = await operation.run { await perform(id) }
            if let outcome {
                outcomes[id] = outcome
            } else if operation.wasCancelledIndividually {
                outcomes[id] = .cancelled
            }
            if operation.shouldStopQueue || (outcome == .cancelled && !operation.wasCancelledIndividually) {
                return false
            }
        }
        return true
    }

    private func cancelPending() {
        for id in pluginIds where outcomes[id] == nil {
            outcomes[id] = .cancelled
        }
    }
}

/// A child operation can be cancelled separately from its serial queue.
/// Propagate cancellation of the caller to the same child.
@MainActor
final class PluginBatchOperation<Result: Sendable> {
    private var task: Task<Result, Never>?
    private(set) var wasCancelledIndividually = false
    private(set) var shouldStopQueue = false

    func run(_ operation: @escaping @MainActor () async -> Result) async -> Result {
        wasCancelledIndividually = false
        let task = Task { await operation() }
        self.task = task
        defer { self.task = nil }
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        shouldStopQueue = Task.isCancelled || (task.isCancelled && !wasCancelledIndividually)
        return result
    }

    func cancel() {
        wasCancelledIndividually = true
        task?.cancel()
    }
}
