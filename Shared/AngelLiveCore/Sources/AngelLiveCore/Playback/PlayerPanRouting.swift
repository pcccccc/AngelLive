import Foundation

/// One snapshot per touch. Moving into another control or reversing a drag never changes its owner.
public struct PlayerPanRouting: Sendable {
    public enum Mode: Sendable {
        case standard
        case shortDrama(ready: Bool, seekable: Bool, duration: TimeInterval)
    }

    public enum Direction: Sendable {
        case back, forward, vertical, seek, ignored
    }

    public enum Exclusion: Sendable {
        case top, bottom, row, control

        public func contains(_ point: CGPoint, frame: CGRect) -> Bool {
            switch self {
            case .top: point.y <= frame.maxY
            // Include the entire dock and 24 pt above the 44 pt progress hit area.
            case .bottom: point.y >= frame.minY - 24
            case .row: point.y >= frame.minY && point.y <= frame.maxY
            case .control: frame.contains(point)
            }
        }
    }

    private let mode: Mode
    private let atBackEdge: Bool
    private let rightToLeft: Bool
    private var direction: Direction?

    public var waitsForIntent: Bool {
        if case .shortDrama = mode { return true }
        return false
    }

    public init?(
        start: CGPoint, viewport: CGRect, rightToLeft: Bool, enabled: Bool, mode: Mode,
        exclusions: [(Exclusion, CGRect)]
    ) {
        guard enabled, viewport.contains(start),
              !exclusions.contains(where: { $0.0.contains(start, frame: $0.1) }) else { return nil }
        if case .shortDrama = mode {
            // Do not expose a full-page back gesture before both chrome anchors are laid out.
            guard exclusions.contains(where: { $0.0 == .top && !$0.1.isEmpty }),
                  exclusions.contains(where: { $0.0 == .bottom && !$0.1.isEmpty }) else { return nil }
        }
        self.mode = mode
        self.rightToLeft = rightToLeft
        atBackEdge = (rightToLeft ? viewport.maxX - start.x : start.x - viewport.minX) <= 26
    }

    /// nil waits for intent. An ignored drag cannot become a different action later.
    public mutating func lock(_ travel: CGPoint) -> Direction? {
        if let direction { return direction }
        let x = abs(travel.x), y = abs(travel.y)
        let towardBack = rightToLeft ? travel.x < 0 : travel.x > 0
        switch mode {
        case .standard:
            if x > y * 1.25 { direction = towardBack ? .back : .forward }
            else if y > x * 1.25 { direction = .vertical }
        case let .shortDrama(ready, seekable, duration):
            if y >= x, hypot(x, y) >= 10 {
                direction = ready ? .vertical : .ignored
            } else if x >= 10, x > y * 1.2 {
                if atBackEdge {
                    direction = towardBack ? .back : .ignored
                } else {
                    direction = ready && seekable && duration.isFinite && duration > 0 ? .seek : .ignored
                }
            }
        }
        return direction
    }
}

/// The display clock owns the preview. This value owns the input, its origin and a single release.
public struct ShortDramaScrub: Sendable {
    public enum Source: Sendable, Equatable {
        case track
        case picture(width: CGFloat)
    }

    public let id = UUID()
    public let playbackID: UUID
    public let resume: Bool
    public let source: Source
    public private(set) var isTracking = true
    private let origin: TimeInterval

    public init(playbackID: UUID, resume: Bool, source: Source, origin: TimeInterval) {
        self.playbackID = playbackID
        self.resume = resume
        self.source = source
        self.origin = origin
    }

    public static func trackTime(at x: CGFloat, rail: CGRect, range: ClosedRange<Double>) -> TimeInterval {
        guard rail.width > 0 else { return range.lowerBound }
        let fraction = min(max((x - rail.minX) / rail.width, 0), 1)
        return range.lowerBound + Double(fraction) * (range.upperBound - range.lowerBound)
    }

    public func target(_ input: Double, duration: TimeInterval) -> TimeInterval? {
        guard isTracking, input.isFinite, duration.isFinite, duration > 0 else { return nil }
        let position: Double
        switch source {
        case .track:
            position = input
        case let .picture(width):
            guard width.isFinite, width > 0, origin.isFinite else { return nil }
            // Match the on-demand player's 6 pt/s on phones, limiting a full swipe on wider screens.
            let span = min(duration, min(90, max(60, Double(width) / 6)))
            position = origin + input / Double(width) * span
        }
        return min(max(0, position), duration)
    }

    public mutating func finish(at input: Double?, duration: TimeInterval) -> TimeInterval? {
        defer { isTracking = false }
        return input.flatMap { target($0, duration: duration) }
    }
}
