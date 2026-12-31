import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

// MARK: - 通用手动输入页面

struct PlatformManualInputPageView: View {
    let entry: LoginPlatformEntry
    let onBack: () -> Void

    @Environment(AppState.self) private var appViewModel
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
                            .font(TVTypography.panelSection)
                            .tvReadableCopy()
                            .foregroundStyle(.primary)
                            .padding(.bottom, 4)

                        Text("1. 在电脑浏览器中登录 \(websiteHost)")
                            .font(TVTypography.cardMeta)
                            .foregroundColor(.secondary)
                        Text("2. 按 F12 打开开发者工具")
                            .font(TVTypography.cardMeta)
                            .foregroundColor(.secondary)
                        Text("3. 切换到 Network (网络) 标签")
                            .font(TVTypography.cardMeta)
                            .foregroundColor(.secondary)
                        Text("4. 刷新页面，点击任意请求")
                            .font(TVTypography.cardMeta)
                            .foregroundColor(.secondary)
                        Text("5. 在 Headers 中找到 Cookie 字段并复制")
                            .font(TVTypography.cardMeta)
                            .foregroundColor(.secondary)
                        Text("提示：\(requiredCookieHint)")
                            .font(TVTypography.cardMeta)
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
        .padding(.horizontal, TVLayout.horizontalSafeArea)
        .padding(.vertical, TVLayout.verticalSafeArea)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.container)
        .background(.thinMaterial)
        .interactiveDismissDisabled()
        .tvBackCommand(perform: onBack)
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
                TVRenderedQRCode(payload: url)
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

    @State private var isSuccess = false
    @State private var syncedPlatformSummary = ""

    var body: some View {
        TVAccountSyncPanel(title: "局域网同步", subtitle: "数据同步 · 从同一网络中的设备接收登录信息。") {
            pageContent
        }
        .tvBackCommand(perform: onBack)
        .task {
            guard !isSuccess else { return }
            syncService.startBonjourListener()
        }
        .onDisappear {
            syncService.stopBonjourListener()
        }
        .onChange(of: syncService.lastBonjourSyncAt) { _, newValue in
            guard newValue != nil else { return }
            syncService.stopBonjourListener()
            syncedPlatformSummary = platformSummary(syncService.lastBonjourSyncedPlatformIds)
            isSuccess = true
        }
    }

    private var pageContent: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 0)

            // 状态区域
            VStack(spacing: 20) {
                if isSuccess {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 80))
                        .foregroundColor(.green)
                    Text("同步成功")
                        .font(.title2.bold())
                    Text(syncedPlatformSummary.isEmpty ? "登录信息已保存" : syncedPlatformSummary)
                        .font(TVTypography.cardMeta)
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
                    if let pairingCode = syncService.pairingCode {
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
            .padding(.vertical, 16)

            // 操作步骤
            VStack(alignment: .leading, spacing: 16) {
                Text("操作步骤")
                    .font(.headline)

                StepRow(number: 1, text: "确保 Apple TV 和 iOS 在同一 Wi-Fi 网络")
                StepRow(number: 2, text: "在 iPhone 或 iPad 上登录平台账号")
                StepRow(number: 3, text: "在「设置 > 数据同步」中搜索 tvOS 设备")
                StepRow(number: 4, text: "选择此 Apple TV 并输入电视显示的配对码")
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

            Spacer(minLength: 0)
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
