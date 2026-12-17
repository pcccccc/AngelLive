//
//  ErrorView.swift
//  SimpleLiveTVOS
//
//  Created by pc on 2025/11/20.
//

import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

struct ErrorView: View {
    let title: String
    let message: String
    let errorCode: String?
    let detailMessage: String?
    let curlCommand: String?
    let qrCodeURL: String?
    let showDismiss: Bool
    let showRetry: Bool
    let showLoginButton: Bool
    let isRetrying: Bool
    let onDismiss: () -> Void
    let onRetry: (() -> Void)?
    let onLogin: (() -> Void)?

    @State private var showDetailView = false
    @State private var showingSupportDiagnostics = false
    @FocusState private var detailButtonFocused: Bool
    @Environment(\.usesFullUI) private var usesFullUI
    @Environment(\.supportDiagnosticsEnabled) private var supportDiagnosticsEnabled

    // 是否有详情可显示
    private var hasDetail: Bool {
        (detailMessage != nil && !detailMessage!.isEmpty) || (curlCommand != nil && !curlCommand!.isEmpty)
    }

    init(
        title: String = "播放遇到问题",
        message: String,
        errorCode: String? = nil,
        detailMessage: String? = nil,
        curlCommand: String? = nil,
        qrCodeURL: String? = nil,
        showDismiss: Bool = true,
        showRetry: Bool = false,
        showLoginButton: Bool = false,
        isRetrying: Bool = false,
        onDismiss: @escaping () -> Void,
        onRetry: (() -> Void)? = nil,
        onLogin: (() -> Void)? = nil
    ) {
        self.title = title
        self.message = message
        self.errorCode = errorCode
        self.detailMessage = detailMessage
        self.curlCommand = curlCommand
        self.qrCodeURL = qrCodeURL
        self.showDismiss = showDismiss
        self.showRetry = showRetry
        self.showLoginButton = showLoginButton
        self.isRetrying = isRetrying
        self.onDismiss = onDismiss
        self.onRetry = onRetry
        self.onLogin = onLogin
    }

    var body: some View {
        Group {
            if showLoginButton && onLogin == nil {
                ErrorAccountState { content(isAnyPlatformLoggedIn: $0) }
            } else {
                content(isAnyPlatformLoggedIn: false)
            }
        }
    }

    private func content(isAnyPlatformLoggedIn: Bool) -> some View {
        ZStack {
            Color.clear
                .background(.thinMaterial)
                .ignoresSafeArea()

            HStack(alignment: .center, spacing: 120) {
                VStack(alignment: .leading, spacing: 28) {
                    Text(title)
                        .font(.system(size: 48, weight: .heavy))

                    Text(message)
                        .font(.system(size: 24, weight: .medium))
                        .lineSpacing(6)

                    // 需要登录且已有平台登录时显示额外提示
                    if showLoginButton && onLogin == nil && isAnyPlatformLoggedIn {
                        Text("tvOS 用户如已经登录依旧报错，请等待几分钟后重试")
                            .font(usesFullUI ? TVFullUIType.cardMeta : .system(size: 20, weight: .medium))
                            .foregroundColor(.yellow)
                            .lineSpacing(4)
                    }

                    if let errorCode = errorCode {
                        Text("错误代码：\(errorCode)")
                            .font(usesFullUI ? TVFullUIType.badge : .system(size: 20, weight: .semibold))
                            .foregroundColor(.white.opacity(0.7))
                    }

                    Spacer()

                    HStack(spacing: 20) {
                        if showDismiss {
                            Button(action: onDismiss) {
                                Label("返回", systemImage: "arrow.left")
                                    .font(.caption)
                            }
                        }

                        if showLoginButton, let onLogin {
                            Button(action: onLogin) {
                                Label("去登录", systemImage: "person.crop.circle.badge.checkmark")
                                    .font(.caption)
                            }
                        } else if showLoginButton && supportDiagnosticsEnabled {
                            Button(action: {
                                onDismiss()
                                NotificationCenter.default.post(name: SimpleLiveNotificationNames.navigateToSettings, object: nil)
                            }) {
                                Label("管理账号", systemImage: "person.crop.circle.badge.checkmark")
                                    .font(.caption)
                            }
                        } else if showLoginButton && !isAnyPlatformLoggedIn {
                            Button(action: {
                                onDismiss()
                                NotificationCenter.default.post(name: SimpleLiveNotificationNames.navigateToSettings, object: nil)
                            }) {
                                Label("去登录", systemImage: "person.crop.circle.badge.checkmark")
                                    .font(.caption)
                            }
                        }

                        if showRetry, let onRetry = onRetry {
                            Button(action: {
                                guard !isRetrying else { return }
                                onRetry()
                            }) {
                                if isRetrying {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Label("重试", systemImage: "arrow.clockwise")
                                        .font(.caption)
                                }
                            }
                            .accessibilityLabel(isRetrying ? "正在加载" : "重试")
                        }

                        if hasDetail {
                            Button(action: { showDetailView = true }) {
                                Label("查看详情", systemImage: "doc.text.magnifyingglass")
                                    .font(.caption)
                            }
                            .focused($detailButtonFocused)
                        }

                        if supportDiagnosticsEnabled {
                            Button(action: openSupportDiagnostics) {
                                Label("诊断与反馈", systemImage: "waveform.path.ecg")
                                    .font(.caption)
                            }
                            .accessibilityLabel("诊断与反馈")
                            .accessibilityHint("记录并预览当前错误信息")
                        }
                    }
                }
                .frame(maxWidth: 900, alignment: .leading)

                VStack(spacing: 16) {
                    Spacer()
                    let image = Image(uiImage: Common.generateQRCode(from: qrCodeURL ?? (usesFullUI ? "https://github.com/pcccccc/AngelLive" : "https://github.com/pcccccc/SimpleLiveTVOS")))
                    if usesFullUI {
                        image.tvFullUIQRCode()
                            .accessibilityLabel("帮助文档二维码")
                    } else {
                        image
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 280, height: 280)
                            .padding(28)
                            .background(
                                RoundedRectangle(cornerRadius: 24, style: .continuous)
                                    .fill(.ultraThinMaterial)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                                            .stroke(Color.white.opacity(0.18), lineWidth: 1)
                                    )
                            )
                            .shadow(color: Color.black.opacity(0.35), radius: 24, x: 0, y: 18)
                    }

                    Text("扫码查看帮助文档")
                        .font(.caption)
                    Spacer()
                }
            }
            .padding(80)
            .safeAreaPadding()
            .disabled(usesFullUI && showDetailView)
            .accessibilityHidden(usesFullUI && showDetailView)

            if !usesFullUI, showDetailView {
                ErrorDetailOverlay(detailMessage: detailMessage, curlCommand: curlCommand) {
                    showDetailView = false
                }
            }
        }
        .fullScreenCover(isPresented: Binding(
            get: { usesFullUI && showDetailView },
            set: { showDetailView = $0 }
        ), onDismiss: { detailButtonFocused = true }) {
            FullUIErrorDetailOverlay(detailMessage: detailMessage, curlCommand: curlCommand) {
                showDetailView = false
            }
            .presentationBackground(.clear)
            .interactiveDismissDisabled()
        }
        .tvFullUIBackCommand(enabled: usesFullUI && !showDetailView && !showingSupportDiagnostics, perform: onDismiss)
        .fullScreenCover(isPresented: $showingSupportDiagnostics) {
            NavigationStack {
                SupportDiagnosticsView()
            }
            .preferredColorScheme(.dark)
        }
    }

    private func openSupportDiagnostics() {
        SupportDiagnosticsService.shared.makeReportForError(
            title: title,
            message: message,
            detail: detailMessage
        )
        showingSupportDiagnostics = true
    }
}

// MARK: - 错误详情 Overlay
struct ErrorDetailOverlay: View {
    let detailMessage: String?
    let curlCommand: String?
    let onClose: () -> Void

    @FocusState private var isCloseButtonFocused: Bool

    var body: some View {
        ZStack {
            Color.black.opacity(0.7)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 30) {
                // 标题栏
                HStack {
                    Text("错误详情")
                        .font(.system(size: 48, weight: .heavy))

                    Spacer()

                    Button(action: onClose) {
                        Label("关闭", systemImage: "xmark.circle.fill")
                            .font(.caption)
                    }
                    .focused($isCloseButtonFocused)
                }

                HStack(alignment: .top, spacing: 50) {
                    // 左侧：错误信息
                    if let detailMessage = detailMessage, !detailMessage.isEmpty {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("错误信息")
                                .font(.system(size: 24, weight: .semibold))

                            ScrollView {
                                Text(detailMessage)
                                    .font(.system(size: 20, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.85))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(24)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color.black.opacity(0.4))
                        )
                        .frame(maxWidth: .infinity)
                    }

                    // 右侧：二维码
                    if let curlCommand = curlCommand, !curlCommand.isEmpty {
                        VStack(spacing: 16) {
                            Image(uiImage: Common.generateQRCode(from: curlCommand))
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 240, height: 240)
                                .padding(20)
                                .background(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .fill(.ultraThinMaterial)
                                )

                            Text("扫码获取 CURL 命令")
                                .font(.callout)
                                .foregroundColor(.white.opacity(0.7))
                        }
                    }
                }
            }
            .padding(50)
            .frame(maxWidth: 1200, maxHeight: 600)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(.ultraThinMaterial)
            )
        }
        .transition(.opacity)
        .onExitCommand {
            onClose()
        }
        .onAppear {
            isCloseButtonFocused = true
        }
    }
}

private struct ErrorAccountState<Content: View>: View {
    @ObservedObject private var syncService = PlatformCredentialSyncService.shared
    @ViewBuilder var content: (Bool) -> Content

    var body: some View { content(syncService.loggedInByPluginId.values.contains(true)) }
}

private struct FullUIErrorDetailOverlay: View {
    let detailMessage: String?
    let curlCommand: String?
    let onClose: () -> Void
    @FocusState private var closeFocused: Bool

    var body: some View {
        ZStack {
            Color.black.opacity(0.7).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 28) {
                TVPlayerPanelHeader(title: Text("错误详情")) {
                    TVPlayerPanelCloseButton(isFocused: closeFocused, action: onClose)
                        .focused($closeFocused)
                }
                HStack(alignment: .top, spacing: 32) {
                    if let detailMessage, !detailMessage.isEmpty {
                        ScrollView(showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(Array(readingSections(detailMessage).enumerated()), id: \.offset) { _, section in
                                    TVReadableCard {
                                        Text(verbatim: section)
                                            .font(.system(size: 24, design: .monospaced))
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                        }
                        .clipped()
                    }
                    if let curlCommand, !curlCommand.isEmpty {
                        VStack(spacing: 16) {
                            Image(uiImage: Common.generateQRCode(from: curlCommand))
                                .tvFullUIQRCode()
                                .accessibilityLabel("请求命令二维码")
                            Text("扫码获取 CURL 命令").font(TVFullUIType.cardMeta)
                        }
                    }
                }
            }
            .padding(40)
            .frame(maxWidth: 1120, maxHeight: 640)
            .adaptiveGlassEffectRoundedRect(cornerRadius: 28)
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
            .focusSection()
        }
        .onAppear { closeFocused = true }
        .tvFullUIBackCommand(perform: onClose)
    }

    // Each remote focus stop also fits unbroken diagnostic strings.
    private func readingSections(_ text: String) -> [String] {
        var result: [String] = []
        var block = ""
        var lines = 1
        for character in text {
            block.append(character)
            if character.isNewline { lines += 1 }
            if block.count >= 240 || lines > 4 {
                result.append(block)
                block = ""
                lines = 1
            }
        }
        if !block.isEmpty { result.append(block) }
        return result
    }
}
