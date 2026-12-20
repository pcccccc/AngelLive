#if !os(tvOS)
import SwiftUI
#if os(iOS)
import PhotosUI
#else
import UniformTypeIdentifiers
#endif

// MARK: - Page

public struct PlatformAppearancePageSections: View {
    let idiom: PlatformDeviceIdiom
    let defaultBackground: Image

    public init(idiom: PlatformDeviceIdiom, defaultBackground: Image) {
        self.idiom = idiom
        self.defaultBackground = defaultBackground
    }

    public var body: some View {
        Section("全局卡片背景") {
            PlatformAppearanceBackgroundControls(defaultBackground: defaultBackground)
        }

        Section("网格密度与比例") {
            PlatformAppearanceGridControls(idiom: idiom)
        }
    }
}

public struct PlatformAppearanceBackgroundControls: View {
    let defaultBackground: Image
    @Environment(\.platformAppearanceLibrary) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var store: PlatformAppearanceStore { library?.store ?? .shared }

    public init(defaultBackground: Image) {
        self.defaultBackground = defaultBackground
    }

    public var body: some View {
        PlatformAppearanceBackgroundChoices(
            selection: Binding(
                get: { store.snapshot.globalBackground },
                set: { style in
                    if let style { store.updateGlobal(\.globalBackground, to: style) }
                }
            ),
            defaultBackground: defaultBackground
        )

        HStack(alignment: .firstTextBaseline) {
            AppearancePhotoPicker(kind: .background, title: "选择背景图片") { id in
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                    store.updateGlobal(\.globalBackground, to: .customImage(assetID: id, focalY: 0.5))
                }
            }
            if case .customImage = store.snapshot.globalBackground {
                Spacer()
                Text("已使用")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }

        if case let .customImage(id, focalY) = store.snapshot.globalBackground {
            AppearanceSlider(
                title: "纵向取景位置",
                value: Binding(
                    get: { focalY * 100 },
                    set: {
                        store.updateGlobal(
                            \.globalBackground,
                            to: .customImage(assetID: id, focalY: $0.rounded() / 100)
                        )
                    }
                ),
                range: 0...100,
                unit: "%"
            )

            AppearanceSlider(
                title: "背景柔化",
                value: Binding(
                    get: { store.snapshot.backgroundBlurRadius },
                    set: { store.updateGlobal(\.backgroundBlurRadius, to: $0.rounded()) }
                ),
                range: 0...20,
                unit: "pt"
            )

            Toggle(
                "背景对比度保护",
                isOn: Binding(
                    get: { store.snapshot.contrastScrimEnabled },
                    set: { store.updateGlobal(\.contrastScrimEnabled, to: $0) }
                )
            )
        }
    }
}

public struct PlatformAppearanceGridControls: View {
    let idiom: PlatformDeviceIdiom
    @Environment(\.platformAppearanceLibrary) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var store: PlatformAppearanceStore { library?.store ?? .shared }

    public init(idiom: PlatformDeviceIdiom) {
        self.idiom = idiom
    }

    private var metrics: PlatformIdiomCustomMetrics {
        store.snapshot.metrics(for: idiom)
    }

    public var body: some View {
        Toggle(
            "自定义本机尺寸",
            isOn: Binding(
                get: { metrics.useCustomMetrics },
                set: { value in
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                        updateMetrics { $0.useCustomMetrics = value }
                    }
                }
            )
        )

        if metrics.useCustomMetrics {
            Picker(
                "每行列数",
                selection: Binding(
                    get: { metrics.columns },
                    set: { value in updateMetrics { $0.columns = value } }
                )
            ) {
                ForEach(idiom.columnRange, id: \.self) { count in
                    Text("\(count) 列")
                        .tag(count)
                }
            }
            .pickerStyle(.segmented)

            AppearanceSlider(
                title: "卡片高度",
                value: Binding(
                    get: { metrics.cardHeight },
                    set: { value in updateMetrics { $0.cardHeight = value.rounded() } }
                ),
                range: idiom.cardHeightRange,
                unit: "pt"
            )

            AppearanceSlider(
                title: "卡片圆角",
                value: Binding(
                    get: { metrics.cornerRadius },
                    set: { value in updateMetrics { $0.cornerRadius = value.rounded() } }
                ),
                range: idiom.cornerRadiusRange,
                unit: "pt"
            )
        } else {
            Picker(
                "列数密度",
                selection: Binding(
                    get: { store.snapshot.gridDensity },
                    set: { store.updateGlobal(\.gridDensity, to: $0) }
                )
            ) {
                ForEach(PlatformGridDensity.allCases, id: \.self) { density in
                    Text(density.appearanceTitle)
                        .tag(density)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("platform.appearance.density")

            Picker(
                "卡片比例",
                selection: Binding(
                    get: { store.snapshot.cardAspect },
                    set: { store.updateGlobal(\.cardAspect, to: $0) }
                )
            ) {
                ForEach(PlatformCardAspectPreset.allCases, id: \.self) { aspect in
                    Text(aspect.appearanceTitle)
                        .tag(aspect)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    private func updateMetrics(_ change: (inout PlatformIdiomCustomMetrics) -> Void) {
        var next = metrics
        change(&next)
        store.updateMetrics(next, for: idiom)
    }
}

private struct AppearanceSlider: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    let unit: String

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(verbatim: "\(Int(value.rounded())) \(unit)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .accessibilityHidden(true)

            Slider(value: $value, in: range)
                .accessibilityLabel(Text(title))
                .accessibilityValue("\(Int(value.rounded())) \(unit)")
        }
    }
}

// MARK: - Card

public struct PlatformAppearanceCardSections: View {
    let platform: Platformdescription
    let orderedIDs: [String]
    let defaultBackground: Image

    @State private var logoChoice: LogoChoice?
    @Environment(\.platformAppearanceLibrary) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var store: PlatformAppearanceStore { library?.store ?? .shared }

    private enum LogoChoice: String, CaseIterable, Hashable {
        case auto, symbol, badge, photo

        init(_ mode: PlatformLogoMode) {
            switch mode {
            case .auto: self = .auto
            case .symbol: self = .symbol
            case .monogramBadge: self = .badge
            case .customImage: self = .photo
            }
        }

        var title: LocalizedStringKey {
            switch self {
            case .auto: "自动"
            case .symbol: "符号"
            case .badge: "缩写"
            case .photo: "图片"
            }
        }
    }

    public init(
        platform: Platformdescription,
        orderedIDs: [String],
        defaultBackground: Image
    ) {
        self.platform = platform
        self.orderedIDs = orderedIDs
        self.defaultBackground = defaultBackground
    }

    public var body: some View {
        logoSection
        backgroundSection
        sizeSection
    }

    private var appearance: PlatformCardAppearanceOverride { store.snapshot.appearance(for: platform.pluginId) }

    private var logoSection: some View {
        Section("图标与标题") {
            Picker(
                "图标样式",
                selection: Binding(
                    get: { logoChoice ?? LogoChoice(appearance.logoMode) },
                    set: { choice in
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                            setLogoChoice(choice)
                        }
                    }
                )
            ) {
                ForEach(LogoChoice.allCases, id: \.self) {
                    Text($0.title)
                        .tag($0)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("platform.card.logoMode")
            switch logoChoice ?? LogoChoice(appearance.logoMode) {
            case .auto: EmptyView()
            case .symbol:
                Picker("选择符号", selection: symbolBinding) {
                    let name = symbolBinding.wrappedValue
                    if !PlatformAppearanceOptions.symbols.contains(where: { $0.id == name }),
                       !PlatformAppearanceOptions.kubaiSymbols.contains(where: { $0.id == name }) {
                        Text("当前符号").tag(name)
                    }
                    Section("Kubai 图标") {
                        ForEach(PlatformAppearanceOptions.kubaiSymbols) { item in
                            Text(item.title).tag(item.id)
                        }
                    }
                    Section("系统符号") {
                        ForEach(PlatformAppearanceOptions.symbols) { symbol in
                            Label {
                                Text(symbol.title)
                            } icon: {
                                Image(systemName: symbol.id)
                            }
                            .tag(symbol.id)
                        }
                    }
                }
                tintPicker
            case .badge:
                TextField("徽章文字（最多 3 个字符）", text: badgeBinding)
                    .accessibilityIdentifier("platform.card.monogram")
                tintPicker
            case .photo:
                AppearancePhotoPicker(kind: .logo, title: "选择图标图片") { id in
                    setLogo(.customImage(assetID: id))
                }
            }
            Picker(
                "卡片标题",
                selection: Binding(
                    get: { appearance.titleVisibility },
                    set: { value in store.updateCard(platform.pluginId) { $0.titleVisibility = value } }
                )
            ) {
                ForEach(PlatformTitleVisibility.allCases, id: \.self) {
                    Text($0.appearanceTitle)
                        .tag($0)
                }
            }
        }
        .onChange(of: appearance.logoMode) { _, mode in logoChoice = LogoChoice(mode) }
    }

    private var tintPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("主题色")
                Spacer()
                Text(tintStatusLabel)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            AppearanceColorBar(palette: .tint, selection: tintBinding)
        }
    }

    private var tintStatusLabel: LocalizedStringResource {
        guard let hex = tintBinding.wrappedValue else { return "自动" }
        return PlatformAppearanceOptions.accents.first(where: { $0.id == hex })?.title ?? "自定义"
    }

    private var backgroundSection: some View {
        Section("专属背景") {
            PlatformAppearanceBackgroundChoices(
                selection: Binding(
                    get: { appearance.backgroundOverride },
                    set: { value in store.updateCard(platform.pluginId) { $0.backgroundOverride = value } }
                ),
                platform: platform,
                defaultBackground: defaultBackground
            )
            AppearancePhotoPicker(kind: .background, title: "选择专属背景图片") { id in
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                    store.updateCard(platform.pluginId) {
                        $0.backgroundOverride = .customImage(assetID: id, focalY: 0.5)
                    }
                }
            }
            if case let .customImage(id, focalY) = appearance.backgroundOverride {
                AppearanceSlider(
                    title: "纵向取景位置",
                    value: Binding(
                        get: { focalY * 100 },
                        set: { value in
                            store.updateCard(platform.pluginId) {
                                $0.backgroundOverride = .customImage(assetID: id, focalY: value.rounded() / 100)
                            }
                        }
                    ),
                    range: 0...100,
                    unit: "%"
                )
            }
        }
    }

    private var sizeSection: some View {
        Section("跨列与顺序") {
            Toggle(
                "跨两列展示",
                isOn: Binding(
                    get: { appearance.spansTwoColumns },
                    set: { value in store.updateCard(platform.pluginId) { $0.spansTwoColumns = value } }
                )
            )
            .accessibilityIdentifier("platform.card.span")
            HStack {
                Button("前移一位", systemImage: "arrow.up") {
                    store.move(
                        platform.pluginId,
                        by: -1,
                        among: orderedIDs
                    )
                }
                .buttonStyle(.borderless)
                .disabled(platform.pluginId == orderedIDs.first)
                Spacer()

                Button("后移一位", systemImage: "arrow.down") {
                    store.move(
                        platform.pluginId,
                        by: 1,
                        among: orderedIDs
                    )
                }
                .buttonStyle(.borderless)
                .disabled(platform.pluginId == orderedIDs.last)
            }
            Button("恢复此平台默认", role: .destructive) { store.resetCard(platform.pluginId) }
                .disabled(store.snapshot.cardOverrides[platform.pluginId] == nil)
        }
    }

    private func setLogoChoice(_ choice: LogoChoice) {
        logoChoice = choice
        guard choice != LogoChoice(appearance.logoMode) else { return }
        switch choice {
        case .auto: setLogo(.auto)
        case .symbol: setLogo(.symbol(name: "tv", tintHex: nil))
        case .badge:
            let glyph = PluginManagementMonogramStyle(pluginID: platform.pluginId, displayName: platform.title)
                .glyph
            setLogo(.monogramBadge(text: glyph, tintHex: nil))
        case .photo: break
        }
    }

    private var symbolBinding: Binding<String> {
        Binding(
            get: {
                if case let .symbol(name, _) = appearance.logoMode { return name }
                return "tv"
            },
            set: { setLogo(.symbol(name: $0, tintHex: tintBinding.wrappedValue)) }
        )
    }

    private var badgeBinding: Binding<String> {
        Binding(
            get: {
                if case let .monogramBadge(text, _) = appearance.logoMode { return text }
                return ""
            },
            set: { setLogo(.monogramBadge(text: $0, tintHex: tintBinding.wrappedValue)) }
        )
    }

    private var tintBinding: Binding<String?> {
        Binding(
            get: {
                switch appearance.logoMode {
                case .symbol(_, let tint), .monogramBadge(_, let tint): tint
                default: nil
                }
            },
            set: { tint in
                switch appearance.logoMode {
                case .symbol(let name, _): setLogo(.symbol(name: name, tintHex: tint))
                case .monogramBadge(let text, _): setLogo(.monogramBadge(text: text, tintHex: tint))
                default: break
                }
            }
        )
    }

    private func setLogo(_ logo: PlatformLogoMode) {
        store.updateCard(platform.pluginId) { $0.logoMode = logo }
    }
}

// MARK: - Color Bar

private struct AppearanceColorBar: View {
    enum Palette { case background, tint }

    let palette: Palette
    @Binding var selection: String?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.self) private var environment

    var body: some View {
        let slots = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 0), count: 8)
        LazyVGrid(columns: slots, spacing: 0) {
            switch palette {
            case .background:
                ForEach(PlatformAppearanceOptions.customBackgroundColors) { colorButton($0) }
            case .tint:
                colorButton(nil)
                ForEach(PlatformAppearanceOptions.accents.prefix(6)) { colorButton($0) }
            }

            ColorPicker(pickerTitle, selection: customColorBinding, supportsOpacity: false)
                .labelsHidden()
                .frame(maxWidth: .infinity, minHeight: 40)
                .contentShape(Rectangle())
        }
    }

    private var pickerTitle: LocalizedStringKey {
        palette == .background ? "自定义颜色" : "自定义主题色"
    }

    private var customColorBinding: Binding<Color> {
        Binding(
            get: { selection.flatMap(PlatformRGBAColor.init(hex:))?.swiftUIColor ?? .accentColor },
            set: { color in
                let resolved = color.resolve(in: environment)
                selection = PlatformRGBAColor(
                    red: Double(resolved.red),
                    green: Double(resolved.green),
                    blue: Double(resolved.blue)
                ).hexRGBString
            }
        )
    }

    private func colorButton(_ color: PlatformAppearanceOptions.Accent?) -> some View {
        let selected = selection == color?.id
        let fill = color.flatMap { PlatformRGBAColor(hex: $0.id)?.swiftUIColor } ?? .secondary.opacity(0.16)
        let title = Text(color?.title ?? "自动")
        return Button {
            selection = color?.id
        } label: {
            Circle()
                .fill(fill)
                .frame(width: 24, height: 24)
                .overlay {
                    Circle().strokeBorder(.primary.opacity(0.16), lineWidth: 1 / max(displayScale, 1))
                    if color == nil {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 30, height: 30)
                .overlay {
                    if selected {
                        Circle().strokeBorder(Color.accentColor, lineWidth: 2)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(title)
    }
}

// MARK: - Background Swatches

private struct PlatformAppearanceBackgroundChoices: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rememberedCustomHex: String
    let selection: Binding<PlatformBackgroundStyle?>
    let platform: Platformdescription?
    let defaultBackground: Image

    init(
        selection: Binding<PlatformBackgroundStyle?>,
        platform: Platformdescription? = nil,
        defaultBackground: Image
    ) {
        self.selection = selection
        self.platform = platform
        self.defaultBackground = defaultBackground
        _rememberedCustomHex = State(initialValue: Self.customHex(for: selection.wrappedValue) ?? "#365B51")
    }

    @Environment(\.platformAppearanceLibrary) private var library
    @Environment(\.colorScheme) private var colorScheme
    @Environment(PluginAvailabilityService.self) private var catalog
    @State private var globalImage: CGImage?
    @State private var loadedID: String?
    @State private var dominantColor: PlatformRGBAColor?

    private var store: PlatformAppearanceStore { library?.store ?? .shared }

    private static func customHex(for style: PlatformBackgroundStyle?) -> String? {
        switch style {
        case .customColor(let hex): hex
        case .preset(let preset) where preset == .forest || preset == .ember || preset == .dusk:
            preset.colors.0.hexRGBString
        default: nil
        }
    }

    private var activeCustomHex: String {
        Self.customHex(for: selection.wrappedValue) ?? rememberedCustomHex
    }

    private var backgroundColorStatusLabel: Text {
        let hex = activeCustomHex.uppercased()
        if let matched = PlatformAppearanceOptions.customBackgroundColors.first(where: { $0.id == hex }) {
            return Text(matched.title)
        }
        return Text(verbatim: hex)
    }

    private var customHexBinding: Binding<String?> {
        Binding(
            get: { activeCustomHex },
            set: { hex in
                guard let hex else { return }
                rememberedCustomHex = hex
                selection.wrappedValue = .customColor(hex: hex)
            }
        )
    }

    private var options: [PlatformBackgroundStyle?] {
        let presets: [PlatformBackgroundStyle?] = platform == nil
            ? PlatformBackgroundStyle.appearancePresets
            : [nil, .defaultAsset, .systemSurface, .dominantIconAura, .preset(.graphite)]
        return presets + [.customColor(hex: activeCustomHex)]
    }

    private var tint: PlatformRGBAColor {
        if let dominantColor { return dominantColor }
        if let platform {
            let style = PluginManagementMonogramStyle(pluginID: platform.pluginId, displayName: platform.title)
            let rgb = style.backgroundRGB
            return .init(red: rgb.red, green: rgb.green, blue: rgb.blue)
        }
        return .init(rgb: 0x3B6E8C)
    }

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3)
        let assetID = platform == nil ? nil : store.snapshot.globalBackground.assetID
        let artworkRequest = platform.map {
            ArtworkRequest(dark: colorScheme == .dark, revision: catalog.catalogRevision, liveType: $0.liveType)
        }
        let styles = options
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(styles.indices, id: \.self) { index in swatch(styles[index]) }
        }
        .onChange(of: selection.wrappedValue) { _, style in
            if let hex = Self.customHex(for: style) { rememberedCustomHex = hex }
        }
        .task(id: AssetRequest(id: assetID, revision: store.assetsRevision)) {
            guard let assetID else {
                loadedID = nil
                globalImage = nil
                return
            }
            let image = await (library?.assets ?? .shared).image(for: assetID)
            guard !Task.isCancelled else { return }
            loadedID = assetID
            globalImage = image
        }
        .task(id: artworkRequest) {
            guard let platform, let artworkRequest else { return }
            let artwork = await (library?.artwork ?? .shared).artwork(
                pluginID: platform.pluginId,
                liveType: platform.liveType,
                dark: artworkRequest.dark,
                revision: artworkRequest.revision,
                includesWordmark: false
            )
            if !Task.isCancelled { dominantColor = artwork.dominantColor }
        }

        if case .customColor = selection.wrappedValue {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("卡片底色")
                    Spacer()
                    backgroundColorStatusLabel
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                AppearanceColorBar(palette: .background, selection: customHexBinding)
            }
        }
    }

    private func swatch(_ style: PlatformBackgroundStyle?) -> some View {
        let background = style ?? store.snapshot.globalBackground
        let selected = selection.wrappedValue == style
        let title = style?.appearanceTitle ?? "跟随全局"
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                selection.wrappedValue = style
            }
        } label: {
            VStack(spacing: 6) {
                Color.clear
                    .aspectRatio(1.6, contentMode: .fit)
                    .background {
                        GeometryReader { geometry in
                            PlatformAppearanceBackdrop(
                                style: background,
                                image: loadedID == background.assetID ? globalImage : nil,
                                defaultBackground: defaultBackground,
                                aura: tint,
                                size: geometry.size,
                                blur: style == nil ? store.snapshot.backgroundBlurRadius : 0,
                                scrim: style == nil && store.snapshot.contrastScrimEnabled
                            )
                        }
                    }
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(.primary.opacity(0.10), lineWidth: 1 / max(displayScale, 1)) }
                    .overlay(alignment: .bottomTrailing) {
                        if case .customColor = style {
                            Image(systemName: "eyedropper")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 16, height: 16)
                                .background(.black.opacity(0.28), in: Circle())
                                .padding(5)
                        }
                    }
                    .padding(3)
                    .overlay {
                        if selected {
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(Color.accentColor, lineWidth: 2)
                        }
                    }

                Text(title)
                    .font(selected ? .caption.weight(.semibold) : .caption)
                    .foregroundStyle(selected ? Color.primary : .secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Live Preview

extension PlatformDeviceIdiom {
    var appearancePreviewGridWidth: CGFloat {
        switch self {
        case .phone: 393
        case .pad, .tv: 820
        case .mac: 760
        }
    }
}

public struct PlatformAppearancePreview: View {
    let platform: Platformdescription
    let idiom: PlatformDeviceIdiom
    let defaultBackground: Image
    let catalogRevision: UInt
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    @State private var availableWidth: CGFloat = 0
    let width: CGFloat
    let gridWidth: CGFloat
    let gridSpacing: CGFloat
    let gridPadding: CGFloat
    @Environment(\.platformAppearanceLibrary) private var library
    private var store: PlatformAppearanceStore { library?.store ?? .shared }

    public init(
        platform: Platformdescription,
        idiom: PlatformDeviceIdiom,
        defaultBackground: Image,
        catalogRevision: UInt,
        width: CGFloat,
        gridWidth: CGFloat,
        gridSpacing: CGFloat,
        gridPadding: CGFloat
    ) {
        self.platform = platform
        self.idiom = idiom
        self.defaultBackground = defaultBackground
        self.catalogRevision = catalogRevision
        self.width = width
        self.gridWidth = gridWidth
        self.gridSpacing = gridSpacing
        self.gridPadding = gridPadding
    }

    private var maximumCardHeight: CGFloat {
        #if os(iOS)
        if verticalSizeClass == .compact { return 104 }
        #endif
        return 252
    }

    public var body: some View {
        let snapshot = store.snapshot
        let appearance = snapshot.appearance(for: platform.pluginId)
        let layout = PlatformAppearanceGridLayout(
            idiom: idiom,
            density: snapshot.gridDensity,
            aspect: snapshot.cardAspect,
            metrics: snapshot.metrics(for: idiom),
            spacing: gridSpacing,
            horizontalPadding: gridPadding
        )
        let planner = layout.planner(for: gridWidth > 0 ? gridWidth : idiom.appearancePreviewGridWidth)
        let placement = planner.placements(spansTwoColumns: [appearance.spansTwoColumns]).first
        let cardWidth = placement?.width ?? width
        let height = layout.cardHeight(unitWidth: planner.unitWidth)
        let previewWidth = availableWidth > 0 ? availableWidth : width
        let scale = min(1, previewWidth / max(1, cardWidth), maximumCardHeight / height)
        let sizeLabel = layout.metrics.useCustomMetrics || placement?.span == 2
            ? Text("\(Int(height.rounded())) pt")
            : Text(snapshot.cardAspect.appearanceTitle)
        let caption = placement?.span == 2
            ? Text("实时预览 · \(planner.columnCount) 列 · 跨两列 · \(sizeLabel)")
            : Text("实时预览 · \(planner.columnCount) 列 · \(sizeLabel)")
        VStack(spacing: 10) {
            PlatformAppearanceCard(
                pluginID: platform.pluginId,
                title: platform.title,
                liveType: platform.liveType,
                appearance: appearance,
                snapshot: snapshot,
                idiom: idiom,
                defaultBackground: defaultBackground,
                catalogRevision: catalogRevision
            )
            .frame(width: cardWidth, height: height)
            .scaleEffect(scale)
            .frame(width: cardWidth * scale, height: height * scale)
            .accessibilityHidden(true)

            caption
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(Text("\(platform.title) · \(caption)"))
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            availableWidth = $0
        }
    }
}

// MARK: - Image Import

private struct AppearancePhotoPicker: View {
    let kind: PlatformAppearanceAssetCache.Kind
    let title: LocalizedStringResource
    let onImport: (String) -> Void

    @Environment(\.platformAppearanceLibrary) private var library
    @State private var importFailed = false
    #if os(iOS)
    @State private var selection: PhotosPickerItem?
    #else
    @State private var showsImporter = false
    @State private var selection: URL?
    #endif

    var body: some View {
        picker
            .disabled(selection != nil)
            .accessibilityIdentifier(
                kind == .logo ? "platform.card.importLogo" : "platform.appearance.importBackground"
            )
            .task(id: selection) { await importSelection() }
            .alert("无法导入图片", isPresented: $importFailed) {
                Button("好", role: .cancel) {}
            } message: {
                Text("请确认图片可正常打开，然后重试。")
            }
    }

    private var picker: some View {
        #if os(iOS)
        let caption = title
        return PhotosPicker(selection: $selection, matching: .images) {
            Label {
                Text(caption)
            } icon: {
                Image(systemName: "photo")
            }
        }
        #else
        Button {
            showsImporter = true
        } label: {
            Label {
                Text(title)
            } icon: {
                Image(systemName: "photo")
            }
        }
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url):
                selection = url
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { importFailed = true }
            }
        }
        #endif
    }

    private func importSelection() async {
        guard let selection else { return }
        let store = library?.store ?? .shared
        let cache = library?.assets ?? .shared
        let revision = store.profileRevision
        defer {
            if !Task.isCancelled { self.selection = nil }
        }

        do {
            #if os(iOS)
            guard let data = try await selection.loadTransferable(type: Data.self) else {
                throw PlatformAppearanceAssetCache.AssetError.invalidImage
            }
            let id = try await cache.importImage(data, kind: kind)
            #else
            let id = try await cache.importImage(at: selection, kind: kind)
            #endif
            try Task.checkCancellation()
            guard store.profileRevision == revision else { return }
            onImport(id)
        } catch {
            if !Task.isCancelled { importFailed = true }
        }
    }
}
#endif
