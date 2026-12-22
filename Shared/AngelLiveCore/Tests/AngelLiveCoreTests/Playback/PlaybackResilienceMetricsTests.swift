import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Playback resilience metrics")
@MainActor
struct PlaybackResilienceMetricsTests {
    private let log = PlaybackEventLog()
    private let id = UUID()

    /// Whole-second dates can be compared exactly after the timeline's ISO 8601 round trip.
    private func record(_ events: [PlaybackEvent], for sessionID: UUID, endingAt elapsed: Double = 10) {
        for (offset, event) in events.enumerated() {
            log.record(event, sessionID: sessionID, elapsed: event == .sessionEnded ? elapsed : Double(offset),
                       date: Date(timeIntervalSince1970: Double(offset)))
        }
    }

    @Test func emptyLogHasNoSamplesOrDenominators() {
        #expect(log.sessionMetrics(for: id) == nil)
        let summary = log.resilienceSummary()
        #expect(summary.sessionCount == 0)
        #expect(summary.timeToFirstFrameSampleCount == 0)
        #expect(summary.timeToFirstFrameMeanMs == nil)
        #expect(summary.timeToFirstFrameP50Ms == nil)
        #expect(summary.timeToFirstFrameP95Ms == nil)
        #expect(summary.watchdogCount == 0 && summary.recoveryActionCounts.isEmpty)
        #expect(summary.failoverAttemptCount == 0 && summary.failoverSuccessCount == 0)
        #expect(summary.failoverSuccessRate == nil)
        #expect(summary.preferredCDNEvaluatedSessionCount == 0 && summary.preferredCDNHitCount == 0)
        #expect(summary.preferredCDNHitRate == nil)
        #expect(summary.eligibleExitSessionCount == 0 && summary.unstartedExitUnder30sCount == 0)
        #expect(summary.unstartedExitUnder30sRate == nil)
    }

    @Test func directStartupUsesOnlyTheFirstCompletionInEachInterleavedSession() throws {
        let slow = UUID()
        record([.sessionStarted, .sourceAssigned(line: 0, quality: 0)], for: id)
        record([.sessionStarted, .preferenceApplied(originalIndex: 0, chosenIndex: 2),
                .sourceAssigned(line: 2, quality: 1)], for: slow)
        record([.engineStateChanged(state: .readyToPlay, isPlaying: true)], for: id)
        #expect(log.resilienceSummary().preferredCDNEvaluatedSessionCount == 0)
        record([.startupCompleted(milliseconds: 500)], for: slow)
        record([.startupCompleted(milliseconds: 100), .sourceAssigned(line: 1, quality: 0),
                .startupCompleted(milliseconds: 20), .sessionEnded], for: id)
        let metrics = try #require(log.sessionMetrics(for: id))
        #expect(metrics.timeToFirstFrameMs == 100 && metrics.preferredCDNHit == true)
        #expect(metrics.unstartedExitUnder30s == false)
        #expect(metrics.watchdogCount == 0 && metrics.failoverSuccessRate == nil)
        let summary = log.resilienceSummary()
        #expect(summary.sessionCount == 2 && summary.timeToFirstFrameSampleCount == 2)
        #expect(summary.timeToFirstFrameMeanMs == 300)
        #expect(summary.timeToFirstFrameP50Ms == 300)
        #expect(summary.timeToFirstFrameP95Ms == 480)
        #expect(summary.preferredCDNHitCount == 2 && summary.preferredCDNHitRate == 1)
        #expect(summary.eligibleExitSessionCount == 1 && summary.unstartedExitUnder30sRate == 0)
    }

    @Test func preferredLineTimeoutThenBackupStartupUsesRealDiagnosticsOrder() throws {
        var now = 0.0
        let session = PlaybackDiagnosticsSession(sessionID: id, clock: { now }, log: log,
                                                 isLoggingEnabled: { true }, finishStartup: { _ in })
        session.preferenceApplied(originalIndex: 0, chosenIndex: 2)
        session.sourceAssigned(pluginID: "fixture.plugin", lineID: "source-a", line: 2, quality: 0)
        now = 12
        session.observe(.recovering(action: .switchCDN, attempt: 1, limit: 3, startupFailure: .timeout))
        session.sourceAssigned(pluginID: "fixture.plugin", lineID: "source-b", line: 0, quality: 0)
        session.observe(.sample(.init(bytesRead: 0, playhead: 0, buffered: 0, isPlaying: false)))
        now = 12.25
        session.observe(.sample(.init(bytesRead: 20, playhead: 1, buffered: 1, isPlaying: true)))
        session.end()
        let metrics = try #require(log.sessionMetrics(for: id))
        #expect(metrics.timeToFirstFrameMs == 250)
        #expect(metrics.preferredCDNHit == false)
        #expect(metrics.watchdogCount == 1 && metrics.recoveryActionCounts == [.switchCDN: 1])
        #expect(metrics.failoverAttemptCount == 1 && metrics.failoverSuccessCount == 1)
        let summary = log.resilienceSummary()
        #expect(summary.timeToFirstFrameMeanMs == 250 && summary.timeToFirstFrameP95Ms == 250)
        #expect(summary.failoverSuccessRate == 1 && summary.preferredCDNHitRate == 0)
        #expect(summary.preferredCDNEvaluatedSessionCount == 1)
    }

    @Test func lineChangeAloneSettlesFirstChoiceAndReturningDoesNotRestoreIt() {
        record([.sessionStarted, .preferenceApplied(originalIndex: 0, chosenIndex: 2),
                .sourceAssigned(line: 2, quality: 0), .sourceAssigned(line: 2, quality: 1)], for: id)
        #expect(log.sessionMetrics(for: id)?.preferredCDNHit == nil)
        record([.sourceAssigned(line: 1, quality: 1)], for: id)
        #expect(log.sessionMetrics(for: id)?.preferredCDNHit == false)
        record([.sourceAssigned(line: 2, quality: 0), .startupCompleted(milliseconds: 120)], for: id)
        #expect(log.resilienceSummary().preferredCDNHitRate == 0)
        #expect(log.resilienceSummary().failoverAttemptCount == 0)
    }

    @Test func failedFetchBeforeAnyChoiceDoesNotDecideTheFirstLine() {
        record([.sessionStarted, .startupFailed(code: .sourceUnavailable)], for: id)
        #expect(log.resilienceSummary().preferredCDNEvaluatedSessionCount == 0)
        record([.sourceAssigned(line: 0, quality: 0), .startupCompleted(milliseconds: 200)], for: id)
        #expect(log.resilienceSummary().preferredCDNHitRate == 1)
    }

    @Test func watchdogCountsEveryActionAndExhaustionClosesTheLastAttempt() {
        record([.sessionStarted, .sourceAssigned(line: 0, quality: 0),
                .recovery(action: .kickPipeline, attempt: 1, limit: 4),
                .recovery(action: .reloadPlayArgs, attempt: 2, limit: 4),
                .sourceAssigned(line: 0, quality: 0),
                .recovery(action: .refreshSameURL, attempt: 3, limit: 4),
                .recovery(action: .switchCDN, attempt: 4, limit: 4),
                .sourceAssigned(line: 1, quality: 0), .recoveryExhausted,
                .startupCompleted(milliseconds: 300)], for: id)
        let summary = log.resilienceSummary()
        #expect(summary.watchdogCount == 4)
        #expect(summary.recoveryActionCounts == [.kickPipeline: 1, .reloadPlayArgs: 1,
                                                .refreshSameURL: 1, .switchCDN: 1])
        #expect(summary.failoverAttemptCount == 1 && summary.failoverSuccessRate == 0)
        #expect(summary.preferredCDNHitRate == 0)
    }

    @Test func sameLineFallbackAndReloadOnlyCountObservedLineChangesAsSuccessful() {
        record([.sessionStarted, .sourceAssigned(line: 0, quality: 0),
                .recovery(action: .switchCDN, attempt: 1, limit: 3),
                .sourceAssigned(line: 0, quality: 0), .startupCompleted(milliseconds: 40),
                .recovery(action: .reloadPlayArgs, attempt: 2, limit: 3),
                .sourceAssigned(line: 0, quality: 1), .startupCompleted(milliseconds: 50),
                .recovery(action: .reloadPlayArgs, attempt: 3, limit: 3),
                .sourceAssigned(line: 2, quality: 0), .startupCompleted(milliseconds: 60)], for: id)
        let summary = log.resilienceSummary()
        #expect(summary.watchdogCount == 3)
        #expect(summary.preferredCDNHitRate == 1)
        #expect(summary.failoverAttemptCount == 2 && summary.failoverSuccessCount == 1)
        #expect(summary.failoverSuccessRate == 0.5)
    }

    @Test(arguments: [PlaybackEvent.startupFailed(code: .engineError), .recoveryExhausted,
                      .recovery(action: .refreshSameURL, attempt: 2, limit: 3), .sessionEnded])
    func closedAttemptsCannotClaimLaterProgress(boundary: PlaybackEvent) {
        record([.sessionStarted, .sourceAssigned(line: 0, quality: 0),
                .recovery(action: .switchCDN, attempt: 1, limit: 3), .sourceAssigned(line: 1, quality: 0),
                boundary, .startupCompleted(milliseconds: 80)], for: id)
        #expect(log.resilienceSummary().failoverAttemptCount == 1)
        #expect(log.resilienceSummary().failoverSuccessCount == 0)
    }

    @Test func recoveredPlaybackNeedsProgressOnTheReplacementLineAndCountsOnlyOnce() {
        record([.sessionStarted, .sourceAssigned(line: 0, quality: 0), .startupCompleted(milliseconds: 70),
                .recovery(action: .switchCDN, attempt: 1, limit: 3), .startupCompleted(milliseconds: 20),
                .sourceAssigned(line: 1, quality: 0), .engineStateChanged(state: .readyToPlay, isPlaying: true),
                .sample(bytesRead: 10, playhead: 100, buffered: 2), .sample(bytesRead: 20, playhead: 100, buffered: 3),
                .engineStateChanged(state: .paused, isPlaying: false), .sample(bytesRead: 30, playhead: 105, buffered: 5),
                .engineStateChanged(state: .bufferFinished, isPlaying: true), .sample(bytesRead: 40, playhead: 110, buffered: 5)],
               for: id)
        #expect(log.resilienceSummary().failoverSuccessCount == 0)
        record([.sample(bytesRead: 40, playhead: 111, buffered: 4)], for: id)
        #expect(log.resilienceSummary().failoverSuccessCount == 0)
        record([.startupCompleted(milliseconds: 800), .startupCompleted(milliseconds: 25)], for: id)
        #expect(log.resilienceSummary().failoverSuccessCount == 1)
        #expect(log.resilienceSummary().timeToFirstFrameMeanMs == 70)
    }

    @Test func summaryWeightsFailoversByAttemptsAcrossSessions() {
        record([.sessionStarted, .sourceAssigned(line: 0, quality: 0),
                .recovery(action: .switchCDN, attempt: 1, limit: 3),
                .sourceAssigned(line: 1, quality: 0), .startupCompleted(milliseconds: 75)], for: id)
        let other = UUID()
        record([.sessionStarted, .sourceAssigned(line: 0, quality: 0)], for: other)
        for attempt in 1...3 {
            record([.recovery(action: .switchCDN, attempt: attempt, limit: 3),
                    .sourceAssigned(line: attempt, quality: 0)], for: other)
        }
        let summary = log.resilienceSummary()
        #expect(summary.failoverAttemptCount == 4 && summary.failoverSuccessCount == 1)
        #expect(summary.failoverSuccessRate == 0.25)
    }

    @Test func onlyEndedSessionsEnterTheStrictThirtySecondExitRate() {
        record([.sessionStarted, .sessionEnded], for: id, endingAt: 15)
        record([.sessionStarted, .sourceAssigned(line: 0, quality: 0), .sessionEnded], for: UUID(), endingAt: 35)
        record([.sessionStarted, .sessionEnded], for: UUID(), endingAt: 30)
        record([.sessionStarted, .sourceAssigned(line: 0, quality: 0), .startupCompleted(milliseconds: 100),
                .sessionEnded], for: UUID(), endingAt: 10)
        record([.sessionStarted, .sourceAssigned(line: 0, quality: 0)], for: UUID())
        let summary = log.resilienceSummary()
        #expect(summary.eligibleExitSessionCount == 4)
        #expect(summary.unstartedExitUnder30sCount == 1)
        #expect(summary.unstartedExitUnder30sRate == 0.25)
    }

    @Test func evictedBeginningKeepsObservableActionsAndExcludesFirstAndExitOutcomes() throws {
        let bounded = PlaybackEventLog(capacity: 5)
        let events: [PlaybackEvent] = [.sessionStarted, .sourceAssigned(line: 0, quality: 0),
                                     .startupCompleted(milliseconds: 10), .sourceAssigned(line: 1, quality: 0),
                                     .recovery(action: .switchCDN, attempt: 1, limit: 3), .sourceAssigned(line: 2, quality: 0),
                                     .startupCompleted(milliseconds: 400), .sessionEnded]
        for (offset, event) in events.enumerated() {
            bounded.record(event, sessionID: id, elapsed: Double(offset))
        }
        let metrics = try #require(bounded.sessionMetrics(for: id))
        #expect(!metrics.hasSessionStart && metrics.timeToFirstFrameMs == nil)
        #expect(metrics.preferredCDNHit == nil && metrics.unstartedExitUnder30s == nil)
        let summary = bounded.resilienceSummary()
        #expect(summary.watchdogCount == 1 && summary.failoverSuccessRate == 1)
        #expect(summary.timeToFirstFrameSampleCount == 0 && summary.preferredCDNEvaluatedSessionCount == 0)
        #expect(summary.eligibleExitSessionCount == 0)
        bounded.record(.sessionEnded, sessionID: UUID(), elapsed: 5)
        // The original line has now been evicted. The switch is visible but its destination
        // can no longer be distinguished from a same-line fallback.
        let clipped = bounded.resilienceSummary()
        #expect(clipped.failoverAttemptCount == 1 && clipped.failoverSuccessCount == 0)
        #expect(clipped.unstartedExitUnder30sRate == nil)
    }

    @Test func timelineAndReportExportTheSameOrderedEntries() throws {
        record([.sessionStarted, .sourceAssigned(line: 0, quality: 0),
                .recovery(action: .switchCDN, attempt: 1, limit: 3)], for: id)
        record([.sessionStarted, .sessionEnded], for: UUID())
        record([.sourceAssigned(line: 1, quality: 0), .startupCompleted(milliseconds: 100)], for: id)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let timeline = try decoder.decode([PlaybackEventEntry].self, from: log.exportJSON())
        #expect(timeline == log.entries)
        let data = try log.exportReportJSON()
        let report = try decoder.decode(PlaybackResilienceReport.self, from: data)
        #expect(report.entries == timeline && report.summary == log.resilienceSummary())
        #expect(report.sessions.count == 2)
        #expect(report.sessions.first { $0.sessionID == id } == log.sessionMetrics(for: id))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(json.keys) == ["summary", "sessions", "entries"])
        let summary = try #require(json["summary"] as? [String: Any])
        #expect(summary["recoveryActionCounts"] as? [String: Int] == ["switchCDN": 1])
        #expect(summary["failoverSuccessRate"] as? Double == 1)
        #expect(try log.exportReportJSON() == data)
    }
}
