import SwiftUI
import AngelLiveCore
import SharedAssets

/// 弹窗与面板标题栏共用的小圆底关闭按钮。
/// 所有弹窗共用此组件,避免样式各自漂移。
struct PanelCloseButton: View {
    let action: () -> Void
    /// 是否绑定 Esc 快捷键关闭(自带 dismiss 的 sheet/popover 无需开启)。
    private let closesOnEscape: Bool
    private let expandsHitTarget: Bool
    private let usesDarkGlassStyle: Bool

    init(
        closesOnEscape: Bool = false,
        expandsHitTarget: Bool = false,
        usesDarkGlassStyle: Bool = false,
        action: @escaping () -> Void
    ) {
        self.expandsHitTarget = expandsHitTarget
        self.closesOnEscape = closesOnEscape
        self.usesDarkGlassStyle = usesDarkGlassStyle
        self.action = action
    }

    var body: some View {
        let glyph = Image(systemName: "xmark")
            .font(.system(size: usesDarkGlassStyle ? 12 : 11, weight: .bold))
            .foregroundStyle(usesDarkGlassStyle ? AnyShapeStyle(Color.white.opacity(0.92)) : AnyShapeStyle(.secondary))
            .frame(width: usesDarkGlassStyle ? 26 : 22, height: usesDarkGlassStyle ? 26 : 22)
            .background(
                usesDarkGlassStyle ? Color.white.opacity(0.16) : Color.primary.opacity(0.06),
                in: Circle()
            )
            .overlay {
                if usesDarkGlassStyle {
                    Circle().strokeBorder(.white.opacity(0.14), lineWidth: 0.75)
                }
            }
        Button(action: action) {
            if expandsHitTarget {
                glyph.frame(width: 44, height: 44).contentShape(Rectangle())
            } else {
                glyph
            }
        }
        .buttonStyle(.plain)
        .padding(expandsHitTarget ? (usesDarkGlassStyle ? -9 : -11) : 0)
        .modifier(EscapeShortcut(enabled: closesOnEscape))
    }

    private struct EscapeShortcut: ViewModifier {
        let enabled: Bool
        func body(content: Content) -> some View {
            if enabled {
                content.keyboardShortcut(.escape, modifiers: [])
            } else {
                content
            }
        }
    }
}

struct PanelIconTile<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.quaternary.opacity(0.55))
            content
        }
        .frame(width: 34, height: 34)
    }
}

struct MacSettingsIconSlot<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content.frame(width: 28, height: 28)
    }
}

struct PanelStatusBadge: View {
    let title: String
    let tint: Color

    init(_ title: String, tint: Color = .secondary) {
        self.title = title
        self.tint = tint
    }

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(tint.opacity(0.12))
            )
    }
}

struct MacFormControls: ViewModifier {
    func body(content: Content) -> some View {
        content.toggleStyle(.switch)
            .tint(AppConstants.Colors.accent)
    }
}

struct MacSettingsRowIcon: View {
    let icon: KubaiIconName
    let palette: AngelLiveSettingIconPalette

    var body: some View {
        SettingRowKubaiIcon(icon, palette: palette, size: 22, frameWidth: 28)
    }
}

struct MacSettingsSwitchRow: View {
    enum Icon {
        case symbol(String, Color)
        case badge(KubaiIconName, AngelLiveSettingIconPalette)
    }

    let title: String
    let subtitle: String
    let icon: Icon
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            PanelNavigationRow(title: title, subtitle: subtitle, showsChevron: false) {
                switch icon {
                case .badge(let name, let palette):
                    MacSettingsRowIcon(icon: name, palette: palette)
                case .symbol(let name, let color):
                    Image(systemName: name)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(color.gradient)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .toggleStyle(.switch)
        .tint(AppConstants.Colors.accent)
        .accessibilityLabel(title)
        .accessibilityHint(subtitle)
    }
}

struct PanelNavigationRow: View {
    let title: String
    let subtitle: String?
    let showsChevron: Bool
    private let titleStyle: AnyShapeStyle
    private let icon: AnyView
    private let titleAccessory: AnyView
    private let trailingContent: AnyView

    init<Icon: View, TitleAccessory: View, Trailing: View>(
        title: String,
        subtitle: String? = nil,
        showsChevron: Bool = true,
        titleColor: Color? = nil,
        @ViewBuilder icon: () -> Icon,
        @ViewBuilder titleAccessory: () -> TitleAccessory,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.showsChevron = showsChevron
        self.titleStyle = titleColor.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.primary)
        self.icon = AnyView(icon())
        self.titleAccessory = AnyView(titleAccessory())
        self.trailingContent = AnyView(trailing())
    }

    init<Icon: View, Trailing: View>(
        title: String,
        subtitle: String? = nil,
        showsChevron: Bool = true,
        titleColor: Color? = nil,
        @ViewBuilder icon: () -> Icon,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            showsChevron: showsChevron,
            titleColor: titleColor,
            icon: icon,
            titleAccessory: { EmptyView() },
            trailing: trailing
        )
    }

    init<Icon: View>(
        title: String,
        subtitle: String? = nil,
        showsChevron: Bool = true,
        titleColor: Color? = nil,
        @ViewBuilder icon: () -> Icon
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            showsChevron: showsChevron,
            titleColor: titleColor,
            icon: icon,
            titleAccessory: { EmptyView() },
            trailing: { EmptyView() }
        )
    }

    var body: some View {
        HStack(spacing: 12) {
            MacSettingsIconSlot {
                icon
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(titleStyle)

                    titleAccessory
                }

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 12)

            trailingContent

            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(minHeight: 34)
        .contentShape(Rectangle())
    }
}
