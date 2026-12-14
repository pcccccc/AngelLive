//
//  ContentView.swift
//  AngelLive
//
//  Created by pangchong on 10/17/25.
//

import SwiftUI
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets

// 定义 Tab 选择类型
enum TabSelection: Hashable {
    case home
    case favorites
    case allPlatforms
    case platform(String)
    case settings
    case search
}

private extension EnvironmentValues {
    var hasVerticalToolbar: Bool {
        if #available(iOS 27.1, *) {
            return toolbarVerticalEdge != nil
        }
        return false
    }
}

struct ContentView: View {
    @State private var selectedTab: TabSelection = {
        guard AppConstants.Device.isIPad else { return .home }
        let stored = UserDefaults.shared.string(forKey: HomePagePreference.storageKey)
        let policy = HomeStartupTabPolicy(prefersRecommendations: stored != HomePagePreference.favorites.rawValue)
        return policy == .recommendations ? .home : .favorites
    }()
    @State private var homeRecommendationAvailability = HomeStartupTabPolicy.Availability.unconfirmed
    @AppStorage(HomePagePreference.storageKey, store: .shared)
    private var homePagePreference = HomePagePreference.recommendations
    @AppStorage(HomePagePreference.selectedPluginStorageKey, store: .shared)
    private var selectedHomePluginId = ""
    @Environment(\.presentToast) private var presentToast
    @Environment(\.scenePhase) private var scenePhase

    // 首次启动管理器
    @Environment(WelcomeManager.self) private var welcomeManager

    // 插件检测服务
    @Environment(PluginAvailabilityService.self) private var pluginAvailability

    // 壳 UI 服务
    @State private var bookmarkService = StreamBookmarkService()
    @State private var pluginSourceManager = PluginSourceManager()
    @State private var shellHistoryService = ShellHistoryService()

    // CloudKit 插件源同步
    @State private var pluginSourceSyncService = PluginSourceSyncService()
    @State private var showPluginSyncPrompt = false
    @State private var pluginInstallation = PluginInstallationCoordinator()
    @State private var pendingPluginInstallationEntry: PluginInstallationEntry?

    // 插件订阅 / 安装确认请求器
    @State private var consentService = PluginInstallConsentService()

    // 创建全局 ViewModels
    @State private var platformViewModel = PlatformViewModel()
    @State private var platformSidebarIcons = PlatformAppearanceSidebarIcons()
    @State private var themeFlow = PlatformAppearanceThemeFlow()
    @State private var themeGridWidth: CGFloat = 0
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.hasVerticalToolbar) private var hasVerticalToolbar
    @Environment(\.colorScheme) private var platformColorScheme
    @Environment(\.displayScale) private var platformDisplayScale
    @Environment(AppFavoriteModel.self) private var favoriteViewModel
    @State private var searchViewModel = SearchViewModel()

    // 触觉反馈生成器
    private let hapticFeedback = UISelectionFeedbackGenerator()

    private var shouldShowIPadHomeTab: Bool {
        homeRecommendationAvailability.showsHomeTab(
            hasAvailablePlugins: pluginAvailability.hasAvailablePlugins,
            keepsUnavailableHome: true
        )
    }

    /// iPad 的首页仅存在于 FullUI；模式切换时始终给 TabView 一个有效选择。
    private var tabSelection: Binding<TabSelection> {
        Binding(
            get: {
                if !pluginAvailability.hasAvailablePlugins {
                    switch selectedTab {
                    case .home, .search, .platform:
                        return AppConstants.Device.isIPad ? .favorites : .home
                    default:
                        break
                    }
                }
                if case .platform(let pluginId) = selectedTab,
                   !platformViewModel.platformInfo.contains(where: { $0.pluginId == pluginId }) {
                    return .home
                }
                return selectedTab
            },
            set: { selectedTab = $0 }
        )
    }

    // 动态获取 TabSection 标题
    private var platformSectionTitle: String {
        if case .platform(let pluginId) = selectedTab,
           let platform = platformViewModel.platformInfo.first(where: { $0.pluginId == pluginId }) {
            return platform.title
        }
        return "配置"
    }

    /// 收藏标签的图标跟随同步状态。
    private var favoriteTabSyncStatus: CloudSyncStatus {
        favoriteViewModel.syncStatus
    }

    private var homePlatformOptions: [HomePlatformOption] {
        platformViewModel.platformInfo.compactMap { platform in
            guard PlatformCapability.supports(.homeFeed, for: platform.liveType) else {
                return nil
            }
            return HomePlatformOption(
                pluginId: platform.pluginId,
                displayName: platform.title,
                liveType: platform.liveType
            )
        }
    }

    /// FullUI 中只有确认所有插件都不支持 homeFeed 时才回退到收藏。
    /// 不覆盖持久化偏好，以便以后安装支持推荐页的插件后恢复用户原选择。
    private var effectiveHomePagePreference: HomePagePreference {
        guard pluginAvailability.hasAvailablePlugins else {
            return .favorites
        }

        switch homeRecommendationAvailability {
        case .unconfirmed, .available:
            return homePagePreference
        case .unavailable:
            return .favorites
        }
    }

    private var iPhoneHomeTabLabel: Label<Text, SwiftUI.Image> {
        let showsFavorites = effectiveHomePagePreference == .favorites
        return fullUITabLabel(
            showsFavorites ? Text("收藏") : Text("首页"),
            icon: showsFavorites ? .favorites(favoriteTabSyncStatus) : .home,
            for: .home
        )
    }

    private func fullUITabLabel(
        _ title: Text,
        icon: FullUITabBarIconKind,
        for tab: TabSelection
    ) -> Label<Text, SwiftUI.Image> {
        Label {
            title
        } icon: {
            FullUITabBarKubaiIcons.shared.image(
                for: icon,
                isSelected: tabSelection.wrappedValue == tab,
                colorScheme: platformColorScheme,
                displayScale: platformDisplayScale,
                isIPad: AppConstants.Device.isIPad
            )
        }
    }

    private var recommendationsAvailableForMenu: Bool {
        homeRecommendationAvailability != .unavailable
    }

    @ViewBuilder
    private var preferredHomePage: some View {
        if !pluginAvailability.hasAvailablePlugins {
            AdaptiveFavoriteView()
        } else {
            switch effectiveHomePagePreference {
            case .recommendations:
                HomeView()
                    .apiCredentialContentIdentity()
            case .favorites:
                AdaptiveFavoriteView()
            }
        }
    }

    @ViewBuilder
    private var iPhoneTabBarAccessories: some View {
        if pluginAvailability.hasAvailablePlugins {
            HomeTabContextMenuInstaller(
                options: homePlatformOptions,
                recommendationsAvailable: recommendationsAvailableForMenu,
                selectedPreference: effectiveHomePagePreference,
                selectedPluginId: selectedHomePluginId,
                allowsTipPresentation: selectedTab == .home && !welcomeManager.showWelcome && scenePhase == .active,
                onSelectRecommendations: selectRecommendations,
                onSelectFavorites: selectFavorites,
                onSelectPlatform: selectPlatform
            )
        }
    }

    private var themeOverlayBottomPadding: CGFloat {
        if AppConstants.Device.isIPad { return AppConstants.Spacing.sm }
        if hasVerticalToolbar { return AppConstants.Spacing.md }
        // 根视图的安全区不包含 TabView 内部的悬浮标签栏。
        return horizontalSizeClass == .compact ? 68 : AppConstants.Spacing.sm
    }

    var body: some View {
        @Bindable var manager = welcomeManager
        @Bindable var installation = pluginInstallation
        let themeIdiom: PlatformDeviceIdiom = horizontalSizeClass == .regular ? .pad : .phone
        let usesFullUI = pluginAvailability.hasAvailablePlugins

        Group {
            if #available(iOS 18.0, *) {
                if AppConstants.Device.isIPad {
                    iPadTabView
                } else {
                    iPhoneTabView
                        .background {
                            iPhoneTabBarAccessories
                        }
                }
            } else {
                if AppConstants.Device.isIPad {
                    iOS17iPadTabView
                } else {
                    iOS17iPhoneTabView
                        .background {
                            iPhoneTabBarAccessories
                        }
                }
            }
        }
        .fullUIWindowContext(isEnabled: pluginAvailability.hasAvailablePlugins)
        .environment(pluginAvailability)
        .platformAPICredentialLifecycle(enabled: pluginAvailability.hasAvailablePlugins)
        .roomTitleTranslationHost(enabled: pluginAvailability.hasAvailablePlugins)
        .supportDiagnosticsHost(enabled: pluginAvailability.hasAvailablePlugins)
        .onGeometryChange(for: CGFloat.self) { usesFullUI ? $0.size.width : 0 } action: { themeGridWidth = $0 }
        .platformAppearanceThemes(
            themeFlow, platforms: platformViewModel.platformInfo, idiom: themeIdiom,
            defaultBackground: .shared("platform-bg"), catalogRevision: pluginAvailability.catalogRevision,
            referenceGridWidth: themeGridWidth, gridSpacing: AppConstants.Spacing.lg,
            gridPadding: themeIdiom == .pad ? AppConstants.Spacing.xl : AppConstants.Spacing.lg,
            bottomOverlayPadding: usesFullUI ? themeOverlayBottomPadding : 0,
            isEnabled: usesFullUI
        )
        .environment(bookmarkService)
        .environment(pluginSourceManager)
        .environment(pluginInstallation)
        .environment(consentService)
        .environment(shellHistoryService)
        .environment(platformViewModel)
        .environment(favoriteViewModel)
        .environment(searchViewModel)
        .onChange(of: selectedTab) { _, newValue in
            hapticFeedback.selectionChanged()
            guard pluginAvailability.hasAvailablePlugins else { return }
            switch newValue {
            case .home:
                SupportDiagnosticsService.shared.recordAction(.openedHome)
            case .favorites:
                SupportDiagnosticsService.shared.recordAction(.openedFavorites)
            case .allPlatforms:
                SupportDiagnosticsService.shared.recordAction(.openedPlatform)
            case .platform(let pluginID):
                let context = LiveParseJSPlatformManager.platform(forPluginId: pluginID).map {
                    SupportDiagnosticActionContext.platform($0, additional: ["entryPoint": "tab"])
                } ?? ["pluginID": pluginID, "entryPoint": "tab"]
                SupportDiagnosticsService.shared.recordAction(.openedPlatform, context: context)
            case .settings:
                SupportDiagnosticsService.shared.recordAction(.openedSettings)
            case .search:
                SupportDiagnosticsService.shared.recordAction(.openedSearch)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .switchToSettings)) { _ in
            selectedTab = .settings
        }
        .sheet(isPresented: $manager.showWelcome, onDismiss: presentCloudPluginPromptIfNeeded) {
            WelcomeView(usesResizableLayout: pluginAvailability.hasAvailablePlugins) {
                welcomeManager.completeWelcome()
                // 中国区 iOS 首次启动需要用户授权网络权限，
                // 此时 .task 中的 fetchKeys 可能已因无权限失败，
                // 用户点击欢迎页确认后重新拉取一次。
                Task { await PluginSourceKeyService.shared.fetchKeys() }
            }
            .modifier(WelcomePresentationModifier())
        }
        .task {
            // 注入插件安装确认请求器
            pluginSourceManager.consentRequester = consentService

            // 启动时拉取 key 映射（后台静默，不阻塞 UI）
            Task { await PluginSourceKeyService.shared.fetchKeys() }
            await pluginAvailability.checkAvailability()
            platformViewModel.refreshPlatforms(installedPluginIds: pluginAvailability.installedPluginIds)
            updateHomeRecommendationAvailability()

            // 无本地插件时，检查 CloudKit 是否有已保存的插件源
            if !pluginAvailability.hasAvailablePlugins {
                await pluginSourceSyncService.checkCloudForSources()
                presentCloudPluginPromptIfNeeded()
            }
        }
        .task(id: pluginAvailability.hasCheckedAvailability, priority: .utility) {
            let availability = pluginAvailability
            let manager = pluginSourceManager
            guard availability.hasCheckedAvailability, availability.hasAvailablePlugins, !manager.sourceURLs.isEmpty else { return }

            // 让首页和收藏先渲染，再检查插件更新。
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, availability.hasAvailablePlugins, !manager.sourceURLs.isEmpty else { return }
            await manager.refreshAvailableUpdates()
            guard !Task.isCancelled, availability.hasAvailablePlugins, !manager.isManagementBusy else { return }

            let updatableIds = availability.installedPluginIds.filter { manager.canAttemptSilentUpdate(for: $0) }
            guard !updatableIds.isEmpty else { return }
            presentToast(ToastValue(
                icon: FullUIKubaiLineTemplateImages.shared.image(
                    .rotateCw, size: 18, canvasSide: 20, strokeWidth: 2.2, displayScale: platformDisplayScale
                ),
                message: "有 \(updatableIds.count) 个插件需要更新，正在更新..."
            ))
            let successCount = await manager.updateAllPlugins(
                pluginIds: updatableIds, allowInteractiveConsent: false
            )
            let succeededIds = manager.updateBatch.succeededPluginIds
            let failedIds = manager.updateBatch.failedPluginIds
            if failedIds.isEmpty { manager.updateBatch.clearResult() }

            if !succeededIds.isEmpty {
                await availability.refreshAfterPluginUpdates(updatedPluginIds: succeededIds)
                updateHomeRecommendationAvailability()
                guard !Task.isCancelled else { return }
                presentToast(ToastValue(
                    icon: FullUIKubaiLineTemplateImages.shared.image(
                        .circleCheck, size: 18, canvasSide: 20, strokeWidth: 2.2, displayScale: platformDisplayScale
                    ),
                    message: "\(successCount) 个插件已更新完成"
                ))
            }
        }
        .alert("发现 iCloud 订阅源", isPresented: $showPluginSyncPrompt) {
            Button("查看插件") {
                openPluginInstallation(.cloudSources(pluginSourceSyncService.syncedSourceURLs))
                pluginSourceSyncService.dismissPrompt()
            }
            Button("取消", role: .cancel) {
                pluginSourceSyncService.dismissPrompt()
            }
        } message: {
            Text("iCloud 中保存了订阅源。查看其中的插件，选择需要安装的项目。")
        }
        .sheet(item: $installation.presentation) { presentation in
            NavigationStack {
                PluginManagementView(entry: presentation.entry, isPresentedModally: true)
            }
            .id(presentation.id)
            .environment(pluginAvailability)
            .environment(pluginSourceManager)
            .environment(pluginInstallation)
            .environment(consentService)
        }
        .onOpenURL { url in
            if url.isFileURL, url.pathExtension.lowercased() == PlatformAppearanceThemeArchive.fileExtension,
               pluginAvailability.hasAvailablePlugins {
                themeFlow.open(url)
                return
            }
            guard let link = AngelLiveDeepLink.parse(url) else { return }
            handleDeepLink(link)
        }
        // 插件状态变化时刷新平台列表
        .onChange(of: pluginAvailability.installedPluginIds) { oldIds, newIds in
            platformViewModel.refreshPlatforms(installedPluginIds: newIds)
            updateHomeRecommendationAvailability()
            // 从无插件变为有插件时，主动触发收藏同步
            if oldIds.isEmpty && !newIds.isEmpty {
                Task {
                    await favoriteViewModel.syncWithActor()
                }
            }
            if newIds.isEmpty, selectedTab == .search {
                selectedTab = .home
            }
        }
        // 原地升级不会改变 pluginId 列表。以目录修订号重建平台元数据和
        // homeFeed 能力，避免长按 Tab 菜单继续使用更新前的能力快照。
        // 播放列表增删改(含 iCloud 同步带来的变更)后重建平台目录。
        .onReceive(NotificationCenter.default.publisher(for: .playlistInstancesDidChange)) { _ in
            Task { @MainActor in await pluginAvailability.checkAvailability() }
        }
        .onChange(of: pluginAvailability.catalogRevision) { _, _ in
            let catalogChanged = favoriteViewModel.updateFavoriteRefreshCatalog(SandboxPluginCatalog.installedPluginMap())
            if catalogChanged, pluginAvailability.hasAvailablePlugins {
                Task { await favoriteViewModel.syncWithActor() }
            }
            platformViewModel.refreshPlatforms(
                installedPluginIds: pluginAvailability.installedPluginIds
            )
            updateHomeRecommendationAvailability()
        }
        .onChange(of: pluginAvailability.isChecking) { _, isChecking in
            if !isChecking {
                updateHomeRecommendationAvailability()
            }
        }
        .fullUINavigationStyle(enabled: pluginAvailability.hasAvailablePlugins)
        .onChange(of: platformViewModel.platformInfo) { _, newPlatforms in
            // Tab 选择只保存稳定的 pluginId；标题或图标更新不应改变身份。
            // 仅在插件被移除后回退，避免 selection 指向已不存在的 Tab。
            if case .platform(let pluginId) = selectedTab,
               !newPlatforms.contains(where: { $0.pluginId == pluginId }) {
                selectedTab = .home
            }

            if !selectedHomePluginId.isEmpty,
               !newPlatforms.contains(where: {
                   $0.pluginId == selectedHomePluginId
                       && PlatformCapability.supports(.homeFeed, for: $0.liveType)
               }) {
                selectedHomePluginId = ""
            }
        }
    }

    // MARK: - Deep Link Handling

    @MainActor
    private func handleDeepLink(_ link: AngelLiveDeepLink) {
        switch link {
        case .installSource(let input):
            openPluginInstallation(.sourceInput(input))
        }
    }

    @MainActor
    private func openPluginInstallation(_ entry: PluginInstallationEntry) {
        guard !welcomeManager.showWelcome else {
            pendingPluginInstallationEntry = entry
            return
        }
        guard !pluginInstallation.isPreparing, !pluginInstallation.isInstalling,
              !pluginSourceManager.isManagementBusy else {
            presentToast(ToastValue(
                icon: FullUIKubaiLineTemplateImages.shared.image(
                    .info, size: 18, canvasSide: 20, strokeWidth: 2.2, displayScale: platformDisplayScale
                ),
                message: "正在处理插件，请完成后再打开安装入口"
            ))
            return
        }
        pluginInstallation.presentation = PluginInstallationPresentation(entry: entry)
    }

    @MainActor
    private func updateHomeRecommendationAvailability() {
        guard pluginAvailability.hasAvailablePlugins else {
            homeRecommendationAvailability = .unavailable
            if AppConstants.Device.isIPad, selectedTab == .home {
                selectedTab = .favorites
            }
            return
        }
        guard pluginAvailability.hasCheckedAvailability else {
            homeRecommendationAvailability = .unconfirmed
            return
        }

        let supportsRecommendations = SandboxPluginCatalog
            .availablePlatforms(installedPluginIds: pluginAvailability.installedPluginIds)
            .contains { platform in
                PlatformCapability.supports(.homeFeed, for: platform.liveType)
            }

        homeRecommendationAvailability = supportsRecommendations ? .available : .unavailable
        if AppConstants.Device.isIPad,
           homeRecommendationAvailability.shouldFallBackToFavorites(isHomeSelected: selectedTab == .home) {
            selectedTab = .favorites
        }
    }

    @MainActor
    private func selectRecommendations() {
        guard recommendationsAvailableForMenu else { return }
        selectedHomePluginId = ""
        homePagePreference = .recommendations
        selectedTab = .home
    }

    @MainActor
    private func selectFavorites() {
        homePagePreference = .favorites
        selectedTab = AppConstants.Device.isIPad ? .favorites : .home
    }

    @MainActor
    private func selectPlatform(_ option: HomePlatformOption) {
        selectedHomePluginId = option.pluginId
        homePagePreference = .recommendations
        selectedTab = .home
    }

    // MARK: - 云端订阅源入口

    private func presentCloudPluginPromptIfNeeded() {
        if !welcomeManager.showWelcome, let entry = pendingPluginInstallationEntry {
            pendingPluginInstallationEntry = nil
            openPluginInstallation(entry)
            return
        }
        guard !welcomeManager.showWelcome,
              !pluginAvailability.hasAvailablePlugins,
              pluginSourceSyncService.hasSyncedSources,
              pluginInstallation.presentation == nil else { return }
        showPluginSyncPrompt = true
    }

    // MARK: - iPad TabView (iOS 18+)

    @available(iOS 18.0, *)
    private var iPadTabView: some View {
        let appearanceRequest = pluginAvailability.hasAvailablePlugins
            ? platformSidebarIcons.request(platforms: platformViewModel.platformInfo,
                                           catalogRevision: pluginAvailability.catalogRevision, dark: platformColorScheme == .dark)
            : nil
        return TabView(selection: tabSelection) {
            if shouldShowIPadHomeTab {
                Tab(value: TabSelection.home) {
                    HomeView(usesPersistedPlatformSelection: false)
                        .apiCredentialContentIdentity()
                        .fullUITabBarSelection(tab: .home, selection: tabSelection)
                } label: {
                    fullUITabLabel(Text("首页"), icon: .home, for: .home)
                }
            }

            Tab(value: TabSelection.favorites) {
                AdaptiveFavoriteView()
                    .fullUITabBarSelection(tab: .favorites, selection: tabSelection)
            } label: {
                fullUITabLabel(Text("收藏"), icon: .favorites(favoriteTabSyncStatus), for: .favorites)
            }

            TabSection(platformSectionTitle) {
                Tab(value: TabSelection.allPlatforms) {
                    AdaptivePlatformView()
                        .fullUITabBarSelection(tab: .allPlatforms, selection: tabSelection)
                } label: {
                    fullUITabLabel(Text("全部配置"), icon: .allPlatforms, for: .allPlatforms)
                }

                if pluginAvailability.hasAvailablePlugins {
                    ForEach(PlatformAppearanceStore.shared.orderedPlatforms(platformViewModel.platformInfo), id: \.pluginId) { platform in
                        Tab(value: TabSelection.platform(platform.pluginId)) {
                            PlatformDetailTabContainer(platform: platform)
                                .apiCredentialContentIdentity(pluginId: platform.pluginId)
                                .fullUITabBarSelection(
                                    tab: .platform(platform.pluginId),
                                    selection: tabSelection
                                )
                        } label: {
                            Label {
                                Text(platform.title)
                            } icon: {
                                platformSidebarIcons.image(for: platform, side: 25, displayScale: platformDisplayScale)
                            }
                        }
                    }
                }
            }

            if pluginAvailability.hasAvailablePlugins {
                // iOS 26+ 支持 search role，iOS 18 需要普通 Tab
                if #available(iOS 26.0, *) {
                    Tab(value: TabSelection.search, role: .search) {
                        AdaptiveSearchView()
                            .fullUITabBarSelection(tab: .search, selection: tabSelection)
                    } label: {
                        fullUITabLabel(Text("搜索"), icon: .search, for: .search)
                    }
                } else {
                    Tab(value: TabSelection.search) {
                        AdaptiveSearchView()
                            .fullUITabBarSelection(tab: .search, selection: tabSelection)
                    } label: {
                        fullUITabLabel(Text("搜索"), icon: .search, for: .search)
                    }
                }
            }

            settingsTab
        }
        .tabViewStyle(.sidebarAdaptable)
        .task(id: appearanceRequest) {
            if let appearanceRequest {
                await platformSidebarIcons.load(appearanceRequest, side: 25, displayScale: platformDisplayScale)
            }
        }
    }

    // MARK: - iPhone TabView (iOS 18+)

    @available(iOS 26.0, *)
    private var iPhoneSearchTabRole: TabRole {
        if #available(iOS 27.0, *) {
            // Keep the FullUI search destination separate from the main tab group.
            return .prominent
        }
        return .search
    }

    @available(iOS 18.0, *)
    private var iPhoneTabView: some View {
        if #available(iOS 26.0, *) {
            return TabView(selection: tabSelection) {
                iPhoneTabs
            }
            .tabViewStyle(.sidebarAdaptable)
            .tabBarMinimizeBehavior(.onScrollDown)
        } else {
            return TabView(selection: tabSelection) {
                iPhoneTabs
            }
        }
    }

    @available(iOS 18.0, *)
    @TabContentBuilder<TabSelection>
    private var iPhoneTabs: some TabContent<TabSelection> {
        if pluginAvailability.hasAvailablePlugins {
            Tab(value: TabSelection.home) {
                preferredHomePage
                    .fullUITabBarSelection(tab: .home, selection: tabSelection)
            } label: {
                iPhoneHomeTabLabel
            }

            Tab(value: TabSelection.allPlatforms) {
                AdaptivePlatformView()
                    .fullUITabBarSelection(tab: .allPlatforms, selection: tabSelection)
            } label: {
                fullUITabLabel(Text("配置"), icon: .allPlatforms, for: .allPlatforms)
            }

            if #available(iOS 26.0, *) {
                Tab(value: TabSelection.search, role: iPhoneSearchTabRole) {
                    AdaptiveSearchView()
                        .fullUITabBarSelection(tab: .search, selection: tabSelection)
                } label: {
                    fullUITabLabel(Text("搜索"), icon: .search, for: .search)
                }
            } else {
                Tab(value: TabSelection.search) {
                    AdaptiveSearchView()
                        .fullUITabBarSelection(tab: .search, selection: tabSelection)
                } label: {
                    fullUITabLabel(Text("搜索"), icon: .search, for: .search)
                }
            }
        } else {
            Tab(value: TabSelection.home) {
                preferredHomePage
                    .fullUITabBarSelection(tab: .home, selection: tabSelection)
            } label: {
                fullUITabLabel(Text("收藏"), icon: .bookmark, for: .home)
            }

            Tab(value: TabSelection.allPlatforms) {
                AdaptivePlatformView()
                    .fullUITabBarSelection(tab: .allPlatforms, selection: tabSelection)
            } label: {
                fullUITabLabel(Text("配置"), icon: .allPlatforms, for: .allPlatforms)
            }
        }

        settingsTab
    }

    @available(iOS 18.0, *)
    @TabContentBuilder<TabSelection>
    private var settingsTab: some TabContent<TabSelection> {
        Tab(value: TabSelection.settings) {
            SettingView()
                .fullUITabBarSelection(tab: .settings, selection: tabSelection)
        } label: {
            fullUITabLabel(Text("设置"), icon: .settings, for: .settings)
        }
    }

    // MARK: - iOS 17 兼容版本

    // iPad iOS 17 TabView
    private var iOS17iPadTabView: some View {
        TabView(selection: tabSelection) {
            if shouldShowIPadHomeTab {
                HomeView(usesPersistedPlatformSelection: false)
                    .apiCredentialContentIdentity()
                    .tabItem {
                        fullUITabLabel(Text("首页"), icon: .home, for: .home)
                    }
                    .tag(TabSelection.home)
            }

            AdaptiveFavoriteView()
                .tabItem {
                    fullUITabLabel(Text("收藏"), icon: .favorites(favoriteTabSyncStatus), for: .favorites)
                }
                .tag(TabSelection.favorites)

            AdaptivePlatformView()
                .tabItem {
                    iOS17PlatformTabLabel
                }
                .tag(TabSelection.allPlatforms)

            if pluginAvailability.hasAvailablePlugins {
                AdaptiveSearchView()
                    .tabItem {
                        fullUITabLabel(Text("搜索"), icon: .search, for: .search)
                    }
                    .tag(TabSelection.search)
            }

            SettingView()
                .tabItem {
                    iOS17SettingsTabLabel
                }
                .tag(TabSelection.settings)
        }
    }

    // iPhone iOS 17 TabView
    private var iOS17iPhoneTabView: some View {
        TabView(selection: tabSelection) {
            if pluginAvailability.hasAvailablePlugins {
                preferredHomePage
                    .tabItem {
                        iPhoneHomeTabLabel
                    }
                    .tag(TabSelection.home)
            } else {
                preferredHomePage
                    .tabItem {
                        fullUITabLabel(Text("收藏"), icon: .bookmark, for: .home)
                    }
                    .tag(TabSelection.home)
            }

            AdaptivePlatformView()
                .tabItem {
                    iOS17PlatformTabLabel
                }
                .tag(TabSelection.allPlatforms)

            if pluginAvailability.hasAvailablePlugins {
                AdaptiveSearchView()
                    .tabItem {
                        fullUITabLabel(Text("搜索"), icon: .search, for: .search)
                    }
                    .tag(TabSelection.search)
            }

            SettingView()
                .tabItem {
                    iOS17SettingsTabLabel
                }
                .tag(TabSelection.settings)
        }
    }

    private var iOS17PlatformTabLabel: Label<Text, SwiftUI.Image> {
        fullUITabLabel(Text("配置"), icon: .allPlatforms, for: .allPlatforms)
    }

    private var iOS17SettingsTabLabel: Label<Text, SwiftUI.Image> {
        fullUITabLabel(Text("设置"), icon: .settings, for: .settings)
    }

}

private struct PlatformDetailTabContainer: View {
    let platform: Platformdescription

    var body: some View {
        NavigationStack {
            PlatformDetailViewControllerWrapper(platform: platform)
                .navigationBarTitleDisplayMode(.inline)
                .navigationTitle(platform.title)
                .fullUITabBarVisibilityRoot()
        }
    }
}

#Preview {
    ContentView()
        .environment(PluginAvailabilityService())
        .environment(AppFavoriteModel())
        .environment(HistoryModel())
        .environment(WelcomeManager())
        .environment(PlayerCoordinatorManager())
}
