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

/// 打开 TVPluginManagementView cover 时希望视图自动跑的安装动作。
enum PluginManagementAutoAction: Sendable {
    /// 走 PluginSourceSyncService.performOneClickInstall(从 CloudKit 已检测的源批量安装)。
    case oneClickInstall
    /// 走 deep link 安装(addSourceFromInput + 拉取索引 + installAll)。
    case deepLinkInstall(input: String)
}

@Observable
class AppState {
    /// 与根 Tab 的 tag 对应。搜索和设置只参与“上次所在页”的恢复。
    private static let fullUITabNames = [
        0: TVStartupTab.favorites.rawValue,
        1: TVStartupTab.platforms.rawValue,
        2: "search",
        3: "settings",
        4: TVStartupTab.recommended.rawValue
    ]

    var selection = 4
    private(set) var homeRecommendationAvailability = HomeStartupTabPolicy.Availability.unconfirmed
    var favoriteViewModel: AppFavoriteModel
    var pluginAvailability: PluginAvailabilityService
    // These observable services own their own changes. Deferred construction allows
    // the DEBUG history harness to use isolated models without starting host services.
    @ObservationIgnored lazy var pluginSourceManager = PluginSourceManager()
    @ObservationIgnored lazy var pluginSourceSyncService = PluginSourceSyncService()
    @ObservationIgnored lazy var consentService = PluginInstallConsentService()
    @ObservationIgnored lazy var bookmarkService = StreamBookmarkService()
    @ObservationIgnored lazy var shellHistoryService = ShellHistoryService()
    @ObservationIgnored lazy var remoteInputService = RemoteInputService(usesFullUI: { [weak self] in
        self?.pluginAvailability.hasAvailablePlugins == true
    })
    @ObservationIgnored lazy var danmuSettingsViewModel = DanmuSettingModel()
    @ObservationIgnored lazy var searchViewModel = SearchViewModel()
    var historyViewModel: HistoryModel
    @ObservationIgnored lazy var playerSettingsViewModel = PlayerSettingModel()
    @ObservationIgnored lazy var generalSettingsViewModel = GeneralSettingModel()

    /// 控制 TVPluginManagementView 是否以 fullScreenCover 形式呈现。
    /// 所有触发 consent 的路径(用户添加源、一键安装、deep link)在调 installAll 前都先把它置 true,
    /// 让 cover 内的 alert 绑定生效,避免双重 alert 冲突
    /// ("Attempt to present alert on view controller which is already presenting")。
    var showPluginManagement: Bool = false

    /// cover mount 后需要 TVPluginManagementView 自动执行的动作。
    /// nil 表示用户手动打开的 cover,不做自动动作。
    var pendingPluginManagementAction: PluginManagementAutoAction?

    init() {
        favoriteViewModel = AppFavoriteModel()
        pluginAvailability = PluginAvailabilityService(managesAPICredentialPolicy: true)
        historyViewModel = HistoryModel()
        // Preserve production startup, including eager service initialization.
        _ = pluginSourceManager
        _ = pluginSourceSyncService
        _ = consentService
        _ = bookmarkService
        _ = shellHistoryService
        _ = danmuSettingsViewModel
        _ = searchViewModel
        _ = playerSettingsViewModel
        _ = generalSettingsViewModel
        remoteInputService.start()
        if pluginAvailability.hasAvailablePlugins {
            // 用同一份本地快照决定首帧有哪些 Tab 和选中哪个 Tab。
            selection = fullUIStartupSelection()
            updateHomeRecommendationAvailability()
        } else {
            selection = 0
        }

        // 注入插件安装确认请求器
        pluginSourceManager.consentRequester = consentService
    }

    // 旧版关闭推荐时默认打开收藏。启动、选择器和摘要都读取同一个有效值。
    var fullUIStartupTab: TVStartupTab {
        let preference = generalSettingsViewModel.tvStartupTab
        if UserDefaults.shared.object(forKey: GeneralSettingModel.tvStartupTabKey) == nil,
           UserDefaults.standard.object(forKey: "SimpleLive.Setting.ShowHomeRecommendation") as? Bool == false {
            return .favorites
        }
        return preference
    }

    private func fullUIStartupSelection() -> Int {
        let startup = fullUIStartupTab
        let name = startup == .lastVisited ? generalSettingsViewModel.tvLastVisitedTabRawValue : startup.rawValue
        return Self.fullUITabNames.first { $0.value == name }?.key ?? 4
    }

    func rememberFullUITab(_ selection: Int) {
        guard pluginAvailability.hasAvailablePlugins, let name = Self.fullUITabNames[selection],
              generalSettingsViewModel.tvLastVisitedTabRawValue != name else { return }
        generalSettingsViewModel.tvLastVisitedTabRawValue = name
    }

    func updateHomeRecommendationAvailability() {
        let supportsHomeFeed = pluginAvailability.hasAvailablePlugins && SandboxPluginCatalog
            .availablePlatforms(installedPluginIds: pluginAvailability.installedPluginIds)
            .contains { PlatformCapability.supports(.homeFeed, for: $0.liveType) }
        homeRecommendationAvailability = supportsHomeFeed ? .available : .unavailable
        if homeRecommendationAvailability.shouldFallBackToFavorites(isHomeSelected: selection == 4) {
            selection = 0
        }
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
        pluginAvailability = PluginAvailabilityService()
    }
#endif

    // MARK: - Deep Link
    var pendingDeepLinkRoom: LiveModel?
    var showDeepLinkPlayer = false

    /// 解析 Deep Link URL
    /// URL 格式: simplelive://room/{platform}/{roomId}?userId={userId}
    func handleDeepLink(url: URL) {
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
