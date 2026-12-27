//
//  ContentView.swift
//  SimpleLiveTVOS
//
//  Created by pc on 2023/6/26.
//

import SwiftUI
import Combine
import AngelLiveDependencies
import AngelLiveCore
import AngelLiveDiagnosticsUI
import SharedAssets

extension SimpleLiveNotificationNames {
    static let homeRefresh = Notification.Name("SimpleLive.Home.Refresh")
}

struct ContentView: View {

    let appViewModel: AppState
    @State private var searchLiveViewModel: LiveViewModel
    @State private var favoriteLiveViewModel: LiveViewModel
    @State private var platforms = PlatformViewModel()
    @State private var nativeSourceRevision: UInt = 0
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showManagementAfterAdding = false
    @State private var showPluginSyncPrompt = false
    @State private var showUpdateToast = false
    @State private var updateToastTitle = ""
    @State private var updateToastSuccess = true
    @State private var hasLoadedTopShelfFavorites = false
    @State private var lastTopShelfSyncAt: Date?
    private static let topShelfSyncCooldown: TimeInterval = 300
    private let updateToastOptions = SimpleToastOptions(alignment: .topTrailing, hideAfter: 2.0)

    private var capabilities: ApplicationCapabilities { appViewModel.capabilities }

    private var tabSelection: Binding<Int> {
        Binding(
            get: {
                switch appViewModel.selection {
                case 4 where !capabilities.hasHomeFeed: return 0
                case 2 where !capabilities.supportsSearch: return 1
                default: return appViewModel.selection
                }
            },
            set: { appViewModel.selection = $0 }
        )
    }

    private struct CatalogRevision: Equatable {
        let plugins: UInt
        let nativeSources: UInt
    }

    private var catalogRevision: CatalogRevision {
        CatalogRevision(plugins: appViewModel.pluginAvailability.catalogRevision, nativeSources: nativeSourceRevision)
    }

    private var streamTitles: TVDirectStreamTitles {
        TVDirectStreamTitles(bookmarks: appViewModel.bookmarkService.bookmarks)
    }

    private var shouldRunStartupUpdater: Bool {
        appViewModel.pluginAvailability.hasCheckedAvailability && capabilities.supportsPluginSilentUpdates
    }

    private var canRestoreCloudPlugins: Bool {
        capabilities.supportsCloudPluginRestorePrompt && appViewModel.pluginSourceSyncService.hasSyncedSources
            && !appViewModel.showPluginManagement && !appViewModel.isAddingSource
            && !showManagementAfterAdding && appViewModel.pendingPluginManagementAction == nil
            && !appViewModel.showDeepLinkPlayer && !appViewModel.pluginSourceSyncService.isInstalling
    }

    init(appViewModel: AppState) {
        self.appViewModel = appViewModel
        self.searchLiveViewModel = LiveViewModel(roomListType: .search, liveType: .placeholder, appViewModel: appViewModel)
        self.favoriteLiveViewModel = LiveViewModel(roomListType: .favorite, liveType: .placeholder, appViewModel: appViewModel)
    }

    var body: some View {
        @Bindable var contentVM = appViewModel
        rootTabView
            .environment(appViewModel)
            .environment(appViewModel.consentService)
            .platformAPICredentialLifecycle(enabled: capabilities.supportsPluginAPICredentials)
            .roomTitleTranslationHost(enabled: true)
            .supportDiagnosticsHost(enabled: true)
            .task {
                await PlaylistInstanceStore.shared.warmUp()
                guard !Task.isCancelled else { return }
                appViewModel.refreshCapabilities()
                await appViewModel.historyViewModel.migrateStandaloneHistoryIfNeeded()
            }
            .task {
                guard !appViewModel.pluginAvailability.hasCheckedAvailability else { return }
                await appViewModel.pluginAvailability.checkAvailability()
                guard !Task.isCancelled, capabilities.supportsCloudPluginRestorePrompt else { return }
                await appViewModel.pluginSourceSyncService.checkCloudForSources()
            }
            .task(id: appViewModel.pluginAvailability.catalogRevision) {
                await appViewModel.refreshHomeFeedAvailability()
            }
            .task(id: catalogRevision) { await refreshCatalog() }
            .onReceive(
                NotificationCenter.default.publisher(for: .directStreamsDidChange)
                    .merge(with: NotificationCenter.default.publisher(for: .playlistInstancesDidChange))
                    .receive(on: RunLoop.main)
            ) { notification in
                if notification.name == .directStreamsDidChange,
                   (notification.userInfo?[Notification.Name.directStreamCatalogChangedKey] as? Bool) == false {
                    return
                }
                nativeSourceRevision &+= 1
            }
            .task(id: shouldRunStartupUpdater, priority: .utility) {
                guard shouldRunStartupUpdater else { return }
                await runStartupUpdater()
            }
            .onChange(of: canRestoreCloudPlugins, initial: true) { _, canRestore in
                showPluginSyncPrompt = canRestore
            }
            .alert("检测到云端订阅源", isPresented: $showPluginSyncPrompt) {
                Button("一键安装") {
                    guard capabilities.supportsCloudPluginRestorePrompt else { return }
                    appViewModel.pendingPluginManagementAction = .oneClickInstall
                    appViewModel.showPluginManagement = true
                }
                Button("取消", role: .cancel) {
                    appViewModel.pluginSourceSyncService.dismissPrompt()
                }
            } message: {
                Text("是否从其他设备保存的订阅源安装插件？")
            }
            // Both presenters stay mounted as tabs and the source catalog change.
            .fullScreenCover(isPresented: $contentVM.isAddingSource, onDismiss: finishAddingSource) {
                TVPluginSourceInputView(onAdded: { showManagementAfterAdding = true })
                    .environment(appViewModel)
            }
            .fullScreenCover(isPresented: $contentVM.showPluginManagement) {
                TVPluginManagementView(
                    pluginSourceManager: appViewModel.pluginSourceManager,
                    pluginAvailability: appViewModel.pluginAvailability,
                    onClose: { contentVM.showPluginManagement = false }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .environment(appViewModel)
                .environment(appViewModel.consentService)
                .onAppear { SupportDiagnosticsService.shared.recordAction(.openedPluginManagement) }
            }
            .overlay {
                if appViewModel.pluginSourceSyncService.isInstalling {
                    cloudInstallProgressOverlay
                }
            }
            .simpleToast(isPresented: $showUpdateToast, options: updateToastOptions) {
                updateToastLabel
                    .foregroundStyle(.primary)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: TVPluginLayout.cornerRadius))
                    .padding(.top, TVLayout.verticalSafeArea)
                    .padding(.trailing, TVLayout.horizontalSafeArea)
            }
            .onPlayPauseCommand(perform: handlePlayPause)
            .arcLoadingStyle(isEnabled: true)
    }

    private func finishAddingSource() {
        // Subscriptions still need the existing install and consent flow.
        guard showManagementAfterAdding || appViewModel.pendingPluginManagementAction != nil else { return }
        showManagementAfterAdding = false
        appViewModel.showPluginManagement = true
    }

    private func handlePlayPause() {
        guard scenePhase == .active, !appViewModel.showPluginManagement, !appViewModel.isAddingSource,
              !showPluginSyncPrompt, !appViewModel.pluginSourceSyncService.isInstalling,
              !appViewModel.showDeepLinkPlayer else { return }
        switch appViewModel.selection {
        case 4 where capabilities.hasHomeFeed:
            NotificationCenter.default.post(name: SimpleLiveNotificationNames.homeRefresh, object: nil)
        case 0:
            NotificationCenter.default.post(name: SimpleLiveNotificationNames.favoriteRefresh, object: nil)
        default:
            break
        }
    }

    private func refreshCatalog() async {
        let revision = catalogRevision
        appViewModel.refreshCapabilities()
        let catalog = await PlatformViewModel.readCatalog(
            installedPluginIds: appViewModel.pluginAvailability.installedPluginIds
        )
        guard !Task.isCancelled, revision == catalogRevision else { return }
        if platforms.platformInfo != catalog.platforms {
            platforms.platformInfo = catalog.platforms
        }
        if appViewModel.favoriteViewModel.updateFavoriteRefreshCatalog(catalog.installedPlugins),
           appViewModel.favoriteViewModel.shouldSync(reason: .catalogChanged) {
            await appViewModel.favoriteViewModel.syncWithActor(reason: .catalogChanged)
        }
    }

    private func runStartupUpdater() async {
        await PluginSilentStartupUpdater.run(
            availability: appViewModel.pluginAvailability,
            manager: appViewModel.pluginSourceManager,
            onStart: { presentUpdateToast(success: true, title: "有 \($0) 个插件需要更新，正在更新…") },
            onRefresh: { Task { await PluginAppGroupSync.syncToAppGroupAsync() } },
            onSuccess: { presentUpdateToast(success: true, title: "\($0) 个插件已更新完成") },
            onFailure: { presentUpdateToast(success: false, title: "插件更新失败") }
        )
    }

    private var rootTabView: some View {
        let isInstalling = appViewModel.pluginSourceSyncService.isInstalling
        return Group {
            if #available(tvOS 18.0, *) {
                appTabView.tabViewStyle(.sidebarAdaptable)
            } else {
                NavigationView { appTabView }
            }
        }
        .disabled(isInstalling)
        .allowsHitTesting(!isInstalling)
        .accessibilityHidden(isInstalling)
        // 只在收藏内容或直链名称变化时更新 Top Shelf，不因播放时间变化重启网络同步。
        .task(id: scenePhase == .active) { await refreshTopShelfFavorites() }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background {
                Task { await flushPendingWrites() }
            }
            guard hasLoadedTopShelfFavorites, newPhase == .inactive || newPhase == .background else { return }
            TopShelfManager.publish(favorites: appViewModel.favoriteViewModel.liveRoomList)
        }
        .onChange(of: appViewModel.favoriteViewModel.listVersion) { _, _ in
            guard hasLoadedTopShelfFavorites else { return }
            TopShelfManager.publish(favorites: appViewModel.favoriteViewModel.liveRoomList)
        }
        .onChange(of: streamTitles) { _, _ in
            guard hasLoadedTopShelfFavorites else { return }
            TopShelfManager.publish(favorites: appViewModel.favoriteViewModel.liveRoomList)
        }
        .onChange(of: appViewModel.selection) { _, selection in
            appViewModel.rememberTab(selection)
            let action: SupportDiagnosticAction
            switch selection {
            case 0: action = .openedFavorites
            case 1: action = .openedPlatform
            case 2: action = .openedSearch
            case 3: action = .openedSettings
            default: action = .openedHome
            }
            SupportDiagnosticsService.shared.recordAction(action)
        }
        .onChange(of: PlatformAPITokenService.shared.contentRevision) { _, _ in
            guard capabilities.supportsPluginAPICredentials else { return }
            searchLiveViewModel = LiveViewModel(roomListType: .search, liveType: .placeholder, appViewModel: appViewModel)
        }
        .onReceive(NotificationCenter.default.publisher(for: SimpleLiveNotificationNames.navigateToSettings)) { _ in
            appViewModel.selection = 3
        }
    }

    private func refreshTopShelfFavorites() async {
        guard scenePhase == .active else { return }
        let favorites = appViewModel.favoriteViewModel
        // 本地缓存可在完整同步前恢复 Top Shelf，空缓存不应覆盖已有共享快照。
        if favorites.roomList.isEmpty {
            let version = favorites.listVersion
            let cachedFavorites = await FavoriteLocalStore.shared.load()
            guard !Task.isCancelled, scenePhase == .active else { return }
            if version == favorites.listVersion, !cachedFavorites.isEmpty {
                TopShelfManager.publish(favorites: cachedFavorites)
            }
        } else {
            TopShelfManager.publish(favorites: favorites.liveRoomList)
        }

        let cooldownElapsed = lastTopShelfSyncAt.map {
            Date().timeIntervalSince($0) >= Self.topShelfSyncCooldown
        } ?? true
        let syncReason: FavoriteAutoRefreshReason = hasLoadedTopShelfFavorites ? .foregroundReturn : .coldStart
        if cooldownElapsed, favorites.shouldSync(reason: syncReason) {
            await favorites.syncWithActor(reason: syncReason)
            guard !Task.isCancelled, scenePhase == .active else { return }
            lastTopShelfSyncAt = Date()
        }
        hasLoadedTopShelfFavorites = true
        TopShelfManager.publish(favorites: favorites.liveRoomList)
    }

    private var appTabView: some View {
        TabView(selection: tabSelection) {
            if capabilities.hasHomeFeed {
                TVHomeView(appViewModel: appViewModel, enhancesArtwork: true)
                    .apiCredentialContentIdentity()
                    .tabItem { Label("推荐", systemImage: "house.fill") }
                    .tag(4)
                    .environment(appViewModel.pluginAvailability)
            }

            FavoriteMainView(streamTitles: streamTitles)
                .tabItem { Label("收藏", systemImage: "star.fill") }
                .tag(0)
                .environment(favoriteLiveViewModel)

            PlatformView(platforms: platforms)
                .tabItem { Label("平台", systemImage: "square.stack.3d.up.fill") }
                .tag(1)

            if capabilities.supportsSearch {
                SearchRoomView()
                    .apiCredentialContentIdentity()
                    .tabItem { Label("搜索", systemImage: "magnifyingglass") }
                    .tag(2)
                    .environment(searchLiveViewModel)
            }

            SettingView(appearancePlatforms: platforms, playlistArtworkRevision: nativeSourceRevision)
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
                .tag(3)
        }
    }

    private func flushPendingWrites() async {
        await appViewModel.historyViewModel.flush()
        do { try await PlatformAppearanceStore.shared.flush() }
        catch { Logger.warning("Failed to flush platform appearance.", category: .app) }
        do { try await ShortDramaProgressStore.shared.flushPendingWrites() }
        catch { Logger.warning("Failed to flush short drama progress.", category: .app) }
        do { try await VodProgressStore.shared.flushPendingWrites() }
        catch { Logger.warning("Failed to flush on-demand progress.", category: .app) }
    }

    private var updateToastLabel: some View {
        VStack(alignment: .leading) {
            Label("提示", systemImage: updateToastSuccess ? "checkmark.circle" : "xmark.circle")
                .font(.headline.bold())
            Text(updateToastTitle)
        }
        .padding()
    }

    @MainActor
    private func presentUpdateToast(success: Bool, title: String) {
        updateToastSuccess = success
        updateToastTitle = title
        showUpdateToast = true
    }

    // MARK: - 云端一键安装进度

    private var cloudInstallProgressOverlay: some View {
        ZStack {
            Color.black.opacity(0.4)
                .ignoresSafeArea()

            VStack(spacing: 24) {
                ProgressView()
                    .arcLoadingStyle(isEnabled: true, size: 64, lineWidth: 2.5)

                if let message = appViewModel.pluginSourceSyncService.installStatusMessage {
                    Text(message)
                        .font(.title3)
                        .foregroundStyle(.white)
                }

                if appViewModel.pluginSourceManager.installTotalCount > 0 {
                    Text("\(appViewModel.pluginSourceManager.installCompletedCount)/\(appViewModel.pluginSourceManager.installTotalCount)")
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
            .padding(48)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 24))
        }
        .transition(.opacity)
        .animation(TVMotion.detailCrossfade(reduceMotion: reduceMotion),
                   value: appViewModel.pluginSourceSyncService.isInstalling)
    }
}
