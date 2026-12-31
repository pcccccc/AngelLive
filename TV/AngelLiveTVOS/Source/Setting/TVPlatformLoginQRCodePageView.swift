import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

// MARK: - 插件二维码登录页面

struct TVPlatformLoginQRCodePageView: View {
    let entry: LoginPlatformEntry
    let onBack: () -> Void
    let onSucceeded: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var service = PlatformLoginChallengeService()
    @State private var backgroundTimeoutTask: Task<Void, Never>?
    @State private var backgroundedAt: Date?
    @State private var verificationCode = ""
    @FocusState private var verificationFieldFocused: Bool

    var body: some View {
        let cancelChallenge: () -> Void = { cancelChallengeAndGoBack() }
        return challengeLifecycle
            .interactiveDismissDisabled()
            .tvBackCommand(perform: cancelChallenge)
    }

    private var challengeLifecycle: some View {
        content
            .padding(.horizontal, TVLayout.horizontalSafeArea)
            .padding(.vertical, TVLayout.verticalSafeArea)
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
                            .font(TVTypography.body)
                            .foregroundStyle(.secondary)
                            .tvReadableCopy()
                            .fixedSize(horizontal: false, vertical: true)

                        Text("请保持此页面打开，登录完成后会自动保存。")
                            .font(TVTypography.cardMeta)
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
                    .font(TVTypography.body)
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
        TVLoginQRCode(payload: presentation.qrContent, suppliedData: presentation.qrImageData)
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
            Image(uiImage: image).tvQRCode(size: 340)
        } else {
            TVRenderedQRCode(payload: payload, side: 376)
        }
    }

    @concurrent
    nonisolated private static func decode(_ data: Data) async -> UIImage? {
        UIImage(data: data)
    }
}
