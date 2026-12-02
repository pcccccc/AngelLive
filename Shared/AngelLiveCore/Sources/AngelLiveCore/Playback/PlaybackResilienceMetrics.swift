import Foundation

// Encode action counts as a keyed JSON object, including when sorted keys are requested.
extension RecoveryActionKind: CodingKeyRepresentable {}

private func rate(_ numerator: Int, outOf denominator: Int) -> Double? {
    denominator > 0 ? Double(numerator) / Double(denominator) : nil
}

public struct PlaybackSessionMetrics: Codable, Sendable, Equatable {
    public let sessionID: UUID
    /// A missing beginning makes first-source, first-startup and exit outcomes unknowable.
    /// Recovery actions and their outcomes can still be measured within the retained suffix.
    public let hasSessionStart: Bool
    /// Duration reported by the first successful source attempt, measured from its assignment.
    public let timeToFirstFrameMs: Double?
    public let watchdogCount: Int
    public let recoveryActionCounts: [RecoveryActionKind: Int]
    public let failoverAttemptCount: Int
    public let failoverSuccessCount: Int
    public let failoverSuccessRate: Double?
    /// Nil while the first choice is undecided or the session beginning is missing.
    public let preferredCDNHit: Bool?
    /// Nil until both the beginning and the end of the session have been observed.
    public let unstartedExitUnder30s: Bool?

    /// Entries are in recording order. Wall-clock dates and equal elapsed times cannot order callbacks.
    init(sessionID: UUID, sessionEntries: [PlaybackEventEntry]) {
        self.sessionID = sessionID
        hasSessionStart = sessionEntries.first?.event == .sessionStarted
        var firstLine: Int?
        var firstLineHit: Bool?
        var firstStartupMs: Double?
        var sawStartup = false
        var earlyExit: Bool?
        var actionCounts: [RecoveryActionKind: Int] = [:]
        var failover = FailoverTracker()

        session: for entry in sessionEntries {
            failover.observe(entry.event)
            switch entry.event {
            case let .preferenceApplied(_, chosenIndex):
                if firstLine == nil { firstLine = chosenIndex }
            case let .sourceAssigned(line, _):
                if firstLine == nil { firstLine = line }
                if firstLine != line, firstLineHit == nil { firstLineHit = false }
            case let .recovery(action, _, _):
                actionCounts[action, default: 0] += 1
            case let .startupCompleted(milliseconds):
                if !sawStartup {
                    sawStartup = true
                    if milliseconds.isFinite, milliseconds >= 0 { firstStartupMs = milliseconds }
                    if firstLine != nil, firstLineHit == nil { firstLineHit = true }
                }
            case .startupFailed, .recoveryExhausted:
                if firstLine != nil, firstLineHit == nil { firstLineHit = false }
            case .sessionEnded:
                if firstLineHit == nil { firstLineHit = false }
                if entry.elapsed.isFinite, entry.elapsed >= 0 {
                    earlyExit = !sawStartup && entry.elapsed < 30
                }
                break session
            case .sessionStarted, .sample, .engineStateChanged:
                break
            }
        }

        timeToFirstFrameMs = hasSessionStart ? firstStartupMs : nil
        preferredCDNHit = hasSessionStart ? firstLineHit : nil
        unstartedExitUnder30s = hasSessionStart ? earlyExit : nil
        recoveryActionCounts = actionCounts
        watchdogCount = actionCounts.values.reduce(0, +)
        failoverAttemptCount = failover.attemptCount
        failoverSuccessCount = failover.successCount
        failoverSuccessRate = rate(failover.successCount, outOf: failover.attemptCount)
    }

    public static func sessions(in entries: [PlaybackEventEntry]) -> [Self] {
        Dictionary(grouping: entries, by: \.sessionID)
            .map { Self(sessionID: $0.key, sessionEntries: $0.value) }
            .sorted { $0.sessionID.uuidString < $1.sessionID.uuidString }
    }
}

/// Each recovery replaces the previous pending attempt. An explicit switch counts immediately,
/// even if the host falls back to the same line. Re-fetching sources counts only when it assigns
/// a different logged line index. The timeline cannot identify a physical CDN across reordered lists.
/// Reopening the same source or kicking the pipeline is a watchdog action only.
/// The replacement's startupCompleted confirms progress once, including after initial startup.
/// Raw samples also include placeholder clocks. Failure, exhaustion, another recovery or end
/// closes the attempt. An outstanding switch stays in the denominator with no success yet.
private struct FailoverTracker {
    private enum Phase {
        case idle
        case awaitingAssignment(RecoveryActionKind)
        case assigned
    }

    private var phase = Phase.idle
    private var currentLine: Int?
    private(set) var attemptCount = 0
    private(set) var successCount = 0

    mutating func observe(_ event: PlaybackEvent) {
        switch event {
        case let .recovery(action, _, _):
            switch action {
            case .switchCDN:
                attemptCount += 1
                phase = .awaitingAssignment(action)
            case .reloadPlayArgs:
                phase = .awaitingAssignment(action)
            case .kickPipeline, .refreshSameURL:
                phase = .idle
            }
        case let .sourceAssigned(line, _):
            switch phase {
            case let .awaitingAssignment(action):
                if let currentLine, currentLine != line {
                    if action == .reloadPlayArgs { attemptCount += 1 }
                    phase = .assigned
                } else {
                    phase = .idle
                }
            case .assigned:
                if currentLine != line { phase = .idle }
            case .idle:
                break
            }
            currentLine = line
        case .startupCompleted:
            if case .assigned = phase {
                successCount += 1
                phase = .idle
            }
        case .startupFailed, .recoveryExhausted, .sessionEnded:
            phase = .idle
        case .sessionStarted, .preferenceApplied, .engineStateChanged, .sample:
            break
        }
    }
}

public struct PlaybackResilienceSummary: Codable, Sendable, Equatable {
    public let sessionCount: Int
    public let timeToFirstFrameSampleCount: Int
    public let timeToFirstFrameMeanMs: Double?
    public let timeToFirstFrameP50Ms: Double?
    public let timeToFirstFrameP95Ms: Double?
    public let watchdogCount: Int
    public let recoveryActionCounts: [RecoveryActionKind: Int]
    public let failoverAttemptCount: Int
    public let failoverSuccessCount: Int
    public let failoverSuccessRate: Double?
    public let preferredCDNEvaluatedSessionCount: Int
    public let preferredCDNHitCount: Int
    public let preferredCDNHitRate: Double?
    public let eligibleExitSessionCount: Int
    public let unstartedExitUnder30sCount: Int
    public let unstartedExitUnder30sRate: Double?

    public init(sessions: [PlaybackSessionMetrics]) {
        sessionCount = sessions.count
        let samples = sessions.compactMap(\.timeToFirstFrameMs).sorted()
        timeToFirstFrameSampleCount = samples.count
        // The incremental arithmetic mean also stays finite for large finite durations.
        var mean = 0.0
        for (index, sample) in samples.enumerated() {
            mean += (sample - mean) / Double(index + 1)
        }
        timeToFirstFrameMeanMs = samples.isEmpty ? nil : mean
        timeToFirstFrameP50Ms = Self.percentile(0.50, in: samples)
        timeToFirstFrameP95Ms = Self.percentile(0.95, in: samples)

        recoveryActionCounts = sessions.reduce(into: [:]) { counts, session in
            counts.merge(session.recoveryActionCounts, uniquingKeysWith: +)
        }
        watchdogCount = recoveryActionCounts.values.reduce(0, +)
        failoverAttemptCount = sessions.reduce(0) { $0 + $1.failoverAttemptCount }
        failoverSuccessCount = sessions.reduce(0) { $0 + $1.failoverSuccessCount }
        failoverSuccessRate = rate(failoverSuccessCount, outOf: failoverAttemptCount)

        let choices = sessions.compactMap(\.preferredCDNHit)
        preferredCDNEvaluatedSessionCount = choices.count
        preferredCDNHitCount = choices.count(where: { $0 })
        preferredCDNHitRate = rate(preferredCDNHitCount, outOf: choices.count)
        let exits = sessions.compactMap(\.unstartedExitUnder30s)
        eligibleExitSessionCount = exits.count
        unstartedExitUnder30sCount = exits.count(where: { $0 })
        unstartedExitUnder30sRate = rate(unstartedExitUnder30sCount, outOf: exits.count)
    }

    /// Linear interpolation at (n - 1) × p gives the midpoint median for even sample counts.
    private static func percentile(_ p: Double, in sorted: [Double]) -> Double? {
        guard !sorted.isEmpty else { return nil }
        let position = Double(sorted.count - 1) * p
        let lower = Int(position)
        let upper = Int(position.rounded(.up))
        return sorted[lower] + (sorted[upper] - sorted[lower]) * (position - Double(lower))
    }
}

public struct PlaybackResilienceReport: Codable, Sendable, Equatable {
    public let summary: PlaybackResilienceSummary
    public let sessions: [PlaybackSessionMetrics]
    public let entries: [PlaybackEventEntry]

    public init(entries: [PlaybackEventEntry]) {
        self.entries = entries
        sessions = PlaybackSessionMetrics.sessions(in: entries)
        summary = PlaybackResilienceSummary(sessions: sessions)
    }
}
