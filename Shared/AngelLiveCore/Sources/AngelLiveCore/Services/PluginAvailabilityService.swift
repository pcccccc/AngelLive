//
//  PluginAvailabilityService.swift
//  AngelLiveCore
//
//  检测 sandbox 中是否有用户安装的远程 LiveParse JS 插件。
//  只检查 sandbox（用户安装的），不检查 builtIn（bundle 内置的）。
//  根据检测结果决定显示完整 UI 还是壳 UI。
//

import Foundation
import Observation

@Observable
public final class PluginAvailabilityService: @unchecked Sendable {

    /// sandbox 中是否有已安装的插件
    public private(set) var hasAvailablePlugins: Bool = false

    /// 已安装资源扩展的 pluginId 列表
    public private(set) var installedPluginIds: [String] = []

    /// 已安装插件中需要登录平台账号的 pluginId 集合(由 manifest.requiresLogin 决定)。
    public var loginRequiredInstalledPluginIds: Set<String> {
        Set(installedLoginMetadata.compactMap { $0.value.requiresLogin ? $0.key : nil })
    }

    private var installedLoginMetadata: [String: (version: String, requiresLogin: Bool)] = [:]

    /// 当前正在检测中
    public private(set) var isChecking: Bool = false

    /// 是否至少完成过一次本地插件检测。用于区分“尚未检测”和“确认没有插件”。
    public private(set) var hasCheckedAvailability: Bool = false

    /// 本地插件目录每次重新检测后递增。
    ///
    /// 插件原地升级时 `installedPluginIds` 不会变，视图仍需要重新读取
    /// manifest、平台元数据和首页能力，因此不能只依赖 ID 列表作为失效信号。
    public private(set) var catalogRevision: UInt = 0

    @ObservationIgnored private let pluginManager: @Sendable () -> LiveParsePluginManager
    @ObservationIgnored private var updateHostPolicy: (@MainActor (Bool) -> Void)?
    @ObservationIgnored private var activeChecks = 0

    public convenience init() {
        self.init(initialInstalledPluginIds: [])
    }

    /// 根页面首帧使用本地安装快照；运行时能力仍由后续检查确认。
    init(
        initialInstalledPluginIds: [String],
        pluginManager: @escaping @Sendable () -> LiveParsePluginManager = { LiveParsePlugins.shared }
    ) {
        self.pluginManager = pluginManager
        installedPluginIds = initialInstalledPluginIds.sorted()
        hasAvailablePlugins = !installedPluginIds.isEmpty
    }

    /// Opt in only at a host's root FullUI/ShellUI decision point. Preparing the
    /// local policy synchronously prevents the first request racing a view task.
    @MainActor
    public convenience init(managesAPICredentialPolicy: Bool) {
        if !managesAPICredentialPolicy {
            self.init()
            return
        }
        self.init(
            pluginManager: LiveParsePlugins.shared,
            initializeHostPolicy: { enabled in
                PlatformAPICredentialHostPolicy.shared.initializeIfNeeded(hasInstalledPlugins: enabled)
                PersistentSyncRetryCoordinator.shared.setFullUIEnabled(enabled)
            },
            updateHostPolicy: { enabled in
                PlatformAPICredentialHostPolicy.shared.update(hasInstalledPlugins: enabled)
                PersistentSyncRetryCoordinator.shared.setFullUIEnabled(enabled)
            }
        )
    }

    @MainActor
    convenience init(
        pluginManager: LiveParsePluginManager,
        initializeHostPolicy: @MainActor (Bool) -> Void,
        updateHostPolicy: @escaping @MainActor (Bool) -> Void
    ) {
        self.init(
            initialInstalledPluginIds: Array(SandboxPluginCatalog.installedPluginMap(storage: pluginManager.storage).keys),
            pluginManager: { pluginManager }
        )
        self.updateHostPolicy = updateHostPolicy
        initializeHostPolicy(hasAvailablePlugins)
    }

    /// 检测 sandbox 目录下是否有任何已安装的插件
    @MainActor
    public func checkAvailability() async {
        activeChecks += 1
        isChecking = true
        defer {
            activeChecks -= 1
            isChecking = activeChecks > 0
            hasCheckedAvailability = true
            catalogRevision &+= 1
        }

        var snapshot: AvailabilitySnapshot
        repeat {
            snapshot = await Self.readAvailability(pluginManager: pluginManager)
        } while snapshot.revision != LiveParsePluginStorage.currentMutationRevision

        // Publish authorization policy before publishing a mode/catalog change.
        updateHostPolicy?(!snapshot.ids.isEmpty)
        installedPluginIds = snapshot.ids
        installedLoginMetadata = snapshot.loginMetadata
        hasAvailablePlugins = !installedPluginIds.isEmpty
    }

    private struct AvailabilitySnapshot: Sendable {
        let revision: UInt64
        let ids: [String]
        let loginMetadata: [String: (version: String, requiresLogin: Bool)]
    }

    @concurrent
    nonisolated private static func readAvailability(
        pluginManager: @Sendable () -> LiveParsePluginManager
    ) async -> AvailabilitySnapshot {
        let revision = LiveParsePluginStorage.currentMutationRevision
        let manager = pluginManager()
        let ids = SandboxPluginCatalog.installedPluginMap(storage: manager.storage).keys.sorted()
        // Keep Shell/Full UI availability driven strictly by sandbox presence,
        // but derive login metadata from the same effective version that will
        // execute (enabled, pinned, last-good, sandbox/built-in precedence).
        let loginMetadata = ids.reduce(into: [String: (version: String, requiresLogin: Bool)]()) { result, id in
            if let manifest = try? manager.resolveManifest(pluginId: id).manifest {
                result[id] = (manifest.version, manifest.requiresLogin)
            }
        }
        return AvailabilitySnapshot(revision: revision, ids: ids, loginMetadata: loginMetadata)
    }

    /// 检查某个 pluginId 的插件是否已安装
    public func isPluginInstalled(for pluginId: String) -> Bool {
        installedPluginIds.contains(pluginId)
    }

    /// Combines the effective installed manifest with the selected catalog artifact.
    public func requiresLogin(for pluginId: String, remote: RemotePluginDisplayItem? = nil) -> Bool {
        let installed = installedLoginMetadata[pluginId]
        if installed?.requiresLogin == true { return true }
        guard let remote, remote.id == pluginId else { return false }
        // An index-only declaration applies to its version, including when an
        // older installed version is pinned or selected as last-good.
        return (installed == nil || installed?.version == remote.item.version) && remote.requiresLogin
    }

    /// 刷新状态（插件安装成功后调用）
    @MainActor
    public func refresh() async {
        // 重新加载插件管理器
        await Self.reloadPlugins(pluginManager)
        PlatformCapability.invalidateCache()
        // 插件安装/更新后，立即把持久化会话同步进插件运行时。
        await PlatformSessionLiveParseBridge.syncFromPersistedSessionsOnLaunch()
        await checkAvailability()
    }

    @concurrent
    nonisolated private static func reloadPlugins(_ manager: @Sendable () -> LiveParsePluginManager) async {
        try? manager().reload()
    }

    @MainActor
    public func refreshAfterPluginUpdates(updatedPluginIds: [String]) async {
        guard !updatedPluginIds.isEmpty else { return }
        let ids = Set(updatedPluginIds)
        let manager = pluginManager()
        for id in ids {
            manager.evict(pluginId: id)
        }
        PlatformCapability.invalidateCache()
        LiveParsePluginStorage.bumpMutationRevision()
        await PlatformSessionLiveParseBridge.syncPersistedSessions(for: ids.sorted())
        await checkAvailability()
    }
}
