#if DEBUG
import AngelLiveCore
import AngelLiveDependencies
import SwiftUI

struct TVGuideDemoApp: App {
    var body: some Scene {
        WindowGroup {
            TVGuideDemoPage().preferredColorScheme(.dark)
        }
    }
}

private struct TVGuideDemoPage: View {
    private let scene = PlaylistGuideDemoFixtures.scene
    @State private var data = PlaylistGuideDemoFixtures()
    @State private var open = true
    @State private var editing = false
    @State private var selected = 0
    @FocusState private var card: Int?

    var body: some View {
        ZStack {
            Color.guideRGB(0x171B24)
            switch scene {
            case "preview-settings": TVGuideDemoSettings()
            case "drawer", "empty", "binding-picker", "timeline-rebind", "unmatched-empty", "unbound-empty":
                video
                if open {
                    TVGuideDrawer(model: data.timeline(empty: scene == "empty"),
                                  configure: { editing = true }, close: { open = false })
                } else {
                    TVGuideAction("节目单", symbol: "calendar.badge.clock") { open = true }
                        .frame(width: 300)
                }
            case "editor":
                TVGuideDemoEditor(now: data.now)
            case "switcher", "mixed-switcher":
                video
                VStack(alignment: .leading, spacing: 24) {
                    Text("换台").font(TVTypography.sectionTitle).padding(.leading, TVLayout.horizontalSafeArea)
                    ScrollView(.horizontal) {
                        HStack(spacing: 36) {
                            ForEach(data.channels.indices, id: \.self) { channel($0, switcher: true) }
                        }
                        .padding(.horizontal, TVLayout.horizontalSafeArea)
                    }
                    .scrollClipDisabled().scrollIndicators(.hidden)
                }
                .padding(.vertical, 40)
                .background(Color.black.opacity(0.55))
                .frame(maxHeight: .infinity, alignment: .bottom)
                .defaultFocus($card, 0)
            default:
                VStack(alignment: .leading, spacing: 32) {
                    Text("播放列表").font(TVTypography.pageTitle)
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(TVLayout.gridCardWidth),
                                                                  spacing: TVLayout.gridCardSpacing),
                                             count: TVLayout.gridColumns), alignment: .leading, spacing: 40) {
                        ForEach(data.channels.indices, id: \.self) { channel($0, switcher: false) }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, TVLayout.horizontalSafeArea).padding(.vertical, TVLayout.verticalSafeArea)
                .defaultFocus($card, 0)
            }
        }
        .ignoresSafeArea()
        .foregroundStyle(.white)
        .fullScreenCover(isPresented: $editing) {
            TVGuideDemoEditor(now: data.now).preferredColorScheme(.dark)
        }
    }

    private func channel(_ index: Int, switcher: Bool) -> some View {
        let item = data.channels[index]
        return TVPlaylistCard(name: item.name, group: item.group, guide: item.guide, artwork: item.artwork,
                              width: switcher ? 336 : TVLayout.gridCardWidth, switcher: switcher) {
            selected = index
        }
        .playlistPreviewSample(item)
        .focused($card, equals: index)
    }

    private var video: some View {
        Color.guideRGB(0x171B24)
            .overlay {
                Image(systemName: "play.fill").font(.system(size: 64, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.65))
            }
            .overlay(alignment: .topLeading) {
                Text(data.channels[selected].name).font(TVTypography.sectionTitle)
                    .padding(.horizontal, TVLayout.horizontalSafeArea).padding(.vertical, TVLayout.verticalSafeArea)
            }
            .accessibilityHidden(true)
    }
}

private struct TVGuideDemoSettings: View {
    @State private var preferences = PlaylistPreviewSettingsStore.inMemoryPreview()
    @State private var cache = PlaylistCacheSettings(samplePlaylist: 42_600_000, total: 138_400_000)

    var body: some View {
        HStack(spacing: TVLayout.gridCardSpacing) {
            TVSettingsMenuPreview(title: "频道预览", explanation: PreviewSettingField.footer, summary: Text("设置")) {
                Image(systemName: "play.tv").font(.system(size: 96)).foregroundStyle(Color.guideRGB(0x2DD4BF))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            TVSettingsColumn {
                TVPlaylistPreviewSettings(store: preferences)
                TVSettingsGroup(title: "存储与调试") { TVPlaylistCacheRow(cache: cache) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, TVLayout.horizontalSafeArea)
        .background { TVCanvasBackground() }
    }
}

private struct TVGuideDemoEditor: View {
    let now: Date
    @State private var draft = PlaylistGuideDraft()
    @State private var finished = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                TVGuideSection(draft: draft)
                TVGuideAction("保存播放列表", symbol: "checkmark", primary: true) { finished = true }
            }
            .frame(maxWidth: 1100)
            .padding(.horizontal, 40).padding(.vertical, 48)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.guideRGB(0x171B24))
        .ignoresSafeArea()
        .onAppear { PlaylistGuideDemoFixtures.populate(draft, now: now) }
        .alert("演练结束，未保存任何设置", isPresented: $finished) { Button("好") {} }
        .tvBackCommand { dismiss() }
    }
}
#endif
