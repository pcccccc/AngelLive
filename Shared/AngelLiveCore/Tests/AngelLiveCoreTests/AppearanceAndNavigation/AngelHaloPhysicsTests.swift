import Foundation
import SharedAssets
import Testing

@Suite("Angel Halo v4 refresh physics and palette")
struct AngelHaloPhysicsTests {

    @Test("Deadzone, gathering, 42% flip haptic, 72pt ignite haptic, and 66pt hysteresis")
    func pullDeadzonePhasesHapticsAndHysteresis() {
        var state = AngelHaloPhysicsState()

        // Within deadzone (0–10pt): idle, zero haptics.
        #expect(state.updatePull(distance: 0, isDragging: true, reduceMotion: false).isEmpty)
        #expect(state.phase == .idle)
        #expect(state.updatePull(distance: 10, isDragging: true, reduceMotion: false).isEmpty)
        #expect(state.phase == .idle)
        #expect(state.normalizedProgress == 0)

        // Gathering phase (10–36pt, p < 0.42): upright ring, no haptic yet.
        #expect(state.updatePull(distance: 25, isDragging: true, reduceMotion: false).isEmpty)
        #expect(state.phase == .gathering)
        #expect(state.pitchDegrees(reduceMotion: false) == 0)
        #expect(state.tiltDegrees(reduceMotion: false) == 0)

        // Crossing 42% (10 + 0.42 * 62 = 36.04pt): enters tilting and emits flip haptic once.
        let flipEvents = state.updatePull(distance: 37, isDragging: true, reduceMotion: false)
        #expect(flipEvents == [.flipThreshold])
        #expect(flipEvents[0].intensity == 0.25)
        #expect(state.phase == .tilting)
        #expect(state.pitchDegrees(reduceMotion: false) > 0)
        #expect(state.tiltDegrees(reduceMotion: false) < 0)

        // Continued pull in tilting: debounced, no duplicate flip haptic.
        #expect(state.updatePull(distance: 56, isDragging: true, reduceMotion: false).isEmpty)
        #expect(state.phase == .tilting)

        // Crossing 72pt threshold: armed + ignite haptic + shockwave & recoil.
        let igniteEvents = state.updatePull(distance: 72, isDragging: true, reduceMotion: false)
        #expect(igniteEvents == [.igniteThreshold])
        #expect(igniteEvents[0].intensity == 0.75)
        #expect(state.phase == .armed)
        #expect(state.shockwaveProgress > 0)
        #expect(state.ignitionRecoil > 0)
        #expect(state.pitchDegrees(reduceMotion: false) == 73.5)
        #expect(state.tiltDegrees(reduceMotion: false) == -7.0)

        // Hysteresis: slight pull-back to 68pt stays armed with zero haptics.
        #expect(state.updatePull(distance: 68, isDragging: true, reduceMotion: false).isEmpty)
        #expect(state.phase == .armed)

        // Pull-back below 66pt disarms back to tilting.
        #expect(state.updatePull(distance: 65, isDragging: true, reduceMotion: false).isEmpty)
        #expect(state.phase == .tilting)
    }

    @Test("Hovering refresh activates 30Hz gyro tilt after 1.5s and completion emits haptic and newly-live signal")
    func refreshingGyroAndCompletionLifecycle() {
        var state = AngelHaloPhysicsState()
        _ = state.updatePull(distance: 76, isDragging: true, reduceMotion: false)
        state.beginRefreshing(reduceMotion: false)
        #expect(state.phase == .refreshing)
        #expect(!state.shouldEnableGyro(reduceMotion: false))

        // Before 1.5s: gyro remains disabled.
        for _ in 0..<28 {
            state.advance(dt: 0.05, reduceMotion: false)
        }
        #expect(state.refreshElapsed < 1.5)
        #expect(!state.shouldEnableGyro(reduceMotion: false))
        state.updateGyroTilt(normalizedRoll: 1.0, reduceMotion: false)
        #expect(state.gyroTiltDegrees == 0)

        // Past 1.5s: gyro activates and tilts smoothly within ±4°.
        for _ in 0..<4 {
            state.advance(dt: 0.05, reduceMotion: false)
        }
        #expect(state.shouldEnableGyro(reduceMotion: false))
        for _ in 0..<20 {
            state.updateGyroTilt(normalizedRoll: 1.0, reduceMotion: false)
        }
        #expect(state.gyroTiltDegrees > 2.5 && state.gyroTiltDegrees <= 4.0)
        #expect(state.tiltDegrees(reduceMotion: false) > -7.0)
        #expect(state.orbitPhase > 0)

        // Completion with newly live rooms: emits .complete haptic (0.40) + +2 extra stardust.
        let completeEvents = state.endRefreshing(hasNewlyLiveRooms: true, reduceMotion: false)
        #expect(completeEvents == [.complete])
        #expect(completeEvents[0].intensity == 0.40)
        #expect(state.phase == .completing)
        #expect(state.hasNewlyLiveRooms)
        #expect(state.completionStardustCount == 10)
        #expect(state.gyroTiltDegrees == 0)

        // Advance through completion duration -> settles cleanly to idle.
        for _ in 0..<15 {
            state.advance(dt: 0.05, reduceMotion: false)
        }
        #expect(state.phase == .idle)
        #expect(!state.hasNewlyLiveRooms)
        #expect(state.completionStardustCount == 8)
    }

    @Test("Reduce Motion disables 3D flip, shockwave, hover bob, and gyro while keeping breathing alpha")
    func reduceMotionDegradation() {
        var state = AngelHaloPhysicsState()
        _ = state.updatePull(distance: 25, isDragging: true, reduceMotion: true)
        #expect(state.pitchDegrees(reduceMotion: true) == 73.5)
        #expect(state.tiltDegrees(reduceMotion: true) == -7.0)

        _ = state.updatePull(distance: 76, isDragging: true, reduceMotion: true)
        #expect(state.shockwaveProgress == 0)
        state.beginRefreshing(reduceMotion: true)

        for _ in 0..<40 {
            state.advance(dt: 0.05, reduceMotion: true)
        }
        #expect(!state.shouldEnableGyro(reduceMotion: true))
        #expect(state.hoverOffsetY(reduceMotion: true) == 0)
        #expect(state.orbitPhase == 0)
        let alpha = state.overallAlpha(reduceMotion: true)
        #expect(alpha >= 0.68 && alpha <= 1.0)
    }

    @Test("Palette resolves Sacred Gold Coral default, Appearance 2.0 custom accent, light-mode contrast, and newly-live emerald")
    func paletteResolution() {
        // Default dark mode: Sacred Gold Coral exact anchors.
        let defaultDark = AngelHaloPalette.resolve(themeAccent: nil, isDarkMode: true, hasNewlyLiveRooms: false)
        #expect(defaultDark.core == AngelHaloPalette.sacredWarmWhite)
        #expect(defaultDark.mid == AngelHaloPalette.sacredChampagneGold)
        #expect(defaultDark.outer == AngelHaloPalette.sacredCoralGlow)
        #expect(!defaultDark.usesDualToneCompletion)

        // Light mode tightens glow and boosts contrast shadow.
        let defaultLight = AngelHaloPalette.resolve(themeAccent: nil, isDarkMode: false, hasNewlyLiveRooms: false)
        #expect(defaultLight.glowOpacity < defaultDark.glowOpacity)
        #expect(defaultLight.contrastShadowOpacity > defaultDark.contrastShadowOpacity)
        #expect(defaultLight.mid.relativeLuminance < defaultDark.mid.relativeLuminance)

        // Custom Appearance 2.0 accent color blends warm white into core and uses custom outer glow.
        let oceanAccent = AngelHaloColorRGBA(rgb: 0x28546B)
        let customDark = AngelHaloPalette.resolve(themeAccent: oceanAccent, isDarkMode: true, hasNewlyLiveRooms: false)
        #expect(customDark.outer == oceanAccent)
        #expect(customDark.core.relativeLuminance > oceanAccent.relativeLuminance)

        // Newly live rooms enable dual-tone emerald sparkle.
        let newlyLiveDark = AngelHaloPalette.resolve(themeAccent: nil, isDarkMode: true, hasNewlyLiveRooms: true)
        #expect(newlyLiveDark.usesDualToneCompletion)
        #expect(newlyLiveDark.sparkleSecondary == AngelHaloPalette.newlyLiveEmerald)
    }

    @Test("Refresh pacing enforces minimum hover duration and runs completion hook before returning")
    @MainActor
    func refreshPacingEnforcesMinimumHoverAndCompletionOrder() async {
        let clock = ContinuousClock()
        let started = clock.now
        var events: [String] = []
        var elapsedAtWillComplete: Duration = .zero

        await AngelHaloRefreshPacing.run(
            minimumHoverDuration: .milliseconds(120),
            completionFlightDuration: .milliseconds(80),
            onWillComplete: {
                events.append("willComplete")
                elapsedAtWillComplete = started.duration(to: clock.now)
            },
            operation: {
                events.append("operation")
            }
        )

        let totalElapsed = started.duration(to: clock.now)
        #expect(events == ["operation", "willComplete"])
        #expect(elapsedAtWillComplete >= .milliseconds(100))
        #expect(totalElapsed >= .milliseconds(180))
    }
}
