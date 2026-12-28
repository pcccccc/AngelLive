import CoreGraphics
import Foundation
import ImageIO
import Kingfisher
import Testing
import UniformTypeIdentifiers
@testable import AngelLiveDependencies

@Suite("直播卡片静态合成")
struct LiveRoomCoverProcessorTests {
    private func canvas(_ width: Int, _ height: Int) throws -> CGContext {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue |
                                          CGImageAlphaInfo.premultipliedLast.rawValue))
    }

    private func sample(_ image: CGImage, x: Int, y: Int = 90) throws -> Int {
        let context = try canvas(image.width, image.height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
        return Int(bytes[y * context.bytesPerRow + x * 4])
    }

    @Test("竖图与直通临界值使用原始像素比", arguments: [0.5625, 0.8499, 0.85, 1, 16.0 / 9])
    func threshold(_ ratio: Double) {
        #expect(LiveRoomCoverProcessor.needsPortraitComposition(aspect: ratio) == (ratio < 0.85))
    }

    @Test("9:16 图片的底色压暗 45%，主体放大 1.18 倍并从两侧各羽化 10pt")
    func portrait() throws {
        let context = try canvas(180, 320)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 180, height: 320))
        // 底部 12% 深色条在顶部对齐时应完整裁出清晰主体。
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 180, height: 38))
        let source = try #require(context.makeImage())
        let processor = LiveRoomCoverProcessor(width: 160, scale: 2)
        let image = try #require(processor.render(source, aspect: 9 / 16))
        #expect(image.width == 320)
        #expect(image.height == 180)
        let edge = try sample(image, x: 40)
        #expect((137...143).contains(edge))
        #expect(try sample(image, x: 160) >= 252)
        #expect(try sample(image, x: 160, y: 177) >= 252)
        for x in [104, 110, 116] {
            let left = try sample(image, x: x)
            let right = try sample(image, x: 319 - x)
            #expect(abs(left - right) <= 3)
            #expect(left > edge && left < 252)
        }
        #expect(try sample(image, x: 104) < sample(image, x: 110))
        #expect(try sample(image, x: 110) < sample(image, x: 116))
    }

    @Test("临界图和横图直接铺满，无暗底，尺寸与倍率进入处理器缓存键")
    func landscape() throws {
        let processor = LiveRoomCoverProcessor(width: 160, scale: 2)
        #expect(processor.identifier != LiveRoomCoverProcessor(width: 320, scale: 1).identifier)
        #expect(processor.identifier != LiveRoomCoverProcessor(width: 180, scale: 2).identifier)
        for width in [340, 640] {
            let context = try canvas(width, 400)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: 400))
            let bytes = NSMutableData()
            let target = try #require(CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(target, try #require(context.makeImage()), nil)
            try #require(CGImageDestinationFinalize(target))
            let result = try #require(processor.process(item: .data(bytes as Data),
                                                        options: .init([.scaleFactor(2)])))
            #if os(macOS)
            let image = try #require(result.cgImage(forProposedRect: nil, context: nil, hints: nil))
            #else
            let image = try #require(result.cgImage)
            #endif
            #expect(image.width == 320 && image.height == 180)
            #expect(try sample(image, x: 3) >= 252)
            #expect(try sample(image, x: 316) >= 252)
        }
    }
}
