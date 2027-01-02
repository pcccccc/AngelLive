import AngelLiveCore
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import AngelLiveDependencies

struct PreviewImageTests {
    private func pattern(_ width: Int, _ height: Int, blank: Bool = false) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        if !blank {
            context.setFillColor(red: 0.9, green: 0.6, blue: 0.4, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        }
        return try #require(context.makeImage())
    }

    private func encoded(_ width: Int, _ height: Int) throws -> Data {
        let data = NSMutableData()
        let output = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, try pattern(width, height), [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "fixture"]
        ] as CFDictionary)
        try #require(CGImageDestinationFinalize(output))
        return data as Data
    }

    @Test func posterSizeAspectAndLimits() throws {
        for (w, h) in [(320, 180), (420, 300), (630, 300), (1280, 720)] {
            let art = try PlaylistArtworkProvider.decode(encoded(w, h), pixels: 960, isPoster: true)
            #expect(art.image.width == min(w, 960))
        }
        for (w, h) in [(319, 180), (320, 179), (320, 480), (419, 300), (631, 300), (4800, 2700)] {
            let data = try encoded(w, h)
            #expect(throws: PlaylistArtworkProvider.Failure.self) {
                try PlaylistArtworkProvider.decode(data, pixels: 960, isPoster: true)
            }
        }
        #expect(throws: PlaylistArtworkProvider.Failure.self) {
            try PlaylistArtworkProvider.decode(Data(count: (2 << 20) + 1), pixels: 960, isPoster: true)
        }
    }

    @Test func rotationDarkFrameAndMetadata() async throws {
        let input = try #require(CIImage(data: encoded(1280, 720)))
        let output = try #require(await PreviewImageEncoder.encode(input, displayTransform: .init(rotationAngle: .pi / 2)))
        #expect(output.pixelHeight == 640 && output.pixelWidth == 360)
        let source = try #require(CGImageSourceCreateWithData(output.jpeg as CFData, nil))
        #expect(CGImageSourceGetCount(source) == 1)
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(exif?[kCGImagePropertyExifUserComment] == nil)
        #expect(props[kCGImagePropertyGPSDictionary] == nil)
        #expect(props[kCGImagePropertyColorModel] as? String == "RGB")
        let blank = try pattern(320, 180, blank: true)
        #expect(await PreviewImageEncoder.encode(blank) == nil)
        let normal = try pattern(320, 180)
        #expect(await PreviewImageEncoder.encode(normal)?.pixelWidth == 320)
    }

    @Test func onlyExistingPlaybackAfterProgressAndCooldown() {
        let id = PreviewIdentity(key: .init(scope: "scope", instanceID: UUID(), roomID: "channel"),
                                 sourceRevision: "a", contentRevision: "b")
        let session = UUID()
        let start = ContinuousClock.now
        var gate = PlaybackSamplingGate()
        var attempts = 0
        func tick(_ seconds: Int, _ progress: Double, _ programme: DateInterval? = nil, background: Bool = false) {
            let event = PreviewPlaybackSample(session: session, identity: id, progress: progress,
                programme: programme, stable: true, foreground: !background)
            if gate.take(event, now: start.advanced(by: .seconds(seconds))) { attempts += 1 }
        }
        let first = DateInterval(start: .now, duration: 4)
        let second = DateInterval(start: first.end, duration: 3600)
        tick(0, 0, first)
        tick(2, 3, first)
        #expect(attempts == 0)
        tick(3, 4, first)
        tick(4, 5, second)
        #expect(attempts == 1)
        tick(6, 7, second)
        tick(605, 606, second)
        #expect(attempts == 2)
        tick(606, 607, second, background: true)
        tick(607, 608, second)
        tick(610, 608, second)
        #expect(attempts == 2)
        tick(611, 612, second)
        #expect(attempts == 3)
    }
}
