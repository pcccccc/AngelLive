import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Default playback quality")
struct DefaultPlaybackQualityTests {
    private func quality(
        _ title: String,
        qn: Int = 0,
        url: String = "https://stream.example.invalid/live.m3u8",
        locked: Bool = false,
        refresh: Bool = false
    ) -> LiveQualityDetail {
        LiveQualityDetail(
            roomId: "room", title: title, qn: qn, url: url,
            liveCodeType: .hls, liveType: .placeholder,
            playbackHints: LivePlaybackHints(
                selectionBehavior: refresh ? .refreshOnSelect : .direct,
                authLimit: locked ? .init(reason: LivePlaybackAuthLimitReason.loginRequired) : nil
            )
        )
    }

    private func line(_ qualities: [LiveQualityDetail], id: String = "source-a") -> LiveQualityModel {
        LiveQualityModel(cdn: id, qualitys: qualities)
    }

    @Test("resolution order ignores opaque qn identifiers")
    func unorderedResolution() {
        let args = [line([quality("360p", qn: 800), quality("4K", qn: 1), quality("720p", qn: 999), quality("2K", qn: 2), quality("1080p", qn: 0)])]
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .balanced).qualityIndex == 4)
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .dataSaver).qualityIndex == 0)
    }

    @Test("generic named quality levels sort together")
    func namedLevels() {
        let args = [line([quality("高清"), quality("流畅"), quality("原画"), quality("标清"), quality("蓝光"), quality("超清")])]
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .balanced).qualityIndex == 0)
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .dataSaver).qualityIndex == 1)
    }

    @Test("unknown and mixed signals keep plugin order", arguments: [
        ["source-a", "source-b", "source-c"],
        ["360p", "source-a", "1080p"],
        ["360p", "原画", "1080p"]
    ])
    func unknownKeepsOrder(_ titles: [String]) {
        let args = [line(titles.map { quality($0) })]
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .balanced).qualityIndex == 1)
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .dataSaver).qualityIndex == 2)
    }

    @Test("format alternatives count as one quality and retain first usable format")
    func repeatedFormats() {
        let args = [line([
            quality("1080p (HLS)", locked: true), quality("1080p [FLV]"), quality("1080p DASH"),
            quality("720p HLS"), quality("720p FLV"), quality("360p HLS"), quality("360p FLV")
        ])]
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .balanced).qualityIndex == 3)
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .dataSaver).qualityIndex == 5)
        let onlyHighest = [line(Array(args[0].qualitys.prefix(3)))]
        #expect(RoomPlaybackResolver.initialSelection(in: onlyHighest, preferredCdnIndex: 0, preference: .balanced).qualityIndex == 1)
    }

    @Test("same resolution preserves distinct frame rate and HDR tiers")
    func frameRateAndHDRRemainDistinct() {
        let args = [line([quality("1080p 60fps"), quality("1080p 30fps"), quality("1080p HDR")])]
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .balanced).qualityIndex == 1)
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .dataSaver).qualityIndex == 2)
    }

    @Test("format substring inside a title is preserved")
    func formatTokensMustBeIndependent() {
        let args = [line([quality("source-hlsvariant"), quality("source-flvvariant"), quality("source-dashvariant")])]
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .dataSaver).qualityIndex == 2)
    }

    @Test("blank titles with qn zero remain independent entries")
    func blankTitlesRemainDistinct() {
        let args = [line([quality(""), quality(""), quality("")])]
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .balanced).qualityIndex == 1)
    }

    @Test("locked, blank, and invalid direct URLs are excluded but refresh tiers remain available")
    func unavailableAndRefreshTiers() {
        let args = [line([
            quality("4K", locked: true), quality("1080p", url: " "),
            quality("720p", url: "https://["), quality("540p", url: "relative/source"),
            quality("360p", url: "", refresh: true)
        ])]
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .balanced).qualityIndex == 4)
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .dataSaver).qualityIndex == 4)
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .highest).qualityIndex == 4)
    }

    @Test("preferred CDN wins when usable and other lines supply fallback candidates")
    func preferredAndFallbackLines() {
        let args = [line([]), line([quality("720p"), quality("360p")], id: "source-b"), line([quality("1080p"), quality("720p")], id: "source-c")]
        let preferred = RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 2, preference: .balanced)
        #expect(preferred.cdnIndex == 2)
        #expect(preferred.qualityIndex == 1)
        let fallback = RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .dataSaver)
        #expect(fallback.cdnIndex == 1)
        #expect(fallback.qualityIndex == 1)
        var lockedArgs = args
        lockedArgs[2].qualitys = [quality("1080p", locked: true)]
        #expect(RoomPlaybackResolver.initialSelection(in: lockedArgs, preferredCdnIndex: 2, preference: .balanced).cdnIndex == 1)
    }

    @Test("learned CDN selection composes with quality preference")
    func learnedCDN() async throws {
        let suite = "DefaultPlaybackQualityTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let store = CDNPreferenceStore(defaults: defaults)
        let args = [line([quality("1080p"), quality("360p")]), line([quality("1080p"), quality("360p")], id: "source-b")]
        for _ in 0..<3 {
            await store.recordFailure(lineID: "source-a", pluginID: "fixture.plugin")
            await store.recordSuccess(lineID: "source-b", pluginID: "fixture.plugin", startupMilliseconds: 500)
        }
        let learned = try #require(await store.preferredIndex(in: args, pluginID: "fixture.plugin"))
        let selected = RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: learned, preference: .balanced)
        #expect(selected.cdnIndex == 1)
        #expect(selected.qualityIndex == 1)
    }

    @Test("single and double tiers select middle toward lower", arguments: [1, 2])
    func smallLists(_ count: Int) {
        let args = [line([quality("1080p"), quality("360p")].prefix(count).map { $0 })]
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .balanced).qualityIndex == count - 1)
    }

    @Test("missing candidates retain existing automatic behavior", arguments: DefaultPlaybackQuality.allCases)
    func legacyFallback(_ preference: DefaultPlaybackQuality) {
        let examples: [[LiveQualityModel]] = [[], [line([])], [line([quality("1080p", locked: true), quality("360p", locked: true)])]]
        for args in examples {
            let expected = RoomPlaybackResolver.automaticSelection(in: args, preferredCdnIndex: 10, preferredQualityIndex: 0)
            let selected = RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 10, preference: preference)
            #expect(selected.cdnIndex == expected.cdnIndex)
            #expect(selected.qualityIndex == expected.qualityIndex)
        }
    }

    @Test("highest selects the first largest resolution in the comparable prefix")
    func highestResolution() {
        var original = quality("原画 FLV", qn: 5, url: "https://stream.example.invalid/original.flv")
        original.liveCodeType = .flv
        original.requestContext = ["width": "1280", "height": "720"]
        var alternate = quality("原画 HLS", qn: 5)
        alternate.requestContext = original.requestContext
        var higher = quality("蓝光 FLV", qn: 4, url: "https://stream.example.invalid/higher.flv")
        higher.liveCodeType = .flv
        higher.requestContext = ["resolution": "1920×1080"]
        var tied = quality("蓝光 HLS", qn: 4)
        tied.requestContext = higher.requestContext
        let args = [line([original, alternate, higher, tied, quality("纯音频")])]
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .highest).qualityIndex == 2)
        #expect(RoomPlaybackResolver.automaticSelection(in: args, preferredCdnIndex: 0, preferredQualityIndex: 0).qualityIndex == 0)
    }

    @Test("highest skips locked resolutions and respects the preferred CDN")
    func highestAvailableOnPreferredCDN() {
        let args = [
            line([quality("4K")]),
            line([quality("4K", locked: true), quality("720p"), quality("1080p")], id: "source-b")
        ]
        let selected = RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 1, preference: .highest)
        #expect(selected.cdnIndex == 1 && selected.qualityIndex == 2)
    }

    @Test("highest only passes candidates with a known resolution", arguments: [
        (["360p", "1080p"], 1),
        (["原画", "蓝光", "超清"], 0),
        (["原画", "1080p"], 0),
        (["720p", "原画", "1080p"], 0),
        (["720p", "1080p", "原画", "4K"], 1),
        (["720×1280", "1920x1080", "1080×1920"], 1),
        (["0×0", "1080p"], 0),
        (["1×1", "1080p"], 0),
        (["tier1280x720", "1080p"], 0)
    ])
    func highestComparableTitles(_ titles: [String], expected: Int) {
        let args = [line(titles.map { quality($0) })]
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .highest).qualityIndex == expected)
    }

    @Test("malformed dimensions and address text do not establish a resolution", arguments: [
        "1920x1080.5", "-1920x1080", "1920.5x1080", "15x15", "20000x20000"
    ])
    func malformedTitleIsUnknown(_ title: String) {
        let args = [line([quality(title, url: "https://stream.example.invalid/1920x1080/4k"), quality("1080p")])]
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .highest).qualityIndex == 0)
    }

    @Test("resolution sources remain independent and fall back within their own layer")
    func resolutionLayerPrecedence() throws {
        let payload = """
        [{"cdn":"source-a","qualitys":[
          {"roomId":"room","title":"source-a","qn":0,"url":"https://stream.example.invalid/a","liveCodeType":"m3u8","liveType":"fixture.plugin",
           "width":1920,"resolution":"640x360","playbackHints":{"height":1080,"resolution":"3840x2160"},"requestContext":{"width":"3840","height":"2160","token":"a&b=+","empty":""}},
          {"roomId":"room","title":"720p","qn":0,"url":"https://stream.example.invalid/b","liveCodeType":"m3u8","liveType":"fixture.plugin"}
        ]}]
        """
        var args = try JSONDecoder().decode([LiveQualityModel].self, from: Data(payload.utf8))
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .highest).qualityIndex == 1)
        args[0].qualitys[0].resolution = nil
        args[0].qualitys[0].playbackHints?.resolution = "640x360"
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .highest).qualityIndex == 1)
        args[0].qualitys[0].playbackHints?.resolution = nil
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .highest).qualityIndex == 0)
        let roundTrip = try JSONDecoder().decode([LiveQualityModel].self, from: JSONEncoder().encode(args))
        #expect(roundTrip[0].qualitys[0].requestContext?["token"] == "a&b=+")
        #expect(roundTrip[0].qualitys[0].requestContext?["empty"] == "")
    }

    @Test("structured dimensions survive playback decoding and refresh encoding")
    func playbackDimensionsRoundTrip() throws {
        let payload = """
        [{"cdn":"source-a","requestContext":{"width":false},"qualitys":[
          {"roomId":"room","title":"原画","qn":5,"url":"https://stream.example.invalid/live",
           "liveCodeType":"flv","liveType":"fixture.plugin","width":"1280","height":720,
           "resolution":"1280×720","playbackHints":{"width":{},"height":"Infinity","resolution":-1}},
          {"roomId":"room","title":"蓝光","qn":4,"url":"","liveCodeType":"m3u8","liveType":"fixture.plugin",
           "width":0,"height":1e100,"resolution":"invalid",
           "playbackHints":{"selectionBehavior":"refreshOnSelect","width":1080,"height":"1920","resolution":"1080x1920"},
           "requestContext":{"width":1920,"height":"1080","resolution":[],"variant":"source-b"}}
        ]}]
        """
        let args = try JSONDecoder().decode([LiveQualityModel].self, from: Data(payload.utf8))
        let qualities = try #require(args.first?.qualitys)
        #expect(qualities.count == 2)
        let original = try #require(qualities.first)
        #expect(original.width == 1280 && original.height == 720 && original.resolution == "1280×720")
        #expect(original.playbackHints?.width == nil && original.playbackHints?.height == nil)
        #expect(original.playbackHints?.resolution == nil)
        let higher = try #require(qualities.last)
        #expect(higher.width == nil && higher.height == nil && higher.resolution == nil)
        #expect(higher.playbackHints?.width == 1080 && higher.playbackHints?.height == 1920)
        #expect(higher.playbackHints?.resolution == "1080x1920")
        #expect(higher.requestContext == ["width": "1920", "height": "1080", "variant": "source-b"])
        #expect(RoomPlaybackResolver.initialSelection(in: args, preferredCdnIndex: 0, preference: .highest).qualityIndex == 1)
        let encoded = try JSONEncoder().encode(args)
        let decoded = try JSONDecoder().decode([LiveQualityModel].self, from: encoded)
        #expect(decoded.first?.qualitys == qualities)
    }

    @Test("stored preference defaults safely and round trips all values")
    @MainActor func preferencePersistence() throws {
        let key = PlayerSettingModel.globalDefaultPlaybackQuality
        let suite = "DefaultPlaybackQualityTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = PlayerSettingModel(qualityDefaults: defaults)
        #expect(settings.defaultPlaybackQuality == .highest)
        defaults.set(999, forKey: key)
        #expect(settings.defaultPlaybackQuality == .highest)
        defaults.set("invalid", forKey: key)
        #expect(settings.defaultPlaybackQuality == .highest)
        for preference in DefaultPlaybackQuality.allCases {
            settings.defaultPlaybackQuality = preference
            let reloaded = try #require(UserDefaults(suiteName: suite))
            #expect(PlayerSettingModel(qualityDefaults: reloaded).defaultPlaybackQuality == preference)
        }
    }
}
