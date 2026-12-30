import SwiftUI

/// iOS action buttons. The Button owns its role, action, and enabled state.
public struct AppCTAButtonStyle: ButtonStyle {
    public enum Role: Sendable {
        case primary, compactPrimary, secondaryNeutral, secondaryTinted, sheetConfirm
    }

    public enum Size: Sendable {
        case regular, compact, sheet

        public var height: CGFloat {
            switch self {
            case .regular: 40
            case .compact: 34
            case .sheet: 48
            }
        }

        var textStyle: Font.TextStyle {
            switch self {
            case .regular: .subheadline
            case .compact: .footnote
            case .sheet: .body
            }
        }

        var iconSize: CGFloat { self == .compact ? 12 : 13.5 }
        var spacing: CGFloat { self == .compact ? 5 : 6 }
        var verticalInset: CGFloat { self == .compact ? 7 : 10 }
        var trailingInset: CGFloat { self == .compact ? 16 : 20 }
        var cornerRadius: CGFloat? { self == .sheet ? 14 : nil }
    }

    static let minimumTarget: CGFloat = 44
    let role: Role
    let size: Size
    let hasIcon: Bool
    let isLoading: Bool
    @ScaledMetric private var visualHeight: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Secondary actions can match the size of a neighboring primary action.
    public init(_ role: Role, size: Size = .regular, hasIcon: Bool = false, isLoading: Bool = false) {
        self.role = role
        self.hasIcon = hasIcon
        self.isLoading = isLoading
        self.size = switch role {
        case .primary: .regular
        case .compactPrimary: .compact
        case .sheetConfirm: .sheet
        case .secondaryNeutral, .secondaryTinted: size
        }
        _visualHeight = ScaledMetric(wrappedValue: self.size.height, relativeTo: self.size.textStyle)
    }

    public func makeBody(configuration: Configuration) -> some View {
        let palette = colors(destructive: configuration.role == .destructive)
        let pressed = isEnabled && configuration.isPressed
        let scale = visualHeight / size.height
        return configuration.label
            .labelStyle(CTALabelStyle(spacing: size.spacing, iconSize: size.iconSize * scale))
            .font(.system(size.textStyle, weight: .semibold))
            .multilineTextAlignment(.center)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .opacity(isLoading ? 0 : 1)
            .padding(.leading, size.trailingInset - (hasIcon ? 2 : 0))
            .padding(.trailing, size.trailingInset)
            .padding(.vertical, size.verticalInset * scale)
            .frame(maxWidth: size == .sheet ? .infinity : nil, minHeight: visualHeight)
            .overlay {
                if isLoading {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                }
            }
            .tint(palette.foreground)
            .foregroundStyle(palette.foreground)
            .background {
                if let radius = size.cornerRadius {
                    RoundedRectangle(cornerRadius: radius, style: .continuous).fill(palette.fill)
                } else {
                    Capsule().fill(palette.fill)
                }
            }
            .opacity(isEnabled ? (pressed ? 0.92 : 1) : 0.42)
            .scaleEffect(pressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: pressed)
            .frame(minWidth: Self.minimumTarget, minHeight: max(Self.minimumTarget, visualHeight))
            .contentShape(.rect)
    }

    private func colors(destructive: Bool) -> (foreground: Color, fill: Color) {
        let dark = scheme == .dark
        switch role {
        case .secondaryNeutral:
            return (.primary, Color(ctaRGB: dark ? 0x2C2C2E : 0xF2F3F7))
        case .secondaryTinted:
            return dark
                ? (Color(ctaRGB: 0xFF8B6B), Color(ctaRGB: 0xE85632).opacity(0.18))
                : (Color(ctaRGB: 0xD4431F), Color(ctaRGB: 0xFFF0EB))
        case .primary, .compactPrimary, .sheetConfirm:
            if destructive { return (.white, Color(ctaRGB: 0xCC2D2A)) }
            let fill: UInt32 = contrast == .increased ? 0xC93C1B : (dark ? 0xD64521 : 0xD84622)
            return (.white, Color(ctaRGB: fill))
        }
    }
}

private struct CTALabelStyle: LabelStyle {
    let spacing: CGFloat
    let iconSize: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: spacing) {
            configuration.icon
                .font(.system(size: iconSize, weight: .bold))
                .accessibilityHidden(true)
            configuration.title
        }
    }
}

private extension Color {
    init(ctaRGB value: UInt32) {
        self.init(.sRGB, red: Double(value >> 16) / 255,
                  green: Double((value >> 8) & 0xff) / 255, blue: Double(value & 0xff) / 255)
    }
}
