#if canImport(KSPlayer)
import AngelLiveDependencies
import Foundation
import Observation

/// The player owns this reference. Only the time labels and tracks observe the clock.
@MainActor
@Observable
final class FullUIOnDemandTimeline {
    let scrub = PlaybackScrubTransaction()
    let preview = SeekPreviewModel()
    var clock: PlaybackDisplayClock { scrub.clock }

    // The shared clock publishes whole seconds. Track geometry, markers and EOF
    // confirmation need the original upper bound, including a fractional last second.
    private(set) var seekDuration: TimeInterval = 0

    func update(elapsed: TimeInterval, duration: TimeInterval) {
        clock.update(elapsed: elapsed, duration: duration)
        let bound = clock.hasDuration ? duration : 0
        if seekDuration != bound { seekDuration = bound }
    }

    func reset() {
        scrub.cancelScrub()
        clock.reset()
        preview.cancel()
        seekDuration = 0
    }
}
#endif
