import Foundation

/// Associates work started by the support flow with plugin and HTTP diagnostics.
public enum SupportDiagnosticContext {
    @TaskLocal public static var operationID: UUID?
}

public enum SupportDiagnosticAction: String, Codable, Sendable, CaseIterable {
    case openedHome
    case openedPlatform
    case openedFavorites
    case openedSearch
    case openedHistory
    case openedSettings
    case searched
    case openedRoom
    case closedRoom
    case playbackConfigured
    case retriedPlayback
    case selectedQuality
    case selectedLine
    case enteredBackground
    case returnedForeground
    case openedPluginManagement
    case openedAccountManagement

    public var title: String {
        switch self {
        case .openedHome: "打开首页"
        case .openedPlatform: "打开平台"
        case .openedFavorites: "打开收藏"
        case .openedSearch: "打开搜索"
        case .openedHistory: "打开历史记录"
        case .openedSettings: "打开设置"
        case .searched: "搜索"
        case .openedRoom: "打开直播间"
        case .closedRoom: "离开直播间"
        case .playbackConfigured: "配置播放线路与清晰度"
        case .retriedPlayback: "重试播放"
        case .selectedQuality: "选择清晰度"
        case .selectedLine: "选择线路"
        case .enteredBackground: "进入后台"
        case .returnedForeground: "返回前台"
        case .openedPluginManagement: "打开插件管理"
        case .openedAccountManagement: "打开账号管理"
        }
    }
}

public struct SupportDiagnosticActionRecord: Codable, Sendable, Identifiable {
    public let id: UUID
    public let action: SupportDiagnosticAction
    public let timestamp: Date
    public let context: [String: String]
    public let operationID: UUID
}

public struct SupportDiagnosticHTTPRecord: Codable, Sendable, Identifiable {
    public let id: UUID
    public let startedAt: Date
    public let url: String
    public let method: String
    public let headers: [String: String]
    public let body: String?
    public let bodyKind: String?
    public let bodyByteCount: Int?
    public let bodyWasTruncated: Bool
    public let statusCode: Int?
    public let responseHeaders: [String: String]?
    public var responseBody: String?
    public let responseBodyKind: String?
    public let responseBodyByteCount: Int?
    public var responseBodyWasTruncated: Bool
    public let error: String?
    public let duration: TimeInterval?
    public let association: String
    public let candidateEntryIDs: [UUID]
    public let omittedRequestHeaderCount: Int
    public let omittedResponseHeaderCount: Int
    public let omittedCandidateEntryIDCount: Int
}

public struct SupportDiagnosticException: Codable, Sendable {
    public let name: String?
    public let message: String
    public let stack: String?
    public let sourceURL: String?
    public let line: Int?
    public let column: Int?
}

public struct SupportDiagnosticPluginEntry: Codable, Sendable, Identifiable {
    public let id: UUID
    public let pluginID: String
    public let pluginVersion: String?
    public let method: String
    public let timestamp: Date
    public let status: String
    public let duration: TimeInterval?
    public let requestBody: String?
    public var responseBody: String?
    public let errorMessage: String?
    public let exception: SupportDiagnosticException?
    public let operationID: UUID?
    public var httpRecords: [SupportDiagnosticHTTPRecord]
    public var omittedHTTPRecordCount: Int
    /// Absent in schema 1 reports; their mixed log source cannot be reconstructed reliably.
    public var kind: PluginConsoleEntryKind? = nil
}

public struct SupportDiagnosticFailureSummary: Codable, Sendable {
    public let title: String
    public let message: String
    public let detail: String?
}

public struct SupportDiagnosticReport: Codable, Sendable {
    public static let currentSchemaVersion = 2

    public let schemaVersion: Int
    public let sessionID: UUID
    public let startedAt: Date
    public let endedAt: Date
    public let appVersion: String
    public let build: String
    public let operatingSystem: String
    public let hostPlatform: String
    public var userDescription: String?
    public let actions: [SupportDiagnosticActionRecord]
    public var entries: [SupportDiagnosticPluginEntry]
    public let failure: SupportDiagnosticFailureSummary?
    /// Explicitly lists unavailable or bounded data so a missing record is not mistaken for success.
    public var limitations: [String]
    /// Captured when recording starts. Older reports did not collect this information.
    public var environment: [String: String]? = nil
}

public struct SupportDiagnosticPreparedExport: Sendable, Equatable {
    public let reportRevision: UInt64
    public let fullText: String
    public let previewText: String
    public let isPreviewTruncated: Bool
    public let totalByteCount: Int
    public let fileURL: URL?
    public let exportErrorMessage: String?
}

/// Best-effort redaction for support artifacts. It deliberately preserves useful error codes and
/// messages, but callers must omit values from runtime APIs that are known to be sensitive.
public enum SupportDiagnosticSanitizer {
    public static let maximumBodyBytes = 1_048_576
    private static let sensitiveKeyRegex = try! NSRegularExpression(
        pattern: #"(?i)(authorization|proxy-authorization|cookie|set-cookie|token|jwt|password|passwd|secret|session|csrf|api[_-]?key|credential|signature|(?:^|[_-])(?:auth|sign|sig)(?:$|[_-]))"#
    )
    private static let embeddedURLRegex = try! NSRegularExpression(
        pattern: #"https?://[^\s\"'<>]+"#, options: [.caseInsensitive]
    )
    private static let credentialRegexes = (
        header: try! NSRegularExpression(pattern: #"(?im)^\s*((?:proxy-)?authorization|set-cookie|cookie)\s*:\s*[^\r\n]*"#),
        authorization: try! NSRegularExpression(pattern: #"(?i)\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]+"#),
        assignment: try! NSRegularExpression(
            pattern: #"(?i)\b((?:authorization|cookie|token|jwt|password|passwd|secret|session|csrf|api[_-]?key|credential))\s*([:=])\s*(?:\"[^\"]*\"|'[^']*'|[^\s,;&\"'<>}\]]+)"#
        )
    )

    public static func text(_ value: String, limit: Int = 16_384) -> String {
        let jsonSanitized = SupportDiagnosticBodyRedactor.redact(
            value,
            isSensitiveKey: isSensitiveKey,
            sanitizeString: { redactCredentials(in: sanitizeEmbeddedURLs($0)) }
        )
        let urlSanitized = sanitizeEmbeddedURLs(jsonSanitized)
        let credentialSanitized = redactCredentials(in: urlSanitized)
        return truncate(credentialSanitized, limit: limit)
    }

    public static func headers(_ values: [String: String]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: values.map { key, value in
            (key, isSensitiveKey(key) ? "<redacted>" : text(value))
        })
    }

    public static func url(_ value: String) -> String {
        // Preserve query order, percent encoding and all ordinary reproduction inputs.
        // URLComponents.string would normalize the original request spelling.
        let withoutUserInfo = redactMalformedUserInfo(value)
        let parts = withoutUserInfo.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let fragment = parts.count == 2 ? "#" + redactURLParameters(parts[1]) : ""
        guard let base = parts.first else { return withoutUserInfo }
        guard let queryIndex = base.firstIndex(of: "?") else { return String(base) + fragment }
        return String(base[...queryIndex]) + redactURLParameters(base[base.index(after: queryIndex)...]) + fragment
    }

    private static func redactURLParameters(_ value: Substring) -> String {
        value.split(separator: "&", omittingEmptySubsequences: false).map { component -> String in
            let pair = component.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = String(pair[0])
            return isSensitiveKey(key.removingPercentEncoding ?? key) ? "\(key)=<redacted>" : String(component)
        }.joined(separator: "&")
    }

    public static func body(_ value: String, limit: Int = maximumBodyBytes) -> String {
        text(value, limit: limit)
    }

    private static func isSensitiveKey(_ key: String) -> Bool {
        sensitiveKeyRegex.firstMatch(in: key, range: NSRange(key.startIndex..., in: key)) != nil
    }

    private static func sanitizeEmbeddedURLs(_ value: String) -> String {
        guard value.utf8.contains(58), value.range(of: "://", options: .literal) != nil else { return value }
        let range = NSRange(value.startIndex..., in: value)
        let matches = embeddedURLRegex.matches(in: value, range: range).reversed()
        var result = value
        for match in matches {
            guard let swiftRange = Range(match.range, in: result) else { continue }
            let original = String(result[swiftRange])
            let sanitized = url(original)
            if sanitized != original { result.replaceSubrange(swiftRange, with: sanitized) }
        }
        return result
    }

    private static func redactCredentials(in value: String) -> String {
        var result = value
        func replace(_ regex: NSRegularExpression, with template: String) {
            let range = NSRange(result.startIndex..., in: result)
            guard regex.firstMatch(in: result, range: range) != nil else { return }
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: template)
        }

        let hasColon = value.utf8.contains(58)
        if hasColon { replace(credentialRegexes.header, with: "$1: <redacted>") }
        // Bearer and Basic allow any regex whitespace, including tabs and Unicode spaces.
        if (result.utf8.contains(66) || result.utf8.contains(98)),
           result.unicodeScalars.contains(where: { $0.properties.isWhitespace }) {
            replace(credentialRegexes.authorization, with: "$1 <redacted>")
        }
        if hasColon || result.utf8.contains(61) { replace(credentialRegexes.assignment, with: "$1$2<redacted>") }
        return result
    }

    private static func redactMalformedUserInfo(_ base: String) -> String {
        guard let schemeRange = base.range(of: "://") else { return base }
        let authorityStart = schemeRange.upperBound
        let authorityEnd = base[authorityStart...].firstIndex(where: { "/?#".contains($0) }) ?? base.endIndex
        guard let at = base[authorityStart..<authorityEnd].lastIndex(of: "@") else { return base }
        return String(base[..<authorityStart]) + String(base[base.index(after: at)...])
    }

    static func truncate(_ value: String, limit: Int) -> String {
        let byteLimit = max(0, limit)
        let bytes = value.utf8.count
        guard bytes > byteLimit else { return value }

        let marker = "[已截断；脱敏后原始内容 \(bytes) 字节]"
        let prefixLimit = max(0, byteLimit - marker.utf8.count)
        return String(characterPrefix(of: value, maxBytes: prefixLimit)) + marker
    }

    static func characterPrefix(of value: String, maxBytes: Int) -> Substring {
        let utf8 = value.utf8
        var cut = utf8.index(utf8.startIndex, offsetBy: min(utf8.count, max(0, maxBytes)))
        while cut > utf8.startIndex, cut.samePosition(in: value) == nil {
            utf8.formIndex(before: &cut)
        }
        return value[..<cut]
    }
}

public enum SupportDiagnosticsError: LocalizedError {
    case noReport
    case reportTooLarge

    public var errorDescription: String? {
        switch self {
        case .noReport: "暂无可导出的诊断报告。"
        case .reportTooLarge: "诊断报告超过安全的本地缓存上限。"
        }
    }
}
