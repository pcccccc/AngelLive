import Foundation

/// All times are positions on the playing item's media clock, in seconds.
public struct LiveSubtitleCue: Equatable, Sendable {
    public let segmentID: String
    public let revision: UInt
    public let start: TimeInterval
    public let end: TimeInterval
    public let original: String
    public let isFinal: Bool
}

/// A new epoch invalidates even a repeated segment at the same media position.
/// Only the near future is retained. Rendering never delays playback.
public struct LiveSubtitleTimeline: Sendable {
    public private(set) var epoch = UUID()
    public private(set) var cue: LiveSubtitleCue?
    private var upcoming: [LiveSubtitleCue] = []
    private var revision: UInt = 0

    public init() {}

    public mutating func reset() {
        self = Self()
    }

    public mutating func submit(
        _ text: String, start: TimeInterval, end: TimeInterval, isFinal: Bool,
        epoch: UUID, playhead: TimeInterval
    ) {
        let original = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard epoch == self.epoch, !original.isEmpty, start.isFinite, end.isFinite,
              end >= start, playhead.isFinite, end + 4.5 >= playhead,
              start >= (cue?.start ?? -.infinity) else { return }
        let index = upcoming.firstIndex { $0.start == start }
        let previous = index.map { upcoming[$0] } ?? (cue?.start == start ? cue : nil)
        guard previous?.isFinal != true else { return }
        revision &+= 1
        let next = LiveSubtitleCue(
            segmentID: "\(epoch):\(start)", revision: revision, start: start, end: end,
            original: original, isFinal: isFinal
        )
        if let index { upcoming.remove(at: index) }
        upcoming.insert(next, at: upcoming.firstIndex { $0.start > start } ?? upcoming.endIndex)
        if upcoming.count > 16 { upcoming.removeLast() }
        advance(to: playhead)
    }

    public mutating func advance(to playhead: TimeInterval) {
        guard playhead.isFinite else { return }
        while let candidate = upcoming.first, candidate.start <= playhead {
            cue = upcoming.removeFirst()
        }
        if let cue, playhead > cue.end + 4.5 { self.cue = nil }
    }
}
