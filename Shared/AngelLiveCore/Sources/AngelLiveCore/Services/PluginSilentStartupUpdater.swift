import Foundation

@MainActor
protocol StartupPluginAvailability: AnyObject {
    var hasCheckedAvailability: Bool { get }
    var hasAvailablePlugins: Bool { get }
    var installedPluginIds: [String] { get }
    func refreshAfterPluginUpdates(updatedPluginIds: [String]) async
}

@MainActor
protocol StartupPluginManager: AnyObject {
    var sourceURLs: [String] { get }
    var isManagementBusy: Bool { get }
    var updateBatch: PluginUpdateBatch { get }
    func refreshAvailableUpdates(force: Bool) async
    func canAttemptSilentUpdate(for pluginId: String) -> Bool
    func updateAllPlugins(pluginIds: [String], allowInteractiveConsent: Bool) async -> Int
}

extension PluginAvailabilityService: StartupPluginAvailability {}
extension PluginSourceManager: StartupPluginManager {}

@MainActor
public enum PluginSilentStartupUpdater {
    public static let startupCheckCooldown: TimeInterval = 86_400
    static let lastCheckTimestampKey = "AngelLive.PluginSilentStartupUpdater.lastCheckTimestamp"

    /// Run from the host's availability task so disappearing views cancel the delay.
    public static func run(
        availability: PluginAvailabilityService,
        manager: PluginSourceManager,
        onStart: @MainActor (Int) -> Void = { _ in },
        onRefresh: @MainActor () -> Void = {},
        onSuccess: @MainActor (Int) -> Void = { _ in },
        onFailure: @MainActor () -> Void = {}
    ) async {
        await run(
            availability: availability, manager: manager,
            waitForStartup: { try await Task.sleep(for: .seconds(2.5)) },
            defaults: .standard,
            now: Date.init,
            onStart: onStart, onRefresh: onRefresh, onSuccess: onSuccess, onFailure: onFailure
        )
    }

    static func run(
        availability: any StartupPluginAvailability,
        manager: any StartupPluginManager,
        waitForStartup: @MainActor () async throws -> Void,
        defaults: UserDefaults = .standard,
        now: @MainActor () -> Date = Date.init,
        onStart: @MainActor (Int) -> Void = { _ in },
        onRefresh: @MainActor () -> Void = {},
        onSuccess: @MainActor (Int) -> Void = { _ in },
        onFailure: @MainActor () -> Void = {}
    ) async {
        func canCheck() -> Bool {
            !Task.isCancelled && availability.hasCheckedAvailability
                && availability.hasAvailablePlugins && !manager.sourceURLs.isEmpty
        }
        guard canCheck() else { return }
        if let lastTimestamp = defaults.object(forKey: Self.lastCheckTimestampKey) as? Double,
           now().timeIntervalSince(Date(timeIntervalSince1970: lastTimestamp)) < Self.startupCheckCooldown {
            return
        }
        do {
            try await waitForStartup()
        } catch {
            return
        }
        guard canCheck(), !manager.isManagementBusy else { return }
        await manager.refreshAvailableUpdates(force: false)
        guard !Task.isCancelled else { return }
        defaults.set(now().timeIntervalSince1970, forKey: Self.lastCheckTimestampKey)
        guard canCheck(), !manager.isManagementBusy else { return }
        let ids = availability.installedPluginIds.filter { manager.canAttemptSilentUpdate(for: $0) }
        guard !ids.isEmpty else { return }
        onStart(ids.count)
        guard canCheck(), !manager.isManagementBusy else { return }
        let count = await manager.updateAllPlugins(pluginIds: ids, allowInteractiveConsent: false)
        let succeeded = manager.updateBatch.succeededPluginIds
        let failed = manager.updateBatch.failedPluginIds
        if failed.isEmpty { manager.updateBatch.clearResult() }

        // Cancellation can follow a committed install. Always invalidate those
        // plugins, while leaving failed results available for a manual retry.
        if !succeeded.isEmpty {
            await availability.refreshAfterPluginUpdates(updatedPluginIds: succeeded)
            onRefresh()
            if !Task.isCancelled { onSuccess(count) }
        } else if !failed.isEmpty, !Task.isCancelled {
            onFailure()
        }
    }
}
