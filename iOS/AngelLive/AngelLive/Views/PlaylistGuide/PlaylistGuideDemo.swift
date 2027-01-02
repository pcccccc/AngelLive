#if DEBUG
import AngelLiveCore
import AngelLiveDependencies
import SwiftUI
import UIKit

/// 启动参数 -AngelLiveM3UGuideDemo 可接场景名，-GuideAppearance 可选 light 或 dark。
/// 数据只存在此窗口的内存中，不构建播放器、账户、远端台标加载器或生产表单。
struct PlaylistGuideDemo: View {
    private typealias Fixtures = PlaylistGuideDemoFixtures
    static var enabled: Bool { Fixtures.enabled }
    private let scene = Fixtures.scene
    private var appearance: ColorScheme? { Fixtures.appearance }
    @State private var editing = false
    @State private var selected = 0
    @State private var showGuide = true
    @State private var data = Fixtures()
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            switch scene {
            case "switcher", "mixed-switcher": switcher
            case "preview-settings": PlaylistPreviewDemoSettings()
            case "binding-picker", "timeline-rebind", "unmatched-empty", "unbound-empty": player
            case "portrait", "ipad", "empty", "missing", "loading", "chat": player
            case "landscape", "drawer", "drawer-empty": landscape
            case "editor": DemoEditor(now: data.now)
            default: grid
            }
        }
        .sheet(isPresented: $editing) { DemoEditor(now: data.now).playlistEditorPresentation() }
        .preferredColorScheme(appearance)
    }

    private var grid: some View {
        NavigationStack {
            GeometryReader { bounds in
                let traits = UITraitCollection {
                    $0.displayScale = displayScale
                    $0.horizontalSizeClass = UIUserInterfaceSizeClass(widthClass)
                    $0.preferredContentSizeCategory = UIContentSizeCategory(dynamicTypeSize)
                }
                let metrics = LiveRoomGridMetrics(
                    containerWidth: bounds.size.width, traitCollection: traits,
                    density: scene == "compact" ? .compact : scene == "comfortable" ? .comfortable : .standard,
                    isPad: AppConstants.Device.isIPad, usesPosters: false, isPlaylist: true
                )
                let item = GridItem(.fixed(metrics.itemWidth), spacing: metrics.gridItemSpacing)
                ScrollView {
                    LazyVGrid(columns: Array(repeating: item, count: metrics.columns),
                              alignment: .leading, spacing: metrics.lineSpacing) {
                        ForEach(data.channels.indices, id: \.self) { index in
                            let item = data.channels[index]
                            PlaylistRoomCard(name: item.name, group: item.group, guide: item.guide, artwork: item.artwork,
                                             compact: metrics.itemWidth < 136)
                                .playlistPreviewSample(item)
                        }
                    }
                    .padding(.horizontal, metrics.horizontalPadding)
                    .padding(.vertical, 12)
                }
            }
            .navigationTitle("播放列表").navigationBarTitleDisplayMode(.inline)
        }
    }

    private var switcher: some View {
        NavigationStack {
            GeometryReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(data.channels.indices, id: \.self) { index in
                            let item = data.channels[index]
                            Button { selected = index } label: {
                                PlaylistSwitcherRow(name: item.name, group: item.group, guide: item.guide,
                                                    artwork: item.artwork, showTime: proxy.size.width >= 320,
                                                    current: selected == index)
                                    .playlistPreviewSample(item)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected == index ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                }
            }
            .navigationTitle("换台").navigationBarTitleDisplayMode(.inline)
        }
    }

    private var model: PlaylistTimelineModel {
        if Fixtures.bindingScenes.contains(scene) { return data.bindingTimeline(scene: scene) }
        let phase: PlaylistTimelineModel.Phase
        switch scene {
        case "empty", "drawer-empty": phase = .unconfigured
        case "missing": phase = .empty
        case "loading": phase = .loading
        default: phase = .ready
        }
        return .init(snapshot: .init(phase: phase, programmes: phase == .ready ? data.programmes : [], now: data.now))
    }

    private var landscape: some View {
        ZStack {
            video.accessibilityHidden(showGuide)
            if showGuide {
                PlaylistGuideDrawer(model: model, configure: { editing = true }, close: { showGuide = false })
            } else {
                Button("节目单") { showGuide = true }.foregroundStyle(.white)
            }
        }
    }

    private var player: some View {
        GeometryReader { bounds in
            let width = PlaylistGuideLayout.sidebarWidth
            let sidebar = widthClass == .regular && bounds.size.width >= width + 320
            let panel = PlaylistGuidePanel(model: model, chat: scene == "chat", sidebar: sidebar, configure: { editing = true }) {
                Text(scene == "chat" ? "聊天" : data.channels[0].name)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if sidebar {
                HStack(spacing: 0) { video; panel.frame(width: width) }
            } else {
                VStack(spacing: 0) {
                    video.frame(height: bounds.size.width * 9 / 16)
                    panel
                }
            }
        }
    }

    private var video: some View {
        Color.guideRGB(0x171B24)
            .overlay {
                Image(systemName: "play.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.76))
            }
            .overlay(alignment: .topLeading) {
                Text(data.channels[0].name).font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white).padding(20)
            }
            .accessibilityLabel("播放画面占位")
    }
}

private struct DemoEditor: View {
    let now: Date
    @Environment(\.dismiss) private var dismiss
    @State private var draft = PlaylistGuideDraft()
    @State private var saved = false

    var body: some View {
        NavigationStack {
            Form { PlaylistGuideSection(draft: draft) }
                .navigationTitle("播放列表详情")
                .navigationBarTitleDisplayMode(.inline)
                .playlistEditorColumn(canSave: draft.editor == nil) { saved = true }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                }
                .alert("演练结束，未保存任何设置", isPresented: $saved) { Button("好") {} }
                .onAppear {
                    PlaylistGuideDemoFixtures.populate(draft, now: now)
                }
        }
    }
}
#endif
