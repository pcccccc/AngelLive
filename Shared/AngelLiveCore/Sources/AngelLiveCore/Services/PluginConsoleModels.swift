import Foundation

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
