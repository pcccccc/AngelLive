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
