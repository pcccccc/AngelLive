import AngelLiveCore
import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import Observation
import VideoToolbox
import Vision
#if canImport(KSPlayer)
import KSPlayer
#endif

public protocol DanmakuPersonDetecting: Sendable {
    /// Returns normalized rectangles with a bottom-left origin in the upright image.
    func detectPeople(in image: CGImage) async throws -> [CGRect]
}

public struct DanmakuAvoidanceInput: Equatable, Sendable {
    public let mode: DanmakuAvoidanceMode
    public let showDanmu: Bool
    public let isActivelyLocallyVisible: Bool
    public let mediaID: String?
    public let videoSize: CGSize
    public let containerSize: CGSize
    public let displayMode: DanmakuVideoDisplayMode

    public init(
        mode: DanmakuAvoidanceMode,
        showDanmu: Bool,
        isActivelyLocallyVisible: Bool,
        mediaID: String?,
        videoSize: CGSize,
        containerSize: CGSize,
        displayMode: DanmakuVideoDisplayMode
    ) {
        self.mode = mode
        self.showDanmu = showDanmu
        self.isActivelyLocallyVisible = isActivelyLocallyVisible
        self.mediaID = mediaID
        self.videoSize = videoSize
        self.containerSize = containerSize
        self.displayMode = displayMode
    }

    var needsZones: Bool {
        mode != .off && showDanmu && isActivelyLocallyVisible
            && containerSize.width.isFinite && containerSize.height.isFinite
            && containerSize.width > 0 && containerSize.height > 0
    }
}

enum DanmakuFrameAvailability: Equatable {
    case inactive
    case waiting
    case spatialOnly
    case ready(player: ObjectIdentifier, item: ObjectIdentifier? = nil, size: CGSize, transform: CGAffineTransform = .identity)
}

/// Both rectangles use player-local, top-left coordinates. The full video rectangle
/// maps detections; the visible part excludes both letterboxing and cropped pixels.
struct DanmakuSurfaceMapping: Equatable {
    let video: CGRect
    let visible: CGRect

    init(videoSize: CGSize, mode: DanmakuVideoDisplayMode, surfaceSize: CGSize,
         containerSize: CGSize, transform: CGAffineTransform = .identity) {
        let local = DanmakuVideoGeometry.displayedVideoRect(videoSize: videoSize, in: surfaceSize, mode: mode)
        let surface = CGRect(origin: .zero, size: surfaceSize)
        func projected(_ rect: CGRect) -> CGRect {
            rect.offsetBy(dx: -surface.midX, dy: -surface.midY).applying(transform)
                .offsetBy(dx: containerSize.width / 2, dy: containerSize.height / 2)
        }
        video = projected(local)
        visible = projected(local.intersection(surface)).intersection(CGRect(origin: .zero, size: containerSize))
    }

    static func flippingYAxis(_ transform: CGAffineTransform) -> CGAffineTransform {
        .init(a: transform.a, b: -transform.b, c: -transform.c, d: transform.d, tx: transform.tx, ty: -transform.ty)
    }

    /// Core Image uses bottom-left coordinates. Keep reflections as well as rotations.
    /// Translation and display scale do not affect the orientation of an upright thumbnail.
    static func imageOrientation(for transform: CGAffineTransform) -> CGAffineTransform? {
        let x = hypot(transform.a, transform.b)
        let y = hypot(transform.c, transform.d)
        guard x.isFinite, y.isFinite, x > 0, y > 0 else { return nil }
        let axes = [transform.a / x, -transform.b / x, -transform.c / y, transform.d / y]
        let snapped = axes.map { $0.rounded() }
        guard zip(axes, snapped).allSatisfy({ abs($0 - $1) < 0.00001 }),
              abs(snapped[0] * snapped[3] - snapped[1] * snapped[2]) == 1 else { return nil }
        return .init(a: snapped[0], b: snapped[1], c: snapped[2], d: snapped[3], tx: 0, ty: 0)
    }
}

enum DanmakuAvoidanceFrame: Sendable {
    case image(CGImage)
    case pixels(CIImage, orientation: CGAffineTransform)

    static func decoded(_ buffer: CVPixelBuffer, applying orientation: CGAffineTransform) -> Self {
        // The immutable, lazy CIImage retains the decoded buffer, preventing pool reuse
        // until the worker has rendered it. No mutable buffer crosses the actor boundary.
        .pixels(CIImage(cvPixelBuffer: buffer), orientation: orientation)
    }
}

@MainActor
protocol DanmakuAvoidanceFrameSource: AnyObject {
    var onChange: (@MainActor () -> Void)? { get set }
    func availability() -> DanmakuFrameAvailability
    func snapshot() -> DanmakuAvoidanceFrame?
    func suspend()
}

struct DanmakuSamplingBudget {
    var thermalState: ProcessInfo.ThermalState
    var isLowPowerModeEnabled: Bool

    var isOverheated: Bool { thermalState == .serious || thermalState == .critical }
}

@MainActor
@Observable
public final class DanmakuSmartAvoidanceController {
    /// Zones in the video container's local coordinates.
    public private(set) var zones: [DanmakuProtectedZone] = []

    @ObservationIgnored private let detector: (any DanmakuPersonDetecting)?
    @ObservationIgnored private let worker: DanmakuAvoidanceWorker
    @ObservationIgnored private var publishedMapping: DanmakuSurfaceMapping?
    @ObservationIgnored private let readBudget: () -> DanmakuSamplingBudget
    @ObservationIgnored private let now: () -> ContinuousClock.Instant
    @ObservationIgnored private let automaticallySamples: Bool
    private var input: DanmakuAvoidanceInput?
    @ObservationIgnored private var source: (any DanmakuAvoidanceFrameSource)?
    @ObservationIgnored private weak var presentationLayer: KSPlayerLayer?
    @ObservationIgnored private var availability: DanmakuFrameAvailability?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var sampling: Task<Void, Never>?
    @ObservationIgnored private var inference: Task<Void, Never>?
    @ObservationIgnored private var powerObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var boxes: [TrackedBox] = []
    @ObservationIgnored private var emptySamples = 0
    @ObservationIgnored private var detectionFailed = false

    public convenience init() {
        self.init(detector: nil)
    }

    public convenience init(detector: any DanmakuPersonDetecting) {
        self.init(detector: Optional(detector))
    }

    init(
        detector: (any DanmakuPersonDetecting)?,
        worker: DanmakuAvoidanceWorker = .shared,
        readBudget: @escaping () -> DanmakuSamplingBudget = {
            let processInfo = ProcessInfo.processInfo
            return DanmakuSamplingBudget(thermalState: processInfo.thermalState,
                                         isLowPowerModeEnabled: processInfo.isLowPowerModeEnabled)
        },
        now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now },
        automaticallySamples: Bool = true
    ) {
        self.detector = detector
        self.worker = worker
        self.readBudget = readBudget
        self.now = now
        self.automaticallySamples = automaticallySamples
    }

    @MainActor deinit {
        releaseSampling()
        inference?.cancel()
    }

    public func zones(for input: DanmakuAvoidanceInput) -> [DanmakuProtectedZone] {
        guard input.needsZones, self.input == input else { return [] }
        return zones
    }

    public func update(_ input: DanmakuAvoidanceInput, playerLayer: KSPlayerLayer? = nil) {
        presentationLayer = input.needsZones ? playerLayer : nil
        #if canImport(KSPlayer)
        if input.needsZones, input.mode == .personPriority, let playerLayer {
            let current = source as? KSDanmakuAvoidanceFrameSource
            let source = current?.layer === playerLayer ? current : KSDanmakuAvoidanceFrameSource(layer: playerLayer)
            update(input, source: source)
            return
        }
        #endif
        update(input, source: nil)
    }

    func update(_ input: DanmakuAvoidanceInput, source requestedSource: (any DanmakuAvoidanceFrameSource)?) {
        guard input.needsZones else {
            stop()
            return
        }
        let newSource = input.mode == .personPriority ? requestedSource : nil
        if let previous = self.input, previous.mediaID == input.mediaID,
           previous.mode == input.mode, source === newSource {
            if previous != input { self.input = input }
            if previous.displayMode != input.displayMode { invalidateDetections() }
            if source != nil { refresh() } else { showCenterClearance(input) }
            return
        }
        releaseSampling()
        invalidateDetections()
        self.input = input
        source = newSource

        guard let source else {
            showCenterClearance(input)
            return
        }
        source.onChange = { [weak self] in self?.refresh() }
        if automaticallySamples { observeBudget() }
        refresh()
    }

    public func stop() {
        guard input != nil else { return }
        releaseSampling()
        invalidateDetections()
        input = nil
        source = nil
        presentationLayer = nil
        setZones([])
    }

    var samplingInterval: Duration {
        if emptySamples >= 8 || availability == .spatialOnly { return .seconds(1) }
        let budget = readBudget()
        if budget.isLowPowerModeEnabled || budget.thermalState == .fair { return .milliseconds(500) }
        #if os(macOS)
        return .milliseconds(250)
        #else
        return .seconds(1.0 / 3)
        #endif
    }

    func sample() {
        refresh(takeSnapshot: true)
    }

    func waitForCurrentDetection() async {
        await inference?.value
    }

    private func refresh(takeSnapshot: Bool = false) {
        guard let input, let source else { return }
        if readBudget().isOverheated {
            if availability != nil || sampling != nil {
                sampling?.cancel()
                sampling = nil
                source.suspend()
                invalidateDetections()
            }
            showCenterClearance(input)
            return
        }

        let state = source.availability()
        if state != availability {
            invalidateDetections()
            availability = state
        }
        switch state {
        case .inactive:
            sampling?.cancel()
            sampling = nil
            setZones([])
        case .spatialOnly:
            sampling?.cancel()
            sampling = nil
            showCenterClearance(input)
        case .waiting:
            startSamplingIfNeeded()
            showCenterClearance(input)
        case let .ready(_, _, frameSize, _):
            startSamplingIfNeeded()
            publishBoxes(in: presentation(input, fallbackSize: frameSize), at: now())
            guard takeSnapshot, inference == nil, let frame = source.snapshot() else { return }
            runDetection(frame, availability: state)
        }
    }

    private func startSamplingIfNeeded() {
        guard automaticallySamples, sampling == nil else { return }
        sampling = Task { [weak self] in
            while let interval = self?.samplingInterval, !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                self?.sample()
            }
        }
    }

    private func runDetection(_ frame: DanmakuAvoidanceFrame, availability: DanmakuFrameAvailability) {
        let generation = generation
        let capturedAt = now()
        inference = Task { [weak self, worker, detector] in
            defer { self?.inference = nil }
            guard !Task.isCancelled else { return }
            let result: [CGRect]?
            do {
                // An unusable frame is a missed sample. Only detector errors trigger fallback.
                guard let boxes = try await worker.detect(frame, using: detector) else { return }
                result = boxes
            } catch {
                result = nil
            }
            guard !Task.isCancelled else { return }
            self?.acceptDetections(result, generation: generation, availability: availability, capturedAt: capturedAt)
        }
    }

    private func acceptDetections(
        _ detections: [CGRect]?,
        generation: UInt64,
        availability: DanmakuFrameAvailability,
        capturedAt: ContinuousClock.Instant
    ) {
        guard self.generation == generation, self.availability == availability, let input,
              let source, case let .ready(_, _, frameSize, _) = availability else { return }
        // A player can replace its item while synchronous Vision work is in flight.
        guard !readBudget().isOverheated, source.availability() == availability else {
            refresh()
            return
        }
        let time = now()
        guard capturedAt.duration(to: time) < TrackedBox.lifetime else {
            publishBoxes(in: presentation(input, fallbackSize: frameSize), at: time)
            return
        }
        detectionFailed = detections == nil
        guard let detections else {
            publishBoxes(in: presentation(input, fallbackSize: frameSize), at: time)
            return
        }
        let wasIdle = emptySamples >= 8
        emptySamples = detections.isEmpty ? min(8, emptySamples + 1) : 0
        updateTrackedBoxes(detections, at: capturedAt)
        publishBoxes(in: presentation(input, fallbackSize: frameSize), at: time)
        if wasIdle != (emptySamples >= 8) {
            sampling?.cancel()
            sampling = nil
            startSamplingIfNeeded()
        }
    }

    private func updateTrackedBoxes(_ detections: [CGRect], at time: ContinuousClock.Instant) {
        var previous = boxes.filter { $0.lastSeen.duration(to: time) < TrackedBox.lifetime }
        var updated: [TrackedBox] = []
        for rect in detections.prefix(3) {
            let best = previous.indices.max {
                matchingOverlap(previous[$0].rect, rect) < matchingOverlap(previous[$1].rect, rect)
            }
            if let best, matchingOverlap(previous[best].rect, rect) > 0.2 {
                let old = previous.remove(at: best).rect
                let alpha: CGFloat = 0.4
                let smoothed = CGRect(x: old.minX + (rect.minX - old.minX) * alpha,
                                      y: old.minY + (rect.minY - old.minY) * alpha,
                                      width: old.width + (rect.width - old.width) * alpha,
                                      height: old.height + (rect.height - old.height) * alpha)
                updated.append(TrackedBox(rect: smoothed, lastSeen: time))
            } else {
                updated.append(TrackedBox(rect: rect, lastSeen: time))
            }
        }
        boxes = Array((updated + previous).prefix(3))
    }

    private func publishBoxes(in mapping: DanmakuSurfaceMapping, at time: ContinuousClock.Instant) {
        boxes.removeAll { $0.lastSeen.duration(to: time) >= TrackedBox.lifetime }
        if detectionFailed && boxes.isEmpty {
            setCenterClearance(in: mapping.visible)
            return
        }
        let visibleZones = boxes.compactMap { box -> DanmakuProtectedZone? in
            let mapped = DanmakuVideoGeometry.mapVisionNormalizedRect(box.rect, into: mapping.video)
            let visible = mapping.visible.contains(mapped) ? mapped : mapped.intersection(mapping.visible)
            return visible.isEmpty ? nil : DanmakuProtectedZone(rect: visible)
        }
        setZones(visibleZones, mapping: mapping)
    }

    private func showCenterClearance(_ input: DanmakuAvoidanceInput) {
        setCenterClearance(in: presentation(input).visible)
    }

    private func setCenterClearance(in visible: CGRect) {
        let rect = DanmakuVideoGeometry.centerClearanceRect(in: visible)
        setZones(rect.isEmpty ? [] : [DanmakuProtectedZone(rect: rect)])
    }

    private func presentation(_ input: DanmakuAvoidanceInput, fallbackSize: CGSize = .zero) -> DanmakuSurfaceMapping {
        #if canImport(KSPlayer)
        if let presentationLayer, let mapping = KSDanmakuAvoidanceFrameSource.presentation(of: presentationLayer, input: input) {
            return mapping
        }
        #endif
        let size = fallbackSize.width > 0 && fallbackSize.height > 0 ? fallbackSize : input.videoSize
        return .init(videoSize: size, mode: input.displayMode, surfaceSize: input.containerSize,
                     containerSize: input.containerSize)
    }

    private func setZones(_ next: [DanmakuProtectedZone], mapping: DanmakuSurfaceMapping? = nil) {
        // Keep full precision in the tracker. Compare to the last publication so small
        // movements accumulate, and always reproject immediately on a geometry change.
        if let mapping, mapping == publishedMapping, zones.count == next.count {
            let dx = min(2, mapping.video.width * 0.005)
            let dy = min(2, mapping.video.height * 0.005)
            if zip(zones, next).allSatisfy({ old, new in
                old.weight == new.weight &&
                    abs(old.rect.minX - new.rect.minX) < dx && abs(old.rect.maxX - new.rect.maxX) < dx &&
                    abs(old.rect.minY - new.rect.minY) < dy && abs(old.rect.maxY - new.rect.maxY) < dy
            }) { return }
        }
        publishedMapping = mapping
        if zones != next { zones = next }
    }

    private func invalidateDetections() {
        generation &+= 1
        inference?.cancel()
        availability = nil
        boxes.removeAll(keepingCapacity: true)
        emptySamples = 0
        detectionFailed = false
    }

    private func observeBudget() {
        let names: [Notification.Name] = [
            ProcessInfo.thermalStateDidChangeNotification,
            .NSProcessInfoPowerStateDidChange
        ]
        powerObservers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.sampling?.cancel()
                    self?.sampling = nil
                    self?.refresh()
                }
            }
        }
    }

    private func releaseSampling() {
        sampling?.cancel()
        sampling = nil
        source?.onChange = nil
        source?.suspend()
        for observer in powerObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        powerObservers.removeAll()
    }

    private struct TrackedBox {
        static let lifetime = Duration.seconds(1)
        let rect: CGRect
        let lastSeen: ContinuousClock.Instant
    }
}

actor DanmakuAvoidanceWorker {
    // Keep rendering and Vision serial even while a cancelled window's request finishes.
    static let shared = DanmakuAvoidanceWorker()
    private nonisolated let queue = DispatchSerialQueue(label: "AngelLive.DanmakuAvoidance", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private let makeContext: @Sendable () -> CIContext
    private lazy var context = makeContext()

    init(makeContext: @escaping @Sendable () -> CIContext = { CIContext(options: [.cacheIntermediates: false]) }) {
        self.makeContext = makeContext
    }

    func detect(_ frame: DanmakuAvoidanceFrame, using detector: (any DanmakuPersonDetecting)?) async throws -> [CGRect]? {
        try Task.checkCancellation()
        guard let image = copySmallImage(frame) else { return nil }
        try Task.checkCancellation()
        if let detector { return try await detector.detectPeople(in: image) }
        return try detectPeople(in: image)
    }

    func copySmallImage(_ frame: DanmakuAvoidanceFrame) -> CGImage? {
        switch frame {
        case let .image(image): return image
        case let .pixels(image, orientation): return copySmallImage(image, applying: orientation)
        }
    }

    private func copySmallImage(_ image: CIImage, applying orientation: CGAffineTransform) -> CGImage? {
        let extent = image.extent.applying(orientation)
        guard !extent.isEmpty, extent.width.isFinite, extent.height.isFinite,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let scale = min(1, 320 / max(extent.width, extent.height))
        let size = CGSize(width: max(1, floor(extent.width * scale)), height: max(1, floor(extent.height * scale)))
        let transform = orientation
            .concatenating(CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .concatenating(CGAffineTransform(scaleX: size.width / extent.width, y: size.height / extent.height))
        // Render eagerly so the only value handed to Vision is a small, independent image.
        if let rendered = context.createCGImage(image.transformed(by: transform), from: CGRect(origin: .zero, size: size),
                                                format: .RGBA8, colorSpace: space, deferred: false) {
            return rendered
        }
        // Core Image can return nil even with its software renderer when Metal is unavailable.
        // Draw into an independent bitmap with the same transform before the decoder reuses the frame.
        var source: CGImage?
        guard !Task.isCancelled, let buffer = image.pixelBuffer,
              VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &source) == noErr, let source,
              let bitmap = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                     bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        bitmap.concatenate(transform)
        bitmap.draw(source, in: image.extent)
        return bitmap.makeImage()
    }

    private func detectPeople(in image: CGImage) throws -> [CGRect] {
        let faces = VNDetectFaceRectanglesRequest()
        let people = VNDetectHumanRectanglesRequest()
        people.upperBodyOnly = true
        let handler = VNImageRequestHandler(cgImage: image)
        try handler.perform([faces])
        try Task.checkCancellation()
        try handler.perform([people])
        try Task.checkCancellation()

        let faceBoxes = (faces.results ?? []).filter { $0.confidence >= 0.5 }.map {
            let rect = $0.boundingBox
            return rect.insetBy(dx: -rect.width * 0.06, dy: -rect.height * 0.06)
        }
        let bodyBoxes = (people.results ?? []).filter { $0.confidence >= 0.5 }.map(\.boundingBox)
        let imageBounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        var merged: [CGRect] = []
        for box in (bodyBoxes + faceBoxes).sorted(by: { area($0) > area($1) }) {
            var rect = box.intersection(imageBounds)
            guard !rect.isEmpty else { continue }
            for index in merged.indices.reversed() where matchingOverlap(merged[index], rect) >= 0.65 {
                rect = rect.union(merged.remove(at: index))
            }
            merged.append(rect)
        }
        return Array(merged.sorted { area($0) > area($1) }.prefix(3))
    }
}

private func area(_ rect: CGRect) -> CGFloat {
    rect.isEmpty ? 0 : rect.width * rect.height
}

private func matchingOverlap(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
    let smallerArea = min(area(lhs), area(rhs))
    return smallerArea > 0 ? area(lhs.intersection(rhs)) / smallerArea : 0
}
