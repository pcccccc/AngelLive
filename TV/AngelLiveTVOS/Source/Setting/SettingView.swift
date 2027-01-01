//
//  SettingView.swift
//  SimpleLiveTVOS
//
//  Created by pangchong on 2023/11/22.
//

import SwiftUI
import AngelLiveCore
import AngelLiveDiagnosticsUI
import AngelLiveDependencies
import Combine
import Kingfisher
import SharedAssets

extension Int: @retroactive Identifiable {
    public var id: Int { self }
}

struct SettingView: View {

    let appearancePlatforms: PlatformViewModel
    let playlistArtworkRevision: UInt

    private static let titles = ["账号管理", "来源管理", "通用设置", "弹幕设置", "数据同步", "历史记录", "开源许可", "清除缓存", "关于", "问题诊断与反馈", "翻译与字幕", "播放时间轴", "赞助商"]
    private static let sponsorsIndex = 12
    private static let platformAppearanceIndex = 13
    private static let menuIcons: [Int: (icon: KubaiIconName, palette: AngelLiveSettingIconPalette)] = [
        0: (.userCheck, .brandCoralChecked),
        1: (.puzzle, .mintTeal),
        2: (.sliders, .systemBlue),
        3: (.messageSquare, .messageGreen),
        4: (.cloudSync, .skyCyan),
        5: (.history, .amberOrange),
        6: (.fileText, .violet),
        7: (.trash, .coralRed),
        8: (.info, .royalBlue),
        9: (.activity, .tangerine),
        10: (.languages, .indigo),
        11: (.clock, .steelBlue),
        sponsorsIndex: (.heart, .rosePink),
        platformAppearanceIndex: (.sparkles, .brandCoral)
    ]
    private static let menuGroups: [(title: String, indices: [Int])] = [
        ("账号与扩展", [0, 1, 4, 5]),
        ("播放与外观", [platformAppearanceIndex, 2, 3, 10]),
        ("存储与调试", [9, 11, 7]),
        ("关于", [sponsorsIndex, 6, 8])
    ]
    @State private var selectedIndex: Int? = nil
    @State private var fullScreenIndex: Int? = nil
    @State private var lastFocusedIndex: Int?
    @StateObject var settingStore = SettingStore()
    @ObservedObject private var syncService = PlatformCredentialSyncService.shared
    @State private var supportDiagnosticsService = SupportDiagnosticsService.shared
    @Environment(AppState.self) var appViewModel
    @Environment(\.supportDiagnosticsEnabled) private var supportDiagnosticsEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedIndex: Int?
    @State private var previewIndex: Int?
    @State private var licenseSummary = "正在读取开源许可…"
    @State private var cacheSizeText: String = "计算中..."
    @State private var isClearingCache = false
    @State private var showClearCacheConfirm = false

    // 需要在右侧半屏显示的页面索引
    private var halfScreenIndices: Set<Int> { [0, 2, 3, 4, 10, Self.platformAppearanceIndex] }

    var body: some View {
        settingsContent
            .fullScreenCover(item: $fullScreenIndex, onDismiss: restoreFullScreenFocus) { index in
                fullScreenContentView(for: index)
            }
            .onChange(of: appViewModel.capabilities.supportsPluginAccounts) { _, supported in
                if !supported, selectedIndex == 0 { closeHalfScreen() }
            }
            .onChange(of: appViewModel.showPluginManagement) { _, presented in
                if !presented, appViewModel.selection == 3 { restoreFullScreenFocus() }
            }
            .task {
                await refreshCacheSize()
            }
            .alert(
                "确认清除所有缓存?",
                isPresented: $showClearCacheConfirm
            ) {
                Button("取消", role: .cancel) {}
                Button("清除", role: .destructive) {
                    Task { await clearAllCaches() }
                }
            } message: {
                Text("将清理图片缓存、旧版本和网络临时文件，保留收藏与登录状态。")
            }
    }

    private var settingsContent: some View {
        HStack(spacing: TVLayout.gridCardSpacing) {
            ZStack {
                preview(for: activePreviewIndex)
                    .id(activePreviewIndex)
                    .transition(.tvDetailCrossfadeTransition(reduceMotion: reduceMotion))
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .padding(.vertical, TVLayout.verticalSafeArea)
            .animation(TVMotion.detailCrossfade(reduceMotion: reduceMotion), value: activePreviewIndex)

            ZStack(alignment: .topLeading) {
                if let selectedIndex {
                    halfScreenContentView(for: selectedIndex)
                        .transition(.tvSettingsSubpage(isDetail: true, reduceMotion: reduceMotion))
                } else {
                    settingsMenu
                        .transition(.tvSettingsSubpage(isDetail: false, reduceMotion: reduceMotion))
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .animation(TVMotion.panelSubpage(reduceMotion: reduceMotion), value: selectedIndex)
        }
        .padding(.horizontal, TVLayout.horizontalSafeArea)
        .background { TVCanvasBackground() }
        .ignoresSafeArea(.container)
    }

    private var preferredMenuIndex: Int {
        if let lastFocusedIndex, shouldShowMenuItem(lastFocusedIndex) { return lastFocusedIndex }
        return shouldShowMenuItem(0) ? 0 : 1
    }

    private var activePreviewIndex: Int {
        if let selectedIndex { return selectedIndex }
        if let fullScreenIndex { return fullScreenIndex }
        if let index = previewIndex, shouldShowMenuItem(index) { return index }
        return preferredMenuIndex
    }

    private var settingsMenu: some View {
        ScrollViewReader { proxy in
            TVSettingsColumn {
                ForEach(Self.menuGroups, id: \.title) { group in
                    TVSettingsGroup(title: group.title) {
                        ForEach(group.indices.filter { shouldShowMenuItem($0) }, id: \.self) { index in
                            settingsMenuRow(index)
                                .id(index)
                        }
                    }
                }
            }
            .defaultFocus($focusedIndex, preferredMenuIndex)
            .onAppear {
                // 从半屏子页返回时菜单会重新挂载，先让原入口回到可见区域。
                guard lastFocusedIndex != nil, fullScreenIndex == nil else { return }
                let target = preferredMenuIndex
                proxy.scrollTo(target, anchor: .center)
                focusedIndex = target
            }
        }
    }

    private func settingsMenuRow(_ index: Int) -> some View {
        Button {
            lastFocusedIndex = focusedIndex ?? index
            previewIndex = index
            if index == 1 {
                appViewModel.showPluginManagement = true
            } else if index == 7 {
                showClearCacheConfirm = true
            } else if halfScreenIndices.contains(index) {
                selectedIndex = index
            } else {
                fullScreenIndex = index
            }
        } label: {
            MenuRowLabel(index: index, title: menuTitle(for: index), status: rowStatus(for: index),
                         isClearingCache: index == 7 && isClearingCache) {
                guard focusedIndex == index, selectedIndex == nil, fullScreenIndex == nil else { return }
                previewIndex = index
            }
        }
        .buttonStyle(TVSettingButtonStyle())
        .focusEffectDisabled()
        .focused($focusedIndex, equals: index)
        .disabled(index == 7 && isClearingCache)
        .accessibilityHint(previewExplanation(for: index))
    }

    private struct MenuRowLabel: View {
        let index: Int
        let title: String
        let status: String?
        let isClearingCache: Bool
        let preview: () -> Void
        @Environment(\.isFocused) private var focused

        var body: some View {
            TVSettingRowSurface(title: HStack(spacing: 16) {
                if let entry = SettingView.menuIcons[index] {
                    SettingRowKubaiIcon(
                        entry.icon, palette: entry.palette, size: 28, frameWidth: 36, isActive: focused
                    )
                    .environment(\.colorScheme, focused ? .light : .dark)
                }
                Text(title)
            }) { isFocused in
                HStack(spacing: 12) {
                    if isClearingCache { ProgressView() }
                    if let status {
                        Text(status)
                            .font(TVTypography.cardMeta)
                            .monospacedDigit()
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if index != 7 {
                        Image(systemName: "chevron.forward")
                            .font(TVTypography.badge)
                            .accessibilityHidden(true)
                    }
                }
                .foregroundStyle(isFocused ? TVSurface.focusForeground : .white.opacity(0.66))
            }
            .task(id: focused) {
                guard focused else { return }
                do { try await Task.sleep(for: .milliseconds(100)) }
                catch { return }
                guard !Task.isCancelled else { return }
                preview()
            }
        }
    }

    private func restoreFullScreenFocus() {
        guard selectedIndex == nil, fullScreenIndex == nil else { return }
        focusedIndex = preferredMenuIndex
    }

    private func menuTitle(for index: Int) -> String {
        switch index {
        case Self.platformAppearanceIndex: "平台页外观"
        default: Self.titles[index]
        }
    }

    @ViewBuilder
    private func preview(for index: Int) -> some View {
        let title = menuTitle(for: index)
        let explanation = previewExplanation(for: index)
        if index == Self.platformAppearanceIndex {
            TVSettingsPlatformAppearancePreview(
                platforms: appearancePlatforms,
                catalogRevision: appViewModel.pluginAvailability.catalogRevision,
                playlistArtworkRevision: playlistArtworkRevision,
                title: title,
                explanation: explanation
            )
            .allowsHitTesting(false)
        } else {
            TVSettingsMenuPreview(title: title, explanation: explanation, summary: Text(previewSummary(for: index))) {
                if let entry = Self.menuIcons[index] {
                    SettingRowKubaiIcon(entry.icon, palette: entry.palette, size: 128, frameWidth: 128)
                }
            }
            .task(id: index) {
                guard index == 6 else { return }
                do {
                    let packages = try await OpenSourceAcknowledgementsLoader.load(bundle: .main)
                    licenseSummary = "\(packages.acknowledgements.count) 个开源组件"
                } catch {
                    guard !Task.isCancelled else { return }
                    licenseSummary = "无法读取开源许可"
                }
            }
        }
    }

    private func previewExplanation(for index: Int) -> String {
        switch index {
        case 0: "查看各平台的账号状态，登录账号或退出登录。"
        case 1: "添加和管理直播流链接、M3U 播放列表或订阅源。"
        case 2: "选择打开 AngelLive 时显示的页面，调整播放偏好和应用外观。"
        case 3: "调整弹幕字号、速度和显示区域，设置人像避让和屏蔽关键词。"
        case 4: appViewModel.capabilities.supportsPluginAccounts
            ? "管理收藏、账号和平台页外观的 iCloud 同步，或通过局域网同步数据。"
            : "管理收藏和平台页外观的 iCloud 同步。"
        case 5: "查看最近看过的直播、短剧和点播内容，继续观看或删除记录。"
        case 6: "查看 AngelLive 使用的开源组件及其许可条款。"
        case 7: "清理图片缓存、旧版本和网络临时文件，保留收藏与登录状态。"
        case 8: "查看 AngelLive 版本、使用说明和反馈方式。"
        case 9: "录制出现问题时的操作和诊断信息，帮助排查故障。"
        case 10: "自动翻译房间标题和弹幕，管理实时字幕需要的识别文件和语音包。"
        case 11: "按时间查看播放事件，定位起播、卡顿和恢复过程中的问题。"
        case Self.sponsorsIndex: SponsorAcknowledgements.introduction
        case Self.platformAppearanceIndex: "调整平台页的网格、卡片背景、图标和排列顺序。"
        default: "管理 AngelLive 偏好设置。"
        }
    }

    private func rowStatus(for index: Int) -> String? {
        switch index {
        case 0:
            let ids = appViewModel.pluginAvailability.loginRequiredInstalledPluginIds
            guard !ids.isEmpty else { return nil }
            return ids.contains { syncService.isLoggedIn(pluginId: $0) } ? "已登录" : "未登录"
        case 1:
            let count = appearancePlatforms.platformInfo.count
            if count > 0 { return "\(count) 个平台" }
            let subscriptions = appViewModel.pluginSourceManager.sourceURLs.count
            return subscriptions > 0 ? "\(subscriptions) 个订阅源" : "尚未添加"
        case 2: return "启动页：\(appViewModel.startupTab.displayTitle)"
        case 3: return appViewModel.danmuSettingsViewModel.showDanmu ? "已开启" : "已关闭"
        case 4: return syncSummary
        case 7: return isClearingCache ? "清理中…" : cacheSizeText
        case 9: return supportDiagnosticsService.isRecording ? "录制中" : nil
        default: return nil
        }
    }

    private func previewSummary(for index: Int) -> String {
        switch index {
        case 2: return "启动默认打开 · \(appViewModel.startupTab.displayTitle)"
        case 3:
            let settings = appViewModel.danmuSettingsViewModel
            return settings.showDanmu ? "已开启 · 字号 \(settings.danmuFontSize)" : "已关闭"
        case 4: return "iCloud 收藏同步 · \(syncSummary)"
        case 5:
            let rooms = appViewModel.historyViewModel.watchList.count
            return rooms == 0 ? "直播 · 短剧 · 点播" : "最近访问 \(rooms) 个房间"
        case 6: return licenseSummary
        case 8:
            let info = Bundle.main.infoDictionary
            let version = info?["CFBundleShortVersionString"] as? String ?? ""
            let build = info?["CFBundleVersion"] as? String ?? ""
            return "AngelLive \(version) (\(build))"
        case 9: return supportDiagnosticsService.isRecording ? "录制中" : "未录制"
        case 10:
            let translation = RoomTranslationSettings.shared
            let title = translation.isEnabled ? "标题已开启" : "标题已关闭"
            let danmaku = translation.isDanmakuEnabled ? "弹幕已开启" : "弹幕已关闭"
            return "\(title) · \(danmaku)"
        case 11: return "\(PlaybackEventLog.shared.entries.count) 个播放事件"
        case Self.sponsorsIndex: return "扫码查看合作项目"
        default: return rowStatus(for: index) ?? "AngelLive"
        }
    }

    private var syncSummary: String {
        let model = appViewModel.favoriteViewModel
        guard model.favoriteICloudSyncEnabled else { return "已关闭" }
        switch model.syncStatus {
        case .syncing: return "同步中"
        case .success: return "已同步"
        case .error: return "同步失败"
        case .notLoggedIn: return "未登录"
        }
    }

    private func shouldShowMenuItem(_ index: Int) -> Bool {
        switch index {
        case 0: appViewModel.capabilities.supportsPluginAccounts
        case 9: supportDiagnosticsEnabled
        case 11: appViewModel.generalSettingsViewModel.developerModeEnabled
        default: true
        }
    }

    // MARK: - 半屏内容视图（账号管理、通用设置、弹幕设置）
    @ViewBuilder
    private func halfScreenContentView(for index: Int) -> some View {
        switch index {
        case 0: // 账号管理
            accountSettings
        case 2: // 通用设置
            GeneralSettingView(onClose: { closeHalfScreen() })
                .environment(appViewModel)
        case 3: // 弹幕设置
            TVDanmakuSettingsPage(onClose: { closeHalfScreen() })
                .environment(appViewModel)
        case 4: // 数据同步
            SyncManagementView(onBack: { closeHalfScreen() })
                .environment(appViewModel)
        case 10: // 翻译与字幕
            TranslationSettingView(remoteInputService: appViewModel.remoteInputService)
                .tvBackCommand { closeHalfScreen() }
        case Self.platformAppearanceIndex:
            TVPlatformAppearanceControls(platforms: appearancePlatforms, isSettingsPage: true, onClose: closeHalfScreen)
        default:
            EmptyView()
        }
    }

    private var accountSettings: some View {
        AccountManagementView(onBack: { closeHalfScreen() })
            .environmentObject(settingStore)
            .environment(appViewModel)
            .environment(appViewModel.pluginAvailability)
            .onAppear {
                guard supportDiagnosticsEnabled else { return }
                supportDiagnosticsService.recordAction(.openedAccountManagement)
            }
    }

    private func closeHalfScreen() {
        selectedIndex = nil
    }

    private func closeFullScreen() {
        fullScreenIndex = nil
    }

    // MARK: - 全屏内容视图
    @ViewBuilder
    private func fullScreenContentView(for index: Int) -> some View {
        switch index {
        case 5: // 历史记录
            TVHistoryListView(appViewModel: appViewModel, onClose: { closeFullScreen() })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { TVCanvasBackground() }
        case 6: // 开源许可
            OpenSourceListView()
                .interactiveDismissDisabled()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { TVCanvasBackground() }
        case 8: // 关于
            AboutUSView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { TVCanvasBackground() }
                .interactiveDismissDisabled()
                .tvBackCommand { closeFullScreen() }
        case 9: // 问题诊断与反馈
            NavigationStack {
                SupportDiagnosticsView()
            }
            .preferredColorScheme(.dark)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { TVCanvasBackground() }
        case 11: // 播放时间轴
            NavigationStack {
                PlaybackTimelineView(onClose: { closeFullScreen() })
                    .navigationTitle("播放时间轴")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { TVCanvasBackground() }
        case Self.sponsorsIndex:
            TVSponsorAcknowledgementsView(onClose: { closeFullScreen() })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { TVCanvasBackground() }
                .interactiveDismissDisabled()
                .tvBackCommand { closeFullScreen() }
        default:
            EmptyView()
        }
    }

    // MARK: - 缓存维护
    private func refreshCacheSize() async {
        let total = await CacheMaintenanceService.currentTotalSize(
            imageCache: Self.kingfisherBridge, playlistCaches: Self.playlistCaches
        )
        await MainActor.run {
            guard !isClearingCache else { return }
            cacheSizeText = CacheMaintenanceService.formatBytes(total)
        }
    }

    private func clearAllCaches() async {
        await MainActor.run { isClearingCache = true }
        let total = await CacheMaintenanceService.purgeAllAndAwaitSettled(
            imageCache: Self.kingfisherBridge, playlistCaches: Self.playlistCaches
        )
        await PluginAppGroupSync.syncToAppGroupAsync()
        await MainActor.run {
            cacheSizeText = CacheMaintenanceService.formatBytes(total)
            isClearingCache = false
        }
    }

    private static let playlistCaches = CacheMaintenanceService.PlaylistCaches(
        artwork: PlaylistArtworkProvider.shared.cacheBridge
    )

    private static let kingfisherBridge = CacheMaintenanceService.ImageCacheBridge(
        measureBytes: {
            await withCheckedContinuation { (cont: CheckedContinuation<Int64, Never>) in
                ImageCache.default.calculateDiskStorageSize { result in
                    cont.resume(returning: (try? result.get()).map(Int64.init) ?? 0)
                }
            }
        },
        clearDisk: {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                ImageCache.default.clearDiskCache { cont.resume() }
            }
        },
        clearMemory: {
            ImageCache.default.clearMemoryCache()
        }
    )
}

#Preview {
    SettingView(appearancePlatforms: PlatformViewModel(), playlistArtworkRevision: 0)
        .environment(AppState())
}
