//
//  AngelLiveMacOSApp.swift
//  AngelLiveMacOS
//
//  Created by pc on 10/17/25.
//  Supported by AI助手Claude
//

import SwiftUI
import AngelLiveCore
import AngelLiveDiagnosticsUI
import AngelLiveDependencies
import AppKit
import Kingfisher
import SharedAssets
#if !APPSTORE
import Sparkle
#endif
import Combine

@inline(__always)
func print(_ items: Any..., separator: String = " ", terminator: String = "\n") {
#if DEBUG
    let message = items.map { String(describing: $0) }.joined(separator: separator)
    Swift.print(message, terminator: terminator)
#endif
}

#if !APPSTORE
// Sparkle 更新控制器
final class UpdaterViewModel: ObservableObject {
    private let updaterController: SPUStandardUpdaterController

    @Published var canCheckForUpdates = false

    init() {
        updaterController = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)

        updaterController.updater.publisher(for: \.canCheckForUpdates)
            .assign(to: &$canCheckForUpdates)
    }

    func checkForUpdates() {
        updaterController.checkForUpdates(nil)
    }
}
#endif

// 应用程序代理
class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if MacUITestBootstrap.context != nil || VodDemoSandbox.isEnabled { return }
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
        BugsnagBootstrap.start(platform: .macOS)
        KSOptions.logLevel = .error
        KSOptions.hudLog = false

        MacDockIconPreference.applyStoredPreference()

        configureImageCache()
    }

    /// 限制 Kingfisher 磁盘缓存上限,避免直播封面图无限堆积。
    private func configureImageCache() {
        let cache = ImageCache.default
        cache.diskStorage.config.sizeLimit = 200 * 1024 * 1024  // 200 MB
        cache.diskStorage.config.expiration = .days(3)
        cache.memoryStorage.config.totalCostLimit = 128 * 1024 * 1024
        cache.memoryStorage.config.countLimit = 384
        cache.memoryStorage.config.expiration = .seconds(300)
        cache.cleanExpiredDiskCache()
    }
}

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
            .backgroundDecode()
            .loadDiskFileSynchronously(false)
            .cancelOnDisappear(true)
    }
}

/// The holder is safe to construct in test launches: each production service is created on demand.
@MainActor
private final class MacProductionServices {
    #if !APPSTORE
    lazy var updater = UpdaterViewModel()
    #endif
    lazy var welcome = WelcomeManager()
    lazy var favorite = AppFavoriteModel()
    lazy var history = HistoryModel()
    lazy var toast = ToastManager()
    lazy var pluginAvailability = PluginAvailabilityService(managesAPICredentialPolicy: true)

    // 首个可用插件出现后才启动，同一进程的多个主窗口共用这次恢复。
    lazy var pluginSessionRestore = Task { [pluginAvailability] in
        await PlatformSessionLiveParseBridge.syncFromPersistedSessionsOnLaunch()
        guard pluginAvailability.hasAvailablePlugins, await PlatformCredentialSyncService.shared.iCloudSyncEnabled else { return }
        await PlatformCredentialSyncService.shared.syncAllFromICloud()
    }
}

#if !APPSTORE
private struct MacUpdateButton: View {
    @ObservedObject var updater: UpdaterViewModel

    var body: some View {
        Button("检查更新...") { updater.checkForUpdates() }
            .disabled(!updater.canCheckForUpdates)
    }
}
#endif

#if DEBUG
@main
@MainActor
private enum AngelLiveMacOSAppLauncher {
    static func main() {
        if PlaylistGuideDemoFixtures.enabled {
            MacGuideDemoApp.main()
            return
        }
        if PosterDemoPage.current != nil {
            MacPosterDemoApp.main()
            return
        }
        if PlatformAppearanceDemo.isEnabled {
            AppearanceDemoApp.main()
            return
        }
        AngelLiveMacOSApp.main()
    }
}

/// 演示独占一个有标识的主窗，避免复用常规应用和历史 UI 测试的窗口恢复策略。
private struct MacPosterDemoApp: App {
    private static let mainWindowID = "poster-demo"
    @NSApplicationDelegateAdaptor(LaunchDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow

    final class LaunchDelegate: NSObject, NSApplicationDelegate, ObservableObject {
        @Published private(set) var launched = false

        func applicationDidFinishLaunching(_ notification: Notification) {
            launched = true
        }

        func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    }

    var body: some Scene {
        Window("AngelLive", id: Self.mainWindowID) {
            if let context = MacUITestBootstrap.context {
                MacHistoryUITestRoot(context: context)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .defaultSize(width: 1024, height: 960)
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)
        .onChange(of: delegate.launched, initial: true) {
            guard delegate.launched else { return }
            // Window 按 ID 唯一，已自动创建时 openWindow 只将已有主窗带到前台。
            openWindow(id: Self.mainWindowID)
            NSApp.activate()
        }

        WindowGroup(for: LiveModel.self) { $room in
            if let context = MacUITestBootstrap.context, let room {
                MacRoomPlaybackDestination(room: room, presentation: .playerWindow)
                    .toolbarVisibility(.hidden, for: .windowToolbar)
                    .environment(context.pluginAvailability)
                    .environment(context.favorite)
                    .environment(context.history)
                    .environment(ToastManager())
                    .environment(StreamBookmarkService.shared)
                    .background(PlayerWindowChromeView(hidesWindowButtons: true, allowsBackgroundDrag: false))
                    .background(WindowTabbingPolicyView())
            }
        }
        .defaultSize(width: 1280, height: 720)
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commands { MacPlayerCommands() }
    }
}

private struct AppearanceDemoApp: App {
    var body: some Scene {
        WindowGroup {
            PlatformAppearanceDemoRoot { page, width in
                NavigationStack {
                    switch page {
                    case .grid:
                        PlatformView { _ in }
                    case .card(let platform):
                        MacPlatformAppearanceCardEditor(platform: platform, gridWidth: width)
                            .navigationTitle(platform.title)
                    case .settings:
                        AppearanceInspectionSettings(gridWidth: width)
                    }
                }
            }
        }
    }
}

private struct AppearanceInspectionSettings: View {
    let gridWidth: CGFloat

    private enum Sheet: String, Identifiable {
        case appearance, translation, sync
        var id: Self { self }
    }

    @State private var sheet: Sheet?

    var body: some View {
        Form {
            Section("同步") {
                MacSettingsSyncLink { sheet = .sync }
            }

            Section("通用设置") {
                MacSettingsAppearanceLinks(
                    appearanceDisabled: false,
                    showAppearance: { sheet = .appearance },
                    showTranslation: { sheet = .translation }
                )
            }
        }
        .formStyle(.grouped)
        .navigationTitle("设置")
        .sheet(item: $sheet) { item in
            switch item {
            case .appearance:
                MacPlatformAppearanceSettingsSheet(gridWidth: gridWidth)
            case .sync:
                Form {
                    Section("配置页外观同步") {
                        MacPlatformAppearanceSyncContent(
                            enabled: .constant(false),
                            masterEnabled: false,
                            isSyncing: false,
                            message: Text("iCloud 总开关已关闭"),
                            syncNow: {}
                        )
                    }
                }
                .formStyle(.grouped)
                .macSettingsPage("同步管理")
                .macSettingsSheetPresentation()
                .frame(minWidth: 600, minHeight: 520)
            case .translation:
                AppEmptyStateView(icon: .languages, tone: .neutral, surface: .overlay,
                                     title: "此设置未载入演示环境")
                    .macSettingsPage("翻译与字幕")
                    .macSettingsSheetPresentation()
            }
        }
    }
}
#endif

private struct MacRefreshCommands: Commands {
    let isDisabled: Bool
    let production: MacProductionServices
    @FocusedValue(\.macPageRefreshAction) private var macPageRefreshAction

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            #if !APPSTORE
            if !isDisabled {
                MacUpdateButton(updater: production.updater)
                Divider()
            }
            #endif
            Button("刷新") {
                macPageRefreshAction?()
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(isDisabled || macPageRefreshAction == nil)
        }
    }
}

#if !DEBUG
@main
#endif
struct AngelLiveMacOSApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @Environment(\.openWindow) private var openWindow
    @State private var production = MacProductionServices()

    private var isUITesting: Bool {
        #if DEBUG
        MacUITestBootstrap.context != nil
        #else
        false
        #endif
    }

    private var isVodDemo: Bool {
        #if DEBUG
        VodDemoSandbox.isEnabled
        #else
        false
        #endif
    }

    @ViewBuilder
    private var mainContent: some View {
        #if DEBUG
        if let context = MacUITestBootstrap.context {
            MacHistoryUITestRoot(context: context)
        } else if isVodDemo {
            switch VodDemoSandbox.current {
            case .success(let sandbox):
                MacVodDemoAppRoot(sandbox: sandbox)
            case .failure:
                AppEmptyStateView(icon: .film, tone: .warning, surface: .page, title: "无法启动点播演示")
            }
        } else {
            productionContent
        }
        #else
        productionContent
        #endif
    }

    private var productionContent: some View {
        ContentView()
            .environment(production.pluginAvailability)
            .environment(production.welcome)
            .environment(production.favorite)
            .environment(production.history)
            .environment(production.toast)
            .environment(StreamBookmarkService.shared)
            .task(id: production.pluginAvailability.hasAvailablePlugins) {
                guard production.pluginAvailability.hasAvailablePlugins else { return }
                await production.pluginSessionRestore.value
            }
            #if !APPSTORE
            .environmentObject(production.updater)
            #endif
    }

    var body: some Scene {
        WindowGroup {
            mainContent
                .frame(minWidth: 800, maxWidth: .infinity, minHeight: 450, maxHeight: .infinity)
        }
        .commands {
            MacPluginManagementCommands()
            MacPlayerCommands()
            CommandGroup(replacing: .appInfo) {
                Button("关于 AngelLive") {
                    openWindow(id: "about")
                }
                .disabled(isUITesting || isVodDemo)
            }
            MacRefreshCommands(isDisabled: isUITesting || isVodDemo, production: production)
            #if DEBUG
            // Debug 菜单 + ⌘⇧D 召出插件控制台,仅 DEBUG 构建可见。
            DevConsoleCommands(isEnabled: !isUITesting && !isVodDemo)
            #endif
        }
        .defaultSize(width: 1024, height: 960)
        #if DEBUG
        // UI tests open this native WindowGroup explicitly with File > New Window.
        // Suppress automatic presentation so each launch owns exactly one window.
        .defaultLaunchBehavior(isUITesting ? .suppressed : (isVodDemo ? .presented : .automatic))
        .restorationBehavior(isUITesting || isVodDemo ? .disabled : .automatic)
        #endif

        Window("关于 AngelLive", id: "about") {
            if !isUITesting && !isVodDemo { MacAboutView() }
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        .commandsRemoved()
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        #if DEBUG
        DevConsoleScene()
        #endif

        WindowGroup(for: LiveModel.self) { $room in
            if !isUITesting, !isVodDemo, let room = room {
                MacRoomPlaybackDestination(room: room, presentation: .playerWindow)
                    .toolbarVisibility(.hidden, for: .windowToolbar)
                    .environment(production.pluginAvailability)
                    .environment(production.favorite)
                    .environment(production.history)
                    .environment(production.toast)
                    .environment(StreamBookmarkService.shared)
                    .roomTitleTranslationHost()
                    .supportDiagnosticsHost(enabled: true)
                    .background(PlayerWindowChromeView(hidesWindowButtons: true, allowsBackgroundDrag: false))
                    .background(WindowTabbingPolicyView())
            }
        }
        // 仅作"首次打开"的提示尺寸 —— 真正强制每次新开都用 16:9 默认值
        // 由 PlayerWindowChromeNSView.viewDidMoveToWindow 内的 setFrame 完成,
        // 避免 macOS 状态恢复把上一次拖大/拖小的尺寸"记住"用到下一个房间。
        .defaultSize(width: 1280, height: 720)
        // .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .commands {
            MacPlayerCommands()
            CommandGroup(replacing: .windowSize) {
                EmptyView()
            }
            CommandGroup(replacing: .windowArrangement) {
                EmptyView()
            }
        }
    }
}

private struct PlayerWindowChromeView: NSViewRepresentable {
    let hidesWindowButtons: Bool
    let allowsBackgroundDrag: Bool

    func makeNSView(context: Context) -> PlayerWindowChromeNSView {
        PlayerWindowChromeNSView(
            hidesWindowButtons: hidesWindowButtons,
            allowsBackgroundDrag: allowsBackgroundDrag
        )
    }

    func updateNSView(_ nsView: PlayerWindowChromeNSView, context: Context) {
        nsView.hidesWindowButtons = hidesWindowButtons
        nsView.allowsBackgroundDrag = allowsBackgroundDrag
        nsView.applyIfPossible()
    }
}

private final class PlayerWindowChromeNSView: NSView {
    var hidesWindowButtons: Bool
    var allowsBackgroundDrag: Bool
    private var previousState: WindowChromeState?

    init(hidesWindowButtons: Bool, allowsBackgroundDrag: Bool) {
        self.hidesWindowButtons = hidesWindowButtons
        self.allowsBackgroundDrag = allowsBackgroundDrag
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyIfPossible()
    }

    /// macOS WindowGroup 会持久化用户拖动后的窗口尺寸,导致下一次开新房间还沿用上次大小。
    /// 这里在首次挂到 window 时把 contentSize 强制重置为 16:9 默认值,在屏幕内居中。
    /// 用户后续拖动不影响当前窗口 —— 只有"新打开"的窗口才会被重置。
    private static let defaultContentSize = NSSize(width: 1280, height: 720)
    private func resetWindowFrameIfNeeded(_ window: NSWindow) {
        guard let screen = window.screen ?? NSScreen.main else { return }
        let target = Self.defaultContentSize
        let contentRect = NSRect(origin: .zero, size: target)
        let frameRect = window.frameRect(forContentRect: contentRect)
        let visible = screen.visibleFrame
        let origin = NSPoint(
            x: visible.midX - frameRect.width / 2,
            y: visible.midY - frameRect.height / 2
        )
        window.setFrame(NSRect(origin: origin, size: frameRect.size), display: true)
    }

    func applyIfPossible() {
        guard let window = window else { return }
        if previousState == nil {
            let closeButton = window.standardWindowButton(.closeButton)
            let miniButton = window.standardWindowButton(.miniaturizeButton)
            let zoomButton = window.standardWindowButton(.zoomButton)
            previousState = WindowChromeState(
                window: window,
                closeHidden: closeButton?.isHidden ?? false,
                miniHidden: miniButton?.isHidden ?? false,
                zoomHidden: zoomButton?.isHidden ?? false,
                isMovableByWindowBackground: window.isMovableByWindowBackground,
                appearance: window.appearance
            )
            // 仅首次挂载时重置 frame,避免每次 SwiftUI 触发 updateNSView 都重置覆盖用户拖动。
            resetWindowFrameIfNeeded(window)
        }
        if let state = previousState {
            window.standardWindowButton(.closeButton)?.isHidden = hidesWindowButtons ? true : state.closeHidden
            window.standardWindowButton(.miniaturizeButton)?.isHidden = hidesWindowButtons ? true : state.miniHidden
            window.standardWindowButton(.zoomButton)?.isHidden = hidesWindowButtons ? true : state.zoomHidden
        }
        window.appearance = NSAppearance(named: .darkAqua)
        window.isMovableByWindowBackground = allowsBackgroundDrag
    }

    // NSView 的释放发生在主线程,isolated deinit 把这一事实告知编译器,
    // 使 deinit 内可同步恢复 main-actor 隔离的窗口状态。
    isolated deinit {
        guard let state = previousState else { return }
        state.window.standardWindowButton(.closeButton)?.isHidden = state.closeHidden
        state.window.standardWindowButton(.miniaturizeButton)?.isHidden = state.miniHidden
        state.window.standardWindowButton(.zoomButton)?.isHidden = state.zoomHidden
        state.window.isMovableByWindowBackground = state.isMovableByWindowBackground
        state.window.appearance = state.appearance
    }
}

private struct WindowChromeState {
    let window: NSWindow
    let closeHidden: Bool
    let miniHidden: Bool
    let zoomHidden: Bool
    let isMovableByWindowBackground: Bool
    let appearance: NSAppearance?
}
