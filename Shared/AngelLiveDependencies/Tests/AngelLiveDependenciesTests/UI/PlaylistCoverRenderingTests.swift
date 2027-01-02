#if os(macOS)
import AngelLiveCore
import SwiftUI
import Testing
@testable import AngelLiveDependencies

/// 使用实际 SwiftUI 合成路径比较同一像素，避免把配色常量本身当作渲染结果。
@MainActor
struct PlaylistCoverRenderingTests {
    @Test func railIsConfinedToThePhotographBottom() throws {
        let white = try frame()
        for scale in [1, 2] {
            let clean = try render(white, progress: nil, scale: scale)
            let playing = try render(white, progress: 0.5, scale: scale)
            let badge = try render(white, progress: nil, badge: true, scale: scale)
            #expect(clean.width == 160 * scale && clean.height == 90 * scale)
            let original = try pixel(clean, x: 105, bottom: 13, scale: scale)
            let scrim = try pixel(playing, x: 105, bottom: 13, scale: scale)
            #expect(original.red >= 250 && scrim.red < original.red)
            #expect(try pixel(playing, x: 105, bottom: 27, scale: scale).red == original.red)
            #expect(try pixel(badge, x: 105, bottom: 27, scale: scale).red < original.red)
            #expect(try pixel(badge, x: 105, bottom: 39, scale: scale).red == original.red)
            // 桌面卡底距 5pt、线高 2.5pt，取底边上方第 6pt 的实心区域。
            let fill = try pixel(playing, x: 42, bottom: 6, scale: scale)
            #expect(fill.red > fill.green && fill.green > fill.blue)
            #expect(abs(Int(fill.red) - 0xE8) <= 3)
            #expect(abs(Int(fill.green) - 0x52) <= 3)
            #expect(abs(Int(fill.blue) - 0x2E) <= 3)
        }
    }

    @Test func logoAndAvatarStayIndependentOfPhotograph() throws {
        let photo = try frame()
        let logo = try render(nil, progress: nil)
        let playing = try render(nil, progress: 0.5)
        #expect(try pixel(logo, x: 122, bottom: 12) == pixel(playing, x: 122, bottom: 12))
        let before = try render(nil, progress: nil, avatar: true)
        let after = try render(photo, progress: 0.5, avatar: true)
        #expect(try pixel(before, x: 14, bottom: 12) == pixel(after, x: 14, bottom: 12))
        #expect(try pixel(before, x: 10, bottom: 6) == pixel(after, x: 10, bottom: 6))
    }

    #if DEBUG
    @Test func noticeStaysConcentricAndBindingLabelFits() throws {
        let model = PlaylistGuideDemoFixtures().bindingTimeline(scene: "timeline-rebind").picker
        for scheme in [ColorScheme.light, .dark] {
            let note = ChannelBindingNotice(model).frame(width: 350).environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: note)
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            #expect(image.width == 700 && image.height == 80)
            let inside = try pixel(image, x: 336, bottom: 12, scale: 2)
            let padding = try pixel(image, x: 336, bottom: 4, scale: 2)
            let trailing = try pixel(image, x: 347, bottom: 20, scale: 2)
            #expect(inside != padding)
            #expect(padding == trailing)
            let button = ImageRenderer(content: ChannelBindingControl(model).environment(\.colorScheme, scheme))
            button.scale = 2
            let label = try #require(button.cgImage)
            #expect(label.height == 88 && label.width > 88)
        }
    }
    #endif

    private func context(_ width: Int, _ height: Int) throws -> CGContext {
        try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
    }

    private func frame() throws -> PlaylistPhoto {
        let buffer = try context(320, 180)
        buffer.setFillColor(CGColor(gray: 1, alpha: 1))
        buffer.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        let key = ChannelKey(scope: "fixture", instanceID: UUID(), roomID: "one")
        let identity = PreviewIdentity(key: key, sourceRevision: "source", contentRevision: "version")
        return PlaylistPhoto(image: try #require(buffer.makeImage()),
            candidate: .init(level: .watchedSnapshot, identity: identity, reference: "frame", capturedAt: .now),
            soft: false)
    }

    private func render(_ photo: PlaylistPhoto?, progress: Double?, badge: Bool = false,
                        scale: Int = 1, avatar: Bool = false) throws -> CGImage {
        let view = ChannelLogoSurface(name: "综合频道 1", artwork: nil, size: .desktop,
                                      progress: progress, avatar: avatar, badge: badge)
            .environment(\.playlistPhoto, photo)
            .environment(\.displayScale, CGFloat(scale))
            .environment(\.colorScheme, .light)
            .frame(width: avatar ? 28 : 160, height: avatar ? 28 : 90)
        let renderer = ImageRenderer(content: view)
        renderer.scale = CGFloat(scale)
        return try #require(renderer.cgImage)
    }

    private func pixel(_ image: CGImage, x: Int, bottom: Int, scale: Int = 1) throws
        -> (red: UInt8, green: UInt8, blue: UInt8) {
        let buffer = try context(image.width, image.height)
        buffer.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try #require(buffer.data).assumingMemoryBound(to: UInt8.self)
        let offset = (image.height - bottom * scale - 1) * buffer.bytesPerRow + x * scale * 4
        return (bytes[offset], bytes[offset + 1], bytes[offset + 2])
    }
}
#endif
