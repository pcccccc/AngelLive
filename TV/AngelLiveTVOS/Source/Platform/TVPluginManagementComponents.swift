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
