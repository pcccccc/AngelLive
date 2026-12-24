import Foundation

enum SensitivePluginHTTPConsoleSummary {
    /// Manual API credential validation may expose an upstream error reason,
    /// never the complete response, request headers, or echoed candidate token.
    static func loginFailureBody(statusCode: Int, body: String?, token: String) -> String? {
        loginFailureBody(statusCode: statusCode, body: body, secrets: [token])
    }

    static func loginFailureBody(statusCode: Int, body: String?, secrets: [String]) -> String? {
        guard (400...599).contains(statusCode) else { return nil }
        guard let body, body.utf8.count <= 65_536,
              let data = body.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return "<login error response omitted: not a bounded JSON object>"
        }
        let fields: Set<String> = ["status", "code", "error", "error_description", "message", "reason", "detail", "description"]
        let secrets = Set(secrets.flatMap { secret in
            let raw = secret.trimmingCharacters(in: .whitespacesAndNewlines)
            return [raw, raw.split(whereSeparator: \.isWhitespace).last.map(String.init) ?? raw]
        }.filter { !$0.isEmpty }).sorted { $0.count > $1.count }

        func sanitize(_ value: Any, depth: Int) -> Any? {
            guard depth < 4 else { return nil }
            if let dictionary = value as? [String: Any] {
                return dictionary.reduce(into: [String: Any]()) { result, item in
                    let key = item.key.lowercased()
                    if fields.contains(key), let safe = sanitize(item.value, depth: depth + 1) { result[key] = safe }
                }
            }
            if let text = value as? String {
                var safe = redactedText(text)
                for secret in secrets {
                    safe = safe.replacingOccurrences(of: secret, with: "<redacted>")
                    if let encoded = secret.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                        safe = safe.replacingOccurrences(of: encoded, with: "<redacted>")
                    }
                }
                safe = safe.replacingOccurrences(of: #"(?i)\b(Bearer|OAuth)\s+[A-Za-z0-9._~+/=-]+"#,
                                                 with: "$1 <redacted>", options: .regularExpression)
                return String(safe.prefix(1_000))
            }
            return value is NSNumber ? value : nil
        }
        let summary = sanitize(object, depth: 0) as? [String: Any] ?? [:]
        guard !summary.isEmpty,
              let encoded = try? JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys]),
              let text = String(data: encoded, encoding: .utf8) else {
            return "<login error response has no diagnostic fields>"
        }
        return String(text.prefix(2_000))
    }

    static func responseBody(
        requestContainsCookieHeader: Bool? = nil
    ) -> String? {
        var summary: [String: Any] = [:]
        if let requestContainsCookieHeader {
            summary["request"] = [
                "cookieHeader": requestContainsCookieHeader ? "attached" : "missing"
            ]
        }

        guard !summary.isEmpty else { return nil }
        guard let encoded = try? JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys]) else {
            return nil
        }
        return String(data: encoded, encoding: .utf8)
    }

    static func containsCookieHeader(_ header: String?) -> Bool {
        header?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    static func cookieHeaderDiagnostics(_ header: String?) -> String {
        guard let header, !header.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "missing"
        }
        let pairs = header.split(separator: ";", omittingEmptySubsequences: true).compactMap { component -> String? in
            let raw = component.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let separator = raw.firstIndex(of: "=") else { return nil }
            let name = String(raw[..<separator]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(raw[raw.index(after: separator)...])
            guard !name.isEmpty else { return nil }
            return "\(name){length=\(value.utf8.count),fingerprint=\(String(value.md5.prefix(12)))}"
        }
        return pairs.isEmpty ? "present(unparseable)" : pairs.joined(separator: ", ")
    }

    static func redactedHeaders(_ headers: [String: String]) -> String {
        guard !headers.isEmpty else { return "{}" }
        let sanitized = headers.reduce(into: [String: String]()) { result, item in
            let key = item.key.lowercased()
            if key == "cookie" {
                result[item.key] = cookieHeaderDiagnostics(item.value)
            } else if key == "set-cookie" {
                result[item.key] = "present{length=\(item.value.utf8.count),fingerprint=\(String(item.value.md5.prefix(12)))}"
            } else if isSensitiveHeaderKey(key) {
                result[item.key] = "<redacted>"
            } else {
                result[item.key] = item.value
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: sanitized, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8) else {
            return "<unavailable>"
        }
        return string
    }

    static func redactedBody(_ rawBody: String?) -> String {
        guard let rawBody else { return "<non-UTF8 or empty>" }
        guard let data = rawBody.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else {
            return redactFormEncodedSecrets(in: rawBody)
        }
        let sanitized = redactJSONObject(object)
        guard JSONSerialization.isValidJSONObject(sanitized),
              let encoded = try? JSONSerialization.data(
                withJSONObject: sanitized,
                options: [.prettyPrinted, .sortedKeys]
              ),
              let string = String(data: encoded, encoding: .utf8) else {
            return "<JSON serialization unavailable>"
        }
        return string
    }

    static func redactedURL(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return "\(url.scheme ?? "?")://\(url.host ?? "?")\(url.path)"
        }
        let queryNames = components.queryItems?.map(\.name) ?? []
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        let base = components.string ?? "\(url.scheme ?? "?")://\(url.host ?? "?")\(url.path)"
        return queryNames.isEmpty ? base : "\(base)?<keys:\(queryNames.joined(separator: ","))>"
    }

    static func redactedText(_ value: String) -> String {
        redactFormEncodedSecrets(in: value)
    }

    private static func redactJSONObject(_ value: Any, key: String? = nil) -> Any {
        if let key, isSensitiveKey(key) { return "<redacted>" }
        if let dictionary = value as? [String: Any] {
            return dictionary.reduce(into: [String: Any]()) { result, item in
                result[item.key] = redactJSONObject(item.value, key: item.key)
            }
        }
        if let array = value as? [Any] {
            return array.map { redactJSONObject($0) }
        }
        if let string = value as? String {
            return redactFormEncodedSecrets(in: string)
        }
        return value
    }

    private static func isSensitiveHeaderKey(_ key: String) -> Bool {
        key == "authorization"
            || key == "proxy-authorization"
            || key.contains("auth")
            || key.contains("credential")
            || key.contains("csrf")
            || key.contains("vault")
            || key.contains("token")
            || key.contains("secret")
            || key.contains("session")
            || key.contains("ticket")
            || key.contains("signature")
    }

    private static func isSensitiveKey(_ rawKey: String) -> Bool {
        let key = rawKey.lowercased()
        if key == "code" || key == "uid" || key == "user_id" || key == "userid" {
            return true
        }
        return [
            "cookie", "token", "ticket", "credential", "password", "secret",
            "captcha", "mobile", "phone", "passport", "session", "verify",
            "qrcode", "qr_code", "qrcontent", "qr_content"
        ].contains { key.contains($0) }
    }

    private static func redactFormEncodedSecrets(in value: String) -> String {
        let pattern = #"(?i)(cookie|token|ticket|credential|password|secret|captcha|mobile|phone|passport|session|verify|code)=([^&\s]+)"#
        return value.replacingOccurrences(
            of: pattern,
            with: "$1=<redacted>",
            options: .regularExpression
        )
    }
}

#if DEBUG
extension JSRuntime {
    /// Bound `#if DEBUG` stdout body logs so multi-megabyte responses cannot
    /// emit single-line megabyte prints to Xcode/CI stdout pipes. Diagnostic
    /// capture still inspects raw response data via `logHTTPRecord`.
    static let maximumDebugHTTPResponseBodyBytes = 4_096

    static func debugHTTPResponseBody(
        data: Data,
        parentSensitive: Bool,
        loginDiagnosticSecrets: [String],
        authorizationSecrets: [String],
        requestHeaders: [String: String],
        responseHeaders: [String: String]
    ) -> String {
        let sensitiveHeaders: Set<String> = ["cookie", "set-cookie", "authorization", "proxy-authorization"]
        if parentSensitive || !loginDiagnosticSecrets.isEmpty || !authorizationSecrets.isEmpty
            || requestHeaders.keys.contains(where: { sensitiveHeaders.contains($0.lowercased()) })
            || responseHeaders.keys.contains(where: { sensitiveHeaders.contains($0.lowercased()) }) {
            return "<redacted sensitive response, bytes=\(data.count)>"
        }
        if let text = String(data: data, encoding: .utf8) {
            let redacted = LiveParsePluginManager.redactedMediaTransformConsoleText(text)
            if redacted.utf8.count > maximumDebugHTTPResponseBodyBytes {
                let prefix = SupportDiagnosticSanitizer.characterPrefix(
                    of: redacted,
                    maxBytes: maximumDebugHTTPResponseBodyBytes
                )
                return "body=\(prefix)... <truncated, bytes=\(data.count)>"
            }
            return "body=\(redacted)"
        }
        let base64 = data.base64EncodedString()
        if base64.utf8.count > maximumDebugHTTPResponseBodyBytes {
            let prefix = base64.prefix(maximumDebugHTTPResponseBodyBytes)
            return "bodyBase64=\(prefix)... <truncated, bytes=\(data.count)>"
        }
        return "bodyBase64=\(base64)"
    }
}
#endif

extension JSRuntime {
    /// 必须在 JavaScriptCore 串行队列调用。
    func makeHTTPConsoleContext(currentDiagnosticSessionID: UUID?) -> PluginConsoleHTTPContext {
        if let currentInvocationContext {
            return PluginConsoleHTTPContext(
                parentEntryID: currentInvocationContext.entryID,
                association: .exact,
                candidateEntryIDs: [],
                pluginVersion: currentInvocationContext.pluginVersion,
                diagnosticSessionID: currentInvocationContext.diagnosticSessionID,
                operationID: currentInvocationContext.operationID,
                isDiagnosticCapture: currentInvocationContext.diagnosticSessionID != nil
            )
        }

        let candidates = pendingPromiseConsoleContexts
            .reduce(into: [UUID: PluginConsoleInvocationContext]()) { result, context in
                result[context.entryID] = context
            }
            .values
            .sorted { $0.entryID.uuidString < $1.entryID.uuidString }

        func commonString(_ values: [String?]) -> String? {
            guard let first = values.first ?? nil,
                  values.allSatisfy({ $0 == first }) else { return nil }
            return first
        }
        func commonUUID(_ values: [UUID?]) -> UUID? {
            guard let first = values.first ?? nil,
                  values.allSatisfy({ $0 == first }) else { return nil }
            return first
        }

        let diagnosticSessionID = candidates.isEmpty
            ? currentDiagnosticSessionID
            : commonUUID(candidates.map(\.diagnosticSessionID))
        let isDiagnosticCapture = currentDiagnosticSessionID != nil
            || candidates.contains { $0.diagnosticSessionID != nil }
        let diagnosticSessionIDsForOmission: [UUID]
        if diagnosticSessionID == nil, isDiagnosticCapture {
            diagnosticSessionIDsForOmission = Array(Set(
                candidates.compactMap(\.diagnosticSessionID)
                    + [currentDiagnosticSessionID].compactMap { $0 }
            )).sorted { $0.uuidString < $1.uuidString }
        } else {
            diagnosticSessionIDsForOmission = []
        }
        return PluginConsoleHTTPContext(
            parentEntryID: nil,
            association: candidates.isEmpty ? .unassociated : .uncertain,
            candidateEntryIDs: Array(candidates.map(\.entryID).prefix(64)),
            pluginVersion: commonString(candidates.map(\.pluginVersion)),
            diagnosticSessionID: diagnosticSessionID,
            operationID: commonUUID(candidates.map(\.operationID)),
            omittedCandidateEntryIDCount: max(0, candidates.count - 64),
            isDiagnosticCapture: isDiagnosticCapture,
            diagnosticSessionIDsForOmission: diagnosticSessionIDsForOmission
        )
    }

    /// 将 HTTP 请求/响应记录到开发者控制台
    static func logHTTPRecord(
        console: PluginConsoleService,
        pluginId: String,
        envelope: HostHTTPRequestEnvelope,
        request: URLRequest,
        parentSensitive: Bool,
        consoleContext: PluginConsoleHTTPContext,
        startedAt: Date,
        statusCode: Int?,
        responseHeaders: [String: String]?,
        responseData: Data?,
        requestContainsCookieHeader: Bool?,
        error: String?,
        duration: TimeInterval,
        diagnosticResponseBody: String? = nil
    ) {
        let requestHeaders = request.allHTTPHeaderFields ?? [:]
        let hasProtectedHeader = requestHeaders.keys.contains { key in
            let lowered = key.lowercased()
            return lowered == "cookie" || lowered == "authorization" || lowered == "proxy-authorization"
        }
        let credentialBearing = envelope.authMode == .platformCookie
            || !envelope.cookieInject.isEmpty
            || hasProtectedHeader
        let isDiagnostic = consoleContext.isDiagnosticCapture
        let fullySensitive = parentSensitive
            || envelope.authMode == .loginTransaction
            || (!isDiagnostic && credentialBearing)
        let hasInjectedBody = envelope.cookieInject.contains { $0.target == .body }
        let credentialSecrets = isDiagnostic && credentialBearing && !fullySensitive
            ? requestCredentialSecrets(request: request, envelope: envelope)
            : []
        let safeRequestBody = redactingCredentialLiterals(
            in: request.httpBody,
            secrets: credentialSecrets
        )
        let requestBody = consoleBodySnapshot(
            data: safeRequestBody,
            sensitive: fullySensitive || (isDiagnostic && hasInjectedBody),
            originalByteCount: request.httpBody?.count
        )
        let safeResponseData = redactingCredentialLiterals(
            in: responseData,
            secrets: credentialSecrets
        )
        let responseBody = consoleBodySnapshot(
            data: safeResponseData,
            sensitive: fullySensitive,
            sensitiveSummary: diagnosticResponseBody ?? SensitivePluginHTTPConsoleSummary.responseBody(
                requestContainsCookieHeader: requestContainsCookieHeader
            ),
            textLimit: isDiagnostic ? nil : 2_000,
            originalByteCount: responseData?.count
        )
        let loggedURL: String
        if fullySensitive {
            var components = URLComponents()
            components.scheme = request.url?.scheme
            components.host = request.url?.host
            components.port = request.url?.port
            loggedURL = components.string ?? request.url?.host ?? "<redacted>"
        } else {
            loggedURL = redactingInjectedQueryValues(
                in: request.url?.absoluteString ?? envelope.urlString,
                rules: envelope.cookieInject
            )
        }
        var loggedRequestHeaders = fullySensitive ? [:] : requestHeaders
        if isDiagnostic, !fullySensitive {
            for rule in envelope.cookieInject where rule.target == .header {
                guard let headerName = rule.headerName else { continue }
                for key in loggedRequestHeaders.keys
                    where key.caseInsensitiveCompare(headerName) == .orderedSame {
                    loggedRequestHeaders[key] = "<redacted>"
                }
            }
        }

        let record = PluginConsoleHTTPRecord(
            url: loggedURL,
            method: envelope.method,
            headers: loggedRequestHeaders,
            startedAt: startedAt,
            body: requestBody.text,
            bodyKind: requestBody.kind,
            bodyByteCount: requestBody.byteCount,
            bodyWasTruncated: requestBody.wasTruncated,
            statusCode: statusCode,
            responseHeaders: fullySensitive ? nil : responseHeaders,
            responseBody: responseBody.text,
            responseBodyKind: responseBody.kind,
            responseBodyByteCount: responseBody.byteCount,
            responseBodyWasTruncated: responseBody.wasTruncated,
            error: fullySensitive && error != nil ? "Sensitive plugin request failed" : error,
            duration: duration,
            association: consoleContext.association,
            candidateEntryIDs: consoleContext.candidateEntryIDs,
            omittedCandidateEntryIDCount: consoleContext.omittedCandidateEntryIDCount,
            sanitize: isDiagnostic
        )

        Task { @MainActor in
            console.appendHTTPRecord(
                pluginId: pluginId,
                context: consoleContext,
                record: record
            )
        }
    }

    private struct ConsoleBodySnapshot {
        let text: String?
        let kind: PluginConsoleBodyKind?
        let byteCount: Int?
        let wasTruncated: Bool
    }

    private static func consoleBodySnapshot(
        data: Data?,
        sensitive: Bool,
        sensitiveSummary: String? = nil,
        textLimit: Int? = nil,
        originalByteCount: Int? = nil
    ) -> ConsoleBodySnapshot {
        guard let data else {
            return ConsoleBodySnapshot(
                text: sensitiveSummary,
                kind: sensitiveSummary == nil ? nil : .omittedSensitive,
                byteCount: nil,
                wasTruncated: false
            )
        }
        if sensitive {
            return ConsoleBodySnapshot(
                text: sensitiveSummary,
                kind: .omittedSensitive,
                byteCount: originalByteCount ?? data.count,
                wasTruncated: false
            )
        }
        guard let text = String(data: data, encoding: .utf8) else {
            return ConsoleBodySnapshot(
                text: "<binary body omitted: \(data.count) bytes>",
                kind: .binary,
                byteCount: originalByteCount ?? data.count,
                wasTruncated: false
            )
        }
        let safeText = LiveParsePluginManager.redactedMediaTransformConsoleText(text)
        let storedText = textLimit.map { String(safeText.prefix($0)) } ?? safeText
        return ConsoleBodySnapshot(
            text: storedText,
            kind: .utf8,
            byteCount: originalByteCount ?? data.count,
            wasTruncated: textLimit.map { text.count > $0 }
                ?? ((originalByteCount ?? data.count) > SupportDiagnosticSanitizer.maximumBodyBytes)
        )
    }

    private static func requestCredentialSecrets(
        request: URLRequest,
        envelope: HostHTTPRequestEnvelope
    ) -> [String] {
        let injectedHeaderNames = Set(envelope.cookieInject.compactMap { rule in
            rule.target == .header ? rule.headerName?.lowercased() : nil
        })
        var secrets: [String] = []
        for (name, value) in request.allHTTPHeaderFields ?? [:] {
            let lowered = name.lowercased()
            guard ["cookie", "authorization", "proxy-authorization"].contains(lowered)
                    || injectedHeaderNames.contains(lowered) else { continue }
            secrets.append(value)
            if lowered == "cookie" {
                secrets += value.split(separator: ";").compactMap { pair in
                    let parts = pair.split(separator: "=", maxSplits: 1)
                    return parts.count == 2 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : nil
                }
            } else if let token = value.split(separator: " ").last {
                secrets.append(String(token))
            }
        }
        let injectedQueryNames = Set(envelope.cookieInject.compactMap { rule in
            rule.target == .query ? rule.queryName?.lowercased() : nil
        })
        if !injectedQueryNames.isEmpty,
           let components = URLComponents(url: request.url ?? envelope.url, resolvingAgainstBaseURL: false) {
            secrets += (components.queryItems ?? []).compactMap { item in
                injectedQueryNames.contains(item.name.lowercased()) ? item.value : nil
            }
        }
        return Array(Set(secrets.filter { !$0.isEmpty }))
    }

    private static func redactingCredentialLiterals(
        in data: Data?,
        secrets: [String]
    ) -> Data? {
        guard let data,
              !secrets.isEmpty,
              var text = String(data: data, encoding: .utf8) else { return data }
        for secret in secrets.sorted(by: { $0.count > $1.count }) where secret.count >= 4 {
            text = text.replacingOccurrences(of: secret, with: "<redacted>")
        }
        return Data(text.utf8)
    }

    private static func redactingInjectedQueryValues(
        in url: String,
        rules: [CookieInjectRule]
    ) -> String {
        let injectedNames = Set(rules.compactMap { rule in
            rule.target == .query ? rule.queryName?.lowercased() : nil
        })
        guard !injectedNames.isEmpty,
              let questionMark = url.firstIndex(of: "?") else { return url }
        let queryStart = url.index(after: questionMark)
        let fragmentStart = url[queryStart...].firstIndex(of: "#") ?? url.endIndex
        let query = url[queryStart..<fragmentStart]
        let redacted = query.split(separator: "&", omittingEmptySubsequences: false)
            .map { component -> String in
                let pair = component.split(
                    separator: "=",
                    maxSplits: 1,
                    omittingEmptySubsequences: false
                )
                let encodedName = String(pair[0])
                let name = (encodedName.removingPercentEncoding ?? encodedName).lowercased()
                guard injectedNames.contains(name) else { return String(component) }
                return "\(encodedName)=<redacted>"
            }
            .joined(separator: "&")
        return String(url[..<queryStart]) + redacted + String(url[fragmentStart...])
    }
}
