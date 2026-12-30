//
//  ContentView.swift
//  AngelLive
//
//  Created by pangchong on 10/17/25.
//

import SwiftUI
import Combine
import AngelLiveCore
import AngelLiveDiagnosticsUI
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

    @available(iOS 26.0, *)
    @MainActor static var searchRole: TabRole {
        if #available(iOS 27.0, *), !AppConstants.Device.isIPad {
            // Keep the search destination separate from the main tab group.
            return .prominent
        }
        return .search
    }
}

extension EnvironmentValues {
    @Entry var applicationCapabilities = ApplicationCapabilities(
        hasInstalledPlugins: false, hasPlaylists: false, hasDirectStreams: false, hasHomeFeed: false
    )

    fileprivate var hasVerticalToolbar: Bool {
        if #available(iOS 27.1, *) {
            return toolbarVerticalEdge != nil
        }
        return false
    }
}

struct ContentView: View {
    @Binding private var launchURL: URL?
    @State private var homePlatformOptions: [HomePlatformOption] = []

    init(launchURL: Binding<URL?> = .constant(nil)) {
        _launchURL = launchURL
    }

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

    // 原生来源独立于插件安装目录。
    @State private var hasDirectStreams = !StreamBookmarkService.shared.currentBookmarksSnapshot().isEmpty
    @State private var hasPlaylists = !PlaylistInstanceStore.shared.all().isEmpty
    @State private var nativeSourceRevision: UInt = 0
    @State private var pluginSourceManager = PluginSourceManager()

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
    @State private var searchCatalog = IOSRoomSearchCatalog()

    // 触觉反馈生成器
    private let hapticFeedback = UISelectionFeedbackGenerator()

    private var capabilities: ApplicationCapabilities {
        ApplicationCapabilities(
            hasInstalledPlugins: pluginAvailability.hasAvailablePlugins,
            hasPlaylists: hasPlaylists,
            hasDirectStreams: hasDirectStreams,
            hasHomeFeed: homeRecommendationAvailability == .available
        )
    }

    private var showsHomeTab: Bool {
        homeRecommendationAvailability.showsHomeTab(hasAvailablePlugins: capabilities.hasInstalledPlugins)
    }

    /// iPhone 首栏在推荐与收藏间切换，iPad 则始终保留独立的收藏栏。
    private var resolvedTab: TabSelection {
        let fallback: TabSelection = AppConstants.Device.isIPad ? .favorites : .home
        switch selectedTab {
        case .home where !showsHomeTab, .search where !capabilities.supportsSearch:
            return fallback
        case .platform(let id) where !platformViewModel.platformInfo.contains(where: { $0.pluginId == id }):
            return fallback
        default:
            return selectedTab
        }
    }

    private var tabSelection: Binding<TabSelection> {
        #if DEBUG
        // The isolated chat fixture supplies only the favorites tab's dependencies.
        if PosterDemoPage.current == .portraitLiveChat { return .constant(resolvedTab) }
        #endif
        return Binding(get: { resolvedTab }, set: { selectedTab = $0 })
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

    /// 不覆盖持久化偏好，以便以后安装支持推荐页的插件后恢复用户原选择。
    private var effectiveHomePagePreference: HomePagePreference {
        showsHomeTab ? homePagePreference : .favorites
    }

    private var iPhoneHomeTabLabel: Label<Text, SwiftUI.Image> {
        let showsFavorites = effectiveHomePagePreference == .favorites
        return tabLabel(
            showsFavorites ? Text("收藏") : Text("首页"),
            icon: showsFavorites ? .favorites(favoriteTabSyncStatus) : .home,
            for: .home
        )
    }

    private func tabLabel(
        _ title: Text,
        icon: TabBarIconKind,
        for tab: TabSelection
    ) -> Label<Text, SwiftUI.Image> {
        Label {
            title
        } icon: {
            TabBarKubaiIcons.shared.image(
                for: icon,
                isSelected: tabSelection.wrappedValue == tab,
                colorScheme: platformColorScheme,
                displayScale: platformDisplayScale,
                isIPad: AppConstants.Device.isIPad
            )
        }
    }

    @ViewBuilder
    private var preferredHomePage: some View {
        switch effectiveHomePagePreference {
        case .recommendations:
            HomeView()
                .apiCredentialContentIdentity()
        case .favorites:
            FavoriteView()
        }
    }

    @ViewBuilder
    private var iPhoneTabBarAccessories: some View {
        if capabilities.hasHomeFeed && showsHomeTab {
            HomeTabContextMenuInstaller(
                options: homePlatformOptions,
                catalogRevision: pluginAvailability.catalogRevision,
                recommendationsAvailable: true,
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
        #if DEBUG
        if PosterDemoPage.current == .portraitLiveChat {
            // Keep the tab dependencies while skipping production launch and sync tasks.
            tabs
                .environment(platformViewModel)
                .environment(pluginSourceManager)
                .environment(pluginInstallation)
                .environment(consentService)
                .environment(StreamBookmarkService.shared)
                .environment(\.applicationCapabilities, capabilities)
        } else {
            application
        }
        #else
        application
        #endif
    }

    private var tabs: some View {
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
                iOS17TabView
                    .background {
                        if !AppConstants.Device.isIPad {
                            iPhoneTabBarAccessories
                        }
                    }
            }
        }
    }

    private var application: some View {
        @Bindable var manager = welcomeManager
        @Bindable var installation = pluginInstallation
        let themeIdiom: PlatformDeviceIdiom = horizontalSizeClass == .regular ? .pad : .phone

        return tabs
        .appWindowContext()
        .environment(pluginAvailability)
        .platformAPICredentialLifecycle(enabled: capabilities.supportsPluginAPICredentials)
        .roomTitleTranslationHost()
        .supportDiagnosticsHost(enabled: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { width in
            if themeGridWidth != width { themeGridWidth = width }
        }
        .platformAppearanceThemes(
            themeFlow, platforms: platformViewModel.platformInfo, idiom: themeIdiom,
            defaultBackground: .shared("platform-bg"), catalogRevision: pluginAvailability.catalogRevision,
            referenceGridWidth: themeGridWidth, gridSpacing: AppConstants.Spacing.lg,
            gridPadding: themeIdiom == .pad ? AppConstants.Spacing.xl : AppConstants.Spacing.lg,
            bottomOverlayPadding: themeOverlayBottomPadding
        )
        .environment(pluginSourceManager)
        .environment(pluginInstallation)
        .environment(consentService)
        .environment(platformViewModel)
        .environment(favoriteViewModel)
        .environment(searchViewModel)
        .onChange(of: resolvedTab, initial: true) { oldValue, newValue in
            if selectedTab != newValue { selectedTab = newValue }
            guard oldValue != newValue else { return }
            hapticFeedback.selectionChanged()
            switch newValue {
            case .home:
                let opensFavorites = !AppConstants.Device.isIPad && effectiveHomePagePreference == .favorites
                SupportDiagnosticsService.shared.recordAction(opensFavorites ? .openedFavorites : .openedHome)
            case .favorites:
                SupportDiagnosticsService.shared.recordAction(.openedFavorites)
            case .allPlatforms:
                SupportDiagnosticsService.shared.recordAction(.openedPlatform)
            case .platform(let pluginID):
                var context = ["pluginID": pluginID, "entryPoint": "tab"]
                if pluginAvailability.isPluginInstalled(for: pluginID) {
                    context["platform"] = platformViewModel.platformInfo.first { $0.pluginId == pluginID }?.title
                }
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
            WelcomeView(usesResizableLayout: true) {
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
            if let url = launchURL {
                launchURL = nil
                openURL(url)
            }
            await pluginAvailability.checkAvailability()

            // 无本地插件时，检查 CloudKit 是否有已保存的插件源
            if capabilities.supportsCloudPluginRestorePrompt {
                await pluginSourceSyncService.checkCloudForSources()
                guard !Task.isCancelled else { return }
                presentCloudPluginPromptIfNeeded()
            }
        }
        .task(id: pluginAvailability.hasCheckedAvailability, priority: .utility) {
            guard capabilities.supportsPluginSilentUpdates else { return }
            await PluginSilentStartupUpdater.run(
                availability: pluginAvailability,
                manager: pluginSourceManager,
                onStart: { count in
                    presentToast(ToastValue(
                        icon: KubaiMenuTemplateImages.shared.image(
                            .rotateCw, size: 18, canvasSide: 20, strokeWidth: 2.2, displayScale: platformDisplayScale
                        ),
                        message: "有 \(count) 个插件需要更新，正在更新..."
                    ))
                },
                onSuccess: { count in
                    presentToast(ToastValue(
                        icon: KubaiMenuTemplateImages.shared.image(
                            .circleCheck, size: 18, canvasSide: 20, strokeWidth: 2.2, displayScale: platformDisplayScale
                        ),
                        message: "\(count) 个插件已更新完成"
                    ))
                }
            )
        }
        .onChange(of: capabilities.supportsCloudPluginRestorePrompt) { _, canRestore in
            if !canRestore { showPluginSyncPrompt = false }
        }
        .alert("发现 iCloud 订阅源", isPresented: $showPluginSyncPrompt) {
            Button("查看插件") {
                guard capabilities.supportsCloudPluginRestorePrompt else { return }
                openPluginInstallation(.cloudSources(pluginSourceSyncService.syncedSourceURLs))
                pluginSourceSyncService.dismissPrompt()
            }
            Button("取消", role: .cancel) {
                pluginSourceSyncService.dismissPrompt()
            }
        } message: {
            Text("iCloud 中保存了订阅源。查看其中的插件，选择需要安装的项目。")
        }
        .pluginInstallationSheet(
            presentation: $installation.presentation, availability: pluginAvailability,
            manager: pluginSourceManager, installation: pluginInstallation, consent: consentService
        )
        .onOpenURL(perform: openURL)
        .onReceive(
            NotificationCenter.default.publisher(for: .directStreamsDidChange)
                .merge(with: NotificationCenter.default.publisher(for: .playlistInstancesDidChange))
                .receive(on: RunLoop.main)
        ) { notification in
            if notification.name == .directStreamsDidChange {
                // 起播只更新书签时间，只有第一条添加和最后一条删除会改变平台目录。
                let available = !StreamBookmarkService.shared.currentBookmarksSnapshot().isEmpty
                guard hasDirectStreams != available else { return }
                hasDirectStreams = available
            } else {
                hasPlaylists = !PlaylistInstanceStore.shared.all().isEmpty
            }
            nativeSourceRevision &+= 1
        }
        .task(id: catalogRevision) { await refreshCatalog() }
        .environment(StreamBookmarkService.shared)
        .environment(\.applicationCapabilities, capabilities)
        .appNavigationStyle()
    }

    private struct CatalogRevision: Equatable {
        let plugins: UInt
        let nativeSources: UInt
    }

    private var catalogRevision: CatalogRevision {
        CatalogRevision(plugins: pluginAvailability.catalogRevision, nativeSources: nativeSourceRevision)
    }

    private func refreshCatalog() async {
        guard pluginAvailability.hasCheckedAvailability else { return }
        let revision = catalogRevision
        let snapshot = await Self.readCatalog(installedIDs: pluginAvailability.installedPluginIds)
        guard !Task.isCancelled, revision == catalogRevision else { return }

        // 目录未变时保留现有页面和播放转场。
        if platformViewModel.platformInfo != snapshot.platforms {
            platformViewModel.platformInfo = snapshot.platforms
        }
        if searchCatalog != snapshot.search { searchCatalog = snapshot.search }
        if homePlatformOptions != snapshot.options { homePlatformOptions = snapshot.options }
        homeRecommendationAvailability = snapshot.options.isEmpty ? .unavailable : .available
        if !selectedHomePluginId.isEmpty,
           !snapshot.options.contains(where: { $0.pluginId == selectedHomePluginId }) {
            selectedHomePluginId = ""
        }
        if favoriteViewModel.updateFavoriteRefreshCatalog(snapshot.plugins),
           favoriteViewModel.shouldSync(reason: .catalogChanged) {
            await favoriteViewModel.syncWithActor(reason: .catalogChanged)
        }
    }

    private nonisolated struct CatalogSnapshot {
        let plugins: [String: SandboxPluginMetadata]
        let platforms: [Platformdescription]
        let options: [HomePlatformOption]
        let search: IOSRoomSearchCatalog
    }

    @concurrent
    nonisolated private static func readCatalog(installedIDs: [String]) async -> sending CatalogSnapshot {
        let plugins = SandboxPluginCatalog.installedPluginMap()
        let catalog = PlatformViewModel()
        catalog.refreshPlatforms(installedPluginIds: installedIDs)
        let options = catalog.platformInfo.compactMap { platform -> HomePlatformOption? in
            guard PlatformCapability.supports(.homeFeed, for: platform.liveType) else { return nil }
            return HomePlatformOption(pluginId: platform.pluginId, displayName: platform.title, liveType: platform.liveType)
        }
        return CatalogSnapshot(
            plugins: plugins, platforms: catalog.platformInfo, options: options,
            search: IOSRoomSearchCatalog(platforms: SandboxPluginCatalog.availablePlatforms(installedPluginIds: installedIDs))
        )
    }

    // MARK: - Deep Link Handling

    private func openURL(_ url: URL) {
        if url.isFileURL, url.pathExtension.lowercased() == PlatformAppearanceThemeArchive.fileExtension {
            themeFlow.open(url)
            return
        }
        guard let link = AngelLiveDeepLink.parse(url) else { return }
        handleDeepLink(link)
    }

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
                icon: KubaiMenuTemplateImages.shared.image(
                    .info, size: 18, canvasSide: 20, strokeWidth: 2.2, displayScale: platformDisplayScale
                ),
                message: "正在处理插件，请完成后再打开安装入口"
            ))
            return
        }
        pluginInstallation.presentation = PluginInstallationPresentation(entry: entry)
    }

    @MainActor
    private func selectRecommendations() {
        guard showsHomeTab else { return }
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
              capabilities.supportsCloudPluginRestorePrompt,
              pluginSourceSyncService.hasSyncedSources,
              pluginInstallation.presentation == nil else { return }
        showPluginSyncPrompt = true
    }

    // MARK: - iPad TabView (iOS 18+)

    @available(iOS 18.0, *)
    private var iPadTabView: some View {
        let appearanceRequest = platformSidebarIcons.request(
            platforms: platformViewModel.platformInfo,
            catalogRevision: pluginAvailability.catalogRevision,
            dark: platformColorScheme == .dark
        )
        return TabView(selection: tabSelection) {
            if showsHomeTab {
                Tab(value: TabSelection.home) {
                    HomeView(usesPersistedPlatformSelection: false)
                        .apiCredentialContentIdentity()
                        .tabBarSelection(tab: .home, selection: tabSelection)
                } label: {
                    tabLabel(Text("首页"), icon: .home, for: .home)
                }
            }

            Tab(value: TabSelection.favorites) {
                FavoriteView()
                    .tabBarSelection(tab: .favorites, selection: tabSelection)
            } label: {
                tabLabel(Text("收藏"), icon: .favorites(favoriteTabSyncStatus), for: .favorites)
            }

            TabSection(platformSectionTitle) {
                Tab(value: TabSelection.allPlatforms) {
                    PlatformView()
                        .tabBarSelection(tab: .allPlatforms, selection: tabSelection)
                } label: {
                    tabLabel(Text("全部配置"), icon: .allPlatforms, for: .allPlatforms)
                }

                ForEach(PlatformAppearanceStore.shared.orderedPlatforms(platformViewModel.platformInfo), id: \.pluginId) { platform in
                    Tab(value: TabSelection.platform(platform.pluginId)) {
                        PlatformDetailTabContainer(platform: platform)
                            .apiCredentialContentIdentity(pluginId: platform.pluginId)
                            .tabBarSelection(
                                tab: .platform(platform.pluginId),
                                selection: tabSelection
                            )
                    } label: {
                        Label {
                            Text(platform.title)
                        } icon: {
                            platformTabIcon(for: platform)
                        }
                    }
                }
            }

            searchTab
            settingsTab
        }
        .tabViewStyle(.sidebarAdaptable)
        .task(id: appearanceRequest) {
            await platformSidebarIcons.load(appearanceRequest, side: 25, displayScale: platformDisplayScale)
        }
    }

    private func platformTabIcon(for platform: Platformdescription) -> SwiftUI.Image {
        if DirectStreamPlatformIdentity.isDirectStream(platform.liveType),
           PlatformAppearanceStore.shared.logoMode(for: platform.pluginId) == .auto {
            return Image(systemName: PlatformIconProvider.directStreamSymbol)
        }
        return platformSidebarIcons.image(for: platform, side: 25, displayScale: platformDisplayScale)
    }

    // MARK: - iPhone TabView (iOS 18+)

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
        Tab(value: TabSelection.home) {
            preferredHomePage
                .tabBarSelection(tab: .home, selection: tabSelection)
        } label: {
            iPhoneHomeTabLabel
        }

        Tab(value: TabSelection.allPlatforms) {
            PlatformView()
                .tabBarSelection(tab: .allPlatforms, selection: tabSelection)
        } label: {
            tabLabel(Text("配置"), icon: .allPlatforms, for: .allPlatforms)
        }

        searchTab
        settingsTab
    }

    private var searchPage: some View {
        SearchView(catalog: searchCatalog)
            .apiCredentialContentIdentity()
            .tabBarSelection(tab: .search, selection: tabSelection)
    }

    @available(iOS 18.0, *)
    @TabContentBuilder<TabSelection>
    private var searchTab: some TabContent<TabSelection> {
        if capabilities.supportsSearch {
            if #available(iOS 26.0, *) {
                Tab(value: TabSelection.search, role: TabSelection.searchRole) {
                    searchPage
                } label: {
                    tabLabel(Text("搜索"), icon: .search, for: .search)
                }
            } else {
                Tab(value: TabSelection.search) {
                    searchPage
                } label: {
                    tabLabel(Text("搜索"), icon: .search, for: .search)
                }
            }
        }
    }

    @available(iOS 18.0, *)
    @TabContentBuilder<TabSelection>
    private var settingsTab: some TabContent<TabSelection> {
        Tab(value: TabSelection.settings) {
            SettingView()
                .tabBarSelection(tab: .settings, selection: tabSelection)
        } label: {
            tabLabel(Text("设置"), icon: .settings, for: .settings)
        }
    }

    // MARK: - iOS 17 兼容版本

    private var iOS17TabView: some View {
        TabView(selection: tabSelection) {
            if AppConstants.Device.isIPad {
                if showsHomeTab {
                    HomeView(usesPersistedPlatformSelection: false)
                        .apiCredentialContentIdentity()
                        .tabItem {
                            tabLabel(Text("首页"), icon: .home, for: .home)
                        }
                        .tag(TabSelection.home)
                }

                FavoriteView()
                    .tabItem {
                        tabLabel(Text("收藏"), icon: .favorites(favoriteTabSyncStatus), for: .favorites)
                    }
                    .tag(TabSelection.favorites)
            } else {
                preferredHomePage
                    .tabItem { iPhoneHomeTabLabel }
                    .tag(TabSelection.home)
            }

            PlatformView()
                .tabItem {
                    tabLabel(Text("配置"), icon: .allPlatforms, for: .allPlatforms)
                }
                .tag(TabSelection.allPlatforms)

            if capabilities.supportsSearch {
                searchPage
                    .tabItem {
                        tabLabel(Text("搜索"), icon: .search, for: .search)
                    }
                    .tag(TabSelection.search)
            }

            SettingView()
                .tabItem {
                    tabLabel(Text("设置"), icon: .settings, for: .settings)
                }
                .tag(TabSelection.settings)
        }
    }

}

private struct PlatformDetailTabContainer: View {
    let platform: Platformdescription

    var body: some View {
        NavigationStack {
            PlatformDetailViewControllerWrapper(platform: platform)
                .navigationBarTitleDisplayMode(.inline)
                .navigationTitle(platform.title)
                .tabBarVisibilityRoot()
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
