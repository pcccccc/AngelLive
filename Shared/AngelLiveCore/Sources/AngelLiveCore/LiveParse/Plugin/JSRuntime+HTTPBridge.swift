import Foundation
@preconcurrency import JavaScriptCore

extension JSRuntime {
    struct HostHTTPCallback {
        let resolve: JSValue
        let reject: JSValue
        let envelope: HostHTTPRequestEnvelope
        let requestHeaders: [String: String]
        let actualRequest: URLRequest
        let parentSensitive: Bool
        let consoleContext: PluginConsoleHTTPContext
        let shouldLog: Bool
        let startedAt: CFAbsoluteTime
    }

    func configureHostHTTP(in context: JSContext) {
        let requestBlock: @convention(block) (String, JSValue, JSValue) -> Void = { [weak self] optionsJSON, resolve, reject in
            guard let self else {
                reject.call(withArguments: ["Host HTTP runtime released"])
                return
            }
            guard !self.credentialRetired,
                  HostWebSocketRegistry.isActive(owner: self.hostWebSocketOwner) else {
                reject.call(withArguments: ["Credential generation retired"])
                return
            }
            let optionsData = optionsJSON.data(using: .utf8) ?? Data()
            let options = (try? JSONSerialization.jsonObject(with: optionsData) as? [String: Any]) ?? [:]

            let requestSession = self.platformSessionOverride
                ?? LiveParsePlatformSessionVault.session(for: self.pluginId)
                ?? .init(cookie: "", uid: nil, updatedAt: .distantPast, revision: "anonymous")
            guard let envelope = Self.makeHostHTTPRequestEnvelope(
                options: options,
                pluginId: self.pluginId,
                credentialDomains: self.credentialDomains,
                sessionOverride: requestSession
            ), !self.isolatesRenewalCredentials || envelope.authMode != .loginTransaction
                || isManifestManagedCredentialDestination(envelope.url, credentialDomains: self.credentialDomains) else {
                reject.call(withArguments: ["Invalid url"]) // already on JS thread
                return
            }
            if envelope.authMode == .loginTransaction,
               envelope.transactionId?.isEmpty != false {
                reject.call(withArguments: [Self.standardErrorMessage(
                    code: .invalidResponse,
                    message: "Login transaction identifier is required",
                    context: [:]
                )])
                return
            }

            var request = URLRequest(url: envelope.url)
            request.httpMethod = envelope.method
            request.timeoutInterval = envelope.timeout
            request.httpBody = envelope.body
            let protectsManagedCredential = envelope.authMode != .none
                || !envelope.cookieInject.isEmpty
                || self.apiTokenSession
            if protectsManagedCredential {
                request.httpShouldHandleCookies = false
                request.cachePolicy = .reloadIgnoringLocalCacheData
            }

            var requestHeaders = envelope.headers
            if envelope.authMode == .platformCookie {
                requestHeaders = Self.removeProtectedHeaders(requestHeaders)
                if let cookieHeader = LiveParsePlatformSessionVault.mergedCookieHeader(
                    for: envelope.platformId,
                    sessionOverride: requestSession
                ) {
                    requestHeaders["Cookie"] = cookieHeader
                }
            }

            // 通用 cookieInject：从 cookie 取值注入到 header、query 或 body
            var injectedIntoURLOrBody = false
            if !envelope.cookieInject.isEmpty,
               envelope.authMode != .loginTransaction {
                var mutableURL = envelope.urlString
                var bodyJSON: [String: Any]?

                for rule in envelope.cookieInject {
                    guard let value = LiveParsePlatformSessionVault.cookieValue(
                        named: rule.cookieName,
                        for: envelope.platformId,
                        sessionOverride: requestSession
                    ),
                          !value.isEmpty else { continue }
                    let injectedValue = (rule.prefix ?? "") + value

                    switch rule.target {
                    case .header:
                        guard let headerName = rule.headerName else { continue }
                        requestHeaders[headerName] = injectedValue
                    case .query:
                        guard let queryName = rule.queryName else { continue }
                        var components = URLComponents(string: mutableURL)
                        var queryItems = components?.queryItems ?? []
                        queryItems.removeAll { $0.name == queryName }
                        queryItems.append(URLQueryItem(name: queryName, value: injectedValue))
                        components?.queryItems = queryItems
                        mutableURL = components?.string ?? mutableURL
                    case .body:
                        guard let bodyPath = rule.bodyPath else { continue }
                        if bodyJSON == nil {
                            if let existing = request.httpBody,
                               let parsed = try? JSONSerialization.jsonObject(with: existing) as? [String: Any] {
                                bodyJSON = parsed
                            } else {
                                bodyJSON = [:]
                            }
                        }
                        let keyPath = bodyPath.split(separator: ".").map(String.init)
                            bodyJSON = Self.setNestedValue(in: bodyJSON ?? [:], keyPath: keyPath, value: injectedValue)
                    }
                }

                if mutableURL != envelope.urlString, let newURL = URL(string: mutableURL) {
                    request.url = newURL
                    injectedIntoURLOrBody = true
                }
                if let bodyJSON,
                   let encodedBody = try? JSONSerialization.data(withJSONObject: bodyJSON) {
                    request.httpBody = encodedBody
                    injectedIntoURLOrBody = true
                }
            }

            for (key, value) in requestHeaders {
                request.setValue(value, forHTTPHeaderField: key)
            }
            if protectsManagedCredential {
                request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
                request.setValue("no-cache", forHTTPHeaderField: "Pragma")
            }

            // 至此 requestHeaders 不再变更。下面的响应闭包只用它做日志记录,
            // 捕获可变 var 会被判为「并发执行代码中引用捕获的 var」,
            // 故在此固化成不可变快照([String: String] 本身 Sendable)。
            let loggedRequestHeaders = requestHeaders
            let injectedHeaderNames = envelope.cookieInject.compactMap { rule in
                rule.target == .header ? rule.headerName?.lowercased() : nil
            }
            let pluginHeaderNames = Set(requestHeaders.keys.map { $0.lowercased() })
                .union(injectedHeaderNames)
            let rejectsCrossOriginRedirects = injectedIntoURLOrBody

            // 开发者控制台：记录请求开始时间
            let httpStartTime = CFAbsoluteTimeGetCurrent()
            let recordingSessionID = self.console.diagnosticSessionID
            let consoleContext = self.makeHTTPConsoleContext(currentDiagnosticSessionID: recordingSessionID)
            let shouldLog = consoleContext.isDiagnosticCapture || recordingSessionID != nil || self.console.isDeveloperModeEnabled

            let callbackID = UUID()
            self.registerHostHTTPCallback(HostHTTPCallback(
                resolve: resolve,
                reject: reject,
                envelope: envelope,
                requestHeaders: loggedRequestHeaders,
                actualRequest: request,
                parentSensitive: self.sensitiveLoggingDepth > 0,
                consoleContext: consoleContext,
                shouldLog: shouldLog,
                startedAt: httpStartTime
            ), id: callbackID)

            let apiTokenSession = self.apiTokenSession
            let deviceAuthSession = self.deviceAuthSession
            let flightKey = PluginHTTPFlightKey(
                pluginId: self.pluginId,
                sessionRevision: envelope.sessionRevision,
                method: envelope.method,
                singleFlightKey: apiTokenSession ? "request:\(callbackID.uuidString)" : envelope.singleFlightKey ?? "request:\(callbackID.uuidString)"
            )
            let coordinator = self.httpFlightCoordinator
            let session = self.session
            let finalRequest = request
            if envelope.authMode == .loginTransaction,
               let transactionId = envelope.transactionId {
                let pluginId = self.pluginId
                let store = self.loginTransactionStore
                let credentialDomains = self.credentialDomains
                let restrictToCredentialDomains = self.isolatesRenewalCredentials
                let requestTask = Task { [weak self] in
                    do {
                        var transactionRequest = finalRequest
                        let transactionCookie: String
                        if isManifestManagedCredentialDestination(
                            finalRequest.url,
                            credentialDomains: credentialDomains
                        ) {
                            transactionCookie = try await store.cookieHeaderForNativeRouting(
                                pluginId: pluginId,
                                transactionId: transactionId,
                                for: finalRequest.url!
                            )
                        } else {
                            transactionCookie = try await store.cookieHeader(
                                pluginId: pluginId,
                                transactionId: transactionId,
                                for: finalRequest.url
                            )
                        }
                        let explicitCookie = Self.headerValue(named: "cookie", in: envelope.headers)
                        let mergedCookie = mergedCookieHeader(
                            transaction: transactionCookie,
                            explicit: explicitCookie
                        )
                        transactionRequest.setValue(
                            mergedCookie,
                            forHTTPHeaderField: "Cookie"
                        )
                        let allowsTransactionInjection = isManifestManagedCredentialDestination(
                            finalRequest.url,
                            credentialDomains: credentialDomains
                        )
                        var transactionInjectionValues: [String: String] = [:]
                        if allowsTransactionInjection {
                            for rule in envelope.cookieInject {
                                if let value = try await store.cookieValueForNativeInjection(
                                    pluginId: pluginId,
                                    transactionId: transactionId,
                                    named: rule.cookieName,
                                    for: finalRequest.url!
                                ) {
                                    transactionInjectionValues[rule.cookieName.lowercased()] = value
                                }
                            }
                        }
                        let injectedCookieHeader = Self.applyCookieInject(
                            envelope.cookieInject,
                            values: transactionInjectionValues,
                            to: &transactionRequest
                        )
                        let redirectCookieHeader = mergedCookieHeader(
                            transaction: explicitCookie,
                            explicit: injectedCookieHeader
                        )
                        let snapshot = try await Self.performLoginTransactionHTTPRequest(
                            session: session,
                            request: transactionRequest,
                            pluginId: pluginId,
                            transactionId: transactionId,
                            store: store,
                            followRedirects: deviceAuthSession ? false : envelope.followRedirects,
                            explicitCookieHeader: redirectCookieHeader,
                            pluginHeaderNames: pluginHeaderNames,
                            credentialDomains: credentialDomains,
                            restrictToCredentialDomains: restrictToCredentialDomains
                        )
                        self?.enqueueOnRuntimeQueue { [weak self] in
                            self?.finishHostHTTPRequest(callbackID: callbackID, result: .success(snapshot))
                        }
                    } catch {
                        let failure = (error as? PluginHTTPFlightFailure)
                            ?? PluginHTTPFlightFailure(error: error)
                        self?.enqueueOnRuntimeQueue { [weak self] in
                            self?.finishHostHTTPRequest(callbackID: callbackID, result: .failure(failure))
                        }
                    }
                }
                self.trackHostHTTPTask(requestTask, id: callbackID)
                return
            }

            let credentialDomains = self.credentialDomains
            let onRotation = self.platformSessionOverride == nil ? self.onSlidingCookieRotation : nil
            let requestTask = Task { [weak self] in
                do {
                    let snapshot = try await coordinator.execute(
                        key: flightKey,
                        successTTL: apiTokenSession || envelope.singleFlightKey == nil ? 0 : envelope.successCacheTTL,
                        failureTTL: apiTokenSession || envelope.singleFlightKey == nil ? 0 : envelope.failureCacheTTL,
                        bypassCache: apiTokenSession || envelope.bypassSingleFlightCache
                    ) {
                        let cookieState = envelope.authMode == .platformCookie
                            ? ManagedCredentialCookieState(
                                header: finalRequest.value(forHTTPHeaderField: "Cookie"),
                                credentialDomains: credentialDomains
                            ) : nil
                        let snapshot = try await Self.performHostHTTPRequest(
                            session: session,
                            request: finalRequest,
                            protectsManagedCredential: protectsManagedCredential,
                            pluginHeaderNames: pluginHeaderNames,
                            rejectsCrossOriginRedirects: rejectsCrossOriginRedirects,
                            followRedirects: deviceAuthSession ? false : (apiTokenSession || cookieState != nil) ? envelope.followRedirects : true,
                            cookieState: cookieState
                        )
                        try Task.checkCancellation()
                        if let cookieState, let onRotation, envelope.sessionRevision != "anonymous" {
                            let mutations = await cookieState.mutations()
                            if !mutations.updates.isEmpty || !mutations.removals.isEmpty {
                                await onRotation(envelope.platformId, envelope.sessionRevision,
                                                 mutations.updates, mutations.removals)
                            }
                        }
                        return snapshot
                    }
                    self?.enqueueOnRuntimeQueue { [weak self] in
                        self?.finishHostHTTPRequest(callbackID: callbackID, result: .success(snapshot))
                    }
                } catch {
                    let failure = (error as? PluginHTTPFlightFailure)
                        ?? PluginHTTPFlightFailure(error: error)
                    self?.enqueueOnRuntimeQueue { [weak self] in
                        self?.finishHostHTTPRequest(callbackID: callbackID, result: .failure(failure))
                    }
                }
            }
            self.trackHostHTTPTask(requestTask, id: callbackID)
        }

        context.setObject(requestBlock, forKeyedSubscript: "__lp_host_http_request" as NSString)
    }

    /// 必须在 JavaScriptCore 串行队列调用。
    private func finishHostHTTPRequest(
        callbackID: UUID,
        result: Result<PluginHTTPFlightSnapshot, PluginHTTPFlightFailure>
    ) {
        guard let callback = takeHostHTTPCallback(id: callbackID) else { return }
        let elapsed = CFAbsoluteTimeGetCurrent() - callback.startedAt

        switch result {
        case .success(let snapshot):
            var headers = snapshot.headers
            let hidesManagedCookieValues = callback.envelope.authMode != .none
                || !callback.envelope.cookieInject.isEmpty
            if hidesManagedCookieValues {
                headers = Self.removeSetCookieHeaders(headers)
            }
            let setCookies = hidesManagedCookieValues ? [] : snapshot.setCookies
            let responseURL = hidesManagedCookieValues
                ? Self.sanitizedManagedResponseURL(snapshot.responseURL)
                : snapshot.responseURL
            let bodyText = String(data: snapshot.data, encoding: .utf8)
            let bodyBase64 = snapshot.data.base64EncodedString()
            // Include the actual authorization header: an application credential
            // flow can obtain a new token that the host never persisted.
            let authorizationSecrets = callback.requestHeaders.compactMap { key, value in
                ["authorization", "proxy-authorization"].contains(key.lowercased()) ? value : nil
            }
            let loginErrorBody = loginDiagnosticSecrets.isEmpty ? nil : SensitivePluginHTTPConsoleSummary.loginFailureBody(
                statusCode: snapshot.statusCode, body: bodyText, secrets: loginDiagnosticSecrets + authorizationSecrets
            )
            Logger.debug(
                "[JSRuntime][HTTP] requestID=\(callbackID) pluginId=\(pluginId) method=\(callback.envelope.method) status=\(snapshot.statusCode) bytes=\(snapshot.data.count) duration=\(String(format: "%.3f", elapsed))s",
                category: .plugin
            )
            #if DEBUG
            let loggedBody = Self.debugHTTPResponseBody(
                data: snapshot.data,
                parentSensitive: callback.parentSensitive || hidesManagedCookieValues
                    || snapshot.requestContainsCookieHeader || !snapshot.setCookies.isEmpty,
                loginDiagnosticSecrets: loginDiagnosticSecrets,
                authorizationSecrets: authorizationSecrets,
                requestHeaders: callback.requestHeaders,
                responseHeaders: snapshot.headers
            )
            Logger.debug(
                "[JSRuntime][HTTP][RESPONSE] requestID=\(callbackID) pluginId=\(pluginId) method=\(callback.envelope.method) status=\(snapshot.statusCode) \(loggedBody)",
                category: .plugin
            )
            #endif
            if callback.shouldLog {
                Self.logHTTPRecord(
                    console: console,
                    pluginId: pluginId,
                    envelope: callback.envelope,
                    request: callback.actualRequest,
                    parentSensitive: callback.parentSensitive,
                    consoleContext: callback.consoleContext,
                    startedAt: Date(timeIntervalSinceReferenceDate: callback.startedAt),
                    statusCode: snapshot.statusCode,
                    responseHeaders: headers,
                    responseData: snapshot.data,
                    requestContainsCookieHeader: callback.envelope.authMode == .loginTransaction
                        ? snapshot.requestContainsCookieHeader
                        : nil,
                    error: nil,
                    duration: elapsed,
                    diagnosticResponseBody: loginErrorBody
                )
            }
            let payload: [String: Any] = [
                "status": snapshot.statusCode,
                "headers": headers,
                "setCookies": setCookies,
                "url": responseURL,
                "bodyText": bodyText ?? NSNull(),
                "bodyBase64": bodyBase64
            ]
            let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
            callback.resolve.call(withArguments: [String(data: data, encoding: .utf8) ?? "{}"])

        case .failure(let failure):
            Logger.warning(
                "[JSRuntime][HTTP][FAILURE] pluginId=\(pluginId) method=\(callback.envelope.method) domain=\(failure.domain) code=\(failure.code) receivedHTTPResponse=\(failure.receivedHTTPResponse) duration=\(String(format: "%.3f", elapsed))s",
                category: .plugin
            )
            if callback.shouldLog {
                Self.logHTTPRecord(
                    console: console,
                    pluginId: pluginId,
                    envelope: callback.envelope,
                    request: callback.actualRequest,
                    parentSensitive: callback.parentSensitive,
                    consoleContext: callback.consoleContext,
                    startedAt: Date(timeIntervalSinceReferenceDate: callback.startedAt),
                    statusCode: nil,
                    responseHeaders: nil,
                    responseData: nil,
                    requestContainsCookieHeader: nil,
                    error: failure.message,
                    duration: elapsed
                )
            }
            if failure.domain == "AngelLive.HostHTTP", failure.code == 1 {
                callback.reject.call(withArguments: [Self.hostHTTPInvalidResponseMessage()])
            } else {
                callback.reject.call(withArguments: [
                    Self.hostHTTPFailureMessage(failure)
                ])
            }
        }
        drainHostPromiseJobs()
    }

    private static func applyCookieInject(
        _ rules: [CookieInjectRule],
        values: [String: String],
        to request: inout URLRequest
    ) -> String? {
        guard !rules.isEmpty else { return nil }
        var injectedCookieHeader: String?
        for rule in rules {
            guard let value = values[rule.cookieName.lowercased()],
                  !value.isEmpty else { continue }
            let injectedValue = (rule.prefix ?? "") + value
            switch rule.target {
            case .header:
                guard let headerName = rule.headerName, !headerName.isEmpty else { continue }
                if headerName.caseInsensitiveCompare("Cookie") == .orderedSame {
                    guard injectedValue.contains("=") else { continue }
                    request.setValue(
                        mergedCookieHeader(
                            transaction: request.value(forHTTPHeaderField: "Cookie"),
                            explicit: injectedValue
                        ),
                        forHTTPHeaderField: "Cookie"
                    )
                    injectedCookieHeader = mergedCookieHeader(
                        transaction: injectedCookieHeader,
                        explicit: injectedValue
                    )
                } else {
                    request.setValue(injectedValue, forHTTPHeaderField: headerName)
                }
            case .query:
                continue
            case .body:
                continue
            }
        }
        return injectedCookieHeader
    }

    /// Host HTTP 失败通过插件标准错误信封回到 Swift，保留底层 domain/code，
    /// 避免收藏策略退化为解析 localizedDescription。信封不包含请求 URL 或凭证。
    private static func hostHTTPFailureMessage(
        _ failure: PluginHTTPFlightFailure
    ) -> String {
        let code: LiveParsePluginStandardErrorCode =
            failure.domain == NSURLErrorDomain
            && failure.code == URLError.Code.timedOut.rawValue
            ? .timeout
            : .network
        return standardErrorMessage(
            code: code,
            message: code == .timeout ? "Host HTTP request timed out" : "Host HTTP request failed",
            context: [
                "underlyingDomain": failure.domain,
                "underlyingCode": String(failure.code),
                "receivedHTTPResponse": failure.receivedHTTPResponse ? "true" : "false"
            ]
        )
    }

    private static func hostHTTPFailureMessage(
        _ error: Error,
        receivedHTTPResponse: Bool
    ) -> String {
        let nsError = error as NSError
        let code: LiveParsePluginStandardErrorCode =
            nsError.domain == NSURLErrorDomain && nsError.code == URLError.Code.timedOut.rawValue
            ? .timeout
            : .network
        return standardErrorMessage(
            code: code,
            message: code == .timeout ? "Host HTTP request timed out" : "Host HTTP request failed",
            context: [
                "underlyingDomain": nsError.domain,
                "underlyingCode": String(nsError.code),
                "receivedHTTPResponse": receivedHTTPResponse ? "true" : "false"
            ]
        )
    }

    private static func hostHTTPInvalidResponseMessage() -> String {
        standardErrorMessage(
            code: .invalidResponse,
            message: "Host HTTP response was not HTTP",
            context: ["receivedHTTPResponse": "false"]
        )
    }

    private static func standardErrorMessage(
        code: LiveParsePluginStandardErrorCode,
        message: String,
        context: [String: String]
    ) -> String {
        let payload = LiveParsePluginStandardError(code: code, message: message, context: context)
        guard let data = try? JSONEncoder().encode(payload),
              let json = String(data: data, encoding: .utf8) else {
            return "LP_PLUGIN_ERROR:{\"code\":\"\(code.rawValue)\",\"message\":\"Host HTTP request failed\",\"context\":{}}"
        }
        return "LP_PLUGIN_ERROR:\(json)"
    }

    /// 按 key path 设置嵌套字典值，如 ["data","token"] → {"data":{"token":"xxx"}}
    private static func setNestedValue(in dict: [String: Any], keyPath: [String], value: Any) -> [String: Any] {
        guard let first = keyPath.first else { return dict }
        var result = dict
        if keyPath.count == 1 {
            result[first] = value
        } else {
            let nested = (result[first] as? [String: Any]) ?? [:]
            result[first] = setNestedValue(in: nested, keyPath: Array(keyPath.dropFirst()), value: value)
        }
        return result
    }

    private static func removeSetCookieHeaders(_ headers: [String: String]) -> [String: String] {
        headers.filter { key, _ in
            key.lowercased() != "set-cookie"
        }
    }

    private static func sanitizedManagedResponseURL(_ string: String) -> String {
        guard var components = URLComponents(string: string) else { return "" }
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        return components.string ?? ""
    }

    private static func headerValue(named name: String, in headers: [String: String]) -> String? {
        headers.first { key, _ in key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}
