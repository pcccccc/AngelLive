import SwiftUI

enum TVPlayerPanelAppearance {
    static func foreground(isFocused: Bool) -> Color {
        isFocused ? Color(white: 0.09) : .white
    }
}

extension View {
    @ViewBuilder
    func tvPlayerPanelFrame(in size: CGSize, clampsHeight: Bool = true) -> some View {
        let width = min(size.width * 0.4, 640)
        if clampsHeight {
            frame(width: width, height: max(0, size.height - 2 * TVFullUILayout.drawerVerticalInset))
                .padding(.vertical, TVFullUILayout.drawerVerticalInset)
                .padding(.trailing, TVFullUILayout.drawerSideInset)
        } else {
            frame(width: width, height: size.height - 80)
                .padding(.vertical, 40)
                .padding(.trailing, 48)
        }
    }

    @ViewBuilder
    func tvPanelRowHighlight(
        _ focused: Bool, isSelected: Bool = false, idleOpacity: Double = 0, isGrouped: Bool = false
    ) -> some View {
        if isGrouped {
            frame(height: 64)
                .tvFullUIRowSurface(
                    isFocused: focused, isSelected: isSelected,
                    cornerRadius: TVFullUILayout.groupedRowRadius,
                    idleFill: idleOpacity == 0 ? .clear : TVFullUISurface.cardFill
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
                title.font(TVFullUIType.panelTitle).accessibilityAddTraits(.isHeader)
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
    @Environment(\.usesFullUI) private var usesFullUI
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isFocused: Bool
    var isBack = false
    let action: () -> Void

    var body: some View {
        if usesFullUI {
            Button(action: action) {
                Image(systemName: isBack ? "chevron.backward" : "xmark")
                    .font(TVFullUIType.panelSection)
                    .frame(width: TVFullUILayout.minControlSize, height: TVFullUILayout.minControlSize)
            }
            .modifier(TVFullUIPlayerControlButtonModifier(enabled: true, isFocused: isFocused, shape: .circle))
            .accessibilityLabel(isBack ? "返回" : "关闭")
        } else {
            Button(action: action) {
                Image(systemName: "xmark")
                    .font(.system(size: 22, weight: .bold))
                    .frame(width: 50, height: 50)
            }
            .buttonStyle(TVPanelCloseButtonStyle(isFocused: isFocused, reduceMotion: reduceMotion))
            .accessibilityLabel("关闭")
        }
    }
}

struct TVPlayerLockBadge: View {
    let title: String

    var body: some View {
        Text(title)
            .font(TVFullUIType.badge)
            .foregroundStyle(.black)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(.orange, in: Capsule())
            .lineLimit(1)
    }
}
