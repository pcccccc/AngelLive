#if DEBUG
import AngelLiveCore
import AngelLiveDependencies
import SwiftUI

struct MacGuideDemoApp: App {
    var body: some Scene {
        Window("播放列表", id: "playlist-guide-demo") {
            MacGuideDemoPage()
                .frame(minWidth: 540, minHeight: 420)
                .preferredColorScheme(PlaylistGuideDemoFixtures.appearance)
                .onAppear { NSApp.activate() }
        }
        .defaultSize(width: 1280, height: 820)
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)
    }
}

private struct MacGuideDemoPage: View {
    private let scene = PlaylistGuideDemoFixtures.scene
    @State private var data = PlaylistGuideDemoFixtures()
    @State private var selected = 0
    @State private var editing = false
    @State private var open = true

    var body: some View {
        Group {
            switch scene {
            case "editor":
                MacGuideDemoEditor(now: data.now)
            case "switcher", "player", "empty":
                ZStack(alignment: .trailing) {
                    Color.guideRGB(0x171B24).overlay {
                        Image(systemName: "play.fill").font(.system(size: 38)).foregroundStyle(.white.opacity(0.76))
                    }
                    .overlay(alignment: .topLeading) {
                        Text(data.channels[selected].name).font(.headline).foregroundStyle(.white).padding(24)
                    }
                    if !open {
                        Button(scene == "switcher" ? "换台" : "节目单") { open = true }
                            .padding()
                    } else if scene == "switcher" {
                        switcher
                    } else {
                        MacGuideInspector(model: data.timeline(empty: scene == "empty"),
                                          configure: { editing = true }, close: { open = false })
                    }
                }
                .onExitCommand { open = false }
            default:
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 245, maximum: 330), spacing: 20)],
                              alignment: .leading, spacing: 24) {
                        ForEach(data.channels.indices, id: \.self) { index in
                            let item = data.channels[index]
                            MacPlaylistCard(name: item.name, group: item.group, guide: item.guide, artwork: item.artwork)
                        }
                    }
                    .padding(24)
                }
            }
        }
        .sheet(isPresented: $editing) {
            MacGuideDemoEditor(now: data.now)
                .frame(width: 560, height: 650)
                .preferredColorScheme(PlaylistGuideDemoFixtures.appearance)
        }
    }

    private var switcher: some View {
        VStack(spacing: 4) {
            HStack {
                Text("快速换台").font(.headline)
                Spacer()
                MacGuideIcon(symbol: "xmark", label: "关闭换台") { open = false }
            }
            .padding(.horizontal, 8).padding(.bottom, 8)
            ScrollView {
                ForEach(data.channels.indices, id: \.self) { index in
                    let item = data.channels[index]
                    Button { selected = index } label: {
                        MacPlaylistSwitcherRow(name: item.name, group: item.group, guide: item.guide,
                                               artwork: item.artwork, isCurrent: selected == index)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16).frame(width: 380).background(.regularMaterial)
    }
}

private struct MacGuideDemoEditor: View {
    let now: Date
    @State private var draft = PlaylistGuideDraft()
    @State private var finished = false

    var body: some View {
        VStack(spacing: 0) {
            Form { MacGuideSection(draft: draft) }.formStyle(.grouped)
            HStack {
                Spacer()
                MacPlaylistSaveButton(enabled: draft.editor == nil) { finished = true }
            }.padding(20)
        }
        .frame(maxWidth: 600)
        .frame(maxWidth: .infinity)
        .onAppear { PlaylistGuideDemoFixtures.populate(draft, now: now) }
        .alert("演练结束，未保存任何设置", isPresented: $finished) { Button("好") {} }
    }
}
#endif
