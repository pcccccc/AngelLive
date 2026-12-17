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
    public private(set) var isAwaitingConsent = false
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
        isAwaitingConsent = false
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
        case confirmIndividually
    }

    /// By default, confirm indexed login requirements up front. Individual
    /// confirmation waits for each item in the queue before requesting consent.
    @discardableResult
    func run(
        pluginIds: [String],
        displayNames: [String: String] = [:],
        knownLoginPluginIds: Set<String> = [],
        consentDenialPolicy: ConsentDenialPolicy = .cancelBatch,
        requestLoginConsent: (@MainActor ([String]) async -> Bool)? = nil,
        prepare: (@MainActor (String) async -> Preparation)? = nil,
        didFinishPlugin: (@MainActor (String) -> Void)? = nil,
        install: @escaping @MainActor (String) async -> Outcome
    ) async -> Int {
        await run(streamsInstalls: true, pluginIds: pluginIds, displayNames: displayNames,
                  knownLoginPluginIds: knownLoginPluginIds, consentDenialPolicy: consentDenialPolicy,
                  requestLoginConsent: requestLoginConsent, prepare: prepare,
                  didFinishPlugin: didFinishPlugin, install: install)
    }

    func run(
        streamsInstalls: Bool,
        pluginIds: [String],
        displayNames: [String: String],
        knownLoginPluginIds: Set<String>,
        consentDenialPolicy: ConsentDenialPolicy,
        requestLoginConsent: (@MainActor ([String]) async -> Bool)?,
        prepare: (@MainActor (String) async -> Preparation)?,
        didFinishPlugin: (@MainActor (String) -> Void)? = nil,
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
        isAwaitingConsent = false
        isRunning = true
        defer {
            cancelPending()
            currentPluginId = nil
            isAwaitingConsent = false
            isRunning = false
        }

        if consentDenialPolicy == .confirmIndividually {
            _ = await processPending(didFinishPlugin: didFinishPlugin) { id in
                guard !Task.isCancelled else { return .cancelled }
                let knownLogin = knownLoginPluginIds.contains(id)
                if knownLogin, !(await self.confirmLogin(for: id, using: requestLoginConsent)) {
                    return .cancelled
                }
                if let prepare {
                    switch await prepare(id) {
                    case .finished(let outcome): return outcome
                    case .ready(let needsLogin):
                        if needsLogin, !knownLogin, !(await self.confirmLogin(for: id, using: requestLoginConsent)) {
                            return .cancelled
                        }
                    }
                }
                guard !Task.isCancelled else { return .cancelled }
                return await install(id)
            }
            return successCount
        }

        func confirmLoginPlugins(_ ids: [String]) async -> Bool {
            guard !Task.isCancelled else { return false }
            guard !ids.isEmpty, let requestLoginConsent else { return true }
            isAwaitingConsent = true
            let approved = await requestLoginConsent(ids)
            isAwaitingConsent = false
            guard !Task.isCancelled else { return false }
            if approved { return true }
            guard consentDenialPolicy == .skipLoginPlugins else { return false }
            for id in ids { outcomes[id] = .cancelled }
            return outcomes.count < snapshot.count
        }

        let upfrontLoginIds = streamsInstalls || prepare == nil ? snapshot.filter(knownLoginPluginIds.contains) : []
        guard await confirmLoginPlugins(upfrontLoginIds) else { return 0 }
        if let prepare {
            // Declined upfront entries already have outcomes and never reach prepare.
            let confirmedLoginIds = Set(upfrontLoginIds)
            var deferredLoginIds: Set<String> = streamsInstalls ? [] : knownLoginPluginIds
            let completed = await processPending(didFinishPlugin: didFinishPlugin) { id in
                switch await prepare(id) {
                case .ready(let needsLogin):
                    guard !Task.isCancelled else { return .cancelled }
                    if needsLogin && !confirmedLoginIds.contains(id) && requestLoginConsent != nil {
                        deferredLoginIds.insert(id)
                        return nil
                    }
                    return streamsInstalls ? await install(id) : nil
                case .finished(let outcome):
                    return outcome
                }
            }
            guard completed else { return successCount }
            guard !Task.isCancelled else { return 0 }

            let pendingLoginIds = snapshot.filter { outcomes[$0] == nil && deferredLoginIds.contains($0) }
            if streamsInstalls && pendingLoginIds.isEmpty { return successCount }
            guard await confirmLoginPlugins(pendingLoginIds) else { return successCount }
        }

        _ = await processPending(didFinishPlugin: didFinishPlugin) { id in await install(id) }
        return successCount
    }

    private func confirmLogin(
        for id: String, using request: (@MainActor ([String]) async -> Bool)?
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        isAwaitingConsent = true
        defer { isAwaitingConsent = false }
        let approved = await request?([id]) == true
        guard !Task.isCancelled else { return false }
        // A refusal cancels just this child. Cancellation of the enclosing task still stops the queue.
        if !approved { cancel(id) }
        return approved
    }

    /// A nil outcome leaves a successfully prepared item pending for activation.
    private func processPending(
        didFinishPlugin: (@MainActor (String) -> Void)? = nil,
        _ perform: @escaping @MainActor (String) async -> Outcome?
    ) async -> Bool {
        defer { currentPluginId = nil }
        for id in pluginIds where outcomes[id] == nil {
            guard !Task.isCancelled else { return false }
            currentPluginId = id
            let outcome = await operation.run { await perform(id) }
            if let outcome {
                outcomes[id] = outcome
                didFinishPlugin?(id)
            } else if operation.wasCancelledIndividually {
                outcomes[id] = .cancelled
                didFinishPlugin?(id)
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
