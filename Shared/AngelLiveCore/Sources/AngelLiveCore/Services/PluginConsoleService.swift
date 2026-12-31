//
//  PluginConsoleService.swift
//  AngelLiveCore
//
//  Created by pangchong on 2026/4/2.
//

import Foundation
import Observation
import os

// MARK: - 控制台服务

@Observable
public final class PluginConsoleService: @unchecked Sendable {

    public static let shared = PluginConsoleService()

    private static let maxEntries = 500

    @MainActor package private(set) var entriesRevision: UInt64 = 0
    @MainActor @ObservationIgnored var consoleBuffer: [PluginConsoleEntry] = []
    @MainActor @ObservationIgnored private(set) var consoleSlots: [UUID: Int] = [:]
    @MainActor @ObservationIgnored private var nextSlot = 0
    @MainActor @ObservationIgnored var diagnosticBuffer = DiagnosticBuffer()

    /// Only readers materialize the newest-first array. The ring never shares
    /// its storage with a UI snapshot, even when a filter retains one.
    @MainActor public var entries: [PluginConsoleEntry] {
        _ = entriesRevision
        var snapshot: [PluginConsoleEntry] = []
        snapshot.reserveCapacity(consoleBuffer.count)
        snapshot.append(contentsOf: consoleBuffer[..<nextSlot].reversed())
        snapshot.append(contentsOf: consoleBuffer[nextSlot...].reversed())
        return snapshot
    }

    @MainActor public var diagnosticEntries: [PluginConsoleEntry] {
        _ = entriesRevision
        return diagnosticBuffer.newestFirst.map { diagnosticBuffer[$0] }
    }

    private struct RecordingState {
        var sessionID: UUID?
        var developerMode = false
        var preferenceRevision: UInt64 = 0
    }

    // Player callbacks may run on any thread. The lock protects only the gate
    // and session identity. Defaults reads and all entry mutations stay outside.
    @ObservationIgnored private let recording = OSAllocatedUnfairLock(initialState: RecordingState())
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var preferencesObserver: NSObjectProtocol?
    @MainActor @ObservationIgnored var omissionSummaries: [UUID: PluginConsoleOmissionSummary] = [:]
    @MainActor @ObservationIgnored private var pendingBodyUpdates: [BodyUpdateKey: UUID] = [:]

    init(defaults: UserDefaults = .shared) {
        self.defaults = defaults
        // Another UserDefaults instance can write the same suite.
        preferencesObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: nil
        ) { [weak self] _ in
            self?.refreshDeveloperMode()
        }
        refreshDeveloperMode()
    }

    deinit {
        if let preferencesObserver { NotificationCenter.default.removeObserver(preferencesObserver) }
    }

    private func refreshDeveloperMode() {
        let revision = recording.withLock {
            $0.preferenceRevision &+= 1
            return $0.preferenceRevision
        }
        let enabled = isDeveloperModeEnabled
        recording.withLock {
            if $0.preferenceRevision == revision { $0.developerMode = enabled }
        }
    }

    public nonisolated var shouldAcceptExternalPlayerLogs: Bool {
        recording.withLock { $0.sessionID != nil || $0.developerMode }
    }

    public var diagnosticSessionID: UUID? {
        recording.withLock { $0.sessionID }
    }

    public var isDiagnosticRecording: Bool {
        diagnosticSessionID != nil
    }

    @MainActor
    public func setDiagnosticSessionID(_ sessionID: UUID?) {
        if let sessionID {
            diagnosticBuffer = DiagnosticBuffer()
            omissionSummaries[sessionID] = PluginConsoleOmissionSummary()
        }
        recording.withLock { $0.sessionID = sessionID }
        if sessionID != nil { entriesRevision &+= 1 }
    }

    @MainActor
    public func log(
        tag: String,
        method: String,
        status: PluginConsoleEntryStatus = .loading,
        kind: PluginConsoleEntryKind = .invocation,
        timestamp: Date = Date(),
        pluginVersion: String? = nil,
        diagnosticSessionID: UUID? = nil,
        operationID: UUID? = nil,
        captureCurrentDiagnosticSession: Bool = true
    ) -> UUID {
        let capturedSessionID = captureCurrentDiagnosticSession
            ? diagnosticSessionID ?? self.diagnosticSessionID
            : diagnosticSessionID
        let entry = PluginConsoleEntry(
            tag: tag,
            method: method,
            status: status,
            kind: kind,
            timestamp: timestamp,
            pluginVersion: pluginVersion,
            diagnosticSessionID: capturedSessionID,
            operationID: operationID
        )
        insert(entry)
        return entry.id
    }

    /// For an event captured before an actor hop, pass its original session ID
    /// (including nil) and set captureCurrentDiagnosticSession to false.
    @MainActor @discardableResult
    public func recordCompletedLog(
        tag: String,
        method: String,
        status: PluginConsoleEntryStatus,
        kind: PluginConsoleEntryKind = .playerLog,
        timestamp: Date = Date(),
        diagnosticSessionID: UUID? = nil,
        captureCurrentDiagnosticSession: Bool = true,
        requestBody: String? = nil,
        responseBody: String? = nil,
        errorMessage: String? = nil,
        duration: TimeInterval? = nil
    ) -> UUID {
        let sessionID = captureCurrentDiagnosticSession
            ? diagnosticSessionID ?? self.diagnosticSessionID
            : diagnosticSessionID
        var entry = PluginConsoleEntry(
            tag: tag, method: method, status: status, kind: kind,
            timestamp: timestamp, diagnosticSessionID: sessionID
        )
        let request = BodyUpdate.request(requestBody)
        let response = BodyUpdate.status(status, duration, responseBody, errorMessage)
        (sessionID == nil ? request : request.sanitized()).apply(to: &entry)
        (sessionID == nil ? response : response.sanitized()).apply(to: &entry)
        insert(entry)
        return entry.id
    }

    @MainActor
    public func updateStatus(
        id: UUID,
        status: PluginConsoleEntryStatus,
        duration: TimeInterval? = nil,
        responseBody: String? = nil,
        errorMessage: String? = nil
    ) {
        applySynchronously(.status(status, duration, responseBody, errorMessage), id: id)
    }

    @MainActor
    public func updateRequest(id: UUID, body: String?) {
        applySynchronously(.request(body), id: id)
    }

    @MainActor
    func updateStatusAsync(
        id: UUID,
        status: PluginConsoleEntryStatus,
        duration: TimeInterval? = nil,
        responseBody: String? = nil,
        errorMessage: String? = nil
    ) async {
        await applyAsync(.status(status, duration, responseBody, errorMessage), id: id)
    }

    @MainActor
    func updateRequestAsync(id: UUID, body: String?) async {
        await applyAsync(.request(body), id: id)
    }

    private enum BodyUpdateKey: Hashable {
        case request(UUID), status(UUID)
    }

    private enum BodyUpdate: Sendable {
        case request(String?)
        case status(PluginConsoleEntryStatus, TimeInterval?, String?, String?)

        func key(for id: UUID) -> BodyUpdateKey {
            switch self {
            case .request: .request(id)
            case .status: .status(id)
            }
        }

        @concurrent
        func sanitizedAsync() async -> Self {
            sanitized()
        }

        func sanitized() -> Self {
            switch self {
            case .request(let body):
                return .request(body.map { SupportDiagnosticSanitizer.body($0) })
            case .status(let status, let duration, let response, let error):
                return .status(status, duration, response.map { SupportDiagnosticSanitizer.body($0) },
                               error.map { SupportDiagnosticSanitizer.text($0) })
            }
        }

        func apply(to entry: inout PluginConsoleEntry) {
            switch self {
            case .request(let body):
                entry.requestBody = body
            case .status(let status, let duration, let response, let error):
                entry.status = status
                entry.duration = duration
                entry.responseBody = response
                entry.errorMessage = error
            }
        }
    }

    @MainActor
    private func applySynchronously(_ update: BodyUpdate, id: UUID) {
        guard let context = invocationContext(for: id) else { return }
        pendingBodyUpdates.removeValue(forKey: update.key(for: id))
        let value = context.diagnosticSessionID == nil ? update : update.sanitized()
        updateEntry(id: id, mutation: value.apply)
    }

    @MainActor
    private func applyAsync(_ update: BodyUpdate, id: UUID) async {
        guard let context = invocationContext(for: id) else { return }
        guard let sessionID = context.diagnosticSessionID else {
            updateEntry(id: id, mutation: update.apply)
            return
        }
        let key = update.key(for: id)
        let ticket = UUID()
        pendingBodyUpdates[key] = ticket
        let value = await update.sanitizedAsync()
        guard pendingBodyUpdates[key] == ticket else { return }
        pendingBodyUpdates.removeValue(forKey: key)
        // A late callback may still update the developer console. updateEntry only
        // mirrors it into the diagnostic buffer if its original session is active.
        guard invocationContext(for: id)?.diagnosticSessionID == sessionID else { return }
        updateEntry(id: id, mutation: value.apply)
    }

    @MainActor
    public func updateException(id: UUID, exception: LiveParseJSExceptionSnapshot) {
        updateEntry(id: id) { entry in
            entry.exception = exception
        }
    }

    @MainActor
    public func invocationContext(for id: UUID) -> PluginConsoleInvocationContext? {
        guard let entry = consoleSlots[id].map({ consoleBuffer[$0] })
            ?? diagnosticBuffer.entries.first(where: { $0.id == id }) else { return nil }
        return PluginConsoleInvocationContext(
            entryID: entry.id,
            pluginVersion: entry.pluginVersion,
            diagnosticSessionID: entry.diagnosticSessionID,
            operationID: entry.operationID
        )
    }

    /// 将 HTTP 记录写到发起时冻结的归属。不能严格证明父调用时，创建独立
    /// Host.http 条目并保留候选 ID，避免把晚到响应错挂到另一个并发调用。
    @MainActor
    public func appendHTTPRecord(
        pluginId: String,
        context: PluginConsoleHTTPContext,
        record: PluginConsoleHTTPRecord
    ) {
        if context.association == .exact, let parentEntryID = context.parentEntryID {
            var foundParent = false
            var consoleIndex: Int?
            if let index = consoleSlots[parentEntryID] {
                appendHTTPRecord(record, to: &consoleBuffer[index], recordOmission: false)
                consoleIndex = index
                foundParent = true
            }
            if let index = activeDiagnosticEntryIndex(id: parentEntryID) {
                appendHTTPRecord(record, to: &diagnosticBuffer[index], recordOmission: true)
                if let sessionID = diagnosticBuffer[index].diagnosticSessionID {
                    enforceDiagnosticHTTPRecordLimit(sessionID: sessionID)
                    enforceDiagnosticBodyLimit(sessionID: sessionID)
                }
                foundParent = true
            } else if let consoleIndex,
                      let sessionID = activeOmittedDiagnosticSessionID(
                        forConsoleEntryAt: consoleIndex
                      ) {
                recordLateOmittedContent(
                    consoleEntryAt: consoleIndex,
                    sessionID: sessionID,
                    httpRecordCount: 1
                )
            }
            if foundParent {
                entriesRevision &+= 1
                return
            }
        }

        let status: PluginConsoleEntryStatus
        if record.error != nil || (record.statusCode.map { !(200...399).contains($0) } ?? false) {
            status = .error
        } else {
            status = .success
        }
        var entry = PluginConsoleEntry(
            tag: context.isDiagnosticCapture
                ? SupportDiagnosticSanitizer.text(pluginId, limit: 256)
                : pluginId,
            method: "Host.http",
            status: status,
            kind: .invocation,
            timestamp: record.startedAt,
            pluginVersion: context.isDiagnosticCapture
                ? context.pluginVersion.map { SupportDiagnosticSanitizer.text($0, limit: 128) }
                : context.pluginVersion,
            diagnosticSessionID: context.diagnosticSessionID,
            operationID: context.operationID
        )
        entry.duration = record.duration
        entry.errorMessage = record.error
        entry.httpRecords = [record]
        if context.diagnosticSessionID == nil, context.isDiagnosticCapture {
            for sessionID in context.diagnosticSessionIDsForOmission {
                var summary = omissionSummaries[sessionID] ?? PluginConsoleOmissionSummary()
                summary.unassignedHTTPRecordCount += 1
                omissionSummaries[sessionID] = summary
            }
        }
        insert(entry)
    }

    /// 返回值是完全由值类型组成的冻结快照，可安全交给报告编码器。
    @MainActor
    public func snapshot(sessionID: UUID) -> [PluginConsoleEntry] {
        diagnosticEntries.filter { $0.diagnosticSessionID == sessionID }
    }

    @MainActor
    public func omissionSummary(sessionID: UUID) -> PluginConsoleOmissionSummary {
        omissionSummaries[sessionID] ?? PluginConsoleOmissionSummary()
    }

    /// 开发者模式或一次显式诊断 session 任一开启时记录。
    public var isEnabled: Bool {
        isDiagnosticRecording || isDeveloperModeEnabled
    }

    var isDeveloperModeEnabled: Bool {
        defaults.bool(forKey: GeneralSettingModel.globalDeveloperMode)
    }

    @MainActor
    public func clear() {
        pendingBodyUpdates.removeAll()
        consoleBuffer.removeAll()
        consoleSlots.removeAll()
        nextSlot = 0
        diagnosticBuffer = DiagnosticBuffer()
        omissionSummaries.removeAll()
        entriesRevision &+= 1
    }

    @MainActor
    private func insert(_ entry: PluginConsoleEntry) {
        if consoleBuffer.isEmpty {
            consoleBuffer.reserveCapacity(Self.maxEntries)
            consoleSlots.reserveCapacity(Self.maxEntries)
        }
        if consoleBuffer.count == Self.maxEntries {
            consoleSlots.removeValue(forKey: consoleBuffer[nextSlot].id)
            consoleBuffer[nextSlot] = entry
        } else {
            consoleBuffer.append(entry)
        }
        consoleSlots[entry.id] = nextSlot
        nextSlot = (nextSlot + 1) % Self.maxEntries
        if let sessionID = entry.diagnosticSessionID,
           sessionID == diagnosticSessionID {
            if let omitted = diagnosticBuffer.insert(entry) { recordDiagnosticOmission(omitted) }
            if entry.kind != .playerLog {
                enforceDiagnosticEntryLimit(kind: entry.kind, sessionID: sessionID)
            }
            if !entry.httpRecords.isEmpty { enforceDiagnosticHTTPRecordLimit(sessionID: sessionID) }
            enforceDiagnosticBodyLimit(sessionID: sessionID)
        }
        entriesRevision &+= 1
    }

    @MainActor
    private func updateEntry(id: UUID, mutation: (inout PluginConsoleEntry) -> Void) {
        var consoleIndex: Int?
        if let index = consoleSlots[id] {
            mutation(&consoleBuffer[index])
            consoleIndex = index
        }
        let diagnosticIndex = activeDiagnosticEntryIndex(id: id)
        if let index = diagnosticIndex {
            let sessionID = diagnosticBuffer[index].diagnosticSessionID
            mutation(&diagnosticBuffer[index])
            if let sessionID {
                enforceDiagnosticBodyLimit(sessionID: sessionID)
            }
        } else if let consoleIndex,
                  let sessionID = activeOmittedDiagnosticSessionID(
                    forConsoleEntryAt: consoleIndex
                  ) {
            recordLateOmittedContent(
                consoleEntryAt: consoleIndex,
                sessionID: sessionID
            )
        }
        if consoleIndex != nil || diagnosticIndex != nil { entriesRevision &+= 1 }
    }

    @MainActor
    private func activeDiagnosticEntryIndex(id: UUID) -> Int? {
        guard let index = diagnosticBuffer.entries.firstIndex(where: { $0.id == id }),
              diagnosticBuffer[index].diagnosticSessionID == diagnosticSessionID else {
            return nil
        }
        return index
    }

    @MainActor
    private func activeOmittedDiagnosticSessionID(
        forConsoleEntryAt index: Int
    ) -> UUID? {
        guard let sessionID = consoleBuffer[index].diagnosticSessionID,
              sessionID == diagnosticSessionID,
              !diagnosticBuffer.entries.contains(where: { $0.id == consoleBuffer[index].id }) else {
            return nil
        }
        return sessionID
    }

    @MainActor
    private func appendHTTPRecord(
        _ record: PluginConsoleHTTPRecord,
        to entry: inout PluginConsoleEntry,
        recordOmission: Bool
    ) {
        if !recordOmission, entry.diagnosticSessionID != nil, entry.httpRecords.count >= 100 {
            let removalCount = entry.httpRecords.count - 99
            entry.httpRecords.removeFirst(removalCount)
            entry.omittedHTTPRecordCount += removalCount
        }
        entry.httpRecords.append(record)
    }
}
