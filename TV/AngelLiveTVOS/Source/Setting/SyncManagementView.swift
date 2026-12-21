//
//  SyncManagementView.swift
//  AngelLiveTVOS
//
//  设置二级页:同步管理。三端对齐 iOS / macOS 的「同步管理」结构,集中管理:
//   - iCloud 自动同步登录态(开关 + 上传/下载 + 清理)
//   - 收藏 iCloud 同步
//   - 局域网同步(接收端,等待 iOS / macOS 推送)
//   - Simple Live 同步(扫码协议,给安卓 Simple Live 用,沿用老 SyncView)
//
//  视觉上对齐 AccountManagementView:半屏容器、纯文字行 + 状态 + chevron、二级详情页处理操作。
//

import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

// MARK: - 同步管理主视图

/// 账号与同步的设置半屏共用同一条标题和操作行对齐线。
struct TVAccountSyncPanel<Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                TVSettingsPanelHeader(title: title, subtitle: subtitle)
                    .padding(.bottom, 16)
                content()
            }
            .font(TVFullUIType.body)
            .padding(.vertical, TVFullUILayout.verticalSafeArea)
        }
        .tvSettingsScrollFade()
    }
}

struct SyncManagementView: View {
    private let onBack: (() -> Void)?
    @Environment(AppState.self) private var appViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var syncService = PlatformCredentialSyncService.shared
    @AppStorage(PlatformAppearanceSyncService.settingKey) private var platformAppearanceSyncEnabled = true
    @FocusState private var focusedRow: SyncRow?
    @State private var lastRow: SyncRow?
    @State private var currentPage: SyncPage = .main
    @State private var showSimpleLiveCover = false

    init(onBack: (() -> Void)? = nil) {
        self.onBack = onBack
    }

    private var supportsAccounts: Bool { appViewModel.capabilities.supportsPluginAccounts }

    private enum SyncPage: Hashable {
        case main, lanSync, iCloud, favorite, platformAppearance
    }

    private enum SyncRow: Hashable {
        case page(SyncPage)
        case scan
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if currentPage == .main {
                mainView
                    .transition(.tvSettingsSubpage(isDetail: false, reduceMotion: reduceMotion))
            } else {
                detailView
                    .transition(.tvSettingsSubpage(isDetail: true, reduceMotion: reduceMotion))
            }
        }
        .animation(TVFullUIMotion.panelSubpage(reduceMotion: reduceMotion), value: currentPage)
        .tvFullUIBackCommand(enabled: currentPage == .main && !showSimpleLiveCover && onBack != nil) {
            onBack?()
        }
        .onChange(of: supportsAccounts) { _, supported in
            guard !supported else { return }
            showSimpleLiveCover = false
            if currentPage == .iCloud || currentPage == .lanSync { currentPage = .main }
            if lastRow == .page(.iCloud) || lastRow == .page(.lanSync) || lastRow == .scan {
                lastRow = .page(.favorite)
            }
        }
        .fullScreenCover(isPresented: $showSimpleLiveCover, onDismiss: {
            focusedRow = supportsAccounts ? .scan : .page(.favorite)
        }) {
            SyncView()
                .environment(appViewModel)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { TVFullUICanvasBackground() }
                .interactiveDismissDisabled()
        }
    }

    @ViewBuilder
    private var detailView: some View {
        switch currentPage {
        case .main: EmptyView()
        case .lanSync: LANSyncPageView { currentPage = .main }
        case .iCloud: ICloudSyncDetailView { currentPage = .main }
        case .favorite: FavoriteSyncDetailView { currentPage = .main }
        case .platformAppearance: TVPlatformAppearanceSyncDetail { currentPage = .main }
        }
    }

    private var mainView: some View {
        TVAccountSyncPanel(
            title: "数据同步",
            subtitle: supportsAccounts ? "管理登录信息、收藏和平台页外观的同步方式。" : "管理收藏和平台页外观的同步方式。"
        ) {
            if supportsAccounts {
                VStack(alignment: .leading, spacing: 12) {
                    sectionHeader("登录信息同步")
                    syncRow("局域网同步", status: "推荐", row: .page(.lanSync))
                    syncRow("iCloud 同步", status: syncService.iCloudSyncEnabled ? "已开启" : "已关闭", row: .page(.iCloud))
                }
                .focusSection()
            }

            VStack(alignment: .leading, spacing: 12) {
                sectionHeader("收藏与外观")
                syncRow("收藏 iCloud 同步", status: appViewModel.favoriteViewModel.favoriteICloudSyncEnabled
                        ? "已开启" : "已关闭", row: .page(.favorite))
                if !supportsAccounts {
                    TVSettingToggleRow("iCloud 自动同步", isOn: $syncService.iCloudSyncEnabled)
                }
                let enabled = platformAppearanceSyncEnabled && syncService.iCloudSyncEnabled
                syncRow("平台页外观同步", status: enabled ? "已开启" : "已关闭", row: .page(.platformAppearance))
                    .accessibilityIdentifier("settings.platformAppearance.sync")
            }
            .padding(.top, supportsAccounts ? 20 : 0)
            .focusSection()

            if supportsAccounts {
                VStack(alignment: .leading, spacing: 12) {
                    sectionHeader("其他设备")
                    syncRow("收藏与历史记录", status: "扫码", row: .scan)
                }
                .padding(.top, 20)
                .focusSection()
            }
        }
        .defaultFocus($focusedRow, lastRow ?? .page(supportsAccounts ? .lanSync : .favorite))
        .onAppear {
            if let lastRow { focusedRow = lastRow }
        }
        .task(id: supportsAccounts) {
            if supportsAccounts { await syncService.refreshAllLoginStatus() }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(TVFullUIType.badge)
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }

    private func syncRow(_ title: LocalizedStringKey, status: String, row: SyncRow) -> some View {
        Button {
            lastRow = row
            switch row {
            case .page(let page): currentPage = page
            case .scan: showSimpleLiveCover = true
            }
        } label: {
            TVAppearanceControlLabel(title, value: Text(status))
        }
        .frame(minHeight: TVFullUILayout.defaultControlHeight)
        .focused($focusedRow, equals: row)
    }
}

// MARK: - iCloud 同步详情页

struct ICloudSyncDetailView: View {
    let onBack: () -> Void

    @ObservedObject private var syncService = PlatformCredentialSyncService.shared

    @State private var showUploadConfirm = false
    @State private var showDownloadConfirm = false
    @State private var showClearCloudConfirm = false
    @State private var iCloudConfirmMessage = ""
    @State private var isFetchingPreview = false
    @State private var isClearingCloudLoginInfo = false
    @State private var clearResultMessage: String?
    @State private var iCloudSyncResultMessage: String?
    @State private var iCloudSyncResultSuccess = false

    var body: some View {
        TVAccountSyncPanel(
            title: "iCloud 同步",
            subtitle: syncService.iCloudSyncEnabled
                ? "在已登录同一 iCloud 账号的设备之间同步平台登录信息。"
                : "自动同步已关闭，登录信息仅保存在本机。"
        ) {
            TVSettingToggleRow("iCloud 自动同步", isOn: $syncService.iCloudSyncEnabled)

            if syncService.iCloudSyncEnabled {
                if let lastSync = syncService.lastICloudSyncTime {
                    Text("上次同步 \(PlatformCredentialSyncService.formatSyncTime(lastSync))")
                        .font(TVFullUIType.cardMeta.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .tvReadableCopy()
                }

                Button {
                    Task { await prepareUploadConfirm() }
                } label: {
                    syncActionLabel("同步到 iCloud", working: isFetchingPreview)
                }
                .disabled(isFetchingPreview)

                Button {
                    Task { await prepareDownloadConfirm() }
                } label: {
                    syncActionLabel("从 iCloud 下载", working: isFetchingPreview)
                }
                .disabled(isFetchingPreview)

                if let result = iCloudSyncResultMessage {
                    Label {
                        Text(result)
                            .font(TVFullUIType.cardMeta)
                            .tvReadableCopy()
                    } icon: {
                        Image(systemName: iCloudSyncResultSuccess ? "checkmark.circle.fill" : "xmark.circle.fill")
                    }
                    .foregroundStyle(iCloudSyncResultSuccess ? Color.green : Color.red)
                }

                Button(role: .destructive) {
                    showClearCloudConfirm = true
                } label: {
                    syncActionLabel(isClearingCloudLoginInfo ? "正在清理…" : "清理云端登录信息",
                                    working: isClearingCloudLoginInfo)
                }
                .disabled(isClearingCloudLoginInfo)

                if let result = clearResultMessage {
                    Text(result)
                        .font(TVFullUIType.cardMeta)
                        .foregroundStyle(.secondary)
                        .tvReadableCopy()
                }
            }
        }
        .tvFullUIBackCommand(
            enabled: !showUploadConfirm && !showDownloadConfirm && !showClearCloudConfirm,
            perform: onBack
        )
        .alert("同步到 iCloud", isPresented: $showUploadConfirm) {
            Button("取消", role: .cancel) {}
            Button("确定上传") {
                Task {
                    let outcome = await syncService.syncAllToICloud()
                    await MainActor.run {
                        applySyncOutcome(outcome, successMessage: "已同步到 iCloud")
                    }
                }
            }
        } message: {
            Text(iCloudConfirmMessage)
        }
        .alert("从 iCloud 同步", isPresented: $showDownloadConfirm) {
            Button("取消", role: .cancel) {}
            Button("确定下载") {
                Task {
                    let outcome = await syncService.syncAllFromICloud()
                    await MainActor.run {
                        applySyncOutcome(outcome, successMessage: "已从 iCloud 同步到本地")
                    }
                }
            }
        } message: {
            Text(iCloudConfirmMessage)
        }
        .alert("清理云端登录信息", isPresented: $showClearCloudConfirm) {
            Button("取消", role: .cancel) {}
            Button("确定清理", role: .destructive) {
                Task { await clearCloudLoginInfo() }
            }
        } message: {
            Text("确定要清理 iCloud 中保存的所有平台登录信息吗？此操作不会退出本机账号，但其他设备将无法再从 iCloud 下载这些登录信息。")
        }
    }

    private func syncActionLabel(_ title: String, working: Bool) -> some View {
        HStack {
            Text(title)
            Spacer()
            if working { ProgressView() }
        }
    }

    /// 按同步结果展示明确反馈:成功 / 部分失败 / 失败(原因 + 错误码)。
    private func applySyncOutcome(_ outcome: OperationOutcome, successMessage: String) {
        switch outcome {
        case .success:
            iCloudSyncResultMessage = successMessage
            iCloudSyncResultSuccess = true
        case .partial(let error):
            iCloudSyncResultMessage = "部分同步失败：\(error.displayText)"
            iCloudSyncResultSuccess = false
        case .failure(let error):
            iCloudSyncResultMessage = "同步失败：\(error.displayText)"
            iCloudSyncResultSuccess = false
        }
    }

    private func clearCloudLoginInfo() async {
        isClearingCloudLoginInfo = true
        clearResultMessage = nil
        let deletedCount = await syncService.clearAllICloudSessions()
        await MainActor.run {
            clearResultMessage = deletedCount > 0 ? "已清理云端登录信息" : "云端没有可清理的登录信息"
            isClearingCloudLoginInfo = false
        }
    }

    private func prepareUploadConfirm() async {
        isFetchingPreview = true
        defer { isFetchingPreview = false }

        let preview = await syncService.fetchCloudSyncPreview()
        let localNames = await syncService.getLocalAuthenticatedPlatformNames()

        var msg = ""
        if let lastSync = syncService.lastICloudSyncTime {
            msg += "上次同步: \(PlatformCredentialSyncService.formatSyncTime(lastSync))\n"
        }
        if !localNames.isEmpty {
            msg += "本地已登录: \(localNames.joined(separator: "、"))\n"
        } else {
            msg += "本地无已登录平台\n"
        }
        msg += "\n"
        if let cloudTime = preview.latestTime {
            msg += "云端同步时间: \(PlatformCredentialSyncService.formatSyncTime(cloudTime))\n"
            msg += "云端已有平台: \(preview.platformNames.joined(separator: "、"))\n"
            msg += "\n上传后云端数据将被覆盖"
        } else {
            msg += "云端暂无数据"
        }

        iCloudConfirmMessage = msg
        showUploadConfirm = true
    }

    private func prepareDownloadConfirm() async {
        isFetchingPreview = true
        defer { isFetchingPreview = false }

        let preview = await syncService.fetchCloudSyncPreview()

        guard preview.latestTime != nil else {
            iCloudSyncResultMessage = "iCloud 中没有同步数据"
            iCloudSyncResultSuccess = false
            return
        }

        let localNames = await syncService.getLocalAuthenticatedPlatformNames()

        var msg = ""
        if let lastSync = syncService.lastICloudSyncTime {
            msg += "上次同步: \(PlatformCredentialSyncService.formatSyncTime(lastSync))\n"
        }
        if !localNames.isEmpty {
            msg += "本地已登录: \(localNames.joined(separator: "、"))\n"
        }
        msg += "\n"
        if let cloudTime = preview.latestTime {
            msg += "云端同步时间: \(PlatformCredentialSyncService.formatSyncTime(cloudTime))\n"
        }
        if !preview.platformNames.isEmpty {
            msg += "云端平台: \(preview.platformNames.joined(separator: "、"))\n"
        }
        msg += "\n下载后本地数据将被覆盖"

        iCloudConfirmMessage = msg
        showDownloadConfirm = true
    }
}

// MARK: - 收藏同步详情页

struct FavoriteSyncDetailView: View {
    let onBack: () -> Void

    @Environment(AppState.self) private var appViewModel

    var body: some View {
        let favorite = appViewModel.favoriteViewModel
        TVAccountSyncPanel(
            title: "收藏 iCloud 同步",
            subtitle: favorite.favoriteICloudSyncEnabled
                ? favorite.syncStatusDisplayText
                : "收藏仅保存在本机，其他设备看不到本机的收藏。"
        ) {
            let syncEnabled = Binding(
                get: { favorite.favoriteICloudSyncEnabled },
                set: { enabled in
                    favorite.favoriteICloudSyncEnabled = enabled
                    if enabled { Task { await favorite.pullToRefresh() } }
                }
            )
            TVSettingToggleRow("收藏 iCloud 同步", isOn: syncEnabled)

            if favorite.favoriteICloudSyncEnabled, let error = favorite.lastSyncError {
                Label {
                    Text("同步失败：\(error.displayText)")
                        .font(TVFullUIType.cardMeta)
                        .tvReadableCopy()
                } icon: {
                    Image(systemName: "icloud.slash")
                }
                .foregroundStyle(.red)
            }
        }
        .tvFullUIBackCommand(perform: onBack)
    }
}

#Preview {
    SyncManagementView()
        .environment(AppState())
}
