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
import SharedAssets


extension EnvironmentValues {
    /// Presentation mode supplied by this host's FullUI/ShellUI entry point.
    @Entry var usesFullUI = false
}

/// FullUI 的主窗口和播放窗口保持独立；ShellUI 保留窗口原有的标签行为。
struct FullUIWindowTabbingPolicyView: NSViewRepresentable {
    let isEnabled: Bool

    func makeNSView(context: Context) -> WindowTabbingPolicyView {
        WindowTabbingPolicyView(isEnabled: isEnabled)
    }

    func updateNSView(_ nsView: WindowTabbingPolicyView, context: Context) {
        nsView.isEnabled = isEnabled
    }

    static func dismantleNSView(_ nsView: WindowTabbingPolicyView, coordinator: ()) {
        nsView.restoreTabbingMode()
    }

    final class WindowTabbingPolicyView: NSView {
        var isEnabled: Bool {
            didSet { configure(window) }
        }
        private weak var configuredWindow: NSWindow?
        private var originalTabbingMode: NSWindow.TabbingMode?

        init(isEnabled: Bool) {
            self.isEnabled = isEnabled
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            // 在挂载窗口时同步设置，避免等到 onAppear 后窗口已参与自动标签合并。
            configure(newWindow)
            super.viewWillMove(toWindow: newWindow)
        }

        private func configure(_ window: NSWindow?) {
            if configuredWindow !== window || !isEnabled {
                restoreTabbingMode()
            }
            guard isEnabled, let window else { return }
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
    @State private var selectedTab: TabSelection = {
        let stored = UserDefaults.standard.object(forKey: MacHomePagePreference.showRecommendationsKey) as? Bool
        let policy = HomeStartupTabPolicy(prefersRecommendations: stored ?? true)
        return policy == .recommendations ? .home : .favorite
    }()
    @State private var homeRecommendationAvailability = HomeStartupTabPolicy.Availability.unconfirmed
    // 首次启动管理器
    @Environment(WelcomeManager.self) private var welcomeManager
    // 从环境获取全局 ViewModels
    @Environment(AppFavoriteModel.self) private var favoriteViewModel
    @Environment(ToastManager.self) private var toastManager
    @State private var fullscreenPlayerManager = FullscreenPlayerManager()
    @State private var mainWindow: NSWindow?
    // 插件与壳 UI 服务
    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @State private var bookmarkService = StreamBookmarkService()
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

    private var shouldShowHomeTab: Bool {
        homeRecommendationAvailability.showsHomeTab(hasAvailablePlugins: pluginAvailability.hasAvailablePlugins)
    }

    private var tabSelection: Binding<TabSelection> {
        Binding(
            get: {
                if !pluginAvailability.hasAvailablePlugins {
                    switch selectedTab {
                    case .platform: return .allPlatforms
                    case .search: return .favorite
                    default: break
                    }
                }
                return !shouldShowHomeTab && selectedTab == .home ? .favorite : selectedTab
            },
            set: { selectedTab = $0 }
        )
    }

    var body: some View {
        @Bindable var manager = welcomeManager
        let appearanceRequest = pluginAvailability.hasAvailablePlugins
            ? platformSidebarIcons.request(platforms: platformViewModel.platformInfo,
                                           catalogRevision: pluginAvailability.catalogRevision, dark: platformColorScheme == .dark)
            : nil

        ZStack {
                // 保留浏览页面身份，返回时仍处于原来的分区、滚动位置和导航层级。
                NavigationStack {
                    TabView(selection: tabSelection) {
                        if shouldShowHomeTab {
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
                            if pluginAvailability.hasAvailablePlugins {
                                FavoriteView()
                            } else {
                                MacShellFavoriteView()
                                    .fullUIArcLoadingStyle(isEnabled: false)
                            }
                        } label: {
                            Label("收藏", systemImage: "heart.fill")
                        }

                        TabSection("平台") {
                            if !pluginAvailability.hasAvailablePlugins {
                                Tab(value: TabSelection.allPlatforms) {
                                    MacShellConfigView()
                                        .fullUIArcLoadingStyle(isEnabled: false)
                                } label: {
                                    Label("配置", systemImage: "square.grid.2x2.fill")
                                }
                            }

                            if pluginAvailability.hasAvailablePlugins {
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
                                            .id(platform)
                                            .apiCredentialContentIdentity(pluginId: platform.pluginId)
                                    } label: {
                                        Label {
                                            Text(platform.title)
                                        } icon: {
                                            platformSidebarIcons.image(for: platform, side: 18, displayScale: platformDisplayScale)
                                        }
                                    }
                                }
                            }
                        }

                        if pluginAvailability.hasAvailablePlugins {
                            Tab(value: TabSelection.search) {
                                SearchView()
                                    .apiCredentialContentIdentity()
                            } label: {
                                Label("搜索", systemImage: "magnifyingglass")
                            }
                        }

                        Tab("历史记录", systemImage: "clock.arrow.circlepath", value: TabSelection.history) {
                            MacHistoryView(catalogRevision: pluginAvailability.catalogRevision)
                        }

                        Tab("设置", systemImage: "gearshape.fill", value: TabSelection.settings) {
                            SettingView()
                        }
                    }
                    .tabViewStyle(.sidebarAdaptable)
                    .background(SidebarWidthEnforcer(min: 180, ideal: 200, max: 260,
                                                     skipsUnchangedUpdates: pluginAvailability.hasAvailablePlugins))
                    .navigationDestination(for: LiveModel.self) { room in
                        MacRoomPlaybackDestination(room: room, presentation: .navigation)
                            .toolbarVisibility(
                                pluginAvailability.hasAvailablePlugins ? .hidden : .automatic,
                                for: .windowToolbar
                            )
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
            pluginAvailability.hasAvailablePlugins && fullscreenPlayerManager.showFullscreenPlayer
                ? .hidden : .automatic,
            for: .windowToolbar
        )
        .background(PlayerWindowReferenceView(window: $mainWindow))
        .background(FullUIWindowTabbingPolicyView(isEnabled: pluginAvailability.hasAvailablePlugins))
        .onChange(of: mainWindow) { _, window in
            fullscreenPlayerManager.mainWindow = window
        }
        .environment(platformViewModel)
        .task(id: appearanceRequest) {
            if let appearanceRequest {
                await platformSidebarIcons.load(appearanceRequest, side: 18, displayScale: platformDisplayScale)
            }
        }
        .environment(favoriteViewModel)
        .environment(searchViewModel)
        .environment(\.usesFullUI, pluginAvailability.hasAvailablePlugins)
        .environment(pluginAvailability)
        .platformAPICredentialLifecycle(enabled: pluginAvailability.hasAvailablePlugins)
        .roomTitleTranslationHost(enabled: pluginAvailability.hasAvailablePlugins)
        .supportDiagnosticsHost(enabled: pluginAvailability.hasAvailablePlugins)
        .platformAppearanceThemes(
            themeFlow, platforms: platformViewModel.platformInfo, idiom: .mac,
            defaultBackground: .shared("platform-bg"), catalogRevision: pluginAvailability.catalogRevision,
            referenceGridWidth: presentedThemeGridWidth, gridSpacing: 16, gridPadding: 20,
            isEnabled: pluginAvailability.hasAvailablePlugins
        )
        .onChange(of: selectedTab) { _, selection in
            guard pluginAvailability.hasAvailablePlugins else { return }
            switch selection {
            case .home:
                SupportDiagnosticsService.shared.recordAction(.openedHome)
            case .favorite:
                SupportDiagnosticsService.shared.recordAction(.openedFavorites)
            case .allPlatforms:
                SupportDiagnosticsService.shared.recordAction(.openedPlatform)
            case .platform(let pluginId):
                let context = LiveParseJSPlatformManager.platform(forPluginId: pluginId).map {
                    SupportDiagnosticActionContext.platform($0, additional: ["entryPoint": "tab"])
                } ?? [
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
        .environment(bookmarkService)
        .environment(pluginSourceManager)
        .environment(consentService)
        .environment(toastManager)
        .environment(fullscreenPlayerManager)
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
                if pluginSourceSyncService.hasSyncedSources {
                    showPluginSyncPrompt = true
                }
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
                platformViewModel.refreshPlatforms(installedPluginIds: availability.installedPluginIds)
                updateHomeRecommendationAvailability()
                guard !Task.isCancelled else { return }
                toastManager.show(
                    icon: "checkmark.circle.fill",
                    message: "\(successCount) 个插件已更新完成",
                    type: .success
                )
            }
        }
        .alert("检测到云端插件", isPresented: $showPluginSyncPrompt) {
            Button("一键安装") {
                Task {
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
            Text("检测到您已在其他设备安装过插件，是否一键安装？")
        }
        .alert(consentService.alertTitle, isPresented: Binding(
            get: { consentService.isPresenting && !(pluginAvailability.hasAvailablePlugins && consentService.hasPresentationHost) },
            set: { presented in
                if !presented, !(pluginAvailability.hasAvailablePlugins && consentService.hasPresentationHost) {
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
            if url.isFileURL, url.pathExtension.lowercased() == PlatformAppearanceThemeArchive.fileExtension,
               pluginAvailability.hasAvailablePlugins {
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
        .onChange(of: pluginAvailability.installedPluginIds) { oldIds, installedPluginIds in
            platformViewModel.refreshPlatforms(installedPluginIds: installedPluginIds)
            updateHomeRecommendationAvailability()
            // 从无插件变为有插件时，主动触发收藏同步
            if oldIds.isEmpty && !installedPluginIds.isEmpty {
                Task {
                    await favoriteViewModel.syncWithActor()
                }
            }
            if installedPluginIds.isEmpty {
                if case .platform = selectedTab {
                    selectedTab = .allPlatforms
                } else if selectedTab == .search {
                    selectedTab = .favorite
                }
            } else if selectedTab == .allPlatforms,
                      let firstPlatform = platformViewModel.platformInfo.first {
                selectedTab = .platform(firstPlatform.pluginId)
            }
        }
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
        .onChange(of: platformViewModel.platformInfo) { _, newPlatforms in
            // 元数据更新保留选中的插件；移除插件时回到收藏。
            if case .platform(let pluginId) = selectedTab,
               !newPlatforms.contains(where: { $0.pluginId == pluginId }) {
                selectedTab = .favorite
            }
        }
        .overlay(alignment: .top) {
            if let toast = toastManager.currentToast, !fullscreenPlayerManager.showFullscreenPlayer {
                ToastView(toast: toast)
                    .padding(.top, 16)
            }
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.7), value: toastManager.currentToast)
        .fullUIArcLoadingStyle(isEnabled: pluginAvailability.hasAvailablePlugins)
    }

    @MainActor
    private func updateHomeRecommendationAvailability() {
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
        if homeRecommendationAvailability.shouldFallBackToFavorites(isHomeSelected: selectedTab == .home) {
            selectedTab = .favorite
        }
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
                platformViewModel.refreshPlatforms(installedPluginIds: pluginAvailability.installedPluginIds)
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
                if isSelected, !Task.isCancelled, viewModel == nil {
                    viewModel = PlatformDetailViewModel(platform: platform)
                }
            }
        }
    }
}

#Preview {
    ContentView()
        .environment(PluginAvailabilityService())
}

// MARK: - Sidebar Width Enforcer (TabView .sidebarAdaptable workaround)

/// 通过 AppKit 直接对窗口里的 NSSplitView 施加宽度约束。
/// 用于绕开 SwiftUI 对 TabView(.sidebarAdaptable) sidebar 宽度的内部限制。
private struct SidebarWidthEnforcer: NSViewRepresentable {
    let min: CGFloat
    let ideal: CGFloat
    let max: CGFloat
    let skipsUnchangedUpdates: Bool

    func makeNSView(context: Context) -> NSView {
        let view = ProbeView()
        view.min = min
        view.ideal = ideal
        view.max = max
        view.usesFullUI = skipsUnchangedUpdates
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let probe = nsView as? ProbeView else { return }
        // viewDidMoveToWindow schedules the initial pass for every new window.
        if skipsUnchangedUpdates, probe.usesFullUI, (probe.min, probe.ideal, probe.max) == (min, ideal, max) { return }
        probe.usesFullUI = skipsUnchangedUpdates
        probe.min = min
        probe.ideal = ideal
        probe.max = max
        probe.applySoon()
    }

    private final class ProbeView: NSView {
        var min: CGFloat = 180
        var ideal: CGFloat = 200
        var max: CGFloat = 260
        var usesFullUI = false {
            didSet {
                guard oldValue != usesFullUI, let window else { return }
                removeObservers()
                installObservers(for: window)
            }
        }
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
            var names: [Notification.Name] = [
                NSWindow.didBecomeKeyNotification,
                NSWindow.didResignKeyNotification,
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.willEnterFullScreenNotification,
                NSWindow.didEnterFullScreenNotification,
                NSWindow.willExitFullScreenNotification,
                NSWindow.didExitFullScreenNotification,
                NSWindow.didResizeNotification
            ]
            if usesFullUI { names.append(NSWindow.didEndLiveResizeNotification) }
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
            if usesFullUI, window?.inLiveResize == true { return }
            // 多次重试,覆盖 SwiftUI 不同阶段的回写
            for delay in [0.0, 0.1, 0.3, 0.6, 1.0, 2.0, 4.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.apply()
                }
            }
        }

        private func apply() {
            guard let window = self.window ?? observedWindow else { return }
            if usesFullUI {
                guard !window.inLiveResize else { return }
                if matchesConfiguration(in: window) { return }
            }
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
                if usesFullUI {
                    configuredController = svc
                    configuredSplit = svc.splitView
                    configuredWidths = (min, ideal, max)
                }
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

            if usesFullUI {
                configuredController = nil
                configuredSplit = split
                minimumConstraint = minC
                maximumConstraint = maxC
                configuredWidths = (min, ideal, max)
            }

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
