import AngelLiveCore
import AVFoundation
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

    @Test func toneMapsExtendedHeadroomToStandardRGB() async throws {
        if #available(macOS 15, iOS 18, tvOS 18, *) {
            let image = CIImage(cgImage: try pattern(480, 270), options: [.contentHeadroom: 4.0])
            #expect(image.contentHeadroom == 4)
            let encoded = try #require(await PreviewImageEncoder.encode(image))
            let decoded = try #require(CIImage(data: encoded.jpeg))
            #expect(decoded.contentHeadroom <= 1)
            #expect(decoded.colorSpace?.name == CGColorSpace.sRGB)
        }
    }

    @Test @MainActor func sharesOwnerFrameWithoutConnectingOrInstallingOutput() async throws {
        let asset = AVMutableComposition()
        let item = AVPlayerItem(asset: asset)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        item.add(output)
        let before = item.outputs.map(ObjectIdentifier.init)
        var buffer: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess)
        let pixels = try #require(buffer)
        let reader = Task { await AVPreviewFrameExchange.next(for: item) }
        let start = ContinuousClock.now
        while !AVPreviewFrameExchange.isRequested(for: item) && start.duration(to: .now) < .seconds(1) {
            await Task.yield()
        }
        try #require(AVPreviewFrameExchange.isRequested(for: item))
        AVPreviewFrameExchange.offer(pixels, from: output, item: item, orientation: .identity)
        let image = try #require(await reader.value)
        #expect(image.extent.size == CGSize(width: 320, height: 180))
        #expect(!AVPreviewFrameExchange.isRequested(for: item))
        #expect(item.outputs.map(ObjectIdentifier.init) == before)
        #expect(item.asset === asset)
        #expect(item.accessLog()?.events.isEmpty != false)
    }

    @Test func disabledSamplingDoesNotConsumeNextTenMinutes() {
        let id = PreviewIdentity(key: .init(scope: "scope", instanceID: UUID(), roomID: "channel"),
                                 sourceRevision: "a", contentRevision: "b")
        let session = UUID()
        let start = ContinuousClock.now
        var gate = PlaybackSamplingGate()
        func event(_ progress: Double) -> PreviewPlaybackSample {
            .init(session: session, identity: id, progress: progress, stable: true, foreground: true)
        }
        let first = gate.take(event(0), now: start)
        let due = gate.take(event(3), now: start.advanced(by: .seconds(3)))
        #expect(!first)
        #expect(due)
        gate.skipDisabledAttempt(event(3))
        let resumed = gate.take(event(4), now: start.advanced(by: .seconds(4)))
        let stable = gate.take(event(7), now: start.advanced(by: .seconds(7)))
        #expect(!resumed)
        #expect(stable)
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
