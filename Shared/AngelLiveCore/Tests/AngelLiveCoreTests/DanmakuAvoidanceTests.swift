import Foundation
import Observation
import Testing
@testable import AngelLiveCore

@Suite("Danmaku avoidance")
@MainActor
struct DanmakuAvoidanceTests {
    @Test("preferences are opt-in, persisted as integers, and ignore unknown values")
    func preference() throws {
        let suiteName = "DanmakuAvoidanceTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = DanmuSettingModel(avoidanceDefaults: defaults)
        let key = DanmuSettingModel.globalDanmuAvoidanceMode
        #expect(settings.avoidanceMode == .off)
        settings.avoidanceMode = .centerClearance
        #expect(defaults.object(forKey: key) as? Int == 1)
        settings.avoidanceMode = .personPriority
        #expect(DanmuSettingModel(avoidanceDefaults: defaults).avoidanceMode == .personPriority)
        defaults.set(99, forKey: key)
        #expect(settings.avoidanceMode == .off)
        defaults.set("unknown", forKey: key)
        #expect(settings.avoidanceMode == .off)
    }

    @Test("a settings window invalidates the observing player's selection immediately")
    func sharedPreferenceObservation() async throws {
        let suiteName = "DanmakuAvoidanceTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let changes = ObservationRegistrar()
        let settings = DanmuSettingModel(avoidanceDefaults: defaults, avoidanceChanges: changes)
        let player = DanmuSettingModel(avoidanceDefaults: defaults, avoidanceChanges: changes)
        await confirmation(expectedCount: 1) { changed in
            let initial = withObservationTracking { player.avoidanceMode } onChange: { changed() }
            #expect(initial == .off)
            settings.avoidanceMode = .personPriority
            #expect(player.avoidanceMode == .personPriority)
        }
    }

    @Test("video geometry uses the display mode and centers bars or crops")
    func displayGeometry() {
        let landscape = CGSize(width: 1600, height: 900)
        let portrait = CGSize(width: 900, height: 1600)
        let baseline = CGSize(width: 160, height: 90)
        let standard = CGSize(width: 40, height: 30)

        #expect(DanmakuVideoGeometry.displayedVideoRect(videoSize: baseline, in: landscape, mode: .fit)
                == CGRect(origin: .zero, size: landscape))
        #expect(DanmakuVideoGeometry.displayedVideoRect(videoSize: portrait, in: landscape, mode: .fit)
                == CGRect(x: 546.875, y: 0, width: 506.25, height: 900))
        let portraitRect = DanmakuVideoGeometry.displayedVideoRect(videoSize: portrait, in: landscape, mode: .fit)
        #expect(approximatelyEqual(DanmakuVideoGeometry.centerClearanceRect(in: portraitRect),
                                   CGRect(x: 622.8125, y: 198, width: 354.375, height: 486)))
        #expect(DanmakuVideoGeometry.displayedVideoRect(videoSize: landscape, in: portrait, mode: .fit)
                == CGRect(x: 0, y: 546.875, width: 900, height: 506.25))
        #expect(DanmakuVideoGeometry.displayedVideoRect(videoSize: standard, in: landscape, mode: .fit)
                == CGRect(x: 200, y: 0, width: 1200, height: 900))
        #expect(DanmakuVideoGeometry.displayedVideoRect(videoSize: standard, in: landscape, mode: .fill)
                == CGRect(x: 0, y: -150, width: 1600, height: 1200))
        #expect(approximatelyEqual(
            DanmakuVideoGeometry.displayedVideoRect(videoSize: standard, in: portrait, mode: .fill),
            CGRect(x: -616.666666667, y: 0, width: 2133.333333333, height: 1600)
        ))
        #expect(DanmakuVideoGeometry.displayedVideoRect(videoSize: portrait, in: landscape, mode: .stretch)
                == CGRect(origin: .zero, size: landscape))
        #expect(DanmakuVideoGeometry.displayedVideoRect(videoSize: .zero, in: landscape, mode: .fit)
                == CGRect(origin: .zero, size: landscape))
    }

    @Test("Vision boxes flip to top-left coordinates before overlay clipping")
    func localGeometry() {
        let video = CGRect(x: -20, y: 50, width: 200, height: 100)
        let box = CGRect(x: 0.125, y: 0.5, width: 0.5, height: 0.25)
        let mapped = DanmakuVideoGeometry.mapVisionNormalizedRect(box, into: video)
        #expect(mapped == CGRect(x: 5, y: 75, width: 100, height: 25))
        #expect(approximatelyEqual(DanmakuVideoGeometry.mapVisionNormalizedRect(CGRect(x: 0, y: 0, width: 1, height: 0.1), into: video),
                                   CGRect(x: -20, y: 140, width: 200, height: 10)))
        #expect(approximatelyEqual(DanmakuVideoGeometry.mapVisionNormalizedRect(CGRect(x: 0, y: 0.9, width: 1, height: 0.1), into: video),
                                   CGRect(x: -20, y: 50, width: 200, height: 10)))
        #expect(approximatelyEqual(DanmakuVideoGeometry.centerClearanceRect(in: video),
                                   CGRect(x: 10, y: 72, width: 140, height: 54)))
        let zones = [DanmakuProtectedZone(rect: mapped, weight: 0.8),
                     DanmakuProtectedZone(rect: CGRect(x: 0, y: 0, width: 10, height: 10))]
        let converted = DanmakuVideoGeometry.convertVideoZones(
            zones, danmakuRectInPlayer: CGRect(x: 12, y: 80, width: 160, height: 15)
        )
        #expect(converted == [DanmakuProtectedZone(rect: CGRect(x: 0, y: 0, width: 93, height: 15), weight: 0.8)])
    }

    @Test("invalid inputs produce no zones and partially visible boxes stay inside the video")
    func degenerateGeometry() {
        let size = CGSize(width: 160, height: 90)
        let video = CGRect(origin: .zero, size: size)
        for extent in [0, -1, CGFloat.nan, .infinity] {
            let invalid = CGSize(width: extent, height: 90)
            #expect(DanmakuVideoGeometry.displayedVideoRect(videoSize: size, in: invalid, mode: .fit) == .zero)
            #expect(DanmakuVideoGeometry.displayedVideoRect(videoSize: invalid, in: size, mode: .fill) == video)
            let box = CGRect(origin: .zero, size: invalid)
            #expect(DanmakuVideoGeometry.mapVisionNormalizedRect(box, into: video).isEmpty)
            #expect(DanmakuVideoGeometry.convertVideoZones([.init(rect: box)], danmakuRectInPlayer: video).isEmpty)
        }
        let sliver = CGSize(width: 1, height: 10_000)
        let fit = DanmakuVideoGeometry.displayedVideoRect(videoSize: sliver, in: size, mode: .fit)
        #expect(fit.width > 0 && fit.width < 1 && fit.midX == video.midX)
        let clipped = DanmakuVideoGeometry.mapVisionNormalizedRect(
            CGRect(x: -0.25, y: 0.5, width: 0.5, height: 0.75), into: video
        )
        #expect(clipped == CGRect(x: 0, y: 0, width: 40, height: 45))
    }

    @Test("center clearance keeps both outer lanes available without collisions")
    func centerClearance() {
        let view = makeView(height: 200)
        let first = makeModel()
        #expect(view.protectedZones.isEmpty)
        view.shoot(danmaku: first)
        #expect(first.track == 0)

        let center = DanmakuVideoGeometry.centerClearanceRect(in: view.bounds)
        view.protectedZones = [.init(rect: center)]
        let second = makeModel()
        view.shoot(danmaku: second)
        #expect(second.track == 4)
    }

    @Test("each danmaku style avoids a person in its preferred lane")
    func personZone() {
        let view = makeView(height: 200)
        view.protectedZones = [.init(rect: CGRect(x: 180, y: 0, width: 240, height: 40))]
        let floating = makeModel()
        let top = makeModel(type: .top)
        view.shoot(danmaku: floating)
        view.shoot(danmaku: top)
        #expect(floating.track == 1)
        #expect(top.track == 1)

        view.protectedZones = [.init(rect: CGRect(x: 180, y: 160, width: 240, height: 40))]
        let bottom = makeModel(type: .bottom)
        view.shoot(danmaku: bottom)
        #expect(bottom.track == 1)
    }

    @Test("avoidance still checks for collisions when overlap is enabled")
    func collisionsDuringAvoidance() {
        let view = makeView(height: 80)
        let observer = TrackObserver()
        view.delegate = observer
        view.isOverlap = true
        let first = makeModel()
        view.shoot(danmaku: first)

        view.protectedZones = [.init(rect: CGRect(x: 0, y: 40, width: 600, height: 40))]
        let safe = makeModel()
        view.shoot(danmaku: safe)
        #expect(safe.track == 1) // The clear lane already has a colliding launch.
        let forced = makeModel()
        #expect(view.canShoot(danmaku: forced))
        view.shoot(danmaku: forced)
        #expect(forced.track == 0) // Every lane now collides; only lane zero avoids the zone.
        #expect(observer.denied == 0)
        #expect(view.subviews.count == 3)
    }

    @Test("Reassigning the same speed preserves playing and stopped state")
    func unchangedSpeedDoesNotInterruptPlayback() {
        let view = makeView(height: 80)
        view.shoot(danmaku: makeModel())
        let speed = view.playingSpeed
        view.playingSpeed = speed
        #expect(view.status == .play)
        #expect(view.subviews.count == 1)

        view.stop()
        view.playingSpeed = speed
        #expect(view.status == .stop)
        #expect(view.subviews.isEmpty)
    }

    @Test("Resizing protected lanes respects both insets and leaves in-flight cells on their original baseline")
    func resizesWithAsymmetricPadding() throws {
        let view = makeView(height: 240)
        view.protectedZones = [.init(rect: CGRect(x: 0, y: 80, width: 600, height: 30))]
        view.shoot(danmaku: makeModel(type: .top))
        let original = try #require(view.subviews.first as? DanmakuCell)
        let oldFrame = original.frame
        let animations = original.danmakuLayer?.animationKeys()
        view.paddingTop = 50
        view.paddingBottom = 10
        view.trackHeight = 30
        view.displayArea = 0.75
        view.frame.size.height = 300
        view.recalculateTracks()
        #expect(original.frame == oldFrame)
        #expect(original.danmakuLayer?.animationKeys() == animations)
        view.isOverlap = true
        let next = makeModel(type: .top)
        view.shoot(danmaku: next)
        #expect(next.track != 0) // Lane zero still holds a cell above the new top inset.
        view.clean()
        view.protectedZones = [.init(rect: CGRect(x: 0, y: 120, width: 600, height: 30))]
        view.shoot(danmaku: makeModel(type: .top))
        let top = try #require(view.subviews.last)
        #expect(top.frame.midY == 72.5)
        view.shoot(danmaku: makeModel(type: .bottom))
        let bottom = try #require(view.subviews.last)
        #expect(bottom.frame.midY == 267.5)
    }

    @Test("Synchronized insertions also prefer an unobstructed lane")
    func syncAvoidsProtectedLane() {
        let view = makeView(height: 160)
        view.pause()
        view.protectedZones = [.init(rect: CGRect(x: 0, y: 0, width: 600, height: 40))]
        let model = makeModel(type: .top)
        view.sync(danmaku: model, at: 0.25)
        #expect(model.track == 1)
        #expect(view.status == .pause)
    }

    @Test("a close-up uses every safe lane and denies a collision when overlap is off")
    func closeUp() throws {
        let view = makeView(height: 240)
        let observer = TrackObserver()
        view.delegate = observer
        let first = makeModel()
        view.shoot(danmaku: first)
        let cell = try #require(view.subviews.first)
        let initialFrame = cell.frame
        let initialAnimations = (cell as? DanmakuCell)?.danmakuLayer?.animationKeys()

        // All tracks intersect, and the bottom track intersects least.
        view.protectedZones = [.init(rect: CGRect(x: 0, y: 0, width: 600, height: 219))]
        let leastObstructed = makeModel()
        view.shoot(danmaku: leastObstructed)
        #expect(leastObstructed.track == 5)
        #expect(cell.frame == initialFrame)
        #expect((cell as? DanmakuCell)?.danmakuLayer?.animationKeys() == initialAnimations)
        #expect(first.track == 0)

        view.protectedZones = [.init(rect: view.bounds)]
        view.shoot(danmaku: makeModel())
        view.shoot(danmaku: makeModel())
        #expect(view.subviews.count == 4)
        let fifth = makeModel()
        let sixth = makeModel()
        view.shoot(danmaku: fifth)
        view.shoot(danmaku: sixth)
        #expect(fifth.track == 3)
        #expect(sixth.track == 4)
        let seventh = makeModel()
        #expect(!view.canShoot(danmaku: seventh))
        view.shoot(danmaku: seventh)
        #expect(observer.denied == 1)
        #expect(view.subviews.count == 6)
    }

    private func makeView(height: CGFloat) -> DanmakuView {
        let view = DanmakuView(frame: CGRect(x: 0, y: 0, width: 600, height: height))
        view.trackHeight = 40
        view.play()
        return view
    }

    private func makeModel(type: DanmakuCellType = .floating) -> DanmakuTextCellModel {
        let model = DanmakuTextCellModel(str: "comment", strFont: .systemFont(ofSize: 16))
        model.identifier = UUID().uuidString
        model.displayTime = 10
        model.type = type
        return model
    }
}

@MainActor
private final class TrackObserver: @preconcurrency DanmakuViewDelegate {
    var denied = 0

    func danmakuView(_ danmakuView: DanmakuView, noSpaceShoot danmaku: DanmakuCellModel) {
        denied += 1
    }
}

private func approximatelyEqual(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
    zip([lhs.minX, lhs.minY, lhs.width, lhs.height],
        [rhs.minX, rhs.minY, rhs.width, rhs.height]).allSatisfy { abs($0.0 - $0.1) < 0.000001 }
}
