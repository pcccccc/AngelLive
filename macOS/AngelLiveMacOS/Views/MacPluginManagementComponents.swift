import AppKit
import SharedAssets
import SwiftUI
import AngelLiveCore

nonisolated enum MacPluginLayout {
    static let sheetMinimumWidth: CGFloat = 850
    static let sheetIdealWidth: CGFloat = 920
    static let sheetMinimumHeight: CGFloat = 580
    static let sheetIdealHeight: CGFloat = 640
    static let sidebarMinimumWidth: CGFloat = 220
    static let sidebarIdealWidth: CGFloat = 250
    static let pageInset: CGFloat = 30
    static let columnInset: CGFloat = 18
    static let sectionSpacing: CGFloat = 24
    static let titleGap: CGFloat = 6
    static let rowGap: CGFloat = 10
    static let cardInset: CGFloat = 12
    static let cornerRadius: CGFloat = 9
    static let rowIcon: CGFloat = 32
    static let detailIcon: CGFloat = 56
    static let headerTrailingInset: CGFloat = 20
    static let headerGap: CGFloat = 16
    static let headerVerticalInset: CGFloat = 16
    static let searchWidth: CGFloat = 160
    static let activityMaximumWidth: CGFloat = 420
    static let toolbarControlHeight: CGFloat = 26
    static let tagSpacing: CGFloat = 8
    // Native sidebar headers extend beyond row content. The original 2× captures
    // place header ink 3 px before the icons and counts 26 px past row actions.
    static let sectionHeadingOpticalInset: CGFloat = 1.5
    static let sectionHeadingTrailingInset: CGFloat = 13
}

extension EnvironmentValues {
    @Entry var macPluginConsentHost: UUID?
    @Entry var macPluginConsentOrigin: Binding<MacPluginConsentOrigin?>?
}

struct MacPluginConsentOrigin {
    let buttonID: UUID
    let pluginID: String

    func matches(_ reason: PluginInstallConsentReason?) -> Bool {
        reason?.isLoginRequest(for: pluginID) == true
    }
}

struct MacManagedPlugin: Identifiable {
    let id: String
    let name: String
    let sourceURL: String?
    let remote: RemotePluginDisplayItem?
    let installed: Bool
    var host: String { sourceURL.flatMap { URL(string: $0)?.host() } ?? "本地插件" }

    @MainActor func phase(in manager: PluginSourceManager, isSuccessful: Bool) -> PluginManagementRowPhase {
        if manager.installationProgress(for: id) != nil { return .progress }
        let state = manager.managementActionState(for: id, remote: remote)
        let isWaiting = manager.isPendingInstallation(for: id)
            && manager.installBatch.currentPluginId != id && manager.updateBatch.currentPluginId != id
        return .resolve(actionState: state, isWaiting: isWaiting, isSuccessful: isSuccessful)
    }
}

struct MacPluginSidebar: View {
    @Environment(PluginSourceManager.self) private var manager
    @Environment(PluginAvailabilityService.self) private var availability
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var selection: String?
    let installed: [MacManagedPlugin]
    let discovered: [MacManagedPlugin]
    let installedCount: Int
    let query: String
    let discoverySourceLabels: [String: String]
    let canOperate: Bool
    let hasSourceFailures: Bool
    let updateCount: Int
    let updateAll: (() -> Void)?
    let recentSuccessIDs: Set<String>
    let clearSearch: () -> Void
    let addSource: () -> Void
    let retrySources: () -> Void
    let refreshSources: () async -> Void
    let action: (MacManagedPlugin, UUID?) -> Void
    let uninstall: (String) -> Void
    let login: (String) -> Void

    private var hasNoSearchMatches: Bool {
        !query.isEmpty && installed.isEmpty && discovered.isEmpty
    }

    private var noMatchesLabel: some View {
        Text("无匹配项")
            .font(.footnote)
            .foregroundStyle(.tertiary)
            .padding(.vertical, 4)
    }

    var body: some View {
        List(selection: $selection) {
                Section {
                    if hasNoSearchMatches {
                        noMatchesLabel
                    } else if installed.isEmpty {
                        MacPluginEmptyState(
                            title: query.isEmpty ? "暂无已安装插件" : "没有匹配的已安装插件",
                            message: query.isEmpty ? "从发现中选择需要的插件进行安装。" : "请尝试其他名称或清除搜索。",
                            systemImage: query.isEmpty ? "puzzlepiece.extension" : "magnifyingglass",
                            surface: .cardCompact,
                            actionTitle: query.isEmpty ? nil : "清除搜索",
                            action: clearSearch
                        )
                    }
                    ForEach(installed) { item in
                        MacPluginSidebarRow(
                            item: item, canOperate: canOperate,
                            sourceLabel: nil,
                            isSelected: selection == item.id,
                            isSuccessful: recentSuccessIDs.contains(item.id),
                            action: { action(item, $0) }, uninstall: { uninstall(item.id) },
                            login: { login(item.id) }
                        )
                        .tag(item.id)
                    }
                } header: {
                    MacPluginSectionHeading(
                        title: "已安装", count: query.isEmpty ? installedCount : installed.count,
                        updateCount: updateCount, updateAll: updateAll, canOperate: canOperate
                    )
                }
                Section {
                    if hasNoSearchMatches {
                        noMatchesLabel
                    } else if discovered.isEmpty {
                        MacPluginEmptyState(
                            title: discoveryEmptyTitle, message: discoveryEmptyMessage,
                            systemImage: hasSourceFailures ? "exclamationmark.triangle" : "magnifyingglass",
                            surface: .cardCompact,
                            actionTitle: !query.isEmpty ? "清除搜索" : manager.sourceURLs.isEmpty ? "添加来源" : "重新读取",
                            action: !query.isEmpty ? clearSearch : manager.sourceURLs.isEmpty ? addSource : retrySources,
                            actionDisabled: !canOperate,
                            isFailure: query.isEmpty && hasSourceFailures
                        )
                    }
                    ForEach(discovered) { item in
                        MacPluginSidebarRow(
                            item: item, canOperate: canOperate,
                            sourceLabel: discoverySourceLabels[item.id],
                            isSelected: selection == item.id,
                            isSuccessful: recentSuccessIDs.contains(item.id),
                            action: { action(item, $0) }, uninstall: { uninstall(item.id) },
                            login: { login(item.id) }
                        )
                        .tag(item.id)
                    }
                } header: {
                    MacPluginSectionHeading(title: "发现", count: discovered.count)
                }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .scrollBounceBehavior(.always, axes: .vertical)
        .refreshable {
            await refreshSources()
        }
        .background(.background.secondary)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.3), value: installed.map(\.id))
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.3), value: discovered.map(\.id))
        .accessibilityLabel("插件列表")
    }

    private var discoveryEmptyTitle: LocalizedStringKey {
        if !query.isEmpty { return "没有匹配的可安装插件" }
        if hasSourceFailures { return "来源读取失败" }
        return manager.sourceURLs.isEmpty ? "还没有订阅源" : "暂无可安装插件"
    }

    private var discoveryEmptyMessage: LocalizedStringKey {
        if !query.isEmpty { return "请尝试其他名称或清除搜索。" }
        if hasSourceFailures { return "在来源气泡中查看原因并重试。" }
        return manager.sourceURLs.isEmpty ? "添加订阅源后，选择需要安装的插件。" : "当前订阅源中没有可安装的插件。"
    }
}

struct MacPluginSectionHeading: View {
    let title: LocalizedStringKey
    let count: Int
    var updateCount = 0
    var updateAll: (() -> Void)? = nil
    var canOperate = true

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            if let updateAll {
                Button("全部更新 (\(updateCount))", action: updateAll)
                    .buttonStyle(.borderless)
                    .font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
                    .monospacedDigit().disabled(!canOperate)
                    .accessibilityIdentifier("plugins.updateAll")
            } else {
                Text(count, format: .number).monospacedDigit()
            }
        }
        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        .textCase(nil)
        .padding(.leading, MacPluginLayout.sectionHeadingOpticalInset)
        .padding(.trailing, MacPluginLayout.sectionHeadingTrailingInset)
    }
}

struct MacPluginSidebarRow: View {
    @Environment(PluginSourceManager.self) private var manager
    @Environment(PluginAvailabilityService.self) private var availability
    @ObservedObject private var credentials = PlatformCredentialSyncService.shared
    let item: MacManagedPlugin
    let canOperate: Bool
    let sourceLabel: String?
    let isSelected: Bool
    let isSuccessful: Bool
    let action: (UUID?) -> Void
    let uninstall: () -> Void
    let login: () -> Void

    private var phase: PluginManagementRowPhase {
        item.phase(in: manager, isSuccessful: isSuccessful)
    }
    private var version: String { manager.activeVersion(for: item.id) ?? manager.installedVersion(for: item.id) ?? item.remote?.item.version ?? "未知" }
    private var metadata: String {
        var values = [manager.hasUpdate(for: item.id) ? "\(version) → \(manager.latestVersion(for: item.id) ?? version)" : version]
        if manager.isPinned(for: item.id) {
            values.append("已锁定")
        }
        if availability.requiresLogin(for: item.id, remote: item.remote) {
            values.append(credentials.isLoggedIn(pluginId: item.id) ? "已登录" : "需要登录")
        }
        if let sourceLabel { values.append(sourceLabel) }
        return values.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: MacPluginLayout.rowGap) {
            MacPluginIcon(pluginID: item.id, displayName: item.name, remoteIcon: item.remote?.item.icon, size: MacPluginLayout.rowIcon)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.body.weight(.medium)).lineLimit(1)
                Text(metadata).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).contentTransition(.numericText())
                if case .failed(let reason) = phase {
                    MacPluginInstallationFailure(reason: reason)
                }
            }
            Spacer(minLength: 2)
            MacPluginActionButton(
                item: item, phase: phase, large: false, isSelected: isSelected,
                canOperate: canOperate,
                action: action
            )
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .contextMenu {
            MacPluginContextActions(item: item, phase: phase, canOperate: canOperate,
                                    action: { action(nil) }, uninstall: uninstall, login: login)
        }
    }
}

struct MacPluginContextActions: View {
    @Environment(PluginSourceManager.self) private var manager
    @Environment(PluginInstallConsentService.self) private var consent
    @Environment(PluginAvailabilityService.self) private var availability
    @ObservedObject private var credentials = PlatformCredentialSyncService.shared
    let item: MacManagedPlugin
    let phase: PluginManagementRowPhase
    let canOperate: Bool
    let action: () -> Void
    let uninstall: () -> Void
    let login: () -> Void

    var body: some View {
        Group {
            switch phase {
            case .update: Button("更新", action: action).disabled(!canOperate)
            case .failed: Button("重试", action: action).disabled(!canOperate)
            case .install: Button("安装", action: action).disabled(!canOperate)
            case .progress, .queued:
                Button("停止") { manager.cancelInstallation(pluginId: item.id) }
                    .disabled(consent.isPresenting || !manager.isPendingInstallation(for: item.id))
            default: EmptyView()
            }
            if item.installed, availability.requiresLogin(for: item.id, remote: item.remote), !credentials.isLoggedIn(pluginId: item.id) {
                Button("登录账号…", action: login).disabled(!canOperate)
            }
            if let source = item.sourceURL {
                Button("拷贝来源地址") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(source, forType: .string)
                }
            }
            if item.installed {
                Divider()
                Button("卸载", role: .destructive, action: uninstall)
                    .keyboardShortcut(.delete, modifiers: .command).disabled(!canOperate)
            }
        }
    }
}

struct MacPluginInstallationFailure: View {
    let reason: String

    var body: some View {
        let message = SupportDiagnosticSanitizer.text(reason, limit: 512)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        (message.isEmpty ? Text("操作失败，请重试") : Text(message))
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }
}

struct MacPluginFailureCard: View {
    let title: LocalizedStringKey
    let message: String
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.semibold).foregroundStyle(.red)
                Text(SupportDiagnosticSanitizer.text(message)).font(.callout)
                    .foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .padding(MacPluginLayout.cardInset).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: MacPluginLayout.cornerRadius))
    }
}

struct MacPluginIcon: View {
    @Environment(PluginAvailabilityService.self) private var availability
    @Environment(\.displayScale) private var displayScale
    let pluginID: String
    let displayName: String
    let remoteIcon: String?
    let size: CGFloat
    @State private var image: CGImage?
    @State private var isLoading = true
    var body: some View {
        Group {
            if let image {
                let drawSize = PluginManagementMonogramStyle.bitmapDrawSize(
                    pixelWidth: image.width, pixelHeight: image.height,
                    targetSide: size, displayScale: displayScale
                )
                Image(decorative: image, scale: displayScale).resizable()
                    .frame(width: drawSize.width, height: drawSize.height)
                    .clipShape(RoundedRectangle(
                        cornerRadius: min(drawSize.width, drawSize.height) * PluginManagementMonogramStyle.cornerFraction,
                        style: .continuous
                    ))
            } else if isLoading {
                MacPluginLoadingIcon(size: size)
            } else {
                PluginManagementMonogram(pluginID: pluginID, displayName: displayName, size: size)
            }
        }
        .frame(width: size, height: size).accessibilityHidden(true)
        .task(id: [pluginID, String(availability.catalogRevision), remoteIcon ?? "", String(Double(size)), String(Double(displayScale))]) {
            await loadImage()
        }
    }

    private func loadImage() async {
        guard !Task.isCancelled else { return }
        let revision = availability.catalogRevision
        image = nil
        isLoading = true
        let local = await MacPlatformIconProvider.pluginManagementBitmap(
            pluginID: pluginID, targetSide: size, displayScale: displayScale, catalogRevision: revision
        )
        guard !Task.isCancelled else { return }
        if let bitmap = local {
            image = bitmap
            isLoading = false
            return
        }
        guard let remoteIcon, let url = URL(string: remoteIcon), ["http", "https"].contains(url.scheme ?? "") else {
            isLoading = false
            return
        }
        let thumbnail = try? await RemoteAvatarDataLoader.shared.remoteIcon(
            for: url, pixelSize: max(1, Int(ceil(size * displayScale))), revision: revision
        )
        guard !Task.isCancelled else { return }
        image = thumbnail
        isLoading = false
    }
}

private struct MacPluginLoadingIcon: View {
    let size: CGFloat
    var body: some View {
        Image(systemName: "puzzlepiece.extension.fill").font(.system(size: size * 0.46))
            .foregroundStyle(.secondary)
            .frame(width: size, height: size)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: size * 0.22))
    }
}

struct MacPluginEmptyState: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    var systemImage = "puzzlepiece.extension"
    var icon: KubaiIconName? = nil
    var tone: AngelLiveEmptyIconTone? = nil
    var surface: AppEmptySurface = .overlay
    var actionTitle: LocalizedStringKey? = nil
    var action: (() -> Void)? = nil
    var actionDisabled = false
    var isFailure = false
    var body: some View {
        AppEmptyStateView(icon: icon ?? AngelLiveKubaiBadgeIcon.mapSFSymbol(systemImage),
                             tone: tone ?? (isFailure ? .warning : .neutral),
                             surface: surface, title: title, message: message) {
            if let actionTitle, let action {
                let button = Button(actionTitle, action: action).disabled(actionDisabled)
                if isFailure {
                    button.buttonStyle(.borderedProminent).tint(.red)
                } else {
                    button.buttonStyle(.bordered).tint(AppConstants.Colors.accent)
                }
            }
        }
        .padding(surface == .cardCompact ? 0 : MacPluginLayout.columnInset)
    }
}
