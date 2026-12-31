import SwiftUI
import AngelLiveCore
import SharedAssets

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
