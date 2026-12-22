import Foundation
import Observation
import Testing
import os
@testable import AngelLiveCore

@Suite @MainActor
struct PluginConsoleCompletedLogTests {
    @Test
    func backgroundGateTracksDeveloperModeOrDiagnostics() async throws {
        let suite = "PluginConsoleCompletedLogTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = PluginConsoleService(defaults: defaults)
        #expect(await Self.readGate(service) == false)
        defaults.set(true, forKey: GeneralSettingModel.globalDeveloperMode)
        #expect(await Self.readGate(service))
        service.setDiagnosticSessionID(UUID())
        defaults.set(false, forKey: GeneralSettingModel.globalDeveloperMode)
        #expect(await Self.readGate(service))
        service.setDiagnosticSessionID(nil)
        #expect(await Self.readGate(service) == false)
    }

    @concurrent private static func readGate(_ service: PluginConsoleService) async -> Bool {
        service.shouldAcceptExternalPlayerLogs
    }

    @Test
    func aCompletedLogPublishesBothRedactedCopiesInOneRevision() throws {
        let service = PluginConsoleService()
        let session = UUID()
        service.setDiagnosticSessionID(session)
        let revision = service.entriesRevision
        let observed = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = service.entries
        } onChange: {
            observed.withLock { $0 = true }
        }
        let body = #"{"token":"private","query":"ordinary"}"#
        let date = Date(timeIntervalSinceReferenceDate: 100)
        let id = service.recordCompletedLog(
            tag: "player", method: "open", status: .error, timestamp: date,
            requestBody: body, responseBody: body, errorMessage: "Bearer private", duration: 2
        )
        #expect(observed.withLock { $0 })
        #expect(service.entriesRevision == revision + 1)
        let copies = service.entries + service.snapshot(sessionID: session)
        try #require(copies.count == 2)
        for entry in copies {
            #expect(entry.id == id)
            #expect(entry.timestamp == date)
            #expect(entry.kind == .playerLog)
            #expect(entry.diagnosticSessionID == session)
            #expect(entry.status == .error)
            #expect(entry.duration == 2)
            #expect(entry.requestBody == SupportDiagnosticSanitizer.body(body))
            #expect(entry.responseBody == entry.requestBody)
            #expect(entry.errorMessage?.contains("private") == false)
        }
    }

    @Test
    func lateEventsKeepTheirOriginalSessionAndCannotJoinANewRecording() {
        let service = PluginConsoleService()
        let previous = UUID()
        service.setDiagnosticSessionID(previous)
        let current = UUID()
        service.setDiagnosticSessionID(current)
        for session in [previous, nil] {
            service.recordCompletedLog(
                tag: "player", method: "open", status: .success,
                diagnosticSessionID: session, captureCurrentDiagnosticSession: false,
                responseBody: "token=private"
            )
        }
        #expect(service.entries.count == 2)
        #expect(service.entries.first?.diagnosticSessionID == nil)
        #expect(service.entries.last?.diagnosticSessionID == previous)
        #expect(service.entries.last?.responseBody?.contains("private") == false)
        #expect(service.snapshot(sessionID: current).isEmpty)
    }

    @Test
    func boundedNewestFirstSnapshotsRemainStableAcrossWraparoundAndUpdates() throws {
        let service = PluginConsoleService()
        let evicted = service.log(tag: "fixture.plugin", method: "evicted")
        let oldSnapshot = service.entries
        for index in 1...1_001 {
            let revision = service.entriesRevision
            service.recordCompletedLog(tag: "player", method: String(index), status: .success)
            #expect(service.entriesRevision == revision + 1)
        }
        let entries = service.entries
        try #require(entries.count == 500)
        #expect(entries.map(\.method) == (502...1_001).reversed().map { String($0) })
        #expect(oldSnapshot.map(\.id) == [evicted])
        #expect(service.invocationContext(for: evicted) == nil)
        let retained = entries[250].id
        service.updateRequest(id: retained, body: "new request")
        #expect(service.entries[250].requestBody == "new request")
        #expect(entries[250].requestBody == nil)
        service.clear()
        #expect(service.entries.isEmpty)
        #expect(service.invocationContext(for: retained) == nil)
        let first = service.log(tag: "fixture.plugin", method: "first")
        #expect(service.entries.map(\.id) == [first])
    }

    @Test
    func interleavedPartitionsKeepArrivalOrderAcrossSlotReuse() {
        let service = PluginConsoleService()
        let session = UUID()
        service.setDiagnosticSessionID(session)
        let initial = service.entriesRevision
        let date = Date(timeIntervalSinceReferenceDate: 0)
        for index in 0..<80 {
            service.recordCompletedLog(tag: "player", method: "log-\(index)", status: .success, timestamp: date)
            _ = service.log(tag: "fixture.plugin", method: "frame-\(index)", kind: .highFrequency, timestamp: date)
        }
        let expected = (30..<80).reversed().flatMap { index in
            index >= 50 ? ["frame-\(index)", "log-\(index)"] : ["log-\(index)"]
        }
        #expect(service.entriesRevision == initial + 160)
        #expect(service.diagnosticEntries.map(\.method) == expected)
        #expect(service.snapshot(sessionID: session).map(\.method) == expected)
        #expect(service.omissionSummary(sessionID: session).playerLogEntryCount == 30)
        #expect(service.omissionSummary(sessionID: session).highFrequencyEntryCount == 50)
    }

    @Test
    func failurePriorityFollowsLegacyStatusChangesAndDropsSuccessesBeforeErrors() {
        let service = PluginConsoleService()
        let session = UUID()
        service.setDiagnosticSessionID(session)
        let first = service.log(tag: "player", method: "first", kind: .playerLog)
        let second = service.log(tag: "player", method: "second", kind: .playerLog)
        for _ in 0..<48 { service.recordCompletedLog(tag: "player", method: "failed", status: .error) }
        service.updateStatus(id: first, status: .error)
        service.recordCompletedLog(tag: "player", method: "failed", status: .error)
        #expect(service.diagnosticEntries.last?.id == first)
        #expect(!service.diagnosticEntries.contains { $0.id == second })
        let discarded = service.recordCompletedLog(
            tag: "player", method: "success", status: .success, responseBody: "compact"
        )
        #expect(!service.diagnosticEntries.contains { $0.id == discarded })
        #expect(service.entries.first?.responseBody == nil)
        #expect(service.omissionSummary(sessionID: session).bodyOmittedByteCount == 7)
        service.updateStatus(id: first, status: .success)
        service.recordCompletedLog(tag: "player", method: "failed", status: .error)
        #expect(!service.diagnosticEntries.contains { $0.id == first })
        let oldest = service.diagnosticEntries.last?.id
        service.recordCompletedLog(tag: "player", method: "failed", status: .error)
        #expect(service.diagnosticEntries.last?.id != oldest)
        #expect(service.diagnosticEntries.count == 50)
        #expect(service.omissionSummary(sessionID: session).playerLogEntryCount == 4)
    }

    @Test
    func playerBodyBudgetProtectsHTTPAndBreaksEqualSizeTiesByArrival() throws {
        let service = PluginConsoleService()
        let session = UUID()
        service.setDiagnosticSessionID(session)
        let parent = service.log(tag: "fixture.plugin", method: "load")
        let context = PluginConsoleHTTPContext(
            parentEntryID: parent, association: .exact, candidateEntryIDs: [],
            pluginVersion: nil, diagnosticSessionID: session, operationID: nil
        )
        // Leave 12 KiB in the session. The two 8 KiB player responses tie for eviction.
        let chunk = String(repeating: "x", count: 1_024 * 1_024)
        for index in 0..<32 {
            let body = index == 31 ? String(chunk.dropLast(12 * 1_024)) : chunk
            service.appendHTTPRecord(pluginId: "fixture.plugin", context: context, record: .init(
                url: "https://example.invalid/item", method: "GET", headers: [:], responseBody: body
            ))
        }
        let body = String(repeating: "y", count: 8 * 1_024)
        for name in ["older", "newer"] {
            service.recordCompletedLog(tag: "player", method: name, status: .success, responseBody: body)
        }
        let entries = service.snapshot(sessionID: session)
        try #require(entries.count == 3)
        #expect(entries[0].responseBody?.utf8.count == 4 * 1_024)
        #expect(entries[0].responseBody == service.entries.first?.responseBody)
        #expect(entries[1].responseBody == body)
        #expect(entries[2].httpRecords.allSatisfy { !$0.responseBodyWasTruncated })
        #expect(service.omissionSummary(sessionID: session).bodyOmittedByteCount == 4 * 1_024)
    }
}
