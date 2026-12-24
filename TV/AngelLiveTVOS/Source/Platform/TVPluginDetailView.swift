import SwiftUI
import UIKit
import Combine
import AngelLiveCore

struct TVPluginDetailView: View {
    let pluginID: String
    let manager: PluginSourceManager
    let availability: PluginAvailabilityService
    let performAction: (String) -> Void
    let install: (String) -> Void
    let uninstall: (String) -> Void
    let onClose: () -> Void

    @Environment(AppState.self) private var appViewModel
    @Environment(PluginInstallConsentService.self) private var consent
    @ObservedObject private var credentials = PlatformCredentialSyncService.shared
    @FocusState private var focus: TVPluginFocus?
    @State private var showLogin = false
    @State private var isUpdatingVersion = false
    @State private var versionErrorMessage: String?
    @ScaledMetric(relativeTo: .title) private var nameSize: CGFloat = 36

    private var versionInfo: PluginVersionManagementInfo {
        _ = availability.catalogRevision
        _ = manager.latestRemoteItemsByPluginId
        return manager.versionManagementInfo(for: pluginID)
    }

    private var remote: RemotePluginDisplayItem? {
        manager.latestDisplayItem(for: pluginID) ?? manager.remotePlugins.first { $0.id == pluginID }
    }
    private var installed: Bool { manager.installedVersion(for: pluginID) != nil }
    private var needsLogin: Bool { availability.requiresLogin(for: pluginID, remote: remote) }
    private var phase: PluginManagementRowPhase { TVPluginStatus.phase(pluginID, manager: manager) }
    private var hasInlineConsent: Bool {
        consent.isPresenting && manager.installBatch.pluginIds == [pluginID] &&
            consent.pendingReason?.isLoginRequest(for: pluginID) == true
    }

    private var canLogin: Bool {
        installed && needsLogin && !credentials.isLoggedIn(pluginId: pluginID)
    }

    private var preferredFocus: TVPluginFocus {
        if !installed || manager.isPendingInstallation(for: pluginID) || (phase != .idle && phase != .success) {
            return .detailAction
        }
        return canLogin ? .detailLogin : .detailInformation
    }

    var body: some View {
        let showsConsentSurface = consent.isPresenting && !hasInlineConsent
        HStack(alignment: .top, spacing: 40) {
            VStack(alignment: .leading, spacing: 0) {
                identity
                Spacer(minLength: 24)
                actions
            }
            .padding(32)
            .frame(maxWidth: 460, maxHeight: .infinity, alignment: .topLeading)
            .tvInnerGroupSurface(cornerRadius: 28)
            .focusSection()

            TVPluginDetailInformation(pluginID: pluginID, manager: manager, availability: availability,
                focus: $focus)
                .frame(maxWidth: 940, maxHeight: .infinity)
        }
        .frame(maxWidth: 1440, maxHeight: 860)
        .padding(.horizontal, TVPluginLayout.pageMargin)
        .padding(.top, 120)
        .padding(.bottom, 100)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .background { TVCanvasBackground() }
        .preferredColorScheme(.dark)
        .defaultFocus($focus, preferredFocus)
        .onAppear {
            if !consent.isPresenting { focus = preferredFocus }
        }
        .disabled(showsConsentSurface)
        .accessibilityHidden(showsConsentSurface)
        .overlay {
            if showsConsentSurface { TVPluginConsentSurface(consent: consent) }
        }
        .interactiveDismissDisabled()
        .tvBackCommand(enabled: !showLogin, perform: close)
        .onChange(of: preferredFocus) { previous, target in
            if !showLogin, focus == previous || focus == nil { focus = target }
        }
        .onChange(of: consent.isPresenting) { _, presenting in
            if !presenting || hasInlineConsent { focus = preferredFocus }
        }
        .onDisappear {
            if !showLogin && consent.isPresenting { consent.resolve(false) }
        }
        .fullScreenCover(isPresented: $showLogin, onDismiss: { focus = preferredFocus }) {
            AccountManagementView(recoveryPluginIDs: [pluginID])
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { TVCanvasBackground() }
                .environment(appViewModel)
        }
    }

    private var identity: some View {
        let name = manager.managementDisplayName(for: pluginID)
        let item = remote?.item
        let info = versionInfo
        let version = info.activeVersion ?? manager.installedVersion(for: pluginID) ?? item?.version
        return VStack(alignment: .leading, spacing: 18) {
            TVPluginManagementIcon(pluginID: pluginID, name: name, remote: item,
                size: TVPluginLayout.detailIcon, revision: availability.catalogRevision)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .accessibilityHidden(true)
            Text(name)
                .font(.system(size: nameSize, weight: .bold))
                .lineLimit(3).minimumScaleFactor(0.8)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 10) {
                Circle()
                    .fill(installed ? TVPluginLayout.success : TVSurface.brandCoral)
                    .frame(width: 12, height: 12)
                    .accessibilityHidden(true)
                Text(installed ? "已安装" : "可安装").fixedSize()
                if let version, !version.isEmpty {
                    Text("· \(TVPluginLayout.versionText(version))")
                        .monospacedDigit().lineLimit(1).truncationMode(.middle)
                }
                if info.isPinned {
                    Label("已锁定", systemImage: "lock.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.orange.opacity(0.18), in: Capsule())
                        .fixedSize()
                }
            }
            .font(TVTypography.cardMeta)
            .accessibilityElement(children: .combine)
            VStack(alignment: .leading, spacing: 10) {
                if let host = sourceHost {
                    Text("来自 \(host)").lineLimit(2).truncationMode(.middle)
                }
                if needsLogin {
                    Text(credentials.isLoggedIn(pluginId: pluginID) ? "已登录" : "需要登录")
                }
                if let remoteWhilePinned = info.availableRemoteUpdateWhilePinned {
                    Text("有新版本 \(TVPluginLayout.versionText(remoteWhilePinned))（已锁定，将跳过更新）")
                        .monospacedDigit().lineLimit(2)
                } else if manager.hasUpdate(for: pluginID), let latest = manager.latestVersion(for: pluginID) {
                    Text("可更新至 \(TVPluginLayout.versionText(latest))")
                        .monospacedDigit().lineLimit(1).truncationMode(.middle)
                } else if info.isPinned {
                    Text("已锁定版本，自动更新与全部更新将跳过")
                        .lineLimit(2)
                }
                if let errorMessage = versionErrorMessage {
                    Text(errorMessage)
                        .foregroundStyle(TVPluginLayout.failure)
                        .lineLimit(2)
                }
            }
            .font(TVTypography.cardMeta)
            .foregroundStyle(.white.opacity(0.68))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sourceHost: String? {
        let source = manager.latestSourceURL(for: pluginID) ?? manager.sourceURLs.first { url in
            manager.catalogPlugins(forSourceURLs: [url]).contains { $0.id == pluginID }
        }
        return source.flatMap { URL(string: $0)?.host() }
    }

    private var actions: some View {
        let activity = consent.isPresenting ? nil : TVPluginInstallationActivity(phase: phase, manager: manager, pluginID: pluginID)
        let canStop = manager.isPendingInstallation(for: pluginID)
        return VStack(spacing: 14) {
            if preferredFocus == .detailAction {
                TVPluginConfirmRow(title: activity.map { canStop ? "\($0.title) · 停止" : $0.title } ?? primaryTitle,
                    symbol: primarySymbol, installation: activity, showsInstallationStop: canStop,
                    action: primaryAction)
                    .focused($focus, equals: .detailAction)
                    .accessibilityIdentifier("plugins.detail.primary")
            }
            if canLogin {
                TVPluginConfirmRow(title: "账号登录", symbol: "person.crop.circle") {
                    showLogin = true
                }
                .focused($focus, equals: .detailLogin)
            }
            if hasInlineConsent {
                TVPluginConfirmRow(title: "取消安装", symbol: "xmark", action: close)
            }
            if installed {
                let info = versionInfo
                let versionBusy = manager.isManagementBusy || isUpdatingVersion
                if info.isPinned {
                    TVPluginConfirmRow(title: "解除版本锁定", symbol: "lock.open", disabled: versionBusy) {
                        performVersionMutation { try manager.unpinPlugin(pluginId: pluginID) }
                    }
                    .focused($focus, equals: .detailPin)
                    .accessibilityIdentifier("plugins.detail.unpin")
                } else if let active = info.activeVersion {
                    TVPluginConfirmRow(title: "锁定当前版本", symbol: "lock", disabled: versionBusy) {
                        performVersionMutation { try manager.pinPlugin(pluginId: pluginID, version: active) }
                    }
                    .focused($focus, equals: .detailPin)
                    .accessibilityIdentifier("plugins.detail.pin")
                }
                if let candidate = info.rollbackCandidateVersion {
                    TVPluginConfirmRow(
                        title: "回滚至 \(TVPluginLayout.versionText(candidate))",
                        symbol: "arrow.uturn.backward",
                        confirmation: "再按一次回滚",
                        disabled: versionBusy
                    ) {
                        performVersionMutation { _ = try manager.rollbackPlugin(pluginId: pluginID, to: candidate) }
                    }
                    .focused($focus, equals: .detailRollback)
                    .accessibilityIdentifier("plugins.detail.rollback")
                }
                TVPluginConfirmRow(title: "卸载插件", symbol: "trash", confirmation: "再按一次卸载",
                    destructive: true, disabled: versionBusy,
                    action: { uninstall(pluginID) })
                    .focused($focus, equals: .detailUninstall)
                    .accessibilityIdentifier("plugins.detail.uninstall")
            }
        }
    }

    private var primaryTitle: String {
        if hasInlineConsent { return "需要登录 · 继续安装" }
        switch phase {
        case .install: return "安装插件"
        case .update: return "更新插件"
        case .queued, .progress: return "停止"
        case .failed: return "重试"
        case .success, .idle: return "已安装"
        }
    }

    private var primarySymbol: String {
        switch phase {
        case .failed: "arrow.clockwise"
        case .success, .idle: "checkmark"
        default: "arrow.down.circle"
        }
    }

    private func primaryAction() {
        if hasInlineConsent { consent.resolve(true); return }
        guard !consent.isPresenting else { return }
        if manager.isPendingInstallation(for: pluginID) {
            manager.cancelInstallation(pluginId: pluginID)
            return
        }
        guard !manager.isManagementBusy else { return }
        switch phase {
        case .update: performAction(pluginID)
        case .install where remote != nil: install(pluginID)
        case .failed:
            if installed { performAction(pluginID) }
            else if remote != nil { install(pluginID) }
        default: break
        }
    }

    private func close() {
        if consent.isPresenting {
            consent.resolve(false)
            focus = .detailAction
            return
        }
        onClose()
    }

    private func performVersionMutation(_ mutation: @escaping @MainActor () throws -> Void) {
        guard !manager.isManagementBusy, !isUpdatingVersion else { return }
        versionErrorMessage = nil
        isUpdatingVersion = true
        Task {
            defer { isUpdatingVersion = false }
            do {
                try mutation()
                await PluginAppGroupSync.syncToAppGroupAsync()
                await availability.refresh()
            } catch {
                versionErrorMessage = error.localizedDescription
            }
        }
    }
}

private struct TVPluginDetailInformation: View {
    let pluginID: String
    let manager: PluginSourceManager
    let availability: PluginAvailabilityService
    let focus: FocusState<TVPluginFocus?>.Binding
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title2) private var headingSize: CGFloat = 30
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 26
    @State private var manifest: LiveParsePluginManifest?
    @State private var features: [PlatformFeature] = []
    @State private var viewportHeight: CGFloat = 0
    @State private var contentFrame: CGRect = .zero

    private let bottomMargin: CGFloat = 36

    var body: some View {
        let isFocused = focus.wrappedValue == .detailInformation
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        VStack(alignment: .leading, spacing: 24) {
            Text("更新日志与说明")
                .font(.system(size: headingSize, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            ScrollViewReader { proxy in
                ScrollView {
                    information
                        .onGeometryChange(for: CGRect.self) { geometry in
                            geometry.frame(in: .scrollView(axis: .vertical))
                        } action: { contentFrame = $0 }
                        .id(pluginID)
                }
                .contentMargins(.bottom, bottomMargin, for: .scrollContent)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewportHeight = $0 }
                .mask {
                    VStack(spacing: 0) {
                        Color.white
                        LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: 28)
                    }
                }
                .focusable()
                .focused(focus, equals: .detailInformation)
                .focusEffectDisabled()
                .onMoveCommand { direction in
                    guard direction == .up || direction == .down else { return }
                    scrollText(direction, with: proxy)
                }
                .accessibilityIdentifier("plugins.detail.information")
            }
        }
        .padding(36)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(TVSurface.cardFill, in: shape)
        .overlay {
            shape.strokeBorder(isFocused ? Color.white.opacity(0.32) : TVSurface.cardBorder,
                lineWidth: isFocused ? 1.5 : 0.5)
                .allowsHitTesting(false)
        }
        .animation(TVMotion.focusLift(reduceMotion: reduceMotion), value: isFocused)
        .focusSection()
        .task(id: [pluginID, String(availability.catalogRevision)]) {
            let result = await Self.loadInformation(for: pluginID)
            guard !Task.isCancelled else { return }
            manifest = result.manifest
            features = result.features
        }
    }

    @concurrent
    nonisolated private static func loadInformation(
        for pluginID: String
    ) async -> (manifest: LiveParsePluginManifest?, features: [PlatformFeature]) {
        let manifest = try? LiveParsePlugins.shared.resolveManifest(pluginId: pluginID).manifest
        let features = PlatformCapability.declaredFeatures(forPluginId: pluginID) ?? []
        return (manifest, features)
    }

    // A single paragraph can exceed the viewport. Page through the full text without moving focus.
    private func scrollText(_ direction: MoveCommandDirection, with proxy: ScrollViewProxy) {
        let visibleHeight = viewportHeight - bottomMargin
        let distance = contentFrame.height - visibleHeight
        guard visibleHeight > 0, distance > 0 else { return }
        let step = visibleHeight * 0.8 * (direction == .down ? 1 : -1)
        let fraction = min(1, max(0, (step - contentFrame.minY) / distance))
        withAnimation(TVMotion.detailCrossfade(reduceMotion: reduceMotion)) {
            proxy.scrollTo(pluginID, anchor: UnitPoint(x: 0.5, y: fraction))
        }
    }

    private var information: some View {
        let remote = manager.latestDisplayItem(for: pluginID) ?? manager.remotePlugins.first { $0.id == pluginID }
        let item = remote?.item
        let description = (item?.platformDescription ?? manifest?.platformDescription ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let changes = (item?.changelog ?? manifest?.changelog ?? []).filter { !$0.isEmpty }
        let release = item?.changelog != nil ? item?.version : manifest?.version
        let info = manager.versionManagementInfo(for: pluginID)
        return VStack(alignment: .leading, spacing: 24) {
            if case .failed(let reason) = TVPluginStatus.phase(pluginID, manager: manager) {
                Text("操作失败 · \(TVPluginStatus.failureReason(reason))").foregroundStyle(TVPluginLayout.failure)
            }
            if !info.cachedVersions.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("版本状态").font(TVTypography.panelSection)
                    Text(versionSummary(for: info))
                }
            }
            if !description.isEmpty {
                Text(description)
            }
            if !features.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("支持的功能").font(TVTypography.panelSection)
                    Text(features.map(\.displayName).joined(separator: "、"))
                }
            }
            if !changes.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("更新日志" + (release.map { " · \(TVPluginLayout.versionText($0))" } ?? ""))
                        .font(TVTypography.panelSection)
                    Text(changes.map { "• \($0)" }.joined(separator: "\n"))
                }
            }
            if description.isEmpty && features.isEmpty && changes.isEmpty && info.cachedVersions.isEmpty {
                Text("暂无更新日志或说明").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: bodySize, weight: .regular))
        .lineSpacing(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func versionSummary(for info: PluginVersionManagementInfo) -> String {
        var lines: [String] = []
        if let active = info.activeVersion {
            lines.append("当前生效：\(TVPluginLayout.versionText(active))" + (info.isPinned ? "（已锁定）" : ""))
        }
        if let lastGood = info.lastGoodVersion, lastGood != info.activeVersion {
            lines.append("上一可用版本：\(TVPluginLayout.versionText(lastGood))")
        }
        if info.cachedVersions.count > 1 {
            let list = info.cachedVersions.map(TVPluginLayout.versionText).joined(separator: "、")
            lines.append("本地已缓存：\(list)")
        }
        return lines.joined(separator: "\n")
    }
}

/// The native text view remains the single scroll owner for long consent messages.
struct TVPluginTextReader: UIViewRepresentable {
    enum Paragraph: Equatable {
        case title(String), heading(String), metadata(String), body(String)
    }

    let paragraphs: [Paragraph]
    @Environment(\.isEnabled) private var isEnabled

    final class Reader: UITextView {
        var paragraphs: [Paragraph] = []
        var readerTextSize: DynamicTypeSize?
        override var canBecomeFocused: Bool { isUserInteractionEnabled }
    }

    func makeUIView(context: Context) -> Reader {
        let view = Reader()
        view.backgroundColor = .clear
        view.isSelectable = true
        view.isScrollEnabled = true
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        return view
    }

    func updateUIView(_ view: Reader, context: Context) {
        view.isUserInteractionEnabled = isEnabled
        let textSize = context.environment.dynamicTypeSize
        guard view.paragraphs != paragraphs || view.readerTextSize != textSize else { return }
        view.paragraphs = paragraphs
        view.readerTextSize = textSize
        let result = NSMutableAttributedString()
        for paragraph in paragraphs {
            let (text, font, color): (String, UIFont, UIColor) = switch paragraph {
            case .title(let text): (text, .systemFont(ofSize: 38, weight: .bold), .label)
            case .heading(let text): (text, .systemFont(ofSize: 26, weight: .semibold), .label)
            case .metadata(let text): (text, .monospacedDigitSystemFont(ofSize: 23, weight: .medium), .secondaryLabel)
            case .body(let text): (text, .systemFont(ofSize: 29), .label)
            }
            let scaled = UIFontMetrics.default.scaledFont(for: font)
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = scaled.pointSize * 1.45
            style.paragraphSpacing = TVPluginLayout.infoSpacing
            result.append(NSAttributedString(string: (result.length > 0 ? "\n" : "") + text,
                attributes: [.font: scaled, .foregroundColor: color, .paragraphStyle: style]))
        }
        view.attributedText = result
    }
}
