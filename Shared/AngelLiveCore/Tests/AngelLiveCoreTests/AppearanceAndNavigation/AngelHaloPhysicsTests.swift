import Foundation
@testable import SharedAssets
import Testing

@Suite("Angel Halo v5 fluid polish physics, curves, and pacing")
struct AngelHaloPhysicsTests {
    @Test("非拖拽回弹、搜索栏和导航栏变化不会启动下拉或粒子动画")
    func passiveOverscroll() {
        var state = AngelHaloPhysicsState()
        for distance in [0.0, 48, 60, 78, 110, 4, 0] {
            #expect(state.updatePull(distance: distance, isDragging: false, reduceMotion: false).isEmpty)
            #expect(state.phase == .idle)
            #expect(state.normalizedProgress == 0)
            #expect(state.overallAlpha(reduceMotion: false) == 0)
            #expect(!state.needsActiveDisplayLink)
        }
        _ = state.updatePull(distance: 48, isDragging: true, reduceMotion: false)
        #expect(state.phase == .pulling)
        _ = state.updatePull(distance: 96, isDragging: false, reduceMotion: false)
        #expect(state.phase == .idle)
        #expect(!state.needsActiveDisplayLink)
    }

    @Test("只累计手指越过顶边后的位移，切换窗口尺寸、导航栏和手势都要重建基准")
    func pullGestureOrigin() {
        var gate = AngelHaloPullGesture()
        func distance(_ finger: Double, _ slot: Double, inset: Double = 96, height: Double = 800,
                      tracking: Bool = true) -> Double {
            gate.distance(tracking: tracking, translation: finger, exposure: slot, topInset: inset,
                          size: CGSize(width: 400, height: height))
        }
        #expect(distance(0, 0) == 0)
        #expect(distance(260, 0) == 0)
        #expect(distance(260, 60) == 0)
        #expect(distance(260, 60, inset: 156) == 0)
        #expect(distance(264, 64, inset: 156) == 4)
        #expect(distance(264, 110, inset: 156, height: 740) == 0)
        #expect(distance(300, 130, tracking: false) == 0)
        #expect(distance(0, 44) == 0)
        #expect(distance(-10, 50) == 0)
        #expect(distance(0, 0) == 0)
        #expect(distance(140, 80) == 80)
        #expect(distance(0, 78, tracking: false) == 0)
    }


    @Test("Scheme A Silk Orbit Weave 0->1 continuous reveal with zero jump, 78pt ignite, 70pt hysteresis, and overpull tension")
    func schemeAContinuousPullAndTension() {
        var state = AngelHaloPhysicsState()

        // Deadzone [0, 6pt]: idle, zero alpha, zero haptics.
        #expect(state.updatePull(distance: 0, isDragging: true, reduceMotion: false).isEmpty)
        #expect(state.phase == .idle)
        #expect(state.overallAlpha(reduceMotion: false) == 0)

        #expect(state.updatePull(distance: 6.0, isDragging: true, reduceMotion: false).isEmpty)
        #expect(state.phase == .idle)
        #expect(state.overallAlpha(reduceMotion: false) == 0)

        // Immediately past deadzone (6.5pt): true-zero smoothstep reveal (no 0.25 alpha jump, no 0.74 scale jump).
        #expect(state.updatePull(distance: 6.5, isDragging: true, reduceMotion: false).isEmpty)
        #expect(state.phase == .pulling)
        let earlySnap = state.pullSnapshot(reduceMotion: false)
        #expect(earlySnap.overallAlpha > 0 && earlySnap.overallAlpha < 0.01)
        #expect(state.scaleFactor(reduceMotion: false) == 1.0)
        #expect(earlySnap.seedStarAlpha > 0)
        #expect(earlySnap.weaveFraction == 0)
        #expect(earlySnap.tiltMix == 0)
        #expect(earlySnap.rx == 12.0 && earlySnap.ry == 12.0)

        // Stage 1 -> Stage 2 overlap (p ≈ 0.30, travel = 6 + 0.30*72 = 27.6pt):
        // Seed star reached full 5.4pt, bilateral weave already underway.
        #expect(state.updatePull(distance: 27.6, isDragging: true, reduceMotion: false).isEmpty)
        let stage1Snap = state.pullSnapshot(reduceMotion: false)
        #expect(stage1Snap.overallAlpha == 1.0)
        #expect(abs(stage1Snap.seedStarRadius - 5.4) < 0.05)
        #expect(stage1Snap.seedStarAlpha == 1.0)
        #expect(stage1Snap.weaveFraction > 0.15 && stage1Snap.weaveFraction < 0.35)
        #expect(stage1Snap.orbitStarAppear == 0)

        // Crossing 3D unfold threshold p = 0.52 (travel = 6 + 0.52*72 = 43.44pt -> 44pt):
        // Emits .flipThreshold once, seed star fades smoothly (zero hard cut), orbit star starts appearing.
        let flipEvents = state.updatePull(distance: 44.0, isDragging: true, reduceMotion: false)
        #expect(flipEvents == [.flipThreshold])
        #expect(flipEvents[0].intensity == 0.25)
        let midSnap = state.pullSnapshot(reduceMotion: false)
        #expect(midSnap.seedStarAlpha > 0.3 && midSnap.seedStarAlpha < 0.85)
        #expect(midSnap.weaveFraction > 0.75 && midSnap.weaveFraction < 1.0)
        #expect(midSnap.orbitStarAppear > 0 && midSnap.orbitStarAppear < 0.2)

        // Stage 3 full 3D unfold approaching armed (p = 0.85, travel = 67.2pt):
        // Seed star fully merged (0), weave closed (1), rx approaching 24, ry approaching 8.2.
        #expect(state.updatePull(distance: 67.2, isDragging: true, reduceMotion: false).isEmpty)
        let unfoldSnap = state.pullSnapshot(reduceMotion: false)
        #expect(unfoldSnap.seedStarAlpha == 0)
        #expect(unfoldSnap.weaveFraction == 1.0)
        #expect(unfoldSnap.orbitStarAppear == 1.0)
        #expect(unfoldSnap.rx > 21.0 && unfoldSnap.rx < 24.0)
        #expect(unfoldSnap.ry > 8.2 && unfoldSnap.ry < 9.5)
        #expect(unfoldSnap.pitchDegrees > 55.0 && unfoldSnap.pitchDegrees < 73.5)
        #expect(unfoldSnap.tiltDegrees < -5.0 && unfoldSnap.tiltDegrees > -7.0)

        // Crossing 78pt trigger threshold: armed + ignite haptic + 48x16.4pt 3D geometry.
        let igniteEvents = state.updatePull(distance: 78.0, isDragging: true, reduceMotion: false)
        #expect(igniteEvents == [.igniteThreshold])
        #expect(igniteEvents[0].intensity == 0.75)
        #expect(state.phase == .armed)
        #expect(state.shockwaveProgress > 0)
        #expect(state.ignitionRecoil > 0)
        #expect(state.pitchDegrees(reduceMotion: false) == 73.5)
        #expect(state.tiltDegrees(reduceMotion: false) == -7.0)
        let armedSnap = state.pullSnapshot(reduceMotion: false)
        #expect(armedSnap.tensionScale == 1.0)
        #expect(abs(armedSnap.rx / (1.0 + sin(state.ignitionRecoil * .pi) * 0.05) - 24.0) < 0.05)
        #expect(abs(armedSnap.ry / (1.0 + sin(state.ignitionRecoil * .pi) * 0.05) - 8.2) < 0.05)

        // Over-pull elastic tension (travel > 78pt): smoothly scales up to +7% instead of clamping at 72pt.
        #expect(state.updatePull(distance: 150.0, isDragging: true, reduceMotion: false).isEmpty)
        let overpullSnap = state.pullSnapshot(reduceMotion: false)
        #expect(overpullSnap.tensionScale > 1.02 && overpullSnap.tensionScale <= 1.07)
        #expect(overpullSnap.glowRadius > 29.0)

        // Hysteresis: pull-back to 71pt stays armed with zero haptics; below 70pt disarms back to pulling.
        #expect(state.updatePull(distance: 71.0, isDragging: true, reduceMotion: false).isEmpty)
        #expect(state.phase == .armed)
        #expect(state.updatePull(distance: 69.5, isDragging: true, reduceMotion: false).isEmpty)
        #expect(state.phase == .pulling)
    }

    @Test("115pt/rev hand-tracked orbit star is linear, reverses on pull-back, adapts tail, and has zero autonomous orbit in pulling/armed")
    func handTrackedOrbitStarAndZeroAutonomousDrift() {
        var state = AngelHaloPhysicsState()

        // At travel = 46pt: spinAngle starts at π/2.
        _ = state.updatePull(distance: 46.0, isDragging: true, dt: 0.016, reduceMotion: false)
        #expect(abs(state.spinAngle - .pi * 0.5) < 0.0001)

        // Pull +115pt to 161pt: exactly 1 full revolution (π/2 + 2π).
        _ = state.updatePull(distance: 161.0, isDragging: true, dt: 0.1, reduceMotion: false)
        #expect(state.phase == .armed)
        #expect(abs(state.spinAngle - (.pi * 0.5 + 2.0 * .pi)) < 0.0001)
        let fastDownTail = state.currentTailArcSpan
        #expect(fastDownTail > AngelHaloPhysicsState.restingTailArcSpan + 0.3)
        #expect(state.smoothedTailDirection > 0)

        // Pull another +115pt to 276pt: 2 full revolutions continuously!
        _ = state.updatePull(distance: 276.0, isDragging: true, dt: 0.1, reduceMotion: false)
        #expect(abs(state.spinAngle - (.pi * 0.5 + 4.0 * .pi)) < 0.0001)

        // Hold finger still in .armed for 2 seconds: ZERO autonomous orbit drift, tail relaxes to 0.32 rad.
        let heldAngle = state.spinAngle
        for _ in 0..<40 {
            state.advance(dt: 0.05, reduceMotion: false)
        }
        #expect(state.spinAngle == heldAngle)
        #expect(abs(state.currentTailArcSpan - AngelHaloPhysicsState.restingTailArcSpan) < 0.02)

        // Push back up from 276pt -> 161pt -> 90pt: star smoothly reverses and tail flips direction!
        for target in [230.0, 190.0, 161.0, 120.0, 90.0] {
            _ = state.updatePull(distance: target, isDragging: true, dt: 0.04, reduceMotion: false)
        }
        #expect(state.spinAngle < heldAngle)
        #expect(abs(state.spinAngle - AngelHaloPhysicsState.handTrackedSpinAngle(for: 90.0)) < 0.0001)
        #expect(state.smoothedTailDirection < 0)

        // Hold still in .pulling as well: ZERO autonomous drift.
        _ = state.updatePull(distance: 62.0, isDragging: true, dt: 0.04, reduceMotion: false)
        #expect(state.phase == .pulling)
        let pullingHeldAngle = state.spinAngle
        for _ in 0..<20 {
            state.advance(dt: 0.05, reduceMotion: false)
        }
        #expect(state.spinAngle == pullingHeldAngle)
    }

    @Test("Settling follows spring rebound without reversing star, then seamlessly accelerates into refreshing at 4.85 rad/s")
    func settlingReboundNoReverseAndSeamlessTakeoff() {
        var state = AngelHaloPhysicsState()
        _ = state.updatePull(distance: 150.0, isDragging: true, dt: 0.05, reduceMotion: false)
        #expect(state.phase == .armed)
        let releaseAngle = state.spinAngle

        // Finger released at 150pt -> enters .settling with positive coast omega in [0.25, 1.4].
        state.beginSettling(travel: 150.0, verticalVelocity: -240.0, reduceMotion: false)
        #expect(state.phase == .settling)
        #expect(state.settleCoastOmega >= 0.25 && state.settleCoastOmega <= 1.40)

        // Simulate spring rebounding UP from 150pt -> 105pt -> 76pt -> 65pt -> 61pt.
        // Star MUST NEVER reverse (spinAngle strictly non-decreasing), and coast decays smoothly.
        var previousAngle = releaseAngle
        let initialCoast = state.settleCoastOmega
        for (travel, vy) in [(125.0, -320.0), (95.0, -220.0), (74.0, -120.0), (64.0, -45.0)] {
            state.advance(dt: 0.03, reduceMotion: false)
            let landed = state.updateSettling(travel: travel, verticalVelocity: vy, reduceMotion: false)
            #expect(!landed)
            #expect(state.phase == .settling)
            #expect(state.spinAngle >= previousAngle)
            previousAngle = state.spinAngle
        }
        #expect(state.settleCoastOmega <= initialCoast)

        // Landing criteria met: |61.2 - 60| <= 2.5pt AND |vy| = 12 < 22pt/s -> transitions to .refreshing!
        let angleBeforeLanding = state.spinAngle
        let omegaBeforeLanding = state.settleCoastOmega
        let landed = state.updateSettling(travel: 61.2, verticalVelocity: -12.0, reduceMotion: false)
        #expect(landed)
        #expect(state.phase == .refreshing)
        // Zero angle jump, zero angular velocity cliff!
        #expect(state.spinAngle == angleBeforeLanding)
        #expect(state.currentOmega == omegaBeforeLanding)

        // Smooth acceleration toward 4.85 rad/s.
        for _ in 0..<20 {
            state.advance(dt: 0.04, reduceMotion: false)
        }
        #expect(state.currentOmega > 4.6 && state.currentOmega <= 4.86)
        #expect(state.spinAngle > angleBeforeLanding)

        // Test fallback timeout (0.48s) if spring never slows below 22pt/s.
        var timeoutState = AngelHaloPhysicsState()
        _ = timeoutState.updatePull(distance: 110.0, isDragging: true, reduceMotion: false)
        timeoutState.beginSettling(travel: 110.0, verticalVelocity: -60.0, reduceMotion: false)
        #expect(timeoutState.phase == .settling)
        for _ in 0..<10 {
            timeoutState.advance(dt: 0.05, reduceMotion: false)
        }
        #expect(timeoutState.phase == .refreshing)
    }

    @Test("大标题收起前冻结真实顶位，正常帧原样通过，单帧或连续过冲都停在顶位")
    func nativeRetractionAtLargeTitle() {
        let size = CGSize(width: 400, height: 800)
        for top: CGFloat in [166, 151.5] {
            for slot: CGFloat in [44, 60] {
                var guardrail = AngelHaloNativeRetraction()
                guardrail.begin(restingTopInset: top, adjustedTopInset: top + slot, offsetY: -top - slot,
                                size: size, isInteracting: false, now: 1)
                #expect(guardrail.isActive)
                for y in [-top - slot, -top - slot / 2, -top - 1, -top] {
                    #expect(guardrail.correction(offsetY: y, size: size, isInteracting: false, now: 1.1) == nil)
                }
                for overshoot: CGFloat in [0.25, 50, 60] {
                    let target = guardrail.correction(offsetY: -top + overshoot, size: size, isInteracting: false, now: 1.3)
                    #expect(target == -top)
                    #expect(guardrail.correction(offsetY: -top, size: size, isInteracting: false, now: 1.3) == nil)
                }
            }
        }
    }

    @Test("收起限位不干预阅读中、手势接管、尺寸变化和窗口结束后的滚动")
    func nativeRetractionRelease() {
        let size = CGSize(width: 400, height: 800)
        var guardrail = AngelHaloNativeRetraction()
        func begin(_ y: CGFloat = -226, interacting: Bool = false, inset: CGFloat = 226) {
            guardrail.begin(restingTopInset: 166, adjustedTopInset: inset, offsetY: y, size: size,
                            isInteracting: interacting, now: 0)
        }
        for y: CGFloat in [-210, -166, 0, 370] {
            begin(y)
            #expect(!guardrail.isActive)
        }
        begin(-170, inset: 170)
        #expect(!guardrail.isActive)
        begin(interacting: true)
        #expect(!guardrail.isActive)
        begin()
        #expect(guardrail.correction(offsetY: -106, size: size, isInteracting: true, now: 0.1) == nil)
        #expect(guardrail.correction(offsetY: -96, size: size, isInteracting: false, now: 0.2) == nil)
        begin()
        let rotated = CGSize(width: size.height, height: size.width)
        #expect(guardrail.correction(offsetY: -106, size: rotated, isInteracting: false, now: 0.1) == nil)
        #expect(!guardrail.isActive)
        begin()
        #expect(guardrail.correction(offsetY: -106, size: size, isInteracting: false, now: 0.65) == nil)
        #expect(!guardrail.isActive)
    }

    @Test("首拉和后续刷新只在原生滚动停止且槽位撤销后接续剩余距离")
    func resumeInterruptedRetraction() {
        let size = CGSize(width: 400, height: 800)
        var retraction = AngelHaloNativeRetraction()
        for top: CGFloat in [166, 0, 151.5] {
            let slot = top + 60
            retraction.begin(restingTopInset: top, adjustedTopInset: slot, offsetY: -slot,
                             size: size, isInteracting: false, now: 0)
            func target(_ y: CGFloat, inset: CGFloat? = nil, touching: Bool = false,
                        animating: Bool = false, width: CGFloat = 400) -> CGFloat? {
                retraction.remainingTarget(offsetY: y, adjustedTopInset: inset ?? top,
                                           size: CGSize(width: width, height: 800),
                                           isInteracting: touching, isAnimating: animating)
            }
            #expect(target(-slot, inset: slot) == nil)
            #expect(target(-slot, inset: top + 20) == nil)
            #expect(target(-slot, touching: true) == nil)
            #expect(target(-slot, animating: true) == nil)
            #expect(target(-slot, width: 800) == nil)
            #expect(target(-slot) == -top)
            #expect(target(-top - 18) == -top)
            #expect(target(-top - 0.25) == nil)
            #expect(target(-top) == nil)
            #expect(target(350) == nil)
            #expect(retraction.correction(offsetY: -top + 20, size: size, isInteracting: false, now: 0.3) == -top)
            #expect(retraction.correction(offsetY: -slot, size: size, isInteracting: true, now: 0.4) == nil)
            #expect(target(-slot) == nil)
        }
    }

    @Test("首拉阈值前取消不会点亮回弹帧，下一次越过阈值仍能正常收尾")
    func cancelledFirstPull() {
        var gesture = AngelHaloPullGesture()
        var physics = AngelHaloPhysicsState()
        func move(_ y: Double, finger: Bool) {
            let distance = gesture.distance(tracking: finger, translation: y * 2, exposure: y,
                                            topInset: 166, size: CGSize(width: 400, height: 800))
            _ = physics.updatePull(distance: distance, isDragging: finger, reduceMotion: false)
        }
        move(0, finger: true)
        move(77, finger: true)
        #expect(physics.phase == .pulling)
        for y in [77.0, 49, 10, 0] {
            move(y, finger: false)
            #expect(physics.phase == .idle)
        }
        move(0, finger: true)
        move(82, finger: true)
        #expect(physics.phase == .armed)
        physics.beginSettling(travel: 82, verticalVelocity: 0, reduceMotion: false)
        _ = physics.updateSettling(travel: 60, verticalVelocity: 0, reduceMotion: false)
        #expect(physics.phase == .refreshing)
        _ = physics.endRefreshing(outcome: .success, hasNewlyLiveRooms: false, reduceMotion: false)
        for _ in 0..<18 { physics.advance(dt: 0.05, reduceMotion: false) }
        #expect(physics.phase == .idle)
        #expect(!physics.needsActiveDisplayLink)
    }

    @Test("静默完成时才附着的列表仍需等待松手，只完成一次")
    @MainActor
    func lateAttachmentAtCompletion() async {
        let list = NSObject()
        let id = ObjectIdentifier(list)
        let coordinator = AngelHaloDragCoordinator.shared
        defer { coordinator.unregister(scrollViewID: id) }
        var attached = false
        var completions = 0
        var released = false
        await AngelHaloRefreshPacing.run(
            scrollViewIDProvider: { attached ? id : nil },
            minimumHoverDuration: .zero, successCollapseDelay: .zero,
            onWillComplete: { _ in
                completions += 1
                attached = true
                coordinator.updateExposure(for: id, exposedSlot: 0, isActiveOnScreen: true)
                coordinator.beginDrag(for: id)
                Task { @MainActor in
                    released = true
                    coordinator.endDrag(for: id)
                }
            },
            operation: { .success }
        )
        #expect(released)
        #expect(completions == 1)
        #expect(!coordinator.isDragging(for: id))
    }

    @Test("Continuous baselineTopInset, C1 slotCenterOffsetFromTop, and retractGuard active swipe-up release")
    func layoutMathAndRetractGuardRelease() {
        // Across beginRefreshing() (+60pt added to adjustedContentInset.top), baselineTopInset has zero jump.
        let before = AngelHaloPhysicsState.baselineTopInset(
            adjustedTopInset: 204,
            safeAreaTop: 196,
            isControlRefreshing: false,
            nonRefreshingExtraInset: 8
        )
        let after = AngelHaloPhysicsState.baselineTopInset(
            adjustedTopInset: 264,
            safeAreaTop: 196,
            isControlRefreshing: true,
            nonRefreshingExtraInset: 8
        )
        #expect(before == 204)
        #expect(after == 204)

        // Nav bar collapses by 52pt during loading -> baselineTopInset tracks smoothly.
        let collapsed = AngelHaloPhysicsState.baselineTopInset(
            adjustedTopInset: 212,
            safeAreaTop: 144,
            isControlRefreshing: true,
            nonRefreshingExtraInset: 8
        )
        #expect(collapsed == 152)

        // iOS 26/27 .large + .searchable: UIRefreshControl adds +60pt to BOTH adjustedContentInset.top and safeAreaInsets.top.
        // Using appliedRefreshInset = 60 keeps baseline continuous (222) at rest and collapses cleanly (106) on scroll-up.
        let largeBefore = AngelHaloPhysicsState.baselineTopInset(
            adjustedTopInset: 222,
            safeAreaTop: 222,
            isControlRefreshing: false,
            nonRefreshingExtraInset: 0,
            appliedRefreshInset: 0
        )
        let largeRefreshing = AngelHaloPhysicsState.baselineTopInset(
            adjustedTopInset: 282,
            safeAreaTop: 282,
            isControlRefreshing: true,
            nonRefreshingExtraInset: 0,
            appliedRefreshInset: 60
        )
        let largeCollapsed = AngelHaloPhysicsState.baselineTopInset(
            adjustedTopInset: 166,
            safeAreaTop: 166,
            isControlRefreshing: true,
            nonRefreshingExtraInset: 0,
            appliedRefreshInset: 60
        )
        #expect(largeBefore == 222)
        #expect(largeRefreshing == 222)
        #expect(largeCollapsed == 106)

        // slotCenterOffsetFromTop: midpoint for [0, 60], C1 continuous rubber-band above 60, optional cap for Hero.
        #expect(AngelHaloPhysicsState.slotCenterOffsetFromTop(travel: 0) == 0)
        #expect(AngelHaloPhysicsState.slotCenterOffsetFromTop(travel: 30) == 15)
        #expect(AngelHaloPhysicsState.slotCenterOffsetFromTop(travel: 60) == 30)
        let justAbove = AngelHaloPhysicsState.slotCenterOffsetFromTop(travel: 60.01)
        #expect(abs((justAbove - 30.0) / 0.01 - 0.5) < 0.005)
        let capped = AngelHaloPhysicsState.slotCenterOffsetFromTop(travel: 220, maxOverpullOffset: 28)
        #expect(capped == 58)

        // retractGuard releases immediately on dragging, decelerating, or active upward swipe velocity.
        #expect(!AngelHaloPhysicsState.shouldReleaseRetractGuard(isDragging: false, isDecelerating: false, panVelocityY: 0, contentOffsetDeltaY: 0))
        // 全幅收藏列表的静止、收起和系统回弹帧均不能启动旧位回写与二次弹簧动画。
        for delta in [0.0, 0.5, 26, 60, -1] {
            #expect(AngelHaloPhysicsState.shouldReleaseRetractGuard(
                isDragging: false, isDecelerating: false, panVelocityY: 0,
                contentOffsetDeltaY: delta, usesNativeRetraction: true
            ))
        }
        #expect(AngelHaloPhysicsState.shouldReleaseRetractGuard(isDragging: true, isDecelerating: false, panVelocityY: 0, contentOffsetDeltaY: 0))
        #expect(AngelHaloPhysicsState.shouldReleaseRetractGuard(isDragging: false, isDecelerating: true, panVelocityY: 0, contentOffsetDeltaY: 0))
        #expect(AngelHaloPhysicsState.shouldReleaseRetractGuard(isDragging: false, isDecelerating: false, panVelocityY: -80, contentOffsetDeltaY: 0))
    }

    @Test("Loading scroll-up fade, pause/resume DisplayLink & gyro, overpull nudge, and silent completion when scrolled away")
    func loadingScrollLifecycleAndSilentCompletion() {
        var state = AngelHaloPhysicsState()
        _ = state.updatePull(distance: 84, isDragging: true, reduceMotion: false)
        state.beginRefreshing(reduceMotion: false)
        state.updateRefreshingExposure(exposedSlot: 60, isDragging: false, reduceMotion: false)

        // Advance past 1.5s to activate gyro.
        for _ in 0..<32 {
            state.advance(dt: 0.05, reduceMotion: false)
        }
        #expect(state.shouldEnableGyro(reduceMotion: false))
        #expect(state.slotVisibility() == 1.0)
        #expect(state.slotScale() == 1.0)
        #expect(state.needsActiveDisplayLink)

        // Over-pull downward during loading: boosts angular speed without resetting refreshElapsed.
        let elapsedBeforeNudge = state.refreshElapsed
        state.updateRefreshingExposure(exposedSlot: 88, isDragging: true, travelVelocity: 220, reduceMotion: false)
        #expect(state.overpullOmegaBoost > 0)
        #expect(state.refreshElapsed == elapsedBeforeNudge)

        // Scroll up to half-exposed (30pt): partial visibility & gentle shrink in (0.82, 1.0).
        state.updateRefreshingExposure(exposedSlot: 30, isDragging: true, travelVelocity: -120, reduceMotion: false)
        #expect(state.slotVisibility() > 0.2 && state.slotVisibility() < 0.8)
        #expect(state.slotScale() > 0.82 && state.slotScale() < 1.0)
        #expect(state.needsActiveDisplayLink)

        // Completely scrolled away (exposedSlot <= 4pt): pauses DisplayLink & gyro, preserves logical .refreshing!
        let savedAngle = state.spinAngle
        state.updateRefreshingExposure(exposedSlot: 3.0, isDragging: false, reduceMotion: false)
        #expect(state.phase == .refreshing)
        #expect(state.isScrolledAwayDuringRefresh)
        #expect(state.slotVisibility() == 0)
        #expect(!state.needsActiveDisplayLink)
        #expect(!state.shouldEnableGyro(reduceMotion: false))

        // Scroll back into view (> 4pt): seamlessly resumes without resetting spinAngle or phase.
        state.updateRefreshingExposure(exposedSlot: 45.0, isDragging: false, reduceMotion: false)
        #expect(state.phase == .refreshing)
        #expect(!state.isScrolledAwayDuringRefresh)
        #expect(state.needsActiveDisplayLink)
        #expect(state.shouldEnableGyro(reduceMotion: false))
        #expect(state.spinAngle == savedAngle)

        // Scroll away again (< 14pt) and finish refresh -> SILENT completion (no haptic, no spiral-star)!
        state.updateRefreshingExposure(exposedSlot: 6.0, isDragging: false, reduceMotion: false)
        let silentEvents = state.endRefreshing(outcome: .success, hasNewlyLiveRooms: true, reduceMotion: false)
        #expect(silentEvents.isEmpty)
        #expect(state.phase == .idle)
        #expect(state.overallAlpha(reduceMotion: false) == 0)
    }

    @Test("Seamless Spiral + Afterglow Ride-Up (0.80s / 0.48s) first-frame continuity and Warm Pearl Star geometry")
    func seamlessSpiralPearlCompletionContinuity() {
        #expect(AngelHaloPhysicsState.completionDurationSeconds == 0.80)
        #expect(AngelHaloPhysicsState.completionCollapseDelaySeconds == 0.48)
        #expect(AngelHaloRefreshPacing.defaultSuccessCollapseDelay == .milliseconds(480))

        var state = AngelHaloPhysicsState()
        _ = state.updatePull(distance: 84, isDragging: true, reduceMotion: false)
        state.beginRefreshing(reduceMotion: false)
        state.updateRefreshingExposure(exposedSlot: 60, isDragging: false, reduceMotion: false)
        for _ in 0..<15 {
            state.advance(dt: 0.04, reduceMotion: false)
        }
        let liveAngle = state.spinAngle
        let liveOmega = state.currentOmega
        let liveTail = state.currentTailArcSpan

        let events = state.endRefreshing(outcome: .success, hasNewlyLiveRooms: true, reduceMotion: false)
        #expect(events == [.complete])
        #expect(events[0].intensity == 0.40)
        #expect(state.phase == .completing)
        #expect(state.completionOutcome == .success)
        #expect(state.completionStartAngle == liveAngle)
        #expect(state.completionStartOmega == liveOmega)
        #expect(state.completionTailSnapshot == liveTail)
        #expect(state.completionStardustCount == 5)

        // Frame 0 (p = 0): spiral start point matches exact live 3D ellipse star position (zero pixel jump!).
        let startPt = AngelHaloCompletionSnapshot.spiralPoint(
            u: 0.0,
            startAngle: liveAngle,
            startOmega: liveOmega,
            startTiltDegrees: -7.0
        )
        let tiltRad = -7.0 * .pi / 180.0
        let expectedX = cos(liveAngle) * 24.0 * cos(tiltRad) - sin(liveAngle) * 8.2 * sin(tiltRad)
        let expectedY = cos(liveAngle) * 24.0 * sin(tiltRad) + sin(liveAngle) * 8.2 * cos(tiltRad)
        #expect(abs(startPt.x - expectedX) < 0.0001)
        #expect(abs(startPt.y - expectedY) < 0.0001)

        // Spiral reaches exact center (0, 0) at u = 1 (t = 0.32s).
        let centerPt = AngelHaloCompletionSnapshot.spiralPoint(
            u: 1.0,
            startAngle: liveAngle,
            startOmega: liveOmega,
            startTiltDegrees: -7.0
        )
        #expect(abs(centerPt.x) < 0.0001 && abs(centerPt.y) < 0.0001)

        // Full pearl star bloom around t = 0.40s (p = 0.50): peakRay ≈ 12.2pt, pinch >= 1.4, zero ripple.
        let bloom = AngelHaloCompletionSnapshot.evaluate(
            progress: 0.50,
            startBobY: 1.2,
            startTiltDegrees: -7.0,
            startTailArcSpan: liveTail,
            reduceMotion: false
        )
        #expect(bloom.starAlpha == 1.0)
        #expect(bloom.starRayLength >= 12.0 && bloom.starRayLength <= 13.0)
        #expect(bloom.starPinch >= 2.0)
        #expect(bloom.rippleAlpha == 0)

        // Afterglow ride-up window (0.48..0.80s): slotVisibility fades smoothly via smoothstep(4, 34, travel).
        state.updatePull(distance: 19, isDragging: false, reduceMotion: false)
        #expect(state.slotVisibility() > 0.4 && state.slotVisibility() < 0.6)
        state.updatePull(distance: 4, isDragging: false, reduceMotion: false)
        #expect(state.slotVisibility() == 0)

        // End of 0.80s timeline: everything vanishes cleanly to exact 0.
        let endSnap = AngelHaloCompletionSnapshot.evaluate(
            progress: 1.0,
            startBobY: 1.2,
            startTiltDegrees: -7.0,
            startTailArcSpan: liveTail,
            reduceMotion: false
        )
        #expect(endSnap.ringAlpha == 0)
        #expect(endSnap.spiralAlpha == 0)
        #expect(endSnap.starAlpha == 0)
        #expect(endSnap.rippleAlpha == 0)
    }

    @Test("Failure outcome emits zero success haptic, zero pearl star/stardust, and fades out over 0.34s")
    func failureOutcomeRestrainedFadeOut() {
        #expect(AngelHaloPhysicsState.failureDurationSeconds == 0.34)
        #expect(AngelHaloPhysicsState.failureCollapseDelaySeconds == 0.16)
        #expect(AngelHaloRefreshPacing.defaultFailureCollapseDelay == .milliseconds(160))

        var state = AngelHaloPhysicsState()
        _ = state.updatePull(distance: 84, isDragging: true, reduceMotion: false)
        state.beginRefreshing(reduceMotion: false)
        state.updateRefreshingExposure(exposedSlot: 60, isDragging: false, reduceMotion: false)
        for _ in 0..<8 {
            state.advance(dt: 0.04, reduceMotion: false)
        }

        let failEvents = state.endRefreshing(outcome: .failure, hasNewlyLiveRooms: true, reduceMotion: false)
        #expect(failEvents.isEmpty)
        #expect(state.phase == .completing)
        #expect(state.completionOutcome == .failure)
        #expect(!state.hasNewlyLiveRooms)
        #expect(state.completionStardustCount == 0)

        let midFail = state.failureSnapshot(reduceMotion: false)
        #expect(midFail.alpha > 0.9)

        // Advance through 0.34s -> settles cleanly back to idle with zero alpha.
        for _ in 0..<9 {
            state.advance(dt: 0.04, reduceMotion: false)
        }
        #expect(state.phase == .idle)
        #expect(state.overallAlpha(reduceMotion: false) == 0)
    }

    @Test("Reduce Motion disables 3D flip, shockwave, hover bob, and gyro while keeping breathing alpha")
    func reduceMotionDegradation() {
        var state = AngelHaloPhysicsState()
        _ = state.updatePull(distance: 25, isDragging: true, reduceMotion: true)
        #expect(state.pitchDegrees(reduceMotion: true) == 73.5)
        #expect(state.tiltDegrees(reduceMotion: true) == -7.0)

        _ = state.updatePull(distance: 82, isDragging: true, reduceMotion: true)
        #expect(state.shockwaveProgress == 0)
        state.beginSettling(travel: 82, verticalVelocity: -80, reduceMotion: true)
        // Reduce Motion skips settling rebound and directly enters refreshing.
        #expect(state.phase == .refreshing)

        for _ in 0..<40 {
            state.advance(dt: 0.05, reduceMotion: true)
        }
        #expect(!state.shouldEnableGyro(reduceMotion: true))
        #expect(state.hoverOffsetY(reduceMotion: true) == 0)
        let alpha = state.overallAlpha(reduceMotion: true)
        #expect(alpha >= 0.68 && alpha <= 1.0)
    }

    @Test("Palette resolves Sacred Gold Coral default, Appearance 2.0 custom accent, light-mode contrast, and newly-live emerald")
    func paletteResolution() {
        let defaultDark = AngelHaloPalette.resolve(themeAccent: nil, isDarkMode: true, hasNewlyLiveRooms: false)
        #expect(defaultDark.core == AngelHaloPalette.sacredWarmWhite)
        #expect(defaultDark.mid == AngelHaloPalette.sacredChampagneGold)
        #expect(defaultDark.outer == AngelHaloPalette.sacredCoralGlow)
        #expect(!defaultDark.usesDualToneCompletion)

        let defaultLight = AngelHaloPalette.resolve(themeAccent: nil, isDarkMode: false, hasNewlyLiveRooms: false)
        #expect(defaultLight.glowOpacity < defaultDark.glowOpacity)
        #expect(defaultLight.contrastShadowOpacity > defaultDark.contrastShadowOpacity)
        #expect(defaultLight.mid.relativeLuminance < defaultDark.mid.relativeLuminance)

        let oceanAccent = AngelHaloColorRGBA(rgb: 0x28546B)
        let customDark = AngelHaloPalette.resolve(themeAccent: oceanAccent, isDarkMode: true, hasNewlyLiveRooms: false)
        #expect(customDark.outer == oceanAccent)
        #expect(customDark.core.relativeLuminance > oceanAccent.relativeLuminance)

        let newlyLiveDark = AngelHaloPalette.resolve(themeAccent: nil, isDarkMode: true, hasNewlyLiveRooms: true)
        #expect(newlyLiveDark.usesDualToneCompletion)
        #expect(newlyLiveDark.sparkleSecondary == AngelHaloPalette.newlyLiveEmerald)
    }

    @Test("DragCoordinator isolates per scrollViewID and RefreshPacing honors success/failure delays and silent shortcut")
    @MainActor
    func dragCoordinatorIsolationAndRefreshPacing() async {
        final class DummyScroll {}
        let verticalScroll = DummyScroll()
        let bannerScroll = DummyScroll()
        let verticalID = ObjectIdentifier(verticalScroll)
        let bannerID = ObjectIdentifier(bannerScroll)
        let coordinator = AngelHaloDragCoordinator.shared
        defer {
            coordinator.unregister(scrollViewID: verticalID)
            coordinator.unregister(scrollViewID: bannerID)
        }

        // Horizontal banner dragging MUST NOT pollute vertical scrollView drag state.
        coordinator.beginDrag(for: bannerID)
        #expect(coordinator.isDragging(for: bannerID))
        #expect(!coordinator.isDragging(for: verticalID))

        // Advance virtual time only when the operation runs or pacing requests a wait.
        func checkPacing(
            _ outcome: AngelHaloRefreshOutcome, operationDuration: Duration = .zero,
            expectedHover: Duration, expectedCollapse: Duration
        ) async {
            let start = ContinuousClock.now
            var now = start
            var waits: [Duration] = []
            var completions: [AngelHaloRefreshOutcome] = []
            await AngelHaloRefreshPacing.run(
                scrollViewIDProvider: { verticalID },
                minimumHoverDuration: .milliseconds(90),
                successCollapseDelay: .milliseconds(70),
                failureCollapseDelay: .milliseconds(30),
                now: { now },
                sleep: { step in
                    waits.append(step)
                    now += step
                },
                onWillComplete: { result in
                    completions.append(result)
                    #expect(start.duration(to: now) == operationDuration + expectedHover)
                },
                operation: {
                    now += operationDuration
                    return outcome
                }
            )
            #expect(completions == [outcome])
            #expect(waits.reduce(.zero, +) == expectedHover + expectedCollapse)
            if expectedHover == .zero && expectedCollapse == .zero {
                #expect(waits.isEmpty)
            }
        }

        coordinator.updateExposure(for: verticalID, exposedSlot: 60, isActiveOnScreen: true)
        await checkPacing(.success, expectedHover: .milliseconds(90), expectedCollapse: .milliseconds(70))
        await checkPacing(.failure, operationDuration: .milliseconds(30),
                          expectedHover: .milliseconds(60), expectedCollapse: .milliseconds(30))
        await checkPacing(.success, operationDuration: .milliseconds(120),
                          expectedHover: .zero, expectedCollapse: .milliseconds(70))

        coordinator.updateExposure(for: verticalID, exposedSlot: 4, isActiveOnScreen: true)
        await checkPacing(.success, expectedHover: .zero, expectedCollapse: .zero)
        coordinator.updateExposure(for: verticalID, exposedSlot: 60, isActiveOnScreen: false)
        await checkPacing(.failure, expectedHover: .zero, expectedCollapse: .zero)
    }
}
