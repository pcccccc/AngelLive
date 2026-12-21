//
//  SettingView.swift
//  SimpleLiveTVOS
//
//  Created by pangchong on 2023/11/22.
//

import SwiftUI
import AngelLiveCore
import AngelLiveDependencies
import Combine
import Kingfisher
import SharedAssets

extension Int: @retroactive Identifiable {
    public var id: Int { self }
}

struct TVSettingsPanelHeader: View {
    let title: String
    let subtitle: String
    @Environment(\.tvSettingsColumn) private var inSettingsColumn
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 46
    @ScaledMetric(relativeTo: .subheadline) private var subtitleSize: CGFloat = 23

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(inSettingsColumn ? .system(size: titleSize, weight: .bold) : TVFullUIType.panelTitle)
                .foregroundStyle(inSettingsColumn ? Color.white : Color.primary)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle)
                .font(inSettingsColumn ? .system(size: subtitleSize, weight: .regular) : TVFullUIType.cardMeta)
                .foregroundStyle(inSettingsColumn ? Color.white.opacity(0.58) : Color.secondary)
                .tvReadableCopy()
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TVSettingsMenuPreview<Graphic: View>: View {
    let title: String
    let explanation: String
    let summary: Text
    @ViewBuilder var graphic: Graphic

    var body: some View {
        VStack(spacing: 28) {
            graphic
            Text(title)
                .font(TVFullUIType.panelTitle)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
            Text(explanation)
                .font(TVFullUIType.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .tvReadableCopy(maxWidth: 640, centered: true)
            summary
                .font(TVFullUIType.cardTitle)
                .foregroundStyle(.primary)
                .monospacedDigit()
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(.quaternary, in: Capsule())
        }
        .accessibilityElement(children: .combine)
    }
}

struct TVSettingsColumn<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 28) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, TVFullUILayout.verticalSafeArea)
        }
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .contentMargins(.bottom, 80, for: .scrollContent)
        .tvSettingsScrollFade()
        .environment(\.tvSettingsColumn, true)
    }
}

struct TVSettingsGroup<Rows: View>: View {
    let title: String
    @ViewBuilder var rows: Rows

    var body: some View {
        let titleGap: CGFloat = 12
        let rowHeight = TVFullUILayout.settingRowHeight
        VStack(alignment: .leading, spacing: titleGap) {
            Text(title)
                .font(TVFullUIType.groupHeader)
                .foregroundStyle(TVFullUISurface.groupHeader)
                .accessibilityAddTraits(.isHeader)
                // 首行尚在底缘渐隐区外时，一并隐去标题，避免留下孤立的分组名。
                .visualEffect { effect, geometry in
                    let bottom = geometry.bounds(of: .scrollView)?.maxY ?? .infinity
                    let visible = bottom - geometry.size.height - titleGap
                    return effect.opacity(Double(min(1, max(0, (visible - rowHeight / 2) / (rowHeight / 2)))))
                }
            VStack(alignment: .leading, spacing: 14) { rows }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }
}

extension View {
    func tvSettingsScrollFade() -> some View {
        scrollClipDisabled()
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: 64)
                    Rectangle().fill(.black)
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 64)
                }
                // 保留原生按钮聚焦后的横向轮廓和阴影。
                .padding(.horizontal, -TVFullUILayout.horizontalSafeArea)
            }
    }
}

extension AnyTransition {
    static func tvSettingsSubpage(isDetail: Bool, reduceMotion: Bool) -> AnyTransition {
        .asymmetric(
            insertion: .tvSubpagePushTransition(isForward: isDetail, reduceMotion: reduceMotion),
            removal: .tvSubpagePushTransition(isForward: !isDetail, reduceMotion: reduceMotion)
        )
    }
}

struct SettingView: View {

    @State var titles = ["账号管理", "插件管理", "通用设置", "弹幕设置", "数据同步", "历史记录", "开源许可", "清除缓存", "关于&问题反馈", "问题诊断与反馈", "翻译与字幕", "播放时间轴", "赞助商"]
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
    @Environment(\.usesFullUI) private var usesFullUI
    @Environment(\.supportDiagnosticsEnabled) private var supportDiagnosticsEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appearancePlatforms = PlatformViewModel()
    @State private var playlistArtworkRevision: UInt = 0
    @FocusState private var focusedIndex: Int?
    @State private var previewIndex: Int?
    @State private var licenseSummary = "正在读取开源许可…"
    @State private var cacheSizeText: String = "计算中..."
    @State private var isClearingCache = false
    @State private var showClearCacheConfirm = false

    // 需要在右侧半屏显示的页面索引
    private var halfScreenIndices: Set<Int> { [0, 2, 3, 4, 10, Self.platformAppearanceIndex] }

    private var canEnterPluginManagement: Bool {
        appViewModel.pluginAvailability.hasAvailablePlugins ||
        !appViewModel.pluginSourceManager.sourceURLs.isEmpty ||
        !appViewModel.pluginSourceManager.remotePlugins.isEmpty
    }

    var body: some View {
        settingsContent
            .fullScreenCover(item: $fullScreenIndex, onDismiss: restoreFullUIScreenFocus) { index in
                fullScreenContentView(for: index)
            }
            .onChange(of: appViewModel.pluginAvailability.hasAvailablePlugins) { _, hasPlugins in
                guard !hasPlugins else { return }
                if selectedIndex == 0 {
                    selectedIndex = nil
                }
                if fullScreenIndex == 1 && !canEnterPluginManagement {
                    fullScreenIndex = nil
                }
                if fullScreenIndex == Self.sponsorsIndex {
                    fullScreenIndex = nil
                }
                // 数据同步现在走半屏(selectedIndex),失去插件后跟着关闭
                if selectedIndex == 4 {
                    selectedIndex = nil
                }
                if selectedIndex == 10 || selectedIndex == Self.platformAppearanceIndex {
                    selectedIndex = nil
                }
            }
            .onChange(of: appViewModel.pluginAvailability.loginRequiredInstalledPluginIds.isEmpty) { _, isEmpty in
                if isEmpty, selectedIndex == 0 {
                    selectedIndex = nil
                }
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
                Text("将清理图片缓存、插件旧版本及网络临时文件,不影响收藏与登录状态。")
            }
    }

    @ViewBuilder
    private var settingsContent: some View {
        if usesFullUI {
            fullUIContent
        } else {
            legacyContent
        }
    }

    // MARK: - FullUI 设置

    private struct AppearanceCatalog: Equatable {
        let installedPluginIds: [String]
        let catalogRevision: UInt
        let playlistArtworkRevision: UInt
    }

    private var activeAppearanceCatalog: AppearanceCatalog? {
        guard activePreviewIndex == Self.platformAppearanceIndex else { return nil }
        return AppearanceCatalog(
            installedPluginIds: appViewModel.pluginAvailability.installedPluginIds,
            catalogRevision: appViewModel.pluginAvailability.catalogRevision,
            playlistArtworkRevision: playlistArtworkRevision
        )
    }

    private var fullUIContent: some View {
        HStack(spacing: TVFullUILayout.gridCardSpacing) {
            ZStack {
                preview(for: activePreviewIndex)
                    .id(activePreviewIndex)
                    .transition(.tvDetailCrossfadeTransition(reduceMotion: reduceMotion))
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .padding(.vertical, TVFullUILayout.verticalSafeArea)
            .animation(TVFullUIMotion.detailCrossfade(reduceMotion: reduceMotion), value: activePreviewIndex)

            ZStack(alignment: .topLeading) {
                if let selectedIndex {
                    halfScreenContentView(for: selectedIndex)
                        .transition(.tvSettingsSubpage(isDetail: true, reduceMotion: reduceMotion))
                } else {
                    fullUIMenu
                        .transition(.tvSettingsSubpage(isDetail: false, reduceMotion: reduceMotion))
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .animation(TVFullUIMotion.panelSubpage(reduceMotion: reduceMotion), value: selectedIndex)
        }
        .padding(.horizontal, TVFullUILayout.horizontalSafeArea)
        .background { TVFullUICanvasBackground() }
        .ignoresSafeArea(.container)
        // 左右两栏共用平台列表，只有预览可见时才读取目录。
        .onChange(of: activeAppearanceCatalog, initial: true) { _, catalog in
            if let catalog {
                appearancePlatforms.refreshPlatforms(installedPluginIds: catalog.installedPluginIds)
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .playlistInstancesDidChange).receive(on: RunLoop.main)
        ) { _ in
            playlistArtworkRevision &+= 1
        }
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

    private var fullUIMenu: some View {
        ScrollViewReader { proxy in
            TVSettingsColumn {
                ForEach(Self.menuGroups, id: \.title) { group in
                    TVSettingsGroup(title: group.title) {
                        ForEach(group.indices.filter { shouldShowMenuItem($0) }, id: \.self) { index in
                            fullUIMenuRow(index)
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

    private func fullUIMenuRow(_ index: Int) -> some View {
        Button {
            lastFocusedIndex = focusedIndex ?? index
            previewIndex = index
            if index == 7 {
                showClearCacheConfirm = true
            } else if halfScreenIndices.contains(index) {
                selectedIndex = index
            } else {
                fullScreenIndex = index
            }
        } label: {
            MenuRowLabel(index: index, title: fullUITitle(for: index), status: rowStatus(for: index),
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
                    FullUISettingRowKubaiIcon(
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
                            .font(TVFullUIType.cardMeta)
                            .monospacedDigit()
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if index != 7 {
                        Image(systemName: "chevron.forward")
                            .font(TVFullUIType.badge)
                            .accessibilityHidden(true)
                    }
                }
                .foregroundStyle(isFocused ? TVFullUISurface.focusForeground : .white.opacity(0.66))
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

    private func restoreFullUIScreenFocus() {
        guard usesFullUI, selectedIndex == nil, fullScreenIndex == nil else { return }
        focusedIndex = preferredMenuIndex
    }

    private func fullUITitle(for index: Int) -> String {
        switch index {
        case Self.platformAppearanceIndex: "平台页外观"
        case 8: "关于"
        default: titles[index]
        }
    }

    @ViewBuilder
    private func preview(for index: Int) -> some View {
        let title = fullUITitle(for: index)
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
                    FullUISettingRowKubaiIcon(entry.icon, palette: entry.palette, size: 128, frameWidth: 128)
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
        case 1: "添加来源，发现、安装和更新插件，管理播放列表。"
        case 2: "选择打开 AngelLive 时显示的页面，调整播放偏好和应用外观。"
        case 3: "调整弹幕字号、速度和显示区域，设置人像避让和屏蔽关键词。"
        case 4: "管理收藏、账号和平台页外观的 iCloud 同步，或通过局域网同步数据。"
        case 5: "查看最近看过的直播、短剧和点播内容，继续观看或删除记录。"
        case 6: "查看 AngelLive 使用的开源组件及其许可条款。"
        case 7: "清理图片缓存、插件旧版本和网络临时文件，保留收藏与登录状态。"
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
            return ids.contains { syncService.isLoggedIn(pluginId: $0) } ? "已登录" : "未登录"
        case 1: return "已安装 \(appViewModel.pluginAvailability.installedPluginIds.count) 个"
        case 2: return "启动页：\(appViewModel.fullUIStartupTab.displayTitle)"
        case 3: return appViewModel.danmuSettingsViewModel.showDanmu ? "已开启" : "已关闭"
        case 4: return syncSummary
        case 7: return isClearingCache ? "清理中…" : cacheSizeText
        case 9: return supportDiagnosticsService.isRecording ? "录制中" : nil
        default: return nil
        }
    }

    private func previewSummary(for index: Int) -> String {
        switch index {
        case 2: return "启动默认打开 · \(appViewModel.fullUIStartupTab.displayTitle)"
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

    // MARK: - 原有精简设置

    private var legacyContent: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                // 左侧：Logo 区域
                if selectedIndex == nil || (selectedIndex != nil && halfScreenIndices.contains(selectedIndex!)) {
                    VStack {
                        Spacer()
                        Image("icon")
                            .resizable()
                            .frame(width: 500, height: 500)
                            .cornerRadius(50)
                        Text("Angel Live")
                            .font(.headline)
                            .padding(.top, 20)
                        Text("Version: \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""))")
                            .font(.subheadline)
                        Spacer()
                    }
                    .frame(width: geometry.size.width / 2, height: geometry.size.height)
                }

                // 右侧：内容区域
                ZStack {
                    // 菜单列表
                    if selectedIndex == nil {
                        menuScrollView
                            .frame(width: geometry.size.width / 2 - 50)
                            .transition(.opacity)
                    }

                    // 半屏子页面内容（账号管理、通用设置、弹幕设置）
                    if let index = selectedIndex, halfScreenIndices.contains(index) {
                        halfScreenContentView(for: index)
                            .frame(width: geometry.size.width / 2 - 50, height: geometry.size.height)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .frame(width: geometry.size.width / 2 - 50, height: geometry.size.height)
                .padding(.trailing, 50)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: selectedIndex)
        .onChange(of: fullScreenIndex) { _, newValue in
            guard newValue == nil else { return }
            if let lastFocusedIndex {
                focusedIndex = lastFocusedIndex
            }
        }
    }

    private var menuScrollView: some View {
        ScrollView(.vertical) {
            VStack(spacing: 15) {
                ForEach(Array(titles.indices), id: \.self) { index in
                    if shouldShowMenuItem(index) {
                        Button {
                            if index == 7 {
                                showClearCacheConfirm = true
                            } else if index == 9 || index == 11 {
                                lastFocusedIndex = focusedIndex ?? index
                                fullScreenIndex = index
                            } else if halfScreenIndices.contains(index) {
                                selectedIndex = index
                            } else {
                                fullScreenIndex = index
                            }
                        } label: {
                            HStack(spacing: 15) {
                                Text(titles[index]).foregroundColor(.primary)
                                Spacer()
                                menuTrailingStatus(for: index)
                                    .lineLimit(nil)
                                if index != 7 {
                                    Image(systemName: "chevron.right")
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .focused($focusedIndex, equals: index)
                        .disabled(index == 7 && isClearingCache)
                    }
                }
            }
        }
    }

    private var syncSummary: String {
        let model = appViewModel.favoriteViewModel
        guard appViewModel.pluginAvailability.hasAvailablePlugins else { return model.syncStatusDisplayText }
        guard model.favoriteICloudSyncEnabled else { return "已关闭" }
        switch model.syncStatus {
        case .syncing: return "同步中"
        case .success: return "已同步"
        case .error: return "同步失败"
        case .notLoggedIn: return "未登录"
        }
    }

    @ViewBuilder
    private func menuTrailingStatus(for index: Int) -> some View {
        let statusColor: Color = .gray
        if index == 0 {
            Text(syncService.loggedInByPluginId.values.contains(true) ? "已登录" : "未登录")
                .font(.system(size: 30))
                .foregroundStyle(statusColor)
        } else if index == 4 {
            Text(syncSummary)
                .font(.system(size: 30))
                .foregroundStyle(statusColor)
        } else if index == 7 {
            if isClearingCache {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("清理中...")
                        .font(.system(size: 30))
                        .foregroundStyle(statusColor)
                }
            } else {
                Text(cacheSizeText)
                    .font(.system(size: 30))
                    .foregroundStyle(statusColor)
            }
        } else if index == 9, supportDiagnosticsService.isRecording {
            Text("录制中")
                .font(.system(size: 30))
                .foregroundStyle(.red)
        }
    }

    private func shouldShowMenuItem(_ index: Int) -> Bool {
        if index == 9 {
            return supportDiagnosticsEnabled
        }
        if index == 10 || index == Self.sponsorsIndex || index == Self.platformAppearanceIndex {
            return appViewModel.pluginAvailability.hasAvailablePlugins
        }
        if index == 11 {
            return appViewModel.generalSettingsViewModel.developerModeEnabled
        }
        if appViewModel.pluginAvailability.hasAvailablePlugins {
            // 已安装插件均无登录入口时,隐藏账号管理(0)
            if index == 0 {
                return !appViewModel.pluginAvailability.loginRequiredInstalledPluginIds.isEmpty
            }
            return true
        }
        if index == 1 {
            return canEnterPluginManagement
        }
        // 无本地插件时隐藏：账号管理(0)、数据同步(4)
        return index != 0 && index != 4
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
            if usesFullUI {
                TVFullUIDanmakuSettingsPage(onClose: { closeHalfScreen() })
                    .environment(appViewModel)
            } else {
                DanmuSettingMainView()
                    .environment(appViewModel)
                    .onExitCommand { closeHalfScreen() }
            }
        case 4: // 数据同步
            // 三端对齐:聚合 iCloud 同步 / 局域网同步 / Simple Live 老扫码同步入口。
            SyncManagementView(onBack: { closeHalfScreen() })
                .environment(appViewModel)
                .onExitCommand(perform: usesFullUI ? nil : { closeHalfScreen() })
        case 10: // 翻译与字幕
            TranslationSettingView(remoteInputService: appViewModel.remoteInputService)
                .tvFullUIBackCommand { closeHalfScreen() }
        case Self.platformAppearanceIndex where usesFullUI && appViewModel.pluginAvailability.hasAvailablePlugins:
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
            .onExitCommand(perform: usesFullUI ? nil : { closeHalfScreen() })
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
        case 1: // 插件管理
            pluginSettings
        case 5: // 历史记录
            HistoryListView(appViewModel: appViewModel, onClose: { closeFullScreen() })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.ultraThinMaterial)
        case 6: // 开源许可
            openSourceSettings
        case 8: // 关于
            AboutUSView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.ultraThinMaterial)
                .interactiveDismissDisabled(usesFullUI)
                .onExitCommand(perform: usesFullUI ? nil : { closeFullScreen() })
                .tvFullUIBackCommand(enabled: usesFullUI) { closeFullScreen() }
        case 9: // 问题诊断与反馈
            NavigationStack {
                SupportDiagnosticsView()
            }
            .preferredColorScheme(.dark)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.ultraThinMaterial)
        case 11: // 播放时间轴
            NavigationStack {
                PlaybackTimelineView(onClose: { closeFullScreen() })
                    .navigationTitle("播放时间轴")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.ultraThinMaterial)
        case Self.sponsorsIndex:
            if appViewModel.pluginAvailability.hasAvailablePlugins {
                TVSponsorAcknowledgementsView(onClose: { closeFullScreen() })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background {
                        Color.shared("sl-background")
                            .ignoresSafeArea()
                    }
                    .interactiveDismissDisabled()
                    .tvFullUIBackCommand { closeFullScreen() }
            }
        default:
            EmptyView()
        }
    }

    private var pluginSettings: some View {
        Group {
            if appViewModel.pluginAvailability.hasAvailablePlugins {
                TVFullPluginManagementView(
                    pluginSourceManager: appViewModel.pluginSourceManager,
                    pluginAvailability: appViewModel.pluginAvailability,
                    onClose: { closeFullScreen() }
                )
            } else {
                TVPluginManagementView(
                    pluginSourceManager: appViewModel.pluginSourceManager,
                    pluginAvailability: appViewModel.pluginAvailability
                )
                .onExitCommand { closeFullScreen() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if !appViewModel.pluginAvailability.hasAvailablePlugins {
                Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
            }
        }
        .onAppear {
            guard supportDiagnosticsEnabled else { return }
            supportDiagnosticsService.recordAction(.openedPluginManagement)
        }
    }

    private var openSourceSettings: some View {
        Group {
            if appViewModel.pluginAvailability.hasAvailablePlugins {
                OpenSourceListView(usesFullUI: true)
                    .interactiveDismissDisabled()
            } else {
                NavigationStack {
                    OpenSourceListView()
                }
                .onExitCommand { closeFullScreen() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial)
    }

    // MARK: - 缓存维护
    private func refreshCacheSize() async {
        let total = await CacheMaintenanceService.currentTotalSize(imageCache: Self.kingfisherBridge)
        await MainActor.run {
            guard !isClearingCache else { return }
            cacheSizeText = CacheMaintenanceService.formatBytes(total)
        }
    }

    private func clearAllCaches() async {
        await MainActor.run { isClearingCache = true }
        let total: Int64
        if usesFullUI {
            total = await CacheMaintenanceService.purgeAllAndAwaitSettled(imageCache: Self.kingfisherBridge)
            await PluginAppGroupSync.syncToAppGroupAsync()
        } else {
            total = await CacheMaintenanceService.purgeAllAndAwaitSettled(
                imageCache: Self.kingfisherBridge,
                extraWork: { PluginAppGroupSync.syncToAppGroup() }
            )
        }
        await MainActor.run {
            cacheSizeText = CacheMaintenanceService.formatBytes(total)
            isClearingCache = false
        }
    }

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

// MARK: - Room title translation

@MainActor
private protocol TVRoomTranslationSettings: AnyObject {
    var isEnabled: Bool { get set }
    var isDanmakuEnabled: Bool { get set }
    var engine: RoomTranslationEngine { get set }
    var targetLanguage: String { get set }
    var cloudBaseURL: String { get }
    var cloudModel: String { get }
    var hasAPIKey: Bool { get }
    func saveCloudConfigurationAsync(baseURL: String, model: String, apiKey: String) async throws
    func deleteAPIKeyAsync() async throws
}

@MainActor
private protocol TVRoomTranslationService: AnyObject {
    var lastErrorMessage: String? { get }
    func clearError()
    func testTranslation() async throws -> String
}

extension RoomTranslationSettings: TVRoomTranslationSettings {}
extension RoomTitleTranslationService: TVRoomTranslationService {}

struct TranslationSettingView: View {
    private let remoteInputService: RemoteInputService?

    private struct TargetLanguage: Identifiable {
        let code: String
        let name: String

        var id: String { code }
    }

    private let targetLanguages = [
        TargetLanguage(code: "zh-Hans", name: "中文简体"),
        TargetLanguage(code: "zh-Hant", name: "中文繁体"),
        TargetLanguage(code: "en", name: "英语"),
        TargetLanguage(code: "ja", name: "日语"),
        TargetLanguage(code: "ko", name: "韩语")
    ]

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.usesFullUI) private var usesFullUI
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settings: any TVRoomTranslationSettings
    @State private var translationService: any TVRoomTranslationService
    @State private var inputSessionID = UUID()
    @State private var isInputActive = false
    @State private var isVisible = false
    @State private var showsSpeechResources = false
    @State private var loadedConfiguration = false
    @State private var receivedRemoteInput = false
    @State private var baseURL = ""
    @State private var model = ""
    @State private var apiKey = ""
    @State private var isSaving = false
    @State private var isTesting = false
    @State private var isDeletingKey = false
    @State private var inlineMessage: String?
    @State private var testResult: String?
    @State private var activeTask: Task<Void, Never>?
    @State private var testGeneration = UUID()
    @FocusState private var focusedField: Field?

    init(remoteInputService: RemoteInputService) {
        self.remoteInputService = remoteInputService
        _settings = State(initialValue: RoomTranslationSettings.shared)
        _translationService = State(initialValue: RoomTitleTranslationService.shared)
    }

#if DEBUG
    init(auditFixture: TVUIAuditTranslationFixture) {
        remoteInputService = nil
        _settings = State(initialValue: auditFixture)
        _translationService = State(initialValue: auditFixture)
    }
#endif

    private enum Field: Hashable {
        case enabled
        case danmakuEnabled
        case targetLanguage
        case baseURL
        case model
        case apiKey
        case save
        case delete
        case test
    }

    private var configurationNeedsSave: Bool {
        let normalizedBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalizedBaseURL != settings.cloudBaseURL
            || normalizedModel != settings.cloudModel
            || !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isBusy: Bool { isSaving || isTesting || isDeletingKey }

    private var canTest: Bool {
        guard !isBusy else { return false }
        return !configurationNeedsSave
            && settings.hasAPIKey
            && !settings.cloudBaseURL.isEmpty
            && !settings.cloudModel.isEmpty
    }

    private var isEditingConfiguration: Bool {
        focusedField == .baseURL || focusedField == .model || focusedField == .apiKey
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 28) {
                    TVSettingsPanelHeader(title: "翻译与字幕", subtitle: "设置自动翻译，准备实时字幕所需的文件。")
                    translationOptions
                    LiveSubtitleSettingsSection()
                        .environment(\.tvFullUISubtitlePresentation, usesFullUI)
                        .environment(\.tvSpeechResourcesPresented, $showsSpeechResources)
                    cloudConfiguration
                }
                .font(TVFullUIType.body)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, TVFullUILayout.verticalSafeArea)
            }
            .tvSettingsScrollFade()
            .defaultFocus($focusedField, .enabled)
            .onChange(of: isEditingConfiguration) { _, editing in
                guard editing else { return }
                // 进入任一输入框时，让整张二维码和输入框一起进入可读区域。
                withAnimation(TVFullUIMotion.detailCrossfade(reduceMotion: reduceMotion)) {
                    proxy.scrollTo(Field.baseURL, anchor: .center)
                }
            }
        }
        .onAppear {
            isVisible = true
            if !loadedConfiguration {
                if settings.engine != .llm { settings.engine = .llm }
                baseURL = settings.cloudBaseURL
                model = settings.cloudModel
                loadedConfiguration = true
            }
            updateInputSession()
        }
        .onChange(of: settings.targetLanguage) { _, _ in resetTranslationFeedback() }
        .onDisappear {
            isVisible = false
            endInputSession()
            testGeneration = UUID()
            activeTask?.cancel()
            activeTask = nil
            isTesting = false
        }
        .onChange(of: showsSpeechResources) { _, _ in updateInputSession() }
        .onChange(of: scenePhase) { _, phase in
            updateInputSession()
            if phase == .background && isTesting { resetTranslationFeedback() }
        }
    }

    private var translationOptions: some View {
        VStack(alignment: .leading, spacing: usesFullUI ? 14 : 12) {
            translationToggle("自动翻译房间标题", isOn: Binding(
                get: { settings.isEnabled },
                set: { settings.isEnabled = $0 }
            ))
            .focused($focusedField, equals: .enabled)

            translationToggle("自动翻译弹幕", isOn: Binding(
                get: { settings.isDanmakuEnabled },
                set: { settings.isDanmakuEnabled = $0 }
            ))
            .focused($focusedField, equals: .danmakuEnabled)

            HStack {
                Text("翻译成")
                Spacer()
                Picker("翻译成", selection: Binding(
                    get: { settings.targetLanguage },
                    set: { settings.targetLanguage = $0 }
                )) {
                    ForEach(targetLanguages) { language in
                        Text(language.name).tag(language.code)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .focused($focusedField, equals: .targetLanguage)
                .accessibilityLabel("翻译成")
            }
            .frame(minHeight: TVFullUILayout.defaultControlHeight)

            explanation("自动识别标题和弹幕的语言。翻译不成功时显示原文。")
        }
        .focusSection()
    }

    @ViewBuilder
    private func translationToggle(_ title: LocalizedStringKey, isOn: Binding<Bool>) -> some View {
        if usesFullUI {
            TVSettingToggleRow(title, isOn: isOn)
        } else {
            Toggle(title, isOn: isOn)
                .frame(minHeight: TVFullUILayout.defaultControlHeight)
        }
    }

    private var cloudConfiguration: some View {
        let inputURL = isInputActive ? remoteInputService?.translationInputURL(id: inputSessionID) : nil
        return VStack(alignment: .leading, spacing: 16) {
            Text("大模型翻译")
                .font(TVFullUIType.panelSection)
                .accessibilityAddTraits(.isHeader)
            explanation("Apple TV 不支持系统翻译。请使用支持 Chat Completions 的服务，API 地址通常以 /v1 结尾。")

            HStack(alignment: .center, spacing: 28) {
                if usesFullUI, remoteInputService != nil {
                    remoteInputCode(inputURL)
                }
                configurationFields
            }
            .id(Field.baseURL)

            if usesFullUI && inputURL != nil {
                explanation("手机扫码填写。内容在局域网内以明文传输，请仅在可信网络中使用，并在电视上核对后保存。")
            }
            if receivedRemoteInput {
                Label("已收到手机输入，请核对并保存配置。", systemImage: "checkmark.circle")
                    .font(TVFullUIType.cardMeta)
                    .foregroundStyle(.primary)
                    .tvReadableCopy()
            }

            explanation("翻译时只发送文字，不上传音频。服务商可能收费。API Key 仅保存在本机。")
            if configurationNeedsSave && !receivedRemoteInput {
                explanation("请先保存配置，再测试翻译。")
            }
            if let error = inlineMessage ?? translationService.lastErrorMessage {
                explanation(error, color: .red)
            }
            if let testResult {
                explanation("翻译结果：\(testResult)", color: .primary)
            }
            configurationActions

            Button(action: testTranslation) {
                HStack(spacing: 10) {
                    Text("测试翻译")
                    if isTesting { ProgressView() }
                }
            }
            .frame(minHeight: TVFullUILayout.defaultControlHeight)
            .focused($focusedField, equals: .test)
            .disabled(!canTest)
        }
        .focusSection()
    }

    @ViewBuilder
    private func remoteInputCode(_ url: URL?) -> some View {
        let unavailable: LocalizedStringKey = "扫码暂不可用，请检查局域网连接或直接在电视上输入。"
        if let url {
            TVRenderedQRCode(payload: url.absoluteString, failureMessage: unavailable)
                .accessibilityLabel("手机扫码填写翻译配置")
                .accessibilityIdentifier("tv.settings.translation.qr")
        } else {
            Text(unavailable)
                .font(TVFullUIType.cardMeta)
                .foregroundStyle(.secondary)
                .tvReadableCopy(maxWidth: 304, centered: true)
                .frame(width: 304, height: 304)
        }
    }

    private var configurationFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            configurationField("API 地址", field: .baseURL) {
                TextField("https://api.example.invalid/v1", text: editableDraft($baseURL))
                    .keyboardType(.URL)
            }
            configurationField("模型名称", field: .model) {
                TextField("模型名称", text: editableDraft($model))
            }
            configurationField("API Key", field: .apiKey) {
                SecureField(settings.hasAPIKey ? "已保存，留空不修改" : "API Key", text: editableDraft($apiKey))
                    .privacySensitive()
            }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .disabled(isBusy)
    }

    private func editableDraft(_ draft: Binding<String>) -> Binding<String> {
        Binding(get: { draft.wrappedValue }, set: { value in
            guard !isBusy, value != draft.wrappedValue else { return }
            draft.wrappedValue = value
            receivedRemoteInput = false
            if inlineMessage != nil || testResult != nil || translationService.lastErrorMessage != nil {
                resetTranslationFeedback()
            }
        })
    }

    private func configurationField<Input: View>(
        _ title: String, field: Field, @ViewBuilder input: () -> Input
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(TVFullUIType.cardMeta)
                .foregroundStyle(.secondary)
            input()
                .font(TVFullUIType.cardTitle)
                .frame(maxWidth: .infinity, minHeight: TVFullUILayout.defaultControlHeight)
                .focused($focusedField, equals: field)
                .accessibilityLabel(title)
        }
    }

    private var configurationActions: some View {
        HStack(spacing: 18) {
            Button(action: saveConfiguration) {
                HStack(spacing: 10) {
                    Text("保存配置")
                    if isSaving { ProgressView() }
                }
            }
            .focused($focusedField, equals: .save)

            if settings.hasAPIKey {
                Button("删除 API Key", role: .destructive, action: deleteAPIKey)
                    .focused($focusedField, equals: .delete)
            }
        }
        .font(TVFullUIType.cardTitle)
        .frame(minHeight: TVFullUILayout.defaultControlHeight)
        .disabled(isBusy)
    }

    private func explanation(_ text: String, color: Color = .secondary) -> some View {
        Text(text)
            .font(TVFullUIType.cardMeta)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .tvReadableCopy()
    }

    private func updateInputSession() {
        guard usesFullUI, isVisible, scenePhase == .active, !showsSpeechResources, let remoteInputService else {
            endInputSession()
            return
        }
        // 透明语音包弹层和视图生命周期都可能触发恢复，同一次展示只发一张新码。
        guard !isInputActive else { return }
        let session = UUID()
        inputSessionID = session
        isInputActive = true
        remoteInputService.beginTranslationInput(id: session) { event in
            guard isVisible, isInputActive, inputSessionID == session, !showsSpeechResources, !isBusy else { return false }
            resetTranslationFeedback()
            if let address = event.baseURL { baseURL = address }
            if let name = event.model { model = name }
            if let key = event.apiKey { apiKey = key }
            receivedRemoteInput = true
            return true
        }
    }

    private func endInputSession() {
        guard isInputActive else { return }
        isInputActive = false
        remoteInputService?.endTranslationInput(id: inputSessionID)
    }

    private func saveConfiguration() {
        guard !isBusy else { return }
        resetTranslationFeedback()
        isSaving = true
        Task { [address = baseURL, modelName = model, key = apiKey] in
            defer { isSaving = false }
            do {
                try await settings.saveCloudConfigurationAsync(baseURL: address, model: modelName, apiKey: key)
                baseURL = settings.cloudBaseURL
                model = settings.cloudModel
                apiKey = ""
                receivedRemoteInput = false
            } catch {
                inlineMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func deleteAPIKey() {
        guard !isBusy else { return }
        resetTranslationFeedback()
        isDeletingKey = true
        Task {
            defer { isDeletingKey = false }
            do {
                try await settings.deleteAPIKeyAsync()
                apiKey = ""
                receivedRemoteInput = false
            } catch {
                inlineMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func testTranslation() {
        guard canTest else { return }
        let generation = UUID()
        testGeneration = generation
        activeTask?.cancel()
        isTesting = true
        activeTask = Task { @MainActor in
            guard !Task.isCancelled, testGeneration == generation else { return }
            inlineMessage = nil
            testResult = nil
            translationService.clearError()
            defer {
                if testGeneration == generation {
                    isTesting = false
                    activeTask = nil
                }
            }

            do {
                let result = try await translationService.testTranslation()
                guard !Task.isCancelled, testGeneration == generation else { return }
                testResult = result
            } catch {
                guard !Task.isCancelled, testGeneration == generation else { return }
                inlineMessage = translationService.lastErrorMessage
                    ?? (error as? RoomTranslationError)?.recoveryMessage(for: settings.engine)
                    ?? (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
        }
    }

    private func resetTranslationFeedback() {
        testGeneration = UUID()
        activeTask?.cancel()
        activeTask = nil
        isTesting = false
        inlineMessage = nil
        testResult = nil
        translationService.clearError()
    }
}

#if DEBUG
@MainActor @Observable
final class TVUIAuditTranslationFixture: TVRoomTranslationSettings, TVRoomTranslationService {
    var isEnabled = true
    var isDanmakuEnabled = false
    var engine: RoomTranslationEngine = .llm
    var targetLanguage = "zh-Hans"
    private(set) var cloudBaseURL = "https://api.example.invalid/v1"
    private(set) var cloudModel = "fixture-model"
    private(set) var hasAPIKey = true
    var lastErrorMessage: String? { nil }

    func saveCloudConfigurationAsync(baseURL: String, model: String, apiKey: String) async throws {
        let address = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: address),
              components.scheme?.lowercased() == "https",
              components.host?.isEmpty == false,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            throw RoomTranslationError.invalidBaseURL
        }
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw RoomTranslationError.invalidModel }
        let hasReplacement = !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasReplacement || (hasAPIKey && cloudBaseURL == address) else {
            throw RoomTranslationError.apiKeyRequired
        }
        cloudBaseURL = address
        cloudModel = name
        hasAPIKey = true
    }

    func deleteAPIKeyAsync() async throws { hasAPIKey = false }

    func clearError() {}

    func testTranslation() async throws -> String {
        switch targetLanguage {
        case "zh-Hant": "海岸自然觀察與潮汐記錄"
        case "en": "Coastal wildlife and tide observations"
        case "ja": "海岸の自然観察と潮汐の記録"
        case "ko": "해안 자연 관찰과 조석 기록"
        default: "海岸自然观察与潮汐记录"
        }
    }
}
#endif

#Preview {
    SettingView()
}
