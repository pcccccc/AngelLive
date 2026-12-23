//
//  ContentView.swift
//  AngelLiveMacOS
//
//  Created by pc on 10/17/25.
//  Supported by AI助手Claude
//

import SwiftUI
import AppKit
import AngelLiveCore
import AngelLiveDiagnosticsUI
import SharedAssets


extension EnvironmentValues {
    @Entry var applicationCapabilities = ApplicationCapabilities(
        hasInstalledPlugins: false, hasPlaylists: false, hasDirectStreams: false, hasHomeFeed: false
    )
}

/// 主窗口和播放窗口保持独立，避免自动标签合并。
struct WindowTabbingPolicyView: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowProbe {
        WindowProbe()
    }

    func updateNSView(_ nsView: WindowProbe, context: Context) {
        nsView.configure(nsView.window)
    }

    static func dismantleNSView(_ nsView: WindowProbe, coordinator: ()) {
        nsView.restoreTabbingMode()
    }

    final class WindowProbe: NSView {
        private weak var configuredWindow: NSWindow?
        private var originalTabbingMode: NSWindow.TabbingMode?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            // 在挂载窗口时同步设置，避免等到 onAppear 后窗口已参与自动标签合并。
            configure(newWindow)
            super.viewWillMove(toWindow: newWindow)
        }

        func configure(_ window: NSWindow?) {
            if configuredWindow !== window {
                restoreTabbingMode()
            }
            guard let window else { return }
            if configuredWindow !== window {
                configuredWindow = window
                originalTabbingMode = window.tabbingMode
            }
            window.tabbingMode = .disallowed
        }

        func restoreTabbingMode() {
            if let configuredWindow, let originalTabbingMode {
                configuredWindow.tabbingMode = originalTabbingMode
            }
            configuredWindow = nil
            originalTabbingMode = nil
        }
    }
}

// 定义 Tab 选择类型
enum TabSelection: Hashable {
    case home
    case favorite
    case allPlatforms
    case platform(String)
    case history
    case settings
    case search
}

// 平台错误页「去登录」→ 跳转到设置 Tab 的通知（与 iOS 端同名同语义）
extension Notification.Name {
    static let switchToSettings = Notification.Name("switchToSettings")
}

enum MacHomePagePreference {
    static let showRecommendationsKey = "AngelLiveMacOS.Setting.ShowHomeRecommendation"
}

struct ContentView: View {
    private struct PlatformDetailIdentity: Hashable {
        let platform: Platformdescription
        let playlistUpdatedAt: Date?
    }

    @State private var selectedTab: TabSelection?
    @State private var nativeCatalogRevision: UInt = 0
    @State private var playlistUpdates: [String: Date] = [:]
    @State private var catalogHomeAvailability = HomeStartupTabPolicy.Availability.unconfirmed
    // 首次启动管理器
    @Environment(WelcomeManager.self) private var welcomeManager
    // 从环境获取全局 ViewModels
    @Environment(AppFavoriteModel.self) private var favoriteViewModel
    @Environment(ToastManager.self) private var toastManager
    @State private var fullscreenPlayerManager = FullscreenPlayerManager()
    @State private var mainWindow: NSWindow?
    @Environment(HistoryModel.self) private var historyModel
    @Environment(StreamBookmarkService.self) private var bookmarkService
    // 来源与安装服务
    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @State private var pluginSourceManager = PluginSourceManager()
    // CloudKit 插件源同步
    @State private var pluginSourceSyncService = PluginSourceSyncService()
    @State private var showPluginSyncPrompt = false
    // 插件订阅 / 安装确认请求器
    @State private var consentService = PluginInstallConsentService()
    // 创建局部 ViewModels
    @State private var platformViewModel = PlatformViewModel()
    @State private var platformSidebarIcons = PlatformAppearanceSidebarIcons()
    @State private var themeFlow = PlatformAppearanceThemeFlow()
    @State private var themeGridMeasurement = MacAppearanceGridMeasurement()
    @State private var presentedThemeGridWidth: CGFloat = 0
    @Environment(\.colorScheme) private var platformColorScheme
    @Environment(\.displayScale) private var platformDisplayScale
    @State private var searchViewModel = SearchViewModel()

    private var capabilities: ApplicationCapabilities {
        let playlists = PlaylistInstanceStore.shared.all()
        let bookmarks = bookmarkService.bookmarks
        let homeRecommendationAvailability = pluginAvailability.hasAvailablePlugins ? catalogHomeAvailability : .unavailable
        return ApplicationCapabilities(
            hasInstalledPlugins: pluginAvailability.hasAvailablePlugins,
            hasPlaylists: !playlists.isEmpty,
            hasDirectStreams: !bookmarks.isEmpty,
            hasHomeFeed: homeRecommendationAvailability == .available
        )
    }

    // 两种修订号只递增。原生来源变动无需重新检测插件或更新凭据策略。
    private var catalogRevision: UInt {
        pluginAvailability.catalogRevision &+ nativeCatalogRevision
    }

    private var currentTab: TabSelection {
        let fallback: TabSelection = capabilities.hasAnyPlayableSource ? .favorite : .allPlatforms
        guard let selectedTab else { return fallback }
        switch selectedTab {
        case .home where !capabilities.hasHomeFeed, .search where !capabilities.supportsSearch:
            return fallback
        case .platform(let id) where !platformViewModel.platformInfo.contains(where: { $0.pluginId == id }):
            return .allPlatforms
        default:
            return selectedTab
        }
    }

    var body: some View {
        @Bindable var manager = welcomeManager
        let tabSelection = Binding(get: { currentTab }, set: { selectedTab = $0 })
        let appearanceRequest = platformSidebarIcons.request(
            platforms: platformViewModel.platformInfo,
            catalogRevision: catalogRevision, dark: platformColorScheme == .dark
        )

        ZStack {
            // 保留浏览页面身份，返回时仍处于原来的分区、滚动位置和导航层级。
            NavigationStack {
                TabView(selection: tabSelection) {
                    if capabilities.hasHomeFeed {
                        Tab(value: TabSelection.home) {
                            MacHomeView(isSelected: selectedTab == .home, window: mainWindow) {
                                selectedTab = .favorite
                            }
                            .apiCredentialContentIdentity()
                        } label: {
                            Label("首页", systemImage: "house.fill")
                        }
                    }

                    Tab(value: TabSelection.favorite) {
                        FavoriteView()
                    } label: {
                        Label("收藏", systemImage: "heart.fill")
                    }

                    TabSection("平台") {
                        Tab(value: TabSelection.allPlatforms) {
                            PlatformView { selectedTab = .platform($0.pluginId) }
                                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                                    themeGridMeasurement.width = $0
                                }
                        } label: {
                            Label("全部配置", systemImage: "square.grid.2x2.fill")
                        }

                        ForEach(PlatformAppearanceStore.shared.orderedPlatforms(platformViewModel.platformInfo), id: \.pluginId) { platform in
                            Tab(value: TabSelection.platform(platform.pluginId)) {
                                PlatformDetailTab(platform: platform, isSelected: selectedTab == .platform(platform.pluginId))
                                    .id(PlatformDetailIdentity(
                                        platform: platform, playlistUpdatedAt: playlistUpdates[platform.pluginId]
                                    ))
                                    .apiCredentialContentIdentity(pluginId: platform.pluginId)
                            } label: {
                                Label {
                                    Text(platform.title)
                                } icon: {
                                    if DirectStreamPlatformIdentity.isDirectStream(platform.liveType),
                                       PlatformAppearanceStore.shared.logoMode(for: platform.pluginId) == .auto {
                                        Image(systemName: MacPlatformIconProvider.directStreamSymbol)
                                    } else {
                                        platformSidebarIcons.image(for: platform, side: 18, displayScale: platformDisplayScale)
                                    }
                                }
                            }
                        }
                    }

                    if capabilities.supportsSearch {
                        Tab(value: TabSelection.search) {
                            SearchView()
                                .apiCredentialContentIdentity()
                        } label: {
                            Label("搜索", systemImage: "magnifyingglass")
                        }
                    }

                    Tab("历史记录", systemImage: "clock.arrow.circlepath", value: TabSelection.history) {
                        MacHistoryView(catalogRevision: catalogRevision)
                    }

                    Tab("设置", systemImage: "gearshape.fill", value: TabSelection.settings) {
                        SettingView()
                    }
                }
                .tabViewStyle(.sidebarAdaptable)
                .background(SidebarWidthEnforcer(min: 180, ideal: 200, max: 260))
                .navigationDestination(for: LiveModel.self) { room in
                    MacRoomPlaybackDestination(room: room, presentation: .navigation)
                        .toolbarVisibility(.hidden, for: .windowToolbar)
                        .environment(\.macPlayerAcceptsCommands, !fullscreenPlayerManager.showFullscreenPlayer)
                }
                .onReceive(NotificationCenter.default.publisher(for: .switchToSettings)) { _ in
                    selectedTab = .settings
                }
                .sheet(isPresented: $manager.showWelcome) {
                    WelcomeView {
                        welcomeManager.completeWelcome()
                    }
                    .presentationSizing(.page.fitted(horizontal: true, vertical: true))
                }
            }
            .opacity(fullscreenPlayerManager.showFullscreenPlayer ? 0 : 1)
            .allowsHitTesting(!fullscreenPlayerManager.showFullscreenPlayer)
            .accessibilityHidden(fullscreenPlayerManager.showFullscreenPlayer)

            if fullscreenPlayerManager.showFullscreenPlayer,
               let room = fullscreenPlayerManager.currentRoom {
                MacRoomPlaybackDestination(
                    room: room,
                    categoryRooms: fullscreenPlayerManager.categoryRooms,
                    presentation: .embedded(close: fullscreenPlayerManager.closeFullscreenPlayer)
                )
                .id(room.id)
                .background(Color.black)
            }
        }
        .toolbarVisibility(
            fullscreenPlayerManager.showFullscreenPlayer
                ? .hidden : .automatic,
            for: .windowToolbar
        )
        .background(PlayerWindowReferenceView(window: $mainWindow))
        .background(WindowTabbingPolicyView())
        .onChange(of: mainWindow) { _, window in
            fullscreenPlayerManager.mainWindow = window
        }
        .environment(platformViewModel)
        .task(id: appearanceRequest) {
            await platformSidebarIcons.load(appearanceRequest, side: 18, displayScale: platformDisplayScale)
        }
        .environment(favoriteViewModel)
        .environment(searchViewModel)
        .environment(\.applicationCapabilities, capabilities)
        .environment(pluginAvailability)
        .platformAPICredentialLifecycle(enabled: capabilities.supportsPluginAPICredentials)
        .roomTitleTranslationHost()
        .supportDiagnosticsHost(enabled: true)
        .platformAppearanceThemes(
            themeFlow, platforms: platformViewModel.platformInfo, idiom: .mac,
            defaultBackground: .shared("platform-bg"), catalogRevision: catalogRevision,
            referenceGridWidth: presentedThemeGridWidth, gridSpacing: 16, gridPadding: 20
        )
        .onChange(of: selectedTab) { _, selection in
            guard let selection else { return }
            switch selection {
            case .home:
                SupportDiagnosticsService.shared.recordAction(.openedHome)
            case .favorite:
                SupportDiagnosticsService.shared.recordAction(.openedFavorites)
            case .allPlatforms:
                SupportDiagnosticsService.shared.recordAction(.openedPlatform)
            case .platform(let pluginId):
                // 用户填写的播放列表名称和直链标题不进入诊断。
                guard pluginAvailability.isPluginInstalled(for: pluginId) else {
                    SupportDiagnosticsService.shared.recordAction(.openedPlatform)
                    return
                }
                let context = [
                    "pluginID": pluginId,
                    "platform": platformViewModel.platformInfo.first { $0.pluginId == pluginId }?.title ?? pluginId,
                    "entryPoint": "tab"
                ]
                SupportDiagnosticsService.shared.recordAction(.openedPlatform, context: context)
            case .history:
                SupportDiagnosticsService.shared.recordAction(.openedHistory)
            case .settings:
                SupportDiagnosticsService.shared.recordAction(.openedSettings)
            case .search:
                SupportDiagnosticsService.shared.recordAction(.openedSearch)
            }
        }
        .environment(pluginSourceManager)
        .environment(consentService)
        .environment(toastManager)
        .environment(fullscreenPlayerManager)
        .task {
            pluginSourceManager.consentRequester = consentService
            await pluginAvailability.checkAvailability()
        }
        .task(priority: .utility) { await PluginSourceKeyService.shared.fetchKeys() }
        .task {
            // 先用本地书签匹配旧历史，离线时也能直接回放。
            await historyModel.migrateStandaloneHistoryIfNeeded()
            guard !Task.isCancelled else { return }
            await bookmarkService.syncFromCloud()
        }
        // 恢复提示只在启动检查和欢迎页结束后触发，卸载插件时不提示重新安装。
        .task(id: pluginAvailability.hasCheckedAvailability && !welcomeManager.showWelcome) {
            guard pluginAvailability.hasCheckedAvailability, !welcomeManager.showWelcome,
                  capabilities.supportsCloudPluginRestorePrompt else { return }
            await pluginSourceSyncService.checkCloudForSources()
            guard !Task.isCancelled, capabilities.supportsCloudPluginRestorePrompt else { return }
            showPluginSyncPrompt = pluginSourceSyncService.hasSyncedSources
        }
        .onChange(of: capabilities.supportsCloudPluginRestorePrompt) { _, canRestore in
            if !canRestore { showPluginSyncPrompt = false }
        }
        .task(id: pluginAvailability.hasCheckedAvailability && capabilities.supportsPluginSilentUpdates, priority: .utility) {
            let availability = pluginAvailability
            let manager = pluginSourceManager
            guard availability.hasCheckedAvailability, capabilities.supportsPluginSilentUpdates, !manager.sourceURLs.isEmpty else { return }

            // 让首页和收藏先渲染，再检查插件更新。
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, capabilities.supportsPluginSilentUpdates, !manager.sourceURLs.isEmpty else { return }
            await manager.refreshAvailableUpdates()
            guard !Task.isCancelled, capabilities.supportsPluginSilentUpdates, !manager.isManagementBusy else { return }

            let updatableIds = availability.installedPluginIds.filter { manager.canAttemptSilentUpdate(for: $0) }
            guard !updatableIds.isEmpty else { return }
            toastManager.show(
                icon: "arrow.triangle.2.circlepath",
                message: "有 \(updatableIds.count) 个插件需要更新，正在更新..."
            )
            let successCount = await manager.updateAllPlugins(
                pluginIds: updatableIds, allowInteractiveConsent: false
            )
            let succeededIds = manager.updateBatch.succeededPluginIds
            let failedIds = manager.updateBatch.failedPluginIds
            if failedIds.isEmpty { manager.updateBatch.clearResult() }

            if !succeededIds.isEmpty {
                await availability.refreshAfterPluginUpdates(updatedPluginIds: succeededIds)
                guard !Task.isCancelled else { return }
                toastManager.show(
                    icon: "checkmark.circle.fill",
                    message: "\(successCount) 个插件已更新完成",
                    type: .success
                )
            }
        }
        .alert("从 iCloud 恢复订阅源", isPresented: $showPluginSyncPrompt) {
            Button("恢复并安装") {
                Task {
                    guard capabilities.supportsCloudPluginRestorePrompt else { return }
                    await pluginSourceSyncService.performOneClickInstall(
                        pluginSourceManager: pluginSourceManager,
                        pluginAvailability: pluginAvailability,
                        consentRequester: consentService
                    )
                }
            }
            Button("取消", role: .cancel) {
                pluginSourceSyncService.dismissPrompt()
            }
        } message: {
            Text("在 iCloud 中找到了你保存的订阅源。要恢复这些订阅源并安装其中的插件吗？")
        }
        .alert(consentService.alertTitle, isPresented: Binding(
            get: { consentService.isPresenting && !consentService.hasPresentationHost },
            set: { presented in
                if !presented, !consentService.hasPresentationHost {
                    consentService.resolve(false)
                }
            }
        )) {
            Button(consentService.continueButtonTitle) { consentService.resolve(true) }
            Button("取消", role: .cancel) { consentService.resolve(false) }
        } message: {
            Text(consentService.alertMessage)
        }
        .onOpenURL { url in
            if url.isFileURL, url.pathExtension.lowercased() == PlatformAppearanceThemeArchive.fileExtension {
                presentedThemeGridWidth = themeGridMeasurement.width
                themeFlow.open(url)
                return
            }
            guard let link = AngelLiveDeepLink.parse(url) else { return }
            Task { await handleDeepLink(link) }
        }
        .overlay {
            if pluginSourceSyncService.isInstalling {
                cloudInstallProgressOverlay
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .playlistInstancesDidChange)) { _ in
            nativeCatalogRevision &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .directStreamsDidChange)) { notification in
            guard (notification.userInfo?[Notification.Name.directStreamCatalogChangedKey] as? Bool) ?? true else { return }
            nativeCatalogRevision &+= 1
        }
        .task(id: catalogRevision) {
            await refreshCatalog()
        }
        .overlay(alignment: .top) {
            if let toast = toastManager.currentToast, !fullscreenPlayerManager.showFullscreenPlayer {
                ToastView(toast: toast)
                    .padding(.top, 16)
            }
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.7), value: toastManager.currentToast)
        .arcLoadingStyle()
    }

    private func refreshCatalog() async {
        guard pluginAvailability.hasCheckedAvailability else { return }
        let revision = catalogRevision
        let catalog = await Self.readCatalog(installedPluginIds: pluginAvailability.installedPluginIds)
        guard !Task.isCancelled, revision == catalogRevision else { return }

        let firstLoad = catalogHomeAvailability == .unconfirmed
        let catalogChanged = favoriteViewModel.updateFavoriteRefreshCatalog(catalog.plugins)
        platformViewModel.platformInfo = catalog.platforms
        playlistUpdates = catalog.playlistUpdates
        catalogHomeAvailability = catalog.hasHomeFeed ? .available : .unavailable

        if selectedTab == nil {
            let stored = UserDefaults.standard.object(forKey: MacHomePagePreference.showRecommendationsKey) as? Bool
            let policy = HomeStartupTabPolicy(prefersRecommendations: stored ?? true)
            selectedTab = capabilities.hasHomeFeed && policy == .recommendations ? .home : currentTab
        } else if selectedTab != currentTab {
            selectedTab = currentTab
        }

        if (firstLoad || catalogChanged) && favoriteViewModel.shouldSync() {
            await favoriteViewModel.syncWithActor()
        }
    }

    // 目录和首页能力在缓存未命中时会读取磁盘。只把新建的快照交回主 actor。
    @concurrent
    private static func readCatalog(installedPluginIds: [String]) async -> sending (
        platforms: [Platformdescription], playlistUpdates: [String: Date],
        hasHomeFeed: Bool, plugins: [String: SandboxPluginMetadata]
    ) {
        let playlists = await PlaylistInstanceStore.shared.warmUp()
        let playlistUpdates = Dictionary(playlists.map { ($0.liveType.rawValue, $0.updatedAt) }, uniquingKeysWith: max)
        let platformViewModel = PlatformViewModel()
        platformViewModel.refreshPlatforms(installedPluginIds: installedPluginIds)
        let hasHomeFeed = platformViewModel.platformInfo.contains {
            PlatformCapability.supports(.homeFeed, for: $0.liveType)
        }
        return (platformViewModel.platformInfo, playlistUpdates, hasHomeFeed, SandboxPluginCatalog.installedPluginMap())
    }

    // MARK: - 云端一键安装进度

    private var cloudInstallProgressOverlay: some View {
        ZStack {
            Color.black.opacity(0.4)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                ProgressView()
                    .scaleEffect(1.5)
                    .tint(.white)

                if let message = pluginSourceSyncService.installStatusMessage {
                    Text(message)
                        .font(.body)
                        .foregroundStyle(.white)
                }

                if pluginSourceManager.installTotalCount > 0 {
                    Text("\(pluginSourceManager.installCompletedCount)/\(pluginSourceManager.installTotalCount)")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
            .padding(32)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
        .transition(.opacity)
        .animation(.easeInOut(duration: 0.25), value: pluginSourceSyncService.isInstalling)
    }

    // MARK: - Deep Link Handling

    @MainActor
    private func handleDeepLink(_ link: AngelLiveDeepLink) async {
        switch link {
        case .installSource(let input):
            guard await consentService.requestConsent(reason: .addingSubscriptionSource(url: input)) else {
                toastManager.show(icon: "info.circle", message: "已取消添加订阅源")
                return
            }
            toastManager.show(icon: "icloud.and.arrow.down", message: "正在添加订阅源...")
            let added = await pluginSourceManager.addSourceFromInput(input)
            guard !added.isEmpty else {
                let detail = pluginSourceManager.errorMessage ?? "无法识别的订阅源"
                toastManager.show(
                    icon: "exclamationmark.triangle.fill",
                    message: "添加失败:\(detail)",
                    type: .error
                )
                return
            }
            await pluginSourceManager.fetchAllSourceIndexes()
            let count = await pluginSourceManager.installAll(consentRequester: consentService)
            if count > 0 {
                await pluginAvailability.refresh()
                toastManager.show(
                    icon: "checkmark.circle.fill",
                    message: "已通过 URL 安装 \(count) 个插件",
                    type: .success
                )
            } else {
                toastManager.show(icon: "info.circle", message: "订阅源已添加,未安装新插件")
            }
        }
    }
}

struct PlatformDetailTab: View {
    let platform: Platformdescription
    let isSelected: Bool
    @State private var viewModel: PlatformDetailViewModel?

    var body: some View {
        if let viewModel {
            PlatformDetailView()
                .environment(viewModel)
        } else {
            Color.clear.task(id: isSelected) {
                guard isSelected, !Task.isCancelled, viewModel == nil else { return }
                if let id = PlaylistPlatformIdentity.instanceID(from: platform.pluginId) {
                    await MacPlaylistEditorView.waitForSave(id: id)
                    guard !Task.isCancelled, viewModel == nil else { return }
                }
                viewModel = PlatformDetailViewModel(platform: platform)
            }
        }
    }
}

#Preview {
    ContentView()
        .environment(PluginAvailabilityService())
        .environment(WelcomeManager())
        .environment(AppFavoriteModel())
        .environment(HistoryModel())
        .environment(ToastManager())
        .environment(StreamBookmarkService.shared)
}

// MARK: - Sidebar Width Enforcer (TabView .sidebarAdaptable workaround)

/// 通过 AppKit 直接对窗口里的 NSSplitView 施加宽度约束。
/// 用于绕开 SwiftUI 对 TabView(.sidebarAdaptable) sidebar 宽度的内部限制。
private struct SidebarWidthEnforcer: NSViewRepresentable {
    let min: CGFloat
    let ideal: CGFloat
    let max: CGFloat

    func makeNSView(context: Context) -> NSView {
        let view = ProbeView()
        view.min = min
        view.ideal = ideal
        view.max = max
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let probe = nsView as? ProbeView else { return }
        // viewDidMoveToWindow schedules the initial pass for every new window.
        if (probe.min, probe.ideal, probe.max) == (min, ideal, max) { return }
        probe.min = min
        probe.ideal = ideal
        probe.max = max
        probe.applySoon()
    }

    private final class ProbeView: NSView {
        var min: CGFloat = 180
        var ideal: CGFloat = 200
        var max: CGFloat = 260
        private var hasApplied = false
        private var observedWindow: NSWindow?
        private var observers: [NSObjectProtocol] = []
        private weak var configuredController: NSSplitViewController?
        private weak var configuredSplit: NSSplitView?
        private weak var minimumConstraint: NSLayoutConstraint?
        private weak var maximumConstraint: NSLayoutConstraint?
        private var configuredWidths: (CGFloat, CGFloat, CGFloat)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeObservers()
            if let window = self.window {
                installObservers(for: window)
            }
            applySoon()
        }

        // NSView 释放在主线程,isolated deinit 使其可同步调用 main-actor 方法。
        isolated deinit {
            removeObservers()
        }

        private func installObservers(for window: NSWindow) {
            observedWindow = window
            let nc = NotificationCenter.default
            let names: [Notification.Name] = [
                NSWindow.didBecomeKeyNotification,
                NSWindow.didResignKeyNotification,
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.willEnterFullScreenNotification,
                NSWindow.didEnterFullScreenNotification,
                NSWindow.willExitFullScreenNotification,
                NSWindow.didExitFullScreenNotification,
                NSWindow.didResizeNotification,
                NSWindow.didEndLiveResizeNotification
            ]
            for name in names {
                let token = nc.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    // 线程前提:queue: .main 保证回调在主线程,判断错误会 trap。
                    MainActor.assumeIsolated {
                        self?.apply()
                    }
                }
                observers.append(token)
            }
        }

        private func removeObservers() {
            let nc = NotificationCenter.default
            for token in observers { nc.removeObserver(token) }
            observers.removeAll()
            observedWindow = nil
            configuredController = nil
            configuredSplit = nil
            minimumConstraint = nil
            maximumConstraint = nil
            configuredWidths = nil
        }

        func applySoon() {
            if window?.inLiveResize == true { return }
            // 多次重试,覆盖 SwiftUI 不同阶段的回写
            for delay in [0.0, 0.1, 0.3, 0.6, 1.0, 2.0, 4.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.apply()
                }
            }
        }

        private func apply() {
            guard let window = self.window ?? observedWindow else { return }
            guard !window.inLiveResize, !matchesConfiguration(in: window) else { return }
            // 关掉 titlebar 下方分隔线(NSContainerConcentricGlassEffectView 的边缘高光治不了,接受它)
            window.titlebarSeparatorStyle = .none

            // 1) 优先尝试通过 NSSplitViewController 配置
            if let svc = findSplitVC(in: window),
               let sidebarItem = svc.splitViewItems.first {
                sidebarItem.minimumThickness = min
                sidebarItem.maximumThickness = max
                sidebarItem.canCollapse = false
                // 关闭每个 split item 自己的 toolbar 顶部分隔条
                for item in svc.splitViewItems {
                    item.titlebarSeparatorStyle = .none
                }
                configuredController = svc
                configuredSplit = svc.splitView
                configuredWidths = (min, ideal, max)
                if !hasApplied {
                    svc.splitView.setPosition(ideal, ofDividerAt: 0)
                    hasApplied = true
                }
                return
            }

            // 2) 找不到 controller 时,直接操作 NSSplitView
            guard let contentView = window.contentView,
                  let split = findSplitView(in: contentView),
                  let sidebar = split.arrangedSubviews.first else { return }

            // 直接给 sidebar 加一对宽度约束
            sidebar.translatesAutoresizingMaskIntoConstraints = false
            // 移除之前可能加过的同名约束
            sidebar.constraints
                .filter { $0.identifier == "SidebarWidthEnforcer.min" || $0.identifier == "SidebarWidthEnforcer.max" }
                .forEach { sidebar.removeConstraint($0) }

            let minC = sidebar.widthAnchor.constraint(greaterThanOrEqualToConstant: min)
            minC.identifier = "SidebarWidthEnforcer.min"
            minC.priority = .required
            minC.isActive = true

            let maxC = sidebar.widthAnchor.constraint(lessThanOrEqualToConstant: max)
            maxC.identifier = "SidebarWidthEnforcer.max"
            maxC.priority = .required
            maxC.isActive = true

            configuredController = nil
            configuredSplit = split
            minimumConstraint = minC
            maximumConstraint = maxC
            configuredWidths = (min, ideal, max)

            if !hasApplied {
                split.setPosition(ideal, ofDividerAt: 0)
                hasApplied = true
            }
        }

        private func matchesConfiguration(in window: NSWindow) -> Bool {
            guard let configuredWidths, configuredWidths == (min, ideal, max),
                  let split = configuredSplit, split.window === window,
                  window.titlebarSeparatorStyle == .none else { return false }
            if let controller = configuredController {
                guard controller.splitView === split, let item = controller.splitViewItems.first else { return false }
                return item.minimumThickness == min && item.maximumThickness == max && !item.canCollapse
                    && controller.splitViewItems.allSatisfy { $0.titlebarSeparatorStyle == .none }
            }
            guard let sidebar = split.arrangedSubviews.first, let minimumConstraint, let maximumConstraint else {
                return false
            }
            return minimumConstraint.firstItem === sidebar && maximumConstraint.firstItem === sidebar
                && minimumConstraint.isActive && maximumConstraint.isActive
                && minimumConstraint.constant == min && maximumConstraint.constant == max
        }

        private func findSplitVC(in window: NSWindow) -> NSSplitViewController? {
            if let root = window.contentViewController, let vc = searchControllers(in: root) {
                return vc
            }
            return nil
        }

        private func searchControllers(in vc: NSViewController) -> NSSplitViewController? {
            if let svc = vc as? NSSplitViewController { return svc }
            for child in vc.children {
                if let found = searchControllers(in: child) { return found }
            }
            return nil
        }

        private func findSplitView(in view: NSView) -> NSSplitView? {
            if let split = view as? NSSplitView, split.arrangedSubviews.count >= 2 {
                return split
            }
            for sub in view.subviews {
                if let found = findSplitView(in: sub) { return found }
            }
            return nil
        }

    }
}
