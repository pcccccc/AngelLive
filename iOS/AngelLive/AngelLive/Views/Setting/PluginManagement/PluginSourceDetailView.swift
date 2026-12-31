import SwiftUI
import SharedAssets
import AngelLiveCore
import Observation

struct PluginSourceDetailView: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PluginSourceManager.self) private var manager
    @Environment(PluginAvailabilityService.self) private var availability
    @Environment(\.dismiss) private var dismiss
    let sourceURL: String
    @State private var refreshing = false
    @State private var confirmingRemoval = false
    @State private var refreshTask: Task<Void, Never>?
    @State private var removalOperation = PluginSourceRemovalOperation()
    @State private var warningFeedbackTrigger = 0
    @State private var successFeedbackTrigger = 0
    @State private var errorFeedbackTrigger = 0

    private var expandAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.26, extraBounce: 0)
    }
    private var cancelAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.22, extraBounce: 0)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PluginManagementLayout.sectionSpacing) {
                VStack(alignment: .leading, spacing: 0) {
                    PluginSourceRow(sourceURL: sourceURL, health: manager.health(for: sourceURL))
                        .padding(.horizontal, PluginManagementLayout.contentInset)
                        .padding(.vertical, PluginManagementLayout.itemSpacing)

                    detailDivider

                    Text(sourceURL)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, PluginManagementLayout.contentInset)
                        .padding(.vertical, 12)

                    if case .failed(let reason) = manager.health(for: sourceURL) {
                        detailDivider
                        IOSPluginSourceErrorCard(title: "来源异常", message: reason)
                            .padding(.horizontal, PluginManagementLayout.contentInset)
                            .padding(.vertical, 12)
                    }

                    detailDivider

                    Button { refresh() } label: {
                        HStack {
                            Label(refreshing ? "正在刷新…" : "刷新来源", systemImage: "arrow.clockwise")
                                .foregroundStyle(PluginManagementLayout.primaryAction)
                            Spacer()
                            if refreshing { ProgressView() }
                        }
                        .padding(.horizontal, PluginManagementLayout.contentInset)
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PluginSourceGroupedRowButtonStyle())
                    .disabled(manager.isManagementBusy || refreshing || removalOperation.isRemoving)
                }
                .background(PluginManagementLayout.cardBackground)
                .clipShape(.rect(cornerRadius: PluginSourceCardMetrics.cardCornerRadius, style: .continuous))

                VStack(alignment: .leading, spacing: 0) {
                    if !confirmingRemoval {
                        Button(role: .destructive) {
                            manager.errorMessage = nil
                            warningFeedbackTrigger += 1
                            withAnimation(expandAnimation) {
                                confirmingRemoval = true
                            }
                        } label: {
                            Text("删除来源")
                                .font(.body)
                                .foregroundStyle(.red)
                                .padding(.horizontal, PluginManagementLayout.contentInset)
                                .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PluginSourceGroupedRowButtonStyle())
                        .disabled(manager.isManagementBusy || refreshing || removalOperation.isRemoving)
                    }

                    AccordionRevealLayout(progress: confirmingRemoval ? 1 : 0) {
                        PluginSourceRemovalPanel(
                            headerPrompt: "确认删除此插件来源？",
                            showsTopDivider: false,
                            isActive: confirmingRemoval,
                            isRemoving: removalOperation.isRemoving,
                            errorMessage: confirmingRemoval ? manager.errorMessage : nil,
                            onCancel: {
                                manager.errorMessage = nil
                                withAnimation(cancelAnimation) {
                                    confirmingRemoval = false
                                }
                            },
                            onConfirmDelete: { removeExclusivePlugins in
                                removalOperation.remove(
                                    sourceURL,
                                    includesPlugins: removeExclusivePlugins,
                                    manager: manager,
                                    availability: availability,
                                    onError: {
                                        errorFeedbackTrigger += 1
                                    },
                                    finished: {
                                        successFeedbackTrigger += 1
                                        dismiss()
                                    }
                                )
                            }
                        )
                        .padding(.top, 14)
                    }
                    .clipped()
                    .opacity(confirmingRemoval ? 1 : 0)
                    .allowsHitTesting(confirmingRemoval)
                    .accessibilityHidden(!confirmingRemoval)
                }
                .background(PluginManagementLayout.cardBackground)
                .clipShape(.rect(cornerRadius: PluginSourceCardMetrics.cardCornerRadius, style: .continuous))

                if let error = manager.errorMessage, !confirmingRemoval {
                    IOSPluginSourceErrorCard(title: "操作未完成", message: error)
                        .padding(.horizontal, PluginManagementLayout.contentInset)
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(PluginManagementLayout.cardBackground)
                        .clipShape(.rect(cornerRadius: PluginSourceCardMetrics.cardCornerRadius, style: .continuous))
                }
            }
            .padding(.horizontal, PluginManagementLayout.pageInset)
            .padding(.top, PluginManagementLayout.itemSpacing)
            .padding(.bottom, 24)
        }
        .background(PluginManagementLayout.pageBackground.ignoresSafeArea())
        .navigationTitle("来源详情")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.warning, trigger: warningFeedbackTrigger)
        .sensoryFeedback(.success, trigger: successFeedbackTrigger)
        .sensoryFeedback(.error, trigger: errorFeedbackTrigger)
        .onDisappear {
            refreshTask?.cancel()
            refreshTask = nil
            removalOperation.cancel()
        }
    }

    private var detailDivider: some View {
        Rectangle()
            .fill(Color(uiColor: .separator).opacity(0.65))
            .frame(height: 1 / max(displayScale, 1))
            .padding(.leading, PluginManagementLayout.contentInset)
    }

    private func refresh() {
        guard !manager.isManagementBusy, !refreshing, !removalOperation.isRemoving else { return }
        refreshing = true
        refreshTask = Task {
            defer { refreshing = false }
            guard await manager.commitPendingUninstallAsync(), !Task.isCancelled,
                  !manager.isManagementBusy, manager.sourceURLs.contains(sourceURL) else { return }
            _ = await manager.refreshSource(sourceURL)
            guard !Task.isCancelled else { return }
            await manager.refreshCatalogFromLoadedSources()
        }
    }
}

struct PluginSourceRow: View {
    let sourceURL: String
    let health: PluginSourceHealth
    @State private var retainedHealth: PluginSourceHealth?

    private var effectiveHealth: PluginSourceHealth {
        if case .unknown = health, let retainedHealth {
            return retainedHealth
        }
        return health
    }

    var body: some View {
        HStack(spacing: PluginManagementLayout.iconTextSpacing) {
            PluginManagementToolIcon(icon: .link, palette: .royalBlue)
            VStack(alignment: .leading, spacing: 4) {
                Text(pluginSourceHost(sourceURL))
                    .font(.body)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(sourceURL)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                PluginSourceHealthLabel(health: effectiveHealth)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .onAppear {
            if case .unknown = health {} else {
                retainedHealth = health
            }
        }
        .onChange(of: health) { _, newValue in
            if case .unknown = newValue {} else {
                retainedHealth = newValue
            }
        }
    }
}

@MainActor
@Observable
final class PluginSourceRemovalOperation {
    private(set) var isRemoving = false
    @ObservationIgnored private var task: Task<Void, Never>?

    func remove(
        _ url: String,
        includesPlugins: Bool,
        manager: PluginSourceManager,
        availability: PluginAvailabilityService,
        onError: @escaping @MainActor @Sendable () -> Void = {},
        finished: @escaping @MainActor @Sendable () -> Void
    ) {
        guard !isRemoving, !manager.isManagementBusy else { return }
        isRemoving = true
        task = Task {
            defer { isRemoving = false; task = nil }
            guard await manager.commitPendingUninstallAsync() else {
                onError()
                return
            }
            guard !manager.isManagementBusy, manager.sourceURLs.contains(url) else { return }
            manager.errorMessage = nil
            if includesPlugins {
                await manager.removeSourceAndAssociatedPlugins(url)
            } else {
                manager.removeSource(url)
            }
            // Removal is already persisted; reconcile availability even if the page closes.
            await availability.refresh()
            guard !Task.isCancelled else { return }
            let removalError = manager.errorMessage
            let hasUncheckedRemainingSources = manager.sourceURLs.contains {
                if case .unknown = manager.health(for: $0) { return true }
                return false
            }
            if hasUncheckedRemainingSources {
                await manager.fetchAllSourceIndexes()
            } else {
                await manager.refreshCatalogFromLoadedSources()
            }
            if let removalError { manager.errorMessage = removalError }
            guard !Task.isCancelled else { return }
            if manager.errorMessage == nil, !manager.sourceURLs.contains(url) {
                finished()
            } else if manager.errorMessage != nil {
                onError()
            }
        }
    }

    func cancel() {
        guard !isRemoving else { return }
        task?.cancel()
    }
}

enum PluginSourceCardMetrics {
    static let cardCornerRadius: CGFloat = 20
    static let toolIconFrameWidth: CGFloat = 28
    static let rowSeparatorLeading: CGFloat =
        PluginManagementLayout.contentInset + toolIconFrameWidth + PluginManagementLayout.iconTextSpacing
}

/// Top-anchored accordion layout that clips from the bottom without reflowing or center-shifting subviews.
struct AccordionRevealLayout: Layout, Animatable {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let clamped = min(max(progress, 0), 1)
        guard clamped > 0.001 else {
            return CGSize(width: proposal.width ?? 0, height: 0)
        }
        let natural = subview.sizeThatFits(
            ProposedViewSize(width: proposal.width, height: nil)
        )
        return CGSize(width: natural.width, height: natural.height * clamped)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard let subview = subviews.first else { return }
        let natural = subview.sizeThatFits(
            ProposedViewSize(width: bounds.width, height: nil)
        )
        subview.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: natural.height)
        )
    }
}

struct PluginSourceGroupedRowButtonStyle: ButtonStyle {
    var isInteractive: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                isInteractive && configuration.isPressed
                    ? Color(uiColor: .quaternarySystemFill)
                    : Color.clear
            )
    }
}

struct PluginSourceRemovalPanel: View {
    var headerPrompt: LocalizedStringKey? = nil
    var showsTopDivider: Bool = true
    let isActive: Bool
    let isRemoving: Bool
    let errorMessage: String?
    let onCancel: () -> Void
    let onConfirmDelete: (_ removeExclusivePlugins: Bool) -> Void

    @State private var removePlugins = false
    @Environment(PluginSourceManager.self) private var manager
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var controlsDisabled: Bool {
        isRemoving || manager.isManagementBusy
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if showsTopDivider {
                Rectangle()
                    .fill(Color(uiColor: .separator).opacity(0.65))
                    .frame(height: 1 / max(displayScale, 1))
            }

            if let headerPrompt {
                Text(headerPrompt)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
            }

            Toggle(isOn: $removePlugins) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("同时卸载仅由此来源提供的插件")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Text("其他来源也提供的同名插件会保留")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(nil)
            .disabled(controlsDisabled)

            actionButtons

            if let errorMessage {
                IOSPluginSourceErrorCard(title: "删除未完成", message: errorMessage)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, PluginManagementLayout.contentInset)
        .padding(.bottom, 14)
        .onChange(of: isActive) { _, active in
            if active {
                removePlugins = false
            }
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 12) {
                deleteButton
                cancelButton
            }
        } else {
            HStack(spacing: 12) {
                cancelButton
                deleteButton
            }
        }
    }

    private var cancelButton: some View {
        Button("取消", role: .cancel, action: onCancel)
            .buttonStyle(AppCTAButtonStyle(.secondaryNeutral, size: .sheet))
            .disabled(controlsDisabled)
    }

    private var deleteButton: some View {
        Button(role: .destructive) {
            onConfirmDelete(removePlugins)
        } label: {
            Text(isRemoving ? "删除中…" : "删除")
        }
        .buttonStyle(AppCTAButtonStyle(.sheetConfirm, isLoading: isRemoving))
        .disabled(controlsDisabled)
    }
}
