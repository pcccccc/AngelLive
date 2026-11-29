#if canImport(KSPlayer)
import AngelLiveCore
import AVFoundation
import AVKit
import CoreImage
import Foundation
import KSPlayer
import QuartzCore

@MainActor
final class KSDanmakuAvoidanceFrameSource: DanmakuAvoidanceFrameSource {
    weak var layer: KSPlayerLayer?
    var onChange: (@MainActor () -> Void)?

    private weak var observedPlayer: AVPlayer?
    private weak var observedPiP: AVPictureInPictureController?
    private var itemObservation: NSKeyValueObservation?
    private var routeObservation: NSKeyValueObservation?
    private var playObservation: NSKeyValueObservation?
    private var pipObservation: NSKeyValueObservation?

    private var attachedItem: AVPlayerItem?
    private var videoOutput: AVPlayerItemVideoOutput?
    private var videoTransform: CGAffineTransform?
    private var transformTask: Task<Void, Never>?
    private weak var unsupportedItem: AVPlayerItem?
    private lazy var imageContext = CIContext(options: [.cacheIntermediates: false])

    init(layer: KSPlayerLayer) {
        self.layer = layer
    }

    @MainActor deinit {
        suspend()
    }

    func availability() -> DanmakuFrameAvailability {
        guard let root = layer?.player else {
            suspend()
            return .inactive
        }
        let player = Self.videoBackend(root)
        let av = (player as? KSAVPlayer)?.player
        let pip = root.pipController ?? player?.pipController
        observePlayback(av, pip: pip as? AVPictureInPictureController)
        guard root.isPlaying, av?.isExternalPlaybackActive != true, !root.isExternalPlaybackActive,
              player?.isExternalPlaybackActive != true,
              pip?.isPictureInPictureActive != true else {
            detachOutput()
            return .inactive
        }

        if let backend = player as? KSAVPlayer {
            let av = backend.player
            guard let item = av.currentItem, item.status == .readyToPlay else {
                detachOutput()
                return .waiting
            }
            let surface = Self.surfaceTransform(from: backend.view, through: root.view)
            guard item !== unsupportedItem, let orientation = DanmakuSurfaceMapping.imageOrientation(for: surface) else {
                detachOutput()
                return .spatialOnly
            }
            loadTransform(for: item)
            guard videoTransform != nil else { return .waiting }
            if videoOutput == nil {
                let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                ])
                output.suppressesPlayerRendering = false
                videoOutput = output
                item.add(output)
            }
            return .ready(player: ObjectIdentifier(av), item: ObjectIdentifier(item), size: item.presentationSize,
                          transform: orientation)
        }

        detachOutput()
        guard let player else { return .waiting }
        guard let me = player as? KSMEPlayer else { return .spatialOnly }
        guard me.isReadyToPlay, let pixels = me.videoOutput.pixelBuffer else { return .waiting }
        guard pixels.cvPixelBuffer != nil else { return .spatialOnly }
        let surface = Self.surfaceTransform(from: me.videoOutput, through: root.view)
        guard let orientation = DanmakuSurfaceMapping.imageOrientation(for: surface) else { return .spatialOnly }
        return .ready(player: ObjectIdentifier(me), item: me.videoOutput.renderSource.map(ObjectIdentifier.init),
                      size: me.naturalSize, transform: orientation)
    }

    func snapshot() -> CGImage? {
        guard let root = layer?.player, let player = Self.videoBackend(root) else { return nil }
        let surface = Self.surfaceTransform(from: player.view, through: root.view)
        if let me = player as? KSMEPlayer, let buffer = me.videoOutput.pixelBuffer?.cvPixelBuffer {
            guard let orientation = DanmakuSurfaceMapping.imageOrientation(for: surface) else { return nil }
            return Self.copySmallImage(buffer, applying: orientation, context: imageContext)
        }
        guard let av = player as? KSAVPlayer, av.player.currentItem === attachedItem,
              let output = videoOutput, let transform = videoTransform,
              let orientation = DanmakuSurfaceMapping.imageOrientation(for: transform.concatenating(surface))
        else { return nil }
        let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
        guard itemTime.isValid, output.hasNewPixelBuffer(forItemTime: itemTime),
              let buffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) else { return nil }
        return Self.copySmallImage(buffer, applying: orientation, context: imageContext)
    }

    func suspend() {
        itemObservation = nil
        routeObservation = nil
        playObservation = nil
        pipObservation = nil
        observedPlayer = nil
        observedPiP = nil
        unsupportedItem = nil
        detachOutput()
    }

    private static func videoBackend(_ player: any MediaPlayerProtocol) -> (any MediaPlayerProtocol)? {
        if let dual = player as? DualStreamPlayer { return videoBackend(dual.danmakuVideoBackend) }
        if let transform = player as? MediaTransformPlayer { return transform.danmakuVideoBackend }
        return player
    }

    // The wrappers pin their child edge-to-edge. Include each actual view transform,
    // even when the renderer has chosen not to apply the track's recorded rotation.
    private static func surfaceTransform(from surface: UIView, through root: UIView) -> CGAffineTransform {
        var transform = CGAffineTransform.identity
        var current: UIView? = surface
        while let view = current {
            #if canImport(UIKit)
            transform = transform.concatenating(view.transform)
            #else
            let native = view.layer?.affineTransform() ?? .identity
            transform = transform.concatenating(view.isFlipped ? native : DanmakuSurfaceMapping.flippingYAxis(native))
            #endif
            if view === root { break }
            current = view.superview
        }
        return transform
    }

    /// Geometry only. This also serves center clearance without reading a decoded frame.
    static func presentation(of layer: KSPlayerLayer, input: DanmakuAvoidanceInput) -> DanmakuSurfaceMapping? {
        let root = layer.player
        guard let player = videoBackend(root), player.isReadyToPlay else { return nil }
        let size: CGSize
        if let me = player as? KSMEPlayer, !me.videoOutput.options.isRotateByFilter,
           let track = me.tracks(mediaType: .video).first(where: { $0.isEnabled }) {
            size = track.naturalSize
        } else {
            size = player.naturalSize
        }
        let mode: DanmakuVideoDisplayMode
        switch player.contentMode {
        case .scaleToFill: mode = .stretch
        case .scaleAspectFill: mode = .fill
        default: mode = .fit
        }
        let surface = player.view
        guard surface.bounds.width > 0, surface.bounds.height > 0 else { return nil }
        return DanmakuSurfaceMapping(videoSize: size, mode: mode, surfaceSize: surface.bounds.size,
                                     containerSize: input.containerSize,
                                     transform: surfaceTransform(from: surface, through: root.view))
    }

    private func observePlayback(_ player: AVPlayer?, pip: AVPictureInPictureController?) {
        if observedPlayer !== player {
            observedPlayer = player
            itemObservation = player?.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
                self?.playbackChanged()
            }
            routeObservation = player?.observe(\.isExternalPlaybackActive, options: [.new]) { [weak self] _, _ in
                self?.playbackChanged()
            }
            playObservation = player?.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
                self?.playbackChanged()
            }
        }
        if observedPiP !== pip {
            observedPiP = pip
            pipObservation = pip?.observe(\.isPictureInPictureActive, options: [.new]) { [weak self] _, _ in
                self?.playbackChanged()
            }
        }
    }

    private nonisolated func playbackChanged() {
        if Thread.isMainThread {
            MainActor.assumeIsolated { onChange?() }
        } else {
            Task { @MainActor [weak self] in self?.onChange?() }
        }
    }

    private func loadTransform(for item: AVPlayerItem) {
        guard attachedItem !== item else { return }
        detachOutput()
        attachedItem = item
        let asset = item.asset
        let activeTrack = item.tracks.first { $0.isEnabled && $0.assetTrack?.mediaType == .video }?.assetTrack
        transformTask = Task { [weak self, weak item] in
            let track: AVAssetTrack?
            if let activeTrack {
                track = activeTrack
            } else {
                track = try? await asset.loadTracks(withMediaType: .video).first
            }
            let preferred = try? await track?.load(.preferredTransform)
            guard !Task.isCancelled, let self, let item, self.attachedItem === item else { return }
            guard let preferred, DanmakuSurfaceMapping.imageOrientation(for: preferred) != nil else {
                self.unsupportedItem = item
                self.detachOutput()
                self.onChange?()
                return
            }
            self.videoTransform = preferred
            self.onChange?()
        }
    }

    private func detachOutput() {
        transformTask?.cancel()
        transformTask = nil
        if let attachedItem, let videoOutput {
            attachedItem.remove(videoOutput)
        }
        attachedItem = nil
        videoOutput = nil
        videoTransform = nil
    }

    static func copySmallImage(_ buffer: CVPixelBuffer, applying transform: CGAffineTransform, context: CIContext) -> CGImage? {
        let upright = CIImage(cvPixelBuffer: buffer).transformed(by: transform)
        let extent = upright.extent
        guard !extent.isEmpty, extent.width.isFinite, extent.height.isFinite else { return nil }
        let scale = min(1, 320 / max(extent.width, extent.height))
        let size = CGSize(width: max(1, floor(extent.width * scale)), height: max(1, floor(extent.height * scale)))
        let translated = upright.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let scaled = translated.transformed(by: CGAffineTransform(scaleX: size.width / extent.width,
                                                                  y: size.height / extent.height))
        // Render eagerly so the only value handed to Vision is a small, independent image.
        return context.createCGImage(scaled, from: CGRect(origin: .zero, size: size),
                                     format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                     deferred: false)
    }
}
#endif
