import SwiftUI
import AngelLiveCore
import Combine
import SharedAssets

enum TVPluginLayout {
    static let pageMargin = TVLayout.horizontalSafeArea
    static let topMargin = TVLayout.verticalSafeArea
    static let sectionSpacing: CGFloat = 44
    static let headingSpacing: CGFloat = 18
    static let cardWidth = TVLayout.gridCardWidth
    static let cardHeight: CGFloat = 108
    static let iconSide: CGFloat = 64
    static let iconRadius: CGFloat = 14
    static let cornerRadius: CGFloat = 22
    static let actionContentHeight = TVLayout.defaultControlHeight
    static let actionSpacing: CGFloat = 24
    static let actionSymbolSide: CGFloat = 36
    static let progressLineWidth: CGFloat = 3
    static let progressStopSide: CGFloat = 12
    static let completionFeedbackDuration: Duration = .milliseconds(900)
    static let destructiveSpacing: CGFloat = 44
    static let infoSpacing: CGFloat = 14
    static let detailIcon: CGFloat = 72
    static let focusBleed: CGFloat = 48
    // Measured system-font side bearings on the native 2x television capture.
    static let headingInkInset: CGFloat = 2
    static let failure = Color.red
    static let success = Color.green
    static let activity = Color.blue

    fileprivate static func versionNumber(_ version: String) -> Substring {
        version.trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { $0 == "v" || $0 == "V" })
    }

    static func versionText(_ version: String) -> String {
        let number = versionNumber(version)
        return number.isEmpty ? "" : "v\(number)"
    }
}

enum TVPluginStatusColor {
    static let available = Color(red: 100 / 255, green: 210 / 255, blue: 1)
    static let amber = Color(red: 1, green: 159 / 255, blue: 10 / 255)
    static let focusedUpdate = Color(red: 201 / 255, green: 52 / 255, blue: 0)
    static let focusedLogin = Color(red: 178 / 255, green: 80 / 255, blue: 0)
    static let success = Color(red: 48 / 255, green: 209 / 255, blue: 88 / 255)
    static let focusedSuccess = Color(red: 29 / 255, green: 122 / 255, blue: 56 / 255)
    static let failure = Color(red: 1, green: 69 / 255, blue: 58 / 255)
    static let focusedFailure = Color(red: 215 / 255, green: 0, blue: 21 / 255)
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

struct TVPluginButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 18
    var focusScale: CGFloat = 1.02
    var isPrimary = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(Surface(
            cornerRadius: cornerRadius, focusScale: focusScale, isPrimary: isPrimary,
            destructive: configuration.role == .destructive, isPressed: configuration.isPressed
        ))
    }

    private struct Surface: ViewModifier {
        let cornerRadius: CGFloat
        let focusScale: CGFloat
        let isPrimary: Bool
        let destructive: Bool
        let isPressed: Bool
        @Environment(\.isFocused) private var isFocused
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var foreground: Color {
            if isFocused { return TVSurface.focusForeground }
            return destructive ? Color(red: 1, green: 105 / 255, blue: 97 / 255) : .white
        }

        func body(content: Content) -> some View {
            content
                .foregroundStyle(foreground)
                .tvRowSurface(isFocused: isFocused, isSelected: isPrimary, cornerRadius: cornerRadius,
                    idleFill: destructive ? Color.red.opacity(0.16) : TVSurface.cardFill)
                .scaleEffect(isFocused && !reduceMotion ? focusScale : 1)
                .animation(TVMotion.focusLift(reduceMotion: reduceMotion), value: isFocused)
                .opacity(isEnabled ? (isPressed ? 0.8 : 1) : 0.45)
        }
    }
}

/// Only the live host observes credentials and personal sources.
struct TVPluginHostData {
    let personalSourceCount: Int
    let loggedInByPluginID: [String: Bool]
}

struct TVPluginHostDataReader<Content: View>: View {
    @ObservedObject private var credentials = PlatformCredentialSyncService.shared
    @State private var playlistCount = PlaylistInstanceStore.shared.all().count
    let content: (TVPluginHostData) -> Content

    var body: some View {
        let count = playlistCount + StreamBookmarkService.shared.bookmarks.count
        content(TVPluginHostData(personalSourceCount: count, loggedInByPluginID: credentials.loggedInByPluginId))
            .onReceive(
                NotificationCenter.default.publisher(for: .playlistInstancesDidChange).receive(on: RunLoop.main)
            ) { _ in
                playlistCount = PlaylistInstanceStore.shared.all().count
            }
    }
}

private struct TVPluginCapsuleLabel: View {
    struct Size {
        let height: CGFloat
        let inset: CGFloat
        let font: CGFloat
        let spacing: CGFloat

        static let toolbar = Self(height: 60, inset: 24, font: 25, spacing: 10)
        static let section = Self(height: 52, inset: 22, font: 24, spacing: 8)
        static let empty = Self(height: 66, inset: 36, font: 27, spacing: 10)
        static let undo = Self(height: 48, inset: 22, font: 24, spacing: 0)
    }

    struct Tone {
        let fill: Color
        let stroke: Color
        var lineWidth: CGFloat = 1

        static let standard = Self(fill: .white.opacity(0.08), stroke: .white.opacity(0.12), lineWidth: 0.5)
        static let primary = Self(fill: TVSurface.selectedFill, stroke: TVSurface.brandCoral.opacity(0.45))
        static let stop = Self(fill: .red.opacity(0.20), stroke: .red.opacity(0.42))
        static let retry = Self(fill: .orange.opacity(0.20), stroke: .orange.opacity(0.45))
        static let undo = Self(fill: .white.opacity(0.16), stroke: .clear)
    }

    let title: String
    var symbol: String? = nil
    var size: Size = .toolbar
    var tone: Tone = .standard
    var checking = false
    var warning = false
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = Capsule(style: .continuous)
        let ink = focused ? TVSurface.focusForeground : Color.white
        HStack(spacing: size.spacing) {
            if checking {
                ProgressView().controlSize(.small).tint(ink).accessibilityHidden(true)
            } else if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(ink)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.system(size: size.font, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(warning && !focused ? TVPluginStatusColor.amber : ink)
        }
        .padding(.horizontal, size.inset)
        .frame(height: size.height)
        .background {
            shape.fill(focused ? TVSurface.focusFill : tone.fill)
                .shadow(color: focused ? TVSurface.focusShadow : .clear, radius: 22, y: 12)
        }
        .overlay {
            shape.strokeBorder(focused ? .clear : tone.stroke, lineWidth: tone.lineWidth)
                .allowsHitTesting(false)
        }
        .contentShape(shape)
        .scaleEffect(focused && !reduceMotion ? 1.04 : 1)
        .animation(TVMotion.focusLift(reduceMotion: reduceMotion), value: focused)
    }
}

struct TVPluginManagementHeader: View {
    let manager: PluginSourceManager
    let ids: [String]
    let availableCount: Int
    let hasChecked: Bool
    let canStart: Bool
    let personalSourceCount: Int
    let isEmpty: Bool
    let focus: FocusState<TVPluginFocus?>.Binding
    let summaryAction: () -> Void
    let sources: () -> Void
    let addSource: () -> Void

    private struct Summary {
        let text: String
        let color: Color
        var dot: Color? = nil
        var title = "检查更新"
        var symbol = "arrow.clockwise"
        var tone: TVPluginCapsuleLabel.Tone = .standard
    }

    var body: some View {
        let state = TVPluginStatus.resolve(manager: manager, ids: ids, hasChecked: hasChecked)
        let failures = TVPluginStatus.sourceFailures(manager: manager).count
        let status = summary(state, sourceFailures: failures)
        HStack(alignment: .center, spacing: 24) {
            HStack(alignment: .firstTextBaseline, spacing: 20) {
                Text("来源管理")
                    .font(.system(size: 46, weight: .bold))
                    .foregroundStyle(.white)
                    .fixedSize()
                    .accessibilityAddTraits(.isHeader)
                if !isEmpty && (!ids.isEmpty || !manager.sourceURLs.isEmpty) {
                    HStack(alignment: .center, spacing: 10) {
                        if let dot = status.dot {
                            Circle().fill(dot).frame(width: 8, height: 8)
                        } else {
                            ProgressView().controlSize(.small).tint(status.color)
                        }
                        Text(status.text)
                            .font(.system(size: 24, weight: .medium).monospacedDigit())
                            .foregroundStyle(status.color)
                            .lineLimit(1)
                    }
                    .accessibilityHidden(true)
                }
            }
            Spacer(minLength: 24)
            if !isEmpty {
                tools(state, status: status, sourceFailures: failures)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .frame(height: 60)
        .focusSection()
    }

    private func tools(_ state: PluginManagementSummaryState, status: Summary, sourceFailures: Int) -> some View {
        let sourceTotal = manager.sourceURLs.count + personalSourceCount
        let sourceTitle = sourceFailures == 0 ? "来源 · \(sourceTotal)" : "来源 · \(sourceFailures) 异常"
        return HStack(spacing: 14) {
            if !ids.isEmpty || !manager.sourceURLs.isEmpty {
                Button(action: summaryAction) {
                    TVPluginCapsuleLabel(title: status.title, symbol: status.symbol, tone: status.tone,
                                         checking: state == .checking)
                }
                .disabled(state == .checking || (state != .running && manager.isManagementBusy))
                .focused(focus, equals: .summary)
                .accessibilityIdentifier("plugins.summary")
                .accessibilityLabel(status.title)
                .accessibilityValue(status.text)
            }

            Button(action: sources) {
                TVPluginCapsuleLabel(title: sourceTitle, symbol: "link", warning: sourceFailures > 0)
            }
            .disabled(manager.isManagementBusy)
            .focused(focus, equals: .sources)
            .accessibilityIdentifier("plugins.sources")
            .accessibilityLabel("来源")
            .accessibilityValue(sourceFailures == 0 ? "\(sourceTotal) 个来源" : "\(sourceFailures) 个来源异常")

            Button(action: addSource) {
                TVPluginCapsuleLabel(title: "添加来源", symbol: "plus")
            }
            .disabled(!canStart)
            .focused(focus, equals: .addSource)
            .accessibilityIdentifier("plugins.addSource")
        }
        .buttonStyle(TVSettingButtonStyle())
        .focusEffectDisabled()
    }

    private func summary(_ state: PluginManagementSummaryState, sourceFailures: Int) -> Summary {
        switch state {
        case .running:
            let total = manager.activeBatchTotalCount
            let text: String
            let batch = manager.installBatch
            if batch.isAwaitingConsent {
                if let id = batch.currentPluginId ?? (batch.pluginIds.count == 1 ? batch.pluginIds.first : nil) {
                    text = "等待确认 \(batch.displayNames[id] ?? manager.managementDisplayName(for: id))"
                } else {
                    text = manager.activeBatchStageDescription
                }
            } else {
                let verb = manager.updateBatch.isRunning ? "正在更新" : "正在安装"
                text = "\(verb) \(manager.activeBatchCompletedCount) / \(total)…"
            }
            return Summary(text: text, color: .white.opacity(0.78), title: total > 1 ? "全部停止" : "停止",
                           symbol: "stop.fill", tone: .stop)
        case .checking:
            return Summary(text: "正在检查更新…", color: .white.opacity(0.72), title: "检查中…")
        case .failed:
            let installs = TVPluginStatus.failedInstalls(manager: manager)
            let count = installs.isEmpty ? TVPluginStatus.failedUpdates(manager: manager).count : installs.count
            let text: String
            if count > 0 { text = "\(count) 项操作失败" }
            else if sourceFailures > 0 { text = "\(sourceFailures) 个来源异常" }
            else { text = "操作未完成" }
            return Summary(text: text, color: TVPluginStatusColor.failure, dot: TVPluginStatusColor.failure,
                           title: count > 0 ? "重试失败项 (\(count))" : "重试", tone: .retry)
        case .updates(let count):
            return Summary(text: "\(ids.count) 个已安装 · \(count) 个可更新",
                           color: TVPluginStatusColor.amber, dot: TVPluginStatusColor.amber,
                           title: "全部更新 (\(count))", symbol: "arrow.up.circle", tone: .primary)
        case .current, .unchecked:
            if availableCount > 0 {
                let text = ids.isEmpty ? "发现 \(availableCount) 个可安装插件"
                    : "\(ids.count) 个已安装 · \(availableCount) 个可安装"
                return Summary(text: text, color: .white.opacity(0.68), dot: TVPluginStatusColor.available)
            }
            let text = state == .current ? "\(ids.count) 个已安装 · 已是最新" : "\(ids.count) 个已安装"
            return Summary(text: text, color: .white.opacity(0.55), dot: TVPluginStatusColor.success)
        }
    }
}

struct TVPluginInstallAllButton: View {
    let manager: PluginSourceManager
    let count: Int
    let installAll: () -> Void
    let stop: () -> Void

    var body: some View {
        let running = TVPluginStatus.isInstallingAll(manager: manager)
        let title = running ? "全部停止" : "全部安装"
        Button(action: running ? stop : installAll) {
            TVPluginCapsuleLabel(title: title, symbol: running ? "stop.fill" : "arrow.down.circle",
                                 size: .section, tone: running ? .stop : .primary)
        }
        .buttonStyle(TVSettingButtonStyle())
        .focusEffectDisabled()
        .disabled(!TVPluginStatus.canFocusInstallAll(manager: manager, count: count))
        .accessibilityIdentifier("plugins.installAll")
        .accessibilityLabel(title)
        .accessibilityValue(running
            ? "已处理 \(manager.activeBatchCompletedCount) 个，共 \(manager.activeBatchTotalCount) 个，\(manager.activeBatchStageDescription)"
            : "\(count) 个插件")
    }
}

struct TVPluginEmptyGuide: View {
    let addSource: () -> Void
    let focus: FocusState<TVPluginFocus?>.Binding
    var error: String?

    var body: some View {
        VStack(spacing: TVPluginLayout.actionSpacing) {
            AngelLiveKubaiBadgeIcon(.puzzle, tone: .accent, size: 88)
                .accessibilityHidden(true)
            VStack(spacing: 12) {
                Text("尚未添加来源")
                    .font(TVTypography.sectionTitle)
                    .foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                Text("输入直链、播放列表地址或订阅源，也可以用手机扫码输入。")
                    .font(.system(size: 26))
                    .foregroundStyle(.white.opacity(0.58))
                    .tvReadableCopy(maxWidth: 720, centered: true)
                if let error {
                    Text(TVPluginStatus.failureReason(error))
                        .font(TVTypography.cardMeta)
                        .foregroundStyle(TVPluginLayout.failure)
                        .tvReadableCopy(maxWidth: 720, centered: true)
                }
            }
            Button(action: addSource) {
                TVPluginCapsuleLabel(title: "添加来源", symbol: "plus", size: .empty, tone: .primary)
            }
            .buttonStyle(TVSettingButtonStyle())
            .focusEffectDisabled()
            .focused(focus, equals: .addSource)
            .accessibilityIdentifier("plugins.addSource")
        }
    }
}

struct TVPluginGrid: View {
    let ids: [String]
    let installed: Bool
    let host: TVPluginHostData?
    let completingIDs: Set<String>
    let manager: PluginSourceManager
    let availability: PluginAvailabilityService
    let focus: FocusState<TVPluginFocus?>.Binding
    let open: (String) -> Void
    let action: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let pluginGridColumns = Array(
        repeating: GridItem(.fixed(TVPluginLayout.cardWidth), spacing: TVLayout.gridCardSpacing, alignment: .top),
        count: TVLayout.gridColumns
    )

    var body: some View {
        LazyVGrid(columns: pluginGridColumns, alignment: .leading, spacing: 28) {
            ForEach(ids, id: \.self) { id in
                TVPluginGridCard(pluginID: id, installed: installed, host: host, manager: manager,
                    availability: availability, showsCompletion: completingIDs.contains(id), focus: focus,
                    open: { open(id) }, action: { action(id) })
                    .transition(.tvDetailCrossfadeTransition(reduceMotion: reduceMotion))
            }
        }
        .focusSection()
    }
}

private struct TVPluginGridCard: View {
    let pluginID: String
    let installed: Bool
    let host: TVPluginHostData?
    let manager: PluginSourceManager
    let availability: PluginAvailabilityService
    let showsCompletion: Bool
    let focus: FocusState<TVPluginFocus?>.Binding
    let open: () -> Void
    let action: () -> Void

    private enum Status {
        case active(TVPluginInstallationActivity)
        case failed
        case complete
        case update(String)
        case available(String, requiresLogin: Bool)
        case current(String)

        var showsIndicator: Bool {
            if case .current = self { return false }
            return true
        }

        var captionFont: Font {
            if case .update = self { return TVTypography.badge }
            return TVTypography.cardMeta
        }
    }

    private var focusID: TVPluginFocus { installed ? .installed(pluginID) : .available(pluginID) }

    var body: some View {
        let entry = manager.latestDisplayItem(for: pluginID) ?? manager.remotePlugins.first { $0.id == pluginID }
        let name = host == nil ? (entry?.displayName ?? pluginID) : manager.managementDisplayName(for: pluginID)
        let status = self.status(for: entry)
        Button {
            switch status {
            case .active, .failed: action()
            default: open()
            }
        } label: {
            CardLabel(name: name, installed: installed, status: status) {
                artwork(name: name, remote: entry?.item)
            }
        }
        .buttonStyle(TVPluginButtonStyle(cornerRadius: 24, focusScale: 1.04))
        .focusEffectDisabled()
        .focused(focus, equals: focusID)
        .contextMenu {
            if host != nil {
                TVPluginContextActions(pluginID: pluginID, manager: manager, action: action, open: open)
            }
        }
        .accessibilityIdentifier("plugins.item.\(pluginID)")
        .accessibilityHint(hint(for: status))
    }

    @ViewBuilder
    private func artwork(name: String, remote: LiveParseRemotePluginItem?) -> some View {
        if host == nil {
            PluginManagementMonogram(pluginID: pluginID, displayName: name, size: TVPluginLayout.iconSide)
        } else if installed {
            TVPluginInstalledArtwork(pluginID: pluginID, name: name, remote: remote,
                                     revision: availability.catalogRevision)
        } else {
            TVPluginManagementIcon(pluginID: pluginID, name: name, remote: remote,
                                   size: TVPluginLayout.iconSide, revision: availability.catalogRevision)
        }
    }

    private func status(for entry: RemotePluginDisplayItem?) -> Status {
        let phase = TVPluginStatus.phase(pluginID, manager: manager)
        if let activity = TVPluginInstallationActivity(phase: phase, manager: manager, pluginID: pluginID) {
            return .active(activity)
        }
        if case .failed = phase { return .failed }
        if showsCompletion { return .complete }

        let version = TVPluginLayout.versionText(
            manager.activeVersion(for: pluginID) ?? manager.installedVersion(for: pluginID) ?? entry?.item.version ?? ""
        )
        if phase == .update, let latest = manager.latestVersion(for: pluginID) {
            return .update("\(version) → \(TVPluginLayout.versionNumber(latest))")
        }
        let requiresLogin = availability.requiresLogin(for: pluginID, remote: entry)
        guard installed else { return .available(version, requiresLogin: requiresLogin) }
        var labels: [String] = version.isEmpty ? [] : [version]
        if manager.isPinned(for: pluginID) {
            labels.append("已锁定")
        }
        if requiresLogin && host?.loggedInByPluginID[pluginID] != true {
            labels.append("未登录")
        }
        return .current(labels.joined(separator: " · "))
    }

    private func hint(for status: Status) -> String {
        switch status {
        case .active(.queued): return "取消此插件的排队任务"
        case .active: return "停止此插件的任务"
        case .failed: return installed ? "重试更新" : "重试安装"
        default:
            if host != nil { return "查看插件详情" }
            return installed || showsCompletion ? "" : "安装插件"
        }
    }

    private struct CardLabel<Artwork: View>: View {
        let name: String
        let installed: Bool
        let status: Status
        @ViewBuilder var artwork: Artwork
        @Environment(\.isFocused) private var focused
        @Environment(\.colorSchemeContrast) private var contrast

        private var ink: Color { focused ? TVSurface.focusForeground : .white }
        private var muted: Color { contrast == .increased ? ink : ink.opacity(focused ? 0.58 : 0.50) }
        private var updateColor: Color { focused ? TVPluginStatusColor.focusedUpdate : TVPluginStatusColor.amber }
        private var loginColor: Color { focused ? TVPluginStatusColor.focusedLogin : TVPluginStatusColor.amber }
        private var successColor: Color { focused ? TVPluginStatusColor.focusedSuccess : TVPluginStatusColor.success }
        private var failureColor: Color { focused ? TVPluginStatusColor.focusedFailure : TVPluginStatusColor.failure }

        var body: some View {
            let subtitle = caption(for: status)
            HStack(spacing: 16) {
                artwork
                    .frame(width: TVPluginLayout.iconSide, height: TVPluginLayout.iconSide)
                    .clipShape(RoundedRectangle(cornerRadius: TVPluginLayout.iconRadius, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(name)
                        .font(TVTypography.cardTitle)
                        .foregroundStyle(ink)
                    subtitle
                        .font(status.captionFont)
                        .monospacedDigit()
                        .truncationMode(.middle)
                }
                .lineLimit(1)
                .frame(height: TVPluginLayout.iconSide, alignment: .center)
                .frame(maxWidth: .infinity, alignment: .leading)
                if status.showsIndicator {
                    indicator(for: status)
                        .frame(width: 28, height: 28)
                        .accessibilityHidden(true)
                }
            }
            .padding(22)
            .frame(width: TVPluginLayout.cardWidth, height: TVPluginLayout.cardHeight)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
            .accessibilityValue(accessibleStatus(status, subtitle: subtitle))
        }

        private func caption(for status: Status) -> Text {
            switch status {
            case .active(let activity):
                return Text(activity.title).foregroundStyle(contrast == .increased ? ink : ink.opacity(0.72))
            case .failed:
                return Text(installed ? "更新失败 · 点击重试" : "安装失败 · 点击重试").foregroundStyle(failureColor)
            case .complete:
                return Text("已完成").foregroundStyle(successColor)
            case .update(let versions):
                return Text(versions).foregroundStyle(updateColor)
            case .available(let version, requiresLogin: true):
                let suffix = Text(version.isEmpty ? "需登录" : " · 需登录").foregroundStyle(loginColor)
                return Text("\(Text(version).foregroundStyle(muted))\(suffix)")
            case .available(let version, requiresLogin: false), .current(let version):
                return Text(version).foregroundStyle(muted)
            }
        }

        @ViewBuilder
        private func indicator(for status: Status) -> some View {
            switch status {
            case .active(.queued):
                Image(systemName: "clock").font(.system(size: 24)).foregroundStyle(ink)
            case .active(let activity):
                TVPluginInstallationRing(activity: activity).frame(width: 26, height: 26)
            case .failed:
                Image(systemName: "exclamationmark.circle.fill").font(.system(size: 26)).foregroundStyle(failureColor)
            case .complete:
                Image(systemName: "checkmark.circle.fill").font(.system(size: 26)).foregroundStyle(successColor)
            case .update:
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 24)).foregroundStyle(updateColor)
            case .available:
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(focused || contrast == .increased ? ink : ink.opacity(0.45))
            case .current:
                EmptyView()
            }
        }

        private func accessibleStatus(_ status: Status, subtitle: Text) -> Text {
            switch status {
            case .current: Text("已安装，\(subtitle)")
            case .available: Text("可安装，\(subtitle)")
            case .update: Text("有更新，\(subtitle)")
            case .failed: Text(installed ? "更新失败" : "安装失败")
            case .active, .complete: subtitle
            }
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
            .task(id: [pluginID, String(revision), String(Double(displayScale)), remote?.tvosIcon ?? ""]) {
                let slot = CGSize(width: TVPluginLayout.iconSide, height: TVPluginLayout.iconSide)
                let local = await TVPlatformIconProvider.loadManagementImage(
                    pluginID: pluginID, targetSize: slot, displayScale: displayScale, revision: revision, remote: remote)
                guard !Task.isCancelled else { return }
                image = local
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
                let radius = min(draw.width, draw.height) * PluginManagementMonogramStyle.cornerFraction
                Image(decorative: bitmap, scale: pixels)
                    .interpolation(scalesDown ? .high : .none)
                    .resizable()
                    .frame(width: draw.width, height: draw.height)
                    .clipShape(RoundedRectangle(
                        cornerRadius: min(radius, TVPluginLayout.iconRadius),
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

private struct TVPluginInstallationRing: View {
    let activity: TVPluginInstallationActivity
    var showsStop = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isFocused) private var isFocused

    private var lineWidth: CGFloat { TVPluginLayout.progressLineWidth + (contrast == .increased ? 1 : 0) }
    private var color: Color {
        if isFocused { return TVSurface.focusForeground }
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

struct TVOperationRow: View {
    let title: String
    let symbol: String
    var trailing: String? = nil
    var trailingColor: Color = .secondary
    var disabled = false
    var isLoading = false
    var isPrimary = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 20) {
                Group {
                    if isLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: symbol)
                    }
                }
                .frame(width: TVPluginLayout.actionSymbolSide)
                .accessibilityHidden(true)
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
                if let trailing {
                    Text(trailing).font(TVTypography.cardMeta).foregroundStyle(trailingColor)
                        .monospacedDigit().lineLimit(1)
                }
            }
            .font(TVTypography.panelSection)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, minHeight: TVPluginLayout.actionContentHeight, alignment: .leading)
        }
        .buttonStyle(TVPluginButtonStyle(isPrimary: isPrimary))
        .focusEffectDisabled()
        .disabled(disabled || isLoading)
    }
}

struct TVPluginSectionHeader: View {
    let title: String
    var count: Int? = nil
    var leadingInkInset: CGFloat = TVPluginLayout.headingInkInset
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            Text(title).font(TVTypography.sectionTitle)
            if let count {
                Text(count, format: .number).font(TVTypography.cardMeta).foregroundStyle(.secondary)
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
    let action: () -> Void
    @State private var deadline: Date?
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(role: destructive ? .destructive : nil) {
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
                    .lineLimit(1).monospacedDigit().minimumScaleFactor(0.9)
                Spacer(minLength: 0)
            }
            .font(TVTypography.panelSection)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, minHeight: TVPluginLayout.actionContentHeight, alignment: .leading)
            .overlay(alignment: .bottom) {
                if let deadline, !reduceMotion {
                    TVPluginCountdown(deadline: deadline, duration: 3, color: .red)
                        .padding(.horizontal, 18)
                }
            }
        }
        .buttonStyle(TVPluginButtonStyle())
        .focusEffectDisabled()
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
                Text(title).font(TVTypography.cardTitle)
                Text(message).font(TVTypography.cardMeta).foregroundStyle(.secondary)
                    .tvReadableCopy()
            }
        }
        .frame(maxWidth: .infinity, minHeight: TVPluginLayout.cardHeight, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct TVDualColumnLayout<Left: View, Right: View>: View {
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
        .padding(.vertical, TVLayout.verticalSafeArea)
        .ignoresSafeArea()
        .background { TVCanvasBackground() }
    }
}

struct TVPluginUndoNotice: View {
    let name: String
    let deadline: Date
    let undo: () -> Void
    let focus: FocusState<TVPluginFocus?>.Binding
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = Capsule(style: .continuous)
        HStack(spacing: 20) {
            Text("已卸载「\(name)」")
                .font(.system(size: 25, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.middle)
            Button(action: undo) {
                TimelineView(.periodic(from: deadline.addingTimeInterval(-6), by: 1)) { context in
                    let seconds = max(0, Int(ceil(deadline.timeIntervalSince(context.date))))
                    TVPluginCapsuleLabel(title: "撤销 (\(seconds)s)", size: .undo, tone: .undo)
                        .contentTransition(reduceMotion ? .identity : .numericText(countsDown: true))
                        .animation(TVMotion.detailCrossfade(reduceMotion: reduceMotion), value: seconds)
                }
            }
            .buttonStyle(TVSettingButtonStyle())
            .focusEffectDisabled()
            .focused(focus, equals: .undo)
            .fixedSize()
            .accessibilityIdentifier("plugins.undoUninstall")
            .accessibilityLabel("撤销卸载 \(name)")
        }
        .padding(.leading, 28)
        .padding(.trailing, 10)
        .frame(height: 68)
        .background {
            shape.fill(.regularMaterial)
                .overlay { shape.fill(Color.black.opacity(0.32)) }
                .shadow(color: TVSurface.focusShadow, radius: 22, y: 12)
        }
        .overlay {
            shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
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
            Text(consent.alertTitle).font(TVTypography.panelTitle)
            ViewThatFits(in: .vertical) {
                Text(consent.alertMessage).tvReadableCopy().fixedSize(horizontal: false, vertical: true)
                TVPluginTextReader(paragraphs: [.body(consent.alertMessage)])
                    .focused($focusMessage)
                    .focusEffectDisabled()
                    .modifier(TVPluginReaderFocus(isFocused: focusMessage))
            }
            .font(TVTypography.body)
            TVOperationRow(title: consent.continueButtonTitle, symbol: "checkmark") { consent.resolve(true) }
                .focused($focusContinue)
            if let stopBatch {
                TVOperationRow(title: "跳过此插件", symbol: "forward.end") { consent.resolve(false) }
                TVOperationRow(title: "全部停止", symbol: "stop", action: stopBatch)
            } else {
                TVOperationRow(title: "取消", symbol: "chevron.left") { consent.resolve(false) }
            }
        }
        .padding(TVPluginLayout.focusBleed).frame(maxWidth: 900)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: TVPluginLayout.cornerRadius))
        .padding(.vertical, TVLayout.verticalSafeArea)
        .focusSection()
        .defaultFocus($focusContinue, true)
        .onAppear { focusContinue = true }
    }
}
