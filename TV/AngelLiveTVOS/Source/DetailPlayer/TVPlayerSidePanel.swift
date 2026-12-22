import SwiftUI

enum TVPlayerPanelAppearance {
    static func foreground(isFocused: Bool) -> Color {
        isFocused ? Color(white: 0.09) : .white
    }
}

extension View {
    @ViewBuilder
    func tvPlayerPanelFrame(in size: CGSize) -> some View {
        let width = min(size.width * 0.4, 640)
        frame(width: width, height: max(0, size.height - 2 * TVLayout.drawerVerticalInset))
            .padding(.vertical, TVLayout.drawerVerticalInset)
            .padding(.trailing, TVLayout.drawerSideInset)
    }

    @ViewBuilder
    func tvPanelRowHighlight(
        _ focused: Bool, isSelected: Bool = false, idleOpacity: Double = 0, isGrouped: Bool = false
    ) -> some View {
        if isGrouped {
            frame(height: 64)
                .tvRowSurface(
                    isFocused: focused, isSelected: isSelected,
                    cornerRadius: TVLayout.groupedRowRadius,
                    idleFill: idleOpacity == 0 ? .clear : TVSurface.cardFill
                )
        } else {
            let resting = isSelected ? Color.accentColor.opacity(0.22) : .white.opacity(idleOpacity)
            foregroundStyle(TVPlayerPanelAppearance.foreground(isFocused: focused))
                .background(focused ? Color.white : resting, in: .rect(cornerRadius: 16, style: .continuous))
                .contentShape(Rectangle())
        }
    }

    func tvPlayerPanelSurface() -> some View {
        padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .tvStaticPanelSurface(cornerRadius: 28)
            .foregroundStyle(.white)
            .focusSection()
    }
}

struct TVPlayerPanelHeader<Close: View>: View {
    let title: Text
    var subtitle: Text? = nil
    @ViewBuilder var close: () -> Close

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                title.font(TVTypography.panelTitle).accessibilityAddTraits(.isHeader)
                if let subtitle {
                    subtitle.font(.system(size: 24, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            close()
        }
        .foregroundStyle(.white)
    }
}

struct TVPlayerPanelCloseButton: View {
    let isFocused: Bool
    var isBack = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isBack ? "chevron.backward" : "xmark")
                .font(TVTypography.panelSection)
                .frame(width: TVLayout.minControlSize, height: TVLayout.minControlSize)
        }
        .modifier(TVPlayerControlButtonModifier(isFocused: isFocused, shape: .circle))
        .accessibilityLabel(isBack ? "返回" : "关闭")
    }
}

struct TVPlayerLockBadge: View {
    let title: String

    var body: some View {
        Text(title)
            .font(TVTypography.badge)
            .foregroundStyle(.black)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(.orange, in: Capsule())
            .lineLimit(1)
    }
}
