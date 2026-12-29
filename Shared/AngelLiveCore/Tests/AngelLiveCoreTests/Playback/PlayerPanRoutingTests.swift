import AVFoundation
import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Player pan ownership")
struct PlayerPanRoutingTests {
    private let viewport = CGRect(x: 0, y: 0, width: 400, height: 880)
    private let top = CGRect(x: 16, y: 60, width: 368, height: 44)
    private let progress = CGRect(x: 60, y: 700, width: 280, height: 44)

    private func touch(
        _ x: CGFloat, _ y: CGFloat, enabled: Bool = true, ready: Bool = true,
        seekable: Bool = true, duration: Double = 178, rtl: Bool = false
    ) -> PlayerPanRouting? {
        PlayerPanRouting(
            start: CGPoint(x: x, y: y), viewport: viewport, rightToLeft: rtl, enabled: enabled,
            mode: .shortDrama(ready: ready, seekable: seekable, duration: duration),
            exclusions: [(.top, top), (.bottom, progress)]
        )
    }

    @Test("Both time labels, the rail, buffer and dock reject the page pan at touch-down",
          arguments: [0, 8, 26, 80, 200, 248, 395] as [CGFloat])
    func dock(_ x: CGFloat) {
        for y: CGFloat in [676, 699, 700, 722, 743, 744, 790, 879] {
            #expect(touch(x, y) == nil)
        }
        #expect(touch(x, 675) != nil)
        #expect(touch(x, 104) == nil)
    }

    @Test func landscapeAndUnmeasuredChrome() throws {
        let wide = CGRect(x: 0, y: 0, width: 880, height: 400)
        let bar = CGRect(x: 76, y: 282, width: 728, height: 44)
        func routing(_ point: CGPoint, measured: Bool) -> PlayerPanRouting? {
            PlayerPanRouting(start: point, viewport: wide, rightToLeft: false, enabled: true,
                             mode: .shortDrama(ready: true, seekable: true, duration: 178),
                             exclusions: measured ? [(.top, top), (.bottom, bar)] : [])
        }
        #expect(routing(CGPoint(x: 12, y: 200), measured: false) == nil)
        #expect(routing(CGPoint(x: 8, y: 264), measured: true) == nil)
        #expect(routing(CGPoint(x: 810, y: 310), measured: true) == nil)
        var pan = try #require(routing(CGPoint(x: 80, y: 180), measured: true))
        #expect(pan.lock(CGPoint(x: -80, y: -12)) == .seek)
    }

    @Test func backEdgeMirrorsWithoutTakingThePicture() throws {
        var edge = try #require(touch(12, 200))
        #expect(edge.lock(CGPoint(x: 45, y: 2)) == .back)
        #expect(edge.lock(CGPoint(x: -30, y: 150)) == .back)
        var boundary = try #require(touch(26, 200))
        #expect(boundary.lock(CGPoint(x: -50, y: 2)) == .ignored)
        var picture = try #require(touch(27, 200))
        #expect(picture.lock(CGPoint(x: 80, y: 0)) == .seek)
        var mirrored = try #require(touch(388, 200, rtl: true))
        #expect(mirrored.lock(CGPoint(x: -80, y: 0)) == .back)
    }

    @Test(arguments: [-1.0, 1.0] as [CGFloat])
    func pictureLocksAfterSlopAndStaysLockedOnReversal(_ sign: CGFloat) throws {
        var pan = try #require(touch(80, 280))
        #expect(pan.lock(CGPoint(x: 1, y: 3)) == nil)
        #expect(pan.lock(CGPoint(x: sign * 9, y: 0)) == nil)
        #expect(pan.lock(CGPoint(x: sign * 12, y: 10)) == nil)
        #expect(pan.lock(CGPoint(x: sign * 13, y: 10)) == .seek)
        #expect(pan.lock(CGPoint(x: -sign * 100, y: 300)) == .seek)
    }

    @Test(arguments: [12, 80] as [CGFloat])
    func verticalIntentKeepsTheEpisode(_ x: CGFloat) throws {
        var pan = try #require(touch(x, 200))
        #expect(pan.lock(CGPoint(x: 10, y: -10)) == .vertical)
        #expect(pan.lock(CGPoint(x: 120, y: -30)) == .vertical)
    }

    @Test func unavailableAndPresented() throws {
        #expect(touch(80, 200, enabled: false) == nil)
        #expect(touch(12, 200, enabled: false) == nil)
        for value in [0.0, -1, .nan, .infinity] {
            var pan = try #require(touch(80, 200, duration: value))
            #expect(pan.lock(CGPoint(x: 90, y: 0)) == .ignored)
        }
        var loading = try #require(touch(80, 200, ready: false))
        #expect(loading.lock(CGPoint(x: 90, y: 0)) == .ignored)
        var unavailable = try #require(touch(80, 200, seekable: false))
        #expect(unavailable.lock(CGPoint(x: -90, y: 0)) == .ignored)
        var edge = try #require(touch(12, 200, ready: false, duration: 0))
        #expect(edge.lock(CGPoint(x: 90, y: 0)) == .back)
    }

    @Test func otherPlayersKeepBackOutsideVisibleControls() throws {
        func standard(_ x: CGFloat, _ y: CGFloat) -> PlayerPanRouting? {
            PlayerPanRouting(start: CGPoint(x: x, y: y), viewport: viewport, rightToLeft: false,
                             enabled: true, mode: .standard, exclusions: [
                                (.bottom, progress), (.row, top),
                                (.control, CGRect(x: 320, y: 400, width: 44, height: 44))
                             ])
        }
        #expect(standard(8, 720) == nil)
        #expect(standard(250, 790) == nil)
        #expect(standard(8, 80) == nil)
        #expect(standard(330, 410) == nil)
        var pan = try #require(standard(200, 410))
        #expect(pan.lock(CGPoint(x: 75, y: 0)) == .back)
    }

    @Test func pictureTranslationUsesOneOriginAndOneRelease() {
        var scrub = ShortDramaScrub(playbackID: UUID(), resume: true, source: .picture(width: 390), origin: 119.25)
        #expect(scrub.target(12, duration: 178) == 121.25)
        #expect(scrub.target(270, duration: 178) == 164.25)
        #expect(scrub.target(390, duration: 178.125) == 178.125)
        #expect(scrub.target(-60, duration: 178) == 109.25)
        #expect(scrub.finish(at: -90, duration: 178) == 104.25)
        #expect(!scrub.isTracking)
        #expect(scrub.finish(at: 90, duration: 178) == nil)
        #expect(scrub.target(100, duration: 178) == nil)
    }

    @Test func shortEpisodesWideScreensAndCancellation() {
        var scrub = ShortDramaScrub(playbackID: UUID(), resume: false, source: .picture(width: 900), origin: 1)
        #expect(scrub.target(-42, duration: 178) == 0)
        #expect(scrub.target(450, duration: 178) == 46)
        #expect(scrub.target(450, duration: 20) == 11)
        #expect(scrub.target(.infinity, duration: 178) == nil)
        #expect(scrub.finish(at: nil, duration: 178) == nil)
        #expect(!scrub.isTracking && !scrub.resume)
        #expect(scrub.finish(at: 45, duration: 178) == nil)
    }

    @Test func railAndLabelTouchesAreAbsolute() {
        var scrub = ShortDramaScrub(playbackID: UUID(), resume: true, source: .track, origin: 119)
        func time(_ x: CGFloat) -> Double {
            ShortDramaScrub.trackTime(at: x, rail: progress, range: 0...178)
        }
        #expect(time(8) == 0)
        #expect(time(395) == 178)
        #expect(time(200) == 89)
        #expect(scrub.target(time(270), duration: 178) == 133.5)
        #expect(scrub.finish(at: time(270), duration: 130.75) == 130.75)
        #expect(scrub.finish(at: time(8), duration: 178) == nil)
    }

    #if DEBUG
    @Test func offlineDramaMovieSupportsPreviewAtBothReportedPositions() async throws {
        let media = VodDemoMedia()
        let url = try await media.shortDramaSample()
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(url.isFileURL)
        #expect(try await media.shortDramaSample() == url)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try LiveParsePluginStorage(baseDirectory: root)
        let source = PosterDemoSource.drama
        try PosterDemoSource.install(in: storage, sources: [source])
        let platform = LiveParseJSPlatform(pluginId: source.rawValue, liveTypes: [source.type], platformName: source.title)
        let room = PosterDemoPage.player.room
        let args = try await LiveParseJSPlatformManager.getPlayArgs(
            platform: platform, roomId: room.roomId, userId: room.userId,
            context: ["sampleURL": url.absoluteString], pluginManager: LiveParsePlugins.makeFixtureManager(storage: storage)
        )
        let episodes = try ShortDramaCatalog.episodes(pluginID: source.rawValue, roomID: room.roomId, playArgs: args)
        #expect(episodes.count == 8)
        let episode = try #require(episodes.first)
        let playable = try #require(RoomPlaybackResolver.playableURL(for: episode.quality))
        #expect(playable == url)
        #expect(!RoomPlaybackResolver.resolvePlan(selectedQuality: episode.quality).isLive)
        let asset = AVURLAsset(url: playable)
        let duration = try await asset.load(.duration)
        #expect(duration.seconds == 178)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for second: Int64 in [1, 119] {
            let frame = try await generator.image(at: CMTime(value: second, timescale: 1))
            #expect(frame.actualTime.seconds == Double(second))
            #expect(frame.image.width > frame.image.height)
        }
    }
    #endif
}
