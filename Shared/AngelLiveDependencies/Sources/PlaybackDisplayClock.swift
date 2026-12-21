import Foundation
import Observation

/// Keep the reference at the player surface and read the seconds only in timeline leaves.
@MainActor
@Observable
public final class PlaybackDisplayClock {
    public private(set) var elapsed: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public private(set) var hasDuration = false

    // A seek can target the fractional last second, even when the label hasn't changed.
    @ObservationIgnored private var exactDuration: TimeInterval = 0

    public init() {}

    public func update(elapsed: TimeInterval, duration: TimeInterval) {
        exactDuration = duration.isFinite ? max(0, duration) : 0
        let seconds = exactDuration.rounded(.down)
        if self.duration != seconds { self.duration = seconds }
        let available = exactDuration > 0
        if hasDuration != available { hasDuration = available }
        show(elapsed.isFinite ? elapsed : 0)
    }

    public func reset() {
        update(elapsed: 0, duration: 0)
    }

    fileprivate func bounded(_ time: TimeInterval) -> TimeInterval {
        let position = max(0, time)
        return exactDuration > 0 ? min(position, exactDuration) : position
    }

    fileprivate func show(_ time: TimeInterval) {
        let seconds = bounded(time).rounded(.down)
        if elapsed != seconds { elapsed = seconds }
    }
}

/// A drag owns its preview while the clock keeps sampling the actual player.
@MainActor
@Observable
public final class PlaybackScrubTransaction {
    public let clock: PlaybackDisplayClock
    public private(set) var previewTime: TimeInterval?
    // Controls that only show/hide during a drag needn't observe every change in position.
    public private(set) var isScrubbing = false

    public init(clock: PlaybackDisplayClock = PlaybackDisplayClock()) {
        self.clock = clock
    }

    public var displayTime: TimeInterval {
        previewTime ?? clock.elapsed
    }

    public func beginScrub(at time: TimeInterval) {
        guard !isScrubbing, time.isFinite else { return }
        previewTime = clock.bounded(time)
        isScrubbing = true
    }

    public func updateScrub(to time: TimeInterval) {
        guard isScrubbing, time.isFinite else { return }
        let target = clock.bounded(time)
        if previewTime != target { previewTime = target }
    }

    /// Pass the full-precision result to the player. A changed seek window may have shrunk.
    public func commitScrub() -> TimeInterval {
        guard let previewTime else { return clock.elapsed }
        let target = clock.bounded(previewTime)
        clock.show(target)
        cancelScrub()
        return target
    }

    public func cancelScrub() {
        guard isScrubbing else { return }
        previewTime = nil
        isScrubbing = false
    }
}
