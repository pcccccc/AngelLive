#if os(macOS) && canImport(KSPlayer)
import AVFoundation
import Foundation
import KSPlayer
import Testing
@testable import AngelLiveDependencies

/// Opt-in local probes use only synthetic, unprotected audio. No speech models,
/// network service credentials or subtitle text are involved.
@Suite("Live subtitle capture probes", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct SubtitleCaptureProbeTests {
    @available(macOS 26, *)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ANGELLIVE_SUBTITLE_PCM_FIXTURE"] != nil),
          arguments: [SubtitleAudioRoute.me, .fileTap])
    func localAudio(route: SubtitleAudioRoute) async throws {
        let path = try #require(ProcessInfo.processInfo.environment["ANGELLIVE_SUBTITLE_PCM_FIXTURE"])
        try await capture(url: URL(fileURLWithPath: path), expected: route)
    }

    @available(macOS 27, *)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ANGELLIVE_SUBTITLE_LOOPBACK_PORT"] != nil))
    func loopbackHLS() async throws {
        let port = try #require(ProcessInfo.processInfo.environment["ANGELLIVE_SUBTITLE_LOOPBACK_PORT"].flatMap(UInt16.init))
        let url = try #require(URL(string: "http://127.0.0.1:\(port)/audio.m3u8"))
        try await capture(url: url, expected: .samples)
    }

    @available(macOS 26, *)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ANGELLIVE_SUBTITLE_PCM_FIXTURE"] != nil))
    func audioRenderer() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["ANGELLIVE_SUBTITLE_PCM_FIXTURE"])
        try await capture(url: URL(fileURLWithPath: path), expected: .me, renderer: true)
    }

    @available(macOS 26, *)
    private func capture(url: URL, expected: SubtitleAudioRoute, renderer: Bool = false) async throws {
        let options = PlayerOptions()
        if renderer { options.audioOutputType = AudioRendererPlayer.self }
        options.playerTypes = expected == .me ? [KSMEPlayer.self] : [KSAVPlayer.self]
        options.isAutoPlay = false
        options.isLoopPlay = false
        options.registerRemoteControll = false
        options.automaticWindowResize = false
        let layer = KSPlayerLayer(url: url, options: options)
        let callbacks = LiveKSPlayerCallbacks()
        callbacks.bind(to: layer)
        layer.player.isMuted = true
        let tap = PlayerAudioTap(layer: layer)
        defer {
            tap.stop()
            callbacks.unbind()
            layer.stop()
        }
        layer.play()
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !layer.player.isReadyToPlay && layer.state != .error && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(layer.player.isReadyToPlay)
        let route = try await tap.prepare()
        try #require(route == expected)
        // L1 shares the video owner's output throughout a subtitle session.
        let item = (layer.player as? KSAVPlayer)?.player.currentItem
        let video = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        item?.add(video)
        defer { item?.remove(video) }
        var invalidated = false
        tap.onInvalidate = { _ in invalidated = true }
        try tap.start(route)
        if let item {
            #expect(item.outputs.contains { $0 === video })
            if #available(macOS 27, *), expected == .samples {
                #expect(item.outputs.contains { $0 is AVPlayerItemSampleBufferOutput })
            }
        }
        var start: CMTime?
        var end: CMTime?
        var signal = false
        let audioDeadline = ContinuousClock.now.advanced(by: .seconds(8))
        while ContinuousClock.now < audioDeadline {
            if let packet = tap.buffer.take() {
                if start == nil { start = packet.start }
                end = packet.start
                signal = signal || packet.bytes.contains(where: { $0 != 0 })
                if signal, let start, (packet.start - start).seconds >= 0.6 { break }
                continue
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let first = try #require(start)
        let last = try #require(end)
        #expect((last - first).seconds >= 0.6)
        #expect(!invalidated)
        #expect(signal)
        tap.stop()
        #expect(layer.player.isMuted)
        #expect(layer.player.isReadyToPlay)
        #expect(tap.buffer.take() == nil)
        if let av = layer.player as? KSAVPlayer {
            #expect(av.player.currentItem === item)
            #expect(item?.outputs.contains { $0 === video } == true)
            #expect(av.player.currentItem?.audioMix == nil)
            if #available(macOS 27, *) {
                #expect(av.player.currentItem?.outputs.contains { $0 is AVPlayerItemSampleBufferOutput } == false)
            }
        } else {
            #expect(options.audioRecognizes.first?.isSelected == false)
        }
    }
}
#endif
