//
//  SyncView.swift
//  AngelLive
//
//  Created by pangchong on 10/17/25.
//

import SwiftUI
import AngelLiveCore
import SharedAssets
import UniformTypeIdentifiers

struct SyncView: View {
    @Environment(AppFavoriteModel.self) var favoriteModel
    @Environment(\.applicationCapabilities) var capabilities
    @ObservedObject var syncService = PlatformCredentialSyncService.shared
    @State private var pluginSourceSyncService = PluginSourceSyncService()
    @State private var isSearching = false
    @State private var pairingDevice: PlatformCredentialSyncService.DiscoveredDevice?
    @State private var pairingCode = ""
    @State private var showingPairingPrompt = false
    @State private var sendingDeviceID: String?
    @State private var lanSendTask: Task<Void, Never>?
    @State private var lanSendResult: (message: String, didReceiveReceipt: Bool)?
    @State private var sendResult: String?
    @State private var sendSuccess = false
    @State private(set) var loggedInPlatformNames: [String] = []
    @State private(set) var cloudPluginSourceCount = 0
    @ScaledMetric(relativeTo: .caption) var guideIconSize: CGFloat = 14

    // iCloud 确认弹窗状态
    @State private var showUploadConfirm = false
    @State private var showDownloadConfirm = false
    @State private var showClearCloudConfirm = false
    @State private var confirmMessage = ""
    @State private(set) var isFetchingPreview = false
    @State private var isClearingCloudLoginInfo = false

    // 收藏备份导入导出
    @State private var showExportFormatDialog = false
    @State private var showExporter = false
    @State private var pendingExportDocument: FavoriteBackupDocument?
    @State private var pendingExportFilename: String = ""
    @State private var exportTask: Task<Void, Never>?
    @State private var showImporter = false
    @State private var importReport: FavoriteImportReport?
    @State private var showImportResult = false
    @State private var isImporting = false
    @State private var importErrorMessage: String?

    var body: some View {
        ScrollView {
            VStack(spacing: AppConstants.Spacing.lg) {
                iCloudStatusCard
                favoriteSyncToggleCard
                IOSPlatformAppearanceSyncControls(usesSyncCardLayout: true)
                syncStatsCard
                syncProgressCard
                if capabilities.supportsPluginAccounts {
                    loginInfoSyncCard
                    lanSyncCard
                    if let lanSendResult {
                        syncResultCard(
                            lanSendResult.message,
                            kubaiIcon: lanSendResult.didReceiveReceipt ? .circleCheck : .circleAlert,
                            color: lanSendResult.didReceiveReceipt ? AppConstants.Colors.success : AppConstants.Colors.warning
                        )
                    }
                    accountICloudSyncCard
                }
                favoriteBackupCard
                sendResultCard
                usageGuideCard
                if capabilities.supportsPluginAccounts {
                    clearCloudLoginInfoButton
                }

                Spacer(minLength: AppConstants.Spacing.xxl)
            }
            .padding()
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("数据同步")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadCloudPluginSourceCount() }
        .task(id: capabilities.supportsPluginAccounts) {
            guard capabilities.supportsPluginAccounts else {
                stopAccountSync()
                return
            }
            await syncService.refreshAllLoginStatus()
            guard !Task.isCancelled else { return }
            await loadLoggedInPlatformNames()
        }
        .onDisappear {
            exportTask?.cancel()
            exportTask = nil
            stopAccountSync()
        }
        .alert("输入配对码", isPresented: $showingPairingPrompt, presenting: pairingDevice) { device in
            TextField("6 位配对码", text: $pairingCode)
                .keyboardType(.asciiCapableNumberPad)
            Button("取消", role: .cancel) { clearPairingPrompt() }
            Button("开始同步") { sendToDevice(device) }
                .disabled(!isPairingCodeValid || sendingDeviceID != nil)
        } message: { device in
            Text("输入「\(device.name)」上显示的 6 位配对码，以发送本机的登录信息。")
        }
        .alert("同步到 iCloud", isPresented: $showUploadConfirm) {
            Button("取消", role: .cancel) {}
            Button("确定上传") {
                Task {
                    let outcome = await syncService.syncAllToICloud()
                    await loadLoggedInPlatformNames()
                    await MainActor.run {
                        applySyncOutcome(outcome, successMessage: "已同步到 iCloud")
                    }
                }
            }
        } message: {
            Text(confirmMessage)
        }
        .alert("从 iCloud 同步", isPresented: $showDownloadConfirm) {
            Button("取消", role: .cancel) {}
            Button("确定下载") {
                Task {
                    let outcome = await syncService.syncAllFromICloud()
                    await loadLoggedInPlatformNames()
                    await MainActor.run {
                        applySyncOutcome(outcome, successMessage: "已从 iCloud 同步到本地")
                    }
                }
            }
        } message: {
            Text(confirmMessage)
        }
        .alert("清理云端登录信息", isPresented: $showClearCloudConfirm) {
            Button("取消", role: .cancel) {}
            Button("确定清理", role: .destructive) {
                Task { await clearCloudLoginInfo() }
            }
        } message: {
            Text("确定要清理 iCloud 中保存的所有平台登录信息吗？此操作不会退出本机账号，但其他设备将无法再从 iCloud 下载这些登录信息。")
        }
        .confirmationDialog("选择导出格式", isPresented: $showExportFormatDialog, titleVisibility: .visible) {
            Button("Angel Live 完整格式（推荐）") {
                prepareExport(format: .angelLive)
            }
            Button("兼容 Simple Live 精简格式") {
                prepareExport(format: .simpleLive)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("完整格式保留全部信息；Simple Live 精简格式仅含 4 个核心字段，便于跨工具使用。")
        }
        .fileExporter(
            isPresented: $showExporter,
            document: pendingExportDocument,
            contentType: .json,
            defaultFilename: pendingExportFilename
        ) { result in
            switch result {
            case .success:
                sendResult = "已导出收藏文件"
                sendSuccess = true
            case .failure(let error):
                sendResult = "导出失败：\(error.localizedDescription)"
                sendSuccess = false
            }
            pendingExportDocument = nil
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.json]
        ) { result in
            switch result {
            case .success(let url):
                Task { await handleImportPickedFile(url) }
            case .failure(let error):
                importErrorMessage = "无法打开文件：\(error.localizedDescription)"
            }
        }
        .sheet(isPresented: $showImportResult) {
            if let report = importReport {
                FavoriteImportResultView(report: report) {
                    showImportResult = false
                }
            }
        }
        .alert("导入失败", isPresented: Binding(
            get: { importErrorMessage != nil },
            set: { if !$0 { importErrorMessage = nil } }
        )) {
            Button("好") { importErrorMessage = nil }
        } message: {
            Text(importErrorMessage ?? "")
        }
    }

    private var favoriteBackupCard: some View {
        VStack(spacing: AppConstants.Spacing.md) {
            HStack {
                SettingRowKubaiIcon(.archive, palette: .indigo, size: 28, frameWidth: 32)

                VStack(alignment: .leading, spacing: 2) {
                    Text("备份与迁移")
                        .font(.headline)
                        .foregroundStyle(AppConstants.Colors.primaryText)

                    Text("将收藏导出为 JSON 文件，或从文件导入")
                        .font(.caption)
                        .foregroundStyle(AppConstants.Colors.secondaryText)
                }

                Spacer()
            }

            Divider()

            Button {
                guard !favoriteModel.favoriteKeys.isEmpty else {
                    sendResult = "当前没有收藏可导出"
                    sendSuccess = false
                    return
                }
                showExportFormatDialog = true
            } label: {
                ICloudSyncActionRow(
                    title: "导出收藏到文件",
                    subtitle: "选择 Angel Live 完整或 Simple Live 精简格式",
                    isLoading: exportTask != nil,
                    kubaiIcon: .archiveUp,
                    kubaiPalette: .indigo
                )
            }
            .buttonStyle(.plain)
            .disabled(favoriteModel.favoriteKeys.isEmpty || exportTask != nil)

            Button {
                showImporter = true
            } label: {
                ICloudSyncActionRow(
                    title: "从文件导入收藏",
                    subtitle: "支持 Angel Live / Simple Live 两种格式",
                    isLoading: isImporting,
                    kubaiIcon: .archiveDown,
                    kubaiPalette: .violet
                )
            }
            .buttonStyle(.plain)
            .disabled(isImporting)
        }
        .padding()
        .background(AppConstants.Colors.materialBackground)
        .cornerRadius(AppConstants.CornerRadius.lg)
    }

    private var clearCloudLoginInfoButton: some View {
        Button(role: .destructive) {
            showClearCloudConfirm = true
        } label: {
            Label(isClearingCloudLoginInfo ? "正在清理..." : "清理云端登录信息", systemImage: "trash")
        }
        .buttonStyle(AppCTAButtonStyle(.sheetConfirm, hasIcon: true, isLoading: isClearingCloudLoginInfo))
        .disabled(isClearingCloudLoginInfo)
    }

    private var lanSyncCard: some View {
        VStack(spacing: AppConstants.Spacing.md) {
            HStack {
                SettingRowKubaiIcon(.wifi, palette: .mintTeal, size: 28, frameWidth: 32)

                VStack(alignment: .leading, spacing: 2) {
                    Text("局域网同步")
                        .font(.headline)
                        .foregroundStyle(AppConstants.Colors.primaryText)

                    Text("搜索同一局域网内的 tvOS 设备")
                        .font(.caption)
                        .foregroundStyle(AppConstants.Colors.secondaryText)
                }

                Spacer()
            }

            Divider()

            if isSearching {
                HStack {
                    ProgressView()
                        .scaleEffect(0.8)
                    Text("正在搜索 tvOS 设备...")
                        .font(.subheadline)
                        .foregroundStyle(AppConstants.Colors.secondaryText)
                }
                .padding(.vertical, AppConstants.Spacing.sm)
            }

            if !syncService.discoveredDevices.isEmpty {
                VStack(spacing: AppConstants.Spacing.sm) {
                    ForEach(syncService.discoveredDevices) { device in
                        Button {
                            pairingDevice = device
                            pairingCode = ""
                            showingPairingPrompt = true
                        } label: {
                            HStack {
                                SettingRowKubaiIcon(.tv, palette: .violet, size: 24, frameWidth: 28)

                                Text(device.name)
                                    .foregroundStyle(AppConstants.Colors.primaryText)

                                Spacer()

                                if sendingDeviceID == device.id {
                                    ProgressView()
                                        .scaleEffect(0.7)
                                        .accessibilityLabel("正在同步")
                                } else {
                                    Image(systemName: "arrow.right.circle.fill")
                                        .foregroundStyle(AppConstants.Colors.link)
                                }
                            }
                            .padding()
                            .background(Color.purple.opacity(0.1))
                            .cornerRadius(AppConstants.CornerRadius.md)
                        }
                        .disabled(sendingDeviceID != nil)
                    }
                }
            } else if !isSearching {
                Text("未发现 tvOS 设备")
                    .font(.subheadline)
                    .foregroundStyle(AppConstants.Colors.secondaryText)
                    .padding(.vertical, AppConstants.Spacing.sm)
            }

            Button(action: toggleSearch) {
                Label(isSearching ? "停止搜索" : "搜索 tvOS 设备", systemImage: isSearching ? "stop.fill" : "magnifyingglass")
            }
            .buttonStyle(AppCTAButtonStyle(isSearching ? .secondaryNeutral : .sheetConfirm, size: .sheet, hasIcon: true))
        }
        .padding()
        .background(AppConstants.Colors.materialBackground)
        .cornerRadius(AppConstants.CornerRadius.lg)
    }

    @ViewBuilder
    private var sendResultCard: some View {
        if let result = sendResult {
            syncResultCard(
                result,
                kubaiIcon: sendSuccess ? .circleCheck : .circleX,
                color: sendSuccess ? AppConstants.Colors.success : AppConstants.Colors.error
            )
        }
    }

    private func loadLoggedInPlatformNames() async {
        let names = await syncService.getLocalAuthenticatedPlatformNames()
        await MainActor.run {
            loggedInPlatformNames = names
        }
    }

    private func loadCloudPluginSourceCount() async {
        await pluginSourceSyncService.checkCloudForSources()
        cloudPluginSourceCount = pluginSourceSyncService.syncedSourceURLs.count
    }

    // MARK: - iCloud 确认逻辑

    func prepareUploadConfirm() async {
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

        confirmMessage = msg
        showUploadConfirm = true
    }

    func prepareDownloadConfirm() async {
        isFetchingPreview = true
        defer { isFetchingPreview = false }

        let preview = await syncService.fetchCloudSyncPreview()

        guard preview.latestTime != nil else {
            sendResult = "iCloud 中没有同步数据"
            sendSuccess = false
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

        confirmMessage = msg
        showDownloadConfirm = true
    }

    /// 按同步结果展示明确反馈:成功 / 部分失败 / 失败(原因 + 错误码)。
    private func applySyncOutcome(_ outcome: OperationOutcome, successMessage: String) {
        switch outcome {
        case .success:
            sendResult = successMessage
            sendSuccess = true
        case .partial(let error):
            sendResult = "部分同步失败：\(error.displayText)"
            sendSuccess = false
        case .failure(let error):
            sendResult = "同步失败：\(error.displayText)"
            sendSuccess = false
        }
    }

    // MARK: - Bonjour

    private func stopAccountSync() {
        lanSendTask?.cancel()
        lanSendTask = nil
        sendingDeviceID = nil
        if isSearching { syncService.stopBonjourBrowsing() }
        isSearching = false
        clearPairingPrompt()
        showUploadConfirm = false
        showDownloadConfirm = false
        showClearCloudConfirm = false
    }

    private var isPairingCodeValid: Bool {
        let digits = pairingCode.utf8
        let asciiDigits = UInt8(ascii: "0")...UInt8(ascii: "9")
        return digits.count == 6 && digits.allSatisfy { asciiDigits.contains($0) }
    }

    private func toggleSearch() {
        if isSearching {
            syncService.stopBonjourBrowsing()
            isSearching = false
        } else {
            syncService.startBonjourBrowsing()
            isSearching = true
        }
    }

    private func clearPairingPrompt() {
        showingPairingPrompt = false
        pairingDevice = nil
        pairingCode = ""
    }

    private func sendToDevice(_ device: PlatformCredentialSyncService.DiscoveredDevice) {
        defer { clearPairingPrompt() }
        guard isPairingCodeValid, sendingDeviceID == nil else { return }

        let code = pairingCode
        sendingDeviceID = device.id
        lanSendResult = nil

        lanSendTask = Task {
            guard !Task.isCancelled else { return }
            let didReceiveReceipt = await syncService.sendAllToDevice(device, pairingCode: code)
            guard !Task.isCancelled else { return }
            let message = didReceiveReceipt
                ? "已发送登录信息至 \(device.name)。请在电视上查看同步结果。"
                : "未能确认电视已收到登录信息。请查看电视上的同步状态，若仍在等待连接，请核对配对码后重试。"
            lanSendResult = (message, didReceiveReceipt)
            sendingDeviceID = nil
            lanSendTask = nil
        }
    }

    private func clearCloudLoginInfo() async {
        isClearingCloudLoginInfo = true
        let deletedCount = await syncService.clearAllICloudSessions()
        await MainActor.run {
            sendResult = deletedCount > 0 ? "已清理云端登录信息" : "云端没有可清理的登录信息"
            sendSuccess = true
            isClearingCloudLoginInfo = false
        }
    }

    static let syncDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    // MARK: - 收藏备份

    private func prepareExport(format: FavoriteBackupFormat) {
        guard exportTask == nil else { return }
        let rooms = favoriteModel.roomList
        let deviceName = currentDeviceName()
        exportTask = Task {
            defer { if !Task.isCancelled { exportTask = nil } }
            do {
                let data = try await Self.encodeBackup(rooms: rooms, format: format, deviceName: deviceName)
                guard !Task.isCancelled else { return }
                pendingExportDocument = FavoriteBackupDocument(data: data)
                pendingExportFilename = makeBackupFilename(format: format)
                showExporter = true
            } catch {
                guard !Task.isCancelled else { return }
                sendResult = "导出失败：\(error.localizedDescription)"
                sendSuccess = false
            }
        }
    }

    @concurrent
    private static func encodeBackup(rooms: [LiveModel], format: FavoriteBackupFormat, deviceName: String) async throws -> Data {
        try Task.checkCancellation()
        return try FavoriteBackupService.export(rooms: rooms, format: format, deviceName: deviceName)
    }

    private func makeBackupFilename(format: FavoriteBackupFormat) -> String {
        let timestampFormatter = DateFormatter()
        timestampFormatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = timestampFormatter.string(from: Date())
        let device = currentDeviceName().replacingOccurrences(of: "/", with: "-")
        switch format {
        case .angelLive:
            return "\(format.fileNamePrefix)-\(device)-\(stamp)"
        case .simpleLive:
            return "\(format.fileNamePrefix)-\(stamp)"
        }
    }

    @concurrent
    private static func readBackup(_ url: URL) async throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        return try Data(contentsOf: url)
    }

    private func handleImportPickedFile(_ url: URL) async {
        isImporting = true
        defer { isImporting = false }

        let data: Data
        do {
            data = try await Self.readBackup(url)
        } catch {
            importErrorMessage = "读取文件失败：\(error.localizedDescription)"
            return
        }

        do {
            let report = try await favoriteModel.importBackup(data)
            importReport = report
            showImportResult = true
        } catch {
            importErrorMessage = error.localizedDescription
        }
    }
}
