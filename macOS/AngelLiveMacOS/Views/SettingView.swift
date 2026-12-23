//
//  SettingView.swift
//  AngelLiveMacOS
//
//  Created by pc on 11/11/25.
//  Supported by AI助手Claude
//

import SwiftUI
import AngelLiveCore
import AngelLiveDiagnosticsUI
import AngelLiveDependencies
import Kingfisher
import SharedAssets

struct SettingView: View {
    #if !APPSTORE
    @EnvironmentObject private var updaterViewModel: UpdaterViewModel
    #endif
    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @Environment(\.applicationCapabilities) private var capabilities
    @Environment(PluginSourceManager.self) private var pluginSourceManager: PluginSourceManager?
    @AppStorage(MacDockIconPreference.storageKey)
    private var dockIconPreference = MacDockIconPreference.classic
    @AppStorage(MacPlaybackPresentationPreference.singlePageModeKey)
    private var singlePagePlayback = false
    @AppStorage(MacHomePagePreference.showRecommendationsKey)
    private var showHomeRecommendation = true

    @State private var playerSettingModel = PlayerSettingModel()
    @State private var generalSettingModel = GeneralSettingModel()
    @State private var showOpenSourceList = false
    @State private var showSponsorAcknowledgements = false
    @State private var showPluginManagement = false
    @State private var pluginManagementIntent: UUID?
    @State private var showDanmuSetting = false
    @State private var showAccountManagement = false
    @State private var showSyncManagement = false
    @State private var showTranslationSetting = false
    @State private var showPlatformAppearance = false
    @State private var appearanceGridMeasurement = MacAppearanceGridMeasurement()
    @State private var platformAppearanceWidth: CGFloat = 0
    @State private var showSupportDiagnostics = false
    @State private var cacheSizeText: String = "计算中..."
    @State private var isClearingCache = false
    @State private var showClearCacheConfirm = false
    @State private var supportDiagnosticsService = SupportDiagnosticsService.shared
    @Environment(\.supportDiagnosticsEnabled) private var supportDiagnosticsEnabled

    var body: some View {
        Form {
            if capabilities.supportsPluginAccounts,
               !pluginAvailability.loginRequiredInstalledPluginIds.isEmpty {
                Section("账号") {
                    accountManagementRow
                }
            }

            Section {
                MacSettingsSyncLink { showSyncManagement = true }
                    .disabled(isVodDemo)
            } header: {
                Text("同步")
            } footer: {
                Text(capabilities.supportsPluginAccounts
                     ? "使用 iCloud 同步收藏、播放列表、配置页外观与平台账号登录信息。"
                     : "使用 iCloud 同步收藏、播放列表与配置页外观。")
            }

            Section("插件与扩展") {
                pluginManagementRow
                    .disabled(isVodDemo)
            }

            Section("通用设置") {
                appIconRow
                    .disabled(isVodDemo)
                refreshStrategyRow
                if capabilities.hasHomeFeed {
                    homeRecommendationRow
                }
                MacSettingsAppearanceLinks(
                    appearanceDisabled: isVodDemo,
                    showAppearance: {
                        platformAppearanceWidth = appearanceGridMeasurement.width
                        showPlatformAppearance = true
                    },
                    showTranslation: { showTranslationSetting = true }
                )
            }

            Section("播放") {
                singlePagePlaybackRow
                defaultPlaybackQualityRow
                vodAutoplayRow
                danmuSettingRow
            }

            Section("存储") {
                clearCacheRow.disabled(isVodDemo)
            }

            Section("关于与支持") {
                #if !APPSTORE
                if !isVodDemo { checkUpdateRow }
                #endif
                if supportDiagnosticsEnabled {
                    supportDiagnosticsRow
                }
                openSourceRow
                sponsorAcknowledgementsRow
                githubRow
            }

            Section {
                Text("AngelLive · macOS")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            appearanceGridMeasurement.width = width
        }
        .formStyle(.grouped)
        .navigationTitle("设置")
        .sheet(isPresented: $showAccountManagement) {
            NavigationStack {
                MacAccountManagementView()
                    .onAppear {
                        guard supportDiagnosticsEnabled else { return }
                        supportDiagnosticsService.recordAction(.openedAccountManagement)
                    }
            }
            .macSettingsSheetPresentation()
            .frame(minWidth: 600, minHeight: 480)
        }
        .sheet(isPresented: $showSyncManagement) {
            NavigationStack {
                MacSyncManagementView()
            }
            .macSettingsSheetPresentation()
            .frame(minWidth: 600, minHeight: 520)
        }
        .sheet(isPresented: $showTranslationSetting) {
            NavigationStack {
                TranslationSettingView()
            }
            .macSettingsSheetPresentation()
            .labelStyle(MacTranslationSettingLabelStyle())
            .frame(minWidth: 600, minHeight: 480, idealHeight: 580)
        }
        .sheet(isPresented: $showPlatformAppearance) {
            if !isVodDemo {
                MacPlatformAppearanceSettingsSheet(gridWidth: platformAppearanceWidth)
            }
        }
        .sheet(isPresented: $showPluginManagement) {
            MacPluginManagementView()
                .onAppear {
                    guard supportDiagnosticsEnabled else { return }
                    supportDiagnosticsService.recordAction(.openedPluginManagement)
                }
                .frame(
                    minWidth: MacPluginLayout.sheetMinimumWidth,
                    idealWidth: MacPluginLayout.sheetIdealWidth,
                    minHeight: MacPluginLayout.sheetMinimumHeight,
                    idealHeight: MacPluginLayout.sheetIdealHeight
                )
        }
        .sheet(isPresented: $showOpenSourceList) {
            NavigationStack { OpenSourceListView() }
                .macSettingsSheetPresentation()
                .frame(minWidth: 600, minHeight: 500)
        }
        .sheet(isPresented: $showSponsorAcknowledgements) {
            NavigationStack { MacSponsorAcknowledgementsView() }
                .macSettingsSheetPresentation()
                .frame(minWidth: 600, minHeight: 420)
        }
        .sheet(isPresented: $showDanmuSetting) {
            NavigationStack { MacDanmuSettingView() }
                .macSettingsSheetPresentation()
                .frame(minWidth: 680, minHeight: 640)
        }
        .sheet(isPresented: $showSupportDiagnostics) {
            NavigationStack { SupportDiagnosticsView() }
                .macSettingsSheetPresentation()
                .frame(minWidth: 600, idealWidth: 640, minHeight: 520, idealHeight: 560)
        }
        .task {
            guard !isVodDemo else { return }
            await refreshCacheSize()
        }
        .onChange(of: capabilities.supportsPluginAccounts) { _, supported in
            if !supported { showAccountManagement = false }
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

    private var clearCacheRow: some View {
        Button {
            showClearCacheConfirm = true
        } label: {
            PanelNavigationRow(
                title: "清除缓存",
                subtitle: "清理图片缓存、插件旧版本及临时文件",
                showsChevron: false
            ) {
                MacSettingsRowIcon(icon: .trash, palette: .coralRed)
            } trailing: {
                if isClearingCache {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("清理中...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text(cacheSizeText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(isClearingCache)
    }

    private var refreshStrategyRow: some View {
        PanelNavigationRow(
            title: "刷新策略",
            subtitle: generalSettingModel.refreshStrategy.descriptionText,
            showsChevron: false
        ) {
            MacSettingsRowIcon(icon: .rotateCw, palette: .skyCyan)
        } trailing: {
            Picker("刷新策略", selection: $generalSettingModel.refreshStrategy) {
                ForEach(RefreshStrategy.allCases) { strategy in
                    Text(strategy.displayTitle)
                        .tag(strategy)
                }
            }
            .labelsHidden()
            .frame(minWidth: 160, alignment: .trailing)
        }
    }

    private var appIconRow: some View {
        PanelNavigationRow(
            title: "应用图标",
            subtitle: "选择应用运行期间显示的 Dock 图标",
            showsChevron: false
        ) {
            Image(nsImage: dockIconPreference.settingsPreviewImage)
                .resizable()
                .scaledToFill()
                .frame(width: 28, height: 28)
                .clipShape(.rect(cornerRadius: 7))
        } trailing: {
            Picker("应用图标", selection: $dockIconPreference) {
                ForEach(MacDockIconPreference.allCases) { choice in
                    Text(choice.title)
                        .tag(choice)
                }
            }
            .labelsHidden()
            .frame(minWidth: 160, alignment: .trailing)
            .onChange(of: dockIconPreference) { _, preference in
                guard !isVodDemo else { return }
                preference.applyFromSettings()
            }
            .help("macOS 仅在应用运行期间更换 Dock 图标。")
        }
    }

    private var isVodDemo: Bool {
        #if DEBUG
        VodDemoSandbox.isEnabled
        #else
        false
        #endif
    }

    private var vodAutoplayRow: some View {
        MacSettingsSwitchRow(title: "剧集自动连播", subtitle: "进入片尾时提示并自动播放下一集",
                             icon: .badge(.play, .systemBlue),
                             isOn: $generalSettingModel.vodAutoplayEnabled)
    }

    private func refreshCacheSize() async {
        let total = await CacheMaintenanceService.currentTotalSize(imageCache: Self.kingfisherBridge)
        await MainActor.run {
            guard !isClearingCache else { return }
            cacheSizeText = CacheMaintenanceService.formatBytes(total)
        }
    }

    private func clearAllCaches() async {
        await MainActor.run { isClearingCache = true }
        let total = await CacheMaintenanceService.purgeAllAndAwaitSettled(
            imageCache: Self.kingfisherBridge
        )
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

    private var accountManagementRow: some View {
        Button {
            showAccountManagement = true
        } label: {
            PanelNavigationRow(
                title: "平台账号登录",
                subtitle: "登录、查看与切换平台账号"
            ) {
                MacSettingsRowIcon(icon: .userCheck, palette: .brandCoralChecked)
            }
        }
        .buttonStyle(.plain)
    }

    private nonisolated struct PluginManagementRequest: Equatable, Sendable {
        let intent: UUID
        let revision: UInt
        let pluginIDs: [String]
    }

    private var pluginManagementRequest: PluginManagementRequest? {
        guard let pluginManagementIntent, !isVodDemo,
              let pluginSourceManager, !hasOtherSettingsPresentation else { return nil }
        return PluginManagementRequest(
            intent: pluginManagementIntent, revision: pluginAvailability.catalogRevision,
            pluginIDs: pluginAvailability.installedPluginIds + pluginSourceManager.remotePlugins.map(\.id)
        )
    }

    private var hasOtherSettingsPresentation: Bool {
        showAccountManagement || showSyncManagement || showTranslationSetting || showPlatformAppearance ||
        showOpenSourceList || showSponsorAcknowledgements || showDanmuSetting || showSupportDiagnostics ||
        showClearCacheConfirm
    }

    private var pluginManagementRow: some View {
        let request = pluginManagementRequest
        return Button {
            pluginManagementIntent = UUID()
        } label: {
            PanelNavigationRow(
                title: "插件管理",
                subtitle: "管理直链、播放列表、订阅源和插件更新"
            ) {
                MacSettingsRowIcon(icon: .puzzle, palette: .brandCoral)
            } trailing: {
                PanelStatusBadge(capabilities.hasInstalledPlugins ? "已安装" : "未安装", tint: .orange)
            }
        }
        .buttonStyle(.plain)
        .task(id: request) {
            guard let request, let pluginSourceManager, !Task.isCancelled else { return }
            await MacPluginManagementView.prepareLocalMetadata(
                pluginIDs: request.pluginIDs, manager: pluginSourceManager
            )
            guard !Task.isCancelled, request == pluginManagementRequest else { return }
            pluginManagementIntent = nil
            showPluginManagement = true
        }
        .onChange(of: pluginManagementIntent != nil && hasOtherSettingsPresentation) { _, interrupted in
            if interrupted { pluginManagementIntent = nil }
        }
        .onDisappear { pluginManagementIntent = nil }
    }

    private var homeRecommendationRow: some View {
        MacSettingsSwitchRow(title: "默认进入推荐首页", subtitle: "关闭后保留首页栏目，启动时默认选中收藏。",
                             icon: .badge(.home, .systemBlue),
                             isOn: $showHomeRecommendation)
    }

    private var singlePagePlaybackRow: some View {
        MacSettingsSwitchRow(title: "单页模式", subtitle: "在主窗口内播放，关闭后返回浏览页面。",
                             icon: .badge(.appWindow, .systemBlue),
                             isOn: $singlePagePlayback)
            .help("关闭时使用独立播放窗口；主窗口全屏时仍在原窗口播放。")
    }

    private var defaultPlaybackQualityRow: some View {
        @Bindable var playerSettingModel = playerSettingModel

        return PanelNavigationRow(
            title: "默认画质",
            subtitle: "进入直播间时按可用画质尽量匹配；网络较慢可选省流。",
            showsChevron: false
        ) {
            MacSettingsRowIcon(icon: .video, palette: .royalBlue)
        } trailing: {
            Picker("默认画质", selection: $playerSettingModel.defaultPlaybackQuality) {
                ForEach(DefaultPlaybackQuality.allCases, id: \.self) { quality in
                    Text(quality.title)
                        .tag(quality)
                }
            }
            .labelsHidden()
            .frame(minWidth: 160, alignment: .trailing)
            .help("进入直播间时按可用画质尽量匹配；网络较慢可选省流。")
        }
    }

    private var danmuSettingRow: some View {
        Button {
            showDanmuSetting = true
        } label: {
            PanelNavigationRow(
                title: "弹幕设置",
                subtitle: "显示、字体、速度和区域"
            ) {
                MacSettingsRowIcon(icon: .messagesSquare, palette: .messageGreen)
            }
        }
        .buttonStyle(.plain)
    }

    #if !APPSTORE
    private var checkUpdateRow: some View {
        Button {
            updaterViewModel.checkForUpdates()
        } label: {
            PanelNavigationRow(
                title: "检查更新",
                subtitle: updaterViewModel.canCheckForUpdates ? "查看新版本与更新说明" : "当前无法发起更新检查"
            ) {
                MacSettingsRowIcon(icon: .rotateCw, palette: .systemBlue)
            } trailing: {
                if !updaterViewModel.canCheckForUpdates {
                    PanelStatusBadge("不可用")
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(!updaterViewModel.canCheckForUpdates)
    }
    #endif

    private var openSourceRow: some View {
        Button {
            showOpenSourceList = true
        } label: {
            PanelNavigationRow(
                title: "开源许可",
                subtitle: "查看第三方依赖与授权信息"
            ) {
                MacSettingsRowIcon(icon: .fileText, palette: .violet)
            }
        }
        .buttonStyle(.plain)
    }

    private var sponsorAcknowledgementsRow: some View {
        Button {
            showSponsorAcknowledgements = true
        } label: {
            PanelNavigationRow(
                title: "赞助商",
                subtitle: "查看支持 AngelLive 的合作伙伴"
            ) {
                MacSettingsRowIcon(icon: .heart, palette: .brandCoral)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
    }

    private var githubRow: some View {
        Link(destination: URL(string: "https://github.com/pcccccc/AngelLive")!) {
            PanelNavigationRow(
                title: "访问 GitHub",
                subtitle: "项目主页、问题反馈与更新记录",
                showsChevron: false
            ) {
                MacSettingsRowIcon(icon: .link, palette: .skyCyan)
            } trailing: {
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .buttonStyle(.plain)
    }

    private var supportDiagnosticsRow: some View {
        Button {
            showSupportDiagnostics = true
        } label: {
            PanelNavigationRow(
                title: "问题诊断与反馈",
                subtitle: "记录复现过程并在分享前预览报告"
            ) {
                MacSettingsRowIcon(icon: .activity, palette: .tangerine)
            } trailing: {
                if supportDiagnosticsService.isRecording {
                    Label("录制中", systemImage: "record.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("问题诊断与反馈")
        .accessibilityHint("打开诊断录制和报告预览")
    }

}

#Preview {
    #if !APPSTORE
    SettingView()
        .environmentObject(UpdaterViewModel())
    #else
    SettingView()
    #endif
}


// MARK: - Settings Navigation

struct MacSettingsAppearanceLinks: View {
    let appearanceDisabled: Bool
    let showAppearance: () -> Void
    let showTranslation: () -> Void

    var body: some View {
        platformAppearanceRow.disabled(appearanceDisabled)
        translationSettingRow
    }

    private var translationSettingRow: some View {
        Button {
            showTranslation()
        } label: {
            PanelNavigationRow(
                title: "翻译与字幕",
                subtitle: "翻译标题、弹幕和实时字幕"
            ) {
                MacSettingsRowIcon(icon: .languages, palette: .indigo)
            }
        }
        .buttonStyle(.plain)
    }

    private var platformAppearanceRow: some View {
        Button {
            showAppearance()
        } label: {
            PanelNavigationRow(title: "配置页外观", subtitle: "调整平台卡片、背景与顺序") {
                MacSettingsRowIcon(icon: .sparkles, palette: .brandCoral)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.platformAppearance")
    }
}

struct MacSettingsSyncLink: View {
    let action: () -> Void

    var body: some View {
        Button {
            action()
        } label: {
            PanelNavigationRow(
                title: "同步管理",
                subtitle: "iCloud 自动同步、手动上传/下载"
            ) {
                MacSettingsRowIcon(icon: .cloudSync, palette: .skyCyan)
            }
        }
        .buttonStyle(.plain)
    }
}
