import Foundation
import Observation

/// Holds one reversible removal intent without changing storage or the runtime.
@MainActor
@Observable
public final class PluginDeferredUninstall {
    public private(set) var pendingUninstallPluginId: String?
    public private(set) var pendingUninstallDeadline: Date?

    @ObservationIgnored private let canUninstall: @MainActor (String) -> Bool
    @ObservationIgnored private let uninstall: (@MainActor (String) -> Bool)?
    @ObservationIgnored private var uninstallAsync: (@MainActor (String) async -> Bool)?
    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private let sleep: @MainActor (Duration) async throws -> Void
    @ObservationIgnored private var commitTask: Task<Void, Never>?
    @ObservationIgnored private var removalTask: Task<Bool, Never>?
    @ObservationIgnored private var generation: UUID?

    public init(
        delay: Duration = .seconds(5),
        canUninstall: @escaping @MainActor (String) -> Bool,
        uninstall: @escaping @MainActor (String) -> Bool,
        sleep: @escaping @MainActor (Duration) async throws -> Void = { duration in
            try await Task.sleep(for: duration)
        }
    ) {
        self.delay = delay
        self.canUninstall = canUninstall
        self.uninstall = uninstall
        self.sleep = sleep
    }

    public init(
        delay: Duration = .seconds(5),
        canUninstall: @escaping @MainActor (String) -> Bool = { _ in true },
        uninstallAsync: @escaping @MainActor (String) async -> Void,
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.delay = delay
        self.canUninstall = canUninstall
        self.uninstall = nil
        self.uninstallAsync = { id in
            await uninstallAsync(id)
            return true
        }
        self.sleep = sleep
    }

    convenience init(
        canUninstall: @escaping @MainActor (String) -> Bool,
        uninstall: @escaping @MainActor (String) -> Bool,
        uninstallAsync: @escaping @MainActor (String) async -> Bool,
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.init(canUninstall: canUninstall, uninstall: uninstall, sleep: sleep)
        self.uninstallAsync = uninstallAsync
    }

    deinit {
        commitTask?.cancel()
    }

    @discardableResult
    public func stageUninstall(pluginId: String) -> Bool {
        guard removalTask == nil, canUninstall(pluginId) else { return false }
        guard pendingUninstallPluginId != pluginId else { return true }
        guard pendingUninstallPluginId == nil || uninstall != nil else { return false }
        commitPendingUninstall()
        stage(pluginId)
        return true
    }

    /// Wait for the old removal before starting the replacement's undo window.
    @discardableResult
    public func stageUninstallAsync(pluginId: String) async -> Bool {
        guard !Task.isCancelled, canUninstall(pluginId) else { return false }
        if pendingUninstallPluginId == pluginId { return removalTask == nil }
        if pendingUninstallPluginId != nil {
            guard await commitPendingUninstallAsync(), !Task.isCancelled,
                  pendingUninstallPluginId == nil, canUninstall(pluginId) else { return false }
        }
        stage(pluginId)
        return true
    }

    private func stage(_ pluginId: String) {
        pendingUninstallPluginId = pluginId
        let components = delay.components
        pendingUninstallDeadline = Date().addingTimeInterval(
            Double(components.seconds) + Double(components.attoseconds) / 1e18
        )
        let token = UUID()
        generation = token
        let sleep = sleep
        let delay = delay
        commitTask = Task { [weak self] in
            do {
                try await sleep(delay)
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.generation == token else { return }
            self.commitTask = nil
            await self.commitPendingUninstallAsync()
        }
    }

    public func undoPendingUninstall() {
        guard removalTask == nil else { return }
        clearPending()
    }

    /// An empty commit is successful, making lifecycle flushes idempotent.
    /// Failure still clears the intent so the caller can show the plugin again.
    @discardableResult
    public func commitPendingUninstall() -> Bool {
        guard removalTask == nil else { return false }
        guard let pluginId = pendingUninstallPluginId else { return true }
        guard let uninstall else { return false }
        clearPending()
        return uninstall(pluginId)
    }

    /// Keep the pending ID until the filesystem commit finishes. Hosts refresh
    /// availability when it clears and must not observe a half-removed plugin.
    @discardableResult
    public func commitPendingUninstallAsync() async -> Bool {
        if let removalTask { return await removalTask.value }
        guard let uninstallAsync, let pluginId = pendingUninstallPluginId else {
            return commitPendingUninstall()
        }
        commitTask?.cancel()
        commitTask = nil
        generation = nil
        pendingUninstallDeadline = nil
        let task = Task { [weak self] in
            let success = await uninstallAsync(pluginId)
            self?.removalTask = nil
            self?.clearPending()
            return success
        }
        removalTask = task
        return await task.value
    }

    private func clearPending() {
        commitTask?.cancel()
        commitTask = nil
        generation = nil
        pendingUninstallPluginId = nil
        pendingUninstallDeadline = nil
    }
}
