//
//  AngelLiveApp.swift
//  AngelLive
//
//  Created by pangchong on 10/17/25.
//

import SwiftUI
import SharedAssets
import AngelLiveCore
import AngelLiveDependencies
import Kingfisher

extension KFImage {
    static func downsampled(
        _ url: URL?,
        size: CGSize,
        displayScale: CGFloat,
        liveType: LiveType? = nil
    ) -> KFImage {
        // Kingfisher keys the processor by point size only. Keep thumbnail sources separate at each scale.
        let key = url.map { "app.downsampled.\(displayScale)." + $0.cacheKey }
        return KFImage.pluginURL(url, cacheKey: key, liveType: liveType)
            .setProcessor(DownsamplingImageProcessor(size: size))
            .scaleFactor(displayScale)
            .visibleContentLoadingPolicy()
    }
}

@inline(__always)
func print(_ items: Any..., separator: String = " ", terminator: String = "\n") {
#if DEBUG
    let message = items.map { String(describing: $0) }.joined(separator: separator)
    Swift.print(message, terminator: terminator)
#endif
}

@main
struct AngelLiveApp: App {
    // 连接 AppDelegate 以支持屏幕方向控制
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    // Keep production dependencies shared across windows, as in the original App-level state.
    @State private var launch = AppLaunch.current

    var body: some Scene {
        WindowGroup {
            switch launch {
            case .production(let preparation):
                ProductionAppRoot(preparation: preparation)
            #if DEBUG
            case .playlistGuideDemo:
                PlaylistGuideDemo()
            case .appearance:
                PlatformAppearanceDemoRoot { page, width in
                    NavigationStack {
                        switch page {
                        case .grid:
                            IOSPlatformPage(open: { _ in }, addContent: {})
                        case .card(let platform):
                            IOSPlatformAppearanceCardEditor(platform: platform, gridWidth: width)
                        case .settings:
                            AppearanceInspectionSettings(gridWidth: width)
                        }
                    }
                }
                .tint(SharedAssets.Colors.appAccent)
            case .history(let context):
                HistoryInspectionRoot(context: context)
            #if canImport(KSPlayer)
            case .vodDemo(let sandbox):
                VodDemoAppRoot(sandbox: sandbox)
            #endif
            case .invalid:
                Text("UI 测试启动配置无效")
                    .accessibilityIdentifier("uitest.launch.invalid")
            #endif
            }
        }
    }
}

#if DEBUG
private struct HistoryInspectionRoot: View {
    let context: UITestHistoryContext
    @State private var favoritePath = [FavoriteContentSegment.live]
    @State private var search = SearchViewModel()
    @State private var player = PlayerCoordinatorManager()

    var body: some View {
        Group {
            if PosterDemoPage.current != nil {
                PosterDemoRoot(context: context) { page in
                    switch page {
                    case .home, .singleHome: HomeView()
                    case .favorite: FavoriteView()
                    case .favoriteRootTab: FavoriteRootTabDemo()
                    case .favoritePushed:
                        NavigationStack(path: $favoritePath) {
                            NavigationLink("我的收藏", value: FavoriteContentSegment.live)
                                .navigationTitle("首页")
                                .navigationBarTitleDisplayMode(.inline)
                                .navigationDestination(for: FavoriteContentSegment.self) { _ in
                                    FavoriteView(embeddedInNavigationStack: true)
                                        .toolbar(.visible, for: .navigationBar)
                                }
                        }
                    case .detail: VodWorkDetailView(room: page.room, presentsOverSource: false)
                    case .player: ShortDramaPlayerView(room: page.room, presentsOverSource: false)
                    case .portraitLiveChat: PortraitLiveChatDemo()
                    case .list, .dramaList:
                        NavigationStack { PlatformDetailViewControllerWrapper(platform: page.platform) }
                    case .search:
                        SearchView(catalog: .init(platforms: SandboxPluginCatalog.availablePlatforms()))
                    case .vodSearch:
                        NavigationStack { SearchView(platform: page.platform) }
                    case .history: history
                    }
                }
                .environment(search)
                .environment(player)
                .appWindowContext()
                .appNavigationStyle()
                .arcLoadingStyle()
            } else {
                history
            }
        }
        .environment(context.history)
        .environment(context.favorite)
        .environment(context.pluginAvailability)
        .installToast(position: .top)
    }

    private var history: some View {
        NavigationStack {
            HistoryListView(progressStore: context.progress, vodStore: context.vodProgress, migratesStandaloneHistory: false)
        }
    }
}

/// 使用主界面同款系统标签栏和独立搜索标签，数据仍取自本地演示环境。
private struct FavoriteRootTabDemo: View {
    @State private var selection: TabSelection = .home
    @Environment(AppFavoriteModel.self) private var favorite
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let home = FavoriteView().tabBarSelection(tab: .home, selection: $selection)
        let platforms = SandboxPluginCatalog.availablePlatforms()
        let sources = NavigationStack {
            List(platforms, id: \.pluginId) { platform in
                NavigationLink(platform.displayName) {
                    PlatformDetailViewControllerWrapper(platform: .init(
                        title: platform.displayName, pluginId: platform.pluginId, bigPic: "", smallPic: "",
                        descripiton: platform.platformDescription ?? "", liveType: platform.liveType
                    ))
                    .navigationTitle(platform.displayName)
                }
            }
            .navigationTitle("配置")
            .tabBarVisibilityRoot()
        }
        .tabBarSelection(tab: .allPlatforms, selection: $selection)
        let search = SearchView(catalog: .init(platforms: platforms))
            .tabBarSelection(tab: .search, selection: $selection)
        let settings = NavigationStack { GeneralSettingView().tabBarVisibilityRoot() }
            .tabBarSelection(tab: .settings, selection: $selection)
        if #available(iOS 26.0, *) {
            TabView(selection: $selection) {
                Tab(value: TabSelection.home) { home } label: { label("收藏", .favorites(favorite.syncStatus), .home) }
                Tab(value: TabSelection.allPlatforms) { sources } label: { label("配置", .allPlatforms, .allPlatforms) }
                Tab(value: TabSelection.search, role: TabSelection.searchRole) { search } label: {
                    label("搜索", .search, .search)
                }
                Tab(value: TabSelection.settings) { settings } label: { label("设置", .settings, .settings) }
            }
            .tabViewStyle(.sidebarAdaptable)
            .tabBarMinimizeBehavior(.onScrollDown)
        } else {
            TabView(selection: $selection) {
                home.tabItem { label("收藏", .favorites(favorite.syncStatus), .home) }.tag(TabSelection.home)
                sources.tabItem { label("配置", .allPlatforms, .allPlatforms) }.tag(TabSelection.allPlatforms)
                search.tabItem { label("搜索", .search, .search) }.tag(TabSelection.search)
                settings.tabItem { label("设置", .settings, .settings) }.tag(TabSelection.settings)
            }
        }
    }

    private func label(_ title: LocalizedStringKey, _ icon: TabBarIconKind, _ tab: TabSelection) -> Label<Text, SwiftUI.Image> {
        Label { Text(title) } icon: {
            TabBarKubaiIcons.shared.image(for: icon, isSelected: selection == tab, colorScheme: colorScheme,
                                         displayScale: displayScale, isIPad: AppConstants.Device.isIPad)
        }
    }
}

private struct AppearanceInspectionSettings: View {
    let gridWidth: CGFloat

    var body: some View {
        List {
            IOSSettingsSections()
        }
        .listStyle(.insetGrouped)
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.large)
        .navigationDestination(for: IOSSettingsRoute.self) { route in
            switch route {
            case .appearance:
                IOSPlatformAppearancePage(gridWidth: gridWidth)
            case .sync:
                ScrollView {
                    IOSPlatformAppearanceSyncRows(
                        usesSyncCardLayout: true,
                        enabled: .constant(false),
                        masterEnabled: false,
                        isSyncing: false,
                        message: Text("iCloud 总开关已关闭"),
                        syncNow: {}
                    )
                    .padding()
                }
                .navigationTitle("数据同步")
                .navigationBarTitleDisplayMode(.inline)
            case .general, .danmaku, .translation:
                ContentUnavailableView("此设置未载入演示环境", systemImage: "gearshape")
            }
        }
    }
}
#endif

/// One instance belongs to App state; each window keeps its original scene-local history.
@MainActor
private final class ProductionAppModels {
    let playerManager = PlayerCoordinatorManager()
    let welcomeManager = WelcomeManager()
    let favoriteViewModel = AppFavoriteModel()
    let pluginAvailability = PluginAvailabilityService(managesAPICredentialPolicy: true)

    static func prepare() async -> ProductionAppModels {
        let plugins = await loadInitialCatalog()
        let models = ProductionAppModels()
        PlaybackAudioSessionCoordinator.shared.configureForLaunch(
            allowsMixing: true,
            mixWithOthers: PlayerSettingModel().mixWithOtherAudio
        )
        models.favoriteViewModel.updateFavoriteRefreshCatalog(plugins)
        Task { await PlatformSessionLiveParseBridge.syncFromPersistedSessionsOnLaunch() }
        return models
    }

    // Warm up the three local snapshots before the root reads them synchronously.
    @concurrent
    nonisolated private static func loadInitialCatalog() async -> [String: SandboxPluginMetadata] {
        _ = StreamBookmarkService.shared.currentBookmarksSnapshot()
        await PlaylistInstanceStore.shared.warmUp()
        return SandboxPluginCatalog.installedPluginMap()
    }
}

private enum AppLaunch {
    case production(Task<ProductionAppModels, Never>)
    #if DEBUG
    case playlistGuideDemo
    case appearance
    case history(UITestHistoryContext)
    #if canImport(KSPlayer)
    case vodDemo(VodDemoSandbox)
    #endif
    case invalid
    #endif

    /// Resolve once before creating any production dependency or preparing fixture storage.
    static let current: AppLaunch = {
        #if DEBUG
        if PlaylistGuideDemo.enabled { return .playlistGuideDemo }
        if PlatformAppearanceDemo.isEnabled { return .appearance }
        do {
            if let configuration = try UITestLaunchConfiguration.current() {
                return .history(try UITestHistoryContext.prepare(configuration: configuration))
            } else if ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--ui-test") }) {
                return .invalid
            }
            #if canImport(KSPlayer)
            if VodDemoWork.isEnabled {
                return .vodDemo(try VodDemoSandbox.current.get())
            }
            #endif
        } catch {
            // A malformed test launch must never fall through to personal application data.
            return .invalid
        }
        #endif
        return .production(Task { await ProductionAppModels.prepare() })
    }()
}

private struct ProductionAppRoot: View {
    let preparation: Task<ProductionAppModels, Never>
    @State private var models: ProductionAppModels?
    @State private var launchURL: URL?

    var body: some View {
        if let models {
            content(models)
        } else {
            Color.clear
                .onOpenURL { launchURL = $0 }
                .task { models = await preparation.value }
        }
    }

    private func content(_ models: ProductionAppModels) -> some View {
        AngelLiveSceneView(launchURL: $launchURL)
            .environment(models.favoriteViewModel)
            .developerModeConsoleOverlay()
            .environment(models.pluginAvailability)
            .environment(models.playerManager)
            .environment(models.welcomeManager)
            .installToast(position: .top)
            // 旧单平台凭证管理已删除，凭证同步由 PlatformCredentialSyncService 管理
            .onAppear {
                GeneralSettingModel().globalGeneralSettingFavoriteStyle = AngelLiveFavoriteStyle.liveState.rawValue
            }
            .arcLoadingStyle()
    }
}

/// 每个窗口独立持有历史模型，并在 ContentView 的 presentation / navigation 边界外注入。
private struct AngelLiveSceneView: View {
    @Binding var launchURL: URL?
    @Environment(\.scenePhase) private var scenePhase
    @State private var historyModel = HistoryModel()
    @State private var startedHistoryMigration = false

    var body: some View {
        ContentView(launchURL: $launchURL)
            .environment(historyModel)
            .task {
                guard !startedHistoryMigration else { return }
                startedHistoryMigration = true
                await historyModel.migrateStandaloneHistoryIfNeeded()
            }
            .task(id: scenePhase == .background) {
                guard scenePhase != .background else { return }
                await StreamBookmarkService.shared.syncFromCloudIfNeeded()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    AppBackgroundSave().start(history: historyModel)
                }
            }
    }
}

@MainActor
private final class AppBackgroundSave {
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    private var work: Task<Void, Never>?

    func start(history: HistoryModel) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: "AngelLive.Save") { [weak self] in
            self?.work?.cancel()
            self?.finish()
        }
        work = Task {
            defer { finish() }
            await history.flush()
            guard !Task.isCancelled else { return }
            do { try await ShortDramaProgressStore.shared.flushPendingWrites() }
            catch { Logger.warning("短剧进度写入失败", category: .app) }
            guard !Task.isCancelled else { return }
            do { try await VodProgressStore.shared.flushPendingWrites() }
            catch { Logger.warning("点播进度写入失败", category: .app) }
            guard !Task.isCancelled else { return }
            do { try await PlatformAppearanceStore.shared.flush() }
            catch { Logger.warning("平台外观写入失败", category: .app) }
        }
    }

    private func finish() {
        work = nil
        guard identifier != .invalid else { return }
        let completed = identifier
        identifier = .invalid
        UIApplication.shared.endBackgroundTask(completed)
    }
}

private extension View {
    /// 始终编译 DevConsoleOverlay,运行时是否显示由 GeneralSettingModel.developerModeEnabled 控制。
    /// App Store 构建只是常驻一个未激活的 overlay 容器,用户不开"开发者模式"就完全感知不到。
    func developerModeConsoleOverlay() -> some View {
        self.overlay {
            DevConsoleOverlay()
        }
    }
}

// MARK: - App Delegate

class AppDelegate: NSObject, UIApplicationDelegate {

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        #if DEBUG
        if PlaylistGuideDemo.enabled {
            KSOptions.supportedInterfaceOrientations = .allButUpsideDown
            return true
        }
        // Match all reserved test arguments, including malformed configurations.
        // This gate runs before analytics, image cleanup, plugin and credential services.
        if PlatformAppearanceDemo.isEnabled || ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--ui-test") }) {
            return true
        }
        #if canImport(KSPlayer)
        if VodDemoWork.isEnabled || ProcessInfo.processInfo.arguments.contains("-AngelLivePosterDemo") {
            PlaybackAudioSessionCoordinator.shared.configureForLaunch(
                allowsMixing: true, mixWithOthers: PlayerSettingModel().mixWithOtherAudio
            )
            configurePlayerOrientations()
            return true
        }
        #endif
        #endif
        MediaTransformSupport.registerHostCapability()
        DualStreamSupport.registerHostCapability()
        PluginImageLoadingSupport.registerHostCapability()
        Task {
            await PlaylistSyncService.shared.start()
            do { try await GuideRepository.shared.start() }
            catch { Logger.warning("节目单将在目录变更或恢复前台时重试", category: .app) }
            await PreviewScheduler.shared.start(provider: LibAVFrameReader())
        }
        Task {
            await PlatformAppearanceSyncService.shared.start()
            await PlatformAppearanceSyncService.shared.setSyncAvailable(true)
        }
        BugsnagBootstrap.start(platform: .iOS)
        configureImageCache()

        KSOptions.logger = KSPlayerConsoleBridge()
        #if DEBUG
        KSOptions.logLevel = .debug
        #else
        KSOptions.logLevel = .error
        #endif
        KSOptions.hudLog = false
        configurePlayerOrientations()
        return true
    }

    private func configurePlayerOrientations() {
        // 初始化屏幕方向设置
        if AppConstants.Device.isIPad {
            KSOptions.supportedInterfaceOrientations = .all
        } else {
            // iPhone 初始只支持竖屏，播放器页面会动态修改
            KSOptions.supportedInterfaceOrientations = .portrait
        }
    }

    /// 限制 Kingfisher 磁盘缓存上限,避免直播封面图无限堆积导致 Documents & Data 膨胀。
    private func configureImageCache() {
        let cache = ImageCache.default
        cache.diskStorage.config.sizeLimit = 200 * 1024 * 1024  // 200 MB
        cache.diskStorage.config.expiration = .days(3)
        cache.memoryStorage.config.totalCostLimit = 96 * 1024 * 1024
        cache.memoryStorage.config.countLimit = 256
        cache.memoryStorage.config.expiration = .seconds(300)
        // 启动后异步清理过期文件,不阻塞主线程
        cache.cleanExpiredDiskCache()
    }

    // MARK: - Orientation Support

    /// 控制应用支持的屏幕方向
    /// 这是控制方向的唯一正确方法，SwiftUI 项目也需要这个 AppDelegate 方法
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        // 返回当前支持的屏幕方向
        if let orientation = KSOptions.supportedInterfaceOrientations {
            return orientation
        }

        // 如果没有设置，根据设备类型返回默认值
        if AppConstants.Device.isIPad {
            return .all
        } else {
            return .allButUpsideDown  // iPhone 默认支持所有方向（除了倒置）
        }
    }
}
