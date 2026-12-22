#if os(macOS) && canImport(KSPlayer)
import Testing
import Foundation
import KSPlayer
import Metal
@testable import AngelLiveDependencies

@MainActor
struct MacVideoClockTests {
    @Test func preferredDisplayLinkFrameRate() {
        let options = PlayerOptions()
        #expect(!options.preferredFrame(fps: 30))
        #expect(!options.preferredFrame(fps: 60))
        #expect(options.preferredFrame(fps: 120))

        options.enablesMacOSHighFrameRateClockTolerance = true
        for fps: Float in [15, 24, 29.97, 30, 50, 59.94, 60, 120, 240] {
            #expect(options.preferredFrame(fps: fps))
        }
        for fps: Float in [-1, 0, Float(15).nextDown, Float(240).nextUp, 1000, .nan, .infinity] {
            #expect(!options.preferredFrame(fps: fps))
        }
    }

    @Test func highFrameRateTolerance() async throws {
        try #require(MTLCreateSystemDefaultDevice() != nil, "Clock fixture requires a Metal device")
        let options = ClockProbeOptions()
        options.audioOutputType = SilentFixtureAudioOutput.self
        options.videoDecodeType = .software
        options.renderUseDispatchSourceTimer = true
        options.preferredForwardBufferDuration = 0
        options.registerRemoteControll = false
        options.automaticWindowResize = false
        options.canStartPictureInPictureAutomaticallyFromInline = false
        options.isLoopPlay = false
        options.formatContextOptions["rw_timeout"] = 2_000_000
        var outcome: ClockProbeOutcome?
        options.onResult = { outcome = $0 }
        let player = KSMEPlayer(url: try MediaTransformFixture.url("media-transform-plain.m3u8"), options: options)
        defer { player.stop() }
        let surface = player.view
        surface.frame = CGRect(x: 0, y: 0, width: 160, height: 96)
        player.prepareToPlay()
        player.play()
        let deadline = ContinuousClock.now + .seconds(10)
        while outcome == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        switch try #require(outcome, "Player did not provide a video clock") {
        case .passed: break
        case .defaultFailure: Issue.record("The default clock should wait for an early frame")
        case .leadFailure(let lead): Issue.record("Expected presentation at lead \(lead)")
        case .sequenceFailure: Issue.record("Unexpected clock decision or consecutive-delay count")
        }
    }

    @Test(arguments: [false, true])
    func snapshotsKeepClockPolicy(enabled: Bool) {
        let options = PlayerOptions()
        options.enablesMacOSHighFrameRateClockTolerance = enabled
        #expect(options.mediaTransformSessionSnapshot().enablesMacOSHighFrameRateClockTolerance == enabled)
        #expect(options.dualStreamVideoSessionSnapshot().enablesMacOSHighFrameRateClockTolerance == enabled)
    }
}

private enum ClockProbeOutcome: Sendable {
    case passed, defaultFailure, leadFailure(Double), sequenceFailure
}

// The only subclass state is onResult, read and cleared exclusively on the main actor.
private final class ClockProbeOptions: PlayerOptions, @unchecked Sendable {
    @MainActor var onResult: ((ClockProbeOutcome) -> Void)?

    override func videoClockSync(main: KSClock, nextVideoTime: TimeInterval, fps: Double, frameCount: UInt) -> ClockProcessType {
        // KSMEPlayer invokes this override from its main-actor video renderer.
        // Keep KSClock in this synchronous call; only the value-only result crosses isolation.
        guard MainActor.assumeIsolated({ onResult != nil }) else {
            return super.videoClockSync(main: main, nextVideoTime: nextVideoTime, fps: fps, frameCount: frameCount)
        }
        let outcome = evaluate(main)
        MainActor.assumeIsolated {
            let callback = onResult
            onResult = nil
            callback?(outcome)
        }
        return super.videoClockSync(main: main, nextVideoTime: nextVideoTime, fps: fps, frameCount: frameCount)
    }

    private func evaluate(_ realClock: KSClock) -> ClockProbeOutcome {
        var clock = realClock
        clock.rate = 0
        let options = PlayerOptions()
        options.videoDelay = clock.time.seconds
        func sync(_ time: Double, fps: Double = 60) -> ClockProcessType {
            options.videoClockSync(main: clock, nextVideoTime: time, fps: fps, frameCount: 3)
        }
        let halfFrame = 1.0 / 120
        let tick = 1.0 / 60
        guard case .remain = sync(halfFrame.nextUp) else { return .defaultFailure }
        options.enablesMacOSHighFrameRateClockTolerance = true
        for lead in [halfFrame, halfFrame.nextUp, tick] {
            guard case .next = sync(lead) else { return .leadFailure(lead) }
        }
        guard case .remain = sync(tick.nextUp),
              case .next = sync(tick, fps: 50),
              case .remain = sync(tick, fps: 49),
              case .next = sync(tick, fps: 30),
              case .remain = sync(tick.nextUp, fps: 30),
              case .dropFrame(count: 1) = sync(-0.2),
              case .next = sync(tick),
              case .dropFrame(count: 1) = sync(-0.2) else { return .sequenceFailure }
        return .passed
    }
}

#endif
