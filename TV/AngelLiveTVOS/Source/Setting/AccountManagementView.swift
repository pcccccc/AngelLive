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
    @Environment(\.usesFullUI) private var usesFullUI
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

    private var usesFullUIBack: Bool { usesFullUI || isAuditFixture }
    private var isSettingsPanel: Bool { usesFullUIBack && recoveryPluginIDs == nil }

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
                    Button("返回") {
                        if usesFullUIBack { goBack() } else { dismiss() }
                    }
                }
            }
            accountContent
        }
        .interactiveDismissDisabled(usesFullUIBack && recoveryPluginIDs != nil)
        .tvFullUIBackCommand(enabled: usesFullUIBack && manualInputEntry == nil && !detailPresentation.isActive) {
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
        if usesFullUIBack && (manualInputEntry != nil || detailPresentation.isActive) { return }
        if case .platformDetail(let entry) = currentPage, recoveryPluginIDs?.count != 1 {
            if usesFullUIBack { returnPlatformID = entry.pluginId }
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
                    onBack: { goBack() },
                    onManualInput: { e in
                        manualInputEntry = e
                    },
                    isAuditFixture: isAuditFixture,
                    isSettingsPanel: isSettingsPanel,
                    presentation: $detailPresentation
                )
                .transition(isSettingsPanel
                    ? .tvSettingsSubpage(isDetail: true, reduceMotion: reduceMotion)
                    : .move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(usesFullUIBack ? TVFullUIMotion.panelSubpage(reduceMotion: reduceMotion)
                                  : .easeInOut(duration: 0.25), value: currentPage)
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
                            .font(TVFullUIType.cardMeta)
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
        // FullUI 在滚动区域内预留聚焦放大空间，列表上方的返回栏保持固定。
        ScrollView {
            VStack(spacing: 15) {
                sectionHeader("平台账号")

                if recoveryPluginIDs != nil && platforms.isEmpty {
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
            .padding(.horizontal, usesFullUIBack ? 24 : 0)
            .padding(.vertical, usesFullUIBack ? 8 : 0)
        }
        .scrollClipDisabled(!usesFullUIBack)
        .defaultFocus($focusedPlatformID, returnPlatformID)
        .onAppear {
            if usesFullUIBack, let returnPlatformID { focusedPlatformID = returnPlatformID }
        }
        .onExitCommand(perform: !usesFullUIBack && recoveryPluginIDs != nil ? { dismiss() } : nil)
        .task {
            guard recoveryPluginIDs == nil else { return }
            platforms = await PlatformLoginRegistry.shared.availablePlatforms()
            await PlatformCredentialSyncService.shared.refreshAllLoginStatus()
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
                            .font(isSettingsPanel ? TVFullUIType.cardMeta.monospacedDigit() : nil)
                    } else {
                        let isLoggedIn = statuses[entry.pluginId] == true
                        if isSettingsPanel {
                            Text(isLoggedIn ? "已登录" : "未登录")
                                .font(TVFullUIType.cardMeta.monospacedDigit())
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
                .colorMultiply(usesFullUIBack && focusedPlatformID == entry.pluginId ? .black : .white)
            }
            .frame(minHeight: isSettingsPanel ? TVFullUILayout.defaultControlHeight : nil)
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
    let onBack: () -> Void
    let onManualInput: (LoginPlatformEntry) -> Void
    let isAuditFixture: Bool
    let isSettingsPanel: Bool
    @Binding var presentation: TVAccountDetailPresentation

    @Environment(\.usesFullUI) private var usesFullUI
    @State private var isLoggedIn = false
    @State private var isValidating = false
    @State private var validationMessage: String?
    @FocusState private var credentialFocus: CredentialFocus?

    private enum CredentialFocus: Hashable {
        case account, token, deviceLogin, qrCode
    }

    private var usesScrollableDetail: Bool { usesFullUI || isAuditFixture }
    private var hasAPIAccount: Bool {
        !isAuditFixture && entry.supportsAPICredentials && PlatformAPITokenService.shared.statuses[entry.pluginId] != nil
    }

    /// 是否支持服务端 Cookie 验证
    private var supportsValidation: Bool {
        entry.auth?.supportsValidation ?? false
    }

    var body: some View {
        detailPage
            .onExitCommand(perform: usesScrollableDetail ? nil : onBack)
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
        if usesFullUI { credentialFocus = target }
    }

    private func restoreAccountFocus() {
        guard usesFullUI else { return }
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
        } else if usesScrollableDetail {
            GeometryReader { viewport in
                ScrollView {
                    detailContent
                        .padding(.horizontal, 24)
                        .padding(.vertical, 8)
                        .frame(minHeight: viewport.size.height)
                }
                .clipped()
            }
        } else {
            detailContent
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
                    .font(isSettingsPanel ? TVFullUIType.cardMeta : .subheadline)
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

// MARK: - 插件二维码登录页面

private struct TVPlatformLoginQRCodePageView: View {
    let entry: LoginPlatformEntry
    let onBack: () -> Void
    let onSucceeded: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.usesFullUI) private var usesFullUI
    @State private var service = PlatformLoginChallengeService()
    @State private var backgroundTimeoutTask: Task<Void, Never>?
    @State private var backgroundedAt: Date?
    @State private var verificationCode = ""
    @FocusState private var verificationFieldFocused: Bool

    var body: some View {
        let cancelChallenge: () -> Void = { cancelChallengeAndGoBack() }
        return challengeLifecycle
            .interactiveDismissDisabled(usesFullUI)
            .onExitCommand(perform: usesFullUI ? nil : cancelChallenge)
            .tvFullUIBackCommand(enabled: usesFullUI, perform: cancelChallenge)
    }

    private var challengeLifecycle: some View {
        content
            .padding(.horizontal, TVFullUILayout.horizontalSafeArea)
            .padding(.vertical, TVFullUILayout.verticalSafeArea)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(.container)
            .background(.thinMaterial)
            .task {
                service.start(entry: entry, platform: .tvOS)
            }
            .onChange(of: scenePhase) { _, newPhase in
                handleScenePhase(newPhase)
            }
            .onChange(of: service.state) { _, newState in
                guard case .awaitingVerification = newState else {
                    verificationCode = ""
                    return
                }
            }
            .onDisappear {
                cancelBackgroundTimeout()
                verificationCode = ""
                service.cancel()
            }
    }

    @ViewBuilder
    private var content: some View {
        switch service.state {
        case .idle, .creating:
            progressContent("正在创建二维码…")
        case .presenting(let presentation):
            challengeContent(presentation, scanned: false)
        case .scanned(let presentation):
            challengeContent(presentation, scanned: true)
        case .awaitingVerification(let presentation):
            verificationContent(presentation, isWorking: false)
        case .submittingVerification(let presentation):
            verificationContent(presentation, isWorking: true)
        case .requestingVerificationCode(let presentation):
            verificationContent(presentation, isWorking: true)
        case .validating:
            progressContent("正在验证登录信息…")
        case .succeeded(let success):
            successContent(success)
        case .failed(let failure):
            failureContent(failure)
        @unknown default:
            progressContent("正在准备扫码登录…")
        }
    }

    private func verificationContent(
        _ presentation: LoginChallengeVerificationPresentation,
        isWorking: Bool
    ) -> some View {
        VStack(spacing: 24) {
            Image(systemName: "message.badge.waveform.fill")
                .font(.system(size: 72))
                .foregroundStyle(.tint)
            Text("需要短信验证")
                .font(.title2.bold())
            Text(presentation.prompt)
                .font(.title3)
                .multilineTextAlignment(.center)
            if let destination = presentation.maskedDestination {
                Text("验证码已发送至 \(destination)")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            SecureField("短信验证码", text: $verificationCode)
                .textContentType(.oneTimeCode)
                .keyboardType(.numberPad)
                .focused($verificationFieldFocused)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)
                .onSubmit { submitVerificationCode(presentation) }
                .onChange(of: verificationCode) { _, value in
                    verificationCode = String(value.prefix(presentation.codeLength))
                }
            if let errorMessage = presentation.errorMessage {
                Text(errorMessage)
                    .font(.headline)
                    .foregroundStyle(errorMessage == "验证码已重新发送" ? Color.secondary : Color.red)
            }
            HStack(spacing: 20) {
                Button(isWorking ? "正在验证…" : "验证并继续") {
                    submitVerificationCode(presentation)
                }
                .disabled(isWorking || verificationCode.trimmingCharacters(in: .whitespacesAndNewlines).count != presentation.codeLength)
                resendButton(presentation, isWorking: isWorking)
                Button("返回") { onBack() }
            }
        }
        .onAppear { verificationFieldFocused = !isWorking }
    }

    @ViewBuilder
    private func resendButton(
        _ presentation: LoginChallengeVerificationPresentation,
        isWorking: Bool
    ) -> some View {
        if presentation.canResend {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = max(0, Int(ceil(presentation.resendAvailableAt?.timeIntervalSince(context.date) ?? 0)))
                Button(remaining > 0 ? "\(remaining) 秒后可重发" : "重新发送") {
                    service.resendVerificationCode()
                }
                .disabled(isWorking || remaining > 0)
            }
        }
    }

    private func submitVerificationCode(_ presentation: LoginChallengeVerificationPresentation) {
        let code = verificationCode
        guard code.trimmingCharacters(in: .whitespacesAndNewlines).count == presentation.codeLength else { return }
        verificationCode = ""
        service.submitVerificationCode(code)
    }

    private func challengeContent(_ presentation: LoginChallengePresentation, scanned: Bool) -> some View {
        GeometryReader { geometry in
            ScrollView {
                HStack(spacing: 88) {
                    challengeCode(presentation)
                        .accessibilityLabel("\(entry.displayName) 登录二维码")

                    VStack(alignment: .leading, spacing: 24) {
                        Label(
                            scanned ? "已扫码，请在手机上确认" : "等待扫码",
                            systemImage: scanned ? "iphone.radiowaves.left.and.right" : "qrcode.viewfinder"
                        )
                        .font(.title2.weight(.semibold))

                        Text(presentation.hint)
                            .font(TVFullUIType.body)
                            .foregroundStyle(.secondary)
                            .tvReadableCopy()
                            .fixedSize(horizontal: false, vertical: true)

                        Text("请保持此页面打开，登录完成后会自动保存。")
                            .font(TVFullUIType.cardMeta)
                            .foregroundStyle(.secondary)
                            .tvReadableCopy()
                            .fixedSize(horizontal: false, vertical: true)

                        Button("返回") { onBack() }
                            .padding(.top, 8)
                    }
                    .frame(maxWidth: 620, alignment: .leading)
                }
                .frame(maxWidth: 1120)
                .padding(.vertical, 24)
                // 内容较短时整体居中，长说明仍可完整滚动；兼容 tvOS 17。
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollClipDisabled()
        }
    }

    private func progressContent(_ message: String) -> some View {
        VStack(spacing: 22) {
            ProgressView()
                .scaleEffect(1.5)
            Text(message)
                .font(.title2.bold())
            Text("请保持此页面打开")
                .font(.headline)
                .foregroundStyle(.secondary)
            Button("返回") { onBack() }
                .padding(.top, 12)
        }
    }

    private func successContent(_ success: LoginChallengeSuccess) -> some View {
        VStack(spacing: 22) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 80))
                .foregroundStyle(.green)
            Text("登录成功")
                .font(.title2.bold())
            if let userName = success.userName, !userName.isEmpty {
                Text(userName)
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            Button("完成") { onSucceeded() }
                .padding(.top, 12)
        }
    }

    private func failureContent(_ failure: LoginChallengeFailure) -> some View {
        ScrollView {
            VStack(spacing: 22) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 72))
                    .foregroundStyle(.orange)
                Text("扫码登录失败")
                    .font(.title2.bold())
                Text(failure.message)
                    .font(TVFullUIType.body)
                    .foregroundStyle(.secondary)
                    .tvReadableCopy(maxWidth: 720, centered: true)

                HStack(spacing: 20) {
                    if failure.canRetry {
                        Button("重试") { service.retry() }
                    }
                    Button("返回并改用其他方式") { onBack() }
                }
                .padding(.top, 12)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        }
        .scrollClipDisabled()
    }

    private func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            let exceededTimeout = backgroundedAt.map {
                Date().timeIntervalSince($0) >= 60
            } ?? false
            cancelBackgroundTimeout()
            if exceededTimeout {
                cancelChallengeAndGoBack()
            }
        case .background:
            guard backgroundTimeoutTask == nil else { return }
            backgroundedAt = Date()
            backgroundTimeoutTask = Task { @MainActor in
                do {
                    try await Task.sleep(for: .seconds(60))
                } catch {
                    return
                }
                cancelChallengeAndGoBack()
            }
        case .inactive:
            break
        @unknown default:
            break
        }
    }

    private func cancelBackgroundTimeout() {
        backgroundTimeoutTask?.cancel()
        backgroundTimeoutTask = nil
        backgroundedAt = nil
    }

    private func cancelChallengeAndGoBack() {
        cancelBackgroundTimeout()
        service.cancel()
        onBack()
    }

    @ViewBuilder
    private func challengeCode(_ presentation: LoginChallengePresentation) -> some View {
        if usesFullUI {
            TVLoginQRCode(payload: presentation.qrContent, suppliedData: presentation.qrImageData)
        } else {
            let supplied = presentation.qrImageData.flatMap { UIImage(data: $0) }
            Image(uiImage: supplied ?? Common.generateQRCode(from: presentation.qrContent))
                .tvFullUIQRCode(size: 340)
        }
    }
}

private struct TVLoginQRCode: View {
    let payload: String
    let suppliedData: Data?
    @State private var supplied: (data: Data, image: UIImage?)?

    var body: some View {
        if let suppliedData, supplied?.data != suppliedData {
            ProgressView()
                .frame(width: 376, height: 376)
                .task(id: suppliedData) {
                    let image = await Self.decode(suppliedData)
                    guard !Task.isCancelled else { return }
                    supplied = (suppliedData, image)
                }
        } else if suppliedData != nil, let image = supplied?.image {
            // 插件提供的图片保留原有 340pt 图面与两侧各 18pt 静区。
            Image(uiImage: image).tvFullUIQRCode(size: 340)
        } else {
            TVRenderedQRCode(payload: payload, side: 376)
        }
    }

    @concurrent
    nonisolated private static func decode(_ data: Data) async -> UIImage? {
        UIImage(data: data)
    }
}

// MARK: - 通用手动输入页面

struct PlatformManualInputPageView: View {
    let entry: LoginPlatformEntry
    let onBack: () -> Void

    @Environment(AppState.self) private var appViewModel
    @Environment(\.usesFullUI) private var usesFullUI
    @ObservedObject private var syncService = PlatformCredentialSyncService.shared
    @State private var cookieInput = ""
    @State private var isValidating = false
    @State private var validationMessage: String?
    @State private var isSuccess = false

    /// 网站域名（从 manifest 获取，可能为 nil）
    private var websiteHost: String {
        entry.loginFlow?.websiteHost ?? entry.pluginId
    }

    /// Cookie 格式提示（从 manifest 获取）
    private var requiredCookieHint: String {
        entry.loginFlow?.requiredCookieHint ?? "需包含有效的登录 Cookie"
    }

    var body: some View {
        HStack(alignment: .center, spacing: 80) {
            // 左侧：输入区域
            VStack(alignment: .leading, spacing: 15) {
                Spacer()

                if isSuccess {
                    VStack(spacing: 20) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 80))
                            .foregroundColor(.green)
                        Text("设置成功")
                            .font(.title2.bold())
                        Button {
                            onBack()
                        } label: {
                            Text("完成")
                                .foregroundColor(.primary)
                        }
                        .padding(.top, 20)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                } else {
                    Text("手动输入 \(entry.displayName) Cookie")
                        .font(.system(size: 38, weight: .bold))

                    TextField("请输入 \(entry.displayName) Cookie 字符串", text: $cookieInput)
                        .frame(maxWidth: 700, alignment: .leading)

                    if let message = validationMessage {
                        Text(message)
                            .font(.subheadline)
                            .foregroundColor(.orange)
                    }

                    Button {
                        Task { await validateAndSave() }
                    } label: {
                        HStack {
                            Text("验证并保存")
                                .foregroundColor(.primary)
                            Spacer()
                            if isValidating {
                                ProgressView()
                            }
                        }
                    }
                    .frame(maxWidth: 700, alignment: .leading)
                    .disabled(cookieInput.isEmpty || isValidating)

                    // 帮助信息
                    VStack(alignment: .leading, spacing: 12) {
                        Text("如何获取 Cookie")
                            .font(.headline)

                        // 引导用户去 iOS/macOS 端走更顺畅的同步路径,Cookie 手输只是兜底。
                        Text("也可从 iPhone、iPad 或 Mac 通过局域网或 iCloud 同步。")
                            .font(TVFullUIType.panelSection)
                            .tvReadableCopy()
                            .foregroundStyle(.primary)
                            .padding(.bottom, 4)

                        Text("1. 在电脑浏览器中登录 \(websiteHost)")
                            .font(TVFullUIType.cardMeta)
                            .foregroundColor(.secondary)
                        Text("2. 按 F12 打开开发者工具")
                            .font(TVFullUIType.cardMeta)
                            .foregroundColor(.secondary)
                        Text("3. 切换到 Network (网络) 标签")
                            .font(TVFullUIType.cardMeta)
                            .foregroundColor(.secondary)
                        Text("4. 刷新页面，点击任意请求")
                            .font(TVFullUIType.cardMeta)
                            .foregroundColor(.secondary)
                        Text("5. 在 Headers 中找到 Cookie 字段并复制")
                            .font(TVFullUIType.cardMeta)
                            .foregroundColor(.secondary)
                        Text("提示：\(requiredCookieHint)")
                            .font(TVFullUIType.cardMeta)
                            .tvReadableCopy()
                            .foregroundColor(.secondary)
                    }
                    .padding(.top, 20)
                }

                Spacer(minLength: 100)
            }
            .frame(maxWidth: 900, alignment: .leading)

            // 右侧：远程输入二维码
            cookieRemoteInputQRPanel
        }
        .padding(.horizontal, TVFullUILayout.horizontalSafeArea)
        .padding(.vertical, TVFullUILayout.verticalSafeArea)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.container)
        .background(.thinMaterial)
        .interactiveDismissDisabled(usesFullUI)
        .onExitCommand(perform: usesFullUI ? nil : onBack)
        .tvFullUIBackCommand(enabled: usesFullUI, perform: onBack)
        .onChange(of: appViewModel.remoteInputService.lastEvent?.id) {
            guard let event = appViewModel.remoteInputService.lastEvent,
                  event.field == .cookie else { return }
            cookieInput = event.value
            Task { await validateAndSave() }
        }
    }

    // MARK: - 远程输入二维码面板

    private var cookieRemoteInputQRPanel: some View {
        let service = appViewModel.remoteInputService
        let platformEncoded = entry.displayName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? entry.displayName
        let hintEncoded = requiredCookieHint.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let url = "http://\(service.localIPAddress):\(service.port)/cookie?platform=\(platformEncoded)&hint=\(hintEncoded)"
        return VStack(spacing: 16) {
            Spacer()
            if service.isRunning && !service.localIPAddress.isEmpty {
                Group {
                    if usesFullUI {
                        TVRenderedQRCode(payload: url)
                    } else {
                        Image(uiImage: Common.generateQRCode(from: url)).tvFullUIQRCode()
                    }
                }
                .accessibilityLabel("在手机上输入登录信息")

                Text("扫码用手机输入")
                    .font(.headline)
                    .fontWeight(.semibold)
                Text("在手机上粘贴 Cookie 更方便")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .tvReadableCopy(maxWidth: 360, centered: true)
            } else {
                ProgressView()
                Text("正在启动远程输入...")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private func validateAndSave() async {
        isValidating = true
        validationMessage = nil

        let result = await syncService.setManualCookie(pluginId: entry.pluginId, cookie: cookieInput)
        switch result {
        case .valid:
            isSuccess = true
        case .invalid(let reason):
            validationMessage = "Cookie 无效: \(reason)"
        case .expired:
            validationMessage = "Cookie 已过期"
        case .networkError(let message):
            validationMessage = "网络错误: \(message)"
        }

        isValidating = false
    }
}

// MARK: - 局域网同步页面视图

struct LANSyncPageView: View {
    @ObservedObject private var syncService = PlatformCredentialSyncService.shared
    let onBack: () -> Void
    @Environment(\.usesFullUI) private var usesFullUI

    @State private var isSuccess = false
    @State private var syncedPlatformSummary = ""

    var body: some View {
        Group {
            if usesFullUI {
                TVAccountSyncPanel(title: "局域网同步", subtitle: "数据同步 · 从同一网络中的设备接收登录信息。") {
                    pageContent
                }
            } else {
                pageContent
            }
        }
        .onExitCommand(perform: usesFullUI ? nil : onBack)
        .tvFullUIBackCommand(enabled: usesFullUI, perform: onBack)
        .task {
            guard usesFullUI, !isSuccess else { return }
            syncService.startBonjourListener()
        }
        .onDisappear {
            syncService.stopBonjourListener()
        }
        .onChange(of: syncService.lastBonjourSyncAt) { _, newValue in
            guard usesFullUI, newValue != nil else { return }
            syncService.stopBonjourListener()
            syncedPlatformSummary = platformSummary(syncService.lastBonjourSyncedPlatformIds)
            isSuccess = true
        }
    }

    private var pageContent: some View {
        VStack(spacing: usesFullUI ? 12 : 15) {
            Spacer(minLength: usesFullUI ? 0 : nil)

            // 状态区域
            VStack(spacing: 20) {
                if isSuccess {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 80))
                        .foregroundColor(.green)
                    Text("同步成功")
                        .font(.title2.bold())
                    Text(syncedPlatformSummary.isEmpty ? "登录信息已保存" : syncedPlatformSummary)
                        .font(usesFullUI ? TVFullUIType.cardMeta : .subheadline)
                        .foregroundColor(.secondary)
                    Button {
                        onBack()
                    } label: {
                        Text("完成")
                            .foregroundColor(.primary)
                    }
                    .padding(.top, 20)
                } else {
                    Image(systemName: "wifi")
                        .font(.system(size: 80))
                        .foregroundColor(.blue)
                    Text("等待连接...")
                        .font(.title2.bold())
                    if usesFullUI, let pairingCode = syncService.pairingCode {
                        Text("配对码 \(pairingCode)")
                            .font(.title2)
                            .monospacedDigit()
                            .accessibilityLabel("配对码 \(pairingCode.map(String.init).joined(separator: " "))")
                        Button("刷新配对码") {
                            syncService.refreshPairingCode()
                        }
                    } else {
                        ProgressView()
                            .scaleEffect(1.2)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, usesFullUI ? 16 : 40)

            // 操作步骤
            VStack(alignment: .leading, spacing: 16) {
                Text("操作步骤")
                    .font(.headline)

                StepRow(number: 1, text: "确保 Apple TV 和 iOS 在同一 Wi-Fi 网络")
                if usesFullUI {
                    StepRow(number: 2, text: "在 iPhone 或 iPad 上登录平台账号")
                    StepRow(number: 3, text: "在「设置 > 数据同步」中搜索 tvOS 设备")
                    StepRow(number: 4, text: "选择此 Apple TV 并输入电视显示的配对码")
                } else {
                    StepRow(number: 2, text: "在 iOS/macOS 端 Angel Live 中登录平台账号")
                    StepRow(number: 3, text: "点击「同步到 tvOS」按钮")
                    StepRow(number: 4, text: "选择此 Apple TV 设备")
                }
            }
            .padding(.top, 20)

            Button {
                onBack()
            } label: {
                HStack {
                    Text("返回")
                        .foregroundColor(.primary)
                    Spacer()
                }
            }
            .padding(.top, 10)

            Spacer(minLength: usesFullUI ? 0 : 200)
        }
    }

    private func platformSummary(_ pluginIds: [String]) -> String {
        guard !pluginIds.isEmpty else { return "登录信息已保存" }

        // 动态查找平台名称：从注册表获取 displayName
        let names: [String] = pluginIds.compactMap { pluginId in
            // 尝试通过 LiveType 获取名称（同步方式 fallback）
            if let liveType = LiveType(rawValue: pluginId) {
                return LiveParseTools.getLivePlatformName(liveType)
            }
            return pluginId
        }

        guard !names.isEmpty else { return "登录信息已保存" }
        return "已保存：\(names.joined(separator: "、"))"
    }
}

// MARK: - 辅助视图

struct StepRow: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(spacing: 15) {
            Text("\(number)")
                .font(.headline)
                .foregroundColor(.white)
                .frame(width: 40, height: 40)
                .background(Color.blue)
                .clipShape(Circle())

            Text(text)
                .font(.body)

            Spacer()
        }
    }
}

#Preview {
    AccountManagementView()
}
