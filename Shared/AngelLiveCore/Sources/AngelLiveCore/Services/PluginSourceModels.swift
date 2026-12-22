import Foundation
import Observation

/// 单个插件的安装状态
public enum PluginInstallState: Equatable, Sendable {
    case notInstalled
    case installing
    case installed
    case failed(String)
}

/// 远程插件在目录/订阅内容界面中应呈现的统一操作状态。
/// 三端都通过这个状态决定显示“安装”还是“更新”，避免各自判断产生分歧。
public enum RemotePluginCatalogActionState: Equatable, Sendable {
    case install
    case installing
    case update
    case updating
    case installed
    case failed(String)

    public static func resolve(
        installState: PluginInstallState,
        isInstalled: Bool,
        hasUpdate: Bool,
        isUpdating: Bool
    ) -> Self {
        if isUpdating {
            return .updating
        }
        // 远程索引刚刷新时 displayItem 可能仍是旧的 `.installed` / `.notInstalled`,
        // 更新资格应以真实安装版本和最新远程版本为准。
        if isInstalled, hasUpdate {
            return .update
        }

        switch installState {
        case .installing:
            return .installing
        case .failed(let message):
            return .failed(message)
        case .installed:
            return .installed
        case .notInstalled:
            return isInstalled ? .installed : .install
        }
    }
}

public enum PluginSourceInputResult: Equatable, Sendable {
    /// 作为插件源添加（或重新加载）的地址。
    case sources([String])
    /// 地址内容是 m3u 播放列表。
    case playlist(url: String)
}

/// 单个订阅源的健康状态
public enum PluginSourceHealth: Equatable, Sendable {
    /// 刚添加,还没拉取过索引
    case unknown
    /// 正在拉取索引
    case checking
    /// 拉取成功,带插件数量
    case healthy(pluginCount: Int)
    /// 拉取失败,带原因(可重试)
    case failed(String)

    public var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }
}

/// 带安装状态的远程插件条目
@Observable
public final class RemotePluginDisplayItem: Identifiable, @unchecked Sendable {
    public let item: LiveParseRemotePluginItem
    let sourceURL: String?
    public var installState: PluginInstallState {
        get { archive.installState }
        set { archive.installState = newValue }
    }
    public var requiresLogin: Bool { item.requiresLogin || archive.manifestRequiresLogin }

    // A metadata-only refresh can replace a row during staging. Both snapshots
    // must observe the same cancellation, activation and verified declaration.
    @Observable final class ArchiveState {
        var installState: PluginInstallState = .notInstalled
        var manifestRequiresLogin = false
    }
    let archive: ArchiveState

    public var id: String { item.pluginId }
    public var displayName: String {
        let name = item.platformName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? id : name
    }

    public convenience init(item: LiveParseRemotePluginItem) {
        self.init(item: item, sourceURL: nil, archive: ArchiveState())
    }

    init(item: LiveParseRemotePluginItem, sourceURL: String?, archive: ArchiveState) {
        self.item = item
        self.sourceURL = sourceURL
        self.archive = archive
    }
}
