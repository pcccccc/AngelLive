import Foundation

private actor LoginTransactionRedirectState {
    private var setCookieHeaders: [String] = []
    private var failure: LoginTransactionError?

    func append(setCookies: [String]) {
        setCookieHeaders.append(contentsOf: setCookies)
    }

    func record(failure: LoginTransactionError) {
        if self.failure == nil { self.failure = failure }
    }

    func snapshot() -> (setCookies: [String], failure: LoginTransactionError?) {
        (setCookieHeaders, failure)
    }
}

func isAllowedManagedCredentialTransport(_ url: URL?) -> Bool {
    guard let url else { return false }
    if url.scheme?.lowercased() == "https" { return true }
    guard url.scheme?.lowercased() == "http" else { return false }
    let host = url.host?.lowercased() ?? ""
    return host == "localhost" || host == "127.0.0.1" || host == "::1"
}

func isManifestManagedCredentialDestination(
    _ url: URL?,
    credentialDomains: [String]
) -> Bool {
    guard let host = url?.host?.lowercased(), !host.isEmpty else { return false }
    return credentialDomains.contains { rawDomain in
        let domain = rawDomain
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !domain.isEmpty else { return false }
        return host == domain || host.hasSuffix(".\(domain)")
    }
}

private final class LoginTransactionRedirectDelegate: NSObject, URLSessionTaskDelegate, URLSessionDataDelegate {
    let state = LoginTransactionRedirectState()

    private let pluginId: String
    private let transactionId: String
    private let store: LoginTransactionStore
    private let followRedirects: Bool
    private let explicitCookieHeader: String?
    private let pluginHeaderNames: Set<String>
    private let credentialDomains: [String]
    private let originalURL: URL?
    private let restrictToCredentialDomains: Bool

    init(
        pluginId: String,
        transactionId: String,
        store: LoginTransactionStore,
        followRedirects: Bool,
        explicitCookieHeader: String?,
        pluginHeaderNames: Set<String>,
        credentialDomains: [String],
        originalURL: URL?,
        restrictToCredentialDomains: Bool
    ) {
        self.pluginId = pluginId
        self.transactionId = transactionId
        self.store = store
        self.followRedirects = followRedirects
        self.explicitCookieHeader = explicitCookieHeader
        self.pluginHeaderNames = pluginHeaderNames
        self.credentialDomains = credentialDomains
        self.originalURL = originalURL
        self.restrictToCredentialDomains = restrictToCredentialDomains
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard followRedirects else {
            completionHandler(nil)
            return
        }

        if restrictToCredentialDomains,
           !isManifestManagedCredentialDestination(request.url, credentialDomains: credentialDomains) {
            completionHandler(nil)
            return
        }
        let setCookies = LoginTransactionStore.setCookieHeaders(from: response)
        guard let responseURL = response.url else {
            completionHandler(nil)
            return
        }

        let pluginId = pluginId
        let transactionId = transactionId
        let store = store
        let state = state
        let credentialDomains = credentialDomains
        guard isAllowedManagedCredentialTransport(request.url) else {
            Task {
                await state.record(failure: .invalidCookieScope)
                completionHandler(nil)
            }
            return
        }
        let sameOrigin = Self.isSameOrigin(originalURL, request.url)
        let isHTTPSDowngrade = responseURL.scheme?.lowercased() == "https"
            && request.url?.scheme?.lowercased() != "https"
        guard !isHTTPSDowngrade else {
            completionHandler(nil)
            return
        }
        let explicitCookieHeader = sameOrigin ? explicitCookieHeader : nil
        Task {
            do {
                try await store.absorb(
                    pluginId: pluginId,
                    transactionId: transactionId,
                    setCookieHeaders: setCookies,
                    responseURL: responseURL
                )
                await state.append(setCookies: setCookies)

                var redirectedRequest = request
                if !sameOrigin {
                    Self.removeCrossOriginPluginHeaders(
                        from: &redirectedRequest,
                        pluginHeaderNames: pluginHeaderNames
                    )
                }
                // 登录事务必须完全绕过系统 Cookie storage 与本地 URLCache，
                // 不能只依赖调用方恰好传入的 URLSessionConfiguration。
                redirectedRequest.httpShouldHandleCookies = false
                redirectedRequest.cachePolicy = .reloadIgnoringLocalCacheData
                redirectedRequest.setValue("no-store", forHTTPHeaderField: "Cache-Control")
                redirectedRequest.setValue("no-cache", forHTTPHeaderField: "Pragma")
                let transactionCookie: String
                if isManifestManagedCredentialDestination(
                    redirectedRequest.url,
                    credentialDomains: credentialDomains
                ) {
                    transactionCookie = try await store.cookieHeaderForNativeRouting(
                        pluginId: pluginId,
                        transactionId: transactionId,
                        for: redirectedRequest.url ?? request.url!
                    )
                } else {
                    transactionCookie = try await store.cookieHeader(
                        pluginId: pluginId,
                        transactionId: transactionId,
                        for: redirectedRequest.url
                    )
                }
                redirectedRequest.setValue(
                    mergedCookieHeader(transaction: transactionCookie, explicit: explicitCookieHeader),
                    forHTTPHeaderField: "Cookie"
                )
                completionHandler(redirectedRequest)
            } catch let error as LoginTransactionError {
                await state.record(failure: error)
                completionHandler(nil)
            } catch {
                await state.record(failure: .notFound)
                completionHandler(nil)
            }
        }
    }

    private static func isSameOrigin(_ lhs: URL?, _ rhs: URL?) -> Bool {
        guard let lhs, let rhs,
              lhs.scheme?.lowercased() == rhs.scheme?.lowercased(),
              lhs.host?.lowercased() == rhs.host?.lowercased() else {
            return false
        }
        func effectivePort(_ url: URL) -> Int? {
            if let port = url.port { return port }
            switch url.scheme?.lowercased() {
            case "https": return 443
            case "http": return 80
            default: return nil
            }
        }
        return effectivePort(lhs) == effectivePort(rhs)
    }

    private static func removeCrossOriginPluginHeaders(
        from request: inout URLRequest,
        pluginHeaderNames: Set<String>
    ) {
        let credentialHeaders: Set<String> = [
            "authorization", "proxy-authorization", "cookie", "cookie2"
        ]
        for header in request.allHTTPHeaderFields?.keys.map({ $0 }) ?? [] where
            pluginHeaderNames.contains(header.lowercased())
                || credentialHeaders.contains(header.lowercased()) {
            request.setValue(nil, forHTTPHeaderField: header)
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        willCacheResponse proposedResponse: CachedURLResponse,
        completionHandler: @escaping @Sendable (CachedURLResponse?) -> Void
    ) {
        completionHandler(nil)
    }
}

actor ManagedCredentialCookieState {
    private var values: [String: String]
    private var updates: [String: String] = [:]
    private var removals: Set<String> = []
    private let credentialDomains: [String]

    init(header: String?, credentialDomains: [String]) {
        values = LiveParsePlatformSessionVault.cookieValues(in: header ?? "")
        self.credentialDomains = credentialDomains
    }

    func absorb(_ response: HTTPURLResponse) {
        guard let url = response.url,
              isManifestManagedCredentialDestination(url, credentialDomains: credentialDomains) else { return }
        let mutations = LoginTransactionStore.validatedResponseCookieMutations(
            setCookieHeaders: LoginTransactionStore.setCookieHeaders(from: response),
            responseURL: url, allowedDomains: credentialDomains
        )
        for name in mutations.removals {
            values.removeValue(forKey: name)
            updates.removeValue(forKey: name)
            removals.insert(name)
        }
        for (name, value) in mutations.updates {
            values[name] = value
            updates[name] = value
            removals.remove(name)
        }
    }

    func header(for url: URL?) -> String? {
        guard isManifestManagedCredentialDestination(url, credentialDomains: credentialDomains),
              !values.isEmpty else { return nil }
        return LiveParsePlatformSessionVault.cookieHeader(from: values)
    }

    func mutations() -> (updates: [String: String], removals: Set<String>) {
        (updates, removals)
    }
}

private final class ManagedCredentialRequestDelegate: NSObject, URLSessionTaskDelegate, URLSessionDataDelegate {
    private let originalURL: URL?
    private let pluginHeaderNames: Set<String>
    private let rejectsCrossOriginRedirects: Bool
    private let followRedirects: Bool
    private let cookieState: ManagedCredentialCookieState?

    init(
        originalURL: URL?,
        pluginHeaderNames: Set<String>,
        rejectsCrossOriginRedirects: Bool,
        followRedirects: Bool,
        cookieState: ManagedCredentialCookieState?
    ) {
        self.originalURL = originalURL
        self.pluginHeaderNames = pluginHeaderNames
        self.rejectsCrossOriginRedirects = rejectsCrossOriginRedirects
        self.followRedirects = followRedirects
        self.cookieState = cookieState
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard followRedirects else { completionHandler(nil); return }
        let sameOrigin = Self.isSameOrigin(originalURL, request.url)
        let isHTTPSDowngrade = response.url?.scheme?.lowercased() == "https"
            && request.url?.scheme?.lowercased() != "https"
        // A credential placed in a query string or request body cannot be
        // selectively removed from URLSession's proposed redirect without
        // changing the plugin request semantics. Stop at the 3xx boundary
        // instead of allowing a credential-bearing request to cross origins.
        guard isAllowedManagedCredentialTransport(request.url),
              !isHTTPSDowngrade,
              sameOrigin || !rejectsCrossOriginRedirects else {
            completionHandler(nil)
            return
        }

        var redirectedRequest = request
        redirectedRequest.httpShouldHandleCookies = false
        redirectedRequest.cachePolicy = .reloadIgnoringLocalCacheData

        if !sameOrigin {
            let credentialHeaders: Set<String> = [
                "authorization", "proxy-authorization", "cookie", "cookie2"
            ]
            for header in redirectedRequest.allHTTPHeaderFields?.keys.map({ $0 }) ?? [] where
                pluginHeaderNames.contains(header.lowercased())
                    || credentialHeaders.contains(header.lowercased()) {
                redirectedRequest.setValue(nil, forHTTPHeaderField: header)
            }
        }
        // Host cache policy wins even if the plugin originally supplied these
        // header names and cross-origin stripping removed them above.
        redirectedRequest.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        redirectedRequest.setValue("no-cache", forHTTPHeaderField: "Pragma")
        if let cookieState {
            let proposed = redirectedRequest
            Task {
                await cookieState.absorb(response)
                var next = proposed
                next.setValue(await cookieState.header(for: next.url), forHTTPHeaderField: "Cookie")
                completionHandler(next)
            }
        } else {
            completionHandler(redirectedRequest)
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        willCacheResponse proposedResponse: CachedURLResponse,
        completionHandler: @escaping @Sendable (CachedURLResponse?) -> Void
    ) {
        completionHandler(nil)
    }

    private static func isSameOrigin(_ lhs: URL?, _ rhs: URL?) -> Bool {
        guard let lhs, let rhs,
              lhs.scheme?.lowercased() == rhs.scheme?.lowercased(),
              lhs.host?.lowercased() == rhs.host?.lowercased() else {
            return false
        }
        func effectivePort(_ url: URL) -> Int? {
            if let port = url.port { return port }
            return url.scheme?.lowercased() == "https" ? 443 : (url.scheme?.lowercased() == "http" ? 80 : nil)
        }
        return effectivePort(lhs) == effectivePort(rhs)
    }
}

func mergedCookieHeader(transaction: String?, explicit: String?) -> String? {
    func pairs(from header: String?) -> [(name: String, raw: String)] {
        guard let header else { return [] }
        return header.split(separator: ";", omittingEmptySubsequences: true).compactMap { component in
            let raw = component.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let separator = raw.firstIndex(of: "=") else { return nil }
            let name = raw[..<separator].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !name.isEmpty else { return nil }
            return (name, raw)
        }
    }

    let explicitPairs = pairs(from: explicit)
    let explicitNames = Set(explicitPairs.map(\.name))
    let transactionPairs = pairs(from: transaction).filter { !explicitNames.contains($0.name) }
    let merged = (transactionPairs + explicitPairs).map(\.raw).joined(separator: "; ")
    return merged.isEmpty ? nil : merged
}

extension JSRuntime {
    static func performHostHTTPRequest(
        session: URLSession,
        request: URLRequest,
        protectsManagedCredential: Bool,
        pluginHeaderNames: Set<String>,
        rejectsCrossOriginRedirects: Bool,
        followRedirects: Bool,
        cookieState: ManagedCredentialCookieState?
    ) async throws -> PluginHTTPFlightSnapshot {
        do {
            let data: Data
            let response: URLResponse
            if protectsManagedCredential {
                let delegate = ManagedCredentialRequestDelegate(
                    originalURL: request.url,
                    pluginHeaderNames: pluginHeaderNames,
                    rejectsCrossOriginRedirects: rejectsCrossOriginRedirects,
                    followRedirects: followRedirects,
                    cookieState: cookieState
                )
                (data, response) = try await session.data(for: request, delegate: delegate)
            } else {
                (data, response) = try await session.data(for: request)
            }
            guard let http = response as? HTTPURLResponse else {
                throw PluginHTTPFlightFailure(
                    domain: "AngelLive.HostHTTP",
                    code: 1,
                    receivedHTTPResponse: false,
                    message: "Host HTTP response was not HTTP"
                )
            }
            await cookieState?.absorb(http)
            var headers = http.allHeaderFields.reduce(into: [String: String]()) { result, item in
                if let key = item.key as? String {
                    result[key] = String(describing: item.value)
                }
            }
            if headers["Set-Cookie"] == nil,
               let setCookie = http.value(forHTTPHeaderField: "Set-Cookie") {
                headers["Set-Cookie"] = setCookie
            }
            return PluginHTTPFlightSnapshot(
                data: data,
                statusCode: http.statusCode,
                headers: headers,
                responseURL: http.url?.absoluteString ?? request.url?.absoluteString ?? "",
                setCookies: LoginTransactionStore.setCookieHeaders(from: http),
                requestContainsCookieHeader: SensitivePluginHTTPConsoleSummary.containsCookieHeader(
                    request.value(forHTTPHeaderField: "Cookie")
                ),
                requestCookieDiagnostics: SensitivePluginHTTPConsoleSummary.cookieHeaderDiagnostics(
                    request.value(forHTTPHeaderField: "Cookie")
                )
            )
        } catch let failure as PluginHTTPFlightFailure {
            throw failure
        } catch {
            throw PluginHTTPFlightFailure(error: error)
        }
    }

    static func performLoginTransactionHTTPRequest(
        session: URLSession,
        request: URLRequest,
        pluginId: String,
        transactionId: String,
        store: LoginTransactionStore,
        followRedirects: Bool,
        explicitCookieHeader: String?,
        pluginHeaderNames: Set<String>,
        credentialDomains: [String],
        restrictToCredentialDomains: Bool
    ) async throws -> PluginHTTPFlightSnapshot {
        do {
            try Task.checkCancellation()
            let redirectDelegate = LoginTransactionRedirectDelegate(
                pluginId: pluginId,
                transactionId: transactionId,
                store: store,
                followRedirects: followRedirects,
                explicitCookieHeader: explicitCookieHeader,
                pluginHeaderNames: pluginHeaderNames,
                credentialDomains: credentialDomains,
                originalURL: request.url,
                restrictToCredentialDomains: restrictToCredentialDomains
            )
            let (data, response) = try await session.data(for: request, delegate: redirectDelegate)
            guard let http = response as? HTTPURLResponse else {
                throw PluginHTTPFlightFailure(
                    domain: "AngelLive.HostHTTP",
                    code: 1,
                    receivedHTTPResponse: false,
                    message: "Host HTTP response was not HTTP"
                )
            }

            let redirectSnapshot = await redirectDelegate.state.snapshot()
            if let failure = redirectSnapshot.failure { throw failure }

            let finalSetCookies = LoginTransactionStore.setCookieHeaders(from: http)
            guard let responseURL = http.url ?? request.url else {
                throw PluginHTTPFlightFailure(
                    domain: "AngelLive.HostHTTP",
                    code: 1,
                    receivedHTTPResponse: true,
                    message: "Host HTTP response URL was missing"
                )
            }
            try await store.absorb(
                pluginId: pluginId,
                transactionId: transactionId,
                setCookieHeaders: finalSetCookies,
                responseURL: responseURL
            )
            try Task.checkCancellation()

            var headers = http.allHeaderFields.reduce(into: [String: String]()) { result, item in
                if let key = item.key as? String {
                    result[key] = String(describing: item.value)
                }
            }
            if headers["Set-Cookie"] == nil,
               let setCookie = http.value(forHTTPHeaderField: "Set-Cookie") {
                headers["Set-Cookie"] = setCookie
            }

            return PluginHTTPFlightSnapshot(
                data: data,
                statusCode: http.statusCode,
                headers: headers,
                responseURL: responseURL.absoluteString,
                setCookies: redirectSnapshot.setCookies + finalSetCookies,
                requestContainsCookieHeader: SensitivePluginHTTPConsoleSummary.containsCookieHeader(
                    request.value(forHTTPHeaderField: "Cookie")
                ),
                requestCookieDiagnostics: SensitivePluginHTTPConsoleSummary.cookieHeaderDiagnostics(
                    request.value(forHTTPHeaderField: "Cookie")
                )
            )
        } catch let failure as PluginHTTPFlightFailure {
            throw failure
        } catch {
            throw PluginHTTPFlightFailure(error: error)
        }
    }
}

extension JSRuntime {
    static func performSilentSSORedirectProbe(
        url: URL, userAgent: String?, session: URLSession, pluginId: String,
        transactionId: String, store: LoginTransactionStore,
        credentialDomains: [String], timeout: TimeInterval = 15
    ) async throws {
        guard isAllowedManagedCredentialTransport(url),
              isManifestManagedCredentialDestination(url, credentialDomains: credentialDomains) else {
            throw LoginTransactionError.invalidCookieScope
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpShouldHandleCookies = false
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(try await store.cookieHeaderForNativeRouting(
            pluginId: pluginId, transactionId: transactionId, for: url
        ), forHTTPHeaderField: "Cookie")
        _ = try await performLoginTransactionHTTPRequest(
            session: session, request: request, pluginId: pluginId, transactionId: transactionId,
            store: store, followRedirects: true, explicitCookieHeader: nil,
            pluginHeaderNames: [], credentialDomains: credentialDomains, restrictToCredentialDomains: true
        )
    }
}
