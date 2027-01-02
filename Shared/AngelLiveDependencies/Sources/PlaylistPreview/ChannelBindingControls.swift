import SwiftUI
import AngelLiveCore

#if !os(tvOS)
public struct ChannelBindingControl: View {
    @Bindable private var model: ChannelBindingPickerModel
    @Environment(\.colorScheme) private var scheme
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var size
    #endif
    private let drawer: Bool
    private let configure: (() -> Void)?

    public init(_ model: ChannelBindingPickerModel, drawer: Bool = false, configure: (() -> Void)? = nil) {
        self.model = model
        self.drawer = drawer
        self.configure = configure
    }

    public var body: some View {
        let dark = scheme == .dark
        let manual = model.manual
        let gray = Color.guideRGB(dark ? 0x25262B : 0xF2F3F7)
        let blue = dark ? Color.guideRGB(0x388BFD).opacity(0.18) : .guideRGB(0xEBF3FF)
        let ink = Color.guideRGB(dark ? 0xAEAEB2 : 0x636366)
        Button(action: configure ?? model.open) {
            Group {
                if drawer || (!manual && !model.unbound) {
                    Image(systemName: "link")
                        .font(.system(size: drawer ? 15 : 13.5, weight: .semibold))
                        .foregroundStyle(drawer ? Color.white : ink)
                        .frame(width: drawer ? 34 : 28, height: drawer ? 34 : 28)
                        .background(drawer ? .white.opacity(0.1) : gray, in: Circle())
                } else {
                    HStack(spacing: 4) {
                        Text(manual ? "已手动绑定" : "未关联").font(.system(size: 12, weight: .semibold))
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    }
                    .lineLimit(1)
                    .padding(.horizontal, 10).frame(height: 26)
                    .foregroundStyle(manual ? .guideRGB(dark ? 0x68A4FA : 0x1D6FE8) : ink)
                    .background(manual ? blue : gray, in: Capsule(style: .continuous))
                }
            }
            .frame(minWidth: 44, minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(configure == nil ? "频道绑定设置" : "配置节目单")
        .accessibilityValue(model.status)
        #if os(macOS)
        .popover(isPresented: $model.presented, arrowEdge: .leading) {
            ChannelBindingPicker(model: model).frame(width: 380, height: 480)
        }
        #else
        .sheet(isPresented: $model.presented) {
            if #available(iOS 18.0, *), size == .regular {
                ChannelBindingPicker(model: model)
                    .frame(idealWidth: 540, idealHeight: 640)
                    .presentationSizing(.form)
            } else {
                ChannelBindingPicker(model: model).presentationDetents([.large])
            }
        }
        #endif
    }
}

public struct ChannelBindingNotice: View {
    let model: ChannelBindingPickerModel
    @Environment(\.colorScheme) private var scheme

    public init(_ model: ChannelBindingPickerModel) { self.model = model }

    public var body: some View {
        if let warning = model.warning {
            let dark = scheme == .dark
            HStack(spacing: 8) {
                Circle().fill(Color.guideRGB(dark ? 0xFBBF24 : 0xD97706)).frame(width: 6, height: 6)
                Text(warning).font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.guideRGB(dark ? 0xFCD34D : 0x92400E))
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // 视觉按钮固定为 28pt，点击区域在背景之外各扩展 8pt。
                Button(action: model.open) {
                    Text("重新绑定").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.guideRGB(dark ? 0xFDE68A : 0x78350F))
                        .padding(.horizontal, 10).frame(height: 28)
                        .background(dark ? Color.guideRGB(0xFBBF24).opacity(0.24) : .guideRGB(0xFDE68A),
                                    in: .rect(cornerRadius: 6, style: .continuous))
                        .frame(height: 44).contentShape(.rect)
                }
                .buttonStyle(.plain).fixedSize().padding(.vertical, -8)
            }
            .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 6)
            .frame(minHeight: 40, maxHeight: 48).fixedSize(horizontal: false, vertical: true)
            .background(dark ? Color.guideRGB(0xF59E0B).opacity(0.15) : .guideRGB(0xFFF8EB),
                        in: .rect(cornerRadius: 12, style: .continuous))
        }
    }
}

public struct ChannelBindingEmptyActions: View {
    let model: ChannelBindingPickerModel
    let refresh: () -> Void
    @Environment(\.colorScheme) private var scheme

    public init(_ model: ChannelBindingPickerModel, refresh: @escaping () -> Void) {
        self.model = model
        self.refresh = refresh
    }

    public var body: some View {
        let dark = scheme == .dark
        HStack(spacing: 10) {
            if model.unbound {
                action("更改绑定设置", ink: .guideRGB(dark ? 0xFF8B6B : 0xD4431F),
                       fill: dark ? .guideRGB(0xE85632).opacity(0.18) : .guideRGB(0xFFF0EB), run: model.open)
            } else {
                action("手动绑定频道", ink: .white, fill: .guideRGB(dark ? 0xD64521 : 0xD84622), run: model.open)
                action("刷新节目源", ink: .primary, fill: .guideRGB(dark ? 0x2C2C2E : 0xF2F3F7), run: refresh)
            }
        }
    }

    private func action(_ text: String, ink: Color, fill: Color, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(text).font(.system(size: 14, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.85)
                .foregroundStyle(ink).padding(.horizontal, 16).frame(height: 38)
                .background(fill, in: Capsule(style: .continuous))
                .frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
#endif
