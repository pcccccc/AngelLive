import AngelLiveCore
import AngelLiveDependencies
import SwiftUI

struct TVPlaylistPreviewSettings: View {
    let store: PlaylistPreviewSettingsStore
    @Environment(\.accessibilityReduceMotion) private var reduced
    @FocusState private var focus: PreviewSettingField?
    var onFocus: (PreviewSettingField) -> Void = { _ in }

    var body: some View {
        TVSettingsGroup(title: "频道预览") {
            ForEach(PreviewSettingField.allCases) { field in
                if field != .external || store.settings.useProgrammePosters {
                    row(field).focused($focus, equals: field)
                }
            }
            Text(PreviewSettingField.footer)
                .font(.system(size: 23)).foregroundStyle(.secondary)
                .lineSpacing(5).fixedSize(horizontal: false, vertical: true)
            if let error = store.error { Text(error).font(.system(size: 23)).foregroundStyle(.red) }
        }
        .onChange(of: focus) { _, value in if let value { onFocus(value) } }
        .animation(reduced ? nil : .snappy(duration: 0.24), value: store.settings.useProgrammePosters)
        .monospacedDigit()
    }

    @ViewBuilder private func row(_ field: PreviewSettingField) -> some View {
        let title = HStack(spacing: 16) {
            Image(systemName: field.icon).font(.system(size: 24, weight: .medium))
                .frame(width: 36).foregroundStyle(field.color(dark: focus != field)).accessibilityHidden(true)
            Text(field.title)
        }
        if let binding = field.toggle(in: store) {
            Button { binding.wrappedValue.toggle() } label: {
                TVSettingRowSurface(title: title, flatFill: .white.opacity(0.07)) { active in
                    TVGraphicalToggleTrack(isOn: binding.wrappedValue, isFocused: active)
                }
            }
            .buttonStyle(TVSettingButtonStyle()).focusEffectDisabled()
            .accessibilityAddTraits(.isToggle)
            .accessibilityValue(binding.wrappedValue ? "已开启" : "已关闭")
        } else {
            Menu {
                Picker(field.title, selection: store.binding(\.liveStreamPreviewMode)) {
                    ForEach(LiveStreamPreviewMode.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
                }
            } label: {
                TVSettingRowSurface(title: title, flatFill: .white.opacity(0.07)) { _ in
                    HStack(spacing: 12) {
                        Text(store.settings.liveStreamPreviewMode.title)
                        Image(systemName: "chevron.forward").accessibilityHidden(true)
                    }
                    .font(.system(size: 23))
                }
            }
            .tvSettingMenuStyle()
            .accessibilityLabel(field.title)
            .accessibilityValue(store.settings.liveStreamPreviewMode.title)
        }
    }
}

struct TVPlaylistCacheRow: View {
    let cache: PlaylistCacheSettings

    var body: some View {
        Button { cache.presenting = true } label: {
            TVSettingRowSurface(title: HStack(spacing: 16) {
                Image(systemName: "trash").font(.system(size: 24)).frame(width: 36)
                    .foregroundStyle(.red).accessibilityHidden(true)
                Text(PlaylistCacheSettings.label)
            }, flatFill: .white.opacity(0.07)) { _ in
                Text(cache.sizeLabel).font(.system(size: 23)).monospacedDigit()
            }
        }
        .buttonStyle(TVSettingButtonStyle()).focusEffectDisabled()
        .disabled(!cache.available)
        .playlistCacheDialog(cache)
    }
}
