#if os(macOS)
import AngelLiveCore
import SwiftUI
import Testing
@testable import AngelLiveDependencies

/// 使用实际 SwiftUI 合成路径比较同一像素，避免把配色常量本身当作渲染结果。
@MainActor
struct PlaylistCoverRenderingTests {
    @Test func bindingFillHasFourPointInsetAndReadableIdentifiers() throws {
        func luminance(_ rgb: (UInt8, UInt8, UInt8)) -> Double {
            func linear(_ byte: UInt8) -> Double {
                let value = Double(byte) / 255
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return linear(rgb.0) * 0.2126 + linear(rgb.1) * 0.7152 + linear(rgb.2) * 0.0722
        }
        for dark in [false, true] {
            let card = Color.guideRGB(dark ? 0x1C1C1E : 0xFFFFFF)
            let sample = card.overlay {
                ChannelBindingPicker.selectionFill(dark: dark, highlighted: false)
            }
            .overlay { Rectangle().fill(GuideIdentifierStyle()).frame(width: 12, height: 12) }
            .frame(width: 340, height: 52)
            .environment(\.colorScheme, dark ? .dark : .light)
            let renderer = ImageRenderer(content: sample)
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            func color(_ x: Int, _ y: Int) throws -> (UInt8, UInt8, UInt8) {
                try pixel(image, x: x, bottom: y, scale: 2)
            }
            let panel = try color(1, 26)
            let tint = try color(20, 26)
            let ink = try color(170, 26)
            #expect(tint != panel)
            for (x, y) in [(3, 26), (337, 26), (170, 3), (170, 49), (5, 5)] {
                #expect(try color(x, y) == panel)
            }
            for (x, y) in [(5, 26), (335, 26), (170, 5), (170, 47), (10, 10)] {
                #expect(try color(x, y) == tint)
            }
            for surface in [tint, panel] {
                let a = luminance(surface), b = luminance(ink)
                let contrast = (max(a, b) + 0.05) / (min(a, b) + 0.05)
                #expect(contrast > 5.5, "dark=\(dark), ink=\(ink), background=\(surface)")
            }
        }
    }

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
