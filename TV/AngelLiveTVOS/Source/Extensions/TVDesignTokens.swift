import AngelLiveCore
import SharedAssets
import SwiftUI

enum TVLayout {
    static let horizontalSafeArea: CGFloat = 80
    static let verticalSafeArea: CGFloat = 60
    static let drawerVerticalInset: CGFloat = 40
    static let drawerSideInset: CGFloat = 48
    static let gridColumns = 4
    static let gridCardWidth: CGFloat = 404
    static let gridCardSpacing: CGFloat = 48
    static let roomCoverRadius: CGFloat = 16
    static let roomInfoHeight: CGFloat = 100
    static let roomInfoSpacing: CGFloat = 20
    static let roomFocusOffset: CGFloat = 8
    static let roomAvatarSize: CGFloat = 44
    static let roomAvatarSpacing: CGFloat = 12
    static let roomTitleSpacing: CGFloat = 4
    static let minControlSize: CGFloat = 56
    static let defaultControlHeight: CGFloat = 66
    static let settingRowHeight: CGFloat = 68
    static let groupedCardRadius: CGFloat = 22
    static let groupedCardPadding: CGFloat = 8
    static let groupedRowRadius: CGFloat = groupedCardRadius - groupedCardPadding
    static let maxReadableMeasure: CGFloat = 880

    /// 传入已扣除左右安全区的内容宽度。四列卡片与顶栏共用同一对齐线。
    static func roomCardWidth(in contentWidth: CGFloat) -> CGFloat {
        let gaps = CGFloat(gridColumns - 1) * gridCardSpacing
        return min(gridCardWidth, max(0, contentWidth - gaps) / CGFloat(gridColumns))
    }

    static func roomCoverHeight(for width: CGFloat) -> CGFloat {
        (width * 9 / 16).rounded(.up)
    }

    static func roomCardHeight(for width: CGFloat) -> CGFloat {
        roomCoverHeight(for: width) + roomInfoHeight
    }

    /// 包含顶部安全区和系统折叠侧栏的留白，调用方按需扣除系统已有的顶部边距。
    static var rootContentTopInset: CGFloat {
        if #available(tvOS 18.0, *) {
            return 2 * verticalSafeArea
        }
        return verticalSafeArea
    }
}

enum TVTypography {
    static let pageTitle = Font.system(size: 48, weight: .bold)
    static let sectionTitle = Font.system(size: 34, weight: .bold)
    static let panelTitle = Font.system(size: 38, weight: .bold)
    static let panelSection = Font.system(size: 26, weight: .semibold)
    static let groupHeader = Font.system(size: 24, weight: .semibold)
    static let body = Font.system(size: 29, weight: .regular)
    static let cardTitleSize: CGFloat = 26
    static let cardMetaSize: CGFloat = 23
    static let cardTitle = Font.system(size: cardTitleSize, weight: .semibold)
    static let cardMeta = Font.system(size: cardMetaSize, weight: .medium)
    static let badge = Font.system(size: 23, weight: .semibold)
}

enum TVSurface {
    static let cardFill = Color.white.opacity(0.07)
    static let cardBorder = Color.white.opacity(0.10)
    static let groupFill = Color.white.opacity(0.06)
    static let groupHeader = Color.white.opacity(0.50)
    static let drawerBorder = Color.white.opacity(0.14)
    static let drawerScrim = Color.black.opacity(0.52)
    static let focusFill = Color.white
    static let focusForeground = Color(red: 17 / 255, green: 19 / 255, blue: 24 / 255)
    static let focusShadow = Color.black.opacity(0.38)
    static let brandCoral = Color(red: 255 / 255, green: 129 / 255, blue: 94 / 255)
    static let selectedFill = brandCoral.opacity(0.22)
}

struct TVCanvasBackground: View {
    @State private var generalSettings = GeneralSettingModel()

    var body: some View {
        Group {
            if generalSettings.generalDisableMaterialBackground {
                Color.shared("sl-background")
            } else {
                Rectangle().fill(.thinMaterial)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    func tvReadableCopy(
        maxWidth: CGFloat? = TVLayout.maxReadableMeasure,
        textAlignment: TextAlignment = .leading,
        frameAlignment: Alignment = .leading
    ) -> some View {
        Group {
            if #available(tvOS 26.0, *) {
                self.lineHeight(.multiple(factor: 1.45))
            } else {
                self.lineSpacing(10)
            }
        }
        .multilineTextAlignment(textAlignment)
        .frame(maxWidth: maxWidth, alignment: frameAlignment)
    }

    func tvReadableCopy(maxWidth: CGFloat? = TVLayout.maxReadableMeasure, centered: Bool) -> some View {
        tvReadableCopy(
            maxWidth: maxWidth,
            textAlignment: centered ? .center : .leading,
            frameAlignment: centered ? .center : .leading
        )
    }

    func tvStaticPanelSurface(cornerRadius: CGFloat = 28) -> some View {
        modifier(TVPanelSurfaceModifier(cornerRadius: cornerRadius, surface: .drawer))
    }

    func tvInnerGroupSurface(cornerRadius: CGFloat = 16) -> some View {
        modifier(TVPanelSurfaceModifier(cornerRadius: cornerRadius, surface: .card))
    }

    func tvRowSurface(
        isFocused: Bool,
        isSelected: Bool = false,
        cornerRadius: CGFloat = 18,
        idleFill: Color = TVSurface.cardFill
    ) -> some View {
        modifier(TVRowSurfaceModifier(
            isFocused: isFocused, isSelected: isSelected, cornerRadius: cornerRadius, idleFill: idleFill
        ))
    }
}

struct TVGroupedCardContainer<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(TVLayout.groupedCardPadding)
            .modifier(TVPanelSurfaceModifier(cornerRadius: TVLayout.groupedCardRadius, surface: .group))
    }
}

private struct TVPanelSurfaceModifier: ViewModifier {
    enum Surface { case card, group, drawer }

    let cornerRadius: CGFloat
    let surface: Surface
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let border = surface == .drawer ? TVSurface.drawerBorder : TVSurface.cardBorder
        content
            .background {
                switch surface {
                case .card:
                    shape.fill(TVSurface.cardFill)
                case .group:
                    shape.fill(TVSurface.groupFill)
                case .drawer:
                    shape.fill(.thinMaterial)
                }
            }
            .overlay {
                shape.strokeBorder(border, lineWidth: 1 / max(displayScale, 1))
                    .allowsHitTesting(false)
            }
            .environment(\.colorScheme, .dark)
    }
}

private struct TVRowSurfaceModifier: ViewModifier {
    let isFocused: Bool
    let isSelected: Bool
    let cornerRadius: CGFloat
    let idleFill: Color
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let accented = isSelected && !isFocused
        let restingBorder = idleFill == .clear ? Color.clear : TVSurface.cardBorder
        let border = isFocused ? Color.clear : (accented ? TVSurface.brandCoral : restingBorder)
        let fill = isFocused ? TVSurface.focusFill : (accented ? TVSurface.selectedFill : idleFill)

        content
            .foregroundStyle(isFocused ? TVSurface.focusForeground : .white)
            .background {
                shape.fill(fill)
                    .shadow(color: isFocused ? TVSurface.focusShadow : .clear, radius: 22, y: 12)
            }
            .overlay {
                shape.strokeBorder(border, lineWidth: accented ? 1.5 : 1 / max(displayScale, 1))
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
    }
}

struct TVPillButtonStyle: ButtonStyle {
    let idleFill: Color
    var isVisible = true
    var idleText: Color = .white
    var showsSelection = false

    static func choice(selected: Bool) -> Self {
        Self(idleFill: selected ? .white.opacity(0.28) : .black.opacity(0.22),
             idleText: selected ? .white : .white.opacity(0.7), showsSelection: selected)
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(TVPillSurface(
            idleFill: idleFill, idleText: idleText, showsSelection: showsSelection,
            isVisible: isVisible, isPressed: configuration.isPressed
        ))
    }
}

private struct TVPillSurface: ViewModifier {
    let idleFill: Color
    let idleText: Color
    let showsSelection: Bool
    let isVisible: Bool
    let isPressed: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .font(.system(size: 28, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 32)
            .frame(height: TVLayout.defaultControlHeight)
            .foregroundStyle(isFocused ? TVSurface.focusForeground : idleText)
            .background {
                Capsule()
                    .fill(isFocused ? TVSurface.focusFill : idleFill)
                    .shadow(color: isFocused ? TVSurface.focusShadow : .clear, radius: 22, y: 12)
            }
            .overlay {
                if showsSelection && !isFocused {
                    Capsule().strokeBorder(.white.opacity(0.9), lineWidth: 1.5)
                        .allowsHitTesting(false)
                }
            }
            .animation(TVMotion.focusLift(reduceMotion: reduceMotion), value: isFocused)
            .opacity(isEnabled ? (isPressed ? 0.8 : 1) : 0.45)
            .opacity(isVisible ? 1 : 0)
            .animation(TVMotion.playerChrome(reduceMotion: reduceMotion), value: isVisible)
            .contentShape(Capsule())
    }
}

// MARK: - Settings

extension EnvironmentValues {
    /// 半屏设置与菜单共用两条固定对齐线。其他场景保留原来的行聚焦放大。
    @Entry var tvSettingsColumn = false
}

struct TVGraphicalToggleTrack: View {
    let isOn: Bool
    let isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        let on = Color(red: 48 / 255, green: 209 / 255, blue: 88 / 255)
        let off = isFocused ? Color.black.opacity(0.16) : Color.white.opacity(0.18)
        let thumbAtRight = isOn == (layoutDirection == .leftToRight)
        Capsule()
            .fill(isOn ? on : off)
            .frame(width: 56, height: 32)
            .overlay {
                Circle().fill(.white).frame(width: 26, height: 26)
                    .offset(x: thumbAtRight ? 12 : -12)
            }
            .animation(TVMotion.focusLift(reduceMotion: reduceMotion), value: isOn)
            .accessibilityHidden(true)
    }
}

/// The button or menu owns focus. Its label and accessory share that focus without adding a second stop.
struct TVSettingRowSurface<Title: View, Accessory: View>: View {
    let title: Title
    var subtitle: Text? = nil
    var minimumHeight = TVLayout.settingRowHeight
    var isDestructive = false
    var fieldIsFocused: Bool? = nil
    @ViewBuilder var accessory: (Bool) -> Accessory
    @Environment(\.isFocused) private var controlIsFocused
    @Environment(\.tvSettingsColumn) private var inSettingsColumn
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .headline) private var titleSize: CGFloat = 26
    @ScaledMetric(relativeTo: .subheadline) private var subtitleSize: CGFloat = 23

    private var isFocused: Bool { fieldIsFocused ?? controlIsFocused }

    private var foreground: Color {
        if isDestructive {
            return isFocused
                ? Color(red: 158 / 255, green: 24 / 255, blue: 21 / 255)
                : Color(red: 255 / 255, green: 105 / 255, blue: 97 / 255)
        }
        return isFocused ? TVSurface.focusForeground : .white
    }

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                title.font(.system(size: titleSize, weight: .semibold))
                if let subtitle {
                    subtitle
                        .font(.system(size: subtitleSize, weight: .regular))
                        .foregroundStyle(foreground.opacity(0.78))
                        .lineSpacing(6)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            accessory(isFocused)
        }
        .multilineTextAlignment(.leading)
        .foregroundStyle(foreground)
        .padding(.horizontal, 24)
        .padding(.vertical, subtitle == nil ? 0 : 16)
        .frame(maxWidth: .infinity, minHeight: minimumHeight, alignment: .leading)
        .tvRowSurface(
            isFocused: isFocused,
            idleFill: isDestructive ? .red.opacity(0.15) : TVSurface.cardFill
        )
        .scaleEffect(isFocused && !reduceMotion && !inSettingsColumn ? 1.02 : 1)
        .animation(TVMotion.focusLift(reduceMotion: reduceMotion), value: isFocused)
    }
}

struct TVSettingButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
    }
}

/// Options share the row surface, while only the individual buttons participate in focus.
private struct TVSettingOptionCard<Options: View>: View {
    let title: LocalizedStringKey
    let value: Text?
    @ViewBuilder var options: Options
    @ScaledMetric(relativeTo: .headline) private var titleSize: CGFloat = 26
    @ScaledMetric(relativeTo: .headline) private var valueSize: CGFloat = 29

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title)
                    .font(.system(size: titleSize, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let value {
                    value
                        .font(.system(size: valueSize, weight: .bold))
                        .monospacedDigit()
                }
            }
            .foregroundStyle(.white)
            HStack(spacing: 12) { options }
                .focusSection()
        }
        .padding(16)
        .tvInnerGroupSurface(cornerRadius: 20)
    }
}

struct TVSegmentedCardRow<Options: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var options: Options

    var body: some View {
        TVSettingOptionCard(title: title, value: nil) { options }
    }
}

struct TVStepperCardRow<Options: View>: View {
    let title: LocalizedStringKey
    let value: Text
    @ViewBuilder var options: Options

    var body: some View {
        TVSettingOptionCard(title: title, value: value) { options.monospacedDigit() }
    }
}

struct TVSettingOptionButton: View {
    let title: String
    var previewAsset: String? = nil
    var isSelected = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            OptionLabel(title: title, previewAsset: previewAsset, isSelected: isSelected)
        }
        .buttonStyle(TVSettingButtonStyle())
        .focusEffectDisabled()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private struct OptionLabel: View {
        let title: String
        let previewAsset: String?
        let isSelected: Bool
        @Environment(\.isFocused) private var isFocused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @ScaledMetric(relativeTo: .headline) private var titleSize: CGFloat = 26

        var body: some View {
            HStack(spacing: 12) {
                if let previewAsset {
                    Image(previewAsset)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 50, height: 30)
                        .clipShape(.rect(cornerRadius: 6, style: .continuous))
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.system(size: titleSize, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 8)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: TVLayout.minControlSize)
            .tvRowSurface(isFocused: isFocused, isSelected: isSelected, cornerRadius: 12)
            .animation(TVMotion.focusLift(reduceMotion: reduceMotion), value: isFocused)
        }
    }
}

struct TVSettingToggleRow: View {
    let title: LocalizedStringKey
    let subtitle: Text?
    @Binding var isOn: Bool

    init(_ title: LocalizedStringKey, subtitle: Text? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.subtitle = subtitle
        _isOn = isOn
    }

    var body: some View {
        Toggle(title, isOn: $isOn)
            .toggleStyle(RowStyle(subtitle: subtitle))
            .focusEffectDisabled()
    }

    private struct RowStyle: ToggleStyle {
        let subtitle: Text?

        func makeBody(configuration: Configuration) -> some View {
            Button { configuration.isOn.toggle() } label: {
                TVSettingRowSurface(title: configuration.label, subtitle: subtitle) { focused in
                    TVGraphicalToggleTrack(isOn: configuration.isOn, isFocused: focused)
                }
            }
            .buttonStyle(TVSettingButtonStyle())
            .accessibilityAddTraits(.isToggle)
            .accessibilityValue(configuration.isOn ? Text("已开启") : Text("已关闭"))
        }
    }
}

/// A label for a native Menu. The menu remains the only focusable control.
struct TVSettingValueRow<Value: View>: View {
    let title: LocalizedStringKey
    let value: Value
    let subtitle: Text?

    init(_ title: LocalizedStringKey, value: Value, subtitle: Text? = nil) {
        self.title = title
        self.value = value
        self.subtitle = subtitle
    }

    var body: some View {
        TVSettingRowSurface(title: Text(title), subtitle: subtitle) { _ in
            HStack(spacing: 12) {
                value.monospacedDigit().lineLimit(2)
                Image(systemName: "chevron.forward").accessibilityHidden(true)
            }
            .font(TVTypography.cardMeta)
        }
    }
}

extension View {
    func tvSettingMenuStyle() -> some View {
        menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(TVSettingButtonStyle())
            .focusEffectDisabled()
    }
}

struct TVSettingActionRow: View {
    let title: LocalizedStringKey
    let subtitle: Text?
    let symbol: String?
    let role: ButtonRole?
    let minimumHeight: CGFloat
    let action: () -> Void

    init(
        _ title: LocalizedStringKey, subtitle: Text? = nil, symbol: String? = nil,
        role: ButtonRole? = nil, minimumHeight: CGFloat = TVLayout.settingRowHeight,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.role = role
        self.minimumHeight = minimumHeight
        self.action = action
    }

    var body: some View {
        Button(role: role, action: action) {
            TVSettingRowSurface(
                title: Text(title), subtitle: subtitle, minimumHeight: minimumHeight, isDestructive: role == .destructive
            ) { _ in
                if let symbol {
                    Image(systemName: symbol).font(TVTypography.cardTitle).accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(TVSettingButtonStyle())
        .focusEffectDisabled()
    }
}

enum TVMotion {
    static func focusCrossfade(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.25)
    }

    static func focusLift(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .snappy(duration: 0.22, extraBounce: 0)
    }

    static func drawerPresent(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .snappy(duration: 0.26, extraBounce: 0)
    }

    static func drawerDismiss(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.20)
    }

    static func panelSubpage(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .snappy(duration: 0.24, extraBounce: 0)
    }

    static func detailCrossfade(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .smooth(duration: 0.22)
    }

    static func playerChrome(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .smooth(duration: 0.24)
    }

    static func shelfGraduation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .spring(duration: 0.34, bounce: 0.08)
    }
}

extension AnyTransition {
    static func tvSubpagePushTransition(isForward: Bool, reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        let distance: CGFloat = isForward ? 28 : -28
        return .asymmetric(
            insertion: .offset(x: distance).combined(with: .opacity),
            removal: .offset(x: -distance).combined(with: .opacity)
        )
    }

    static func tvBottomDrawerTransition(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity)
    }

    static func tvRightDrawerTransition(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity)
    }

    static func tvDetailCrossfadeTransition(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .offset(y: 6).combined(with: .opacity)
    }
}
