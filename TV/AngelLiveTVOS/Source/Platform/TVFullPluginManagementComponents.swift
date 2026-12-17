import SwiftUI
import AngelLiveCore
import SharedAssets

enum TVPluginLayout {
    static let pageMargin = TVFullUILayout.horizontalSafeArea
    static let topMargin = TVFullUILayout.verticalSafeArea
    static let sectionSpacing: CGFloat = 44
    static let headingSpacing: CGFloat = 20
    static let titleSpacing: CGFloat = 30
    static let summaryWidth: CGFloat = 920
    static let sourceWidth: CGFloat = 396
    static let headerHeight: CGFloat = 108
    static let headerRadius: CGFloat = 24
    // Five compact cards share the header's leading and trailing edges.
    static let cardSpacing: CGFloat = 25
    static let cardWidth: CGFloat = 332
    static let cardHeight: CGFloat = 132
    static let iconSide: CGFloat = 56
    static let cornerRadius: CGFloat = 22
    static let actionContentHeight = TVFullUILayout.defaultControlHeight
    static let actionSpacing: CGFloat = 24
    static let actionSymbolSide: CGFloat = 36
    static let cardStatusSymbolSide: CGFloat = 48
    static let progressLineWidth: CGFloat = 3
    static let progressStopSide: CGFloat = 12
    static let completionFeedbackDuration: Duration = .milliseconds(900)
    static let destructiveSpacing: CGFloat = 44
    static let infoSpacing: CGFloat = 14
    static let detailIcon: CGFloat = 72
    static let focusBleed: CGFloat = 48
    // Measured system-font side bearings on the native 2x television capture.
    static let titleInkInset: CGFloat = 2
    static let headingInkInset: CGFloat = 2
    static let installedHeadingInkInset: CGFloat = 4
    static let failure = Color.red
    static let success = Color.green
    static let activity = Color.blue
}

enum TVPluginStatus {
    static func isInstallingAll(manager: PluginSourceManager) -> Bool {
        manager.installBatch.isRunning && manager.installBatch.pluginIds.count > 1
    }

    static func showsInstallAll(manager: PluginSourceManager, count: Int) -> Bool {
        count > 1 || isInstallingAll(manager: manager)
    }

    static func canFocusInstallAll(manager: PluginSourceManager, count: Int) -> Bool {
        isInstallingAll(manager: manager) || (count > 1 && !manager.isManagementBusy)
    }

    static func sourceFailures(manager: PluginSourceManager) -> [String] {
        manager.sourceURLs.filter { manager.health(for: $0).isFailed }
    }

    static func failedInstalls(manager: PluginSourceManager) -> [String] {
        let failures = manager.installBatch.failedPluginIds
        guard !failures.isEmpty else { return [] }
        let visible = Set(manager.remotePlugins.map(\.id))
        return failures.filter { visible.contains($0) && manager.installedVersion(for: $0) == nil }
    }

    static func failedUpdates(manager: PluginSourceManager) -> [String] {
        manager.updateBatch.failedPluginIds.filter { manager.hasUpdate(for: $0) }
    }

    static func resolve(manager: PluginSourceManager, ids: [String], hasChecked: Bool) -> PluginManagementSummaryState {
        PluginManagementSummaryState.resolve(
            isRunning: manager.activeInstallationCount > 0,
            hasTaskFailures: manager.errorMessage != nil || !failedUpdates(manager: manager).isEmpty ||
                !failedInstalls(manager: manager).isEmpty,
            updateCount: ids.filter { manager.hasUpdate(for: $0) }.count,
            isChecking: manager.isFetchingIndex || manager.isCheckingUpdates,
            hasSourceFailures: !sourceFailures(manager: manager).isEmpty,
            isVerifiedCurrent: !ids.isEmpty && (hasChecked || manager.isVerifiedCurrent(installedPluginIds: ids)))
    }

    static func phase(_ id: String, manager: PluginSourceManager) -> PluginManagementRowPhase {
        let remote = manager.latestDisplayItem(for: id) ?? manager.remotePlugins.first { $0.id == id }
        let action = manager.managementActionState(for: id, remote: remote)
        return PluginManagementRowPhase.resolve(
            actionState: action,
            isWaiting: manager.isWaitingForInstallation(for: id),
            isSuccessful: action == .installed &&
                (manager.updateBatch.outcomes[id] == .updated || manager.installBatch.outcomes[id] == .installed))
    }

    static func failureReason(_ reason: String) -> String {
        SupportDiagnosticSanitizer.text(reason, limit: 512)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

enum TVPluginInstallationActivity: Equatable {
    case queued
    case preparing
    case progress(PluginInstallationProgress)

    init?(phase: PluginManagementRowPhase, manager: PluginSourceManager, pluginID: String) {
        switch phase {
        case .queued: self = .queued
        case .progress: self = manager.installationProgress(for: pluginID).map(Self.progress) ?? .preparing
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .queued: "等待中"
        case .preparing: "正在准备"
        case .progress(.downloading(let fraction)):
            if let fraction {
                "已下载 \(fraction.formatted(.percent.precision(.fractionLength(0))))"
            } else {
                "正在下载"
            }
        case .progress(.verifyingAndExtracting): "校验和解压中"
        case .progress(.activating): "正在激活"
        }
    }
}

private struct TVPluginButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 18
    var focusScale: CGFloat = 1.02

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(Surface(
            cornerRadius: cornerRadius, focusScale: focusScale,
            destructive: configuration.role == .destructive, isPressed: configuration.isPressed
        ))
    }

    private struct Surface: ViewModifier {
        let cornerRadius: CGFloat
        let focusScale: CGFloat
        let destructive: Bool
        let isPressed: Bool
        @Environment(\.isFocused) private var isFocused
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var foreground: Color {
            if destructive {
                return isFocused
                    ? Color(red: 158 / 255, green: 24 / 255, blue: 21 / 255)
                    : Color(red: 255 / 255, green: 105 / 255, blue: 97 / 255)
            }
            return isFocused ? TVFullUISurface.focusForeground : .white
        }

        func body(content: Content) -> some View {
            content
                .foregroundStyle(foreground)
                .tvFullUIRowSurface(isFocused: isFocused, cornerRadius: cornerRadius,
                    idleFill: destructive ? Color.red.opacity(0.16) : TVFullUISurface.cardFill)
                .scaleEffect(isFocused && !reduceMotion ? focusScale : 1)
                .animation(TVFullUIMotion.focusLift(reduceMotion: reduceMotion), value: isFocused)
                .opacity(isEnabled ? (isPressed ? 0.8 : 1) : 0.45)
        }
    }
}

/// Only the live host observes credentials and playlist changes. The offline audit has neither.
struct TVPluginHostData {
    let playlistCount: Int
    let loggedInByPluginID: [String: Bool]
}

struct TVPluginHostDataReader<Content: View>: View {
    @ObservedObject private var credentials = PlatformCredentialSyncService.shared
    @State private var playlistCount = PlaylistInstanceStore.shared.all().count
    let content: (TVPluginHostData) -> Content

    var body: some View {
        content(TVPluginHostData(playlistCount: playlistCount, loggedInByPluginID: credentials.loggedInByPluginId))
            .onReceive(NotificationCenter.default.publisher(for: .playlistInstancesDidChange)) { _ in
                playlistCount = PlaylistInstanceStore.shared.all().count
            }
    }
}

struct TVPluginManagementHeader: View {
    let manager: PluginSourceManager
    let ids: [String]
    let availableCount: Int
    let hasChecked: Bool
    let canStart: Bool
    let playlistCount: Int
    let focus: FocusState<TVFullPluginFocus?>.Binding
    let summaryAction: () -> Void
    let sources: () -> Void
    let addSource: () -> Void

    var body: some View {
        let state = TVPluginStatus.resolve(manager: manager, ids: ids, hasChecked: hasChecked)
        let failures = TVPluginStatus.sourceFailures(manager: manager).count
        VStack(alignment: .leading, spacing: TVPluginLayout.titleSpacing) {
            Text("插件").font(TVFullUIType.pageTitle)
                .padding(.leading, -TVPluginLayout.titleInkInset)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: TVPluginLayout.actionSpacing) {
                TVPluginSummaryCard(manager: manager, ids: ids, availableCount: availableCount, state: state,
                    sourceFailureCount: failures, isFocused: focus.wrappedValue == .summary, action: summaryAction)
                    .focused(focus, equals: .summary)
                    .frame(maxWidth: TVPluginLayout.summaryWidth)
                sourceButton(title: "来源", symbol: "link", action: sources) {
                    Text(failures == 0 ? "\(manager.sourceURLs.count + playlistCount)" : "\(failures) 个异常")
                        .font(TVFullUIType.cardMeta)
                        .monospacedDigit()
                        .foregroundStyle(sourceStatusColor(failures: failures))
                }
                .focused(focus, equals: .sources)
                sourceButton(title: "添加来源", symbol: "plus", action: addSource) { EmptyView() }
                    .focused(focus, equals: .addSource)
            }
            .buttonStyle(TVPluginButtonStyle(cornerRadius: TVPluginLayout.headerRadius, focusScale: 1.03))
            .focusEffectDisabled()
            .fixedSize(horizontal: false, vertical: true)
            .focusSection()
        }
    }

    private func sourceStatusColor(failures: Int) -> Color {
        if focus.wrappedValue == .sources { return TVFullUISurface.focusForeground }
        return failures == 0 ? .white.opacity(0.72) : .orange
    }

    private func sourceButton<Status: View>(
        title: String, symbol: String, action: @escaping () -> Void, @ViewBuilder status: () -> Status
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 18) {
                Image(systemName: symbol)
                    .frame(width: TVPluginLayout.actionSymbolSide)
                    .accessibilityHidden(true)
                Text(title)
                Spacer(minLength: 0)
                status()
            }
            .font(TVFullUIType.panelSection)
            .lineLimit(1)
            .padding(.horizontal, 28)
            .frame(maxWidth: .infinity, minHeight: TVPluginLayout.headerHeight, maxHeight: .infinity)
        }
        .frame(maxWidth: TVPluginLayout.sourceWidth)
        .disabled(!canStart)
    }
}

private struct TVPluginSummaryCard: View {
    let manager: PluginSourceManager
    let ids: [String]
    let availableCount: Int
    let state: PluginManagementSummaryState
    let sourceFailureCount: Int
    let isFocused: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .headline) private var titleSize: CGFloat = 28
    @ScaledMetric(relativeTo: .subheadline) private var subtitleSize: CGFloat = 23

    var body: some View {
        let ink = isFocused ? TVFullUISurface.focusForeground : Color.white
        Button(action: action) {
            HStack(spacing: 20) {
                Image(systemName: symbol)
                    .font(.system(size: 40, weight: .medium))
                    .foregroundStyle(isFocused ? ink : color)
                    .frame(width: 48)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: titleSize, weight: .bold))
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(TVFullUIMotion.detailCrossfade(reduceMotion: reduceMotion), value: title)
                    Text(subtitle).font(.system(size: subtitleSize))
                        .foregroundStyle(ink.opacity(0.72))
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(TVFullUIMotion.detailCrossfade(reduceMotion: reduceMotion), value: subtitle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 10) {
                    Text(actionTitle)
                    if state == .current || state == .unchecked, !manager.sourceURLs.isEmpty,
                       !ids.isEmpty || availableCount == 0 {
                        Image(systemName: "arrow.clockwise").accessibilityHidden(true)
                    }
                }
                .font(TVFullUIType.badge)
                .padding(.horizontal, 22)
                .frame(height: TVFullUILayout.minControlSize)
                .background(ink.opacity(0.10), in: Capsule())
                .fixedSize(horizontal: true, vertical: false)
            }
            .monospacedDigit()
            .lineLimit(1)
            .padding(.horizontal, 28)
            .frame(maxWidth: .infinity, minHeight: TVPluginLayout.headerHeight, maxHeight: .infinity)
        }
        .accessibilityIdentifier("plugins.summary")
        .accessibilityLabel(actionTitle)
        .accessibilityValue("\(title)，\(subtitle)")
    }

    private var title: String {
        switch state {
        case .running:
            let count = manager.activeInstallationCount
            return manager.updateBatch.isRunning ? "正在更新 \(count) 个插件" : "正在安装 \(count) 个插件"
        case .failed:
            if failedCount > 0 { return "\(failedCount) 个插件操作失败" }
            if manager.errorMessage != nil { return "操作未完成" }
            return sourceFailureCount == manager.sourceURLs.count ? "来源未能检查" : "部分来源未能检查"
        case .updates(let count): return "\(count) 个更新可用"
        case .checking: return "正在检查更新"
        case .current, .unchecked:
            if manager.sourceURLs.isEmpty { return "尚未添加订阅源" }
            if ids.isEmpty { return "还没有安装插件" }
            return state == .current ? "全部最新" : "检查插件更新"
        }
    }

    private var failedCount: Int {
        let failed = TVPluginStatus.failedInstalls(manager: manager)
        return failed.isEmpty ? TVPluginStatus.failedUpdates(manager: manager).count : failed.count
    }

    private var subtitle: String {
        switch state {
        case .running:
            if manager.installBatch.isAwaitingConsent, let id = manager.activeBatchCurrentPluginId {
                return "等待确认 \(manager.managementDisplayName(for: id))"
            }
            return manager.activeBatchStageDescription
        case .failed:
            if failedCount > 0 { return "可在插件详情中查看失败原因" }
            if let message = manager.errorMessage { return TVPluginStatus.failureReason(message) }
            if availableCount > 1 { return "发现 \(availableCount) 个可安装插件" }
            return "打开来源可查看连接状态，旧版本仍可用"
        case .updates:
            if sourceFailureCount > 0 { return "\(sourceFailureCount) 个来源未能检查" }
            return "已安装 \(ids.count) 个插件"
        case .checking: return "正在读取 \(manager.sourceURLs.count) 个订阅源"
        case .current, .unchecked:
            if manager.sourceURLs.isEmpty { return "扫描二维码输入订阅地址或播放列表地址" }
            if !ids.isEmpty { return "已安装 \(ids.count) 个插件" }
            return availableCount > 0 ? "发现 \(availableCount) 个可安装插件" : "未发现可安装插件"
        }
    }

    private var actionTitle: String {
        switch state {
        case .running: manager.activeBatchTotalCount > 1 ? "全部停止" : "停止"
        case .failed: failedCount > 0 ? "重试失败项" : "重试"
        case .updates: "全部更新"
        case .checking: "请稍候"
        case .current, .unchecked:
            if manager.sourceURLs.isEmpty { "添加来源" }
            else if ids.isEmpty && availableCount > 1 { "全部安装（\(availableCount)）" }
            else if ids.isEmpty && availableCount == 1 { "查看插件" }
            else { "检查更新" }
        }
    }

    private var symbol: String {
        switch state {
        case .running: "arrow.down.circle"
        case .failed: "exclamationmark.triangle"
        case .checking: "arrow.clockwise"
        case .current: "checkmark.circle"
        default: "puzzlepiece.extension"
        }
    }

    private var color: Color {
        switch state {
        case .failed: TVPluginLayout.failure
        case .current: TVPluginLayout.success
        default: TVPluginLayout.activity
        }
    }
}

struct TVPluginShelf: View {
    let title: String
    let ids: [String]
    let installed: Bool
    let host: TVPluginHostData?
    let completingIDs: Set<String>
    let manager: PluginSourceManager
    let availability: PluginAvailabilityService
    let focus: FocusState<TVFullPluginFocus?>.Binding
    let open: (String) -> Void
    let action: (String) -> Void
    let installableCount: Int
    var installAll: (() -> Void)?
    var stop: (() -> Void)?
    var moveFromInstallAll: ((MoveCommandDirection) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let showsInstallAll = TVPluginStatus.showsInstallAll(manager: manager, count: installableCount)
        VStack(alignment: .leading, spacing: TVPluginLayout.headingSpacing) {
            HStack(alignment: .firstTextBaseline) {
                TVFullPluginSectionHeader(title: title, count: installed ? ids.count : installableCount,
                    leadingInkInset: installed ? TVPluginLayout.installedHeadingInkInset : TVPluginLayout.headingInkInset)
                Spacer()
                if !installed, showsInstallAll, let installAll, let stop, let moveFromInstallAll {
                    TVPluginInstallAllButton(manager: manager, count: installableCount,
                        installAll: installAll, stop: stop)
                        .focused(focus, equals: .installAll)
                        .onMoveCommand(perform: moveFromInstallAll)
                }
            }
            .padding(.horizontal, TVPluginLayout.pageMargin)
            .focusSection()
            if ids.isEmpty {
                emptyContent
                    .padding(.horizontal, TVPluginLayout.pageMargin)
            } else {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: TVPluginLayout.cardSpacing) {
                        ForEach(ids, id: \.self) { id in
                            TVPluginShelfCard(pluginID: id, installed: installed, host: host, manager: manager,
                                availability: availability, showsCompletion: completingIDs.contains(id), focus: focus,
                                open: { open(id) }, action: { action(id) })
                                .transition(.tvDetailCrossfadeTransition(reduceMotion: reduceMotion))
                        }
                    }
                }
                .contentMargins(.horizontal, TVPluginLayout.pageMargin, for: .scrollContent)
                .scrollClipDisabled()
                .scrollIndicators(.hidden)
                .focusSection()
                .onMoveCommand { direction in
                    guard direction == (installed ? .down : .up),
                          TVPluginStatus.canFocusInstallAll(manager: manager, count: installableCount) else { return }
                    focus.wrappedValue = .installAll
                }
            }
        }
    }

    @ViewBuilder
    private var emptyContent: some View {
        let failures = TVPluginStatus.sourceFailures(manager: manager)
        if manager.isFetchingIndex {
            ProgressView("正在读取来源").font(TVFullUIType.body)
                .frame(maxWidth: .infinity, minHeight: TVPluginLayout.cardHeight, alignment: .leading)
        } else if let message = manager.errorMessage {
            TVPluginEmptyState(title: "操作未完成", message: TVPluginStatus.failureReason(message))
        } else if !failures.isEmpty {
            TVPluginEmptyState(title: failures.count == manager.sourceURLs.count ? "来源无法读取" : "部分来源无法读取",
                message: "请在来源中检查连接并刷新。")
        } else {
            TVPluginEmptyState(title: "没有可安装的插件", message: manager.sourceURLs.isEmpty
                ? "选择上方的「添加来源」以发现插件。" : "可以在来源中刷新目录。")
        }
    }
}

private struct TVPluginInstallAllButton: View {
    let manager: PluginSourceManager
    let count: Int
    let installAll: () -> Void
    let stop: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let running = TVPluginStatus.isInstallingAll(manager: manager)
        let title = running ? "全部停止" : "全部安装（\(count)）"
        Button(action: running ? stop : installAll) {
            HStack(spacing: 16) {
                if running {
                    TVPluginInstallationRing(
                        activity: .progress(.downloading(manager.activeBatchProgressFraction)), showsStop: true)
                        .frame(width: TVPluginLayout.actionSymbolSide, height: TVPluginLayout.actionSymbolSide)
                } else {
                    Image(systemName: "arrow.down.circle")
                        .frame(width: TVPluginLayout.actionSymbolSide, height: TVPluginLayout.actionSymbolSide)
                        .accessibilityHidden(true)
                }
                ZStack {
                    Text("全部安装（\(running ? manager.installBatch.pluginIds.count : count)）")
                        .hidden().accessibilityHidden(true)
                    Text(title).contentTransition(reduceMotion ? .identity : .numericText())
                }
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
            }
            .font(TVFullUIType.panelSection)
            .frame(minWidth: 224)
            .animation(TVFullUIMotion.detailCrossfade(reduceMotion: reduceMotion), value: title)
        }
        .buttonStyle(TVFullUIPillButtonStyle(idleFill: TVFullUISurface.selectedFill))
        .focusEffectDisabled()
        .disabled(!TVPluginStatus.canFocusInstallAll(manager: manager, count: count))
        .accessibilityIdentifier("plugins.installAll")
        .accessibilityLabel(title)
        .accessibilityValue(running
            ? "已处理 \(manager.activeBatchCompletedCount) 个，共 \(manager.activeBatchTotalCount) 个，\(manager.activeBatchStageDescription)"
            : "")
    }
}

private struct TVPluginShelfCard: View {
    let pluginID: String
    let installed: Bool
    let host: TVPluginHostData?
    let manager: PluginSourceManager
    let availability: PluginAvailabilityService
    let showsCompletion: Bool
    let focus: FocusState<TVFullPluginFocus?>.Binding
    let open: () -> Void
    let action: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .headline) private var titleSize: CGFloat = 27
    @ScaledMetric(relativeTo: .subheadline) private var subtitleSize: CGFloat = 23
    @ScaledMetric(relativeTo: .headline) private var cardWidth = TVPluginLayout.cardWidth

    private var focusID: TVFullPluginFocus { installed ? .installed(pluginID) : .available(pluginID) }

    var body: some View {
        let entry = manager.latestDisplayItem(for: pluginID) ?? manager.remotePlugins.first { $0.id == pluginID }
        let name = host == nil ? (entry?.displayName ?? pluginID) : manager.managementDisplayName(for: pluginID)
        let phase = TVPluginStatus.phase(pluginID, manager: manager)
        let activity = TVPluginInstallationActivity(phase: phase, manager: manager, pluginID: pluginID)
        let version = manager.installedVersion(for: pluginID) ?? entry?.item.version
        let status = statusText(phase: phase, activity: activity,
            requiresLogin: availability.requiresLogin(for: pluginID, remote: entry))
        let subtitle = [version, status].compactMap { $0 }.joined(separator: " · ")
        Button(action: activity == nil ? open : action) {
            HStack(spacing: 18) {
                TVPluginCardProgress(activity: activity, showsCompletion: showsCompletion) {
                    if host == nil {
                        PluginManagementMonogram(pluginID: pluginID, displayName: name, size: TVPluginLayout.iconSide)
                    } else if installed {
                        TVPluginInstalledArtwork(pluginID: pluginID, name: name, remote: entry?.item,
                            revision: availability.catalogRevision)
                    } else {
                        TVPluginManagementIcon(pluginID: pluginID, name: name, remote: entry?.item,
                            size: TVPluginLayout.iconSide, revision: availability.catalogRevision)
                    }
                }
                .frame(width: TVPluginLayout.iconSide, height: TVPluginLayout.iconSide)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(name)
                        .font(.system(size: titleSize, weight: .semibold))
                    HStack(spacing: 6) {
                        if let version {
                            Text(version).truncationMode(.middle)
                        }
                        if let status {
                            Text(version == nil ? status : "· \(status)")
                                .layoutPriority(1)
                        }
                    }
                    .font(.system(size: subtitleSize))
                    .monospacedDigit()
                    .foregroundStyle(captionColor(phase))
                    .minimumScaleFactor(0.85)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 20)
            .frame(width: cardWidth)
            .frame(minHeight: TVPluginLayout.cardHeight)
        }
        .buttonStyle(TVPluginButtonStyle(cornerRadius: TVPluginLayout.cornerRadius, focusScale: 1.04))
        .focusEffectDisabled()
        .focused(focus, equals: focusID)
        .contextMenu {
            if host != nil {
                TVPluginContextActions(pluginID: pluginID, manager: manager, action: action, open: open)
            }
        }
        .accessibilityIdentifier("plugins.item.\(pluginID)")
        .accessibilityLabel(name)
        .accessibilityValue(subtitle)
        .accessibilityHint(activity == nil ? selectionHint : "停止此插件的任务")
    }

    private var selectionHint: String {
        if host != nil { return "查看插件详情" }
        return installed ? "" : "安装插件"
    }

    private func statusText(
        phase: PluginManagementRowPhase, activity: TVPluginInstallationActivity?, requiresLogin: Bool
    ) -> String? {
        if let activity { return activity.title }
        switch phase {
        case .idle, .success:
            if showsCompletion { return "已完成" }
            guard requiresLogin else { return nil }
            return host?.loggedInByPluginID[pluginID] == true ? "已登录" : "需要登录"
        case .install: return requiresLogin ? "需要登录" : "不需要登录"
        case .update: return "有更新"
        case .failed: return installed ? "更新失败" : "安装失败"
        case .queued, .progress: return nil
        }
    }

    private func captionColor(_ phase: PluginManagementRowPhase) -> Color {
        if focus.wrappedValue == focusID { return TVFullUISurface.focusForeground.opacity(0.78) }
        if contrast == .increased { return .white }
        switch phase {
        case .failed: return TVPluginLayout.failure
        case .success where showsCompletion: return TVPluginLayout.success
        default: return .white.opacity(0.68)
        }
    }
}

private struct TVPluginInstalledArtwork: View {
    let pluginID: String
    let name: String
    let remote: LiveParseRemotePluginItem?
    let revision: UInt
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    @State private var loaded = false

    var body: some View {
        icon
            .task(id: [pluginID, String(revision), String(Double(displayScale))]) {
                let slot = CGSize(width: TVPluginLayout.iconSide, height: TVPluginLayout.iconSide)
                image = TVPlatformIconProvider.managementImage(
                    pluginID: pluginID, targetSize: slot, displayScale: displayScale, remote: remote)
                loaded = true
            }
    }

    @ViewBuilder
    private var icon: some View {
        if let bitmap = image?.cgImage {
            let draw = PluginManagementMonogramStyle.bitmapDrawSize(
                pixelWidth: bitmap.width, pixelHeight: bitmap.height,
                targetSide: TVPluginLayout.iconSide, displayScale: displayScale)
            if draw.width >= 1, draw.height >= 1 {
                let pixels = max(displayScale, 1)
                let scalesDown = CGFloat(bitmap.width) > draw.width * pixels + 0.5
                    || CGFloat(bitmap.height) > draw.height * pixels + 0.5
                Image(decorative: bitmap, scale: pixels)
                    .interpolation(scalesDown ? .high : .none)
                    .resizable()
                    .frame(width: draw.width, height: draw.height)
                    .clipShape(RoundedRectangle(
                        cornerRadius: min(draw.width, draw.height) * PluginManagementMonogramStyle.cornerFraction,
                        style: .continuous))
            } else if loaded {
                PluginManagementMonogram(pluginID: pluginID, displayName: name, size: TVPluginLayout.iconSide)
            }
        } else if loaded {
            PluginManagementMonogram(pluginID: pluginID, displayName: name, size: TVPluginLayout.iconSide)
        } else {
            ProgressView()
        }
    }
}

private struct TVPluginCardProgress<Artwork: View>: View {
    let activity: TVPluginInstallationActivity?
    let showsCompletion: Bool
    @ViewBuilder let artwork: () -> Artwork
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        ZStack {
            artwork().opacity(activity == nil && !showsCompletion ? 1 : 0)
            if let activity {
                if activity == .queued {
                    Image(systemName: "clock")
                        .font(.system(size: TVPluginLayout.cardStatusSymbolSide))
                        .foregroundStyle(statusColor(TVPluginLayout.activity))
                        .accessibilityHidden(true)
                } else {
                    TVPluginInstallationRing(activity: activity)
                        .frame(width: TVPluginLayout.cardStatusSymbolSide, height: TVPluginLayout.cardStatusSymbolSide)
                }
            } else if showsCompletion {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: TVPluginLayout.cardStatusSymbolSide))
                    .foregroundStyle(statusColor(TVPluginLayout.success))
                    .accessibilityHidden(true)
            }
        }
    }

    private func statusColor(_ color: Color) -> Color {
        if isFocused { return TVFullUISurface.focusForeground }
        return contrast == .increased ? .white : color
    }
}

private struct TVPluginInstallationRing: View {
    let activity: TVPluginInstallationActivity
    var showsStop = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isFocused) private var isFocused

    private var lineWidth: CGFloat { TVPluginLayout.progressLineWidth + (contrast == .increased ? 1 : 0) }
    private var color: Color {
        if isFocused { return TVFullUISurface.focusForeground }
        return contrast == .increased ? .white : TVPluginLayout.activity
    }

    var body: some View {
        ZStack {
            Circle().strokeBorder(color.opacity(contrast == .increased ? 0.55 : 0.28), lineWidth: lineWidth)
            if case .progress(let progress) = activity, let fraction = progress.fractionCompleted {
                if fraction > 0 { arc(fraction).rotationEffect(.degrees(-90)) }
            } else if activity != .queued {
                if reduceMotion {
                    Circle().strokeBorder(color, style: StrokeStyle(lineWidth: lineWidth, dash: [lineWidth]))
                } else {
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                        let turns = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
                        arc(0.72).rotationEffect(.degrees(turns * 360))
                    }
                }
            }
            if showsStop {
                Image(systemName: "stop.fill").font(.system(size: TVPluginLayout.progressStopSide))
                    .foregroundStyle(color)
            }
        }
        .accessibilityHidden(true)
    }

    private func arc(_ fraction: Double) -> some View {
        Circle().inset(by: lineWidth / 2).trim(from: 0, to: fraction)
            .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
    }
}

struct TVPluginContextActions: View {
    let pluginID: String
    let manager: PluginSourceManager
    let action: () -> Void
    let open: () -> Void
    var body: some View {
        let phase = TVPluginStatus.phase(pluginID, manager: manager)
        if phase == .update { Button("更新", systemImage: "arrow.down.circle", action: action) }
        if case .failed = phase { Button("重试", systemImage: "arrow.clockwise", action: action) }
        if manager.isPendingInstallation(for: pluginID) {
            Button(phase == .queued ? "取消排队" : "停止", systemImage: "stop", action: action)
        }
        if phase == .install { Button("安装", systemImage: "arrow.down.circle", action: open) }
        Button("查看详情", systemImage: "info.circle", action: open)
        if manager.installedVersion(for: pluginID) != nil {
            // Confirmation stays in the detail view. Enter it with the same safe focus as “查看详情”.
            Button("卸载…", systemImage: "trash", role: .destructive, action: open)
        }
    }
}

struct TVFullOperationRow: View {
    let title: String
    let symbol: String
    var trailing: String? = nil
    var trailingColor: Color = .secondary
    var disabled = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 20) {
                Image(systemName: symbol).frame(width: TVPluginLayout.actionSymbolSide)
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
                if let trailing {
                    Text(trailing).font(TVFullUIType.cardMeta).foregroundStyle(trailingColor)
                        .monospacedDigit().lineLimit(1)
                }
            }
            .font(TVFullUIType.panelSection)
            .frame(maxWidth: .infinity, minHeight: TVPluginLayout.actionContentHeight, alignment: .leading)
        }
        .buttonStyle(.bordered)
        .disabled(disabled)
    }
}

struct TVFullPluginSectionHeader: View {
    let title: String
    var count: Int? = nil
    var leadingInkInset: CGFloat = TVPluginLayout.headingInkInset
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            Text(title).font(TVFullUIType.sectionTitle)
            if let count {
                Text(count, format: .number).font(TVFullUIType.cardMeta).foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.leading, -leadingInkInset)
        .accessibilityAddTraits(.isHeader)
    }
}

struct TVPluginConfirmRow: View {
    let title: String
    let symbol: String
    var confirmation: String? = nil
    var installation: TVPluginInstallationActivity? = nil
    var showsInstallationStop = false
    var destructive = false
    var disabled = false
    var inPluginDetail = false
    let action: () -> Void
    @State private var deadline: Date?
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let button = Button(role: inPluginDetail && destructive ? .destructive : nil) {
            if confirmation != nil, deadline.map({ $0 <= .now }) ?? true {
                deadline = .now.addingTimeInterval(3)
            } else {
                deadline = nil
                action()
            }
        } label: {
            HStack(spacing: 20) {
                Group {
                    if let installation {
                        TVPluginInstallationRing(activity: installation, showsStop: showsInstallationStop)
                            .frame(height: TVPluginLayout.actionSymbolSide)
                    } else {
                        Image(systemName: symbol)
                    }
                }
                .frame(width: TVPluginLayout.actionSymbolSide)
                .accessibilityHidden(true)
                Text(deadline == nil ? title : confirmation ?? title)
                    .lineLimit(1).monospacedDigit().minimumScaleFactor(0.82)
                Spacer(minLength: 0)
            }
            .font(TVFullUIType.panelSection)
            .padding(.horizontal, inPluginDetail ? 20 : 0)
            .frame(maxWidth: .infinity, minHeight: TVPluginLayout.actionContentHeight, alignment: .leading)
            .overlay(alignment: .bottom) {
                if let deadline, !reduceMotion {
                    TVPluginCountdown(deadline: deadline, duration: 3, color: inPluginDetail ? .red : .white)
                        .padding(.horizontal, inPluginDetail ? 18 : 0)
                }
            }
        }
        Group {
            if inPluginDetail {
                button.buttonStyle(TVPluginButtonStyle()).focusEffectDisabled()
            } else {
                button.buttonStyle(.bordered)
                    .tint(deadline != nil ? (destructive ? TVPluginLayout.failure : TVPluginLayout.activity) : nil)
                    .foregroundStyle(deadline != nil ? .white : (destructive ? TVPluginLayout.failure : .primary))
            }
        }
        .disabled(disabled)
        .task(id: deadline) {
            guard let deadline else { return }
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
            catch { return }
            guard !Task.isCancelled else { return }
            self.deadline = nil
        }
        .onChange(of: isFocused) { _, focused in
            if !focused { deadline = nil }
        }
        .onDisappear { deadline = nil }
    }
}

struct TVPluginCountdown: View {
    let deadline: Date
    let duration: Double
    var color: Color = .accentColor
    var body: some View {
        TimelineView(.animation) { timeline in
            GeometryReader { geometry in
                Rectangle().fill(color)
                    .frame(width: geometry.size.width * max(0, min(1, deadline.timeIntervalSince(timeline.date) / duration)))
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}

struct TVPluginEmptyState: View {
    let title: String
    let message: String
    var body: some View {
        HStack(spacing: TVPluginLayout.actionSpacing) {
            AngelLiveKubaiBadgeIcon(.puzzle, tone: .accent, size: 42, isActive: false)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(TVFullUIType.cardTitle)
                Text(message).font(TVFullUIType.cardMeta).foregroundStyle(.secondary)
                    .tvReadableCopy()
            }
        }
        .frame(maxWidth: .infinity, minHeight: TVPluginLayout.cardHeight, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct TVFullDualColumnLayout<Left: View, Right: View>: View {
    @ViewBuilder let left: () -> Left
    @ViewBuilder let right: () -> Right
    var body: some View {
        HStack(alignment: .top, spacing: TVPluginLayout.pageMargin) {
            left()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            ScrollView {
                right().frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollClipDisabled()
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, TVPluginLayout.pageMargin)
        .padding(.vertical, TVPluginLayout.topMargin)
        .ignoresSafeArea()
        .background { TVFullUICanvasBackground() }
    }
}

struct TVPluginUndoNotice: View {
    let name: String
    let deadline: Date
    let undo: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: undo) {
            HStack(spacing: 20) {
                Label("撤销卸载", systemImage: "arrow.uturn.backward")
                    .font(TVFullUIType.panelSection)
                Text(name).font(TVFullUIType.cardMeta).lineLimit(1)
                    .frame(maxWidth: 380, alignment: .leading)
                TimelineView(.periodic(from: deadline.addingTimeInterval(-6), by: 1)) { context in
                    let seconds = max(0, Int(ceil(deadline.timeIntervalSince(context.date))))
                    Text("\(seconds) 秒").font(TVFullUIType.badge).monospacedDigit()
                        .contentTransition(reduceMotion ? .identity : .numericText(countsDown: true))
                        .animation(TVFullUIMotion.detailCrossfade(reduceMotion: reduceMotion), value: seconds)
                }
            }
            .frame(minHeight: TVFullUILayout.defaultControlHeight)
        }
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("plugins.undoUninstall")
        .accessibilityLabel("撤销卸载 \(name)")
    }
}

struct TVPluginReaderFocus: ViewModifier {
    let isFocused: Bool

    func body(content: Content) -> some View {
        content.frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if isFocused {
                    RoundedRectangle(cornerRadius: TVPluginLayout.cornerRadius, style: .continuous)
                        .strokeBorder(.white.opacity(0.32), lineWidth: 1.5)
                        .padding(-TVPluginLayout.infoSpacing)
                        .allowsHitTesting(false)
                }
            }
    }
}

struct TVPluginConsentSurface: View {
    let consent: PluginInstallConsentService
    var stopBatch: (() -> Void)? = nil
    @FocusState private var focusContinue: Bool
    @FocusState private var focusMessage: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: TVPluginLayout.actionSpacing) {
            Text(consent.alertTitle).font(TVFullUIType.panelTitle)
            ViewThatFits(in: .vertical) {
                Text(consent.alertMessage).tvReadableCopy().fixedSize(horizontal: false, vertical: true)
                TVPluginTextReader(paragraphs: [.body(consent.alertMessage)])
                    .focused($focusMessage)
                    .focusEffectDisabled()
                    .modifier(TVPluginReaderFocus(isFocused: focusMessage))
            }
            .font(TVFullUIType.body)
            TVFullOperationRow(title: consent.continueButtonTitle, symbol: "checkmark") { consent.resolve(true) }
                .focused($focusContinue)
            if let stopBatch {
                TVFullOperationRow(title: "跳过此插件", symbol: "forward.end") { consent.resolve(false) }
                TVFullOperationRow(title: "全部停止", symbol: "stop", action: stopBatch)
            } else {
                TVFullOperationRow(title: "取消", symbol: "chevron.left") { consent.resolve(false) }
            }
        }
        .padding(TVPluginLayout.focusBleed).frame(maxWidth: 900)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: TVPluginLayout.cornerRadius))
        .padding(.vertical, TVPluginLayout.topMargin)
        .focusSection()
        .defaultFocus($focusContinue, true)
        .onAppear { focusContinue = true }
    }
}
