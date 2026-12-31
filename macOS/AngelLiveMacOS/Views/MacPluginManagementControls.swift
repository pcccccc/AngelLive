import AppKit
import SharedAssets
import SwiftUI
import AngelLiveCore

struct MacPluginManagementHeader: View {
    @Environment(\.layoutDirection) private var layoutDirection
    @Binding var searchText: String
    let searchFocusRequest: Int
    @Binding var showSources: Bool
    @Binding var showAddSource: Bool
    let canOperate: Bool
    let state: PluginManagementSummaryState
    let sourceFailureCount: Int
    let lastChecked: Date?
    let preparationError: String?
    let installedIDs: [String]
    let retryUpdateIDs: [String]
    let update: () -> Void
    let retry: ([String]) -> Void
    let check: () -> Void
    let stop: () -> Void
    let reloadCatalog: () async -> Void
    let commitPending: () async -> Bool

    var body: some View {
        MacPluginHeaderLayout(layoutDirection: layoutDirection) {
            Text("插件").font(.headline).fixedSize()
            MacPluginActivity(
                state: state, installedIDs: installedIDs, lastChecked: lastChecked,
                preparationError: preparationError, sourceFailureCount: sourceFailureCount,
                canOperate: canOperate, retryUpdateIDs: retryUpdateIDs,
                update: update, retry: retry, check: check, stop: stop
            )
            HStack(spacing: MacPluginLayout.headerGap) {
                MacPluginSearchField(text: $searchText, focusRequest: searchFocusRequest)
                    .frame(width: MacPluginLayout.searchWidth)
                Button {
                    showAddSource = false
                    showSources.toggle()
                } label: {
                    Image(systemName: "link").frame(width: 24, height: MacPluginLayout.toolbarControlHeight)
                        .overlay(alignment: .topTrailing) {
                            if sourceFailureCount > 0 {
                                Circle().fill(.orange).frame(width: 6, height: 6)
                                    .accessibilityHidden(true)
                            }
                        }
                }
                .buttonStyle(.borderless)
                .help(sourceFailureCount > 0 ? "来源（\(sourceFailureCount) 个异常）" : "来源")
                .accessibilityLabel("来源")
                .disabled(!canOperate)
                .popover(isPresented: $showSources, arrowEdge: .bottom) {
                    MacPluginSourcesView(reloadCatalog: reloadCatalog, commitPending: commitPending)
                        .frame(width: 360)
                        .onExitCommand { showSources = false }
                }
                Button {
                    showSources = false
                    showAddSource.toggle()
                } label: {
                    Image(systemName: "plus").frame(width: 24, height: MacPluginLayout.toolbarControlHeight)
                }
                .buttonStyle(.borderless).help("添加来源").accessibilityLabel("添加来源")
                .disabled(!canOperate)
                .popover(isPresented: $showAddSource, arrowEdge: .bottom) {
                    MacPluginAddSourceView()
                }
            }
            .fixedSize()
        }
        .padding(.vertical, MacPluginLayout.headerVerticalInset)
    }
}

private struct MacPluginHeaderLayout: Layout {
    let layoutDirection: LayoutDirection

    // The three children are the title, centered activity, and trailing controls.
    // Reserve the wider edge on both sides so unequal controls cannot shift the activity.
    private func edgeReservation(subviews: Subviews) -> CGFloat {
        max(MacPluginLayout.pageInset + subviews[0].sizeThatFits(.unspecified).width,
            MacPluginLayout.headerTrailingInset + subviews[2].sizeThatFits(.unspecified).width)
            + MacPluginLayout.headerGap
    }

    private func activityWidth(in width: CGFloat, subviews: Subviews) -> CGFloat {
        min(MacPluginLayout.activityMaximumWidth, max(0, width - 2 * edgeReservation(subviews: subviews)))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let idealWidth = 2 * edgeReservation(subviews: subviews) + MacPluginLayout.activityMaximumWidth
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? idealWidth
        let activitySize = subviews[1].sizeThatFits(
            ProposedViewSize(width: activityWidth(in: width, subviews: subviews), height: nil)
        )
        let height = max(activitySize.height,
                         subviews[0].sizeThatFits(.unspecified).height,
                         subviews[2].sizeThatFits(.unspecified).height)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let titleSize = subviews[0].sizeThatFits(.unspecified)
        let controlsSize = subviews[2].sizeThatFits(.unspecified)
        let isRightToLeft = layoutDirection == .rightToLeft
        let titleX = isRightToLeft
            ? bounds.maxX - MacPluginLayout.pageInset - titleSize.width / 2
            : bounds.minX + MacPluginLayout.pageInset + titleSize.width / 2
        let controlsX = isRightToLeft
            ? bounds.minX + MacPluginLayout.headerTrailingInset + controlsSize.width / 2
            : bounds.maxX - MacPluginLayout.headerTrailingInset - controlsSize.width / 2

        subviews[0].place(at: CGPoint(x: titleX, y: bounds.midY), anchor: .center, proposal: .unspecified)
        subviews[1].place(
            at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
            proposal: ProposedViewSize(width: activityWidth(in: bounds.width, subviews: subviews), height: nil)
        )
        subviews[2].place(at: CGPoint(x: controlsX, y: bounds.midY), anchor: .center, proposal: .unspecified)
    }
}

struct MacPluginActivity: View {
    @Environment(PluginSourceManager.self) private var manager
    let state: PluginManagementSummaryState
    let installedIDs: [String]
    let lastChecked: Date?
    let preparationError: String?
    let sourceFailureCount: Int
    let canOperate: Bool
    let retryUpdateIDs: [String]
    let update: () -> Void
    let retry: ([String]) -> Void
    let check: () -> Void
    let stop: () -> Void

    private var title: LocalizedStringResource {
        switch state {
        case .running:
            manager.updateBatch.isRunning ? "正在更新 \(manager.activeInstallationCount) 个插件" :
                "正在安装 \(manager.activeInstallationCount) 个插件"
        case .failed:
            if preparationError != nil { "准备安装失败" }
            else if !manager.installBatch.failedPluginIds.isEmpty { "\(manager.installBatch.failedPluginIds.count) 个安装失败" }
            else if !manager.updateBatch.failedPluginIds.isEmpty { "\(manager.updateBatch.failedPluginIds.count) 个更新失败" }
            else if manager.errorMessage != nil { "操作未完成" }
            else if !manager.sourceURLs.isEmpty && sourceFailureCount == manager.sourceURLs.count { "来源未能检查" }
            else { "部分来源未能检查" }
        case .updates(let count): "\(count) 个更新"
        case .checking: "正在检查更新"
        case .current: "全部最新"
        case .unchecked:
            if installedIDs.isEmpty { "还没有安装插件" }
            else if manager.sourceURLs.isEmpty { "未添加订阅源" }
            else { "尚未完成检查" }
        }
    }
    private var subtitle: String {
        if case .updates = state, sourceFailureCount > 0 {
            return "\(sourceFailureCount) 个来源未能检查"
        }
        let cancelled = manager.installBatch.cancelledCount
        if !manager.installBatch.isRunning, state != .running, state != .failed, cancelled > 0 {
            return "\(cancelled) 个安装已取消"
        }
        return switch state {
        case .current: lastChecked.map { $0.formatted(date: .omitted, time: .shortened) } ?? ""
        case .checking: "\(manager.sourceURLs.count) 个来源"
        case .failed:
            if preparationError == nil, manager.errorMessage == nil,
               manager.installBatch.failedPluginIds.isEmpty, manager.updateBatch.failedPluginIds.isEmpty,
               sourceFailureCount > 0 {
                "\(sourceFailureCount) 个来源异常，可以重试"
            } else {
                SupportDiagnosticSanitizer.text(preparationError ?? manager.errorMessage ?? "可以重试")
            }
        default: ""
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            if state != .running {
                Group {
                    if state == .checking {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: state == .failed ? "exclamationmark.triangle" :
                                state == .current ? "checkmark.circle" : "arrow.down.circle")
                            .foregroundStyle(state == .failed ? Color.red : state == .current ? Color.green : Color.accentColor)
                    }
                }
                .frame(width: 16)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title).font(.callout).lineLimit(1).monospacedDigit().layoutPriority(1)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).monospacedDigit()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                switch state {
                case .running: Button("全部停止", action: stop)
                case .failed:
                    Button("重试") { retry(retryUpdateIDs) }
                        .foregroundStyle(.red).disabled(!canOperate)
                case .updates:
                    Button("全部更新", action: update)
                        .disabled(!canOperate).accessibilityIdentifier("plugins.updateAll")
                case .checking: EmptyView()
                default: Button("检查更新", action: check).disabled(manager.sourceURLs.isEmpty || !canOperate)
                }
            }
            .buttonStyle(.borderless).font(.callout)
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 10)
        .frame(height: MacPluginLayout.toolbarControlHeight)
        .background(state == .failed ? Color.red.opacity(0.1) : Color.primary.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: MacPluginLayout.cornerRadius))
        .contentTransition(.numericText())
        .help(SupportDiagnosticSanitizer.text(subtitle))
        .modifier(MacPluginConsentPopover(buttonID: nil))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("plugins.activity")
    }
}

struct MacPluginActionButton: View {
    @Environment(PluginSourceManager.self) private var manager
    @Environment(PluginInstallConsentService.self) private var consent
    @Environment(\.macPluginConsentOrigin) private var consentOrigin
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: MacManagedPlugin
    let phase: PluginManagementRowPhase
    let large: Bool
    let isSelected: Bool
    let canOperate: Bool
    let action: (UUID) -> Void
    @State private var buttonID = UUID()
    @State private var isHovered = false

    private var title: LocalizedStringResource {
        switch phase {
        case .install: "安装"
        case .update: large ? "更新到 \(manager.latestVersion(for: item.id) ?? "")" : "更新"
        case .failed: "重试"
        case .queued: "取消排队"
        case .progress: pending ? "停止" : "正在处理"
        case .success, .idle: "已安装"
        }
    }

    private var progress: PluginInstallationProgress? { manager.installationProgress(for: item.id) }
    private var busy: Bool { phase == .queued || phase == .progress }
    private var pending: Bool { manager.isPendingInstallation(for: item.id) }
    private var isEnabled: Bool { busy ? pending && !consent.isPresenting : canOperate && phase != .success }
    private var progressDescription: Text {
        if phase == .queued { return Text("等待中") }
        switch progress {
        case .downloading(let fraction):
            if let fraction { return Text("已下载 \(fraction, format: .percent.precision(.fractionLength(0)))") }
            return Text("正在下载")
        case .verifyingAndExtracting: return Text("正在校验和解压")
        case .activating: return Text("正在激活")
        case nil: return busy ? Text("正在准备") : Text("")
        }
    }

    var body: some View {
        if phase != .idle {
            button
                .onScrollVisibilityChange(threshold: 0.01) { visible in
                    if !visible { clearConsentOrigin() }
                }
                .onDisappear(perform: clearConsentOrigin)
        }
    }

    private var button: some View {
        let shape = RoundedRectangle(cornerRadius: large ? 7 : 11)
        return Button {
            if busy {
                manager.cancelInstallation(pluginId: item.id)
            } else {
                action(buttonID)
            }
        } label: {
            Group {
                if busy {
                    MacPluginInstallationRing(
                        fraction: phase == .queued ? 0 : progress?.fractionCompleted,
                        showsStop: pending
                    )
                    .frame(width: large ? 22 : 18, height: large ? 22 : 18)
                } else {
                    Text(title).lineLimit(1)
                        .padding(.horizontal, large ? 14 : 10)
                }
            }
            .font(.callout.weight(.semibold))
            .frame(minWidth: large ? 132 : 48, minHeight: large ? 28 : 22)
            .foregroundStyle(buttonForeground)
            .background(buttonBackground, in: shape)
            .overlay {
                shape.strokeBorder(Color(nsColor: .controlTextColor).opacity(isSelected && isPill ? 0.6 : 0))
            }
            .overlay {
                shape.fill(Color.primary.opacity(isHovered && isEnabled ? 0.08 : 0))
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .contentShape(.focusEffect, shape)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { isHovered = $0 }
        .modifier(MacPluginConsentPopover(buttonID: buttonID))
        .help(Text(title))
        .accessibilityLabel(Text("\(String(localized: title)) \(item.name)"))
        .accessibilityValue(progressDescription)
        .accessibilityIdentifier("plugins.action.\(item.name)")
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: phase)
    }

    private func clearConsentOrigin() {
        if consentOrigin?.wrappedValue?.buttonID == buttonID { consentOrigin?.wrappedValue = nil }
    }

    private var buttonBackground: Color {
        if isSelected && isPill { return Color(nsColor: .controlBackgroundColor) }
        if isPill { return large ? (isFailed ? .red : .accentColor) : (isFailed ? .red.opacity(0.1) : .accentColor.opacity(0.12)) }
        if busy { return .primary.opacity(0.07) }
        return .clear
    }

    private var buttonForeground: Color {
        if isSelected { return Color(nsColor: .controlTextColor) }
        if phase == .success { return .secondary }
        return large && isPill ? .white : isFailed ? .red : .accentColor
    }

    private var isFailed: Bool { if case .failed = phase { true } else { false } }
    private var isPill: Bool {
        switch phase { case .install, .update, .failed: true; default: false }
    }
}

private struct MacPluginInstallationRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let fraction: Double?
    let showsStop: Bool

    var body: some View {
        ZStack {
            Circle().strokeBorder(lineWidth: 2).opacity(0.18)
            if let fraction {
                arc(fraction).rotationEffect(.degrees(-90))
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
                    let rotation = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360
                    arc(0.72).rotationEffect(.degrees(reduceMotion ? -90 : rotation))
                }
            }
            if showsStop {
                Image(systemName: "stop.fill").font(.system(size: 7))
            }
        }
        .accessibilityHidden(true)
    }

    private func arc(_ fraction: Double) -> some View {
        Circle().inset(by: 1).trim(from: 0, to: CGFloat(fraction))
            .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }
}

private struct MacPluginConsentPopover: ViewModifier {
    @Environment(PluginInstallConsentService.self) private var consent
    @Environment(\.macPluginConsentHost) private var hostID
    @Environment(\.macPluginConsentOrigin) private var consentOrigin
    let buttonID: UUID?

    private var presentsConsent: Bool {
        guard let hostID, consent.isPresenting(for: hostID) else { return false }
        let origin = consentOrigin?.wrappedValue
        let activeButton = origin?.matches(consent.pendingReason) == true ? origin?.buttonID : nil
        return activeButton == buttonID
    }

    func body(content: Content) -> some View {
        let reason = consent.pendingReason
        let isPresenter = presentsConsent
        func presentsRequest() -> Bool {
            isPresenter && presentsConsent && reason != nil && consent.pendingReason == reason
        }
        return content.popover(isPresented: Binding(
            get: presentsRequest,
            set: { if !$0, presentsRequest() { consent.resolve(false) } }
        ), arrowEdge: .bottom) {
            MacPluginConsentPanel { approved in
                if presentsRequest() { consent.resolve(approved) }
            }
        }
    }
}

private struct MacPluginConsentPanel: View {
    @Environment(PluginInstallConsentService.self) private var consent
    let resolve: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(consent.alertTitle).font(.headline)
            ViewThatFits(in: .vertical) {
                message
                ScrollView { message }
            }
            .frame(maxHeight: 360, alignment: .topLeading)
            HStack {
                Spacer()
                Button("取消安装") { resolve(false) }
                    .keyboardShortcut(.cancelAction)
                Button(consent.continueButtonTitle) { resolve(true) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .controlSize(.regular)
        .padding(16).frame(width: 320)
        .onExitCommand { resolve(false) }
    }

    private var message: some View {
        Text(consent.alertMessage).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MacPluginManagementFooter: View {
    let pendingName: String?
    let deadline: Date?
    let closeDisabled: Bool
    let undo: () -> Void
    let close: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            if let pendingName, let deadline {
                Text("已卸载 \(pendingName)").lineLimit(1)
                Button(action: undo) {
                    HStack(spacing: 6) {
                        TimelineView(.periodic(from: .now, by: 0.1)) { context in
                            ProgressView(value: max(0, deadline.timeIntervalSince(context.date)), total: 5)
                                .progressViewStyle(.circular).controlSize(.mini).frame(width: 16, height: 16)
                        }
                        Text("撤销 ⌘Z")
                    }
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("plugins.undoUninstall")
            } else {
                ViewThatFits(in: .horizontal) {
                    Text("⇧⌘U 全部更新    ⇧⌘R 检查更新    ⌘⌫ 卸载    ⌘Z 撤销")
                    Text("右键查看插件操作")
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Button("完成", action: close).buttonStyle(.borderedProminent).disabled(closeDisabled)
        }
        .padding(.leading, MacPluginLayout.pageInset).padding(.trailing, 20)
        .padding(.top, 12).padding(.bottom, 20)
        .accessibilityElement(children: .contain)
    }
}

struct MacPluginSearchField: NSViewRepresentable {
    @Binding var text: String
    let focusRequest: Int
    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }
    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "搜索插件"
        field.sendsWholeSearchString = false
        field.sendsSearchStringImmediately = true
        field.target = context.coordinator
        field.action = #selector(Coordinator.searchChanged(_:))
        field.setAccessibilityLabel("搜索插件")
        return field
    }
    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
        if context.coordinator.lastFocusRequest != focusRequest, let window = field.window {
            context.coordinator.lastFocusRequest = focusRequest
            window.makeFirstResponder(field)
        }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSearchField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 160, height: nsView.intrinsicContentSize.height)
    }
    @MainActor final class Coordinator: NSObject {
        var text: Binding<String>
        var lastFocusRequest = 0
        init(text: Binding<String>) { self.text = text }
        @objc func searchChanged(_ field: NSSearchField) { text.wrappedValue = field.stringValue }
    }
}
