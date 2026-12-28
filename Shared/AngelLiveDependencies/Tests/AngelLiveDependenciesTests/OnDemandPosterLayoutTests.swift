#if os(macOS)
import AngelLiveCore
import AngelLiveDependencies
import SwiftUI
import Testing

@Suite("海报卡片实际排版")
@MainActor
struct OnDemandPosterLayoutTests {
    @Test("单行标题的副文上移一行，双行标题与骨架仍占同样高度")
    func metadataFollowsTitle() throws {
        let single = try render(title: "小城")
        let double = try render(title: "小城\n清晨")
        let skeleton = try render(title: nil)
        #expect(single.width == 128)
        #expect(single.height == 192 + 8 + 60)
        #expect(single.height == double.height && double.height == skeleton.height)

        // 透明封面让上下边界只由文字决定。比较相对移动，不依赖某个系统的字形像素。
        let extraLine = try inkBounds(double).height - inkBounds(single).height
        #expect((14...24).contains(extraLine))
    }

    @Test("仅在宽度足够的非电视卡上显示完整来源，窄卡与电视卡只画进度")
    func sourceSuffixFits() throws {
        let summary = OnDemandFavoriteProgressSummary(position: 14, duration: 60, fractionWatched: 14.0 / 60,
                                                       isCompleted: false, displayText: "看到第 1 集 · 00:14")
        func width(_ cardWidth: CGFloat, showsSource: Bool, metrics: PosterCardMetrics = .standard) throws -> CGFloat {
            let image = try render(title: "小城", width: cardWidth, showsSource: showsSource, metrics: metrics, progress: summary)
            return try inkBounds(image).width
        }
        for cardWidth: CGFloat in [128, 160] {
            let progressOnly = try width(cardWidth, showsSource: false)
            let withSource = try width(cardWidth, showsSource: true)
            #expect(progressOnly == withSource)
        }
        let wide = try width(256, showsSource: true)
        let tv = try width(256, showsSource: true, metrics: .television)
        let progressOnly = try width(256, showsSource: false)
        #expect(wide > progressOnly)
        #expect(tv == progressOnly)
    }

    private func render(title: String?, width: CGFloat = 128, showsSource: Bool = false,
                        metrics: PosterCardMetrics = .standard, progress: OnDemandFavoriteProgressSummary? = nil) throws -> CGImage {
        let type = try #require(LiveType(rawValue: "fixture.source"))
        let room = title.map {
            LiveModel(userName: "剧情", roomTitle: $0, roomCover: "", userHeadImg: "",
                      liveType: type, liveState: nil, userId: "", roomId: "fixture-work",
                      liveWatchedCount: nil, contentCategory: .longVideo)
        }
        let card = OnDemandPoster(room: room, progress: progress, showsSource: showsSource, loadsProgress: false,
                                  metrics: metrics, twoLineMetadataBlockHeight: 60,
                                  titleFont: .system(size: 15, weight: .semibold), subtitleFont: .system(size: 12)) { _ in
            Color.clear.frame(height: 192)
        }
        .frame(width: width)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 1
        return try #require(renderer.cgImage)
    }

    private func inkBounds(_ image: CGImage) throws -> CGRect {
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
                                             bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.clear(bounds)
        context.draw(image, in: bounds)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var ink = CGRect.null
        for y in 0..<image.height {
            for x in 0..<image.width where pixels[y * context.bytesPerRow + x * 4 + 3] > 0 {
                ink = ink.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        #expect(!ink.isNull)
        return ink
    }
}
#endif
