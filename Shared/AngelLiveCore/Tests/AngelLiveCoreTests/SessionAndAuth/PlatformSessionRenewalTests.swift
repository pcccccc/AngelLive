import Foundation
import Synchronization
import Testing
@testable import AngelLiveCore

@Suite(.serialized) struct PlatformSessionRenewalTests {
    @Test func sanitizerIgnoresExpiredAndEmptyAuthenticationSignals() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        func cookie(_ name: String, _ value: String, _ domain: String, _ path: String, expires: Date? = nil) throws -> HTTPCookie {
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: name, .value: value, .domain: domain, .path: path
            ]
            properties[.expires] = expires
            return try #require(HTTPCookie(properties: properties))
        }
        let flow = ManifestLoginFlow(
            loginURL: "https://login.example.invalid", cookieDomains: ["example.invalid"],
            authSignalCookies: ["auth_signal"], uidCookieNames: ["account_hint"]
        )
        let expired = try cookie("auth_signal", "fixture-stale", "example.invalid", "/", expires: now)
        let empty = try cookie("auth_signal", "", "login.example.invalid", "/")
        let parent = try cookie("account_hint", "source-a", ".example.invalid", "/")
        let narrow = try cookie("account_hint", "source-b", "login.example.invalid", "/")
        let path = try cookie("account_hint", "source-c", ".example.invalid", "/account")
        let unrelated = try cookie("auth_signal", "fixture-other", "unrelated.invalid", "/")
        let cookies = [path, narrow, expired, empty, unrelated, parent]
        #expect(!PlatformCookieSanitizer.containsAuthenticatedCookie(in: cookies, loginFlow: flow, now: now))
        #expect(PlatformCookieSanitizer.extractUID(from: cookies, loginFlow: flow, now: now) == "source-a")
        let signature = PlatformCookieSanitizer.makeCookieSignature(from: cookies, allowedDomains: flow.cookieDomains, now: now)
        #expect(signature == "account_hint=source-a;auth_signal=")
        #expect(signature == PlatformCookieSanitizer.makeCookieSignature(
            from: Array(cookies.reversed()), allowedDomains: flow.cookieDomains, now: now
        ))
    }

    @Test func firstRequestHydratesAndRotatesAcrossAuthorizedRedirects() async throws {
        let fixture = try RenewalFixture()
        defer { fixture.remove() }
        try await fixture.persistOriginal()
        let metadataRevision = await fixture.sessions.metadataRevision(pluginId: fixture.pluginId)
        let runtime = try fixture.plugins.resolve(pluginId: fixture.pluginId).runtime
        LiveParsePlatformSessionVault.restore(platformId: fixture.pluginId, session: nil)
        let result: RenewalHTTPResult = try await fixture.call("slide")
        #expect(result.status == 200)
        #expect(result.hidden)
        #expect(fixture.requests("slide").first?.cookie == ["session_token": "fixture-old", "sso_ticket": "fixture-sso"])
        #expect(fixture.requests("slide-middle").first?.cookie["session_token"] == "fixture-middle")
        #expect(fixture.requests("slide-middle").first?.cookie["sso_ticket"] == "fixture-sso")
        #expect(fixture.requests("slide-final").first?.cookie["session_token"] == "fixture-middle")
        #expect(fixture.requests("slide-final").first?.cookie["sso_ticket"] == nil)
        let persisted = try #require(await fixture.sessions.getSession(pluginId: fixture.pluginId))
        #expect(persisted.cookie == "session_token=fixture-new")
        #expect(persisted.csrf == "fixture-csrf")
        #expect(persisted.refreshToken == "fixture-refresh")
        #expect(LiveParsePlatformSessionVault.session(for: fixture.pluginId)?.cookie == persisted.cookie)
        #expect(await fixture.sessions.metadataRevision(pluginId: fixture.pluginId) == metadataRevision)
        #expect(try fixture.plugins.resolve(pluginId: fixture.pluginId).runtime === runtime)
    }

    @Test func redirectOutsideManifestDropsCookiesAndRejectsExternalMutations() async throws {
        let fixture = try RenewalFixture()
        defer { fixture.remove() }
        try await fixture.persistOriginal()
        let result: RenewalHTTPResult = try await fixture.call("leave")
        #expect(result.status == 200)
        #expect(result.hidden)
        #expect(fixture.requests("external").first?.cookie.isEmpty == true)
        #expect(await fixture.sessions.getSession(pluginId: fixture.pluginId)?.cookie == RenewalFixture.original)
    }

    @Test func insecureRedirectStopsAtResponseWithoutSendingCredentials() async throws {
        let fixture = try RenewalFixture()
        defer { fixture.remove() }
        try await fixture.persistOriginal()
        let control: RenewalHTTPResult = try await fixture.call("downgradeControl")
        #expect(control.status == 200)
        #expect(fixture.requests("secure-final").count == 1)
        let result: RenewalHTTPResult = try await fixture.call("downgrade")
        #expect(result.status == 302)
        #expect(fixture.requests("downgrade").first?.cookie["session_token"] == "fixture-old")
        #expect(fixture.requests("cleartext").isEmpty)
        #expect(await fixture.sessions.getSession(pluginId: fixture.pluginId)?.cookie == RenewalFixture.original)
    }

    @Test func deletingLastCookieDoesNotClearSession() async throws {
        let fixture = try RenewalFixture()
        defer { fixture.remove() }
        let original = "session_token=fixture-old"
        try await fixture.persistOriginal(cookie: original)
        let result: RenewalHTTPResult = try await fixture.call("deleteLast")
        #expect(result.status == 200)
        #expect(fixture.requests("delete-last").first?.cookie == ["session_token": "fixture-old"])
        #expect(await fixture.sessions.getSession(pluginId: fixture.pluginId)?.cookie == original)
        #expect(LiveParsePlatformSessionVault.session(for: fixture.pluginId)?.cookie == original)
    }

    @Test(arguments: [true, false])
    func renewalWithoutValidationRequiresNewAuthenticationSignal(_ signal: Bool) async throws {
        let fixture = try RenewalFixture(supportsValidation: false, refreshSignal: signal)
        defer { fixture.remove() }
        try await fixture.persistOriginal()
        let renewed = await fixture.renew()
        #expect(fixture.requests("refresh").count == 1)
        #expect(fixture.requests("validate").isEmpty)
        #expect(renewed == signal)
        #expect(await fixture.sessions.getSession(pluginId: fixture.pluginId)?.cookie == (signal ? RenewalFixture.renewed : RenewalFixture.original))
    }

    @Test(arguments: [false, true]) @MainActor
    func refreshConsoleOmitsSensitiveValues(_ fail: Bool) async throws {
        let console = PluginConsoleService.shared
        let key = GeneralSettingModel.globalDeveloperMode
        let previous = UserDefaults.shared.object(forKey: key)
        UserDefaults.shared.set(true, forKey: key)
        defer {
            if let previous { UserDefaults.shared.set(previous, forKey: key) }
            else { UserDefaults.shared.removeObject(forKey: key) }
        }
        let fixture = try RenewalFixture(consoleFailure: fail, consolePayload: true)
        defer { fixture.remove() }
        try await fixture.persistOriginal()
        #expect(await fixture.renew() == !fail)
        let transaction = try #require(fixture.requests("refresh").first?.transactionID)
        #expect(!transaction.isEmpty)
        let entry = try #require(console.entries.first { $0.tag == fixture.pluginId && $0.method == "refreshCredential" })
        let content = [entry.requestBody, entry.responseBody, entry.errorMessage].compactMap { $0 }.joined(separator: " ")
        for secret in [transaction, "fixture-old", "fixture-sso", "fixture-new"] {
            #expect(!content.contains(secret))
        }
        #expect(entry.requestBody != nil)
        if fail { #expect(entry.errorMessage != nil) } else { #expect(entry.responseBody != nil) }
    }

    @Test func anonymousResponseDoesNotCreateSession() async throws {
        let fixture = try RenewalFixture()
        defer { fixture.remove() }
        let result: RenewalHTTPResult = try await fixture.call("anonymous")
        #expect(result.hidden)
        #expect(await fixture.sessions.getSession(pluginId: fixture.pluginId) == nil)
        #expect(LiveParsePlatformSessionVault.session(for: fixture.pluginId)?.cookie == "")
    }

    @Test(arguments: ["public-suffix", "foreign-domain", "host-prefix", "secure-prefix"])
    func invalidSlidingUpdatesPreserveSession(_ path: String) async throws {
        let fixture = try RenewalFixture()
        defer { fixture.remove() }
        try await fixture.persistOriginal()
        let _: RenewalHTTPResult = try await fixture.call(path.replacingOccurrences(of: "-", with: "_"))
        #expect(await fixture.sessions.getSession(pluginId: fixture.pluginId)?.cookie == RenewalFixture.original)
    }

    @Test(arguments: ["playback", "quality", "authRequired", "validate", "status"])
    func pluginRenewalRetriesBusinessEntrypoints(_ entryPoint: String) async throws {
        let fixture = try RenewalFixture()
        defer { fixture.remove() }
        try await fixture.persistOriginal()
        let active = try await LoginTransactionStore.shared.begin(pluginId: fixture.pluginId)
        do {
            switch entryPoint {
            case "playback":
                let lines = try await LiveParseJSPlatformManager.getPlayArgs(
                    platform: fixture.platform, roomId: "room-a", userId: nil, context: [:],
                    pluginManager: fixture.plugins
                )
                #expect(lines.first?.qualitys.first?.playbackHints?.authLimit == nil)
                #expect(fixture.requests("playback").count == 2)
            case "quality":
                let lines = try await LiveParseJSPlatformManager.getPlayArgsWithQuality(
                    platform: fixture.platform, roomId: "room-a", userId: nil, quality: ["rate": 1],
                    pluginManager: fixture.plugins
                )
                #expect(lines.first?.qualitys.first?.playbackHints?.authLimit == nil)
                #expect(fixture.requests("playback").count == 2)
            case "authRequired":
                let result: [String: Bool] = try await fixture.call("requireAuth")
                #expect(result["authenticated"] == true)
                #expect(fixture.requests("playback").count == 2)
            case "status":
                // Prime JavaScriptCore and the mock transport before exercising
                // the account page's production lookup deadline.
                let warmup: RenewalHTTPResult = try await fixture.call("warmup")
                #expect(warmup.status == 401)
                #expect(await fixture.sessions.fetchCredentialStatus(pluginId: fixture.pluginId, pluginManager: fixture.plugins)?.state == "valid")
                #expect(fixture.requests("validate").count == 3)
            default:
                let result = await fixture.sessions.validateSession(pluginId: fixture.pluginId, pluginManager: fixture.plugins)
                guard case .valid = result else { Issue.record("Expected a validated renewed session"); break }
                #expect(fixture.requests("validate").count == 2)
            }
            #expect(fixture.requests("refresh").count == 1)
            #expect(fixture.requests("refresh").first?.cookie["sso_ticket"] == "fixture-sso")
            #expect(await fixture.sessions.getSession(pluginId: fixture.pluginId)?.cookie == RenewalFixture.renewed)
            #expect(await LoginTransactionStore.shared.isActive(pluginId: fixture.pluginId, transactionId: active))
        } catch {
            try await LoginTransactionStore.shared.discard(pluginId: fixture.pluginId, transactionId: active)
            throw error
        }
        try await LoginTransactionStore.shared.discard(pluginId: fixture.pluginId, transactionId: active)
    }

    @Test func redirectProbeRenewsWhenPluginHookIsAbsent() async throws {
        let fixture = try RenewalFixture(hasRefresh: false)
        defer { fixture.remove() }
        try await fixture.persistOriginal()
        #expect(await fixture.renew())
        #expect(fixture.requests("login").first?.cookie["sso_ticket"] == "fixture-sso")
        #expect(fixture.requests("exchange").first?.cookie["anonymous_device"] == "fixture-seeded")
        #expect(await fixture.sessions.getSession(pluginId: fixture.pluginId)?.cookie?.contains("session_token=fixture-new") == true)
    }

    @Test(arguments: ["playback", "quality"])
    func membershipLimitDoesNotRenew(_ entryPoint: String) async throws {
        let fixture = try RenewalFixture(membership: true)
        defer { fixture.remove() }
        try await fixture.persistOriginal()
        if entryPoint == "playback" {
            _ = try await LiveParseJSPlatformManager.getPlayArgs(platform: fixture.platform, roomId: "room-a", userId: nil, context: [:], pluginManager: fixture.plugins)
        } else {
            _ = try await LiveParseJSPlatformManager.getPlayArgsWithQuality(platform: fixture.platform, roomId: "room-a", userId: nil, quality: ["rate": 1], pluginManager: fixture.plugins)
        }
        #expect(fixture.requests("playback").count == 1)
        #expect(fixture.requests("refresh").isEmpty)
        #expect(fixture.requests("login").isEmpty)
        #expect(await fixture.sessions.getSession(pluginId: fixture.pluginId)?.cookie == RenewalFixture.original)
    }

    @Test(arguments: ["expired", "unsupported"])
    func refreshOutcomeControlsHTTPFallback(_ state: String) async throws {
        let fixture = try RenewalFixture(refreshState: state)
        defer { fixture.remove() }
        try await fixture.persistOriginal()
        let renewed = await fixture.renew()
        if state == "expired" {
            #expect(!renewed)
            #expect(fixture.requests("login").isEmpty)
            #expect(await fixture.sessions.getSession(pluginId: fixture.pluginId)?.cookie == RenewalFixture.original)
        } else {
            #expect(renewed)
            #expect(fixture.requests("login").count == 1)
            #expect(fixture.requests("login").first?.userAgent == "FixtureAgent/1")
        }
    }

    @Test(arguments: ["fixture-old", "fixture-new", String(repeating: "x", count: 257)])
    func renewalRejectsSensitiveOrOversizedUID(_ proposedUID: String) async throws {
        let fixture = try RenewalFixture(proposedUID: proposedUID)
        defer { fixture.remove() }
        try await fixture.persistOriginal()
        #expect(await fixture.renew())
        #expect(await fixture.sessions.getSession(pluginId: fixture.pluginId)?.uid == "fixture-account-original")
    }

    @Test func slidingCookieRotationDoesNotSatisfyRejectedCredential() async throws {
        let fixture = try RenewalFixture()
        defer { fixture.remove() }
        try await fixture.persistOriginal()
        let rejectedRevision = LiveParsePlatformSessionVault.revision(for: fixture.pluginId)

        await fixture.sessions.persistSlidingCookieRotation(
            pluginId: fixture.pluginId, expectedRevision: rejectedRevision,
            updates: ["anonymous_device": "fixture-visitor"], removals: []
        )
        let slidingRevision = LiveParsePlatformSessionVault.revision(for: fixture.pluginId)
        try #require(slidingRevision != rejectedRevision)
        let rotated = await fixture.sessions.getSession(pluginId: fixture.pluginId)
        try #require(rotated?.cookie?.contains("session_token=fixture-old") == true)

        #expect(await fixture.renew(rejectedRevision: rejectedRevision))
        #expect(fixture.requests("refresh").count == 1)
        #expect(fixture.requests("refresh").first?.cookie["anonymous_device"] == "fixture-visitor")
        let renewed = await fixture.sessions.getSession(pluginId: fixture.pluginId)
        #expect(renewed?.cookie == "anonymous_device=fixture-visitor; session_token=fixture-new; sso_ticket=fixture-sso")

        #expect(await fixture.renew(rejectedRevision: slidingRevision))
        #expect(fixture.requests("refresh").count == 1)
    }

    @Test func failedValidationPreservesSessionAndEnforcesCooldown() async throws {
        let fixture = try RenewalFixture(validation: .expired)
        defer { fixture.remove() }
        try await fixture.persistOriginal()
        async let a = fixture.renew()
        async let b = fixture.renew()
        let results = await [a, b]
        #expect(results == [false, false])
        #expect(await !fixture.renew())
        #expect(fixture.requests("refresh").count == 1)
        #expect(await fixture.sessions.getSession(pluginId: fixture.pluginId)?.cookie == RenewalFixture.original)
    }

    @Test(.timeLimit(.minutes(1))) func logoutDuringCandidateValidationCannotRestoreSession() async throws {
        let fixture = try RenewalFixture(validation: .pending)
        defer { fixture.remove() }
        try await fixture.persistOriginal()
        let renewal = Task {
            let result = await fixture.renew()
            fixture.continuation.finish()
            return result
        }
        defer { renewal.cancel() }
        var events = fixture.events.makeAsyncIterator()
        var validationStarted = false
        while let event = await events.next() {
            if event == "validate" {
                validationStarted = true
                break
            }
        }
        #expect(validationStarted)
        await fixture.sessions.clearSession(pluginId: fixture.pluginId)
        let renewed = await renewal.value
        #expect(!renewed)
        #expect(await fixture.sessions.getSession(pluginId: fixture.pluginId) == nil)
        #expect(LiveParsePlatformSessionVault.session(for: fixture.pluginId)?.cookie == "")
    }
}

private struct RenewalHTTPResult: Decodable {
    let status: Int
    let hidden: Bool
}

private struct RenewalFixture: Sendable {
    static let original = "session_token=fixture-old; sso_ticket=fixture-sso"
    static let renewed = "session_token=fixture-new; sso_ticket=fixture-sso"

    let id: String
    let root: URL
    let pluginId: String
    let sessions: PlatformSessionManager
    let plugins: LiveParsePluginManager
    let transport: URLSession
    let events: AsyncStream<String>
    let continuation: AsyncStream<String>.Continuation

    var platform: LiveParseJSPlatform { .init(pluginId: pluginId, liveTypes: []) }

    init(hasRefresh: Bool = true, validation: RenewalURLProtocol.Validation = .normal, membership: Bool = false, refreshState: String = "completed", proposedUID: String = "fixture-account", supportsValidation: Bool = true, refreshSignal: Bool = true, consoleFailure: Bool = false, consolePayload: Bool = false) throws {
        let id = UUID().uuidString.lowercased()
        self.id = id
        root = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        pluginId = "renewal-\(id).fixture.plugin"
        let defaults = try #require(UserDefaults(suiteName: id))
        sessions = PlatformSessionManager(defaults: defaults, secretBacking: RenewalSecretBacking())
        let stream = AsyncStream.makeStream(of: String.self)
        events = stream.stream
        continuation = stream.continuation
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RenewalURLProtocol.self]
        configuration.httpCookieStorage = nil
        transport = URLSession(configuration: configuration)
        let storage = try LiveParsePluginStorage(baseDirectory: root)
        try storage.ensureDirectories()
        let directory = storage.pluginVersionDirectory(pluginId: pluginId, version: "1.0.0")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let manifest = LiveParsePluginManifest(
            pluginId: pluginId, version: "1.0.0", apiVersion: 1, displayName: "Fixture",
            liveTypes: ["fixture.plugin"], entry: "index.js", auth: .init(supportsValidation: supportsValidation),
            loginFlow: .init(
                loginURL: "https://www.example.invalid/\(id)/login", userAgent: "FixtureAgent/1",
                cookieDomains: ["example.invalid"], authSignalCookies: ["session_token"]
            )
        )
        try JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent("manifest.json"))
        let refresh = hasRefresh ? """
        async refreshCredential(input) {
          if (!Host.capabilities.credentialRefresh || Host.session.getCookieHeader() !== "") throw new Error("Invalid refresh boundary");
          if ("\(refreshState)" !== "completed") return { state: "\(refreshState)" };
          await request("refresh", "login_transaction", input.transactionId);
          if (\(consoleFailure)) throw new Error(input.transactionId + " fixture-old fixture-sso fixture-new");
          return { state: "completed", uid: \(consolePayload ? "input.transactionId + ' fixture-old fixture-sso fixture-new'" : "'\(proposedUID)'") };
        },
        """ : ""
        let script = """
        async function request(path, authMode = "platform_cookie", transactionId) {
          return await Host.http.request({ url: "https://www.example.invalid/\(id)/" + path, authMode, transactionId, headers: transactionId ? {"X-Fixture-Transaction": transactionId} : {} });
        }
        async function inspect(path) {
          const r = await request(path);
          return { status: r.status, hidden: r.setCookies.length === 0 && !Object.keys(r.headers).some(k => k.toLowerCase() === "set-cookie") };
        }
        globalThis.LiveParsePlugin = {
          apiVersion: 1,
          \(refresh)
          slide() { return inspect("slide"); },
          leave() { return inspect("leave"); },
          downgrade() { return inspect("downgrade"); },
          downgradeControl() { return inspect("downgrade-control"); },
          deleteLast() { return inspect("delete-last"); },
          anonymous() { return inspect("anonymous"); },
          public_suffix() { return inspect("public-suffix"); },
          foreign_domain() { return inspect("foreign-domain"); },
          host_prefix() { return inspect("host-prefix"); },
          secure_prefix() { return inspect("secure-prefix"); },
          warmup() { return inspect("playback"); },
          async validateCredential() {
            const signingCookie = Host.session.getCookieHeader();
            const r = await request("validate");
            if (r.status === 200 && !signingCookie.split("; ").includes("session_token=fixture-new")) {
              throw new Error("The signing runtime could not read its candidate");
            }
            return { state: r.status === 200 ? "valid" : "expired" };
          },
          async requireAuth() {
            const r = await request("playback");
            if (r.status !== 200) throw new Error("LP_PLUGIN_ERROR:" + JSON.stringify({code: "AUTH_REQUIRED", message: "Login required"}));
            return { authenticated: true };
          },
          async getPlayback() {
            const r = await request("playback");
            const lock = r.status === 200 ? {} : {authLimit: {reason: "\(membership ? "membership_required" : "login_required")"}};
            return [{cdn: "source-a", qualitys: [{
              roomId: "room-a", title: "Fixture", qn: 1, url: "https://example.invalid/stream",
              liveCodeType: "m3u8", liveType: "fixture.plugin", playbackHints: lock
            }]}];
          }
        };
        """
        try Data(script.utf8).write(to: directory.appendingPathComponent("index.js"))
        plugins = LiveParsePluginManager(
            storage: storage, session: transport,
            apiTokenVault: PlatformAPITokenVault(storage: RenewalAPITokenBacking()),
            sessionManager: sessions
        )
        RenewalURLProtocol.register(id, validation: validation, refreshSignal: refreshSignal, continuation: continuation)
    }

    func persistOriginal(cookie: String = Self.original) async throws {
        await sessions.updateSession(pluginId: pluginId, data: .init(
            cookie: cookie, csrf: "fixture-csrf", refreshToken: "fixture-refresh", uid: "fixture-account-original",
            source: .local, state: .authenticated
        ))
        try #require(await sessions.getSession(pluginId: pluginId)?.cookie == cookie)
    }

    func call<T: Decodable>(_ function: String) async throws -> T {
        try await plugins.callDecodable(pluginId: pluginId, function: function)
    }

    func renew(rejectedRevision: String? = nil) async -> Bool {
        await sessions.renewSessionIfNeeded(
            pluginId: pluginId, rejectedVaultRevision: rejectedRevision, pluginManager: plugins, postMetadataNotification: false
        )
    }

    func requests(_ path: String) -> [RenewalURLProtocol.Request] {
        RenewalURLProtocol.requests(id, for: path)
    }

    func remove() {
        transport.invalidateAndCancel()
        continuation.finish()
        RenewalURLProtocol.remove(id)
        LiveParsePlatformSessionVault.restore(platformId: pluginId, session: nil)
        UserDefaults(suiteName: id)?.removePersistentDomain(forName: id)
        try? FileManager.default.removeItem(at: root)
    }
}

private final class RenewalSecretBacking: SessionSecretBacking {
    private let values = Mutex<[String: Data]>([:])
    func read(account: String) -> Data? { values.withLock { $0[account] } }
    func write(_ data: Data, account: String) throws { values.withLock { $0[account] = data } }
    func delete(account: String) { values.withLock { $0[account] = nil } }
}

private struct RenewalAPITokenBacking: APITokenStorage {
    func read(pluginId: String) throws -> Data? { nil }
    func write(_ data: Data, pluginId: String) throws { throw CocoaError(.fileWriteNoPermission) }
    func delete(pluginId: String) throws {}
}

private final class RenewalURLProtocol: URLProtocol {
    enum Validation: Sendable { case normal, expired, pending }
    struct Request {
        let path: String
        let cookie: [String: String]
        let userAgent: String?
        let transactionID: String?
    }
    struct Route {
        let validation: Validation
        let refreshSignal: Bool
        let continuation: AsyncStream<String>.Continuation
        var requests: [Request] = []
    }
    private static let routes = Mutex<[String: Route]>([:])

    static func register(_ id: String, validation: Validation, refreshSignal: Bool, continuation: AsyncStream<String>.Continuation) {
        routes.withLock { $0[id] = Route(validation: validation, refreshSignal: refreshSignal, continuation: continuation) }
    }
    static func remove(_ id: String) { routes.withLock { $0[id] = nil } }
    static func requests(_ id: String, for path: String) -> [Request] {
        routes.withLock { $0[id]?.requests.filter { $0.path == path } ?? [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.pathComponents.count == 3 else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let id = url.pathComponents[1]
        let path = url.lastPathComponent
        let cookie = LiveParsePlatformSessionVault.cookieValues(in: request.value(forHTTPHeaderField: "Cookie") ?? "")
        let route = Self.routes.withLock { routes -> Route? in
            routes[id]?.requests.append(Request(path: path, cookie: cookie, userAgent: request.value(forHTTPHeaderField: "User-Agent"), transactionID: request.value(forHTTPHeaderField: "X-Fixture-Transaction")))
            return routes[id]
        }
        guard let route else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        route.continuation.yield(path)
        let authenticated = cookie["session_token"] == "fixture-new"
        switch path {
        case "slide":
            redirect(url, to: "https://passport.example.invalid/\(id)/slide-middle",
                     cookie: "session_token=fixture-middle; Path=/; Secure")
        case "slide-middle":
            redirect(url, to: "https://passport.example.invalid/\(id)/slide-final",
                     cookie: "sso_ticket=; Max-Age=0; Path=/; Secure")
        case "slide-final":
            respond(url, status: 200, cookie: "session_token=fixture-new; Path=/; Secure")
        case "leave":
            redirect(url, to: "https://unrelated.invalid/\(id)/external", cookie: nil)
        case "downgrade", "downgrade-control":
            let target = path == "downgrade" ? "http://passport.example.invalid/\(id)/cleartext" : "https://passport.example.invalid/\(id)/secure-final"
            guard let destination = URL(string: target), let response = HTTPURLResponse(
                url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": target]
            ) else { return }
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: destination), redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        case "secure-final", "cleartext":
            respond(url, status: 200)
        case "delete-last":
            respond(url, status: 200, cookie: "session_token=; Max-Age=0; Path=/; Secure")
        case "external", "anonymous":
            respond(url, status: 200, cookie: "session_token=fixture-visitor; Path=/; Secure")
        case "public-suffix":
            respond(url, status: 200, cookie: "session_token=fixture-bad; Domain=com; Path=/; Secure")
        case "foreign-domain":
            respond(url, status: 200, cookie: "session_token=fixture-bad; Domain=evil.invalid; Path=/; Secure")
        case "host-prefix":
            respond(url, status: 200, cookie: "__Host-token=fixture-bad; Domain=example.invalid; Path=/; Secure")
        case "secure-prefix":
            respond(url, status: 200, cookie: "__Secure-token=fixture-bad; Path=/")
        case "login":
            redirect(url, to: "https://passport.example.invalid/\(id)/exchange",
                     cookie: "anonymous_device=fixture-seeded; Path=/; Secure")
        case "refresh":
            respond(url, status: 200, cookie: route.refreshSignal ? "session_token=fixture-new; Path=/; Secure" : "anonymous_device=fixture-tracking; Path=/; Secure")
        case "exchange":
            respond(url, status: 200, cookie: "session_token=fixture-new; Path=/; Secure")
        case "validate":
            if route.validation != .pending || !authenticated {
                respond(url, status: authenticated && route.validation == .normal ? 200 : 401)
            }
        case "playback":
            respond(url, status: authenticated ? 200 : 401)
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
        }
    }

    private func redirect(_ url: URL, to target: String, cookie: String?) {
        guard let destination = URL(string: target) else { return }
        var headers = ["Location": target]
        headers["Set-Cookie"] = cookie
        guard let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: headers) else { return }
        client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: destination), redirectResponse: response)
    }

    private func respond(_ url: URL, status: Int, cookie: String? = nil) {
        let headers = cookie.map { ["Set-Cookie": $0] }
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}
