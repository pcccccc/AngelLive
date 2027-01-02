import SwiftUI
import AngelLiveCore

public enum PreviewSettingField: CaseIterable, Identifiable {
    case watch, posters, external, live
    public var id: Self { self }

    public var title: String {
        switch self {
        case .watch: "保存观看快照"
        case .posters: "使用节目海报"
        case .external: "允许加载外域节目海报"
        case .live: "实时画面预览"
        }
    }

    public var icon: String {
        switch self {
        case .watch: "camera.viewfinder"
        case .posters: "photo.on.rectangle.angled"
        case .external: "globe.asia.australia"
        case .live: "play.tv"
        }
    }

    public func color(dark: Bool) -> Color {
        switch self {
        case .watch: .guideRGB(dark ? 0x60A5FA : 0x2563EB)
        case .posters: .guideRGB(dark ? 0xA78BFA : 0x7C3AED)
        case .external: .guideRGB(dark ? 0xFBBF24 : 0xD97706)
        case .live: .guideRGB(dark ? 0x2DD4BF : 0x0D9488)
        }
    }

    @MainActor public func toggle(in store: PlaylistPreviewSettingsStore) -> Binding<Bool>? {
        switch self {
        case .watch: store.binding(\.saveWatchSnapshots)
        case .posters: store.binding(\.useProgrammePosters)
        case .external: store.binding(\.allowExternalPosterDomains)
        case .live: nil
        }
    }

    public static let footer = "观看快照仅复用你正在播放的画面，不额外消耗流量与连接。实时画面预览默认关闭，以避免占用单连接直播源配额；开启后仅在空闲时低频串行取帧，并受每次会话流量上限保护。"
}

public extension LiveStreamPreviewMode {
    var title: String {
        switch self {
        case .off: "关闭"
        case .wifiOnly: "仅 Wi-Fi"
        case .automatic: "自动"
        }
    }
}

#if !os(tvOS)
public struct PlaylistPreviewSettingsSection: View {
    private let store: PlaylistPreviewSettingsStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    public init(store: PlaylistPreviewSettingsStore = .shared) { self.store = store }

    public var body: some View {
        Section {
            ForEach(PreviewSettingField.allCases) { field in
                if field != .external || store.settings.useProgrammePosters {
                    if let binding = field.toggle(in: store) {
                        Toggle(isOn: binding) { label(field) }.toggleStyle(.switch)
                    } else {
                        LabeledContent {
                            Picker(field.title, selection: store.binding(\.liveStreamPreviewMode)) {
                                ForEach(LiveStreamPreviewMode.allCases, id: \.self) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .labelsHidden().pickerStyle(.menu)
                        } label: { label(field) }
                    }
                }
            }
        } header: {
            Text("频道预览")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(PreviewSettingField.footer)
                    #if os(iOS)
                    .font(.footnote)
                    // 沿用节目源表单的增强次级标签色，避免列表页脚再应用一次弱化层级。
                    .foregroundStyle(Color(uiColor: UIColor { traits in
                        .secondaryLabel.resolvedColor(with: traits.modifyingTraits { $0.accessibilityContrast = .high })
                    }))
                    #else
                    .foregroundStyle(.secondary)
                    #endif
                if let error = store.error { Text(error).foregroundStyle(.red) }
            }
        }
        .animation(reduced ? nil : .snappy(duration: 0.24), value: store.settings.useProgrammePosters)
        .monospacedDigit()
    }

    private func label(_ field: PreviewSettingField) -> some View {
        #if os(iOS)
        IOSSettingRowMetrics.label(field.title, symbol: field.icon, color: field.color(dark: scheme == .dark))
        #else
        HStack(spacing: 12) {
            Image(systemName: field.icon)
                .font(.system(size: 19, weight: .medium)).foregroundStyle(field.color(dark: scheme == .dark))
                .frame(width: 24, height: 24).accessibilityHidden(true)
            Text(field.title)
        }
        #endif
    }
}
#endif
