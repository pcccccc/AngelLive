//
//  SimpleLiveTVOSApp.swift
//  SimpleLiveTVOS
//
//  Created by pc on 2023/6/26.
//

import SwiftUI
import AngelLiveDependencies
import AngelLiveCore
import TipKit

@inline(__always)
func print(_ items: Any..., separator: String = " ", terminator: String = "\n") {
#if DEBUG
    let message = items.map { String(describing: $0) }.joined(separator: separator)
    Swift.print(message, terminator: terminator)
#endif
}

private nonisolated enum TVImageCacheSerializer: CacheSerializer {
    case original
    case thumbnail

    var originalDataUsed: Bool { self == .original }

    func data(with image: UIImage, original: Data?) -> Data? {
        if self == .original {
            return original ?? image.kf.frameSource?.data ?? image.kf.gifRepresentation() ?? image.pngData()
        }
        switch image.cgImage?.alphaInfo {
        case .some(.none), .noneSkipFirst, .noneSkipLast:
            return image.jpegData(compressionQuality: 0.9)
        default:
            return image.pngData()
        }
    }

    func image(with data: Data, options: KingfisherParsedOptionsInfo) -> UIImage? {
        WebPProcessor.default.process(item: .data(data), options: options)
    }
}

// Kingfisher's downsampler identifier includes the point size. Its pixels also depend on scaleFactor.
private nonisolated struct TVListDownsampler: ImageProcessor {
    let downsampler: DownsamplingImageProcessor
    let displayScale: CGFloat

    var identifier: String { "\(downsampler.identifier)@\(displayScale)x" }

    func process(item: ImageProcessItem, options: KingfisherParsedOptionsInfo) -> UIImage? {
        downsampler.process(item: item, options: options)
    }
}

extension KFImage {
    static func tvListThumbnail(
        url: URL?,
        size: CGSize,
        displayScale: CGFloat,
        blurRadius: CGFloat? = nil,
        liveType: LiveType? = nil,
        pluginId: String? = nil
    ) -> KFImage {
        // Kingfisher also uses the source key for cached originals. Keep first-frame
        // list requests separate from full-size and animated consumers of the same URL.
        let baseKey = url.map { "tv.list.thumbnail." + $0.cacheKey }
        let policy = liveType.flatMap(PlatformHostBehavior.imageLoadingPolicy(for:))
            ?? pluginId.flatMap(PlatformHostBehavior.imageLoadingPolicy(forPluginId:))
        let image = KFImage.pluginURL(url, cacheKey: baseKey, policy: policy)
        image.options.onlyLoadFirstFrame = true
        let downsampler = TVListDownsampler(
            downsampler: DownsamplingImageProcessor(size: size),
            displayScale: displayScale
        )
        let processor: any ImageProcessor = if let blurRadius {
            downsampler |> BlurImageProcessor(blurRadius: blurRadius)
        } else {
            downsampler
        }
        return image
            .setProcessor(processor)
            .scaleFactor(displayScale)
            .serialize(by: TVImageCacheSerializer.thumbnail)
            .cacheOriginalImage()
            .visibleContentLoadingPolicy()
    }
}

#if DEBUG
@main
@MainActor
private enum SimpleLiveTVOSAppLauncher {
    static func main() {
        if PlaylistGuideDemoFixtures.enabled {
            TVGuideDemoApp.main()
            return
        }
        if PlatformAppearanceDemo.isEnabled {
            AppearanceDemoApp.main()
            return
        }
        if TVUIAuditDemoApp.isEnabled, !VodDemoSandbox.isEnabled {
            TVUIAuditDemoApp.main()
            return
        }
        SimpleLiveTVOSApp.main()
    }
}

private struct AppearanceDemoApp: App {
    var body: some Scene {
        WindowGroup {
            PlatformAppearanceDemoRoot { _, _ in
                TVAppearanceDemoPage()
            }
        }
    }
}
#endif

#if !DEBUG
@main
#endif
struct SimpleLiveTVOSApp: App {

    private let appViewModel: AppState
#if DEBUG
    private let historyTestContext: UITestHistoryContext?
    private let vodDemoSandbox: VodDemoSandbox?
#endif

    init() {
#if DEBUG
        if VodDemoSandbox.isEnabled {
            do {
                let sandbox = try VodDemoSandbox.current.get()
                vodDemoSandbox = sandbox
                historyTestContext = nil
                appViewModel = AppState(vodDemoSandbox: sandbox)
                KSOptions.logLevel = .error
                KSOptions.hudLog = false
                return
            } catch {
                fatalError("Cannot prepare isolated VOD demo")
            }
        }
        vodDemoSandbox = nil
        do {
            if let configuration = try UITestLaunchConfiguration.current() {
                let context = try UITestHistoryContext.prepare(configuration: configuration)
                historyTestContext = context
                appViewModel = AppState(historyTestContext: context)
                return
            }
            historyTestContext = nil
        } catch {
            fatalError("Cannot prepare isolated UI test history: \(error)")
        }
#endif
        appViewModel = AppState()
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
        let bookmarks = appViewModel.bookmarkService
        Task { await bookmarks.syncFromCloud() }
        Task { await PluginSourceKeyService.shared.fetchKeys() }
        // 启动时将 Caches 中的插件同步到 App Group 容器（供 TopShelf 使用）
        Task(priority: .utility) { await PluginAppGroupSync.syncToAppGroupAsync() }

        KSOptions.logLevel = .error
        KSOptions.hudLog = false

        KingfisherManager.shared.defaultOptions += [
            .processor(WebPProcessor.default),
            .cacheSerializer(TVImageCacheSerializer.original)
        ]
        // tvOS 设备存储更紧张,缓存上限更严格
        let imageCache = ImageCache.default
        imageCache.diskStorage.config.sizeLimit = 150 * 1024 * 1024  // 150 MB
        imageCache.diskStorage.config.expiration = .days(3)
        imageCache.memoryStorage.config.totalCostLimit = 128 * 1024 * 1024
        imageCache.memoryStorage.config.countLimit = 384
        imageCache.memoryStorage.config.expiration = .seconds(300)
        imageCache.cleanExpiredDiskCache()

        BugsnagBootstrap.start(platform: .tvOS)

        // 配置 TipKit
        try? Tips.configure([
            .displayFrequency(.immediate),
            .datastoreLocation(.applicationDefault)
        ])
    }

    var body: some Scene {
        WindowGroup {
            rootView
        }
    }

    @ViewBuilder
    private var rootView: some View {
#if DEBUG
        if let vodDemoSandbox {
            TVVodDemoRootView(appViewModel: appViewModel, sandbox: vodDemoSandbox)
                .environment(\.tvBackNavigation, true)
        } else if let historyTestContext {
            Group {
                if PosterDemoPage.current != nil {
                    PosterDemoRoot(context: historyTestContext) { page in
                        Group {
                            let source = page.platform
                            let platform = Platformdescription(title: source.title, pluginId: source.pluginId,
                                                               bigPic: "", smallPic: "", descripiton: "", liveType: source.liveType)
                            switch page {
                            case .list, .dramaList: ListMainView(platform: platform, appViewModel: appViewModel)
                            case .home, .singleHome: TVHomeView(appViewModel: appViewModel, enhancesArtwork: true)
                            case .detail: TVVodContainerView(room: page.room, settings: appViewModel.generalSettingsViewModel) {}
                            case .player: TVShortDramaPlayerView(room: page.room) {}
                            case .favorite, .favoritePushed, .favoriteRootTab:
                                FavoriteMainView(streamTitles: .init(bookmarks: []))
                                    .environment(LiveViewModel(roomListType: .favorite, liveType: .placeholder,
                                                               appViewModel: appViewModel, shouldLoadData: false))
                            case .search, .vodSearch:
                                SearchRoomView(platform: page == .vodSearch ? platform : nil)
                                    .environment(LiveViewModel(roomListType: .search,
                                                               liveType: page == .vodSearch ? page.platform.liveType : .placeholder,
                                                               appViewModel: appViewModel, shouldLoadData: false))
                            case .history: historyPage(historyTestContext)
                            }
                        }
                        .environment(appViewModel)
                    }
                } else {
                    historyPage(historyTestContext)
                }
            }
            .environment(\.tvBackNavigation, true)
        } else {
            productionRoot
        }
#else
        productionRoot
#endif
    }

    #if DEBUG
    private func historyPage(_ context: UITestHistoryContext) -> some View {
        TVHistoryListView(appViewModel: appViewModel, progressStore: context.progress, vodStore: context.vodProgress)
    }
    #endif

    private var productionRoot: some View {
        ContentView(appViewModel: appViewModel)
            .task(id: appViewModel.capabilities.supportsPluginAPICredentials) {
                guard appViewModel.capabilities.supportsPluginAPICredentials else { return }
                await PlatformSessionLiveParseBridge.syncFromPersistedSessionsOnLaunch()
                guard !Task.isCancelled, appViewModel.capabilities.supportsPluginAPICredentials,
                      PlatformCredentialSyncService.shared.iCloudSyncEnabled else { return }
                await PlatformCredentialSyncService.shared.syncAllFromICloud()
            }
            .onOpenURL { url in
                appViewModel.handleDeepLink(url: url)
            }
            .fullScreenCover(isPresented: Binding(
                get: { appViewModel.showDeepLinkPlayer },
                set: { appViewModel.showDeepLinkPlayer = $0 }
            ), onDismiss: {
                if appViewModel.pendingPluginManagementAction != nil {
                    appViewModel.showPluginManagement = true
                }
            }) {
                DeepLinkPlayerView(appViewModel: appViewModel)
                    .preferredColorScheme(.dark)
            }
            .environment(\.tvBackNavigation, true)
            .preferredColorScheme(.dark)
    }
}

#if DEBUG
private struct TVAppearanceDemoPage: View {
    @State private var platforms: PlatformViewModel = {
        let model = PlatformViewModel()
        model.platformInfo = PlatformAppearanceDemo.platforms.map {
            Platformdescription(
                title: $0.title,
                pluginId: $0.pluginId,
                bigPic: $0.bigPic,
                smallPic: $0.smallPic,
                descripiton: $0.descripiton,
                liveType: $0.liveType
            )
        }
        return model
    }()

    @State private var tab = 2

    var body: some View {
        TabView(selection: $tab) {
            Text("推荐")
                .tabItem { Label("推荐", systemImage: "house.fill") }
                .tag(0)

            Text("收藏")
                .tabItem { Label("收藏", systemImage: "star.fill") }
                .tag(1)

            TVPlatformGrid(
                platforms: platforms,
                catalogRevision: 0,
                open: { _ in }
            )
            .tabItem { Label("平台", systemImage: "square.stack.3d.up.fill") }
            .tag(2)

            Text("搜索")
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }
                .tag(3)

            TVPlatformAppearanceControls(platforms: platforms, onClose: { tab = 2 })
                .safeAreaPadding(.horizontal, 80)
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
                .tag(4)
        }
    }
}
#endif
