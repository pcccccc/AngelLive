import AngelLiveCore
import SharedAssets
import SwiftUI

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
    var flatFill: Color? = nil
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
        Group {
            if let flatFill {
                row.background(isFocused ? TVSurface.focusFill : flatFill,
                               in: .rect(cornerRadius: 18, style: .continuous))
            } else {
                row.tvRowSurface(isFocused: isFocused,
                                 idleFill: isDestructive ? .red.opacity(0.15) : TVSurface.cardFill)
            }
        }
        .scaleEffect(isFocused && !reduceMotion && !inSettingsColumn ? (flatFill == nil ? 1.02 : 1.03) : 1)
        .animation(TVMotion.focusLift(reduceMotion: reduceMotion), value: isFocused)
    }

    private var row: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                title.font(.system(size: flatFill == nil ? titleSize : max(26, titleSize), weight: .semibold))
                if let subtitle {
                    subtitle
                        .font(.system(size: flatFill == nil ? subtitleSize : max(23, subtitleSize), weight: .regular))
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
