import Observation
import Testing
@testable import AngelLiveDependencies

@Suite("Playback display clock")
@MainActor
struct PlaybackDisplayClockTests {
    @Test("Samples within a displayed second do not notify observers")
    func quantizationAndObservation() async {
        let clock = PlaybackDisplayClock()
        clock.update(elapsed: 10.1, duration: 90.8)
        #expect(clock.elapsed == 10)
        #expect(clock.duration == 90)
        #expect(clock.hasDuration)
        await confirmation { changed in
            withObservationTracking { _ = clock.elapsed } onChange: { changed() }
            clock.update(elapsed: 11.0, duration: 90.2)
        }
        #expect(clock.elapsed == 11)
        await confirmation(expectedCount: 0) { changed in
            withObservationTracking { _ = (clock.elapsed, clock.duration, clock.hasDuration) } onChange: { changed() }
            clock.update(elapsed: 11.9, duration: 90.2)
        }
    }

    @Test("Invalid values and bounds yield a stable display")
    func invalidValuesAndBounds() {
        let clock = PlaybackDisplayClock()
        clock.update(elapsed: 110, duration: 90.9)
        #expect(clock.elapsed == 90)
        clock.update(elapsed: -.infinity, duration: .nan)
        #expect(clock.elapsed == 0)
        #expect(clock.duration == 0)
        #expect(!clock.hasDuration)
        clock.update(elapsed: 14.8, duration: 0)
        #expect(clock.elapsed == 14)
        #expect(!clock.hasDuration)
        clock.reset()
        #expect(clock.elapsed == 0 && clock.duration == 0 && !clock.hasDuration)
    }

    @Test("Periodic samples cannot invalidate an active preview")
    func previewIsIndependentOfClockTicks() async {
        let clock = PlaybackDisplayClock()
        clock.update(elapsed: 10, duration: 90)
        let transaction = PlaybackScrubTransaction(clock: clock)
        transaction.beginScrub(at: 20.25)
        #expect(transaction.isScrubbing)
        #expect(transaction.displayTime == 20.25)
        clock.update(elapsed: 11, duration: 90)
        transaction.beginScrub(at: 40)
        #expect(transaction.displayTime == 20.25)
        transaction.updateScrub(to: 30.75)
        #expect(transaction.displayTime == 30.75)
        transaction.cancelScrub()
        #expect(!transaction.isScrubbing)
        #expect(transaction.previewTime == nil)
        #expect(transaction.displayTime == 11)
        transaction.beginScrub(at: 20.25)
        await confirmation(expectedCount: 0) { changed in
            withObservationTracking { _ = transaction.displayTime } onChange: { changed() }
            clock.update(elapsed: 12, duration: 90)
        }
    }

    @Test("Commit promotes the exact target and later ticks remain authoritative")
    func commitAndCancel() {
        let clock = PlaybackDisplayClock()
        clock.update(elapsed: 10, duration: 90)
        let transaction = PlaybackScrubTransaction(clock: clock)
        transaction.updateScrub(to: 50)
        #expect(transaction.displayTime == 10)
        transaction.beginScrub(at: 30.75)
        clock.update(elapsed: 12, duration: 90)
        #expect(transaction.commitScrub() == 30.75)
        #expect(!transaction.isScrubbing)
        #expect(transaction.displayTime == 30)
        #expect(transaction.commitScrub() == 30)
        clock.update(elapsed: 31.2, duration: 90)
        #expect(transaction.displayTime == 31)
        transaction.beginScrub(at: 100)
        #expect(transaction.displayTime == 90)
        transaction.updateScrub(to: .nan)
        #expect(transaction.displayTime == 90)
        transaction.cancelScrub()
        #expect(transaction.displayTime == 31)
    }

    @Test("Preview changes do not invalidate scrub state")
    func scrubStateObservation() async {
        let clock = PlaybackDisplayClock()
        clock.update(elapsed: 10, duration: 90.75)
        let transaction = PlaybackScrubTransaction(clock: clock)
        transaction.beginScrub(at: 20)
        await confirmation(expectedCount: 0) { changed in
            withObservationTracking { _ = transaction.isScrubbing } onChange: { changed() }
            transaction.updateScrub(to: 100)
            #expect(transaction.displayTime == 90.75)
            clock.update(elapsed: 11, duration: 90.75)
        }
    }
}
