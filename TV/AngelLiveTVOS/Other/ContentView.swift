//
//  ContentView.swift
//  SimpleLiveTVOS
//
//  Created by pc on 2023/6/26.
//

import SwiftUI
import SharedAssets
import GameController
import Network
import Foundation
import Darwin
import AngelLiveDependencies
import AngelLiveCore

private enum TVHomeRecommendationAvailability {
    case unconfirmed
    case available
    case unavailable
}

struct ContentView: View {
    
    var appViewModel: AppState
    @State private var searchLiveViewModel: LiveViewModel
    var favoriteLiveViewModel: LiveViewModel
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("SimpleLive.Setting.ShowHomeRecommendation") private var showHomeRecommendation = true

    @State private var showPluginSyncPrompt = false
    @State private var showUpdateToast = false
    @State private var updateToastTitle = ""
    @State private var updateToastSuccess = true
    @State private var homeRecommendationAvailability = TVHomeRecommendationAvailability.unconfirmed
    @State private var hasLoadedTopShelfFavorites = false
    private var updateToastOptions: SimpleToastOptions {
        SimpleToastOptions(alignment: presentsFullUI ? .topTrailing : .topLeading, hideAfter: 2.0)
    }

    private var presentsFullUI: Bool {
        appViewModel.pluginAvailability.hasAvailablePlugins
    }

    private var shouldRefreshTopShelfFavorites: Bool {
        presentsFullUI && scenePhase == .active
    }

    private var shouldShowHomeTab: Bool {
        presentsFullUI && showHomeRecommendation && homeRecommendationAvailability != .unavailable
    }

    private var tabSelection: Binding<Int> {
        Binding(
            get: {
                if !presentsFullUI, appViewModel.selection == 2 { return 1 }
                return !shouldShowHomeTab && appViewModel.selection == 4 ? 0 : appViewModel.selection
            },
            set: { appViewModel.selection = $0 }
        )
    }

    init(appViewModel: AppState) {
        self.appViewModel = appViewModel
        self.searchLiveViewModel = LiveViewModel(roomListType: .search, liveType: .placeholder, appViewModel: appViewModel)
        self.favoriteLiveViewModel = LiveViewModel(roomListType: .favorite, liveType: .placeholder, appViewModel: appViewModel)
    }
    
    var body: some View {

        @Bindable var contentVM = appViewModel

        rootTabView(selection: tabSelection)
        .environment(appViewModel.consentService)
        .platformAPICredentialLifecycle(enabled: presentsFullUI)
        .roomTitleTranslationHost(enabled: presentsFullUI)
        .supportDiagnosticsHost(enabled: presentsFullUI)
        // 收藏增量结果只通过 listVersion 发布 Top Shelf，不能反过来重启网络同步。
        .task(id: shouldRefreshTopShelfFavorites) {
            guard presentsFullUI, scenePhase == .active else { return }

            // 本地缓存可在完整同步前恢复 Top Shelf；空缓存不应覆盖已有共享快照。
            if appViewModel.favoriteViewModel.roomList.isEmpty {
                let cachedFavorites =  await FavoriteLocalStore.shared.load()
                guard !Task.isCancelled, presentsFullUI, scenePhase == .active else { return }
                if !cachedFavorites.isEmpty {
                    TopShelfManager.publish(favorites: cachedFavorites)
                }
            } else {
                TopShelfManager.publish(favorites: appViewModel.favoriteViewModel.roomList)
            }

            await appViewModel.favoriteViewModel.syncWithActor()
            guard !Task.isCancelled, presentsFullUI, scenePhase == .active else { return }
            hasLoadedTopShelfFavorites = true
            TopShelfManager.publish(favorites: appViewModel.favoriteViewModel.roomList)
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard presentsFullUI, hasLoadedTopShelfFavorites else { return }
            guard newPhase == .inactive || newPhase == .background else { return }
            TopShelfManager.publish(favorites: appViewModel.favoriteViewModel.roomList)
        }
        .onChange(of: presentsFullUI) { wasFullUI, isFullUI in
            guard wasFullUI, !isFullUI else { return }
            hasLoadedTopShelfFavorites = false
            TopShelfManager.publish(favorites: [])
        }
        .onChange(of: presentsFullUI && !showHomeRecommendation, initial: true) { _, prefersFavorites in
            guard prefersFavorites, appViewModel.selection == 4 else { return }
            appViewModel.selection = 0
        }
        .onChange(of: appViewModel.favoriteViewModel.listVersion) { _, _ in
            guard presentsFullUI, hasLoadedTopShelfFavorites else { return }
            TopShelfManager.publish(favorites: appViewModel.favoriteViewModel.roomList)
        }
        .onChange(of: appViewModel.selection) { _, selection in
            guard presentsFullUI else { return }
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
            guard presentsFullUI else { return }
            searchLiveViewModel = LiveViewModel(roomListType: .search, liveType: .placeholder, appViewModel: appViewModel)
        }
        .onAppear {
            Task {
                // 启动时拉取 key 映射（后台静默，不阻塞 UI）
                Task { await PluginSourceKeyService.shared.fetchKeys() }
                await appViewModel.pluginAvailability.checkAvailability()
                updateHomeRecommendationAvailability()

                // 无本地插件时，检查 CloudKit 是否有已保存的插件源
                if !appViewModel.pluginAvailability.hasAvailablePlugins {
                    await appViewModel.pluginSourceSyncService.checkCloudForSources()
                    if appViewModel.pluginSourceSyncService.hasSyncedSources {
                        showPluginSyncPrompt = true
                    }
                }
            }
        }
        .task(id: appViewModel.pluginAvailability.hasCheckedAvailability, priority: .utility) {
            let availability = appViewModel.pluginAvailability
            let manager = appViewModel.pluginSourceManager
            guard availability.hasCheckedAvailability, availability.hasAvailablePlugins, !manager.sourceURLs.isEmpty else { return }

            // 让首页和收藏先渲染，再检查插件更新。
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, availability.hasAvailablePlugins, !manager.sourceURLs.isEmpty else { return }
            await manager.refreshAvailableUpdates()
            guard !Task.isCancelled, availability.hasAvailablePlugins, !manager.isManagementBusy else { return }

            let updatableIds = availability.installedPluginIds.filter { manager.canAttemptSilentUpdate(for: $0) }
            guard !updatableIds.isEmpty else { return }
            presentUpdateToast(success: true, title: "有 \(updatableIds.count) 个插件需要更新，正在更新...")
            let successCount = await manager.updateAllPlugins(
                pluginIds: updatableIds, allowInteractiveConsent: false
            )
            let succeededIds = manager.updateBatch.succeededPluginIds
            let failedIds = manager.updateBatch.failedPluginIds
            if failedIds.isEmpty { manager.updateBatch.clearResult() }

            if !succeededIds.isEmpty {
                await availability.refreshAfterPluginUpdates(updatedPluginIds: succeededIds)
                updateHomeRecommendationAvailability()
                if !Task.isCancelled {
                    presentUpdateToast(success: true, title: "\(successCount) 个插件已更新完成")
                }
            } else if !failedIds.isEmpty, !Task.isCancelled {
                presentUpdateToast(success: false, title: "插件更新失败")
            }
        }
        .alert("检测到云端插件", isPresented: $showPluginSyncPrompt) {
            Button("一键安装") {
                // 先打开 cover,等 TVPluginManagementView mount 后由它的 .task 自动跑 performOneClickInstall。
                // 不在这里直接调,是为了让 consent alert 走 cover 内的绑定,避免双 alert 冲突。
                appViewModel.pendingPluginManagementAction = .oneClickInstall
                appViewModel.showPluginManagement = true
            }
            Button("取消", role: .cancel) {
                appViewModel.pluginSourceSyncService.dismissPrompt()
            }
        } message: {
            Text("检测到您已在其他设备安装过插件，是否一键安装？")
        }
        // consent alert 不在这里挂 —— 改由 TVPluginManagementView 内部统一处理,
        // 所有触发 consent 的路径都通过 showPluginManagement 先把 cover 打开。
        .fullScreenCover(isPresented: $contentVM.showPluginManagement) {
            Group {
                if presentsFullUI {
                    TVFullPluginManagementView(
                        pluginSourceManager: appViewModel.pluginSourceManager,
                        pluginAvailability: appViewModel.pluginAvailability,
                        onClose: { contentVM.showPluginManagement = false }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.ultraThinMaterial)
                    .environment(appViewModel)
                    .environment(appViewModel.consentService)
                } else {
                    TVPluginManagementView(
                        pluginSourceManager: appViewModel.pluginSourceManager,
                        pluginAvailability: appViewModel.pluginAvailability
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.ultraThinMaterial)
                    .environment(appViewModel)
                    .environment(appViewModel.consentService)
                    .onExitCommand {
                        contentVM.showPluginManagement = false
                    }
                }
            }
        }
        .overlay {
            if appViewModel.pluginSourceSyncService.isInstalling {
                cloudInstallProgressOverlay
            }
        }
        .simpleToast(isPresented: $showUpdateToast, options: updateToastOptions) {
            if presentsFullUI {
                updateToastLabel
                    .foregroundStyle(.primary)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: TVPluginLayout.cornerRadius))
                    .padding(.top, 36)
                    .padding(.trailing, 48)
            } else {
                updateToastLabel
                    .background(.black.opacity(0.6))
                    .foregroundColor(.white)
                    .cornerRadius(10)
            }
        }
        .onPlayPauseCommand(perform: {
            if contentVM.selection == 0 {
                NotificationCenter.default.post(name: SimpleLiveNotificationNames.favoriteRefresh, object: nil)
            }
        })
        .onChange(of: appViewModel.pluginAvailability.installedPluginIds) { oldIds, installedIds in
            updateHomeRecommendationAvailability()
            // 从无插件变为有插件时，主动触发收藏同步
            if oldIds.isEmpty && !installedIds.isEmpty {
                Task {
                    await appViewModel.favoriteViewModel.syncWithActor()
                }
            }
            if installedIds.isEmpty, contentVM.selection == 2 {
                contentVM.selection = 1
            }
        }
        .onChange(of: appViewModel.pluginAvailability.catalogRevision) { _, _ in
            let catalogChanged = appViewModel.favoriteViewModel.updateFavoriteRefreshCatalog(SandboxPluginCatalog.installedPluginMap())
            if catalogChanged, presentsFullUI {
                Task { await appViewModel.favoriteViewModel.syncWithActor() }
            }
            updateHomeRecommendationAvailability()
        }
        .onChange(of: appViewModel.pluginAvailability.isChecking) { _, isChecking in
            if !isChecking {
                updateHomeRecommendationAvailability()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: SimpleLiveNotificationNames.navigateToSettings)) { _ in
            contentVM.selection = 3
        }
        .fullUIArcLoadingStyle(isEnabled: presentsFullUI)
        
//        .simpleToast(isPresented: $contentVM.showToast, options: appViewModel.toastOptions) {
//            VStack(alignment: .leading) {
//                Label("提示", systemImage: appViewModel.toastTypeIsSuccess ? "checkmark.circle" : "xmark.circle")
//                    .font(.headline.bold())
//                Text(appViewModel.toastTitle)
//            }
//            .padding()
//            .background(.black.opacity(0.6))
//            .foregroundColor(Color.white)
//            .cornerRadius(10)
//        }
    }

    @ViewBuilder
    private func rootTabView(selection: Binding<Int>) -> some View {
        if #available(tvOS 18.0, *), presentsFullUI {
            appTabView(selection: selection)
                .tabViewStyle(.sidebarAdaptable)
        } else {
            NavigationView {
                appTabView(selection: selection)
            }
        }
    }

    private func appTabView(selection: Binding<Int>) -> some View {
        TabView(selection: selection) {
            if shouldShowHomeTab {
                TVHomeView(appViewModel: appViewModel, enhancesArtwork: presentsFullUI)
                    .apiCredentialContentIdentity()
                    .tabItem {
                        Label("推荐", systemImage: "house.fill")
                    }
                    .tag(4)
                    .environment(appViewModel.pluginAvailability)
                    .environment(appViewModel)
            }

            if presentsFullUI {
                FavoriteMainView()
                    .tabItem {
                        if appViewModel.favoriteViewModel.isLoading || appViewModel.favoriteViewModel.cloudReturnError {
                            Label(
                                "收藏",
                                systemImage: appViewModel.favoriteViewModel.isLoading
                                    ? "arrow.triangle.2.circlepath.icloud"
                                    : appViewModel.favoriteViewModel.cloudKitReady
                                        ? "checkmark.icloud"
                                        : "exclamationmark.icloud"
                            )
                            .contentTransition(.symbolEffect(.replace))
                        } else {
                            Label("收藏", systemImage: "star.fill")
                        }
                    }
                    .tag(0)
                    .environment(favoriteLiveViewModel)
                    .environment(appViewModel)
            } else {
                TVShellFavoriteView()
                    .tabItem {
                        Text("收藏")
                    }
                    .tag(0)
                    .environment(appViewModel)
            }

            PlatformView()
                .tabItem {
                    if presentsFullUI {
                        Label("配置", systemImage: "square.stack.3d.up.fill")
                    } else {
                        Text("配置")
                    }
                }
                .tag(1)
                .environment(appViewModel)

            if presentsFullUI {
                SearchRoomView()
                    .apiCredentialContentIdentity()
                    .tabItem {
                        Label("搜索", systemImage: "magnifyingglass")
                    }
                    .tag(2)
                    .environment(searchLiveViewModel)
                    .environment(appViewModel)
            }

            SettingView()
                .tabItem {
                    if presentsFullUI {
                        Label("设置", systemImage: "gearshape.fill")
                    } else {
                        Text("设置")
                    }
                }
                .tag(3)
                .environment(appViewModel)
        }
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

    @MainActor
    private func updateHomeRecommendationAvailability() {
        guard appViewModel.pluginAvailability.hasCheckedAvailability else {
            homeRecommendationAvailability = .unconfirmed
            return
        }

        let supportsHomeFeed = SandboxPluginCatalog
            .availablePlatforms(installedPluginIds: appViewModel.pluginAvailability.installedPluginIds)
            .contains { platform in
                PlatformCapability.supports(.homeFeed, for: platform.liveType)
            }

        if supportsHomeFeed {
            homeRecommendationAvailability = .available
        } else {
            if appViewModel.selection == 4 {
                appViewModel.selection = 0
            }
            homeRecommendationAvailability = .unavailable
        }
    }

    // MARK: - 云端一键安装进度

    private var cloudInstallProgressOverlay: some View {
        ZStack {
            Color.black.opacity(0.4)
                .ignoresSafeArea()

            VStack(spacing: 24) {
                ProgressView()
                    .fullUIArcLoadingStyle(isEnabled: presentsFullUI, size: 64, lineWidth: 2.5)
                    .scaleEffect(presentsFullUI ? 1 : 2)

                if let message = appViewModel.pluginSourceSyncService.installStatusMessage {
                    Text(message)
                        .font(.title3)
                        .foregroundStyle(.white)
                }

                if appViewModel.pluginSourceManager.installTotalCount > 0 {
                    Text("\(appViewModel.pluginSourceManager.installCompletedCount)/\(appViewModel.pluginSourceManager.installTotalCount)")
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
            .padding(48)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
        }
        .transition(.opacity)
        .animation(.easeInOut(duration: 0.25), value: appViewModel.pluginSourceSyncService.isInstalling)
    }
}
