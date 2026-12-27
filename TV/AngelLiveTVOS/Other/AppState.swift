//
//  AppState.swift
//  SimpleLiveTVOS
//
//  Created by pc on 2024/6/14.
//

import Foundation
import Observation
import AngelLiveCore
import AngelLiveDependencies

/// 安装由来源管理页发起，确保用户可以在同一页面确认或取消。
enum PluginManagementAutoAction: Equatable, Sendable {
    case oneClickInstall
    case installFromDeepLink(input: String)
}

@Observable
class AppState {
    /// 与根 Tab 的 tag 对应。搜索和设置只参与“上次所在页”的恢复。
    private static let tabNames = [
        0: TVStartupTab.favorites.rawValue,
        1: TVStartupTab.platforms.rawValue,
        2: "search",
        3: "settings",
        4: TVStartupTab.recommended.rawValue
    ]

    var selection = 4
    private var hasPlaylists = false
    private var hasDirectStreams = false
    // Keep the saved recommendation preference while the initial catalog is loading.
    private var hasHomeFeed: Bool?
    var capabilities: ApplicationCapabilities {
        ApplicationCapabilities(
            hasInstalledPlugins: pluginAvailability.hasAvailablePlugins,
            hasPlaylists: hasPlaylists,
            hasDirectStreams: hasDirectStreams,
            hasHomeFeed: pluginAvailability.hasAvailablePlugins && hasHomeFeed == true
        )
    }
    var favoriteViewModel: AppFavoriteModel
    var pluginAvailability: PluginAvailabilityService
    // These observable services own their own changes. Deferred construction allows
    // the DEBUG history harness to use isolated models without starting host services.
    @ObservationIgnored lazy var pluginSourceManager = PluginSourceManager()
    @ObservationIgnored lazy var pluginSourceSyncService = PluginSourceSyncService()
    @ObservationIgnored lazy var consentService = PluginInstallConsentService()
    @ObservationIgnored lazy var bookmarkService = StreamBookmarkService.shared
    @ObservationIgnored lazy var remoteInputService = RemoteInputService()
    @ObservationIgnored lazy var danmuSettingsViewModel = DanmuSettingModel()
    @ObservationIgnored lazy var searchViewModel = SearchViewModel()
    var historyViewModel: HistoryModel
    @ObservationIgnored lazy var playerSettingsViewModel = PlayerSettingModel()
    @ObservationIgnored lazy var generalSettingsViewModel = GeneralSettingModel()

    var isAddingSource = false
    var showPluginManagement = false
    var pendingPluginManagementAction: PluginManagementAutoAction?

    init() {
        favoriteViewModel = AppFavoriteModel()
        pluginAvailability = PluginAvailabilityService(managesAPICredentialPolicy: true)
        historyViewModel = HistoryModel()
        // Preserve production startup, including eager service initialization.
        _ = pluginSourceManager
        _ = pluginSourceSyncService
        _ = consentService
        _ = danmuSettingsViewModel
        _ = searchViewModel
        _ = playerSettingsViewModel
        _ = generalSettingsViewModel
        remoteInputService.start()
        refreshCapabilities()
        if capabilities.hasAnyPlayableSource {
            let preferred = startupSelection()
            selection = preferred == 4 && !capabilities.hasInstalledPlugins ? 1 : preferred
        } else {
            selection = 1
        }

        // 注入插件安装确认请求器
        pluginSourceManager.consentRequester = consentService
    }

    // 旧版关闭推荐时默认打开收藏。启动、选择器和摘要都读取同一个有效值。
    var startupTab: TVStartupTab {
        let preference = generalSettingsViewModel.tvStartupTab
        if UserDefaults.shared.object(forKey: GeneralSettingModel.tvStartupTabKey) == nil,
           UserDefaults.standard.object(forKey: "SimpleLive.Setting.ShowHomeRecommendation") as? Bool == false {
            return .favorites
        }
        if preference == .recommended {
            if !capabilities.hasInstalledPlugins { return .platforms }
            if hasHomeFeed == false { return .favorites }
        }
        return preference
    }

    private func startupSelection() -> Int {
        let startup = startupTab
        let name = startup == .lastVisited ? generalSettingsViewModel.tvLastVisitedTabRawValue : startup.rawValue
        return Self.tabNames.first { $0.value == name }?.key ?? 4
    }

    func rememberTab(_ selection: Int) {
        guard let name = Self.tabNames[selection],
              generalSettingsViewModel.tvLastVisitedTabRawValue != name else { return }
        generalSettingsViewModel.tvLastVisitedTabRawValue = name
    }

    func refreshCapabilities() {
        hasPlaylists = !PlaylistInstanceStore.shared.all().isEmpty
        hasDirectStreams = !bookmarkService.currentBookmarksSnapshot().isEmpty
        if !capabilities.hasInstalledPlugins { hasHomeFeed = nil }
        if selection == 2 && !capabilities.supportsSearch {
            selection = 1
        } else if selection == 4 && !capabilities.hasInstalledPlugins {
            selection = 1
        }
    }

    func refreshHomeFeedAvailability() async {
        let revision = pluginAvailability.catalogRevision
        let supported = await Self.supportsHomeFeed(installedIDs: pluginAvailability.installedPluginIds)
        guard !Task.isCancelled, revision == pluginAvailability.catalogRevision else { return }
        hasHomeFeed = supported
        if selection == 4 && !capabilities.hasHomeFeed {
            selection = capabilities.hasInstalledPlugins ? 0 : 1
        }
    }

    @concurrent
    private static func supportsHomeFeed(installedIDs: [String]) async -> Bool {
        !installedIDs.isEmpty && SandboxPluginCatalog
            .availablePlatforms(installedPluginIds: installedIDs)
            .contains { PlatformCapability.supports(.homeFeed, for: $0.liveType) }
    }

#if DEBUG
    init(vodDemoSandbox sandbox: VodDemoSandbox) {
        favoriteViewModel = sandbox.favorite
        historyViewModel = sandbox.history
        pluginAvailability = sandbox.pluginAvailability
    }

    init(historyTestContext context: UITestHistoryContext) {
        favoriteViewModel = context.favorite
        historyViewModel = context.history
        pluginAvailability = context.pluginAvailability
        switch PosterDemoPage.current {
        case .favorite: selection = 0
        case .list, .dramaList, .vodSearch: selection = 1
        case .search: selection = 2
        case .history: selection = 3
        default: break
        }
    }
#endif

    // MARK: - Deep Link
    var pendingDeepLinkRoom: LiveModel?
    var showDeepLinkPlayer = false

    func handleDeepLink(url: URL) {
        if case let .installSource(input) = AngelLiveDeepLink.parse(url) {
            pendingPluginManagementAction = .installFromDeepLink(input: input)
            if !isAddingSource && !showDeepLinkPlayer { showPluginManagement = true }
            return
        }

        // Top Shelf 继续使用独立的房间链接。
        guard url.scheme == "simplelive",
              url.host == "room" else {
            return
        }

        // 解析路径: /{platform}/{roomId}
        let pathComponents = url.pathComponents.filter { $0 != "/" }
        guard pathComponents.count >= 2 else {
            return
        }

        let platformString = pathComponents[0]
        let roomId = pathComponents[1]

        // 解析 userId (可选)
        let urlComponents = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let userId = urlComponents?.queryItems?.first(where: { $0.name == "userId" })?.value ?? ""

        // 转换平台类型
        guard let liveType = LiveType(rawValue: platformString) else {
            return
        }

        // 创建 LiveModel
        let liveModel = LiveModel(
            userName: "",
            roomTitle: "",
            roomCover: "",
            userHeadImg: "",
            liveType: liveType,
            liveState: "1",  // 从 Top Shelf 来的都是正在直播
            userId: userId,
            roomId: roomId,
            liveWatchedCount: nil
        )

        pendingDeepLinkRoom = liveModel
        showDeepLinkPlayer = true
    }
}
