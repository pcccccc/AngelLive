import Foundation
import Network

public struct PreviewDemandLease: Sendable, Equatable {
    public let id: UUID
    public let identity: PreviewIdentity
    public var visibleFraction: Double
    public var focused: Bool
    public var hovering: Bool
    public var windowActive: Bool
    public var scrolling: Bool
    public var programme: DateInterval?

    public init(id: UUID = UUID(), identity: PreviewIdentity, visibleFraction: Double, focused: Bool = false,
                hovering: Bool = false, windowActive: Bool = true, scrolling: Bool = false, programme: DateInterval? = nil) {
        self.id = id
        self.identity = identity
        self.visibleFraction = visibleFraction
        self.focused = focused
        self.hovering = hovering
        self.windowActive = windowActive
        self.scrolling = scrolling
        self.programme = programme
    }

    var priority: Int { focused ? 2 : hovering ? 1 : 0 }
    func delay(tv: Bool) -> Duration? {
        guard windowActive, !scrolling, visibleFraction > 0 else { return nil }
        if tv { return focused ? .milliseconds(800) : nil }
        if priority > 0 { return .milliseconds(450) }
        return visibleFraction >= 0.6 ? .milliseconds(600) : nil
    }
}

public struct PreviewNetwork: Sendable, Equatable {
    public enum Interface: Sendable { case unknown, wifi, wired, cellular }
    public let interface: Interface
    public let expensive: Bool
    public let constrained: Bool

    public init(_ interface: Interface, expensive: Bool = false, constrained: Bool = false) {
        self.interface = interface
        self.expensive = expensive
        self.constrained = constrained
    }

    public init(_ path: NWPath) {
        var interface = Interface.unknown
        if path.status == .satisfied {
            if path.usesInterfaceType(.cellular) { interface = .cellular }
            else if path.usesInterfaceType(.wifi) { interface = .wifi }
            else if path.usesInterfaceType(.wiredEthernet) { interface = .wired }
        }
        self.init(interface, expensive: path.isExpensive, constrained: path.isConstrained)
    }

    public func permits(_ mode: LiveStreamPreviewMode) -> Bool {
        !expensive && !constrained && mode != .off && (interface == .wifi || mode == .automatic && interface == .wired)
    }
}

public enum PreviewPlayback: Sendable, Equatable {
    case idle, starting, buffering, playing(instanceID: UUID?)
}

struct PreviewBackoff: Sendable {
    private(set) var failures = 0
    private(set) var until: Date = .distantPast
    var isolated: Bool { failures >= 3 }

    mutating func record(_ failure: PreviewFrameFailure?, at date: Date) {
        switch failure {
        case .cancelled, .offline, .budget: return
        case nil:
            failures = 0
            until = date + 600
        default:
            var retryAfter: TimeInterval = 0
            if case .http(_, let delay) = failure, let delay, delay.isFinite { retryAfter = delay }
            switch failure {
            case .unsupported, .accessDenied, .http(403, _), .http(404, _):
                failures = 3
                until = date + max(86400, retryAfter)
            default:
                failures = min(3, failures + 1)
                until = date + max([300, 900, 3600][failures - 1], retryAfter)
            }
        }
    }
}
