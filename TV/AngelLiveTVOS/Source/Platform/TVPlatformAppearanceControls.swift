import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
import SwiftUI

struct TVPlatformAppearanceControls: View {
    let platforms: PlatformViewModel
    var initialPlatformID: String?
    var isSettingsPage = false

    var onInitialFocus: () -> Void = {}
    let onClose: () -> Void

    @State private var selectedPlatformID: String?
    @State private var showsGlobalControls = false
    @State private var confirmsReset = false
    @FocusState private var focus: InitialControl?
    @FocusState private var badgeFieldIsFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.platformAppearanceLibrary) private var library
    private var store: PlatformAppearanceStore { library?.store ?? .shared }
    private enum InitialControl: Hashable { case page, chooser, card, global, close }
    private let rowFocusInset: CGFloat = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if isSettingsPage {
                pages
            } else {
                header
                // 与播放器面板相同，裁切范围为行的焦点放大留白，内容仍与标题对齐。
                pages
                    .clipped()
                    .padding(.horizontal, -rowFocusInset)
            }
        }
        .focusScope(focusScope)
        .defaultFocus($focus, initialControl)
        .onChange(of: initialControl, initial: true) { _, control in focus = control }
        .onChange(of: focus) { _, focus in
            if focus != nil { onInitialFocus() }
        }
        .tvFullUIBackCommand(enabled: !confirmsReset) {
            if selectedPlatform != nil {
                showGlobalControls()
            } else {
                onClose()
            }
        }
        .confirmationDialog(
            "恢复平台页默认外观？",
            isPresented: $confirmsReset,
            titleVisibility: .visible
        ) {
            Button("恢复全部默认", role: .destructive) {
                store.resetAll(defaultOrder: platforms.platformInfo.map(\.pluginId))
            }
            Button("取消", role: .cancel) {}
        }
    }

    @Namespace private var focusScope

    private var initialControl: InitialControl {
        guard store.isReady else { return .close }
        if selectedPlatform != nil { return .card }
        return showsGlobalControls && !platforms.platformInfo.isEmpty ? .chooser : .page
    }

    private var selectedPlatform: Platformdescription? {
        guard !showsGlobalControls, let id = selectedPlatformID ?? initialPlatformID else { return nil }
        return platforms.platformInfo.first { $0.pluginId == id }
    }

    private var pages: some View {
        ZStack {
            if !store.isReady {
                if isSettingsPage {
                    VStack(alignment: .leading, spacing: 28) {
                        settingsHeader
                        loadingStatus
                        TVSettingActionRow("返回", symbol: "chevron.backward", action: onClose)
                            .focused($focus, equals: .close)
                    }
                    .padding(.vertical, TVFullUILayout.verticalSafeArea)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    loadingStatus
                }
            } else if let selectedPlatform {
                controlList { cardControls(selectedPlatform) }
                    .transition(.tvSettingsSubpage(isDetail: true, reduceMotion: reduceMotion))
            } else {
                controlList { pageControls }
                    .transition(.tvSettingsSubpage(isDetail: false, reduceMotion: reduceMotion))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var loadingStatus: some View {
        if store.persistenceFailed {
            Text("无法读取外观设置")
                .font(TVFullUIType.cardMeta)
                .foregroundStyle(.secondary)
        } else {
            ProgressView().accessibilityLabel("正在读取外观设置")
        }
    }

    private var settingsHeader: some View {
        TVSettingsPanelHeader(
            title: "平台页外观",
            subtitle: selectedPlatform == nil ? "设置全局网格和卡片样式，也可单独调整某个平台。" : "调整单张卡片的图标、标题和排列顺序。"
        )
    }

    private var header: some View {
        let title = selectedPlatform.map { Text(verbatim: $0.title) } ?? Text("平台页外观")
        return TVPlayerPanelHeader(title: title) {
            HStack(spacing: 16) {
                if selectedPlatform != nil {
                    TVPlayerPanelCloseButton(isFocused: focus == .global, isBack: true, action: showGlobalControls)
                        .focused($focus, equals: .global)
                        .accessibilityLabel("返回全局网格设置")
                        .accessibilityIdentifier("platform.appearance.global")
                        .transition(.opacity)
                }
                TVPlayerPanelCloseButton(isFocused: focus == .close, action: onClose)
                    .focused($focus, equals: .close)
                    .accessibilityIdentifier("platform.appearance.close")
            }
            .fixedSize()
            .environment(\.usesFullUI, true)
        }
        .lineLimit(nil)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .focusSection()
    }

    @ViewBuilder
    private func controlList<Controls: View>(@ViewBuilder controls: () -> Controls) -> some View {
        let list = ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 28) {
                    if isSettingsPage {
                        settingsHeader
                        if selectedPlatform != nil {
                            TVSettingActionRow("全局网格设置", symbol: "chevron.backward", action: showGlobalControls)
                                .accessibilityIdentifier("platform.appearance.global")
                        }
                    }
                    controls()
                }
                Text("在 iPhone、iPad 或 Mac 上设置的自定义图片会通过 iCloud 同步到 Apple TV。")
                    .font(!isSettingsPage && dynamicTypeSize.isAccessibilitySize
                          ? .footnote : .system(size: 23, weight: .regular))
                    .foregroundStyle(.white.opacity(0.52))
                    .lineSpacing(8)
                    .lineLimit(nil)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, isSettingsPage ? 0 : rowFocusInset)
            .padding(.top, isSettingsPage ? TVFullUILayout.verticalSafeArea : 8)
            .padding(.bottom, isSettingsPage ? TVFullUILayout.verticalSafeArea : 24)
        }
        .focusSection()
        if isSettingsPage {
            list.tvSettingsScrollFade()
        } else {
            list
        }
    }

    private func showGlobalControls() {
        withAnimation(TVFullUIMotion.panelSubpage(reduceMotion: reduceMotion)) {
            selectedPlatformID = nil
            showsGlobalControls = true
        }
    }

    @ViewBuilder
    private var pageControls: some View {
        let snapshot = store.snapshot
        let metrics = snapshot.metrics(for: .tv)
        controlGroup(Text("全局网格")) {
            TVSettingToggleRow("自定义电视端尺寸", isOn: Binding(
                get: { store.snapshot.metrics(for: .tv).useCustomMetrics },
                set: { updateMetric(\.useCustomMetrics, to: $0) }
            ))
            .focused($focus, equals: .page)

            if metrics.useCustomMetrics {
                metricMenu(
                    "每行列数",
                    selection: metrics.columns,
                    values: Array(PlatformDeviceIdiom.tv.columnRange)
                ) {
                    updateMetric(\.columns, to: $0)
                }
                metricMenu(
                    "卡片高度",
                    selection: Int(metrics.cardHeight),
                    values: Array(stride(from: 180, through: 300, by: 10))
                ) {
                    updateMetric(\.cardHeight, to: Double($0))
                }
                metricMenu(
                    "卡片圆角",
                    selection: Int(metrics.cornerRadius),
                    values: Array(16...32)
                ) {
                    updateMetric(\.cornerRadius, to: Double($0))
                }
            } else {
                Menu {
                    ForEach(PlatformGridDensity.allCases, id: \.self) { density in
                        choice(density.appearanceTitle, selected: density == snapshot.gridDensity) {
                            store.updateGlobal(\.gridDensity, to: density)
                        }
                    }
                } label: {
                    TVSettingValueRow("列数密度", value: Text(snapshot.gridDensity.appearanceTitle))
                }
                .tvSettingMenuStyle()
                Menu {
                    ForEach(PlatformCardAspectPreset.allCases, id: \.self) { aspect in
                        choice(aspect.appearanceTitle, selected: aspect == snapshot.cardAspect) {
                            store.updateGlobal(\.cardAspect, to: aspect)
                        }
                    }
                } label: {
                    TVSettingValueRow("卡片比例", value: Text(snapshot.cardAspect.appearanceTitle))
                }
                .tvSettingMenuStyle()
            }
        }
        controlGroup(Text("背景与风格")) {
            backgroundMenu(
                "全局卡片背景",
                selection: snapshot.globalBackground,
                includesInherit: false
            ) { style in
                if let style { store.updateGlobal(\.globalBackground, to: style) }
            }
        }
        controlGroup(Text("单卡外观")) {
            platformChooser
        }
        TVSettingActionRow(
            "恢复全部默认",
            symbol: "arrow.counterclockwise",
            role: .destructive,
            minimumHeight: 64
        ) { confirmsReset = true }
    }

    private func updateMetric<Value>(_ keyPath: WritableKeyPath<PlatformIdiomCustomMetrics, Value>, to value: Value) {
        var metrics = store.snapshot.metrics(for: .tv)
        metrics[keyPath: keyPath] = value
        store.updateMetrics(metrics, for: .tv)
    }

    private var platformChooser: some View {
        Menu {
            ForEach(store.snapshot.ordered(platforms.platformInfo, id: \.pluginId)) { platform in
                Button(platform.title) {
                    withAnimation(TVFullUIMotion.panelSubpage(reduceMotion: reduceMotion)) {
                        selectedPlatformID = platform.pluginId
                        showsGlobalControls = false
                    }
                }
            }
        } label: {
            TVSettingValueRow("选择平台", value: EmptyView())
        }
        .tvSettingMenuStyle()
        .focused($focus, equals: .chooser)
        .disabled(platforms.platformInfo.isEmpty)
    }

    private func cardControls(_ platform: Platformdescription) -> some View {
        let id = platform.pluginId
        let appearance = store.snapshot.appearance(for: id)
        let order = store.snapshot.ordered(platforms.platformInfo, id: \.pluginId).map(\.pluginId)
        return controlGroup(isSettingsPage ? Text(verbatim: platform.title) : Text("单卡外观")) {
            Menu {
                Button("自动") { setLogo(.auto, for: id) }
                Button("符号图标") {
                    if case .symbol = appearance.logoMode { return }
                    setLogo(.symbol(name: "tv", tintHex: nil), for: id)
                }
                Button("缩写徽章") {
                    let glyph = PluginManagementMonogramStyle(pluginID: id, displayName: platform.title).glyph
                    setLogo(.monogramBadge(text: glyph, tintHex: nil), for: id)
                }
            } label: {
                TVSettingValueRow("图标样式", value: Text(appearance.logoMode.appearanceTitle))
            }
            .tvSettingMenuStyle()
            .focused($focus, equals: .card)

            switch appearance.logoMode {
            case let .symbol(name, tint):
                Menu {
                    Section("Kubai 图标") {
                        ForEach(PlatformAppearanceOptions.kubaiSymbols) { item in
                            Button {
                                setLogo(.symbol(name: item.id, tintHex: tint), for: id)
                            } label: {
                                Text(item.title)
                            }
                        }
                    }
                    Section("系统符号") {
                        ForEach(PlatformAppearanceOptions.symbols) { symbol in
                            Button {
                                setLogo(.symbol(name: symbol.id, tintHex: tint), for: id)
                            } label: {
                                Label {
                                    Text(symbol.title)
                                } icon: {
                                    Image(systemName: symbol.id)
                                }
                            }
                        }
                    }
                } label: {
                    if let item = PlatformAppearanceOptions.kubaiSymbols.first(where: { $0.id == name }) {
                        TVSettingValueRow("选择符号", value: Text(item.title))
                    } else if name.hasPrefix("kubai:") {
                        TVSettingValueRow("选择符号", value: Text("当前图标"))
                    } else {
                        TVSettingValueRow("选择符号", value: Image(systemName: name))
                    }
                }
                .tvSettingMenuStyle()
                accentMenu(tint) { setLogo(.symbol(name: name, tintHex: $0), for: id) }
            case let .monogramBadge(text, tint):
                TVSettingRowSurface(
                    title: TextField(
                        "徽章文字（最多 3 个字符）",
                        text: Binding(
                            get: { text },
                            set: { setLogo(.monogramBadge(text: $0, tintHex: tint), for: id) }
                        )
                    )
                    .textFieldStyle(.plain)
                    .focused($badgeFieldIsFocused)
                    .focusEffectDisabled(),
                    fieldIsFocused: badgeFieldIsFocused
                ) { _ in EmptyView() }
                accentMenu(tint) { setLogo(.monogramBadge(text: text, tintHex: $0), for: id) }
            default: EmptyView()
            }

            Menu {
                ForEach(PlatformTitleVisibility.allCases, id: \.self) { visibility in
                    choice(visibility.appearanceTitle, selected: visibility == appearance.titleVisibility) {
                        store.updateCard(id) { $0.titleVisibility = visibility }
                    }
                }
            } label: {
                TVSettingValueRow("卡片标题", value: Text(appearance.titleVisibility.appearanceTitle))
            }
            .tvSettingMenuStyle()

            backgroundMenu(
                "专属背景",
                selection: appearance.backgroundOverride,
                includesInherit: true
            ) { style in
                store.updateCard(id) { $0.backgroundOverride = style }
            }

            TVSettingToggleRow("跨两列展示", isOn: Binding(
                get: { store.snapshot.appearance(for: id).spansTwoColumns },
                set: { enabled in store.updateCard(id) { $0.spansTwoColumns = enabled } }
            ))
            TVSettingActionRow("前移一位", symbol: "arrow.up") {
                store.move(
                    id,
                    by: -1,
                    among: order
                )
            }
            .disabled(id == order.first)
            TVSettingActionRow("后移一位", symbol: "arrow.down") {
                store.move(
                    id,
                    by: 1,
                    among: order
                )
            }
            .disabled(id == order.last)
            TVSettingActionRow(
                "恢复此平台默认",
                symbol: "arrow.counterclockwise",
                role: .destructive
            ) { store.resetCard(id) }
            .disabled(store.snapshot.cardOverrides[id] == nil)
        }
    }

    // MARK: - Drawer Controls

    private func controlGroup<Rows: View>(_ title: Text, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            title
                .font(TVFullUIType.groupHeader)
                .foregroundStyle(TVFullUISurface.groupHeader)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            rows()
        }
    }

    private func backgroundMenu(
        _ title: LocalizedStringKey,
        selection: PlatformBackgroundStyle?,
        includesInherit: Bool,
        change: @escaping (PlatformBackgroundStyle?) -> Void
    ) -> some View {
        Menu {
            if includesInherit { choice("跟随全局", selected: selection == nil) { change(nil) } }
            ForEach(PlatformBackgroundStyle.appearancePresets, id: \.self) { style in
                choice(style.appearanceTitle, selected: style == selection) { change(style) }
            }
            ForEach(PlatformAppearanceOptions.customBackgroundColors) { color in
                let style = PlatformBackgroundStyle.customColor(hex: color.id)
                choice(text: Text(color.title), selected: style == selection) { change(style) }
            }
        } label: {
            TVSettingValueRow(title, value: selection?.tvBackgroundTitle ?? Text("跟随全局"))
        }
        .tvSettingMenuStyle()
    }

    private func accentMenu(_ tint: String?, change: @escaping (String?) -> Void) -> some View {
        Menu {
            Button("自动") { change(nil) }
            ForEach(PlatformAppearanceOptions.accents) { accent in
                Button {
                    change(accent.id)
                } label: {
                    Text(accent.title)
                }
            }
        } label: {
            TVSettingValueRow(
                "主题色",
                value:
                    PlatformAppearanceOptions.accents.first { $0.id == tint }.map { Text($0.title) }
                    ?? Text(tint == nil ? "自动" : "自定义")
            )
        }
        .tvSettingMenuStyle()
    }

    private func metricMenu(
        _ title: LocalizedStringKey,
        selection: Int,
        values: [Int],
        change: @escaping (Int) -> Void
    ) -> some View {
        Menu {
            ForEach(values, id: \.self) { value in
                choice("\(value)", selected: value == selection) { change(value) }
            }
        } label: {
            TVSettingValueRow(title, value: Text(selection, format: .number).monospacedDigit())
        }
        .tvSettingMenuStyle()
    }

    private func choice(
        _ title: LocalizedStringKey,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        choice(text: Text(title), selected: selected, action: action)
    }

    private func choice(text: Text, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected {
                Label { text } icon: { Image(systemName: "checkmark") }
            } else {
                text
            }
        }
    }

    private func setLogo(_ logo: PlatformLogoMode, for platformID: String) {
        store.updateCard(platformID) { $0.logoMode = logo }
    }
}

struct TVAppearanceControlLabel<Value: View>: View {
    enum Layout { case settings, drawer }

    let title: LocalizedStringKey
    let value: Value
    let hasChevron: Bool
    let layout: Layout
    @Environment(\.usesFullUI) private var usesFullUI

    init(
        _ title: LocalizedStringKey,
        value: Value,
        hasChevron: Bool = true,
        layout: Layout = .settings
    ) {
        self.title = title
        self.value = value
        self.hasChevron = hasChevron
        self.layout = layout
    }

    var body: some View {
        HStack(alignment: layout == .drawer ? .firstTextBaseline : .center, spacing: 15) {
            Text(title)
                .foregroundStyle(.primary)
            Spacer()
            if usesFullUI && layout == .settings {
                value
                    .font(TVFullUIType.cardMeta)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(2)
            } else {
                value
                    .font(layout == .drawer ? TVFullUIType.cardMeta : .system(size: 30))
                    .foregroundStyle(.secondary)
                    .lineLimit(layout == .drawer ? 2 : 1)
            }
            if hasChevron {
                Image(systemName: "chevron.right")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private extension PlatformBackgroundStyle {
    var tvBackgroundTitle: Text {
        if case let .customColor(hex) = self,
           let color = PlatformAppearanceOptions.customBackgroundColors.first(where: { $0.id == hex }) {
            return Text(color.title)
        }
        return Text(appearanceTitle)
    }
}

// MARK: - Settings Preview

struct TVSettingsPlatformAppearancePreview: View {
    let platforms: PlatformViewModel
    let catalogRevision: UInt
    let playlistArtworkRevision: UInt
    let title: String
    let explanation: String

    @Environment(\.platformAppearanceLibrary) private var appearanceLibrary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let referenceWidth: CGFloat = 1920
    private let stageLimit = CGSize(width: 760, height: 460)
    private let inset = TVFullUILayout.horizontalSafeArea
    private let spacing = TVFullUILayout.gridCardSpacing

    var body: some View {
        let store = appearanceLibrary?.store ?? .shared
        let snapshot = store.snapshot
        let metrics = snapshot.metrics(for: .tv)
        let columns = metrics.useCustomMetrics ? metrics.columns : snapshot.gridDensity.columns(
            for: .tv, availableWidth: referenceWidth - 2 * inset, spacing: spacing
        )
        let size = metrics.useCustomMetrics
            ? Text("高 \(Int(metrics.cardHeight))pt")
            : Text(snapshot.cardAspect.appearanceTitle)
        let details = Text("每行 \(columns) 列 · \(size) · \(snapshot.globalBackground.tvBackgroundTitle)")
        let status = store.persistenceFailed ? Text("无法读取外观设置") : Text("正在读取外观设置…")

        TVSettingsMenuPreview(title: title, explanation: explanation, summary: store.isReady ? details : status) {
            if store.isReady {
                stage(snapshot, metrics: metrics, columns: columns)
            } else if !store.persistenceFailed {
                ProgressView().accessibilityHidden(true)
            }
        }
        .animation(TVFullUIMotion.detailCrossfade(reduceMotion: reduceMotion), value: snapshot)
    }

    private func previewItems(_ snapshot: PlatformAppearanceSnapshot) -> [Platformdescription] {
        if platforms.platformInfo.isEmpty {
            return (1...4).map { index in
                Platformdescription(
                    title: String(localized: "示例平台 \(index)"), pluginId: "fixture.preview.\(index)",
                    bigPic: "", smallPic: "", descripiton: "", liveType: .placeholder
                )
            }
        }
        return Array(snapshot.ordered(platforms.platformInfo, id: \.pluginId).prefix(12))
    }

    private func stage(
        _ snapshot: PlatformAppearanceSnapshot, metrics: PlatformIdiomCustomMetrics, columns: Int
    ) -> some View {
        let items = previewItems(snapshot)
        let planner = PlatformGridLayoutPlanner(
            containerWidth: referenceWidth, columnsCount: columns, spacing: spacing, horizontalPadding: inset
        )
        let placements = planner.placements(spansTwoColumns: items.map {
            snapshot.appearance(for: $0.pluginId).spansTwoColumns
        })
        let rows = (placements.last?.row ?? 0) + 1
        let cardHeight: CGFloat = metrics.useCustomMetrics
            ? metrics.cardHeight
            : planner.unitWidth * snapshot.cardAspect.heightToWidth
        let gridHeight = CGFloat(rows) * cardHeight + CGFloat(rows - 1) * spacing
        let verticalInset = TVFullUILayout.verticalSafeArea
        // 先按电视网格排版，连同安全区一起缩放，超出舞台高度的行只在底部渐隐。
        let visibleHeight = min(gridHeight, referenceWidth * stageLimit.height / stageLimit.width - 2 * verticalInset)
        return GeometryReader { proxy in
            let scale = proxy.size.width / referenceWidth
            PlatformAppearanceGridLayout(
                idiom: .tv, density: snapshot.gridDensity, aspect: snapshot.cardAspect,
                metrics: metrics, spacing: spacing, horizontalPadding: inset
            ) {
                ForEach(items) { platform in
                    let appearance = snapshot.appearance(for: platform.pluginId)
                    let isPlaylist = PlaylistPlatformIdentity.isPlaylist(platform.liveType)
                    PlatformAppearanceCard(
                        pluginID: platform.pluginId, title: platform.title, liveType: platform.liveType,
                        appearance: appearance, snapshot: snapshot, idiom: .tv,
                        defaultBackground: .shared("platform-bg"),
                        catalogRevision: isPlaylist ? catalogRevision &+ playlistArtworkRevision : catalogRevision
                    )
                    .platformAppearanceGridSpan(appearance.spansTwoColumns)
                }
            }
            .frame(width: referenceWidth, height: gridHeight, alignment: .topLeading)
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: proxy.size.width, height: visibleHeight * scale, alignment: .topLeading)
            .clipped()
            .mask {
                if gridHeight > visibleHeight {
                    LinearGradient(
                        colors: [.black, .clear],
                        startPoint: UnitPoint(x: 0.5, y: 1 - verticalInset / visibleHeight), endPoint: .bottom
                    )
                } else {
                    Color.black
                }
            }
            .padding(.vertical, verticalInset * scale)
            .tvInnerGroupSurface(cornerRadius: 24)
        }
        .aspectRatio(referenceWidth / (visibleHeight + 2 * verticalInset), contentMode: .fit)
        .frame(maxWidth: stageLimit.width, maxHeight: stageLimit.height)
        .accessibilityHidden(true)
    }
}
