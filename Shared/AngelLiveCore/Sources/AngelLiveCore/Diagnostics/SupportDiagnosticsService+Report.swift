import Foundation

extension SupportDiagnosticsService {
    nonisolated private static let maximumReportBytes = 16 * 1_024 * 1_024
    nonisolated private static let reportLimitHeadroom = 1_024

    nonisolated static func makePreviewText(from fullText: String, maxBytes: Int) -> (text: String, isTruncated: Bool) {
        guard fullText.utf8.count > maxBytes else { return (fullText, false) }
        let prefix = SupportDiagnosticSanitizer.characterPrefix(of: fullText, maxBytes: maxBytes)
        if let newline = prefix.lastIndex(where: \.isNewline) {
            return (String(prefix[...newline]), true)
        }
        return (String(prefix), true)
    }

    nonisolated static func renderReportText(for report: SupportDiagnosticReport) -> String {
        let dateFormatter = ISO8601DateFormatter()
        dateFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var lines = [
            "AngelLive 支持诊断报告",
            "架构版本：\(report.schemaVersion)",
            "会话：\(report.sessionID.uuidString)",
            "开始：\(dateFormatter.string(from: report.startedAt))",
            "结束：\(dateFormatter.string(from: report.endedAt))",
            "应用版本：\(report.appVersion) (\(report.build))",
            "系统：\(report.hostPlatform) · \(report.operatingSystem)"
        ]
        lines += SupportDiagnosticReportSummary.lines(for: report)
        if report.entries.isEmpty {
            lines += ["", "调用详情", "未记录插件调用或 HTTP 请求。"]
        } else {
            let groups: [(String, [SupportDiagnosticPluginEntry])] = [
                ("业务调用与 HTTP 详情", report.entries.filter { $0.kind == nil || $0.kind == .invocation }),
                ("播放器日志（独立保留；不代表用户操作）", report.entries.filter { $0.kind == .playerLog }),
                ("弹幕帧与定时调用摘要", report.entries.filter { $0.kind == .highFrequency })
            ]
            for (title, entries) in groups where !entries.isEmpty {
                lines += ["", title]
                for entry in entries {
                    lines.append("[\(dateFormatter.string(from: entry.timestamp))] 来源=\(entry.pluginID)\(entry.pluginVersion.map { " version=\($0)" } ?? "") method=\(entry.method) 结果=\(SupportDiagnosticReportSummary.status(entry)) id=\(entry.id.uuidString)\(entry.operationID.map { " operation=\($0.uuidString)" } ?? "")\(entry.duration.map { " duration=\(Self.durationText($0))" } ?? "")")
                    if let request = entry.requestBody {
                        lines.append(entry.kind == .playerLog ? "  日志位置：\(request)" : "  插件调用参数（凭证已脱敏）：\n\(request)")
                    }
                    if let response = entry.responseBody {
                        lines.append(entry.kind == .playerLog ? "  日志内容：\(response)" : "  插件返回（凭证已脱敏）：\n\(response)")
                    }
                    if let error = entry.errorMessage { lines.append("  错误：\(error)") }
                    if let exception = entry.exception {
                        lines.append("  JS 异常：\(exception.name.map { "\($0): " } ?? "")\(exception.message)")
                        if let stack = exception.stack { lines.append("  JS 堆栈：\(stack)") }
                        if let sourceURL = exception.sourceURL {
                            lines.append("  JS 来源：\(sourceURL)\(exception.line.map { ":\($0)" } ?? "")\(exception.column.map { ":\($0)" } ?? "")")
                        }
                    }
                    for request in entry.httpRecords {
                        lines.append("  [\(dateFormatter.string(from: request.startedAt))] HTTP \(request.method) \(request.url) id=\(request.id.uuidString) association=\(request.association)\(request.statusCode.map { " status=\($0)" } ?? "")\(request.duration.map { " duration=\(Self.durationText($0))" } ?? "")")
                        if !request.headers.isEmpty { lines.append("    请求头：\(Self.formatHeaders(request.headers))") }
                        if let body = request.body { lines.append("    HTTP 请求正文\(Self.bodyNote(kind: request.bodyKind, byteCount: request.bodyByteCount, wasTruncated: request.bodyWasTruncated))：\n\(body)\n    [HTTP 请求正文结束]") }
                        else if request.bodyKind == PluginConsoleBodyKind.omittedSensitive.rawValue { lines.append("    请求体：已因敏感运行时数据省略\(Self.bodyNote(kind: request.bodyKind, byteCount: request.bodyByteCount, wasTruncated: request.bodyWasTruncated))") }
                        if let headers = request.responseHeaders { lines.append("    响应头：\(Self.formatHeaders(headers))") }
                        if let body = request.responseBody { lines.append("    HTTP 响应正文\(Self.bodyNote(kind: request.responseBodyKind, byteCount: request.responseBodyByteCount, wasTruncated: request.responseBodyWasTruncated))：\n\(body)\n    [HTTP 响应正文结束]") }
                        else if request.responseBodyKind == PluginConsoleBodyKind.omittedSensitive.rawValue { lines.append("    响应体：已因敏感运行时数据省略\(Self.bodyNote(kind: request.responseBodyKind, byteCount: request.responseBodyByteCount, wasTruncated: request.responseBodyWasTruncated))") }
                        if let error = request.error { lines.append("    请求错误：\(error)") }
                        if !request.candidateEntryIDs.isEmpty { lines.append("    候选调用：\(request.candidateEntryIDs.map(\.uuidString).joined(separator: ", "))") }
                        if request.omittedRequestHeaderCount > 0 { lines.append("    另有 \(request.omittedRequestHeaderCount) 个请求头未保留。") }
                        if request.omittedResponseHeaderCount > 0 { lines.append("    另有 \(request.omittedResponseHeaderCount) 个响应头未保留。") }
                        if request.omittedCandidateEntryIDCount > 0 { lines.append("    另有 \(request.omittedCandidateEntryIDCount) 个候选调用 ID 未保留。") }
                    }
                    if entry.omittedHTTPRecordCount > 0 { lines.append("  另有 \(entry.omittedHTTPRecordCount) 条 HTTP 记录因数量限制未保留。") }
                }
            }
        }
        return SupportDiagnosticSanitizer.text(lines.joined(separator: "\n"), limit: Self.maximumReportBytes)
    }

    nonisolated private static func formatHeaders(_ headers: [String: String]) -> String {
        headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", ")
    }

    nonisolated private static func durationText(_ duration: TimeInterval) -> String {
        String(format: "%.3fs", duration)
    }

    nonisolated private static func bodyNote(kind: String?, byteCount: Int?, wasTruncated: Bool) -> String {
        var notes: [String] = []
        if wasTruncated { notes.append("已截断") }
        if let byteCount { notes.append("原始 \(byteCount) 字节") }
        if kind == PluginConsoleBodyKind.binary.rawValue { notes.append("二进制内容") }
        return notes.isEmpty ? "" : " [\(notes.joined(separator: "；"))]"
    }

    nonisolated static func sanitize(_ entry: PluginConsoleEntry) -> SupportDiagnosticPluginEntry {
        SupportDiagnosticPluginEntry(
            id: entry.id,
            pluginID: SupportDiagnosticSanitizer.text(entry.tag),
            pluginVersion: entry.pluginVersion.map { SupportDiagnosticSanitizer.text($0) },
            method: SupportDiagnosticSanitizer.text(entry.method),
            timestamp: entry.timestamp,
            status: statusText(entry.status),
            duration: entry.duration,
            requestBody: entry.requestBody.map { SupportDiagnosticSanitizer.body($0) },
            responseBody: entry.responseBody.map { SupportDiagnosticSanitizer.body($0) },
            errorMessage: entry.errorMessage.map { SupportDiagnosticSanitizer.text($0) },
            exception: entry.exception.map(sanitize),
            operationID: entry.operationID,
            httpRecords: entry.httpRecords.map(sanitize),
            omittedHTTPRecordCount: entry.omittedHTTPRecordCount,
            kind: entry.kind
        )
    }

    nonisolated private static func sanitize(_ record: PluginConsoleHTTPRecord) -> SupportDiagnosticHTTPRecord {
        SupportDiagnosticHTTPRecord(
            id: record.id,
            startedAt: record.startedAt,
            url: SupportDiagnosticSanitizer.url(record.url),
            method: SupportDiagnosticSanitizer.text(record.method),
            headers: SupportDiagnosticSanitizer.headers(record.headers),
            body: record.body.map { SupportDiagnosticSanitizer.body($0) },
            bodyKind: record.bodyKind?.rawValue,
            bodyByteCount: record.bodyByteCount,
            bodyWasTruncated: record.bodyWasTruncated,
            statusCode: record.statusCode,
            responseHeaders: record.responseHeaders.map(SupportDiagnosticSanitizer.headers),
            responseBody: record.responseBody.map { SupportDiagnosticSanitizer.body($0) },
            responseBodyKind: record.responseBodyKind?.rawValue,
            responseBodyByteCount: record.responseBodyByteCount,
            responseBodyWasTruncated: record.responseBodyWasTruncated,
            error: record.error.map { SupportDiagnosticSanitizer.text($0) },
            duration: record.duration,
            association: record.association.rawValue,
            candidateEntryIDs: record.candidateEntryIDs,
            omittedRequestHeaderCount: record.omittedRequestHeaderCount,
            omittedResponseHeaderCount: record.omittedResponseHeaderCount,
            omittedCandidateEntryIDCount: record.omittedCandidateEntryIDCount
        )
    }

    nonisolated private static func sanitize(_ exception: LiveParseJSExceptionSnapshot) -> SupportDiagnosticException {
        SupportDiagnosticException(
            name: exception.name.map { SupportDiagnosticSanitizer.text($0, limit: 256) },
            message: SupportDiagnosticSanitizer.text(exception.message),
            stack: exception.stack.map { SupportDiagnosticSanitizer.text($0) },
            sourceURL: exception.sourceURL.map { SupportDiagnosticSanitizer.url($0) },
            line: exception.line,
            column: exception.column
        )
    }

    nonisolated private static func statusText(_ status: PluginConsoleEntryStatus) -> String {
        switch status {
        case .loading: "loading"
        case .success: "success"
        case .error: "error"
        }
    }

    nonisolated static func buildBoundedReport(
        _ report: SupportDiagnosticReport
    ) throws -> (report: SupportDiagnosticReport, encodedData: Data) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var bounded = report
        var droppedEntries = 0
        var trimmedBodyCount = 0
        while true {
            let data = try encoder.encode(bounded)
            if data.count <= Self.maximumReportBytes - Self.reportLimitHeadroom {
                if droppedEntries == 0 && trimmedBodyCount == 0 { return (bounded, data) }
                break
            }

            // Keep invocation inputs, response identity/status and the recording's beginning.
            // Only at the total cap shorten the largest response, with an inline byte-count marker.
            if let location = largestResponse(in: bounded), location.bytes > 4_096 {
                if let httpIndex = location.httpIndex,
                   let body = bounded.entries[location.entryIndex].httpRecords[httpIndex].responseBody {
                    bounded.entries[location.entryIndex].httpRecords[httpIndex].responseBody =
                        SupportDiagnosticSanitizer.body(body, limit: 4_096)
                    bounded.entries[location.entryIndex].httpRecords[httpIndex].responseBodyWasTruncated = true
                } else if let body = bounded.entries[location.entryIndex].responseBody {
                    bounded.entries[location.entryIndex].responseBody = SupportDiagnosticSanitizer.body(body, limit: 4_096)
                }
                trimmedBodyCount += 1
            } else if !bounded.entries.isEmpty {
                let firstBusinessID = bounded.entries.first { $0.kind == nil || $0.kind == .invocation }?.id
                let index = bounded.entries.firstIndex { $0.kind == .playerLog || $0.kind == .highFrequency }
                    ?? bounded.entries.firstIndex { $0.id != firstBusinessID && !SupportDiagnosticReportSummary.hasFailure($0) }
                    ?? (bounded.entries.count > 1 ? 1 : 0)
                bounded.entries.remove(at: index)
                droppedEntries += 1
            } else {
                throw SupportDiagnosticsError.reportTooLarge
            }
        }
        if trimmedBodyCount > 0 {
            bounded.limitations.append("报告总量达到 \(Self.maximumReportBytes) 字节上限；\(trimmedBodyCount) 段响应正文已缩短，正文内标明原始字节数与截断。调用参数、状态和关联仍保留。")
        }
        if droppedEntries > 0 {
            bounded.limitations.append("报告 JSON 总量上限为 \(Self.maximumReportBytes) 字节；另有 \(droppedEntries) 条记录未持久化。优先保留业务起点和失败记录。")
        }
        let data = try encoder.encode(bounded)
        guard data.count <= Self.maximumReportBytes else {
            throw SupportDiagnosticsError.reportTooLarge
        }
        return (bounded, data)
    }

    nonisolated private static func largestResponse(in report: SupportDiagnosticReport) -> (entryIndex: Int, httpIndex: Int?, bytes: Int)? {
        var largest: (entryIndex: Int, httpIndex: Int?, bytes: Int)?
        for (entryIndex, entry) in report.entries.enumerated() {
            let bytes = entry.responseBody?.utf8.count ?? 0
            if bytes > (largest?.bytes ?? 0) { largest = (entryIndex, nil, bytes) }
            for (httpIndex, record) in entry.httpRecords.enumerated() {
                let bytes = record.responseBody?.utf8.count ?? 0
                if bytes > (largest?.bytes ?? 0) { largest = (entryIndex, httpIndex, bytes) }
            }
        }
        return largest
    }
}
