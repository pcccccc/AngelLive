import Foundation

public struct PluginVersionManagementInfo: Equatable, Sendable {
    public let activeVersion: String?
    public let latestInstalledVersion: String?
    public let pinnedVersion: String?
    public let lastGoodVersion: String?
    /// 本地已缓存的全部安装版本，按 semver 降序排列。
    public let cachedVersions: [String]
    /// 可一键回滚的目标旧版本（优先已缓存且不同于当前生效版本的 lastGoodVersion，其次为低于当前版本的最新缓存版本）。
    public let rollbackCandidateVersion: String?
    /// 若插件已锁定版本且远端存在更新版本，记录该远端版本号以便 UI 给出明确提示。
    public let availableRemoteUpdateWhilePinned: String?

    public var isPinned: Bool { pinnedVersion != nil }

    public var switchableCachedVersions: [String] {
        cachedVersions.filter { $0 != activeVersion }
    }

    public var canPinActiveVersion: Bool {
        !isPinned && activeVersion != nil
    }

    public init(
        activeVersion: String?,
        latestInstalledVersion: String?,
        pinnedVersion: String?,
        lastGoodVersion: String?,
        cachedVersions: [String],
        rollbackCandidateVersion: String?,
        availableRemoteUpdateWhilePinned: String?
    ) {
        self.activeVersion = activeVersion
        self.latestInstalledVersion = latestInstalledVersion
        self.pinnedVersion = pinnedVersion
        self.lastGoodVersion = lastGoodVersion
        self.cachedVersions = cachedVersions
        self.rollbackCandidateVersion = rollbackCandidateVersion
        self.availableRemoteUpdateWhilePinned = availableRemoteUpdateWhilePinned
    }
}

public enum PluginVersionControlError: LocalizedError, Equatable, Sendable {
    case versionNotCached(String)
    case noRollbackCandidate

    public var errorDescription: String? {
        switch self {
        case .versionNotCached(let version):
            return "本地未缓存版本 \(version)"
        case .noRollbackCandidate:
            return "没有可回滚的已缓存版本"
        }
    }
}

extension PluginSourceManager {
    /// 返回本地沙盒中该插件所有已缓存版本号（按 semver 降序）。
    public func cachedVersions(for pluginId: String) -> [String] {
        var seen = Set<String>()
        return pluginManager.storage.listInstalledVersions(pluginId: pluginId)
            .map(\.lastPathComponent)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .sorted { semverCompare($0, $1) > 0 }
    }

    /// 返回当前锁定的版本号（若未锁定则返回 nil）。
    public func pinnedVersion(for pluginId: String) -> String? {
        storedPluginState().plugins[pluginId]?.pinnedVersion
    }

    /// 返回该插件是否处于版本锁定状态。
    public func isPinned(for pluginId: String) -> Bool {
        pinnedVersion(for: pluginId) != nil
    }

    /// 返回当前实际生效的插件版本（已锁定且存在于本地缓存时返回锁定版本，否则返回当前解析或最高已安装版本）。
    public func activeVersion(for pluginId: String) -> String? {
        let cached = cachedVersions(for: pluginId)
        guard !cached.isEmpty else { return nil }
        if let pinned = pinnedVersion(for: pluginId), cached.contains(pinned) {
            return pinned
        }
        if let resolved = try? pluginManager.resolveManifest(pluginId: pluginId).manifest.version,
           cached.contains(resolved) {
            return resolved
        }
        return cached.first
    }

    /// 汇总供三端插件详情页展示的版本管理快照。
    public func versionManagementInfo(for pluginId: String) -> PluginVersionManagementInfo {
        let cached = cachedVersions(for: pluginId)
        let record = storedPluginState().plugins[pluginId]
        let pinned = record?.pinnedVersion.flatMap { cached.contains($0) ? $0 : nil } ?? record?.pinnedVersion
        let lastGood = record?.lastGoodVersion.flatMap { cached.contains($0) ? $0 : nil }
        let active = activeVersion(for: pluginId)
        let latestInstalled = cached.first

        let rollbackCandidate: String?
        if let active {
            if let lastGood, lastGood != active {
                rollbackCandidate = lastGood
            } else if let older = cached.first(where: { semverCompare($0, active) < 0 }) {
                rollbackCandidate = older
            } else {
                rollbackCandidate = nil
            }
        } else {
            rollbackCandidate = nil
        }

        let remoteWhilePinned: String?
        if pinned != nil,
           let baseline = active ?? latestInstalled,
           let remote = latestVersion(for: pluginId),
           semverCompare(remote, baseline) > 0 {
            remoteWhilePinned = remote
        } else {
            remoteWhilePinned = nil
        }

        return PluginVersionManagementInfo(
            activeVersion: active,
            latestInstalledVersion: latestInstalled,
            pinnedVersion: pinned,
            lastGoodVersion: lastGood,
            cachedVersions: cached,
            rollbackCandidateVersion: rollbackCandidate,
            availableRemoteUpdateWhilePinned: remoteWhilePinned
        )
    }

    /// 锁定插件到指定已缓存版本。锁定后自动更新与“全部更新”均会跳过该插件。
    @MainActor
    public func pinPlugin(pluginId: String, version: String) throws {
        let cached = cachedVersions(for: pluginId)
        guard cached.contains(version) else {
            throw PluginVersionControlError.versionNotCached(version)
        }
        try pluginManager.pin(pluginId: pluginId, version: version)
        PlatformCapability.invalidateCache()
        publishCatalogs()
    }

    /// 解除插件版本锁定，恢复自动选择最新版本并允许后续更新。
    @MainActor
    public func unpinPlugin(pluginId: String) throws {
        try pluginManager.unpin(pluginId: pluginId)
        PlatformCapability.invalidateCache()
        publishCatalogs()
    }

    /// 回滚/切换到指定的已缓存版本（或默认回滚到上一可用版本），并锁定该版本以免被自动更新覆盖。
    @MainActor
    @discardableResult
    public func rollbackPlugin(pluginId: String, to version: String? = nil) throws -> String {
        let info = versionManagementInfo(for: pluginId)
        let target: String
        if let version {
            guard info.cachedVersions.contains(version) else {
                throw PluginVersionControlError.versionNotCached(version)
            }
            target = version
        } else if let candidate = info.rollbackCandidateVersion {
            target = candidate
        } else {
            throw PluginVersionControlError.noRollbackCandidate
        }
        try pinPlugin(pluginId: pluginId, version: target)
        return target
    }
}
