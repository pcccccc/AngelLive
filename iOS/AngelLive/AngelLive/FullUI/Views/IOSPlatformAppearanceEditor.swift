import AngelLiveCore
import SharedAssets
import SwiftUI
import UIKit

private struct PinnedAppearancePreview<Preview: View>: ViewModifier {
    @Environment(\.displayScale) private var displayScale
    @State private var alignment = AppearancePreviewAlignment()
    @ViewBuilder var preview: () -> Preview

    func body(content: Content) -> some View {
        list(content)
            .background { marker(.beforeList) }
            .overlay { marker(.afterList) }
            .safeAreaInset(edge: .top, spacing: 0) {
                preview()
                    .padding(alignment.insets)
                    .padding(.top, 6)
                    .padding(.bottom, 10)
                    .background { marker(.previewContainer) }
                    .background(Color(uiColor: .systemGroupedBackground))
                    .overlay(alignment: .bottom) {
                        Color(uiColor: .separator)
                            .opacity(0.35)
                            .frame(height: 1 / max(displayScale, 1))
                            .accessibilityHidden(true)
                    }
            }
    }

    private func marker(_ position: AppearancePreviewMarker.Position) -> some View {
        AppearancePreviewMarker(alignment: alignment, position: position)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func list(_ content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectStyle(.hard, for: .top)
        } else {
            content
        }
    }
}

/// Bracket this List without wrapping its sections or replacing the system row backgrounds.
private struct AppearancePreviewMarker: UIViewRepresentable {
    enum Position { case beforeList, afterList, previewContainer }
    let alignment: AppearancePreviewAlignment
    let position: Position

    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        return marker
    }

    func updateUIView(_ marker: Marker, context: Context) {
        marker.alignment = alignment
        switch position {
        case .beforeList: alignment.beforeList = marker
        case .afterList: alignment.afterList = marker
        case .previewContainer:
            alignment.previewContainer = marker
            alignment.layoutDirection = context.environment.layoutDirection
        }
        alignment.requestMeasurement()
    }

    final class Marker: UIView {
        weak var alignment: AppearancePreviewAlignment?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            alignment?.requestMeasurement()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            alignment?.requestMeasurement()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            alignment?.requestMeasurement()
        }
    }
}

@MainActor @Observable
private final class AppearancePreviewAlignment {
    private(set) var insets = EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)
    @ObservationIgnored weak var beforeList: UIView?
    @ObservationIgnored weak var afterList: UIView?
    @ObservationIgnored weak var previewContainer: UIView?
    @ObservationIgnored var layoutDirection: LayoutDirection = .leftToRight
    @ObservationIgnored private var measurementPending = false

    // Coalesce the three markers' layout callbacks and publish after SwiftUI's current update.
    func requestMeasurement() {
        guard !measurementPending else { return }
        measurementPending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            measurementPending = false
            measure()
        }
    }

    private func measure() {
        guard let container = previewContainer, let window = container.window, container.bounds.width > 0,
              let beforeList, let afterList, beforeList.window === window, afterList.window === window,
              let list = collectionView(between: beforeList, and: afterList),
              let section = (0..<list.numberOfSections).first(where: { list.numberOfItems(inSection: $0) > 0 }),
              let row = list.layoutAttributesForItem(at: IndexPath(item: 0, section: section))
        else { return }

        // Layout attributes remain available when the first row scrolls offscreen. The container
        // is already inside the horizontal safe area, so either edge can have zero remaining inset.
        let frame = container.convert(row.frame, from: list)
        guard frame.width > 0 else { return }
        let scale = max(1, container.traitCollection.displayScale)
        let left = max(0, ((frame.minX - container.bounds.minX) * scale).rounded() / scale)
        let right = max(0, ((container.bounds.maxX - frame.maxX) * scale).rounded() / scale)
        let rtl = layoutDirection == .rightToLeft
        let measured = EdgeInsets(top: 0, leading: rtl ? right : left, bottom: 0, trailing: rtl ? left : right)
        if insets != measured { insets = measured }
    }

    private func collectionView(between start: UIView, and end: UIView) -> UICollectionView? {
        var ancestor = start.superview
        while let view = ancestor, !end.isDescendant(of: view) { ancestor = view.superview }
        guard let ancestor, !(ancestor is UIWindow) else { return nil }

        var stack = [ancestor]
        var insideList = false
        while let view = stack.popLast() {
            if view === end { break }
            if view === start { insideList = true }
            if insideList, let list = view as? UICollectionView { return list }
            if insideList || start.isDescendant(of: view) {
                stack.append(contentsOf: view.subviews.reversed())
            }
        }
        return nil
    }
}

struct IOSPlatformAppearancePage: View {
    var showsDone = false
    var gridWidth: CGFloat = 0
    var idiom: PlatformDeviceIdiom? = nil
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @Environment(PlatformViewModel.self) private var platforms
    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @State private var confirmsReset = false
    @State private var isReordering = false
    @State private var themeFlow = PlatformAppearanceThemeFlow()
    @Environment(\.platformAppearanceLibrary) private var library
    private var store: PlatformAppearanceStore { library?.store ?? .shared }
    private let background = Image.shared("platform-bg")

    private var resolvedIdiom: PlatformDeviceIdiom { idiom ?? (horizontalSizeClass == .regular ? .pad : .phone) }
    private var gridPadding: CGFloat { resolvedIdiom == .pad ? AppConstants.Spacing.xl : AppConstants.Spacing.lg }

    private var settingsList: some View {
        let ordered = store.orderedPlatforms(platforms.platformInfo)
        return List {
            PlatformAppearancePageSections(idiom: resolvedIdiom, defaultBackground: background)
            if !ordered.isEmpty {
                Section {
                    ForEach(ordered) { platform in
                        NavigationLink {
                            IOSPlatformAppearanceCardEditor(platform: platform, gridWidth: gridWidth, idiom: resolvedIdiom)
                        } label: {
                            LabeledContent {
                                Text(store.snapshot.appearance(for: platform.pluginId).logoMode.appearanceTitle)
                            } label: {
                                HStack(spacing: IOSSettingRowMetrics.iconToTitleSpacing) {
                                    PlatformAppearanceRowIcon(platform: platform, side: IOSSettingRowMetrics.iconSize)
                                        .padding(.leading, IOSSettingRowMetrics.leadingOpticalOffset)
                                    Text(verbatim: platform.title)
                                        .foregroundStyle(.primary)
                                        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                                }
                            }
                        }
                    }
                    .onMove { indices, destination in
                        var ids = ordered.map(\.pluginId)
                        ids.move(fromOffsets: indices, toOffset: destination)
                        store.setOrder(ids)
                    }
                } header: {
                    HStack(alignment: .firstTextBaseline) {
                        Text("平台顺序与单卡管理")
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(isReordering ? "完成排序" : "排序") {
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                                isReordering.toggle()
                            }
                        }
                        .font(.footnote.weight(.semibold))
                        .textCase(nil)
                        .frame(minWidth: 44, minHeight: 32, alignment: .trailing)
                        .contentShape(Rectangle())
                        .layoutPriority(1)
                        .accessibilityIdentifier("platform.appearance.editOrder")
                    }
                }
            }
            if library == nil {
                Section("iCloud 外观同步") { IOSPlatformAppearanceSyncControls() }
            }
            Section {
                Button("恢复全部默认", role: .destructive) { confirmsReset = true }
            }
        }
        .listStyle(.insetGrouped)
        .environment(\.defaultMinListRowHeight, 44)
        .environment(\.editMode, Binding(
            get: { isReordering ? .active : .inactive },
            set: { isReordering = $0.isEditing }
        ))
        .modifier(PinnedAppearancePreview {
            PlatformAppearanceGridPreviewStage(
                platforms: platforms.platformInfo,
                idiom: resolvedIdiom,
                defaultBackground: background,
                catalogRevision: pluginAvailability.catalogRevision,
                referenceGridWidth: gridWidth,
                gridSpacing: AppConstants.Spacing.lg,
                gridPadding: gridPadding,
                isCollapsed: isReordering
            ) {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                    isReordering = false
                }
            }
        })
        .tint(AppConstants.Colors.accent)
    }

    var body: some View {
        Group {
            if store.isReady {
                settingsList
            } else if store.persistenceFailed {
                FullUIEmptyStateView(
                    icon: .triangleAlert, tone: .warning, surface: .page, title: "无法读取外观设置"
                )
            } else {
                ProgressView("正在读取外观设置")
            }
        }
        .navigationTitle("配置页外观")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: showsDone ? .topBarLeading : .primaryAction) {
                themeMenu
                    .disabled(!store.isReady)
            }
            if showsDone {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("platform.appearance.done")
                }
            }
        }
        .confirmationDialog(
            "恢复配置页默认外观？",
            isPresented: $confirmsReset,
            titleVisibility: .visible
        ) {
            Button("恢复全部默认", role: .destructive) {
                store.resetAll(defaultOrder: platforms.platformInfo.map(\.pluginId))
            }
            Button("取消", role: .cancel) {}
        }
        .platformAppearanceThemes(
            themeFlow,
            platforms: platforms.platformInfo,
            idiom: resolvedIdiom,
            defaultBackground: background,
            catalogRevision: pluginAvailability.catalogRevision,
            referenceGridWidth: gridWidth,
            gridSpacing: AppConstants.Spacing.lg,
            gridPadding: gridPadding
        )
    }

    private var themeMenu: some View {
        Menu {
            Button("导出外观主题…", systemImage: "square.and.arrow.up") {
                themeFlow.presentExport()
            }
            Button("从文件导入…", systemImage: "square.and.arrow.down") {
                themeFlow.chooseImport()
            }
            if store.hasPreImportBackup {
                Divider()
                Button("恢复导入前的外观", systemImage: "arrow.uturn.backward") {
                    themeFlow.restore(using: store)
                }
            }
            Divider()
            Button("恢复全部默认…", systemImage: "arrow.counterclockwise", role: .destructive) {
                confirmsReset = true
            }
        } label: {
            Label {
                Text("外观分享与更多")
            } icon: {
                FullUIKubaiLineTemplateImages.shared.image(.moreHorizontal, displayScale: displayScale)
            }
        }
        .accessibilityIdentifier("platform.appearance.themeMenu")
    }
}

// MARK: - Single Card

struct IOSPlatformAppearanceCardEditor: View {
    let platform: Platformdescription
    var showsDone = false
    var gridWidth: CGFloat = 0
    var idiom: PlatformDeviceIdiom? = nil
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dismiss) private var dismiss
    @Environment(PlatformViewModel.self) private var platforms
    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @Environment(\.platformAppearanceLibrary) private var library
    private var store: PlatformAppearanceStore { library?.store ?? .shared }
    private let background = Image.shared("platform-bg")

    private var resolvedIdiom: PlatformDeviceIdiom { idiom ?? (horizontalSizeClass == .regular ? .pad : .phone) }
    private var gridPadding: CGFloat { resolvedIdiom == .pad ? AppConstants.Spacing.xl : AppConstants.Spacing.lg }

    var body: some View {
        List {
            PlatformAppearanceCardSections(
                platform: platform,
                orderedIDs: store.orderedPlatforms(platforms.platformInfo).map(\.pluginId),
                defaultBackground: background
            )
        }
        .listStyle(.insetGrouped)
        .modifier(PinnedAppearancePreview {
            PlatformAppearancePreview(
                platform: platform,
                idiom: resolvedIdiom,
                defaultBackground: background,
                catalogRevision: pluginAvailability.catalogRevision,
                width: 188,
                gridWidth: gridWidth,
                gridSpacing: AppConstants.Spacing.lg,
                gridPadding: gridPadding
            )
        })
        .navigationTitle(platform.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsDone {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("platform.card.done")
                }
            }
        }
    }
}

// MARK: - iCloud Sync

struct IOSPlatformAppearanceSyncControls: View {
    var usesSyncCardLayout = false
    @ObservedObject private var master = PlatformCredentialSyncService.shared
    @AppStorage(PlatformAppearanceSyncService.settingKey) private var enabled = true
    private let syncStatus = PlatformAppearanceSyncService.status

    var body: some View {
        IOSPlatformAppearanceSyncRows(
            usesSyncCardLayout: usesSyncCardLayout,
            enabled: $enabled,
            masterEnabled: master.iCloudSyncEnabled,
            isSyncing: syncStatus.isSyncing,
            message: PlatformAppearanceSyncStateLabel(enabled: enabled, masterEnabled: master.iCloudSyncEnabled).message,
            syncNow: { Task { await PlatformAppearanceSyncService.shared.sync() } }
        )
    }
}

struct IOSPlatformAppearanceSyncRows: View {
    let usesSyncCardLayout: Bool
    @Binding var enabled: Bool
    let masterEnabled: Bool
    let isSyncing: Bool
    let message: Text
    let syncNow: () -> Void

    var body: some View {
        if usesSyncCardLayout {
            VStack(alignment: .leading, spacing: AppConstants.Spacing.md) {
                controls
            }
            .padding()
            .background(AppConstants.Colors.materialBackground)
            .clipShape(RoundedRectangle(cornerRadius: AppConstants.CornerRadius.lg, style: .continuous))
        } else {
            controls
        }
    }

    @ViewBuilder
    private var controls: some View {
        Toggle(isOn: $enabled) {
            VStack(alignment: .leading, spacing: 2) {
                Text("配置页外观同步")
                    .font(.headline)
                    .foregroundStyle(AppConstants.Colors.primaryText)
                message
                    .font(.caption)
                    .foregroundStyle(AppConstants.Colors.secondaryText)
            }
        }
        .tint(AppConstants.Colors.accent)
        .disabled(!masterEnabled)
        .accessibilityIdentifier("platform.appearance.sync.toggle")
        if usesSyncCardLayout { Divider() }
        Group {
            if usesSyncCardLayout {
                Button(action: syncNow) {
                    ICloudSyncActionRow(
                        title: "立即同步外观",
                        subtitle: "同步平台顺序、卡片样式和图片",
                        isLoading: isSyncing,
                        systemImage: "arrow.clockwise",
                        kubaiIcon: .cloudSync,
                        kubaiPalette: .brandCoral
                    )
                }
                .buttonStyle(.plain)
            } else {
                Button(action: syncNow) {
                    FullUISettingRowLabel("立即同步外观", icon: .cloudSync, palette: .skyCyan)
                }
            }
        }
        .disabled(!masterEnabled || !enabled || isSyncing)
        .accessibilityIdentifier("platform.appearance.sync.now")
    }
}
