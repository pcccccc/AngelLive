#if canImport(KSPlayer)
import AVFoundation
import CoreImage
import KSPlayer
import Testing
@testable import AngelLiveDependencies

@Suite("Subtitle audio sources", .timeLimit(.minutes(1)))
struct PlayerAudioTapTests {
    @Test
    func routesActualBackendBeforeConsideringCompatibility() throws {
        typealias Route = SubtitleAudioRoute
        func route(_ source: Route.Source, samples: Bool = true, protected: Bool = false,
                   external: Bool = false, audio: Bool = true, me: Bool = true) -> Route {
            .resolve(source, supportsSamples: samples, protected: protected, external: external,
                     hasAudio: audio, allowsME: me)
        }
        #expect(route(.me, samples: false) == .me)
        #expect(route(.combined) == .combined)
        #expect(route(.follower) == .follower)
        #expect(route(.transformed) == .transformed)
        #expect(route(.hls) == .samples)
        #expect(route(.hls, samples: false) == .unavailable(.needsCompatibility))
        #expect(route(.hls, samples: false, me: false) == .unavailable(.unavailable))
        #expect(route(.file, samples: false) == .fileTap)
        #expect(route(.file) == .fileTap)
        #expect(route(.unsupported) == .unavailable(.unavailable))
        for source in [Route.Source.me, .combined, .follower, .transformed, .hls, .file] {
            #expect(route(source, protected: true) == .unavailable(.protectedContent))
            #expect(route(source, external: true) == .unavailable(.external))
            #expect(route(source, audio: false) == .unavailable(.noAudio))
        }
        let file = URL(fileURLWithPath: "fixture.mp4")
        #expect(Route.assetSource(url: file, hasVariants: false, hlsHint: true) == .file)
        #expect(Route.assetSource(url: file, hasVariants: true, hlsHint: false) == .hls)
        let remote = try #require(URL(string: "https://media.example.invalid/clip.mp4"))
        #expect(Route.assetSource(url: remote, hasVariants: false, hlsHint: true) == .file)
        #expect(Route.assetSource(url: remote.appendingPathExtension("m3u8"), hasVariants: false, hlsHint: false) == .hls)
    }

    @available(iOS 26, macOS 26, tvOS 26, *)
    @Test @MainActor
    func snapshotKeepsReceiverWithoutSharingVideoCredentials() throws {
        let options = PlayerOptions()
        let receiver = try #require(options.prepareSubtitleReceiver() as? SubtitleMEReceiver)
        let transformed = options.mediaTransformSessionSnapshot()
        #expect(transformed.prepareSubtitleReceiver() === receiver)
        #expect(transformed.audioRecognizes.count == 1)
        options.formatContextOptions["headers"] = "fixture-video"
        let configuration = DualStreamAudioConfiguration(
            url: URL(fileURLWithPath: "fixture-audio"), userAgent: "fixture", headers: [:], decryption: nil
        )
        let audio = configuration.options(from: options)
        #expect(audio.audioRecognizes.first === receiver)
        #expect(audio.formatContextOptions["headers"] == nil)
        #expect(options.dualStreamVideoSessionSnapshot().audioRecognizes.isEmpty)
    }

    @available(iOS 26, macOS 26, tvOS 26, *)
    @Test @MainActor
    func boundedCopiesPreserveMediaTimeAndRetireOldEpoch() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let frame = AudioFrame(dataSize: 1_024, audioFormat: format)
        frame.timebase = Timebase(num: 1, den: 48_000)
        frame.timestamp = 48_000
        frame.duration = 128
        frame.numberOfSamples = 128
        for plane in frame.data { plane?.initialize(repeating: 0, count: 1_024) }
        let receiver = SubtitleMEReceiver()
        let ring = SubtitlePCMBuffer(capacity: 2, bytesPerSlot: 1_024)
        receiver.bind(ring)
        receiver.append(frame: frame)
        let chunk = try #require(ring.take())
        #expect(chunk.start == frame.cmtime)
        #expect(chunk.duration == CMTime(value: 128, timescale: 48_000))
        #expect(chunk.sampleRate == 48_000)
        #expect(chunk.frameLength == 128)
        #expect(chunk.bytes.count == 1_024)
        // No consumer runs during overload. The producer never waits for space.
        for _ in 0..<1_002 { receiver.append(frame: frame) }
        #expect(ring.sequence == 1_000)
        #expect(ring.take() == nil)
        receiver.append(frame: frame)
        let afterDrop = try #require(ring.take())
        #expect(afterDrop.breaksContinuity(after: chunk))
        frame.numberOfSamples = 1_024
        receiver.append(frame: frame)
        #expect(ring.take() == nil)
        let next = SubtitlePCMBuffer(capacity: 1)
        receiver.bind(next)
        receiver.unbind(ring)
        frame.numberOfSamples = 128
        receiver.append(frame: frame)
        #expect(next.take() != nil)
        #expect(ring.take() == nil)
        receiver.unbind(next)
        #expect(!receiver.isSelected)
        receiver.append(frame: frame)
        #expect(next.take() == nil)
    }

    @available(iOS 26, macOS 26, tvOS 26, *)
    @Test
    func hlsUsesActualPCMFormatAndRestartsEvenOnAnEmptyMarker() throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000,
                                                 channels: 1, interleaved: true))
        let samples = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 240))
        samples.frameLength = 240
        let values = try #require(samples.int16ChannelData?[0])
        values.update(repeating: 1_234, count: 240)
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 24_000),
                                        presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        let sample = try CMSampleBuffer(dataBuffer: nil, formatDescription: format.formatDescription,
                                        numSamples: 240, sampleTimings: [timing], sampleSizes: [2])
        try sample.setDataBuffer(fromAudioBufferList: samples.audioBufferList)
        let stamp = CMTime(value: 7, timescale: 1)
        try sample.setOutputPresentationTimeStamp(stamp)
        let ring = SubtitlePCMBuffer(capacity: 3)
        let end = try #require(try ring.copySample(sample, sequenceWasRestarted: false))
        #expect(abs(end - 7.01) < 0.0001)
        let marker = try CMSampleBuffer(dataBuffer: nil, formatDescription: format.formatDescription,
                                        numSamples: 0, sampleTimings: [], sampleSizes: [])
        #expect(try ring.copySample(marker, sequenceWasRestarted: true) == nil)
        #expect(ring.sequence == 1)
        #expect(ring.take() == nil)
        _ = try ring.copySample(sample, sequenceWasRestarted: false)
        #expect(ring.take(in: 0) == nil)
        let packet = try #require(ring.take(in: 1))
        #expect(packet.start == stamp)
        #expect(packet.sampleRate == 24_000)
        let pcm = try #require(packet.makePCMBuffer())
        #expect(pcm.frameLength == 240)
        #expect(pcm.int16ChannelData?[0][239] == 1_234)
    }

    @available(iOS 26, macOS 26, tvOS 26, *)
    @Test @MainActor
    func fileCaptionsPreserveWatchSnapshotDelivery() async throws {
        let asset = AVMutableComposition()
        let track = try #require(asset.addMutableTrack(withMediaType: .audio,
                                                       preferredTrackID: kCMPersistentTrackID_Invalid))
        let item = AVPlayerItem(asset: asset)
        let video = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        item.add(video)
        let original = item.outputs.map(ObjectIdentifier.init)
        let tap = try SubtitleFileAudioTap(item: item, track: track, buffer: SubtitlePCMBuffer())
        try #require(item.outputs.map(ObjectIdentifier.init) == original)
        var pixels: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_32BGRA, nil, &pixels) == kCVReturnSuccess)
        let frame = try #require(pixels)
        let reader = Task { await AVPreviewFrameExchange.next(for: item) }
        defer { reader.cancel() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while !AVPreviewFrameExchange.isRequested(for: item), ContinuousClock.now < deadline {
            await Task.yield()
        }
        try #require(AVPreviewFrameExchange.isRequested(for: item))
        AVPreviewFrameExchange.offer(frame, from: video, item: item, orientation: .identity)
        let image = try #require(await reader.value)
        #expect(image.extent.size == CGSize(width: 320, height: 180))
        tap.stop()
        #expect(item.outputs.map(ObjectIdentifier.init) == original)
        #expect(item.audioMix == nil)
        #expect(!AVPreviewFrameExchange.isRequested(for: item))
    }

    @available(iOS 26, macOS 26, tvOS 26, *)
    @Test @MainActor
    func fileTapRespectsExistingMixAndWithdrawsOnlyItsOwnProcessor() throws {
        let composition = AVMutableComposition()
        let track = try #require(composition.addMutableTrack(withMediaType: .audio,
                                                              preferredTrackID: kCMPersistentTrackID_Invalid))
        let other = try #require(composition.addMutableTrack(withMediaType: .audio,
                                                              preferredTrackID: kCMPersistentTrackID_Invalid))
        let item = AVPlayerItem(asset: composition)
        let original = AVMutableAudioMix()
        let input = AVMutableAudioMixInputParameters(track: other)
        input.setVolume(0.5, at: .zero)
        original.inputParameters = [input]
        item.audioMix = original
        let tap = try SubtitleFileAudioTap(item: item, track: track, buffer: SubtitlePCMBuffer())
        #expect(item.audioMix?.inputParameters.count == 2)
        #expect(throws: SubtitleCaptureFailure.unavailable) {
            _ = try SubtitleFileAudioTap(item: item, track: track, buffer: SubtitlePCMBuffer())
        }
        tap.stop()
        #expect(item.audioMix?.inputParameters.map(\.trackID) == [other.trackID])
        let replacementTap = try SubtitleFileAudioTap(item: item, track: track, buffer: SubtitlePCMBuffer())
        let replacement = AVMutableAudioMix()
        replacement.inputParameters = [AVMutableAudioMixInputParameters(track: track)]
        item.audioMix = replacement
        replacementTap.stop()
        #expect(item.audioMix?.inputParameters.map(\.trackID) == [track.trackID])
    }
}
#endif
