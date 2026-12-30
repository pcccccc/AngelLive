import SwiftUI
import SharedAssets

/// Presented by the hosts' plugin account settings.
public struct PlatformAPITokenView: View {
    private let entry: LoginPlatformEntry
    private let kind: PlatformAPICredentialKind
    @Environment(\.dismiss) private var dismiss
    @Environment(\.usesPlayerSheets) private var usesPlayerSheets
    @Environment(\.usesMacSettingsPresentation) private var usesSettingsPresentation
    #if os(tvOS)
    @Environment(\.tvBackNavigation) private var tvBackNavigation
    private var onTVDismiss: (() -> Void)?
    #endif
    @State private var service = PlatformAPITokenService.shared
    @State private var token = ""
    @State private var clientId = ""
    @State private var clientSecret = ""
    @State private var operation: Task<Void, Never>?
    @State private var isWorking = false
    @State private var errorMessage: String?

    public init(entry: LoginPlatformEntry, kind: PlatformAPICredentialKind = .token) {
        self.entry = entry
        self.kind = kind
    }

    #if os(tvOS)
    public init(entry: LoginPlatformEntry, kind: PlatformAPICredentialKind = .token, onClose: @escaping () -> Void) {
        self.init(entry: entry, kind: kind)
        onTVDismiss = onClose
    }
    #endif

    public var body: some View {
        NavigationStack {
            Group {
                #if os(iOS)
                if usesPlayerSheets {
                    Form { credentialFields }
                } else {
                    settingsContent
                }
                #else
                settingsContent
                #endif
            }
            .navigationTitle("\(entry.displayName) API 凭据")
            .macSettingsPage("\(entry.displayName) API 凭据")
            .playerSheetNavigationWhenPresented(Text("\(entry.displayName) API 凭据"))
            #if os(tvOS)
            .tvBackCommand(enabled: tvBackNavigation && !isWorking) { close() }
            #endif
        }
        #if os(tvOS)
        .interactiveDismissDisabled(tvBackNavigation)
        #endif
        .task { await service.load(pluginId: entry.pluginId) }
        #if os(macOS)
        .frame(minWidth: 500, minHeight: 440)
        #endif
        .onDisappear {
            resetInput()
            operation?.cancel()
        }
    }

    private var settingsContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                credentialFields
            }
            .padding(usesSettingsPresentation ? 30 : 24)
            .frame(maxWidth: usesSettingsPresentation ? .infinity : 640)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private var credentialFields: some View {
        Label(service.statusText(pluginId: entry.pluginId), systemImage: "key.fill")
            .font(.headline)
        if let status = service.statuses[entry.pluginId] {
            LabeledContent("当前配置", value: status.credentialKind == "client_credentials" ? "Client ID 与 Client Secret" : "Access Token")
            if let clientId = status.clientId, !clientId.isEmpty {
                LabeledContent("Client ID", value: clientId)
            }
            if let expiry = status.expireAt, expiry > 0 {
                LabeledContent("到期时间") {
                    Text(Date(timeIntervalSince1970: expiry), format: .dateTime)
                }
            } else { Text("到期时间未知").foregroundStyle(.secondary) }
            if let type = status.tokenType { LabeledContent("Token 类型", value: type) }
        }
        Text(kind == .clientCredentials
             ? "填写应用的 Client ID 和 Client Secret，插件将自动获取并更新 API 授权。此配置不代表个人账号登录。"
             : "API 凭据用于插件浏览授权，不代表个人账号登录。请在其他设备或浏览器中获取 Access Token，再粘贴到这里。")
            .foregroundStyle(.secondary)
        if kind == .clientCredentials {
            credentialInput("Client ID", text: $clientId)
            credentialInput("Client Secret", text: $clientSecret)
            Text("应用凭据仅保存在本机安全存储中，自动续期由插件处理。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            credentialInput("Access Token", text: $token)
            Text("支持纯 Token、Bearer 或 OAuth 前缀。此方式需要手动更换过期 Token。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if let error = errorMessage ?? service.failures[entry.pluginId] {
            Text(error).foregroundStyle(.red)
        }
        #if !os(iOS)
        if isWorking { ProgressView("正在校验…") }
        #endif
        Button(saveButtonTitle) { save() }
            #if os(iOS)
            .buttonStyle(AppCTAButtonStyle(.sheetConfirm, isLoading: isWorking))
            .accessibilityLabel(isWorking ? "正在校验…" : saveButtonTitle)
            #else
            .buttonStyle(.borderedProminent)
            #endif
            .disabled(isWorking || isInputEmpty)
        if service.statuses[entry.pluginId] != nil {
            Button("清除当前 API 配置", role: .destructive) { clear() }
                #if os(iOS)
                .buttonStyle(AppCTAButtonStyle(.primary))
                #endif
                .disabled(isWorking)
        }
        if !usesSettingsPresentation && !usesPlayerSheets {
            Button("关闭") { close() }
                #if os(iOS)
                .buttonStyle(AppCTAButtonStyle(.secondaryNeutral))
                #elseif os(tvOS)
                .disabled(tvBackNavigation && isWorking)
                #endif
        }
    }

    private func credentialInput(_ title: String, text: Binding<String>) -> some View {
        Group {
            #if os(iOS)
            TextField(title, text: text)
            #else
            SecureField(title, text: text)
            #endif
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 12)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
        .autocorrectionDisabled()
        #if !os(macOS)
        .textInputAutocapitalization(.never)
        #endif
    }

    private var isInputEmpty: Bool {
        let values = kind == .clientCredentials ? [clientId, clientSecret] : [token]
        return values.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private var saveButtonTitle: String {
        guard let status = service.statuses[entry.pluginId] else { return "校验并保存" }
        return status.credentialKind == kind.rawValue ? "校验并替换" : "校验并切换"
    }

    private func resetInput() { token = ""; clientId = ""; clientSecret = "" }

    private func close() {
        #if os(tvOS)
        if tvBackNavigation {
            guard !isWorking else { return }
            if let onTVDismiss {
                onTVDismiss()
                return
            }
        }
        #endif
        dismiss()
    }

    private func save() {
        let candidate = token
        let candidateId = clientId
        let candidateSecret = clientSecret
        resetInput()
        isWorking = true
        errorMessage = nil
        operation = Task {
            defer { isWorking = false }
            do {
                if kind == .clientCredentials {
                    try await service.validateAndSave(pluginId: entry.pluginId, clientId: candidateId, clientSecret: candidateSecret)
                } else {
                    try await service.validateAndSave(pluginId: entry.pluginId, token: candidate)
                }
            }
            catch is CancellationError { }
            catch { errorMessage = "校验失败；原有凭据已保留。请检查输入或稍后重试。" }
        }
    }

    private func clear() {
        resetInput()
        isWorking = true
        errorMessage = nil
        operation = Task {
            defer { isWorking = false }
            do { try await service.clear(pluginId: entry.pluginId) }
            catch { errorMessage = "清除失败，请稍后重试。" }
        }
    }
}

public struct PlatformAPITokenStatusLabel: View {
    let pluginId: String
    @State private var service = PlatformAPITokenService.shared
    public init(pluginId: String) { self.pluginId = pluginId }
    public var body: some View {
        Text(service.statusText(pluginId: pluginId))
            .foregroundStyle(.secondary)
            .task { await service.load(pluginId: pluginId) }
    }
}

/// 进程级冷却门控：防止切后台或下拉通知中心回到 `.active` 时绕过 1 小时冷却反复重验全部 API 凭据。
@MainActor
final class PlatformAPICredentialRefreshGate {
    static let shared = PlatformAPICredentialRefreshGate()
    static let defaultInterval: TimeInterval = 3_600

    private let interval: TimeInterval
    private let now: @Sendable () -> Date
    private(set) var lastValidatedAt: Date?

    init(interval: TimeInterval = PlatformAPICredentialRefreshGate.defaultInterval,
         now: @escaping @Sendable () -> Date = Date.init) {
        self.interval = interval
        self.now = now
    }

    func remainingCooldown() -> TimeInterval {
        guard let lastValidatedAt else { return 0 }
        let elapsed = now().timeIntervalSince(lastValidatedAt)
        return max(0, interval - elapsed)
    }

    func recordValidated() {
        lastValidatedAt = now()
    }

    func reset() {
        lastValidatedAt = nil
    }
}

private struct PlatformAPICredentialLifecycle: ViewModifier {
    let enabled: Bool
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            // The root catalog service owns policy activation. Keep the view
            // tree mounted while foreground credential validation runs.
            .onChange(of: enabled) { _, isEnabled in
                if !isEnabled {
                    PlatformAPICredentialRefreshGate.shared.reset()
                }
            }
            .task(id: enabled && scenePhase == .active) {
                guard enabled, scenePhase == .active else { return }
                let gate = PlatformAPICredentialRefreshGate.shared
                do {
                    while !Task.isCancelled {
                        let remaining = gate.remainingCooldown()
                        if remaining > 0 {
                            try await Task.sleep(for: .seconds(remaining))
                        }
                        try Task.checkCancellation()
                        let entries = await PlatformLoginRegistry.shared.availablePlatforms()
                        for entry in entries where entry.supportsAPICredentials {
                            try Task.checkCancellation()
                            await PlatformAPITokenService.shared.load(pluginId: entry.pluginId)
                            await PlatformAPITokenService.shared.refresh(pluginId: entry.pluginId)
                        }
                        gate.recordValidated()
                        try await Task.sleep(for: .seconds(PlatformAPICredentialRefreshGate.defaultInterval))
                    }
                } catch { }
            }
    }
}

public extension View {
    /// Background status maintenance. The host's root PluginAvailabilityService
    /// must opt in to managesAPICredentialPolicy before creating browsing views.
    func platformAPICredentialLifecycle(enabled: Bool) -> some View {
        modifier(PlatformAPICredentialLifecycle(enabled: enabled))
    }
}

private struct APICredentialContentIdentity: ViewModifier {
    let pluginId: String?
    @State private var service = PlatformAPITokenService.shared
    func body(content: Content) -> some View {
        content.id(pluginId.map { service.revisions[$0, default: 0] } ?? service.contentRevision)
    }
}

public extension View {
    /// Apply outside a browsing view that owns its model, so replacement
    /// cancels view tasks and discards category/page/search state together.
    func apiCredentialContentIdentity(pluginId: String? = nil) -> some View {
        modifier(APICredentialContentIdentity(pluginId: pluginId))
    }
}
