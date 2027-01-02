#if DEBUG
import SwiftUI
import AngelLiveCore

public extension PlaylistPreviewSettingsStore {
    static func inMemoryPreview() -> PlaylistPreviewSettingsStore { .init(store: nil) }
}

#if !os(tvOS)
public struct PlaylistPreviewDemoSettings: View {
    @State private var preferences = PlaylistPreviewSettingsStore.inMemoryPreview()
    @State private var cache = PlaylistCacheSettings(samplePlaylist: 42_600_000, total: 138_400_000)

    public init() {}

    public var body: some View {
        #if os(macOS)
        Form { sections }
            .formStyle(.grouped)
            .frame(maxWidth: 600, maxHeight: .infinity)
        #else
        NavigationStack {
            List { sections }.listStyle(.insetGrouped)
                .environment(\.defaultMinListRowHeight, 44)
                .navigationTitle("设置")
        }
        #endif
    }

    @ViewBuilder private var sections: some View {
        PlaylistPreviewSettingsSection(store: preferences)
        Section("存储与调试") {
            PlaylistCacheRow(cache: cache)
            #if os(iOS)
            PlaylistCacheRow(cache: cache, all: true)
            #endif
        }
    }
}
#endif

public extension View {
    func playlistPreviewSample(_ channel: PlaylistGuideDemoFixtures.Channel) -> some View {
        environment(\.playlistPhoto, channel.photo)
    }
}

extension PlaylistGuideDemoFixtures {
    public func bindingTimeline(scene: String) -> PlaylistTimelineModel {
        let model = PlaylistTimelineModel(snapshot: .init(phase: .ready, programmes: programmes, now: now))
        model.startsUnmatched = scene == "unmatched-empty"
        let picker = model.picker
        picker.name = channels[0].name
        picker.group = channels[0].group
        picker.tvgID = "channel-01"
        picker.artwork = channels[0].artwork
        picker.sources = [.init(id: "source-a", host: "guide.example.invalid"),
                          .init(id: "source-b", host: "list.example.invalid")]
        picker.samples = (0..<24).map { index in
            let source = picker.sources[index % 2]
            let number = String(format: "%02d", index + 1)
            let suffix = ["", " 高清", " 备用", " 高清", " 标清"][index % 5]
            let channel = channels[index < 3 ? 0 : (index - 2) % channels.count]
            let item = programmes[programmes.count / 2 + index % 6]
            let preview = index % 4 == 3 ? "接下来 \(PlaylistProgramme.time(item.start)) · \(item.title)"
                : "正在播：\(item.title)（19:30–20:00）"
            return .init(id: .init(source: source.id, xml: "channel-" + number), name: channel.name + suffix,
                         host: source.host, preview: preview, ambiguous: false)
        }
        switch scene {
        case "unbound-empty": picker.seed(.unbound, reason: .unbound)
        case "timeline-rebind":
            picker.seed(.manual(sourceKey: "source-a", xmlChannelID: "previous"), reason: .needsRebind)
        case "binding-picker":
            picker.seed(picker.samples[1].choice, reason: .manual)
            picker.open()
        default: break
        }
        return model
    }

    static func sample(_ index: Int, now: Date) -> PlaylistPhoto? {
        guard index < 3 else { return nil }
        let level: CoverLevel = [.watchedSnapshot, .networkFrame, .programmePoster][index]
        let width = index == 2 ? 528 : 640
        guard let ctx = CGContext(data: nil, width: width, height: 360, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        if index == 1 { night(ctx) } else { landscape(ctx, warm: index == 2) }
        guard let image = ctx.makeImage() else { return nil }
        let key = ChannelKey(scope: "fixture", instanceID: UUID(), roomID: "room-\(index)")
        let identity = PreviewIdentity(key: key, sourceRevision: "source", contentRevision: "frame")
        return .init(image: image, candidate: .init(level: level, identity: identity, reference: "picture-\(index)",
                                                  capturedAt: now), soft: index == 2)
    }

    private static func shade(_ color: Int, alpha: Double = 1) -> CGColor {
        let c = LogoColor(rgb: color)
        return CGColor(red: c.red, green: c.green, blue: c.blue, alpha: alpha)
    }

    private static func sky(_ ctx: CGContext, _ top: Int, _ bottom: Int) {
        let colors = [shade(top), shade(bottom)] as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                        colors: colors, locations: [0, 1]) else { return }
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 360), end: .zero, options: [])
    }

    private static func landscape(_ ctx: CGContext, warm: Bool) {
        sky(ctx, warm ? 0xE57943 : 0xB9DEF5, warm ? 0xFFDC99 : 0xFFFFFF)
        ctx.setFillColor(shade(warm ? 0xFFF2BE : 0xFFFFFF))
        ctx.fillEllipse(in: CGRect(x: warm ? 300 : 480, y: 215, width: 88, height: 88))
        for ridge in 0..<4 {
            let hue = (warm ? [0xDA7B40, 0xB35637, 0x75372D, 0x402735] :
                              [0xF9FDFF, 0xC6DBE9, 0xE2EFF7, 0xFFFFFF])[ridge]
            ctx.setFillColor(shade(hue))
            ctx.beginPath()
            ctx.move(to: .zero)
            for x in stride(from: 0, through: 650, by: 5) {
                let t = Double(x) / 45 + Double(ridge * 2)
                let height = 236 - Double(ridge * 48) + sin(t * 0.5) * 25 + cos(t) * 18
                    + (ridge < 2 ? sin(t * 3) * 8 + cos(t * 12) * 4 : sin(t) * 5)
                ctx.addLine(to: CGPoint(x: Double(x), y: height))
            }
            ctx.addLine(to: CGPoint(x: 650, y: 0))
            ctx.fillPath()
        }
        for i in 0..<48 {
            let x = 8 + (i * 83) % 620
            let y = 66 + (i * 41) % 76
            let h = 11 + (i * 53) % 65
            ctx.setFillColor(shade(warm ? 0x302334 : 0xAFC6D6, alpha: 0.72))
            ctx.beginPath()
            ctx.move(to: CGPoint(x: x - h / 6, y: y))
            ctx.addLine(to: CGPoint(x: x, y: y + h))
            ctx.addLine(to: CGPoint(x: x + h / 6, y: y))
            ctx.fillPath()
        }
    }

    private static func night(_ ctx: CGContext) {
        sky(ctx, 0x020412, 0x152B49)
        for i in 0..<140 {
            ctx.setFillColor(shade(0xEFF9FF, alpha: i % 5 == 1 ? 0.85 : 0.4))
            ctx.fillEllipse(in: CGRect(x: i * 79 % 640, y: 116 + (i * i * 3) % 233, width: 2, height: 2))
        }
        ctx.setFillColor(shade(0xDFE9FD))
        ctx.fillEllipse(in: CGRect(x: 402, y: 242, width: 42, height: 42))
        ctx.setFillColor(shade(0x080F21))
        ctx.fillEllipse(in: CGRect(x: 412, y: 248, width: 40, height: 40))
        for i in 0..<34 {
            let x = i * 19
            let height = 40 + (i * i * 17 + 24) % 127
            ctx.setFillColor(shade(0x030610))
            ctx.fill(CGRect(x: x, y: 56, width: 24, height: height))
            for y in stride(from: 64, to: height + 48, by: 10) where (i * y) % 7 < 4 {
                ctx.setFillColor(shade(i % 3 == 0 ? 0xC78C4D : 0x6BA6BE, alpha: 0.7))
                ctx.fill(CGRect(x: x + 6, y: y, width: 4, height: 3))
            }
            ctx.setFillColor(shade(0x070B15))
            ctx.fill(CGRect(x: x, y: 0, width: 24, height: 56))
        }
    }
}
#endif
