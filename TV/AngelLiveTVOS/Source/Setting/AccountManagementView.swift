//
//  AccountManagementView.swift
//  SimpleLiveTVOS
//
//  Created by pangchong on 2024/11/28.
//

import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

// MARK: - 账号管理主视图

struct AccountManagementView: View {
    let recoveryPluginIDs: [String]?
    private let onBack: () -> Void
    private let isAuditFixture: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var platforms: [LoginPlatformEntry] = []
    @State private var currentPage: AccountPage = .main
    @State private var didLoadRecovery = false
    @State private var didLoadSettingsAccounts = false
    @State private var detailPresentation = TVAccountDetailPresentation()
    @State private var returnPlatformID: String?
    @FocusState private var focusedPlatformID: String?
    /// 手动输入 Cookie 走全屏 cover,盖住 SettingView 半屏容器外侧的平台 logo,
    /// 让获取 Cookie 的步骤说明能完整铺开。
    @State private var manualInputEntry: LoginPlatformEntry?

    init(recoveryPluginIDs: [String]? = nil, onBack: @escaping () -> Void = {}) {
        self.recoveryPluginIDs = recoveryPluginIDs
        self.onBack = onBack
        isAuditFixture = false
    }

    #if DEBUG
    init(auditRecoveryPlatforms: [LoginPlatformEntry]) {
        recoveryPluginIDs = auditRecoveryPlatforms.map(\.pluginId)
        onBack = {}
        isAuditFixture = true
        _platforms = State(initialValue: auditRecoveryPlatforms)
        _didLoadRecovery = State(initialValue: true)
        if auditRecoveryPlatforms.count == 1, let entry = auditRecoveryPlatforms.first {
            _currentPage = State(initialValue: .platformDetail(entry))
        }
    }
    #endif

    private var isSettingsPanel: Bool { recoveryPluginIDs == nil }

    enum AccountPage: Equatable {
        case main
        case platformDetail(LoginPlatformEntry)

        static func == (lhs: AccountPage, rhs: AccountPage) -> Bool {
            switch (lhs, rhs) {
            case (.main, .main): return true
            case (.platformDetail(let a), .platformDetail(let b)): return a.pluginId == b.pluginId
            default: return false
            }
        }
    }

    var body: some View {
        VStack(spacing: 28) {
            if recoveryPluginIDs != nil {
                HStack {
                    Text(recoveryTitle).font(.title2.bold())
                    Spacer()
                    Button("返回", action: goBack)
                }
            }
            accountContent
        }
        .interactiveDismissDisabled(recoveryPluginIDs != nil)
        .tvBackCommand(enabled: manualInputEntry == nil && !detailPresentation.isActive) {
            goBack()
        }
        .task {
            guard let recoveryPluginIDs, !didLoadRecovery else { return }
            if recoveryPluginIDs.isEmpty {
                platforms = await PlatformLoginRegistry.shared.availablePlatforms(for: .tvOS)
            } else {
                platforms = await PlatformLoginRegistry.shared.entries(pluginIDs: recoveryPluginIDs, for: .tvOS)
            }
            didLoadRecovery = true
            if recoveryPluginIDs.count == 1, let entry = platforms.first {
                currentPage = .platformDetail(entry)
            }
            await PlatformCredentialSyncService.shared.refreshAllLoginStatus()
        }
    }

    private func goBack() {
        if manualInputEntry != nil || detailPresentation.isActive { return }
        if case .platformDetail(let entry) = currentPage, recoveryPluginIDs?.count != 1 {
            returnPlatformID = entry.pluginId
            currentPage = .main
        } else if recoveryPluginIDs != nil {
            dismiss()
        } else {
            onBack()
        }
    }

    private var recoveryTitle: String {
        if case .platformDetail(let entry) = currentPage {
            return "登录 \(entry.displayName)"
        }
        return "选择需要登录的平台"
    }

    private var accountContent: some View {
        ZStack {
            switch currentPage {
            case .main:
                accountMainView
                    .transition(isSettingsPanel
                        ? .tvSettingsSubpage(isDetail: false, reduceMotion: reduceMotion)
                        : .opacity)
            case .platformDetail(let entry):
                PlatformDetailPageView(
                    entry: entry,
                    onManualInput: { e in
                        manualInputEntry = e
                    },
                    isAuditFixture: isAuditFixture,
                    isSettingsPanel: isSettingsPanel,
                    presentation: $detailPresentation
                )
                .transition(isSettingsPanel
                    ? .tvSettingsSubpage(isDetail: true, reduceMotion: reduceMotion)
                    : .tvSubpagePushTransition(isForward: true, reduceMotion: reduceMotion))
            }
        }
        .animation(TVMotion.panelSubpage(reduceMotion: reduceMotion), value: currentPage)
        .fullScreenCover(item: $manualInputEntry) { entry in
            PlatformManualInputPageView(
                entry: entry,
                onBack: { manualInputEntry = nil }
            )
        }
    }

    // MARK: - 主页面

    @ViewBuilder
    private var accountMainView: some View {
        if isSettingsPanel {
            TVAccountSyncPanel(title: "账号管理", subtitle: "选择平台，登录账号或管理已保存的凭证。") {
                if platforms.isEmpty {
                    if didLoadSettingsAccounts {
                        Text("已安装的插件暂未提供此设备支持的登录方式。")
                            .font(TVTypography.cardMeta)
                            .foregroundStyle(.secondary)
                            .tvReadableCopy()
                        Button("返回", action: onBack)
                    } else {
                        ProgressView("正在读取登录方式")
                    }
                } else {
                    TVAccountStatusContent(content: accountRows)
                }
            }
            .defaultFocus($focusedPlatformID, returnPlatformID ?? platforms.first?.pluginId)
            .task {
                let available = await PlatformLoginRegistry.shared.availablePlatforms(for: .tvOS)
                guard !Task.isCancelled else { return }
                platforms = available
                didLoadSettingsAccounts = true
                if let returnPlatformID, available.contains(where: { $0.pluginId == returnPlatformID }) {
                    focusedPlatformID = returnPlatformID
                }
                await PlatformCredentialSyncService.shared.refreshAllLoginStatus()
            }
        } else {
            accountList
        }
    }

    private var accountList: some View {
        // 平台列表在半屏容器里可能溢出,套 ScrollView 让 tvOS 焦点引擎自动滚动。
        // 在滚动区域内预留聚焦放大空间，列表上方的返回栏保持固定。
        ScrollView {
            VStack(spacing: 15) {
                sectionHeader("平台账号")

                if platforms.isEmpty {
                    if didLoadRecovery {
                        Text("对应插件未安装，或未提供此设备支持的登录方式。")
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView("正在读取登录方式")
                    }
                }

                if isAuditFixture {
                    accountRows([:])
                } else {
                    TVAccountStatusContent(content: accountRows)
                }

                Spacer(minLength: 200)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 8)
        }
        .defaultFocus($focusedPlatformID, returnPlatformID)
        .onAppear {
            if let returnPlatformID { focusedPlatformID = returnPlatformID }
        }
    }

    private func accountRows(_ statuses: [String: Bool]) -> some View {
        ForEach(platforms) { entry in
            Button {
                currentPage = .platformDetail(entry)
            } label: {
                HStack(spacing: 15) {
                    Text(entry.displayName)
                        .foregroundColor(.primary)
                        .lineLimit(isSettingsPanel ? 2 : nil)
                    Spacer()
                    if entry.loginChallenge?.isSupportedByCurrentHost == true {
                        Image(systemName: "qrcode")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("支持扫码登录")
                    }
                    if entry.supportsAPICredentials && !isAuditFixture {
                        PlatformAPITokenStatusLabel(pluginId: entry.pluginId)
                            .font(isSettingsPanel ? TVTypography.cardMeta.monospacedDigit() : nil)
                    } else {
                        let isLoggedIn = statuses[entry.pluginId] == true
                        if isSettingsPanel {
                            Text(isLoggedIn ? "已登录" : "未登录")
                                .font(TVTypography.cardMeta.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        } else {
                            Text(isLoggedIn ? "已登录" : "未登录")
                                .font(.system(size: 30))
                                .foregroundStyle(isLoggedIn ? Color.green : Color.gray)
                        }
                    }
                    Image(systemName: "chevron.right")
                        .foregroundStyle(.secondary)
                }
                .colorMultiply(focusedPlatformID == entry.pluginId ? TVSurface.focusForeground : .white)
            }
            .frame(minHeight: isSettingsPanel ? TVLayout.defaultControlHeight : nil)
            .focused($focusedPlatformID, equals: entry.pluginId)
        }
    }

    // MARK: - 分组标题

    /// 半屏列表里的分组标题,用层次替代一堵平铺的按钮墙。
    private func sectionHeader(_ title: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.top, 10)
    }
}

private struct TVAccountStatusContent<Content: View>: View {
    @ObservedObject private var syncService = PlatformCredentialSyncService.shared
    let content: ([String: Bool]) -> Content

    var body: some View {
        content(syncService.loggedInByPluginId)
    }
}

// MARK: - 平台详情页面

private struct TVAccountDetailPresentation {
    var showLogoutConfirm = false
    var showQRCodeLogin = false
    var showAPIToken = false
    var showDeviceLogin = false
    var showAPIAccount = false

    var isActive: Bool {
        showLogoutConfirm || showQRCodeLogin || showAPIToken || showDeviceLogin || showAPIAccount
    }
}

private struct PlatformDetailPageView: View {
    let entry: LoginPlatformEntry
    let onManualInput: (LoginPlatformEntry) -> Void
    let isAuditFixture: Bool
    let isSettingsPanel: Bool
    @Binding var presentation: TVAccountDetailPresentation

    @State private var isLoggedIn = false
    @State private var isValidating = false
    @State private var validationMessage: String?
    @FocusState private var credentialFocus: CredentialFocus?

    private enum CredentialFocus: Hashable {
        case account, token, deviceLogin, qrCode
    }

    private var hasAPIAccount: Bool {
        !isAuditFixture && entry.supportsAPICredentials && PlatformAPITokenService.shared.statuses[entry.pluginId] != nil
    }

    /// 是否支持服务端 Cookie 验证
    private var supportsValidation: Bool {
        entry.auth?.supportsValidation ?? false
    }

    var body: some View {
        detailPage
            .fullScreenCover(isPresented: $presentation.showAPIAccount, onDismiss: { restoreAccountFocus() }) {
                let closeAccount: () -> Void = { presentation.showAPIAccount = false }
                PlatformAPIAccountView(entry: entry, onClose: closeAccount, onChangeLogin: closeAccount)
            }
            .fullScreenCover(isPresented: $presentation.showAPIToken, onDismiss: { restoreFocus(.token) }) {
                PlatformAPITokenView(entry: entry, onClose: { presentation.showAPIToken = false })
            }
            .fullScreenCover(isPresented: $presentation.showDeviceLogin, onDismiss: { restoreFocus(.deviceLogin) }) {
                PlatformDeviceLoginView(entry: entry, onClose: { presentation.showDeviceLogin = false })
            }
            .alert("退出登录", isPresented: $presentation.showLogoutConfirm) {
                Button("取消", role: .cancel) {}
                Button("确定", role: .destructive) { logout() }
            } message: {
                Text("确定要退出\(entry.displayName)登录吗？")
            }
            .fullScreenCover(isPresented: $presentation.showQRCodeLogin, onDismiss: { restoreFocus(.qrCode) }) {
                TVPlatformLoginQRCodePageView(
                    entry: entry,
                    onBack: { presentation.showQRCodeLogin = false },
                    onSucceeded: {
                        presentation.showQRCodeLogin = false
                        Task { await refreshStatus() }
                    }
                )
            }
            .task {
                guard !isAuditFixture else { return }
                await refreshStatus()
            }
    }

    private func restoreFocus(_ target: CredentialFocus) {
        credentialFocus = target
    }

    private func restoreAccountFocus() {
        if hasAPIAccount {
            credentialFocus = .account
        } else if entry.supportsDeviceCode {
            credentialFocus = .deviceLogin
        } else if entry.supportsAPIToken {
            credentialFocus = .token
        }
    }

    @ViewBuilder
    private var detailPage: some View {
        if isSettingsPanel {
            TVAccountSyncPanel(title: entry.displayName, subtitle: "账号管理 · 登录方式与登录状态") {
                detailContent
            }
        } else {
            GeometryReader { viewport in
                ScrollView {
                    detailContent
                        .padding(.horizontal, 24)
                        .padding(.vertical, 8)
                        .frame(minHeight: viewport.size.height)
                }
                .clipped()
            }
        }
    }

    private var detailContent: some View {
        VStack(spacing: isSettingsPanel ? 12 : 15) {
            if !isSettingsPanel { Spacer() }

            // 状态显示区域
            Group {
                if entry.supportsAPICredentials && !isAuditFixture { PlatformAPITokenStatusLabel(pluginId: entry.pluginId) }
                else { statusSection }
            }
                .frame(maxWidth: .infinity)
                .padding(.vertical, isSettingsPanel ? 16 : 40)

            // 已登录时的操作
            if hasAPIAccount {
                Button("账号信息与凭证验证") { presentation.showAPIAccount = true }
                    .focused($credentialFocus, equals: .account)
            }
            if isLoggedIn && entry.loginFlow != nil {
                // 支持验证的平台：验证 Cookie
                if supportsValidation {
                    Button {
                        Task { await validateCookie() }
                    } label: {
                        HStack {
                            Text("验证 Cookie")
                                .foregroundColor(.primary)
                            Spacer()
                            if isValidating {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isValidating)
                }

                // 退出登录
                Button {
                    presentation.showLogoutConfirm = true
                } label: {
                    HStack {
                        Text("退出登录")
                            .foregroundColor(.primary)
                        Spacer()
                    }
                }
            }

            if entry.methods(for: .tvOS).contains(.deviceCode) {
                Button("登录 \(entry.displayName)") { if !isAuditFixture { presentation.showDeviceLogin = true } }
                    .focused($credentialFocus, equals: .deviceLogin)
            }
            if entry.methods(for: .tvOS).contains(.apiToken) {
                Button(PlatformLoginMethod.apiToken.title) { if !isAuditFixture { presentation.showAPIToken = true } }
                    .focused($credentialFocus, equals: .token)
            }
            if entry.methods(for: .tvOS).contains(.qrCode) {
                Button {
                    if !isAuditFixture { presentation.showQRCodeLogin = true }
                } label: {
                    HStack {
                        Text(isLoggedIn ? "扫码重新登录" : "扫码登录")
                            .foregroundColor(.primary)
                        Spacer()
                        Image(systemName: "qrcode.viewfinder")
                            .foregroundStyle(.secondary)
                    }
                }
                .focused($credentialFocus, equals: .qrCode)
            }

            if entry.methods(for: .tvOS).contains(.manualCookie) {
                Button {
                    if !isAuditFixture { onManualInput(entry) }
                } label: {
                    HStack {
                        Text("手动输入 Cookie")
                            .foregroundColor(.primary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if !isSettingsPanel { Spacer(minLength: 200) }
        }
    }

    // MARK: - 状态显示

    @ViewBuilder
    private var statusSection: some View {
        VStack(spacing: 16) {
            if isValidating {
                ProgressView()
                    .scaleEffect(1.5)
                Text("正在验证...")
                    .font(.headline)
            } else if let error = validationMessage {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 60))
                    .foregroundStyle(.orange)
                Text("验证失败")
                    .font(.title2)
                Text(error)
                    .font(isSettingsPanel ? TVTypography.cardMeta : .subheadline)
                    .foregroundStyle(.secondary)
                    .tvReadableCopy(centered: true)
            } else if isLoggedIn {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 60))
                    .foregroundStyle(.green)
                Text("已登录")
                    .font(.title2)
            } else {
                Image(systemName: "person.circle.fill")
                    .font(.system(size: 60))
                    .foregroundStyle(.secondary)
                Text("未登录")
                    .font(.title2)
            }
        }
    }

    // MARK: - 状态刷新

    private func refreshStatus() async {
        let syncService = PlatformCredentialSyncService.shared
        await syncService.refreshLoginStatus(pluginId: entry.pluginId)
        isLoggedIn = syncService.isLoggedIn(pluginId: entry.pluginId)
        if isLoggedIn && supportsValidation {
            await validateCookie()
        }
    }

    // MARK: - Cookie 验证

    private func validateCookie() async {
        isValidating = true
        validationMessage = nil

        let result = await PlatformSessionManager.shared.validateSession(pluginId: entry.pluginId)

        switch result {
        case .valid:
            validationMessage = nil
        case .invalid(let reason):
            validationMessage = "Cookie 无效: \(reason)"
        case .expired:
            validationMessage = "Cookie 已过期"
        case .networkError(let message):
            validationMessage = "网络错误: \(message)"
        }

        isValidating = false
    }

    // MARK: - 退出登录

    private func logout() {
        Task {
            await PlatformCredentialSyncService.shared.clearSession(pluginId: entry.pluginId)
        }
        isLoggedIn = false
        validationMessage = nil
    }
}

#Preview {
    AccountManagementView()
}
