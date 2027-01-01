#if DEBUG
import AngelLiveCore
import AngelLiveDependencies
import SwiftUI
import UIKit

/// 启动参数 -AngelLiveM3UGuideDemo 可接场景名，-GuideAppearance 可选 light 或 dark。
/// 数据只存在此窗口的内存中，不构建播放器、账户、远端台标加载器或生产表单。
struct PlaylistGuideDemo: View {
    static let argument = "-AngelLiveM3UGuideDemo"
    static var enabled: Bool { ProcessInfo.processInfo.arguments.contains(argument) }

    private static func value(_ key: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: key), args.indices.contains(index + 1),
              !args[index + 1].hasPrefix("-") else { return nil }
        return args[index + 1]
    }

    private let scene = Self.value("-GuideScene") ?? Self.value(argument) ?? "list"
    private var appearance: ColorScheme? {
        switch Self.value("-GuideAppearance") {
        case "dark": .dark
        case "light": .light
        default: nil
        }
    }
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
            case "switcher": switcher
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
            Form { PlaylistGuideSection(draft: draft, previewOnly: true) }
                .navigationTitle("播放列表详情")
                .navigationBarTitleDisplayMode(.inline)
                .playlistEditorColumn(canSave: draft.editor == nil) { saved = true }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                }
                .alert("演练结束，未保存任何设置", isPresented: $saved) { Button("好") {} }
                .onAppear {
                    guard !draft.loaded else { return }
                    let auto = ManualGuideSource(address: "https://guide.example.invalid/auto/daily.xml.gz").candidate
                    let first = ManualGuideSource(address: "https://guide.example.invalid/local/schedule.xml")
                    let second = ManualGuideSource(address: "https://guide.example.invalid/extra/weekly.xml.gz")
                    draft.discovered = [auto]
                    draft.automatic = [auto.reference: true]
                    draft.manual = [first, second]
                    draft.enabled = true
                    draft.loaded = true
                    draft.coverage = .init(matched: 156, total: 168, programmes: 5140, updated: now - 720)
                    draft.health[auto.reference] = .init(kind: .ready, text: "已匹配 142/168 台 · 4,820 条节目 · 12 分钟前")
                    draft.health[first.reference] = .init(kind: .ready, text: "已匹配 14/168 台 · 320 条节目 · 16 分钟前")
                    draft.health[second.reference] = .init(kind: .failed, text: "同步失败：XML 解析失败")
                }
        }
    }
}

@MainActor
private struct Fixtures {
    struct Channel {
        let name: String
        let group: String
        let guide: PlaylistCardGuide
        let artwork: PlaylistArtwork?
    }

    let now: Date
    let programmes: [PlaylistProgramme]
    let channels: [Channel]

    init() {
        let calendar = Calendar(identifier: .gregorian)
        let date = calendar.date(from: DateComponents(year: 2026, month: 6, day: 10, hour: 19, minute: 52))!
        now = date
        let titles = ["城市漫步", "午后时光", "科学小课堂", "生活日记", "自然观察", "远方来信", "山海之间", "晚间剧场",
                      "运动时刻", "音乐现场", "星空漫谈", "每日回顾", "夜色掠影"]
        let rows = (-1...1).flatMap { day -> [PlaylistProgramme] in
            let anchor = calendar.date(byAdding: .day, value: day, to: date)!
            return titles.enumerated().map { index, title in
                let start = anchor + Double((index - 6) * 1800 - 1320)
                let brief = index.isMultiple(of: 2) ? "走进山林和海岸，跟随镜头记录四季光影的变化，探访自然之中平凡又生动的故事。" : ""
                return PlaylistProgramme(start: start, end: start + 1800, title: title, brief: brief)
            }
        }
        programmes = rows
        let names = ["综合频道 1", "体育频道 2", "影视频道 3", "纪实频道 4", "文艺频道 5", "新闻频道 6"]
        let groups = ["综合", "运动", "影视", "纪实", "文艺", "资讯"]
        channels = names.indices.map { index in
            let next = PlaylistProgramme(start: date + 480, end: date + 2280, title: index == 1 ? "运动时刻" : "晚间剧场")
            let current = PlaylistProgramme(start: date - Double(1320 - index * 240), end: date + 480,
                                             title: ["山海之间", "", "城市漫步", "自然观察", "音乐现场", ""][index])
            let guide = PlaylistCardGuide(current: [1, 5].contains(index) ? nil : current,
                                          next: index == 5 ? nil : next, at: date)
            return Channel(name: names[index], group: groups[index], guide: guide, artwork: Self.logo(index))
        }
    }

    private static func logo(_ index: Int) -> PlaylistArtwork? {
        guard index != 4 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let size = CGSize(width: 480, height: 240)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            if index == 2 {
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
            if index == 5 {
                let canvas = context.cgContext
                canvas.setFillColor(UIColor(red: 0.10, green: 0.67, blue: 0.70, alpha: 1).cgColor)
                canvas.fillEllipse(in: CGRect(x: 144, y: 24, width: 192, height: 192))
                canvas.setFillColor(UIColor.white.cgColor)
                for (x, height) in [(186, 52), (228, 112), (270, 82)] {
                    canvas.fill(CGRect(x: x, y: 120 - height / 2, width: 24, height: height))
                }
                return
            }
            let text = ["综合 1", "体育 2", "影 3", "纪实 • 自然 4"][index] as NSString
            let color: UIColor = [.white, .black, .systemBlue, .systemTeal][index]
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: index == 3 ? 52 : 84, weight: .heavy), .foregroundColor: color
            ]
            let bounds = text.size(withAttributes: attributes)
            text.draw(at: CGPoint(x: (size.width - bounds.width) / 2, y: (size.height - bounds.height) / 2),
                      withAttributes: attributes)
        }
        return image.cgImage.map(PlaylistArtwork.init(image:))
    }
}
#endif
