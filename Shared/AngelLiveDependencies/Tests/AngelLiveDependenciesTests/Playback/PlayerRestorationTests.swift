#if canImport(KSPlayer)
import AVFoundation
import AVKit
import Foundation
import KSPlayer
import KSPlayerUI
import Testing
@testable import AngelLiveCore
@testable import AngelLiveDependencies

@MainActor
struct PlayerRestorationTests {
    @Test func firstForwardClockCallbackRefreshesTheCurrentVodHostImmediately() throws {
        let surface = try Surface()
        let controller = KSOnDemandPlayerController()
        let id = UUID()
        var originalTimes: [TimeInterval] = []
        surface.coordinator.onPlay = { time, _ in originalTimes.append(time) }
        defer { controller.stop() }
        controller.attach(surface.coordinator, playbackID: id, url: surface.layer.url,
                          resumePosition: nil, desiredPlayback: true)
        surface.player.loadState = .loading
        surface.player.play()
        surface.layer.changeLoadState(player: surface.player)
        var refreshes: [UUID] = []
        surface.coordinator.onStateChanged = { layer, state in
            #expect(layer === surface.layer && state == .buffering && layer.state == state)
            guard let current = controller.playbackID else { return }
            let status = controller.playbackStatus(for: current)
            #expect(status.isPlaying && !status.isPreparing)
            refreshes.append(current)
        }
        func tick(_ time: TimeInterval) {
            surface.player.currentPlaybackTime = time
            surface.player.delegate?.changePlaybackTime(player: surface.player, time: time)
        }
        tick(8)
        #expect(refreshes.isEmpty)
        tick(8.25)
        #expect(refreshes == [id])
        tick(8.5)
        #expect(refreshes == [id] && originalTimes == [8, 8.25, 8.5])

        let outgoing = surface.coordinator.onPlay
        let next = UUID()
        controller.attach(surface.coordinator, playbackID: next, url: surface.layer.url,
                          resumePosition: nil, desiredPlayback: true)
        outgoing?(19, 60)
        #expect(refreshes == [id] && originalTimes.count == 3)
        tick(8.75)
        #expect(refreshes == [id, next] && originalTimes == [8, 8.25, 8.5, 8.75])
    }

    @Test func bufferingVodRequiresFreshForwardClockSamples() async throws {
        let surface = try Surface()
        let controller = KSOnDemandPlayerController()
        let id = UUID()
        defer { controller.stop() }
        controller.attach(surface.coordinator, playbackID: id, url: surface.layer.url,
                          resumePosition: nil, desiredPlayback: true)
        surface.player.loadState = .loading
        surface.player.play()
        surface.layer.changeLoadState(player: surface.player)
        #expect(surface.layer.state == .buffering)

        surface.player.currentPlaybackTime = 12
        #expect(controller.playbackStatus(for: id) == .preparing)
        #expect(controller.timeSample(for: id) == nil)
        surface.player.currentPlaybackTime = 12.25
        let running = controller.playbackStatus(for: id)
        #expect(running.isPlaying && !running.isPreparing)
        #expect(controller.timeSample(for: id)?.current == 12.25)
        try await waitUntil { controller.playbackStatus(for: id).isPreparing }
        #expect(controller.timeSample(for: id) == nil)

        controller.pause()
        surface.player.currentPlaybackTime = 15
        #expect(!controller.playbackStatus(for: id).isPlaying)
        #expect(controller.timeSample(for: id) == nil)
        controller.play()
        #expect(controller.playbackStatus(for: id).isPreparing)
        surface.player.currentPlaybackTime = 15.25
        #expect(!controller.playbackStatus(for: id).isPreparing)
    }

    @Test func seekTargetAndRetiredPlaybackCannotEstablishClockProgress() async throws {
        let surface = try Surface()
        let controller = KSShortDramaPlayerController()
        let id = UUID()
        defer { controller.stop() }
        controller.attach(surface.coordinator, playbackID: id, url: surface.layer.url,
                          resumePosition: nil, desiredPlayback: true)
        surface.player.seekable = true
        surface.player.loadState = .loading
        surface.player.play()
        surface.layer.changeLoadState(player: surface.player)
        #expect(controller.timeSample(for: id) == nil)
        surface.player.currentPlaybackTime = 1
        #expect(controller.timeSample(for: id)?.current == 1)

        surface.player.holdsSeek = true
        let seek = Task { await controller.seek(to: 20, playbackID: id) }
        try await waitUntil { surface.player.pendingSeek != nil }
        #expect(surface.player.currentPlaybackTime == 20)
        #expect(controller.timeSample(for: id) == nil)
        #expect(controller.playbackStatus(for: id) == .preparing)
        surface.player.completeSeek()
        #expect(await seek.value)
        #expect(controller.timeSample(for: id) == nil)
        surface.player.currentPlaybackTime = 20.25
        #expect(controller.timeSample(for: id)?.current == 20.25)

        let next = UUID()
        controller.attach(surface.coordinator, playbackID: next, url: surface.layer.url,
                          resumePosition: nil, desiredPlayback: true)
        #expect(controller.playbackStatus(for: next) == .preparing)
        controller.synchronize(layer: surface.layer, state: .paused, playbackID: id)
        surface.player.currentPlaybackTime = 20.5
        #expect(controller.timeSample(for: id) == nil)
        #expect(controller.playbackStatus(for: id) == .preparing)
        #expect(controller.timeSample(for: next)?.current == 20.5)
    }

    @Test func liveCallbacksRequireTheCurrentMediaSender() throws {
        let surface = try Surface()
        let layer = surface.layer
        let retired = surface.player
        let callbacks = LiveKSPlayerCallbacks()
        var times: [TimeInterval] = []
        callbacks.onPlaybackTime = { source, time, _ in
            #expect(source === layer)
            times.append(time)
        }
        callbacks.bind(to: layer)
        let outgoing = try #require(retired.delegate)
        #expect(outgoing === callbacks)
        defer {
            callbacks.unbind()
            surface.coordinator.resetPlayer()
        }
        layer.play()
        try #require(retired.isPlaying)
        retired.isMuted = true
        retired.playbackVolume = 0.375
        retired.playbackRate = 1.5
        layer.options.isAutoPlay = false
        callbacks.reopen(layer, url: layer.url, options: layer.options)
        let current = try #require(layer.player as? RestorePlayer)
        try #require(current !== retired)
        #expect(layer.state == .readyToPlay && current.playRequests == 0 && !current.isPlaying)
        #expect(current.isMuted && current.playbackVolume == 0.375 && current.playbackRate == 1.5)
        outgoing.changePlaybackTime(player: retired, time: 8)
        outgoing.finish(player: retired, error: CocoaError(.fileReadCorruptFile))
        #expect(layer.state == .readyToPlay && current.playRequests == 0 && !current.isPlaying && times.isEmpty)
        current.play()
        current.loadState = .loading
        current.delegate?.changeLoadState(player: current)
        #expect(layer.state == .buffering)
        outgoing.readyToPlay(player: retired)
        outgoing.changePlaybackTime(player: retired, time: 9)
        outgoing.finish(player: retired, error: CocoaError(.fileReadCorruptFile))
        #expect(layer.state == .buffering && times.isEmpty)
        current.delegate?.readyToPlay(player: current)
        current.delegate?.changePlaybackTime(player: current, time: 2)
        #expect(layer.state == .readyToPlay && times == [2])
    }

    enum LiveSeekSignal: CaseIterable { case timeWhileSeeking, loadStateOnly, startPositionHint }

    @Test(arguments: LiveSeekSignal.allCases)
    func liveStartupRequiresProgressAfterTheSeekLands(_ signal: LiveSeekSignal) throws {
        let surface = try Surface()
        let player = surface.player
        let layer = surface.layer
        player.duration = 180
        var outcomes: [CDNStartupOutcome] = []
        let session = PlaybackDiagnosticsSession(isLoggingEnabled: { false }, finishStartup: { outcomes.append($0) })
        session.sourceAssigned(pluginID: "fixture.plugin", lineID: "source-a", line: 0, quality: 0)
        let callbacks = LiveKSPlayerCallbacks()
        callbacks.diagnostics = session
        callbacks.onPlaybackTime = { layer, time, _ in session.observeMediaTime(time, on: layer) }
        surface.coordinator.onStateChanged = { layer, state in session.observeMediaState(state, on: layer) }
        callbacks.bind(to: layer)
        defer {
            callbacks.unbind()
            surface.coordinator.resetPlayer()
        }
        func tick(_ time: TimeInterval) {
            player.currentPlaybackTime = time
            player.delegate?.changePlaybackTime(player: player, time: time)
        }
        player.delegate?.readyToPlay(player: player)
        try #require(layer.state == .readyToPlay && player.currentPlaybackTime == 0)
        switch signal {
        case .timeWhileSeeking:
            player.playbackState = .seeking
            tick(100)
        case .loadStateOnly:
            player.playbackState = .seeking
            player.delegate?.changeLoadState(player: player)
        case .startPositionHint:
            player.seekable = true
            player.holdsSeek = true
            callbacks.seekToStartPosition(100, on: layer)
            try #require(player.pendingSeek != nil)
            player.play()
            tick(0)
            tick(100)
            #expect(!session.hasCurrentSourceProgress && outcomes.isEmpty)
            player.completeSeek()
        }
        player.play()
        tick(100)
        tick(100)
        #expect(!session.hasCurrentSourceProgress && !session.isClockAdvancing && outcomes.isEmpty)
        tick(100.04)
        #expect(session.hasCurrentSourceProgress && session.isClockAdvancing && outcomes.count == 1)
    }

    @Test func advancingShortDramaReportsReadinessWithoutBufferFinished() async throws {
        let surface = try Surface()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, _, _) = try shortDrama(url: surface.layer.url, store: ShortDramaProgressStore(directory: directory))
        await model.load()
        let playback = try #require(model.playback)
        let controller = KSShortDramaPlayerController()
        defer { controller.stop() }
        controller.attach(surface.coordinator, playbackID: playback.id, url: playback.url,
                          resumePosition: nil, desiredPlayback: true)
        surface.player.loadState = .loading
        surface.player.play()
        surface.layer.changeLoadState(player: surface.player)
        var ready: [UUID] = []
        surface.coordinator.onStateChanged = { _, state in
            #expect(state == .buffering)
            controller.restoreIfPossible(model: model) { ready.append($0) }
        }
        surface.layer.changePlaybackTime(player: surface.player, time: 0)
        #expect(ready.isEmpty)
        surface.player.currentPlaybackTime = 0.25
        surface.layer.changePlaybackTime(player: surface.player, time: 0.25)
        #expect(ready == [playback.id])
        controller.restoreIfPossible(model: model) { ready.append($0) }
        #expect(ready == [playback.id])
    }

    #if os(macOS) && DEBUG
    enum LocalMedia: CaseIterable {
        case mp4, hls, pausedHLSWithPacketCache, transportStreamAfterLastVideoFrame, rejectedHLSTail
    }

    @Test(arguments: LocalMedia.allCases)
    func localMediaConfirmsSeekBeforeResumingPlayback(_ media: LocalMedia) async throws {
        let options = KSOptions()
        let url: URL
        let target: Double
        let wantsPlayback = media == .mp4 || media == .hls
        var temporaryMedia: URL?
        defer {
            if let temporaryMedia { try? FileManager.default.removeItem(at: temporaryMedia) }
        }
        switch media {
        case .mp4:
            let files = try await VodDemoMedia.shared.prepare()
            url = files.directory.appendingPathComponent("sample.mp4")
            options.playerTypes = [KSAVPlayer.self]
            target = 8
        case .hls, .pausedHLSWithPacketCache, .transportStreamAfterLastVideoFrame, .rejectedHLSTail:
            if media == .transportStreamAfterLastVideoFrame {
                // The playlist demuxer rejects the exact tail seek. The same packets in a
                // continuous MPEG-TS allow it without adding another binary fixture.
                url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ts")
                temporaryMedia = url
                var transportStream = Data()
                for index in 0..<4 {
                    let segment = try MediaTransformFixture.url("media-transform-plain-\(index).ts")
                    transportStream.append(try Data(contentsOf: segment))
                }
                try transportStream.write(to: url)
            } else {
                url = try MediaTransformFixture.url("media-transform-plain.m3u8")
            }
            options.playerTypes = [KSMEPlayer.self]
            options.audioOutputType = VideoOnlyAudioOutput.self
            options.videoDecodeType = .software
            options.renderUseDispatchSourceTimer = true
            options.preferredForwardBufferDuration = 0
            options.seekUsePacketCache = media == .pausedHLSWithPacketCache
            // This two-second, 12 fps fixture's last frame starts at 23/12 seconds.
            target = media == .transportStreamAfterLastVideoFrame || media == .rejectedHLSTail
                ? 2 - 1.0 / 24.0 : 0.5
        }
        options.isAutoPlay = false
        options.isLoopPlay = false
        options.registerRemoteControll = false
        options.automaticWindowResize = false
        let layer = KSPlayerLayer(url: url, options: options)
        layer.player.isMuted = true
        layer.player.view.frame = CGRect(x: 0, y: 0, width: 160, height: 96)
        layer.player.view.layoutSubtreeIfNeeded()
        let coordinator = KSVideoPlayer.Coordinator(playerLayer: layer)
        let controller = KSShortDramaPlayerController()
        let id = UUID()
        defer { controller.stop() }
        var confirmed: [Bool] = []
        var ready: [UUID] = []
        var failure: Error?
        var furthestPlayableTime: TimeInterval = 0
        coordinator.onFinish = { _, error in failure = error }
        coordinator.onStateChanged = { layer, state in
            furthestPlayableTime = max(furthestPlayableTime, layer.player.playableTime)
            controller.synchronize(layer: layer, state: state)
            controller.restoreIfPossible(matchesPlayback: { $0 == id }, finishRestoration: { restoredID, position, duration, succeeded, resume in
                #expect(restoredID == id && duration > target && resume == wantsPlayback)
                if media == .transportStreamAfterLastVideoFrame && layer.state == .playedToTheEnd {
                    #expect(position == duration)
                } else {
                    #expect(position == target)
                }
                #expect(!layer.player.isPlaying)
                if media == .rejectedHLSTail {
                    #expect(!succeeded)
                    #expect(abs(layer.player.currentPlaybackTime - target) > 1.0 / 12.0)
                } else {
                    #expect(abs(layer.player.currentPlaybackTime - target) <= 1.0 / 12.0)
                }
                if media == .transportStreamAfterLastVideoFrame {
                    #expect(duration == 2 && layer.player.nominalFrameRate == 12)
                    #expect(target > duration - 1.0 / 12.0)
                    // The last picture precedes the bookmark. EOF can stop capacity
                    // sampling after the seek resets playableTime to the bookmark.
                    if layer.state == .playedToTheEnd {
                        #expect(max(furthestPlayableTime, layer.player.playableTime) >= duration)
                        #expect(layer.player.playableTime >= target)
                    } else {
                        #expect(layer.player.playableTime >= duration)
                        #expect(layer.player.loadState == .playable)
                    }
                } else if media == .hls || media == .pausedHLSWithPacketCache {
                    #expect((layer.player.view as? MetalPlayView)?.pixelBuffer != nil)
                }
                confirmed.append(succeeded)
            }, hasFinished: { false }, onReady: { ready.append($0) })
        }
        controller.attach(coordinator, playbackID: id, url: url, resumePosition: target, desiredPlayback: wantsPlayback)
        try await waitUntil("Seek confirmation") { !ready.isEmpty || confirmed == [false] || failure != nil }
        try #require(failure == nil)
        if media == .rejectedHLSTail {
            #expect(confirmed == [false])
            #expect(ready.isEmpty)
            return
        }
        try #require(confirmed == [true], "The engine must confirm the seek to the saved position")
        #expect(ready == [id] && !controller.isRestoring(for: id))
        if !wantsPlayback {
            #expect(layer.player.playbackState == .paused)
            if media == .transportStreamAfterLastVideoFrame { return }
            #expect(controller.timeSample(for: id)?.current == layer.player.currentPlaybackTime)
            controller.play()
        }
        try await waitUntil("Playback progress after seek") {
            guard let sample = controller.timeSample(for: id) else { return false }
            return layer.player.isPlaying && sample.current > target + 0.08
        }
    }

    // The bundled HLS fixture has video only; its video clock and renderer remain active.
    private final class VideoOnlyAudioOutput: AudioOutput {
        weak var renderSource: AudioOutputRenderSourceDelegate?
        var playbackRate: Float = 1
        var volume: Float = 1
        var outputLatency: TimeInterval = 0
        var isMuted = true
        @MainActor init() {}
        @MainActor func prepare(audioFormat: AVAudioFormat) {}
        @MainActor func play() {}
        @MainActor func pause() {}
        func flush() {}
        func stop() {}
    }
    #endif

    @Test(arguments: [false, true])
    func nonSeekableVodPlaysFromBeginningAndPreservesSavedPosition(explicitSeek: Bool) async throws {
        let surface = try Surface()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = VodProgressStore(directory: directory)
        let detail = try VodCatalog.detail(
            from: Data(#"{"kind":"movie","title":"Fixture","episodes":[{"id":"episode-a","number":1,"title":"Fixture"}]}"#.utf8),
            pluginID: "fixture.plugin", workID: "work-a"
        )
        let episode = try #require(detail.episodes.first)
        let key = VodProgressKey(pluginID: detail.pluginID, workID: detail.workID)
        try store.updateEpisode(.init(position: 12, duration: 60, completed: false, updatedAt: .now),
                                episodeID: episode.id, for: key)
        let url = surface.layer.url
        let model = VodPlaybackModel(dependencies: .init(loadDetail: { detail }, resolvePlayback: { detail, episode, _ in
            try VodCatalog.playback(from: Data(#"{"url":"\#(url.absoluteString)","isLive":false}"#.utf8),
                                    workID: detail.workID, episode: episode, liveType: "fixture.plugin")
        }), progressStore: store)
        await model.loadAndPlayInitialEpisode()
        let playback = try #require(model.playback)
        #expect(playback.resumePosition == 12)
        let controller = KSOnDemandPlayerController()
        defer { controller.stop() }
        controller.attach(surface.coordinator, playbackID: playback.id, url: url,
                          resumePosition: playback.resumePosition, desiredPlayback: true)
        var ready: [UUID] = []
        controller.restoreIfPossible(model: model) { id in
            ready.append(id)
            model.playbackReady(id: id, duration: surface.player.duration)
        }
        #expect(controller.isRestoring(for: playback.id))
        #expect(!surface.player.isPlaying)
        try await waitUntil { !ready.isEmpty }
        #expect(ready == [playback.id])
        #expect(!controller.isRestoring(for: playback.id))
        #expect(!controller.playbackStatus(for: playback.id).isPreparing)
        #expect(surface.player.isPlaying && surface.player.seeks.isEmpty)
        #expect(model.playback?.id == playback.id && model.selectionNote != nil)
        let sample = try #require(controller.timeSample(for: playback.id))
        #expect(sample.current == 0)
        model.recordProgress(id: playback.id, position: sample.current, duration: sample.duration)
        model.recordProgress(id: playback.id, position: 7, duration: sample.duration)
        #expect(try store.load(for: key).episodes[episode.id]?.position == 12)
        if explicitSeek {
            surface.player.seekable = true
            #expect(model.beginScrubbing(playbackID: playback.id))
            let succeeded = await controller.seek(to: 3, playbackID: playback.id)
            #expect(succeeded)
            await model.completeScrubbing(playbackID: playback.id, targetTime: 3, duration: sample.duration,
                                          seekSucceeded: succeeded, resumePlayback: false)
            #expect(try store.load(for: key).episodes[episode.id]?.position == 3)
        } else {
            model.recordProgress(id: playback.id, position: 13, duration: sample.duration)
            #expect(try store.load(for: key).episodes[episode.id]?.position == 13)
        }
    }

    @Test func rebufferingRequiresANewPlayableGracePeriod() async throws {
        let clock = MetadataClock()
        let surface = try Surface()
        surface.player.loadState = .loading
        let controller = KSShortDramaPlayerController(waitForMetadataUpdate: { await clock.wait() })
        let id = UUID()
        defer {
            controller.stop()
            clock.releaseAll()
        }
        controller.attach(surface.coordinator, playbackID: id, url: surface.layer.url, resumePosition: 12, desiredPlayback: true)
        var ready: [UUID] = []
        func restore() {
            controller.restoreIfPossible(matchesPlayback: { $0 == id }, finishRestoration: { _, _, _, succeeded, _ in
                #expect(!succeeded)
            }, hasFinished: { false }, onReady: { ready.append($0) })
        }
        restore()
        try await waitUntil { clock.scheduled == 1 }
        surface.player.loadState = .playable
        clock.advance()
        try await waitUntil { clock.scheduled == 2 }
        #expect(ready.isEmpty && !surface.player.isPlaying)

        // KSPlayer reports .paused for both load states. The old deadline must lose ownership.
        surface.player.loadState = .loading
        controller.synchronize(layer: surface.layer, state: .paused)
        surface.player.loadState = .playable
        restore()
        try await waitUntil { clock.scheduled == 3 }
        clock.advance()
        try await waitUntil { clock.returned == 2 }
        #expect(ready.isEmpty && !surface.player.isPlaying)
        clock.advance()
        try await waitUntil { !ready.isEmpty }
        #expect(ready == [id] && surface.player.isPlaying && surface.player.seeks.isEmpty)
    }

    @Test(arguments: [0.0, .infinity, .nan])
    func shortDramaWithUnknownDurationKeepsEpisodeAndHistory(duration: Double) async throws {
        let surface = try Surface()
        surface.player.seekable = true
        surface.player.duration = duration
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ShortDramaProgressStore(directory: directory)
        let (model, key, episode) = try shortDrama(url: surface.layer.url, store: store)
        try store.updateEpisode(.init(position: 12, duration: 60, completed: false, updatedAt: .now),
                                episodeID: episode.id, for: key)
        await model.load()
        let playback = try #require(model.playback)
        #expect(playback.resumePosition == 12)
        let controller = KSShortDramaPlayerController()
        defer { controller.stop() }
        controller.attach(surface.coordinator, playbackID: playback.id, url: playback.url,
                          resumePosition: playback.resumePosition, desiredPlayback: true)
        var ready: [UUID] = []
        controller.restoreIfPossible(model: model) { id in ready.append(id) }
        #expect(controller.isRestoring(for: playback.id))
        let paused = duration.isNaN
        if paused { controller.pause() }
        try await waitUntil { !ready.isEmpty }
        #expect(ready == [playback.id])
        #expect(model.playback?.id == playback.id && model.errorMessage == nil)
        #expect(!controller.isRestoring(for: playback.id))
        #expect(surface.player.isPlaying == !paused)
        #expect(surface.player.seeks.isEmpty)
        model.playbackReady(id: playback.id, duration: 60)
        model.recordProgress(id: playback.id, position: 0, duration: 60)
        #expect(try store.load(for: key).episodes[episode.id]?.position == 12)
    }

    @Test func seekInformationArrivingDuringGraceRestoresWithoutAnotherCallback() async throws {
        let surface = try Surface()
        let controller = KSShortDramaPlayerController()
        let id = UUID()
        defer { controller.stop() }
        controller.attach(surface.coordinator, playbackID: id, url: surface.layer.url, resumePosition: 12, desiredPlayback: true)
        var ready: [UUID] = []
        var successes: [Bool] = []
        func restore() {
            controller.restoreIfPossible(matchesPlayback: { $0 == id }, finishRestoration: { _, position, _, succeeded, resume in
                #expect(position == 12 && !resume)
                successes.append(succeeded)
            }, hasFinished: { false }, onReady: { ready.append($0) })
        }
        restore()
        restore()
        surface.player.seekable = true
        controller.pause()
        try await waitUntil { !ready.isEmpty }
        #expect(surface.player.seeks == [12])
        #expect(successes == [true] && ready == [id])
        #expect(!surface.player.isPlaying)
    }

    @Test func obsoleteTimeoutCannotPlayReplacementOrIgnorePlayerFailure() async throws {
        let controller = KSShortDramaPlayerController()
        let surface = try Surface()
        let old = UUID()
        let current = UUID()
        defer { controller.stop() }
        controller.attach(surface.coordinator, playbackID: old, url: surface.layer.url, resumePosition: 12, desiredPlayback: true)
        controller.restoreIfPossible(matchesPlayback: { _ in true }, finishRestoration: { _, _, _, _, _ in
            Issue.record("The outgoing episode completed its restore")
        }, hasFinished: { false }, onReady: { _ in Issue.record("The outgoing episode became ready") })
        controller.attach(surface.coordinator, playbackID: current, url: surface.layer.url, resumePosition: 8, desiredPlayback: false)
        controller.release(surface.coordinator, playbackID: old)
        #expect(surface.coordinator.playerLayer === surface.layer)
        var ready: [UUID] = []
        controller.restoreIfPossible(matchesPlayback: { $0 == current }, finishRestoration: { id, _, _, succeeded, resume in
            #expect(id == current && !succeeded && !resume)
        }, hasFinished: { false }, onReady: { ready.append($0) })
        try await waitUntil { !ready.isEmpty }
        #expect(ready == [current] && !surface.player.isPlaying)

        let failing = UUID()
        controller.attach(surface.coordinator, playbackID: failing, url: surface.layer.url, resumePosition: 9, desiredPlayback: true)
        controller.restoreIfPossible(matchesPlayback: { _ in true }, finishRestoration: { _, _, _, _, _ in
            Issue.record("A failed player completed its restore")
        }, hasFinished: { false }, onReady: { _ in Issue.record("A failed player became ready") })
        controller.synchronize(layer: surface.layer, state: .error)
        _ = controller.handlePlaybackFinished(layer: surface.layer, playbackID: failing, error: CocoaError(.fileReadCorruptFile))
        controller.synchronize(layer: surface.layer, state: .paused)
        #expect(controller.playbackHasFailed(for: failing))
        #expect(!controller.isRestoring(for: failing) && !surface.player.isPlaying)
    }

    private func shortDrama(url: URL, store: ShortDramaProgressStore) throws -> (ShortDramaPlaybackModel, ShortDramaProgressKey, ShortDramaEpisode) {
        let room = LiveModel(userName: "Fixture", roomTitle: "Fixture", roomCover: "", userHeadImg: "",
                             liveType: "fixture.plugin", liveState: nil, userId: "user", roomId: "room", liveWatchedCount: nil)
        let key = ShortDramaProgressKey(pluginID: "fixture.plugin", roomID: room.roomId)
        let quality = LiveQualityDetail(roomId: room.roomId, title: "Episode", qn: 1, url: url.absoluteString,
                                       liveCodeType: .hls, liveType: "fixture.plugin", playbackHints: .init(isLive: false))
        let arguments = [LiveQualityModel(cdn: "source-a", qualitys: [quality])]
        let episodes = try ShortDramaCatalog.episodes(pluginID: key.pluginID, roomID: room.roomId, playArgs: arguments)
        let model = ShortDramaPlaybackModel(room: room, dependencies: .init(
            resolvePlatform: { _ in LiveParseJSPlatform(pluginId: "fixture.plugin", liveTypes: ["fixture.plugin"]) },
            loadArguments: { _, _ in arguments }, prepare: { _, _, episode in episode.quality }
        ), progressStore: store)
        return (model, key, try #require(episodes.first))
    }

    private func waitUntil(
        _ phase: String = "Pending restoration",
        sourceLocation: SourceLocation = #_sourceLocation,
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition(), "\(phase) did not settle", sourceLocation: sourceLocation)
    }

    @MainActor private struct Surface {
        let layer: KSPlayerLayer
        let player: RestorePlayer
        let coordinator: KSVideoPlayer.Coordinator

        init() throws {
            let options = KSOptions()
            options.playerTypes = [RestorePlayer.self]
            options.isAutoPlay = false
            options.registerRemoteControll = false
            let url = try #require(URL(string: "https://media.example.invalid/episode"))
            let playerLayer = KSPlayerLayer(url: url, options: options)
            layer = playerLayer
            player = try #require(playerLayer.player as? RestorePlayer)
            coordinator = KSVideoPlayer.Coordinator(playerLayer: playerLayer)
        }
    }
}

@MainActor private final class MetadataClock {
    private var waits: [CheckedContinuation<Void, Never>] = []
    private(set) var scheduled = 0
    private(set) var returned = 0

    func wait() async {
        guard !Task.isCancelled else { return }
        await withCheckedContinuation { continuation in
            scheduled += 1
            waits.append(continuation)
        }
        returned += 1
    }

    func advance() { waits.removeFirst().resume() }

    func releaseAll() {
        for wait in waits { wait.resume() }
        waits.removeAll()
    }
}

/// Changes to duration and seekability deliberately deliver no layer-state callbacks.
@MainActor private final class RestorePlayer: NSObject, @preconcurrency MediaPlayerProtocol {
    weak var delegate: MediaPlayerDelegate?
    let view = UIView()
    var duration: TimeInterval = 60
    let fileSize: Int64 = 0
    let naturalSize = CGSize.zero
    let chapters: [Chapter] = []
    var currentPlaybackTime: TimeInterval = 0
    var playbackRate: Float = 1
    let dynamicInfo = DynamicInfo(metadata: { [:] }, bytesRead: { 0 }, audioBitrate: { 0 }, videoBitrate: { 0 })
    var ioContext: AbstractAVIOContext? { nil }
    let playableTime: TimeInterval = 60
    let isReadyToPlay = true
    var playbackState: MediaPlaybackState = .idle
    var loadState: MediaLoadState = .playable
    var seekable = false
    var isMuted = false
    var allowsExternalPlayback = false
    var usesExternalPlaybackWhileExternalScreenIsActive = false
    var playbackVolume: Float = 1
    var subtitleDataSource: (any ConstantSubtitleDataSource)? { nil }
    private let coordinatorPlayer = AVPlayer()
    var playbackCoordinator: AVPlaybackCoordinator { coordinatorPlayer.playbackCoordinator }
    var pipController: KSPictureInPictureProtocol?
    var seeks: [TimeInterval] = []
    private(set) var playRequests = 0
    var holdsSeek = false
    var pendingSeek: (@MainActor @Sendable (Bool) -> Void)?

    required init(url: URL, options: KSOptions, formatContext: FormatContext?) {}
    func prepareToPlay() { delegate?.readyToPlay(player: self) }
    func seek(time: TimeInterval, completion: @MainActor @escaping @Sendable (Bool) -> Void) {
        seeks.append(time)
        currentPlaybackTime = time
        if holdsSeek { pendingSeek = completion } else { completion(true) }
    }
    func completeSeek() {
        let completion = pendingSeek
        pendingSeek = nil
        completion?(true)
    }
    func play() {
        playRequests += 1
        playbackState = .playing
    }
    func pause() { playbackState = .paused }
    func stop() { playbackState = .stopped }
    func reset() { playbackState = .idle }
    func replace(playerItem: PlayerItem, options: KSOptions) {}
    func replace(io: Either<URL, AbstractAVIOContext>, options: KSOptions) {}
    func startRecord(url: URL) {}
    func stopRecord() {}
    func enterBackground() {}
    func enterForeground() {}
    func thumbnailImageAtCurrentTime() async -> CGImage? { nil }
    func tracks(mediaType: AVMediaType) -> [MediaPlayerTrack] { [] }
    func select(track: some MediaPlayerTrack) {}
    func configPIP() {}
}
#endif
