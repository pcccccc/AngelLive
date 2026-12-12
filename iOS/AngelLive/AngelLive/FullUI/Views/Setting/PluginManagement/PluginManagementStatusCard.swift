import SwiftUI
import AngelLiveCore
import SharedAssets

struct PluginManagementStatusCard: View {
    let manager: PluginSourceManager
    let installedItems: [ManagedPluginItem]
    let updates: [ManagedPluginItem]
    let scopeSourceURLs: [String]?
    let isPreparing: Bool
    let isInstalling: Bool
    let preparationTitle: String?
    let preparationError: String?
    let lastChecked: Date?
    let canOperate: Bool
    let canStop: Bool
    let update: ([String]) -> Void
    let retryInstall: () -> Void
    let check: () -> Void
    let retryPreparation: () -> Void
    let stop: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    private var installedIDs: [String] { installedItems.map(\.pluginID) }
    private var activeSourceURLs: [String] { scopeSourceURLs ?? manager.sourceURLs }
    private var sourceFailures: [String] { activeSourceURLs.filter { manager.health(for: $0).isFailed } }
    private var hasTaskFailures: Bool {
        preparationError != nil || manager.errorMessage != nil ||
            !manager.installBatch.failedPluginIds.isEmpty || !manager.updateBatch.failedPluginIds.isEmpty
    }
    private var running: Bool { isInstalling || manager.activeInstallationCount > 0 }
    private var isActivatingInstalledPlugins: Bool { isInstalling && manager.activeInstallationCount == 0 }
    var isChecking: Bool { isPreparing || manager.isFetchingIndex || manager.isCheckingUpdates }
    var retryUpdateIDs: [String] {
        guard preparationError == nil, manager.installBatch.failedPluginIds.isEmpty else { return [] }
        return manager.updateBatch.failedPluginIds
    }
    var state: PluginManagementSummaryState {
        .resolve(
            isRunning: running, hasTaskFailures: hasTaskFailures, updateCount: updates.count,
            isChecking: isChecking, hasSourceFailures: !sourceFailures.isEmpty, isVerifiedCurrent: isVerifiedCurrent
        )
    }
    private var isVerifiedCurrent: Bool {
        !installedIDs.isEmpty && !activeSourceURLs.isEmpty &&
            activeSourceURLs.allSatisfy {
                if case .healthy = manager.health(for: $0) { true } else { false }
            } && installedIDs.allSatisfy { manager.latestVersion(for: $0) != nil }
    }
    private var title: LocalizedStringResource {
        switch state {
        case .running where isActivatingInstalledPlugins:
            activationTitle
        case .running:
            manager.updateBatch.isRunning
                ? "正在更新 \(manager.activeBatchCompletedCount)/\(manager.activeBatchTotalCount)"
                : "正在安装 \(manager.activeBatchCompletedCount)/\(manager.activeBatchTotalCount)"
        case .failed:
            if preparationError != nil { "准备安装失败" }
            else if !manager.installBatch.failedPluginIds.isEmpty { "\(manager.installBatch.failedPluginIds.count) 个插件安装失败" }
            else if !manager.updateBatch.failedPluginIds.isEmpty { "\(manager.updateBatch.failedPluginIds.count) 个更新失败" }
            else if manager.errorMessage != nil { "操作未完成" }
            else if !activeSourceURLs.isEmpty && sourceFailures.count == activeSourceURLs.count { "来源未能检查" }
            else { "部分来源未能检查" }
        case .updates(let count): "\(count) 个更新"
        case .checking: "正在检查更新"
        case .current: "全部最新"
        case .unchecked where installedIDs.isEmpty && manager.installBatch.successCount > 0:
            "已安装 \(manager.installBatch.successCount) 个插件"
        case .unchecked: installedIDs.isEmpty ? "还没有安装插件" : "尚未完成检查"
        }
    }
    private var activationTitle: LocalizedStringResource {
        let successes = manager.installBatch.successCount
        guard successes > 0 else { return "正在启用插件…" }
        let total = max(manager.installBatch.pluginIds.count, successes)
        return "正在安装 \(successes)/\(total)"
    }
    private var updateNames: String { updates.map(\.name).joined(separator: "、") }
    private var subtitle: String {
        if case .updates = state { return updateNames }
        if let preparationError { return SupportDiagnosticSanitizer.text(preparationError) }
        if let error = manager.errorMessage { return SupportDiagnosticSanitizer.text(error) }
        if !manager.installBatch.failedPluginIds.isEmpty { return "安装结果：\(manager.installBatch.successCount) 成功 · \(manager.installBatch.failedPluginIds.count) 失败 · \(manager.installBatch.cancelledCount) 取消" }
        if !manager.updateBatch.failedPluginIds.isEmpty { return "旧版本仍可用，可以重试失败项" }
        if state == .failed, !sourceFailures.isEmpty { return "\(sourceFailures.count) 个来源异常，请重试" }
        if isPreparing { return preparationTitle ?? "正在读取插件列表…" }
        if manager.isFetchingIndex || manager.isCheckingUpdates { return "正在读取 \(activeSourceURLs.count) 个来源" }
        if !manager.installBatch.pluginIds.isEmpty { return "安装结果：\(manager.installBatch.successCount) 成功 · \(manager.installBatch.failedPluginIds.count) 失败 · \(manager.installBatch.cancelledCount) 取消" }
        if !manager.updateBatch.pluginIds.isEmpty { return "已更新 \(manager.updateBatch.successCount) 个 · 取消 \(manager.updateBatch.outcomes.values.filter { $0 == .cancelled }.count) 个" }
        if installedIDs.isEmpty { return "从下面的发现里选择你需要的插件" }
        if let lastChecked { return "上次检查：\(lastChecked.formatted(date: .omitted, time: .shortened))" }
        return activeSourceURLs.isEmpty ? "添加来源以获取更新" : "已安装 \(installedIDs.count) 个插件"
    }

    var body: some View {
        Group {
            if running {
                runningSummary
            } else {
                idleSummary
            }
        }
        .padding(.horizontal, PluginManagementLayout.contentInset).padding(.vertical, PluginManagementLayout.summaryVerticalInset)
        .background(PluginManagementLayout.cardBackground, in: RoundedRectangle(cornerRadius: PluginManagementLayout.cardRadius, style: .continuous))
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.4), value: state)
    }

    private var summaryLayout: AnyLayout {
        if typeSize.isAccessibilitySize {
            AnyLayout(VStackLayout(alignment: .leading, spacing: PluginManagementLayout.iconTextSpacing))
        } else {
            AnyLayout(HStackLayout(alignment: .center, spacing: PluginManagementLayout.iconTextSpacing))
        }
    }

    private var summarySymbol: some View {
        let state = state
        let style: (name: KubaiIconName, palette: AngelLiveSettingIconPalette)
        switch state {
        case .failed: style = (.triangleAlert, .coralRed)
        case .current: style = (.circleCheck, .messageGreen)
        case .checking, .running: style = (.cloudSync, .skyCyan)
        case .updates, .unchecked: style = (.cloudDown, .brandCoral)
        }
        return FullUISettingRowKubaiIcon(style.name, palette: style.palette, size: 30, frameWidth: 34,
                                         isActive: (running || state == .checking) && !reduceMotion)
            .contentTransition(.opacity)
            .transition(.opacity)
    }

    private var runningSummary: some View {
        let batch = manager.installBatch
        let progress = isActivatingInstalledPlugins && !batch.pluginIds.isEmpty
            ? Double(batch.outcomes.count) / Double(batch.pluginIds.count)
            : manager.activeBatchProgressFraction
        let stage = isActivatingInstalledPlugins ? Text("正在启用已安装插件…") : Text(manager.activeBatchStageDescription)
        let progressLabel: LocalizedStringKey = manager.updateBatch.isRunning ? "整体更新进度" : "整体安装进度"
        return summaryLayout {
            summarySymbol
            VStack(alignment: .leading, spacing: 6) {
                heading
                stage
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                ProgressView(value: progress, total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(PluginManagementLayout.primaryAction)
                    .accessibilityLabel(Text(progressLabel))
                    .accessibilityValue(Text(progress, format: .percent.precision(.fractionLength(0))))
            }.frame(maxWidth: .infinity, alignment: .leading)
            PluginSummaryButton(title: "全部停止", color: .secondary, isSecondary: true, action: stop)
                .disabled(!canStop)
        }
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.4), value: manager.activeBatchCompletedCount)
    }

    private var heading: some View {
        Text(title).font(.headline).monospacedDigit().contentTransition(.numericText())
    }

    private var updatesSubtitle: some View {
        let failureCount = sourceFailures.count
        return VStack(alignment: .leading, spacing: PluginManagementLayout.textSpacing) {
            Text(updateNames)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(typeSize.isAccessibilitySize ? nil : (failureCount == 0 ? 2 : 1))
                .fixedSize(horizontal: false, vertical: true)
            if failureCount > 0 {
                HStack(spacing: 4) {
                    KubaiLineIcon(.triangleAlert, progress: 0, size: 13, strokeWidth: 2.1, color: .orange)
                        .accessibilityHidden(true)
                    Text("\(failureCount) 个来源未能检查")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.4), value: failureCount)
    }

    private var idleSummary: some View {
        summaryLayout {
            if case .updates = state {
                HStack(spacing: -12) {
                    ForEach(Array(updates.prefix(3))) { item in
                        PluginManagementIcon(pluginID: item.pluginID, displayName: item.name,
                                             remoteIcon: manager.latestRemoteItemsByPluginId[item.pluginID]?.icon, size: 36)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(uiColor: .secondarySystemGroupedBackground), lineWidth: 2.5))
                    }
                }.accessibilityHidden(true).transition(.opacity)
            } else {
                summarySymbol
            }
            VStack(alignment: .leading, spacing: PluginManagementLayout.textSpacing) {
                heading
                if case .updates = state {
                    updatesSubtitle
                } else {
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true).monospacedDigit()
                        .contentTransition(.opacity)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            PluginSummaryAction(state: state, manager: manager,
                                updateIDs: updates.map(\.pluginID), preparationFailed: preparationError != nil,
                                retryUpdateIDs: retryUpdateIDs, canOperate: canOperate,
                                update: update, retryInstall: retryInstall, check: check,
                                retryPreparation: retryPreparation)
        }.animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.4), value: subtitle)
    }
}

private struct PluginSummaryAction: View {
    let state: PluginManagementSummaryState
    let manager: PluginSourceManager
    let updateIDs: [String]
    let preparationFailed: Bool
    let retryUpdateIDs: [String]
    let canOperate: Bool
    let update: ([String]) -> Void
    let retryInstall: () -> Void
    let check: () -> Void
    let retryPreparation: () -> Void
    var body: some View {
        VStack {
            switch state {
            case .running: EmptyView()
            case .failed:
                PluginSummaryButton(title: "重试", color: .red) {
                    if preparationFailed { retryPreparation() }
                    else if !manager.installBatch.failedPluginIds.isEmpty { retryInstall() }
                    else if !retryUpdateIDs.isEmpty { update(retryUpdateIDs) }
                    else { check() }
                }.disabled(!canOperate)
            case .updates:
                PluginSummaryButton(title: "全部更新", color: PluginManagementLayout.primaryAction) { update(updateIDs) }
                    .disabled(!canOperate)
                    .accessibilityIdentifier("plugins.updateAll")
                    .accessibilityLabel("全部更新，共 \(updateIDs.count) 个插件")
            case .checking: ProgressView().accessibilityLabel("正在检查更新")
            case .unchecked:
                if !manager.sourceURLs.isEmpty {
                    PluginSummaryButton(title: "检查", color: PluginManagementLayout.primaryAction, action: check)
                        .disabled(!canOperate)
                }
            case .current: EmptyView()
            }
        }.frame(minHeight: PluginManagementLayout.minimumTarget)
    }
}

private struct PluginSummaryButton: View {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: LocalizedStringKey
    let color: Color
    var isSecondary = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: false)
                .foregroundStyle(isSecondary ? PluginManagementLayout.primaryText : .white)
                .padding(.horizontal, PluginManagementLayout.contentInset)
                .padding(.vertical, 6)
                .background(isSecondary ? Color(uiColor: .tertiarySystemFill) : color, in: Capsule())
                .frame(minHeight: PluginManagementLayout.minimumTarget)
                .contentShape(Rectangle())
        }.buttonStyle(PluginPressButtonStyle()).opacity(isEnabled ? 1 : 0.45)
    }
}

struct PluginInstallationScopeNotice: View {
    @Environment(PluginSourceManager.self) private var manager
    let sourceURLs: [String]
    let showAll: () -> Void
    let retry: (String) -> Void
    var body: some View {
        Section {
            ForEach(sourceURLs, id: \.self) { url in
                VStack(alignment: .leading, spacing: 6) {
                    Text(pluginSourceHost(url)).font(.subheadline.weight(.semibold))
                    PluginSourceHealthLabel(health: manager.health(for: url))
                    if case .failed(let reason) = manager.health(for: url) {
                        Text(SupportDiagnosticSanitizer.text(reason)).font(.footnote).foregroundStyle(.secondary)
                        Button("重试") { retry(url) }.disabled(manager.isManagementBusy)
                    }
                }
            }
            Button("查看所有来源的插件", action: showAll).disabled(manager.isManagementBusy)
        } header: {
            VStack(alignment: .leading, spacing: 0) {
                PluginManagementSectionGap()
                Text("本次安装来源")
            }
        }
    }
}
