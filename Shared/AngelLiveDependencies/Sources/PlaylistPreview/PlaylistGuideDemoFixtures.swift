#if DEBUG
import AngelLiveCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
public struct PlaylistGuideDemoFixtures {
    public static let argument = "-AngelLiveM3UGuideDemo"
    public static var enabled: Bool { ProcessInfo.processInfo.arguments.contains(argument) }

    private static func value(_ key: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: key), args.indices.contains(index + 1),
              !args[index + 1].hasPrefix("-") else { return nil }
        return args[index + 1]
    }

    public static let scene = Self.value("-GuideScene") ?? Self.value(argument) ?? "list"
    public static var appearance: ColorScheme? {
        switch Self.value("-GuideAppearance") {
        case "dark": .dark
        case "light": .light
        default: nil
        }
    }

    public static func populate(_ draft: PlaylistGuideDraft, now: Date) {
        guard !draft.loaded else { return }
        draft.isFixture = true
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

    public func timeline(empty: Bool = false) -> PlaylistTimelineModel {
        if Self.bindingScenes.contains(Self.scene) { return bindingTimeline(scene: Self.scene) }
        return .init(snapshot: .init(phase: empty ? .unconfigured : .ready,
                              programmes: empty ? [] : programmes, now: now))
    }

    public static let bindingScenes = ["timeline-rebind", "binding-picker", "unmatched-empty", "unbound-empty"]

    public struct Channel {
        public let name: String
        public let group: String
        public let guide: PlaylistCardGuide
        public let artwork: PlaylistArtwork?
        let photo: PlaylistPhoto?
    }

    public let now: Date
    public let programmes: [PlaylistProgramme]
    public let channels: [Channel]

    public init(mixed: Bool = scene == "mixed-list" || scene == "mixed-switcher") {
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
        channels = names.indices.prefix(mixed ? 4 : names.count).map { index in
            let next = PlaylistProgramme(start: date + 480, end: date + 2280, title: index == 1 ? "运动时刻" : "晚间剧场")
            let current = PlaylistProgramme(start: date - Double(1320 - index * 240), end: date + 480,
                                             title: ["山海之间", "夜色掠影", "城市漫步", "自然观察", "音乐现场", ""][index])
            let gap = mixed ? index == 3 : [1, 5].contains(index)
            let guide = PlaylistCardGuide(current: gap ? nil : current,
                                          next: index == 5 ? nil : next, at: date)
            return Channel(name: names[index], group: groups[index], guide: guide, artwork: Self.logo(index),
                           photo: mixed ? Self.sample(index, now: date) : nil)
        }
    }

    private static func logo(_ index: Int) -> PlaylistArtwork? {
        guard index != 4 else { return nil }
        #if os(macOS)
        let size = CGSize(width: 480, height: 240)
        guard let context = CGContext(data: nil, width: 480, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw(index, in: context, size: size)
        return context.makeImage().map(PlaylistArtwork.init(image:))
        #else
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let size = CGSize(width: 480, height: 240)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            draw(index, in: context.cgContext, size: size)
        }
        return image.cgImage.map(PlaylistArtwork.init(image:))
        #endif
    }

    private static func draw(_ index: Int, in canvas: CGContext, size: CGSize) {
        #if os(macOS)
        typealias Ink = NSColor
        typealias Face = NSFont
        #else
        typealias Ink = UIColor
        typealias Face = UIFont
        #endif
        if index == 2 {
            Ink.white.setFill()
            canvas.fill(CGRect(origin: .zero, size: size))
        }
        if index == 5 {
            canvas.setFillColor(Ink(red: 0.10, green: 0.67, blue: 0.70, alpha: 1).cgColor)
            canvas.fillEllipse(in: CGRect(x: 144, y: 24, width: 192, height: 192))
            canvas.setFillColor(Ink.white.cgColor)
            for (x, height) in [(186, 52), (228, 112), (270, 82)] {
                canvas.fill(CGRect(x: x, y: 120 - height / 2, width: 24, height: height))
            }
            return
        }
        let text = ["综合 1", "体育 2", "影 3", "纪实 • 自然 4"][index] as NSString
        let color: Ink = [.white, .black, .systemBlue, .systemTeal][index]
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Face.systemFont(ofSize: index == 3 ? 52 : 84, weight: .heavy), .foregroundColor: color
        ]
        let bounds = text.size(withAttributes: attributes)
        text.draw(at: CGPoint(x: (size.width - bounds.width) / 2, y: (size.height - bounds.height) / 2),
                  withAttributes: attributes)
    }
}
#endif
