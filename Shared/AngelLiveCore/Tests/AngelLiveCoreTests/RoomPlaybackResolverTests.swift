import Foundation
import Testing
@testable import AngelLiveCore

@Suite("RoomPlaybackResolver plugin-first routing")
struct RoomPlaybackResolverTests {
    private func quality(
        url: String,
        codeType: LiveCodeType,
        hints: LivePlaybackHints? = nil
    ) -> LiveQualityDetail {
        LiveQualityDetail(
            roomId: "room",
            title: "source",
            qn: 0,
            url: url,
            liveCodeType: codeType,
            liveType: LiveType(rawValue: "test") ?? .placeholder,
            playbackHints: hints
        )
    }

    @Test("old playback hints remain decodable")
    func oldHintsDecode() throws {
        let data = Data(#"{"streamFormat":"hlsLive","requiresCustomSegmentLoader":false}"#.utf8)
        let hints = try JSONDecoder().decode(LivePlaybackHints.self, from: data)

        #expect(hints.streamFormat == .hlsLive)
        #expect(hints.latencyMode == nil)
        #expect(hints.preferredEngines == nil)
        #expect(hints.isLive == nil)
    }

    @Test("new plugin hints decode without host-specific Swift types")
    func newHintsDecode() throws {
        let data = Data(#"{"streamFormat":"hlsLive","latencyMode":"lowLatency","preferredEngines":["avPlayer","mePlayer"],"isLive":true}"#.utf8)
        let hints = try JSONDecoder().decode(LivePlaybackHints.self, from: data)

        #expect(hints.latencyMode == .lowLatency)
        #expect(hints.preferredEngines == [.avPlayer, .mePlayer])
        #expect(hints.isLive == true)
    }

    @Test("unknown future hint values do not reject playback JSON")
    func unknownHintsAreAdvisory() throws {
        let data = Data(#"{"streamFormat":"futureFormat","latencyMode":"futureLatency","preferredEngines":["futurePlayer","mePlayer"]}"#.utf8)
        let hints = try JSONDecoder().decode(LivePlaybackHints.self, from: data)

        #expect(hints.streamFormat == nil)
        #expect(hints.latencyMode == nil)
        #expect(hints.preferredEngines == [.unknown, .mePlayer])

        let plan = RoomPlaybackResolver.resolvePlan(
            selectedQuality: quality(url: "https://example.com/live.flv", codeType: .flv, hints: hints)
        )
        #expect(plan.playerKinds == [.mePlayer])
    }

    @Test(arguments: [
        (9.0 / 16, true, nil, .fill), (1088.0 / 1920, true, nil, .fill),
        (360.0 / 640, true, nil, .fill), (0.62, true, nil, .fill),
        (0.620001, true, nil, .fit), (2.0 / 3, true, nil, .fit),
        (3.0 / 4, true, nil, .fit), (4.0 / 5, true, nil, .fit),
        (9.0 / 16, true, .fit, .fit), (9.0 / 16, true, .fill, .fill),
        (3.0 / 4, true, .fill, .fit), (3.0 / 4, false, .fill, .fit),
        (2.0 / 3, false, nil, .fit), (16.0 / 9, false, nil, nil),
        (9.0 / 16, false, nil, nil), (9.0 / 16, false, .fill, nil),
        (9.0 / 16, false, .fit, .fit), (0.62, false, .fill, nil),
        (0.620001, false, .fill, .fit),
        (1.0, true, nil, .fit), (1.0, false, .fit, nil),
        (16.0 / 9, true, .fill, .fit)
    ] as [(Double?, Bool, LivePlaybackVideoFraming?, LivePlaybackVideoFraming?)])
    func videoFramingResolution(aspectRatio: Double?, portrait: Bool,
                                hint: LivePlaybackVideoFraming?, expected: LivePlaybackVideoFraming?) {
        #expect(LivePlaybackVideoFraming.resolve(aspectRatio: aspectRatio, portraitPresentation: portrait, hint: hint) == expected)
    }

    @Test("Unknown dimensions use the portrait hint only in portrait presentation",
          arguments: [nil, 0, -1, .nan, .infinity, -.infinity] as [Double?])
    func unknownVideoDimensions(aspectRatio: Double?) {
        #expect(LivePlaybackVideoFraming.resolve(aspectRatio: aspectRatio, portraitPresentation: true, hint: nil) == .fill)
        #expect(LivePlaybackVideoFraming.resolve(aspectRatio: aspectRatio, portraitPresentation: true, hint: .fit) == .fit)
        #expect(LivePlaybackVideoFraming.resolve(aspectRatio: aspectRatio, portraitPresentation: true, hint: .fill) == .fill)
        for hint in [nil, .fit, .fill] as [LivePlaybackVideoFraming?] {
            #expect(LivePlaybackVideoFraming.resolve(aspectRatio: aspectRatio, portraitPresentation: false, hint: hint) == nil)
        }
    }

    @Test(arguments: [LivePlaybackVideoFraming.fit, .fill])
    func videoFramingHintRoundTrips(_ framing: LivePlaybackVideoFraming) throws {
        var hints = LivePlaybackHints(streamFormat: .hlsLive, isLive: true)
        hints.videoFraming = framing
        let data = try JSONEncoder().encode(hints)
        let decoded = try JSONDecoder().decode(LivePlaybackHints.self, from: data)
        #expect(decoded.videoFraming == framing)
        #expect(decoded.streamFormat == .hlsLive && decoded.isLive == true)
    }

    @Test(arguments: [
        #"{"streamFormat":"hlsLive","isLive":true,"videoFraming":"future"}"#,
        #"{"streamFormat":"hlsLive","isLive":true,"videoFraming":null}"#,
        #"{"streamFormat":"hlsLive","isLive":true}"#
    ])
    func absentOrUnknownVideoFramingDoesNotAffectOtherHints(_ json: String) throws {
        let hints = try JSONDecoder().decode(LivePlaybackHints.self, from: Data(json.utf8))
        #expect(hints.videoFraming == nil)
        #expect(hints.streamFormat == .hlsLive && hints.isLive == true)
    }

    @Test("A refresh omitting all playback hints inherits only the original framing",
          arguments: [.fit, .fill, nil] as [LivePlaybackVideoFraming?])
    func refreshWithoutPlaybackHints(original: LivePlaybackVideoFraming?) async throws {
        let prepared = try await prepareRefresh(original: original, refreshedHints: nil)
        let expected = original.map { LivePlaybackHints(videoFraming: $0) }
        #expect(prepared.playbackHints == expected)
    }

    @Test("Explicit refreshed playback hints preserve their own framing and other fields", arguments: [
        (.fit, nil), (.fit, .fill), (nil, nil)
    ] as [(LivePlaybackVideoFraming?, LivePlaybackVideoFraming?)])
    func refreshWithPlaybackHints(original: LivePlaybackVideoFraming?, refreshed: LivePlaybackVideoFraming?) async throws {
        let hints = LivePlaybackHints(streamFormat: .hlsLive, latencyMode: .lowLatency,
                                      videoFraming: refreshed, isLive: true)
        let prepared = try await prepareRefresh(original: original, refreshedHints: hints)
        #expect(prepared.playbackHints == hints)
    }

    private func prepareRefresh(
        original: LivePlaybackVideoFraming?, refreshedHints: LivePlaybackHints?
    ) async throws -> LiveQualityDetail {
        let originalHints = LivePlaybackHints(videoFraming: original, selectionBehavior: .refreshOnSelect)
        let initial = quality(url: "", codeType: .hls, hints: originalHints)
        let result = quality(url: "https://media.example.invalid/video.m3u8", codeType: .hls, hints: refreshedHints)
        let cdn = LiveQualityModel(cdn: "source-a", qualitys: [initial])
        let prepared = try await RoomPlaybackPreparer.prepare(
            roomId: "room", cdn: cdn, quality: initial, plugin: FramingRefresher(result: result)
        )
        #expect(prepared.url == result.url)
        return prepared
    }

    @Test("explicit engine order overrides standard HLS default")
    func explicitEngineOrderWins() {
        let hints = LivePlaybackHints(
            streamFormat: .hlsLive,
            preferredEngines: [.avPlayer, .mePlayer]
        )
        let plan = RoomPlaybackResolver.resolvePlan(
            selectedQuality: quality(url: "https://example.com/live.m3u8", codeType: .hls, hints: hints)
        )

        #expect(plan.playerKinds == [.avPlayer, .mePlayer])
        #expect(plan.isHLS)
        #expect(plan.isLive)
    }

    @Test("explicit low latency works without an LL-HLS filename")
    func explicitLowLatencyWins() {
        let hints = LivePlaybackHints(streamFormat: .hlsLive, latencyMode: .lowLatency)
        let plan = RoomPlaybackResolver.resolvePlan(
            selectedQuality: quality(url: "https://example.com/master.m3u8", codeType: .hls, hints: hints)
        )
        #expect(plan.playerKinds == [.avPlayer, .mePlayer])
    }

    @Test("explicit standard latency suppresses URL LL-HLS inference")
    func explicitStandardSuppressesInference() {
        let hints = LivePlaybackHints(streamFormat: .hlsLive, latencyMode: .standard)
        let plan = RoomPlaybackResolver.resolvePlan(
            selectedQuality: quality(url: "https://example.com/llhls.m3u8", codeType: .hls, hints: hints)
        )
        #expect(plan.playerKinds == [.mePlayer, .avPlayer])
    }

    @Test("unusable AV preference for FLV falls back to ME")
    func incompatiblePreferenceFallsBack() {
        let hints = LivePlaybackHints(streamFormat: .flv, preferredEngines: [.avPlayer])
        let plan = RoomPlaybackResolver.resolvePlan(
            selectedQuality: quality(url: "https://example.com/live.flv", codeType: .flv, hints: hints)
        )
        #expect(plan.playerKinds == [.mePlayer])
        #expect(plan.isLive)
    }

    @Test("custom loader capability forces ME")
    func customLoaderForcesME() {
        let hints = LivePlaybackHints(
            streamFormat: .hlsLive,
            preferredEngines: [.avPlayer, .mePlayer],
            requiresCustomSegmentLoader: true
        )
        let plan = RoomPlaybackResolver.resolvePlan(
            selectedQuality: quality(url: "https://example.com/live.m3u8", codeType: .hls, hints: hints)
        )
        #expect(plan.playerKinds == [.mePlayer])
    }

    @Test("plugin live semantic overrides format inference")
    func explicitLiveSemanticWins() {
        let hints = LivePlaybackHints(streamFormat: .hlsVod, isLive: true)
        let plan = RoomPlaybackResolver.resolvePlan(
            selectedQuality: quality(url: "https://example.com/archive.m3u8", codeType: .hls, hints: hints)
        )
        #expect(plan.isHLS)
        #expect(plan.isLive)
        #expect(plan.streamFormat == .hlsVod)
    }
}

private struct FramingRefresher: LivePluginPlaybackRefreshing {
    let result: LiveQualityDetail

    func refreshPlayback(roomId: String, cdn: LiveQualityModel,
                         quality: LiveQualityDetail) async throws -> LiveQualityDetail {
        result
    }
}
