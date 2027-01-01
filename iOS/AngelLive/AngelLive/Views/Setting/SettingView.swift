//
//  SettingView.swift
//  AngelLive
//
//  Created by pangchong on 10/17/25.
//

import SwiftUI
import SharedAssets
import AngelLiveCore
import AngelLiveDiagnosticsUI
import AngelLiveDependencies
import Kingfisher

struct SettingView: View {
    @State private var generalSetting = GeneralSettingModel()
    @State private var cacheSizeText: String = "计算中..."
    @State private var isClearingCache = false
    @State private var showClearCacheConfirm = false
    @State private var cacheClearCompletion = false
    @State private var contentWidth: CGFloat = 0
    @State private var supportDiagnosticsService = SupportDiagnosticsService.shared
    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @Environment(\.applicationCapabilities) private var capabilities
    @Environment(\.supportDiagnosticsEnabled) private var supportDiagnosticsEnabled

    var body: some View {
        NavigationStack {
            List {
                settingsContent
            }
            .navigationDestination(for: IOSSettingsRoute.self) { route in
                Group {
                    switch route {
                    case .appearance: IOSPlatformAppearancePage(gridWidth: contentWidth)
                    case .general: GeneralSettingView()
                    case .danmaku: DanmuSettingView()
                    case .translation: TranslationSettingView()
                    case .sync: SyncView()
                    }
                }
                .tabBarHidden()
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { width in
                if contentWidth != width { contentWidth = width }
            }
            .listStyle(.insetGrouped)
            .environment(\.defaultMinListRowHeight, 44)
            .tabBarVisibilityRoot()
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
            .task {
                await refreshCacheSize()
            }
            .sensoryFeedback(.success, trigger: cacheClearCompletion)
        }
    }

    @ViewBuilder
    private var settingsContent: some View {
        Section {
            if capabilities.supportsPluginAccounts, !pluginAvailability.loginRequiredInstalledPluginIds.isEmpty {
                NavigationLink {
                    PlatformAccountLoginView()
                        .tabBarHidden()
                        .onAppear {
                            guard supportDiagnosticsEnabled else { return }
                            supportDiagnosticsService.recordAction(.openedAccountManagement)
                        }
                } label: {
                    SettingRowLabel("平台账号登录", icon: .userCheck, palette: .brandCoralChecked)
                }
            }

            NavigationLink {
                PluginManagementView()
                    .tabBarHidden()
                    .onAppear {
                        guard supportDiagnosticsEnabled else { return }
                        supportDiagnosticsService.recordAction(.openedPluginManagement)
                    }
            } label: {
                LabeledContent {
                    Text("\(pluginAvailability.installedPluginIds.count) 个已安装")
                        .font(.subheadline)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                } label: {
                    SettingRowLabel("插件管理", icon: .puzzle, palette: .mintTeal)
                }
            }

            NavigationLink(value: IOSSettingsRoute.sync) {
                SettingRowLabel("数据同步", icon: .cloudSync, palette: .skyCyan)
            }

            historyLink
        }

        IOSSettingsSections(includeSyncSection: false)

        Section {
            if supportDiagnosticsEnabled {
                diagnosticsLink
            }

            developerModeToggle

            Button {
                showClearCacheConfirm = true
            } label: {
                clearCacheLabel
            }
            .tint(.primary)
            .disabled(isClearingCache)
            .confirmationDialog("确认清除所有缓存?", isPresented: $showClearCacheConfirm, titleVisibility: .visible) {
                Button("清除缓存", role: .destructive) {
                    Task {
                        await clearAllCaches()
                        cacheClearCompletion.toggle()
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将清理图片缓存、插件旧版本及网络临时文件,不影响收藏与登录状态。")
            }
        } header: {
            Text("存储与调试")
        } footer: {
            Text(generalSetting.developerModeEnabled
                 ? "已启用浮动调试按钮，可随时查看插件运行日志；清理缓存仅移除图片缓存、插件旧版本及网络临时文件，不影响收藏、登录与已激活插件。"
                 : "清理缓存仅移除图片缓存、插件旧版本及网络临时文件，不影响收藏、登录与已激活插件。")
        }

        Section("关于") {
            licensesLink

            NavigationLink {
                SponsorAcknowledgementsView()
                    .tabBarHidden()
            } label: {
                SettingRowLabel("赞助商", icon: .heart, palette: .rosePink)
            }

            aboutLink
        }
    }

    private var licensesLink: some View {
        NavigationLink {
            OpenSourceListView()
                .tabBarHidden()
        } label: {
            SettingRowLabel("开源许可", icon: .fileText, palette: .violet)
        }
    }

    private var aboutLink: some View {
        NavigationLink {
            AboutUSView()
                .tabBarHidden()
        } label: {
            SettingRowLabel("关于", icon: .info, palette: .royalBlue)
        }
    }

    private var historyLink: some View {
        NavigationLink {
            HistoryListView(catalogRevision: pluginAvailability.catalogRevision)
                .tabBarHidden()
        } label: {
            SettingRowLabel("历史记录", icon: .history, palette: .amberOrange)
        }
    }

    private var diagnosticsLink: some View {
        NavigationLink {
            SupportDiagnosticsView()
                .tabBarHidden()
        } label: {
            LabeledContent {
                if supportDiagnosticsService.isRecording {
                    HStack(spacing: 6) {
                        Circle().fill(.red).frame(width: 6, height: 6)
                        Text("录制中")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            } label: {
                SettingRowLabel("问题诊断与反馈", icon: .activity, palette: .tangerine)
            }
        }
    }

    private var developerModeToggle: some View {
        @Bindable var setting = generalSetting
        return HStack(spacing: IOSSettingRowMetrics.iconToTitleSpacing) {
            SettingRowIcon(.wrench, palette: .steelBlue)
            Toggle(isOn: $setting.developerModeEnabled) {
                Text("开发者模式")
                    .font(.body)
                    .foregroundStyle(.primary)
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            }
        }
    }

    private var clearCacheLabel: some View {
        LabeledContent {
            if isClearingCache {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("清理中…")
                        .font(.subheadline)
                }
                .foregroundStyle(.secondary)
            } else {
                Text(cacheSizeText)
                    .font(.subheadline)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(.secondary)
            }
        } label: {
            SettingRowLabel("清除缓存", icon: .trash, palette: .coralRed)
        }
    }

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

// MARK: - CloudKit Status View

struct CloudKitStatusView: View {
    let stateString: String

    var body: some View {
        AppEmptyStateView(icon: .cloudAlert, tone: .warning, surface: .page,
                             title: "iCloud 状态异常", message: stateString)
            .navigationTitle("同步")
            .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    SettingView()
}


// MARK: - Settings Navigation

enum IOSSettingsRoute: Hashable {
    case appearance, general, danmaku, translation, sync
}

private struct IOSPlaybackSettingsLinks: View {
    var body: some View {
        NavigationLink(value: IOSSettingsRoute.general) {
            SettingRowLabel("通用设置", icon: .sliders, palette: .systemBlue)
        }
        NavigationLink(value: IOSSettingsRoute.danmaku) {
            SettingRowLabel("弹幕设置", icon: .messageSquare, palette: .messageGreen)
        }
        NavigationLink(value: IOSSettingsRoute.translation) {
            SettingRowLabel("翻译与字幕", icon: .languages, palette: .indigo)
        }
    }
}

struct IOSSettingsSections: View {
    var includeSyncSection = true

    var body: some View {
        // 应用设置
        Section {
            NavigationLink(value: IOSSettingsRoute.appearance) {
                SettingRowLabel("配置页外观", icon: .sparkles, palette: .brandCoral)
            }
            .accessibilityIdentifier("settings.platformAppearance")

            IOSPlaybackSettingsLinks()
        } header: {
            Text("播放与外观")
        }

        // 独立展示的同步入口用于外观演示。
        if includeSyncSection {
            Section {
                NavigationLink(value: IOSSettingsRoute.sync) {
                    SettingRowLabel("数据同步", icon: .cloudSync, palette: .skyCyan)
                }
            } header: {
                Text("同步")
            } footer: {
                Text("使用 iCloud 同步收藏和平台账号，也可将已登录的平台账号同步到 Apple TV。")
            }
        }
    }
}
