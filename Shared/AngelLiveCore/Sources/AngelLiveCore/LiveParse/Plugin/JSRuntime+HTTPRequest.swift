import Foundation

extension JSRuntime {
    enum HostHTTPAuthMode: String {
        case none
        case platformCookie = "platform_cookie"
        case loginTransaction = "login_transaction"
    }

    /// 通用 cookie 值注入规则：从 cookie 取值注入到 header、query 或 JSON body
    struct CookieInjectRule: Sendable {
        enum Target: String { case header, query, body }
        let cookieName: String
        let target: Target
        /// header name（target=header）
        let headerName: String?
        /// query parameter name（target=query）
        let queryName: String?
        /// JSON body key path，如 "data.token" → {"data":{"token":"xxx"}}（target=body）
        let bodyPath: String?
        /// 值前缀，如 "OAuth "
        let prefix: String?
    }

    struct HostHTTPRequestEnvelope: Sendable {
        let url: URL
        let urlString: String
        let method: String
        let headers: [String: String]
        let body: Data?
        let timeout: TimeInterval
        let authMode: HostHTTPAuthMode
        let platformId: String
        let transactionId: String?
        let followRedirects: Bool
        let cookieInject: [CookieInjectRule]
        let singleFlightKey: String?
        let successCacheTTL: TimeInterval
        let failureCacheTTL: TimeInterval
        let bypassSingleFlightCache: Bool
        let sessionRevision: String
    }

    static func makeHostHTTPRequestEnvelope(
        options: [String: Any],
        pluginId: String,
        credentialDomains: [String],
        sessionOverride: LiveParsePlatformSession?
    ) -> HostHTTPRequestEnvelope? {
        let request = (options["request"] as? [String: Any]) ?? options
        guard let urlString = (request["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !urlString.isEmpty,
              let url = URL(string: urlString) else {
            return nil
        }

        let method = (request["method"] as? String)?.uppercased() ?? "GET"
        var headers = normalizedHeaders(request["headers"])

        let timeout = resolveTimeout(request: request, options: options)
        let body = resolveBody(request: request)

        let authRaw = ((options["authMode"] as? String) ?? "none").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let authMode = HostHTTPAuthMode(rawValue: authRaw) ?? .none
        let runtimePluginId = LiveParsePlatformSessionVault.canonicalPlatformId(pluginId)
        let requestedPlatformId = LiveParsePlatformSessionVault.canonicalPlatformId(
            ((options["platformId"] as? String) ?? pluginId)
        )
        let transactionId = (options["transactionId"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let followRedirects = (options["followRedirects"] as? Bool)
            ?? (request["followRedirects"] as? Bool)
            ?? true
        let cookieInject = resolveCookieInject(options: options)
        guard authMode != .loginTransaction
                || cookieInject.allSatisfy({ $0.target == .header }) else {
            return nil
        }
        let requestedSingleFlightKey = (options["singleFlightKey"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let protectsManagedCredential = authMode != .none || !cookieInject.isEmpty
        guard !protectsManagedCredential || isAllowedManagedCredentialURL(
            url,
            authMode: authMode,
            credentialDomains: credentialDomains
        ) else {
            return nil
        }
        let singleFlightKey: String?
        if !protectsManagedCredential, (method == "GET" || method == "HEAD") {
            singleFlightKey = requestedSingleFlightKey?.isEmpty == false
                ? requestedSingleFlightKey
                : nil
        } else {
            // Credential-bearing responses must never join or populate the
            // plugin response cache. Besides stale auth, an anonymous call
            // could otherwise log a cached sensitive response as non-sensitive.
            singleFlightKey = nil
        }
        // 任何读取正式 vault 的路径都只能访问当前 runtime owner。platformId
        // 仍保留给无凭据请求作业务路由，但不能成为跨插件凭据查询入口。
        if authMode == .platformCookie || !cookieInject.isEmpty {
            guard !runtimePluginId.isEmpty, requestedPlatformId == runtimePluginId else {
                return nil
            }
        }
        let platformId = authMode == .platformCookie || !cookieInject.isEmpty
            ? runtimePluginId
            : requestedPlatformId

        if authMode == .platformCookie {
            headers = removeProtectedHeaders(headers)
        }

        return HostHTTPRequestEnvelope(
            url: url,
            urlString: urlString,
            method: method,
            headers: headers,
            body: body,
            timeout: timeout,
            authMode: authMode,
            platformId: platformId,
            transactionId: transactionId,
            followRedirects: followRedirects,
            cookieInject: cookieInject,
            singleFlightKey: singleFlightKey,
            successCacheTTL: millisecondsOption(options["successCacheTTLms"]) / 1_000,
            failureCacheTTL: millisecondsOption(options["failureCacheTTLms"]) / 1_000,
            bypassSingleFlightCache: (options["bypassSingleFlightCache"] as? Bool) == true,
            sessionRevision: authMode == .loginTransaction
                ? "login-transaction"
                : LiveParsePlatformSessionVault.revision(
                    for: platformId,
                    sessionOverride: sessionOverride
                )
        )
    }

    private static func millisecondsOption(_ value: Any?) -> TimeInterval {
        if let number = value as? NSNumber { return max(0, number.doubleValue) }
        if let string = value as? String, let number = Double(string) { return max(0, number) }
        return 0
    }

    private static func isAllowedManagedCredentialURL(
        _ url: URL,
        authMode: HostHTTPAuthMode,
        credentialDomains: [String]
    ) -> Bool {
        guard isAllowedManagedCredentialTransport(url) else { return false }
        // A transaction may bootstrap anonymous state at a registration host
        // outside the manifest login domains. Let that request run, then gate
        // the actual cookieInject application at request construction time.
        // This avoids rejecting the bootstrap merely because it declares rules
        // whose cookie values do not exist yet, while still preventing values
        // from being injected outside the manifest allowlist.
        if authMode == .loginTransaction { return true }
        return isManifestManagedCredentialDestination(url, credentialDomains: credentialDomains)
    }

    private static func resolveCookieInject(options: [String: Any]) -> [CookieInjectRule] {
        guard let rawArray = options["cookieInject"] as? [[String: Any]] else { return [] }
        var rules: [CookieInjectRule] = []
        for item in rawArray {
            guard let cookieName = (item["cookieName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !cookieName.isEmpty else { continue }
            let targetRaw = (item["target"] as? String)?.lowercased() ?? "header"
            let target = CookieInjectRule.Target(rawValue: targetRaw) ?? .header
            let headerName = (item["headerName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let queryName = (item["queryName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let bodyPath = (item["bodyPath"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let prefix = item["prefix"] as? String

            // 校验对应 target 的必填字段
            switch target {
            case .header: guard headerName != nil && !headerName!.isEmpty else { continue }
            case .query:  guard queryName != nil && !queryName!.isEmpty else { continue }
            case .body:   guard bodyPath != nil && !bodyPath!.isEmpty else { continue }
            }

            rules.append(CookieInjectRule(
                cookieName: cookieName,
                target: target,
                headerName: headerName,
                queryName: queryName,
                bodyPath: bodyPath,
                prefix: prefix
            ))
        }
        return rules
    }

    private static func resolveTimeout(request: [String: Any], options: [String: Any]) -> TimeInterval {
        func seconds(from any: Any?) -> TimeInterval? {
            if let value = any as? Double { return value }
            if let value = any as? NSNumber { return value.doubleValue }
            if let value = any as? String, let doubleValue = Double(value) { return doubleValue }
            return nil
        }

        func milliseconds(from any: Any?) -> TimeInterval? {
            guard let millis = seconds(from: any), millis > 0 else { return nil }
            return millis / 1000.0
        }

        func bounded(_ value: TimeInterval?) -> TimeInterval? {
            guard let value, value.isFinite, value > 0 else { return nil }
            return min(max(value, 0.1), 120)
        }

        if let timeoutMs = bounded(milliseconds(from: request["timeoutMs"])) {
            return timeoutMs
        }
        if let timeout = bounded(seconds(from: request["timeout"])) {
            return timeout
        }
        if let timeoutMs = bounded(milliseconds(from: options["timeoutMs"])) {
            return timeoutMs
        }
        if let timeout = bounded(seconds(from: options["timeout"])) {
            return timeout
        }
        return 20
    }

    private static func resolveBody(request: [String: Any]) -> Data? {
        if let bodyBase64 = request["bodyBase64"] as? String,
           let bodyData = Data(base64Encoded: bodyBase64) {
            return bodyData
        }
        if let body = request["body"] as? String {
            return body.data(using: .utf8)
        }
        return nil
    }

    private static func normalizedHeaders(_ raw: Any?) -> [String: String] {
        guard let headers = raw as? [String: Any] else { return [:] }
        var result: [String: String] = [:]
        for (key, value) in headers {
            if let stringValue = value as? String {
                result[key] = stringValue
            } else if let numberValue = value as? NSNumber {
                result[key] = numberValue.stringValue
            }
        }
        return result
    }

    static func removeProtectedHeaders(_ headers: [String: String]) -> [String: String] {
        headers.filter { key, _ in
            let lowered = key.lowercased()
            return lowered != "cookie" && lowered != "authorization"
        }
    }
}
