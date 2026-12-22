#if canImport(KSPlayer)
import Observation
import Testing
@testable import AngelLiveDependencies

@Suite("Room seek timeline observations")
@MainActor
struct KSRoomSeekTimelineTests {
    @Test("Identical and equivalently clamped samples do not invalidate the timeline")
    func unchangedSamples() async {
        let timeline = KSRoomSeekTimeline()
        timeline.applySample(duration: 90, elapsed: 90, seekable: true)
        #expect(timeline.duration == 90)
        #expect(timeline.elapsed == 90)
        #expect(timeline.canSeek)
        await confirmation(expectedCount: 0) { changed in
            _ = withObservationTracking {
                (timeline.duration, timeline.elapsed, timeline.canSeek)
            } onChange: { changed() }
            for elapsed in [90.0, 90, 91, 100] {
                timeline.applySample(duration: 90, elapsed: elapsed, seekable: true)
            }
        }
    }

    @Test("A time change invalidates only elapsed")
    func elapsedChange() async {
        let timeline = KSRoomSeekTimeline()
        timeline.applySample(duration: 60, elapsed: 10, seekable: true)
        await confirmation { elapsedChanged in
            _ = withObservationTracking { timeline.elapsed } onChange: { elapsedChanged() }
            await confirmation(expectedCount: 0) { otherChanged in
                _ = withObservationTracking { (timeline.duration, timeline.canSeek) } onChange: { otherChanged() }
                timeline.applySample(duration: 60, elapsed: 10.25, seekable: true)
            }
        }
        #expect(timeline.elapsed == 10.25)
    }

    @Test("Losing the player disables seeking only once and preserves the last time")
    func missingPlayer() async {
        let timeline = KSRoomSeekTimeline()
        timeline.applySample(duration: 60, elapsed: 10.25, seekable: true)
        await confirmation { seekabilityChanged in
            _ = withObservationTracking { timeline.canSeek } onChange: { seekabilityChanged() }
            timeline.sample(nil)
        }
        #expect(!timeline.canSeek)
        await confirmation(expectedCount: 0) { changed in
            _ = withObservationTracking {
                (timeline.duration, timeline.elapsed, timeline.canSeek)
            } onChange: { changed() }
            timeline.sample(nil)
        }
        #expect(timeline.duration == 60)
        #expect(timeline.elapsed == 10.25)
    }
}
#endif
