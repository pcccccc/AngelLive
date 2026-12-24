import AngelLiveCore
import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import Observation
import Testing
@testable import AngelLiveDependencies

@Suite("Smart danmaku avoidance")
@MainActor
struct DanmakuSmartAvoidanceControllerTests {
    @Test("Off and center clearance never access the frame source")
    func spatialModes() async throws {
        let detector = ScriptedDetector([])
        let source = try StubFrameSource()
        let controller = makeController(detector)

        controller.update(input(.off), source: source)
        controller.sample()
        #expect(controller.zones.isEmpty)
        #expect(source.probes == 0)
        #expect(source.captures == 0)
        #expect(source.onChange == nil)

        controller.update(input(.centerClearance), source: source)
        controller.sample()
        #expect(controller.zones == [center])
        #expect(source.probes == 0)
        #expect(source.captures == 0)
        #expect(await detector.calls == 0)
    }

    @Test("Person boxes are smoothed and survive short detection gaps")
    func tracksPeople() async throws {
        let initial = CGRect(x: 0.2, y: 0.4, width: 0.3, height: 0.4)
        let moved = initial.offsetBy(dx: 0.1, dy: 0)
        let detector = ScriptedDetector([[initial], [moved], [], []])
        let source = try StubFrameSource()
        let clock = ManualClock()
        let controller = makeController(detector, now: { clock.now })
        controller.update(input(), source: source)
        #expect(controller.zones.isEmpty)

        await sample(controller)
        #expect(controller.zones == [zone(initial)])
        clock.advance(by: .milliseconds(250))
        await sample(controller)
        let smoothed = try #require(controller.zones.first)
        #expect(abs(smoothed.rect.minX - 38.4) < 0.000001)
        clock.advance(by: .milliseconds(500))
        await sample(controller)
        #expect(controller.zones == [smoothed])
        clock.advance(by: .milliseconds(500))
        await sample(controller)
        #expect(controller.zones.isEmpty)
    }

    @Test("Eight successful empty frames idle until a person returns")
    func idlesOnAnEmptyScene() async throws {
        let person = CGRect(x: 0.2, y: 0.4, width: 0.3, height: 0.4)
        let detector = ScriptedDetector(Array(repeating: [], count: 8) + [[person]])
        let source = try StubFrameSource()
        let controller = makeController(detector)
        controller.update(input(), source: source)
        let normal = controller.samplingInterval

        for _ in 0..<7 {
            await sample(controller)
            #expect(controller.samplingInterval == normal)
        }
        await sample(controller)
        #expect(controller.samplingInterval == .seconds(1))
        #expect(controller.zones.isEmpty)
        await sample(controller)
        #expect(controller.samplingInterval == normal)
        #expect(controller.zones == [zone(person)])
    }

    @Test("Sub-point tracking jitter is silent until cumulative movement crosses the publication threshold")
    func publishesCumulativeMovement() async throws {
        let initial = CGRect(x: 0.2, y: 0.4, width: 0.3, height: 0.4)
        let moved = initial.offsetBy(dx: 0.01, dy: 0)
        let detector = ScriptedDetector([[initial], [moved], [moved], [moved, .init(x: 0.7, y: 0.5, width: 0.1, height: 0.2)]])
        let source = try StubFrameSource()
        let controller = makeController(detector)
        controller.update(input(), source: source)
        await sample(controller)
        #expect(controller.zones == [zone(initial)])

        await confirmation(expectedCount: 0) { changed in
            _ = withObservationTracking { controller.zones } onChange: { changed() }
            await sample(controller)
            #expect(controller.zones == [zone(initial)])
        }
        await confirmation { changed in
            _ = withObservationTracking { controller.zones } onChange: { changed() }
            await sample(controller)
        }
        let published = try #require(controller.zones.first)
        #expect(abs(published.rect.minX - (0.2 + 0.0064) * videoSize.width) < 0.000001)
        await sample(controller)
        #expect(controller.zones.count == 2)
    }

    @Test("Stream, layout and visibility changes clear zones before another frame")
    func clearsOnIdentityAndVisibilityChanges() async throws {
        let person = CGRect(x: 0.2, y: 0.4, width: 0.3, height: 0.4)
        let detector = ScriptedDetector([[person], [person], [person]])
        let source = try StubFrameSource()
        let controller = makeController(detector)
        controller.update(input(), source: source)
        await sample(controller)
        #expect(controller.zones == [zone(person)])

        let replacement = input(mediaID: "source-b")
        #expect(controller.zones(for: replacement).isEmpty)
        controller.update(replacement, source: source)
        #expect(controller.zones.isEmpty)
        await sample(controller)
        #expect(controller.zones == [zone(person)])

        controller.update(input(mediaID: "source-b", displayMode: .stretch), source: source)
        #expect(controller.zones.isEmpty)
        await sample(controller)
        #expect(controller.zones == [zone(person)])

        controller.update(input(showDanmu: false), source: source)
        #expect(controller.zones.isEmpty)
        #expect(source.onChange == nil)
        controller.sample()
        #expect(source.captures == 3)
    }

    @Test("At most one inference runs and cancelled generations cannot publish")
    func discardsInferenceFromPreviousStream() async throws {
        let person = CGRect(x: 0.2, y: 0.4, width: 0.3, height: 0.4)
        let detector = BlockingDetector()
        let source = try StubFrameSource()
        let controller = makeController(detector)
        controller.update(input(), source: source)
        controller.sample()
        await detector.waitUntilInFlight()
        controller.sample()
        #expect(source.captures == 1)

        controller.update(input(mediaID: "source-b"), source: source)
        controller.sample()
        #expect(source.captures == 1)
        await detector.complete(with: [person])
        await controller.waitForCurrentDetection()
        #expect(controller.zones.isEmpty)

        controller.sample()
        await detector.waitUntilInFlight()
        await detector.complete(with: [person])
        await controller.waitForCurrentDetection()
        #expect(source.captures == 2)
        #expect(controller.zones == [zone(person)])
    }

    @Test("Backend replacement and external playback invalidate the last result")
    func clearsOnBackendChanges() async throws {
        let person = CGRect(x: 0.2, y: 0.4, width: 0.3, height: 0.4)
        let source = try StubFrameSource()
        let controller = makeController(ScriptedDetector([[person], [person]]))
        controller.update(input(), source: source)
        await sample(controller)
        #expect(controller.zones == [zone(person)])

        let newItem = NSObject()
        source.state = .ready(player: ObjectIdentifier(source), item: ObjectIdentifier(newItem), size: videoSize)
        source.onChange?()
        #expect(controller.zones.isEmpty)
        await sample(controller)
        #expect(controller.zones == [zone(person)])

        source.state = .inactive
        source.onChange?()
        #expect(controller.zones.isEmpty)
        controller.sample()
        #expect(source.captures == 2)
        withExtendedLifetime(newItem) {}
    }

    @Test("Window resizing reprojects an in-flight detection without restarting the source")
    func resizeDuringDetection() async throws {
        let person = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        let source = try StubFrameSource()
        let detector = BlockingDetector()
        let controller = makeController(detector)
        controller.update(input(), source: source)
        controller.sample()
        await detector.waitUntilInFlight()
        controller.update(input(container: CGSize(width: 240, height: 90)), source: source)
        await detector.complete(with: [person])
        await controller.waitForCurrentDetection()
        #expect(controller.zones == [.init(rect: CGRect(x: 80, y: 22.5, width: 80, height: 45))])
        controller.update(input(container: CGSize(width: 320, height: 180)), source: source)
        #expect(controller.zones == [.init(rect: CGRect(x: 80, y: 45, width: 160, height: 90))])
        #expect(source.captures == 1)
        #expect(source.suspensions == 0)
    }

    @Test("The one-second lifetime starts when the frame was captured")
    func slowDetectionExpires() async throws {
        let source = try StubFrameSource()
        let detector = BlockingDetector()
        let clock = ManualClock()
        let controller = makeController(detector, now: { clock.now })
        controller.update(input(), source: source)
        controller.sample()
        await detector.waitUntilInFlight()
        clock.advance(by: .milliseconds(1001))
        await detector.complete(with: [CGRect(x: 0, y: 0, width: 1, height: 1)])
        await controller.waitForCurrentDetection()
        #expect(controller.zones.isEmpty)
    }

    @Test("Display rotation changes invalidate the old frame before Vision can publish")
    func rotationDuringDetection() async throws {
        let source = try StubFrameSource()
        let detector = BlockingDetector()
        let controller = makeController(detector)
        controller.update(input(), source: source)
        controller.sample()
        await detector.waitUntilInFlight()
        source.state = .ready(player: ObjectIdentifier(source), size: videoSize,
                              transform: CGAffineTransform(rotationAngle: .pi / 2))
        await detector.complete(with: [CGRect(x: 0, y: 0, width: 1, height: 1)])
        await controller.waitForCurrentDetection()
        #expect(controller.zones.isEmpty)
        #expect(source.captures == 1)
    }

    @Test("Center clearance uses the visible crop and leaves both video edge bands open")
    func visibleCrop() throws {
        let container = CGSize(width: 90, height: 240)
        let mapping = DanmakuSurfaceMapping(videoSize: videoSize, mode: .fill,
                                           surfaceSize: container, containerSize: container)
        #expect(mapping.video.minX < 0)
        #expect(mapping.visible == CGRect(origin: .zero, size: container))
        let source = try StubFrameSource()
        let controller = makeController(ScriptedDetector([]))
        controller.update(input(.centerClearance, displayMode: .fill, container: container), source: source)
        let rect = try #require(controller.zones.first).rect
        #expect(abs(rect.minY - 52.8) < 0.00001 && abs(rect.maxY - 182.4) < 0.00001)
        #expect(abs(rect.minX - 13.5) < 0.00001 && abs(rect.maxX - 76.5) < 0.00001)
        #expect(source.probes == 0)

        let turn = CGAffineTransform(a: 0, b: 2, c: -2, d: 0, tx: 0, ty: 0)
        let screen = CGSize(width: 180, height: 320)
        let rotated = DanmakuSurfaceMapping(videoSize: videoSize, mode: .fit, surfaceSize: videoSize,
                                           containerSize: screen, transform: turn)
        #expect(rotated.video == CGRect(origin: .zero, size: screen))
        #expect(rotated.visible == rotated.video)
        #expect(DanmakuSurfaceMapping.imageOrientation(for: CGAffineTransform(rotationAngle: .pi / 4)) == nil)
    }

    #if canImport(KSPlayer)
    @Test("A decoded buffer is rendered off main, rotated and downscaled before detection")
    func rendersDecodedFrameOffMain() async throws {
        var allocation: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 640, 320, kCVPixelFormatType_32BGRA, nil, &allocation)
        try #require(status == kCVReturnSuccess)
        let pixels = try #require(allocation)
        let source = StubFrameSource(frame: .decoded(pixels, applying: .init(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)))
        let person = CGRect(x: 0.2, y: 0.4, width: 0.3, height: 0.4)
        let detector = ScriptedDetector([[person]])
        let clock = ManualClock()
        await confirmation { createdContext in
            let worker = DanmakuAvoidanceWorker {
                #expect(!Thread.isMainThread)
                createdContext()
                return CIContext(options: [.useSoftwareRenderer: true])
            }
            let controller = DanmakuSmartAvoidanceController(
                detector: detector, worker: worker,
                readBudget: { .init(thermalState: .nominal, isLowPowerModeEnabled: false) },
                now: { clock.now }, automaticallySamples: false
            )
            controller.update(input(), source: source)
            controller.sample()
            controller.sample()
            #expect(source.captures == 1)
            await controller.waitForCurrentDetection()
            #expect(await detector.imageSize == CGSize(width: 160, height: 320))
            #expect(controller.zones == [zone(person)])
        }
    }

    @Test("Captured thumbnails preserve displayed rotation and reflection after the decoder reuses its buffer")
    func independentOrientedThumbnails() async throws {
        let width = 640, height = 320
        var allocation: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &allocation)
        #expect(status == kCVReturnSuccess)
        let pixels = try #require(allocation)
        CVPixelBufferLockBaseAddress(pixels, [])
        let bytes = try #require(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * stride + x * 4
                let tone: UInt8 = x < width / 2 && y < height / 2 ? 255 : 0
                bytes[offset] = tone
                bytes[offset + 1] = tone
                bytes[offset + 2] = tone
                bytes[offset + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        let worker = DanmakuAvoidanceWorker { CIContext(options: [.useSoftwareRenderer: true]) }
        let turns: [(CGAffineTransform, Int)] = [
            (.identity, 0), (.init(rotationAngle: .pi / 2), 1), (.init(rotationAngle: .pi), 3),
            (.init(rotationAngle: -CGFloat.pi / 2), 2), (.init(scaleX: -1, y: 1), 1),
            (.init(scaleX: 1, y: -1), 2), (.init(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0), 0),
            (.init(a: 0, b: -1, c: -1, d: 0, tx: 0, ty: 0), 3)
        ]
        var images: [(CGImage, Int)] = []
        for (transform, quadrant) in turns {
            let orientation = try #require(DanmakuSurfaceMapping.imageOrientation(for: transform))
            let frame = DanmakuAvoidanceFrame.decoded(pixels, applying: orientation)
            let image = try #require(await worker.copySmallImage(frame))
            #expect(image.width == (orientation.a == 0 ? 160 : 320))
            #expect(image.height == (orientation.a == 0 ? 320 : 160))
            images.append((image, quadrant))
        }
        CVPixelBufferLockBaseAddress(pixels, [])
        memset(CVPixelBufferGetBaseAddress(pixels), 0, stride * height)
        CVPixelBufferUnlockBaseAddress(pixels, [])

        for (image, brightQuadrant) in images {
            let data = try #require(image.dataProvider?.data)
            let rendered = try #require(CFDataGetBytePtr(data))
            for quadrant in 0..<4 {
                let x = (quadrant % 2 == 0 ? 1 : 3) * image.width / 4
                let y = (quadrant < 2 ? 1 : 3) * image.height / 4
                let tone = rendered[y * image.bytesPerRow + x * 4]
                #expect(quadrant == brightQuadrant ? tone > 230 : tone < 25)
            }
        }
    }
    #endif

    @Test("Thermal budget and spatial-only sources fall back without taking frames")
    func fallsBackWhenSamplingIsUnavailable() async throws {
        let detector = ScriptedDetector([])
        let source = try StubFrameSource()
        var budget = DanmakuSamplingBudget(thermalState: .nominal, isLowPowerModeEnabled: false)
        let controller = makeController(detector, budget: { budget })
        controller.update(input(), source: source)
        let normal = controller.samplingInterval

        budget.thermalState = .fair
        #expect(controller.samplingInterval == .milliseconds(500))
        budget.thermalState = .nominal
        budget.isLowPowerModeEnabled = true
        #expect(controller.samplingInterval == .milliseconds(500))
        budget.isLowPowerModeEnabled = false
        #expect(controller.samplingInterval == normal)

        budget.thermalState = .serious
        controller.sample()
        #expect(controller.zones == [center])
        #expect(source.suspensions == 1)
        #expect(source.captures == 0)

        budget.thermalState = .critical
        controller.sample()
        #expect(controller.zones == [center])
        #expect(source.captures == 0)

        budget.thermalState = .nominal
        source.state = .spatialOnly
        controller.sample()
        #expect(controller.zones == [center])
        #expect(source.captures == 0)
        #expect(await detector.calls == 0)
    }

    private var center: DanmakuProtectedZone {
        .init(rect: DanmakuVideoGeometry.centerClearanceRect(in: CGRect(origin: .zero, size: videoSize)))
    }

    private func zone(_ rect: CGRect) -> DanmakuProtectedZone {
        .init(rect: DanmakuVideoGeometry.mapVisionNormalizedRect(rect, into: CGRect(origin: .zero, size: videoSize)))
    }

    private func sample(_ controller: DanmakuSmartAvoidanceController) async {
        controller.sample()
        await controller.waitForCurrentDetection()
    }

    private func input(
        _ mode: DanmakuAvoidanceMode = .personPriority,
        showDanmu: Bool = true,
        mediaID: String = "source-a",
        displayMode: DanmakuVideoDisplayMode = .fit,
        container: CGSize = videoSize
    ) -> DanmakuAvoidanceInput {
        .init(mode: mode, showDanmu: showDanmu, isActivelyLocallyVisible: true, mediaID: mediaID,
              videoSize: videoSize, containerSize: container, displayMode: displayMode)
    }

    private func makeController(
        _ detector: any DanmakuPersonDetecting,
        worker: DanmakuAvoidanceWorker = DanmakuAvoidanceWorker(),
        budget: @escaping () -> DanmakuSamplingBudget = {
            .init(thermalState: .nominal, isLowPowerModeEnabled: false)
        },
        now: (() -> ContinuousClock.Instant)? = nil
    ) -> DanmakuSmartAvoidanceController {
        let readNow: () -> ContinuousClock.Instant
        if let now {
            readNow = now
        } else {
            let clock = ManualClock()
            readNow = { clock.now }
        }
        return .init(detector: detector, worker: worker, readBudget: budget, now: readNow, automaticallySamples: false)
    }
}

private let videoSize = CGSize(width: 160, height: 90)

@MainActor
private final class StubFrameSource: DanmakuAvoidanceFrameSource {
    var onChange: (@MainActor () -> Void)?
    lazy var state: DanmakuFrameAvailability = .ready(player: ObjectIdentifier(self), size: videoSize)
    private(set) var captures = 0
    private(set) var probes = 0
    private(set) var suspensions = 0
    private let frame: DanmakuAvoidanceFrame

    init(frame: DanmakuAvoidanceFrame) {
        self.frame = frame
    }

    init() throws {
        let context = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        frame = .image(try #require(context.makeImage()))
    }

    func availability() -> DanmakuFrameAvailability {
        probes += 1
        return state
    }

    func snapshot() -> DanmakuAvoidanceFrame? {
        captures += 1
        return frame
    }

    func suspend() { suspensions += 1 }
}

private actor ScriptedDetector: DanmakuPersonDetecting {
    private var results: [[CGRect]]
    private(set) var calls = 0
    private(set) var imageSize: CGSize?

    init(_ results: [[CGRect]]) {
        self.results = results
    }

    func detectPeople(in image: CGImage) async throws -> [CGRect] {
        calls += 1
        imageSize = CGSize(width: image.width, height: image.height)
        return results.isEmpty ? [] : results.removeFirst()
    }
}

private actor BlockingDetector: DanmakuPersonDetecting {
    private var started: CheckedContinuation<Void, Never>?
    private var result: CheckedContinuation<[CGRect], Never>?

    func detectPeople(in image: CGImage) async throws -> [CGRect] {
        await withCheckedContinuation {
            result = $0
            started?.resume()
            started = nil
        }
    }

    func waitUntilInFlight() async {
        if result == nil {
            await withCheckedContinuation { started = $0 }
        }
    }

    func complete(with rects: [CGRect]) {
        result?.resume(returning: rects)
        result = nil
    }
}

@MainActor
private final class ManualClock {
    private(set) var now = ContinuousClock.now
    func advance(by duration: Duration) { now = now.advanced(by: duration) }
}
