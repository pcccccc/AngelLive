//
//  MacPlatformLoginWebSheet.swift
//  AngelLiveMacOS
//
//  通用平台 Web 登录面板（macOS 版）。
//  所有登录参数来自 manifest.loginFlow。
//

import SwiftUI
import WebKit
import AngelLiveCore

struct MacPlatformLoginWebSheet: View {
    let pluginId: String
    let startsWithLogin: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.usesMacSettingsPresentation) private var usesSettingsPresentation
    @ObservedObject private var syncService = PlatformCredentialSyncService.shared

    @State private var entry: LoginPlatformEntry?
    @State private var currentWebView: WKWebView?
    @State private var statusText = "请在网页中完成登录，系统会自动保存会话并由宿主托管鉴权。"
    @State private var isSavingCookie = false
    @State private var isLoggedIn = false
    @State private var errorMessage: String?
    @State private var lastSavedCookieSignature: String?
    @State private var cookiePollingTimer: Timer?
    @State private var showWebView = false
    @State private var currentSession: PlatformSession?
    @State private var isValidating = false
    @State private var validationMessage: String?
    @State private var userDisplayName: String?
    @State private var loginLifecycle = PlatformWebLoginLifecycle()

    init(pluginId: String, startsWithLogin: Bool = false) {
        self.pluginId = pluginId
        self.startsWithLogin = startsWithLogin
    }

    var body: some View {
        NavigationStack {
            Group {
                if loginLifecycle.isInitialStatusLoaded, let entry {
                    if let attemptID = loginLifecycle.attemptID {
                        loginContent(entry: entry, attemptID: attemptID)
                    } else {
                        statusContent(entry: entry)
                    }
                } else {
                    ProgressView("加载中...")
                }
            }
            .navigationTitle(navigationTitle)
            .macSettingsPage(navigationTitle) {
                if isLoggedIn && !showWebView {
                    Button("退出登录", role: .destructive) { logout() }
                }
            }
            .toolbar {
                if !usesSettingsPresentation {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") {
                            stopCookiePolling()
                            dismiss()
                        }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        if isLoggedIn && !showWebView {
                            Button("退出登录", role: .destructive) {
                                logout()
                            }
                        }
                    }
                }
            }
        }
        .task {
            let generation = loginLifecycle.beginLoading()
            let loadedEntry = await PlatformLoginRegistry.shared.entry(pluginId: pluginId)
            guard !Task.isCancelled, loginLifecycle.isCurrentGeneration(generation) else { return }
            if !startsWithLogin {
                await reloadLoginStatus(generation: generation)
            }
            guard !Task.isCancelled, loginLifecycle.isCurrentGeneration(generation) else { return }
            entry = loadedEntry
            loginLifecycle.completeInitialStatus(
                generation: generation,
                isAuthenticated: isLoggedIn,
                startsWithLogin: startsWithLogin
            )
        }
        .onDisappear {
            stopCookiePolling()
        }
    }

    private var navigationTitle: String {
        let name = entry?.displayName ?? pluginId
        if isLoggedIn && !showWebView {
            return "\(name) 账号"
        }
        return "\(name) 登录"
    }

    @ViewBuilder
    private func statusContent(entry: LoginPlatformEntry) -> some View {
        Form {
            Section("账号信息") {
                LabeledContent("平台", value: entry.displayName)
                if let name = userDisplayName, !name.isEmpty {
                    LabeledContent("昵称", value: name)
                }
                if let uid = currentSession?.uid, !uid.isEmpty {
                    LabeledContent("UID", value: uid)
                }
                if let updatedAt = currentSession?.updatedAt {
                    LabeledContent("登录时间", value: updatedAt.formatted(date: .abbreviated, time: .shortened))
                }
                LabeledContent("状态") {
                    Text(sessionStateLabel)
                        .foregroundStyle(isLoggedIn ? AppConstants.Colors.success : .secondary)
                }
            }

            if entry.auth?.supportsValidation == true {
                Section {
                    HStack {
                        Button {
                            Task { await revalidate() }
                        } label: {
                            Text("重新校验凭证")
                        }
                        .disabled(isValidating)
                        if isValidating {
                            ProgressView().controlSize(.small)
                        }
                    }
                    if let validationMessage {
                        Text(validationMessage)
                            .font(.footnote)
                            .foregroundStyle(validationMessage.hasPrefix("✅") ? AppConstants.Colors.success : .red)
                    }
                } footer: {
                    Text("插件会调用 validateCredential 向平台校验 Cookie 是否仍然有效。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Button("重新登录") {
                    stopCookiePolling()
                    loginLifecycle.beginLoginAttempt()
                    lastSavedCookieSignature = nil
                    showWebView = true
                    statusText = "请在网页中完成登录，系统会自动保存会话并由宿主托管鉴权。"
                    errorMessage = nil
                }
            } footer: {
                Text("Cookie 过期或切换账号时点这里，会打开登录页重新抓取。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 420, minHeight: 320)
    }

    private var sessionStateLabel: String {
        switch currentSession?.state {
        case .some(.authenticated): return "已登录"
        case .some(.anonymous): return "匿名"
        case .some(.expired): return "已过期"
        case .some(.invalid): return "无效"
        case .none: return "未登录"
        @unknown default: return "未知"
        }
    }

    private func revalidate() async {
        let generation = loginLifecycle.generation
        isValidating = true
        validationMessage = nil
        let status = await PlatformSessionManager.shared.fetchCredentialStatus(pluginId: pluginId)
        guard loginLifecycle.isCurrentGeneration(generation) else { return }
        if let name = status?.userName, !name.isEmpty {
            userDisplayName = name
        }
        let result = await PlatformSessionManager.shared.validateSession(pluginId: pluginId)
        guard loginLifecycle.isCurrentGeneration(generation) else { return }
        await syncService.refreshLoginStatus(pluginId: pluginId)
        await reloadLoginStatus(generation: generation)
        guard loginLifecycle.isCurrentGeneration(generation) else { return }
        if !isLoggedIn {
            loginLifecycle.beginLoginAttempt()
        }
        switch result {
        case .valid:
            validationMessage = "✅ 凭证有效"
        case .expired:
            validationMessage = "Cookie 已过期，请重新登录"
        case .invalid(let reason):
            validationMessage = reason
        case .networkError(let message):
            validationMessage = "网络错误：\(message)"
        }
        isValidating = false
    }

    @ViewBuilder
    private func loginContent(entry: LoginPlatformEntry, attemptID: UUID) -> some View {
        if let loginFlow = entry.loginFlow {
        VStack(spacing: 0) {
            MacPlatformLoginWebView(
                pluginId: entry.pluginId,
                loginFlow: loginFlow,
                usesEphemeralSession: startsWithLogin,
                onWebViewCreated: { webView in
                    guard loginLifecycle.acceptsCallback(for: attemptID) else { return }
                    currentWebView = webView
                    startCookiePolling(entry: entry, attemptID: attemptID)
                },
                onNavigationStateChange: { title, url, didFinish in
                    guard loginLifecycle.acceptsCallback(for: attemptID) else { return }
                    updateNavigationStatus(title: title, url: url)
                    if didFinish {
                        pollCookieOnce(entry: entry, attemptID: attemptID)
                    }
                }
            )
            .id(attemptID)

            VStack(alignment: .leading, spacing: 8) {
                Text(statusText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                if isSavingCookie {
                    HStack {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在保存登录信息...")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.bar)
        }
        }
    }

    // MARK: - Navigation

    private func updateNavigationStatus(title: String?, url: URL?) {
        guard !isSavingCookie else { return }
        if let title, !title.isEmpty {
            statusText = title
        } else if let host = url?.host(), !host.isEmpty {
            statusText = "当前页面：\(host)"
        } else {
            statusText = "请在网页中完成登录，系统会自动保存会话并由宿主托管鉴权。"
        }
    }

    // MARK: - Cookie Polling (macOS 需要轮询)

    private func startCookiePolling(entry: LoginPlatformEntry, attemptID: UUID) {
        guard loginLifecycle.acceptsCallback(for: attemptID) else { return }
        cookiePollingTimer?.invalidate()
        cookiePollingTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { _ in
            // 线程前提:scheduledTimer 挂在当前(主)RunLoop,回调必在主线程,判断错误会 trap。
            MainActor.assumeIsolated {
                pollCookieOnce(entry: entry, attemptID: attemptID)
            }
        }
    }

    private func pollCookieOnce(entry: LoginPlatformEntry, attemptID: UUID) {
        guard loginLifecycle.acceptsCallback(for: attemptID),
              !isSavingCookie, let currentWebView else { return }
        guard let loginFlow = entry.loginFlow else { return }

        currentWebView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
            Task { @MainActor in
                guard loginLifecycle.acceptsCallback(for: attemptID), !isSavingCookie else { return }
                let filteredCookies = cookies.filter { cookie in
                    ManifestLoginFlow.matchesWebDomain(cookie.domain, allowedDomains: loginFlow.cookieDomains)
                }

                let cookieString = makeCookieString(from: filteredCookies)
                guard !cookieString.isEmpty else { return }
                guard containsAuthenticatedCookie(in: filteredCookies, loginFlow: loginFlow) else { return }

                let signature = makeCookieSignature(from: filteredCookies)
                guard signature != lastSavedCookieSignature else { return }
                await saveCookie(cookieString, entry: entry, cookies: filteredCookies, signature: signature, attemptID: attemptID)
            }
        }
    }

    private func stopCookiePolling() {
        cookiePollingTimer?.invalidate()
        cookiePollingTimer = nil
        loginLifecycle.stopLoginAttempt()
        currentWebView = nil
        isSavingCookie = false
        isValidating = false
    }

    private func saveCookie(_ cookieString: String, entry: LoginPlatformEntry, cookies: [HTTPCookie], signature: String, attemptID: UUID) async {
        guard loginLifecycle.acceptsCallback(for: attemptID) else { return }
        guard !cookieString.isEmpty else { return }

        isSavingCookie = true
        errorMessage = nil
        statusText = "检测到登录状态，正在保存..."

        let uid = entry.loginFlow.flatMap { extractUID(from: cookies, loginFlow: $0) }
        let shouldValidate = entry.auth?.supportsValidation ?? false

        let result = await PlatformSessionManager.shared.loginWithCookie(
            pluginId: pluginId,
            cookie: cookieString,
            uid: uid,
            source: .local,
            validateBeforeSave: shouldValidate
        )

        // The session manager owns any committed result. A departed page only
        // discards its UI callback; it must not undo a completed login.
        guard loginLifecycle.acceptsCallback(for: attemptID) else { return }
        switch result {
        case .valid:
            isLoggedIn = true
            showWebView = false
            stopCookiePolling()
            let generation = loginLifecycle.generation
            lastSavedCookieSignature = signature
            statusText = "登录信息已保存（宿主托管鉴权）"
            errorMessage = nil
            await syncService.refreshLoginStatus(pluginId: pluginId)
            if syncService.iCloudSyncEnabled {
                await syncService.syncAllToICloud()
            }
            await reloadLoginStatus(generation: generation)
            return
        case .expired:
            statusText = "登录信息已过期"
            errorMessage = "Cookie 已过期，请重新登录。"
        case .invalid(let reason):
            statusText = "登录信息无效"
            errorMessage = reason
        case .networkError(let message):
            statusText = "网络错误"
            errorMessage = message
        }

        isSavingCookie = false
    }

    // MARK: - Cookie 工具

    private func containsAuthenticatedCookie(in cookies: [HTTPCookie], loginFlow: ManifestLoginFlow) -> Bool {
        let names = Set(cookies.map(\.name))
        return loginFlow.authSignalCookies.contains { names.contains($0) }
    }

    private func makeCookieSignature(from cookies: [HTTPCookie]) -> String {
        cookies
            .sorted(by: { $0.name < $1.name })
            .map { "\($0.name)=\($0.value)" }
            .joined(separator: ";")
    }

    private func makeCookieString(from cookies: [HTTPCookie]) -> String {
        var deduplicated = [String: String]()
        for cookie in cookies {
            deduplicated[cookie.name] = cookie.value
        }
        return deduplicated
            .sorted(by: { $0.key < $1.key })
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "; ")
    }

    private func extractUID(from cookies: [HTTPCookie], loginFlow: ManifestLoginFlow) -> String? {
        let uidNames = loginFlow.uidCookieNames ?? []
        for name in uidNames {
            if let value = cookies.first(where: { $0.name == name })?.value, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    // MARK: - Actions

    private func logout() {
        stopCookiePolling()
        let generation = loginLifecycle.generation
        Task {
            await syncService.clearSession(pluginId: pluginId)
            if syncService.iCloudSyncEnabled {
                await syncService.syncAllToICloud()
            }
            await MainActor.run {
                guard loginLifecycle.isCurrentGeneration(generation) else { return }
                isLoggedIn = false
                currentSession = nil
                validationMessage = nil
                userDisplayName = nil
                showWebView = false
                statusText = "已退出登录"
                errorMessage = nil
                loginLifecycle.beginLoginAttempt()
            }
        }
    }

    private func reloadLoginStatus(generation: UUID) async {
        let session = await PlatformSessionManager.shared.getSession(pluginId: pluginId)
        guard !Task.isCancelled, loginLifecycle.isCurrentGeneration(generation) else { return }
        currentSession = session
        let loggedIn = session?.state == .authenticated
        isLoggedIn = loggedIn
        if loggedIn {
            showWebView = false
            Task {
                if let status = await PlatformSessionManager.shared.fetchCredentialStatus(pluginId: pluginId),
                   let name = status.userName, !name.isEmpty {
                    guard loginLifecycle.isCurrentGeneration(generation) else { return }
                    userDisplayName = name
                }
            }
        } else {
            userDisplayName = nil
        }
    }
}

// MARK: - WebView (macOS)

private struct MacPlatformLoginWebView: NSViewRepresentable {
    let pluginId: String
    let loginFlow: ManifestLoginFlow
    let usesEphemeralSession: Bool
    let onWebViewCreated: (WKWebView) -> Void
    let onNavigationStateChange: (String?, URL?, Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onNavigationStateChange: onNavigationStateChange)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = PlatformSessionManager.webLoginDataStore(
            pluginId: pluginId,
            usesEphemeralSession: usesEphemeralSession
        )

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        if let userAgent = loginFlow.userAgent {
            webView.customUserAgent = userAgent
        }

        DispatchQueue.main.async {
            onWebViewCreated(webView)
        }

        if let url = URL(string: loginFlow.loginURL) {
            var request = URLRequest(url: url)
            if let userAgent = loginFlow.userAgent {
                request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            }
            webView.load(request)
        }
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onNavigationStateChange: (String?, URL?, Bool) -> Void

        init(onNavigationStateChange: @escaping (String?, URL?, Bool) -> Void) {
            self.onNavigationStateChange = onNavigationStateChange
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            onNavigationStateChange(webView.title, webView.url, false)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onNavigationStateChange(webView.title, webView.url, true)
        }
    }
}
