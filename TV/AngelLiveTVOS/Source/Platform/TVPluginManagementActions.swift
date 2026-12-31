import SwiftUI
import AngelLiveCore
import SharedAssets

struct TVPluginButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 18
    var focusScale: CGFloat = 1.02
    var isPrimary = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(Surface(
            cornerRadius: cornerRadius, focusScale: focusScale, isPrimary: isPrimary,
            destructive: configuration.role == .destructive, isPressed: configuration.isPressed
        ))
    }

    private struct Surface: ViewModifier {
        let cornerRadius: CGFloat
        let focusScale: CGFloat
        let isPrimary: Bool
        let destructive: Bool
        let isPressed: Bool
        @Environment(\.isFocused) private var isFocused
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var foreground: Color {
            if isFocused { return TVSurface.focusForeground }
            return destructive ? Color(red: 1, green: 105 / 255, blue: 97 / 255) : .white
        }

        func body(content: Content) -> some View {
            content
                .foregroundStyle(foreground)
                .tvRowSurface(isFocused: isFocused, isSelected: isPrimary, cornerRadius: cornerRadius,
                    idleFill: destructive ? Color.red.opacity(0.16) : TVSurface.cardFill)
                .scaleEffect(isFocused && !reduceMotion ? focusScale : 1)
                .animation(TVMotion.focusLift(reduceMotion: reduceMotion), value: isFocused)
                .opacity(isEnabled ? (isPressed ? 0.8 : 1) : 0.45)
        }
    }
}

struct TVPluginContextActions: View {
    let pluginID: String
    let manager: PluginSourceManager
    let action: () -> Void
    let open: () -> Void
    var body: some View {
        let phase = TVPluginStatus.phase(pluginID, manager: manager)
        if phase == .update { Button("更新", systemImage: "arrow.down.circle", action: action) }
        if case .failed = phase { Button("重试", systemImage: "arrow.clockwise", action: action) }
        if manager.isPendingInstallation(for: pluginID) {
            Button(phase == .queued ? "取消排队" : "停止", systemImage: "stop", action: action)
        }
        if phase == .install { Button("安装", systemImage: "arrow.down.circle", action: open) }
        Button("查看详情", systemImage: "info.circle", action: open)
        if manager.installedVersion(for: pluginID) != nil {
            // Confirmation stays in the detail view. Enter it with the same safe focus as “查看详情”.
            Button("卸载…", systemImage: "trash", role: .destructive, action: open)
        }
    }
}

struct TVOperationRow: View {
    let title: String
    let symbol: String
    var trailing: String? = nil
    var trailingColor: Color = .secondary
    var disabled = false
    var isLoading = false
    var isPrimary = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 20) {
                Group {
                    if isLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: symbol)
                    }
                }
                .frame(width: TVPluginLayout.actionSymbolSide)
                .accessibilityHidden(true)
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
                if let trailing {
                    Text(trailing).font(TVTypography.cardMeta).foregroundStyle(trailingColor)
                        .monospacedDigit().lineLimit(1)
                }
            }
            .font(TVTypography.panelSection)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, minHeight: TVPluginLayout.actionContentHeight, alignment: .leading)
        }
        .buttonStyle(TVPluginButtonStyle(isPrimary: isPrimary))
        .focusEffectDisabled()
        .disabled(disabled || isLoading)
    }
}

struct TVPluginSectionHeader: View {
    let title: String
    var count: Int? = nil
    var leadingInkInset: CGFloat = TVPluginLayout.headingInkInset
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            Text(title).font(TVTypography.sectionTitle)
            if let count {
                Text(count, format: .number).font(TVTypography.cardMeta).foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.leading, -leadingInkInset)
        .accessibilityAddTraits(.isHeader)
    }
}

struct TVPluginEmptyState: View {
    let title: String
    let message: String
    var body: some View {
        HStack(spacing: TVPluginLayout.actionSpacing) {
            AngelLiveKubaiBadgeIcon(.puzzle, tone: .accent, size: 42, isActive: false)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(TVTypography.cardTitle)
                Text(message).font(TVTypography.cardMeta).foregroundStyle(.secondary)
                    .tvReadableCopy()
            }
        }
        .frame(maxWidth: .infinity, minHeight: TVPluginLayout.cardHeight, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct TVDualColumnLayout<Left: View, Right: View>: View {
    @ViewBuilder let left: () -> Left
    @ViewBuilder let right: () -> Right
    var body: some View {
        HStack(alignment: .top, spacing: TVPluginLayout.pageMargin) {
            left()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            ScrollView {
                right().frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollClipDisabled()
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, TVPluginLayout.pageMargin)
        .padding(.vertical, TVLayout.verticalSafeArea)
        .ignoresSafeArea()
        .background { TVCanvasBackground() }
    }
}

struct TVPluginReaderFocus: ViewModifier {
    let isFocused: Bool

    func body(content: Content) -> some View {
        content.frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if isFocused {
                    RoundedRectangle(cornerRadius: TVPluginLayout.cornerRadius, style: .continuous)
                        .strokeBorder(.white.opacity(0.32), lineWidth: 1.5)
                        .padding(-TVPluginLayout.infoSpacing)
                        .allowsHitTesting(false)
                }
            }
    }
}

struct TVPluginConsentSurface: View {
    let consent: PluginInstallConsentService
    var stopBatch: (() -> Void)? = nil
    @FocusState private var focusContinue: Bool
    @FocusState private var focusMessage: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: TVPluginLayout.actionSpacing) {
            Text(consent.alertTitle).font(TVTypography.panelTitle)
            ViewThatFits(in: .vertical) {
                Text(consent.alertMessage).tvReadableCopy().fixedSize(horizontal: false, vertical: true)
                TVPluginTextReader(paragraphs: [.body(consent.alertMessage)])
                    .focused($focusMessage)
                    .focusEffectDisabled()
                    .modifier(TVPluginReaderFocus(isFocused: focusMessage))
            }
            .font(TVTypography.body)
            TVOperationRow(title: consent.continueButtonTitle, symbol: "checkmark") { consent.resolve(true) }
                .focused($focusContinue)
            if let stopBatch {
                TVOperationRow(title: "跳过此插件", symbol: "forward.end") { consent.resolve(false) }
                TVOperationRow(title: "全部停止", symbol: "stop", action: stopBatch)
            } else {
                TVOperationRow(title: "取消", symbol: "chevron.left") { consent.resolve(false) }
            }
        }
        .padding(TVPluginLayout.focusBleed).frame(maxWidth: 900)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: TVPluginLayout.cornerRadius))
        .padding(.vertical, TVLayout.verticalSafeArea)
        .focusSection()
        .defaultFocus($focusContinue, true)
        .onAppear { focusContinue = true }
    }
}
