//
//  PluginConsoleService.swift
//  AngelLiveCore
//
//  Created by pangchong on 2026/4/2.
//

import Foundation
import Observation
import os

// MARK: - HTTP 子请求记录

public enum PluginConsoleBodyKind: String, Codable, Sendable {
    case utf8
    case binary
    case omittedSensitive
}

public enum PluginConsoleHTTPAssociation: String, Codable, Sendable {
    /// Host.http 在插件函数的同步执行区间内触发，可严格绑定到该调用。
    case exact
    /// Host.http 在异步 reaction 中触发，只能确定一组仍在等待的候选调用。
    case uncertain
    /// Host.http 触发时没有可用的父调用上下文。
    case unassociated
}

public struct PluginConsoleHTTPRecord: Identifiable, Codable, Sendable {
    public let id: UUID
    public let startedAt: Date
    public let url: String
    public let method: String
    public let headers: [String: String]
    public var body: String?
    public let bodyKind: PluginConsoleBodyKind?
    public let bodyByteCount: Int?
    public var bodyWasTruncated: Bool
    public let statusCode: Int?
    public let responseHeaders: [String: String]?
    public let omittedRequestHeaderCount: Int
    public let omittedResponseHeaderCount: Int
    public var responseBody: String?
    public let responseBodyKind: PluginConsoleBodyKind?
    public let responseBodyByteCount: Int?
    public var responseBodyWasTruncated: Bool
    public let error: String?
    public let duration: TimeInterval?
    public let association: PluginConsoleHTTPAssociation
    public let candidateEntryIDs: [UUID]
    public let omittedCandidateEntryIDCount: Int

    public init(
        url: String,
        method: String,
        headers: [String: String],
        startedAt: Date = Date(),
        body: String? = nil,
        bodyKind: PluginConsoleBodyKind? = nil,
        bodyByteCount: Int? = nil,
        bodyWasTruncated: Bool = false,
        statusCode: Int? = nil,
        responseHeaders: [String: String]? = nil,
        responseBody: String? = nil,
        responseBodyKind: PluginConsoleBodyKind? = nil,
        responseBodyByteCount: Int? = nil,
        responseBodyWasTruncated: Bool = false,
        error: String? = nil,
        duration: TimeInterval? = nil,
        association: PluginConsoleHTTPAssociation = .unassociated,
        candidateEntryIDs: [UUID] = [],
        omittedCandidateEntryIDCount: Int = 0,
        sanitize: Bool = false
    ) {
        let requestHeaderSnapshot = Self.headerSnapshot(headers, sanitize: sanitize)
        let responseHeaderSnapshot = responseHeaders.map {
            Self.headerSnapshot($0, sanitize: sanitize)
        }
        self.id = UUID()
        self.startedAt = startedAt
        self.url = sanitize
            ? SupportDiagnosticSanitizer.text(
                SupportDiagnosticSanitizer.url(url),
                limit: 4_096
            )
            : url
        self.method = sanitize ? SupportDiagnosticSanitizer.text(method, limit: 128) : method
        self.headers = requestHeaderSnapshot.values
        self.body = sanitize ? body.map { SupportDiagnosticSanitizer.body($0) } : body
        self.bodyKind = bodyKind
        self.bodyByteCount = bodyByteCount
        self.bodyWasTruncated = bodyWasTruncated
        self.statusCode = statusCode
        self.responseHeaders = responseHeaderSnapshot?.values
        self.omittedRequestHeaderCount = requestHeaderSnapshot.omittedCount
        self.omittedResponseHeaderCount = responseHeaderSnapshot?.omittedCount ?? 0
        self.responseBody = sanitize
            ? responseBody.map { SupportDiagnosticSanitizer.body($0) }
            : responseBody
        self.responseBodyKind = responseBodyKind
        self.responseBodyByteCount = responseBodyByteCount
        self.responseBodyWasTruncated = responseBodyWasTruncated
        self.error = sanitize ? error.map { SupportDiagnosticSanitizer.text($0) } : error
        self.duration = duration
        self.association = association
        self.candidateEntryIDs = Array(candidateEntryIDs.prefix(64))
        self.omittedCandidateEntryIDCount = omittedCandidateEntryIDCount
            + max(0, candidateEntryIDs.count - 64)
    }

    private static func headerSnapshot(
        _ headers: [String: String],
        sanitize: Bool
    ) -> (values: [String: String], omittedCount: Int) {
        guard sanitize else { return (headers, 0) }
        let sanitized = SupportDiagnosticSanitizer.headers(headers)
        let retained = sanitized.keys.sorted().prefix(32)
        var values: [String: String] = [:]
        for key in retained {
            let boundedKey = SupportDiagnosticSanitizer.text(key, limit: 128)
            values[boundedKey] = SupportDiagnosticSanitizer.text(
                sanitized[key] ?? "",
                limit: 512
            )
        }
        return (values, max(0, sanitized.count - values.count))
    }
}

// MARK: - 日志条目

public enum PluginConsoleEntryStatus: String, Codable, Sendable {
    case loading
    case success
    case error
}

public enum PluginConsoleEntryKind: String, Codable, Sendable {
    case invocation
    case playerLog
    case highFrequency
}

public struct PluginConsoleInvocationContext: Codable, Sendable {
    public let entryID: UUID
    public let pluginVersion: String?
    public let diagnosticSessionID: UUID?
    public let operationID: UUID?

    public init(
        entryID: UUID,
        pluginVersion: String?,
        diagnosticSessionID: UUID?,
        operationID: UUID?
    ) {
        self.entryID = entryID
        self.pluginVersion = pluginVersion
        self.diagnosticSessionID = diagnosticSessionID
        self.operationID = operationID
    }
}

public struct PluginConsoleHTTPContext: Codable, Sendable {
    public let parentEntryID: UUID?
    public let association: PluginConsoleHTTPAssociation
    public let candidateEntryIDs: [UUID]
    public let pluginVersion: String?
    public let diagnosticSessionID: UUID?
    public let operationID: UUID?
    public let omittedCandidateEntryIDCount: Int
    public let isDiagnosticCapture: Bool
    public let diagnosticSessionIDsForOmission: [UUID]

    public init(
        parentEntryID: UUID?,
        association: PluginConsoleHTTPAssociation,
        candidateEntryIDs: [UUID],
        pluginVersion: String?,
        diagnosticSessionID: UUID?,
        operationID: UUID?,
        omittedCandidateEntryIDCount: Int = 0,
        isDiagnosticCapture: Bool = false,
        diagnosticSessionIDsForOmission: [UUID] = []
    ) {
        self.parentEntryID = parentEntryID
        self.association = association
        self.candidateEntryIDs = candidateEntryIDs
        self.pluginVersion = pluginVersion
        self.diagnosticSessionID = diagnosticSessionID
        self.operationID = operationID
        self.omittedCandidateEntryIDCount = omittedCandidateEntryIDCount
        self.isDiagnosticCapture = isDiagnosticCapture
        self.diagnosticSessionIDsForOmission = diagnosticSessionIDsForOmission
    }
}

public struct PluginConsoleEntry: Identifiable, Codable, Sendable {
    public let id: UUID
    public let tag: String       // 插件 ID
    public let method: String    // 调用方法名（如 getCategories）
    public let timestamp: Date
    public let pluginVersion: String?
    public let diagnosticSessionID: UUID?
    public let operationID: UUID?
    public let kind: PluginConsoleEntryKind
    public var status: PluginConsoleEntryStatus
    public var duration: TimeInterval?
    public var requestBody: String?
    public var responseBody: String?
    public var errorMessage: String?
    public var exception: LiveParseJSExceptionSnapshot?
    public var httpRecords: [PluginConsoleHTTPRecord]
    public var omittedHTTPRecordCount: Int

    public init(
        tag: String,
        method: String,
        status: PluginConsoleEntryStatus = .loading,
        kind: PluginConsoleEntryKind = .invocation,
        timestamp: Date = Date(),
        pluginVersion: String? = nil,
        diagnosticSessionID: UUID? = nil,
        operationID: UUID? = nil
    ) {
        self.id = UUID()
        let sanitize = diagnosticSessionID != nil
        self.tag = sanitize ? SupportDiagnosticSanitizer.text(tag, limit: 256) : tag
        self.method = sanitize ? SupportDiagnosticSanitizer.text(method, limit: 256) : method
        self.timestamp = timestamp
        self.pluginVersion = sanitize
            ? pluginVersion.map { SupportDiagnosticSanitizer.text($0, limit: 128) }
            : pluginVersion
        self.diagnosticSessionID = diagnosticSessionID
        self.operationID = operationID
        self.kind = kind
        self.status = status
        self.httpRecords = []
        self.omittedHTTPRecordCount = 0
    }
}

public struct PluginConsoleOmissionSummary: Codable, Sendable, Equatable {
    public var entryCount: Int
    public var playerLogEntryCount: Int
    public var highFrequencyEntryCount: Int
    public var bodyTruncationCount: Int
    public var bodyOmittedByteCount: Int
    public var httpRecordCount: Int
    public var unassignedHTTPRecordCount: Int

    public init(
        entryCount: Int = 0,
        playerLogEntryCount: Int = 0,
        highFrequencyEntryCount: Int = 0,
        bodyTruncationCount: Int = 0,
        bodyOmittedByteCount: Int = 0,
        httpRecordCount: Int = 0,
        unassignedHTTPRecordCount: Int = 0
    ) {
        self.entryCount = entryCount
        self.playerLogEntryCount = playerLogEntryCount
        self.highFrequencyEntryCount = highFrequencyEntryCount
        self.bodyTruncationCount = bodyTruncationCount
        self.bodyOmittedByteCount = bodyOmittedByteCount
        self.httpRecordCount = httpRecordCount
        self.unassignedHTTPRecordCount = unassignedHTTPRecordCount
    }
}

// MARK: - 控制台服务

@Observable
public final class PluginConsoleService: @unchecked Sendable {

    public static let shared = PluginConsoleService()

    private static let maxEntries = 500
    private static let maxDiagnosticInvocationEntriesPerSession = 200
    private static let maxDiagnosticPlayerLogEntriesPerSession = 50
    private static let maxDiagnosticHighFrequencyEntriesPerSession = 30
    private static let maxDiagnosticHTTPRecordsPerSession = 200
    private static let maxDiagnosticBodyBytesPerSession = 32 * 1_024 * 1_024
    private static let minimumRetainedBodyBytes = 4 * 1_024

    @MainActor package private(set) var entriesRevision: UInt64 = 0
    @MainActor @ObservationIgnored private var consoleBuffer: [PluginConsoleEntry] = []
    @MainActor @ObservationIgnored private var consoleSlots: [UUID: Int] = [:]
    @MainActor @ObservationIgnored private var nextSlot = 0
    @MainActor @ObservationIgnored private var diagnosticBuffer = DiagnosticBuffer()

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

    /// Physical slots stay stable during player bursts. Arrival order, including
    /// ties in timestamps, is materialized only for snapshots and priority scans.
    private struct DiagnosticBuffer {
        private(set) var entries: [PluginConsoleEntry] = []
        private(set) var bodyBytes = 0
        private var arrival: [UInt64] = []
        private var nextArrival: UInt64 = 0
        private var successes = PlayerSlots()
        private var failures = PlayerSlots()

        private struct PlayerSlots {
            private var slots = Array(repeating: 0, count: maxDiagnosticPlayerLogEntriesPerSession)
            private var head = 0
            private(set) var count = 0

            mutating func append(_ slot: Int) {
                slots[(head + count) % slots.count] = slot
                count += 1
            }

            mutating func removeFirst() -> Int {
                let slot = slots[head]
                head = (head + 1) % slots.count
                count -= 1
                return slot
            }
        }

        func newer(_ lhs: Int, _ rhs: Int) -> Bool { arrival[lhs] > arrival[rhs] }
        var newestFirst: [Int] { entries.indices.sorted(by: newer) }

        subscript(slot: Int) -> PluginConsoleEntry {
            get { entries[slot] }
            _modify {
                let bytes = entryBodyByteCount(entries[slot])
                let player = entries[slot].kind == .playerLog
                let failed = player && isEntryFailure(entries[slot])
                defer {
                    bodyBytes += entryBodyByteCount(entries[slot]) - bytes
                    // A legacy status, exception or HTTP update can change the
                    // priority of an already queued player event.
                    if player, failed != isEntryFailure(entries[slot]) {
                        successes = PlayerSlots()
                        failures = PlayerSlots()
                        for index in newestFirst.reversed() where entries[index].kind == .playerLog {
                            queue(index, failed: isEntryFailure(entries[index]))
                        }
                    }
                }
                yield &entries[slot]
            }
        }

        private mutating func queue(_ slot: Int, failed: Bool) {
            if failed { failures.append(slot) } else { successes.append(slot) }
        }

        /// Returns the omitted player event, which can be the incoming success
        /// when every retained player event is a failure.
        mutating func insert(_ entry: PluginConsoleEntry) -> PluginConsoleEntry? {
            if entries.isEmpty {
                let capacity = maxDiagnosticInvocationEntriesPerSession + maxDiagnosticPlayerLogEntriesPerSession
                    + maxDiagnosticHighFrequencyEntriesPerSession + 1
                entries.reserveCapacity(capacity)
                arrival.reserveCapacity(capacity)
            }
            var slot = entries.count
            if entry.kind == .playerLog {
                let failed = isEntryFailure(entry)
                if successes.count + failures.count == maxDiagnosticPlayerLogEntriesPerSession {
                    if successes.count > 0 {
                        slot = successes.removeFirst()
                    } else if failed {
                        slot = failures.removeFirst()
                    } else {
                        return entry
                    }
                }
                queue(slot, failed: failed)
            }
            var omitted: PluginConsoleEntry?
            if slot == entries.count {
                entries.append(entry)
                arrival.append(nextArrival)
            } else {
                omitted = entries[slot]
                bodyBytes -= entryBodyByteCount(entries[slot])
                entries[slot] = entry
                arrival[slot] = nextArrival
            }
            nextArrival &+= 1
            bodyBytes += entryBodyByteCount(entry)
            return omitted
        }

        mutating func removeNonPlayer(at slot: Int) -> PluginConsoleEntry {
            // The last slot is the same-kind append that caused this eviction.
            // Swapping just those slots leaves both player queues valid.
            entries.swapAt(slot, entries.count - 1)
            arrival.swapAt(slot, arrival.count - 1)
            arrival.removeLast()
            let removed = entries.removeLast()
            bodyBytes -= entryBodyByteCount(removed)
            return removed
        }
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
    @MainActor @ObservationIgnored private var omissionSummaries: [UUID: PluginConsoleOmissionSummary] = [:]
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
    private func recordLateOmittedContent(
        consoleEntryAt index: Int,
        sessionID: UUID,
        httpRecordCount: Int = 0
    ) {
        let omittedBodyBytes = Self.entryBodyByteCount(consoleBuffer[index])
        var summary = omissionSummaries[sessionID] ?? PluginConsoleOmissionSummary()
        summary.httpRecordCount += httpRecordCount
        if omittedBodyBytes > 0 {
            summary.bodyTruncationCount += 1
            summary.bodyOmittedByteCount += omittedBodyBytes
            compactConsoleEntry(id: consoleBuffer[index].id)
        }
        omissionSummaries[sessionID] = summary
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

    @MainActor
    private func enforceDiagnosticEntryLimit(
        kind: PluginConsoleEntryKind,
        sessionID: UUID
    ) {
        let limit: Int
        switch kind {
        case .invocation:
            limit = Self.maxDiagnosticInvocationEntriesPerSession
        case .playerLog:
            return // DiagnosticBuffer enforces the player partition during insertion.
        case .highFrequency:
            limit = Self.maxDiagnosticHighFrequencyEntriesPerSession
        }

        let matchingIndices = diagnosticBuffer.entries.indices.filter {
            diagnosticBuffer[$0].diagnosticSessionID == sessionID
                && diagnosticBuffer[$0].kind == kind
        }
        // insert(_:) adds one record to one partition at a time.
        if matchingIndices.count > limit {
            let removalIndex = diagnosticEntryEvictionIndex(
                kind: kind,
                matchingIndices: matchingIndices.sorted(by: diagnosticBuffer.newer)
            )
            let removed = diagnosticBuffer.removeNonPlayer(at: removalIndex)
            recordDiagnosticOmission(removed)
        }
    }

    @MainActor
    private func diagnosticEntryEvictionIndex(
        kind: PluginConsoleEntryKind,
        matchingIndices: [Int]
    ) -> Int {
        let preferredIndices: ArraySlice<Int>
        if kind == .invocation, matchingIndices.count > 40 {
            // Entries are newest first. Reserve evidence from both ends of the
            // invocation timeline, then evict non-errors from the middle first.
            preferredIndices = matchingIndices.dropFirst(20).dropLast(20)
        } else {
            preferredIndices = matchingIndices[...]
        }
        if let index = preferredIndices.last(where: {
            !Self.isEntryFailure(diagnosticBuffer[$0])
        }) {
            return index
        }
        if let index = matchingIndices.last(where: {
            !Self.isEntryFailure(diagnosticBuffer[$0])
        }) {
            return index
        }
        return preferredIndices.last ?? matchingIndices.last!
    }

    private static func isEntryFailure(_ entry: PluginConsoleEntry) -> Bool {
        entry.status == .error
            || entry.errorMessage != nil
            || entry.exception != nil
            || entry.httpRecords.contains(where: isHTTPError)
    }

    @MainActor
    private func enforceDiagnosticHTTPRecordLimit(sessionID: UUID) {
        var recordCount = diagnosticBuffer.entries.lazy
            .filter { $0.diagnosticSessionID == sessionID }
            .reduce(0) { $0 + $1.httpRecords.count }
        while recordCount > Self.maxDiagnosticHTTPRecordsPerSession {
            guard let location = diagnosticHTTPRecordEvictionLocation(sessionID: sessionID) else {
                break
            }
            let removed = diagnosticBuffer[location.entry]
                .httpRecords.remove(at: location.record)
            diagnosticBuffer[location.entry].omittedHTTPRecordCount += 1
            removeConsoleHTTPRecord(id: removed.id)
            var summary = omissionSummaries[sessionID] ?? PluginConsoleOmissionSummary()
            summary.httpRecordCount += 1
            omissionSummaries[sessionID] = summary
            recordCount -= 1
        }
    }

    @MainActor
    private func diagnosticHTTPRecordEvictionLocation(
        sessionID: UUID
    ) -> (entry: Int, record: Int)? {
        struct RecordLocation {
            let entry: Int
            let record: Int
            let value: PluginConsoleHTTPRecord
        }
        var records: [RecordLocation] = []
        for entryIndex in diagnosticBuffer.newestFirst {
            let entry = diagnosticBuffer[entryIndex]
            guard entry.diagnosticSessionID == sessionID else { continue }
            for recordIndex in entry.httpRecords.indices {
                records.append(RecordLocation(
                    entry: entryIndex,
                    record: recordIndex,
                    value: entry.httpRecords[recordIndex]
                ))
            }
        }
        records.sort { $0.value.startedAt < $1.value.startedAt }
        guard !records.isEmpty else { return nil }
        let protectedIDs = Set(
            records.prefix(20).map { $0.value.id }
                + records.suffix(20).map { $0.value.id }
        )
        let middle = records.filter { !protectedIDs.contains($0.value.id) }
        let middleSuccess = middle.first { !Self.isHTTPError($0.value) }
        let anySuccess = records.first { !Self.isHTTPError($0.value) }
        guard let candidate = middleSuccess ?? anySuccess ?? middle.first ?? records.first else {
            return nil
        }
        return (candidate.entry, candidate.record)
    }

    private static func isHTTPError(_ record: PluginConsoleHTTPRecord) -> Bool {
        record.error != nil
            || (record.statusCode.map { !(200...399).contains($0) } ?? false)
    }

    @MainActor
    private func removeConsoleHTTPRecord(id: UUID) {
        for entryIndex in consoleBuffer.indices {
            guard let recordIndex = consoleBuffer[entryIndex].httpRecords.firstIndex(where: {
                $0.id == id
            }) else { continue }
            consoleBuffer[entryIndex].httpRecords.remove(at: recordIndex)
            consoleBuffer[entryIndex].omittedHTTPRecordCount += 1
            return
        }
    }

    private enum DiagnosticBodyLocation {
        case entryRequest(Int)
        case entryResponse(Int)
        case httpRequest(entry: Int, record: Int)
        case httpResponse(entry: Int, record: Int)
    }

    private struct DiagnosticBodyCandidate {
        let priority: Int
        let byteCount: Int
        let location: DiagnosticBodyLocation
    }

    @MainActor
    private func enforceDiagnosticBodyLimit(sessionID: UUID) {
        while diagnosticBuffer.bodyBytes > Self.maxDiagnosticBodyBytesPerSession {
            let overage = diagnosticBuffer.bodyBytes - Self.maxDiagnosticBodyBytesPerSession
            guard let candidate = diagnosticBodyCandidates(sessionID: sessionID)
                .filter({ $0.byteCount > Self.minimumRetainedBodyBytes })
                .min(by: { lhs, rhs in
                    lhs.priority == rhs.priority
                        ? lhs.byteCount > rhs.byteCount
                        : lhs.priority < rhs.priority
                }) else { break }
            let byteLimit = max(
                Self.minimumRetainedBodyBytes,
                candidate.byteCount - overage
            )
            let omitted = truncateDiagnosticBody(
                at: candidate.location,
                byteLimit: byteLimit
            )
            guard omitted > 0 else { break }
            var summary = omissionSummaries[sessionID] ?? PluginConsoleOmissionSummary()
            summary.bodyTruncationCount += 1
            summary.bodyOmittedByteCount += omitted
            omissionSummaries[sessionID] = summary
        }
    }

    @MainActor
    private func diagnosticBodyCandidates(
        sessionID: UUID
    ) -> [DiagnosticBodyCandidate] {
        var candidates: [DiagnosticBodyCandidate] = []
        for entryIndex in diagnosticBuffer.newestFirst {
            let entry = diagnosticBuffer[entryIndex]
            guard entry.diagnosticSessionID == sessionID else { continue }
            let nonInvocationPriority = entry.kind == .invocation ? 1 : 0
            if let request = entry.requestBody {
                candidates.append(.init(
                    priority: entry.kind == .invocation ? 2 : nonInvocationPriority,
                    byteCount: request.utf8.count,
                    location: .entryRequest(entryIndex)
                ))
            }
            if let response = entry.responseBody {
                candidates.append(.init(
                    priority: nonInvocationPriority,
                    byteCount: response.utf8.count,
                    location: .entryResponse(entryIndex)
                ))
            }
            for recordIndex in entry.httpRecords.indices {
                let record = entry.httpRecords[recordIndex]
                if let body = record.body {
                    candidates.append(.init(
                        priority: entry.kind == .invocation ? 2 : nonInvocationPriority,
                        byteCount: body.utf8.count,
                        location: .httpRequest(entry: entryIndex, record: recordIndex)
                    ))
                }
                if let response = record.responseBody {
                    candidates.append(.init(
                        priority: nonInvocationPriority,
                        byteCount: response.utf8.count,
                        location: .httpResponse(entry: entryIndex, record: recordIndex)
                    ))
                }
            }
        }
        return candidates
    }

    @MainActor
    private func truncateDiagnosticBody(
        at location: DiagnosticBodyLocation,
        byteLimit: Int
    ) -> Int {
        func truncated(_ text: String) -> (value: String, omitted: Int) {
            // Diagnostic bodies were redacted before insertion. Shrinking the
            // buffer must not rerun the redactor over the retained megabytes.
            let value = SupportDiagnosticSanitizer.truncate(text, limit: byteLimit)
            return (value, max(0, text.utf8.count - value.utf8.count))
        }

        switch location {
        case .entryRequest(let entryIndex):
            guard let text = diagnosticBuffer[entryIndex].requestBody else { return 0 }
            let result = truncated(text)
            diagnosticBuffer[entryIndex].requestBody = result.value
            mirrorEntryBody(
                id: diagnosticBuffer[entryIndex].id,
                requestBody: result.value
            )
            return result.omitted
        case .entryResponse(let entryIndex):
            guard let text = diagnosticBuffer[entryIndex].responseBody else { return 0 }
            let result = truncated(text)
            diagnosticBuffer[entryIndex].responseBody = result.value
            mirrorEntryBody(
                id: diagnosticBuffer[entryIndex].id,
                responseBody: result.value
            )
            return result.omitted
        case .httpRequest(let entryIndex, let recordIndex):
            guard let text = diagnosticBuffer[entryIndex].httpRecords[recordIndex].body else {
                return 0
            }
            let result = truncated(text)
            let recordID = diagnosticBuffer[entryIndex].httpRecords[recordIndex].id
            diagnosticBuffer[entryIndex].httpRecords[recordIndex].body = result.value
            diagnosticBuffer[entryIndex].httpRecords[recordIndex].bodyWasTruncated = true
            mirrorHTTPBody(id: recordID, requestBody: result.value)
            return result.omitted
        case .httpResponse(let entryIndex, let recordIndex):
            guard let text = diagnosticBuffer[entryIndex].httpRecords[recordIndex].responseBody else {
                return 0
            }
            let result = truncated(text)
            let recordID = diagnosticBuffer[entryIndex].httpRecords[recordIndex].id
            diagnosticBuffer[entryIndex].httpRecords[recordIndex].responseBody = result.value
            diagnosticBuffer[entryIndex].httpRecords[recordIndex].responseBodyWasTruncated = true
            mirrorHTTPBody(id: recordID, responseBody: result.value)
            return result.omitted
        }
    }

    @MainActor
    private func mirrorEntryBody(
        id: UUID,
        requestBody: String? = nil,
        responseBody: String? = nil
    ) {
        guard let index = consoleSlots[id] else { return }
        if let requestBody { consoleBuffer[index].requestBody = requestBody }
        if let responseBody { consoleBuffer[index].responseBody = responseBody }
    }

    @MainActor
    private func mirrorHTTPBody(
        id: UUID,
        requestBody: String? = nil,
        responseBody: String? = nil
    ) {
        for entryIndex in consoleBuffer.indices {
            guard let recordIndex = consoleBuffer[entryIndex].httpRecords.firstIndex(where: {
                $0.id == id
            }) else { continue }
            if let requestBody {
                consoleBuffer[entryIndex].httpRecords[recordIndex].body = requestBody
                consoleBuffer[entryIndex].httpRecords[recordIndex].bodyWasTruncated = true
            }
            if let responseBody {
                consoleBuffer[entryIndex].httpRecords[recordIndex].responseBody = responseBody
                consoleBuffer[entryIndex].httpRecords[recordIndex].responseBodyWasTruncated = true
            }
            return
        }
    }

    @MainActor
    private func recordDiagnosticOmission(_ entry: PluginConsoleEntry) {
        guard let sessionID = entry.diagnosticSessionID else { return }
        var summary = omissionSummaries[sessionID] ?? PluginConsoleOmissionSummary()
        switch entry.kind {
        case .invocation:
            summary.entryCount += 1
        case .playerLog:
            summary.playerLogEntryCount += 1
        case .highFrequency:
            summary.highFrequencyEntryCount += 1
        }
        let omittedBodyBytes = Self.entryBodyByteCount(entry)
        if omittedBodyBytes > 0 {
            summary.bodyTruncationCount += 1
            summary.bodyOmittedByteCount += omittedBodyBytes
            compactConsoleEntry(id: entry.id)
        }
        summary.httpRecordCount += entry.httpRecords.count
        omissionSummaries[sessionID] = summary
    }

    private static func entryBodyByteCount(_ entry: PluginConsoleEntry) -> Int {
        (entry.requestBody?.utf8.count ?? 0)
            + (entry.responseBody?.utf8.count ?? 0)
            + entry.httpRecords.reduce(0) { total, record in
                total
                    + (record.body?.utf8.count ?? 0)
                    + (record.responseBody?.utf8.count ?? 0)
            }
    }

    @MainActor
    private func compactConsoleEntry(id: UUID) {
        guard let index = consoleSlots[id] else { return }
        consoleBuffer[index].requestBody = nil
        consoleBuffer[index].responseBody = nil
        for recordIndex in consoleBuffer[index].httpRecords.indices {
            consoleBuffer[index].httpRecords[recordIndex].body = nil
            consoleBuffer[index].httpRecords[recordIndex].bodyWasTruncated = true
            consoleBuffer[index].httpRecords[recordIndex].responseBody = nil
            consoleBuffer[index].httpRecords[recordIndex].responseBodyWasTruncated = true
        }
    }
}
