import Foundation
import Testing

@testable import AngelLiveCore

extension LoginTransactionStoreTests {
    @Test("login_transaction HTTP merges Cookie precedence and absorbs repeated Set-Cookie")
    func hostHTTPBridge() async throws {
        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: "fixture.plugin")
        try await store.seed(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            cookies: ["jar": "original", "shared": "from-jar"],
            domain: "login-transaction.invalid"
        )

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginTransactionURLProtocol.self]
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let runtime = JSRuntime(
            pluginId: "fixture.plugin",
            session: session,
            loginTransactionStore: store
        )
        try await runtime.evaluate(script: """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              async probe(input) {
                return await Host.http.request({
                  url: "https://login-transaction.invalid/capture-direct-private",
                  method: "GET",
                  headers: { Cookie: "jar=explicit; plugin=two" },
                  authMode: "login_transaction",
                  transactionId: input.transactionId,
                  singleFlightKey: "must-be-ignored",
                  successCacheTTLms: 60000
                });
              }
            };
            """)

        let value = try await runtime.callPluginFunction(
            name: "probe",
            payload: ["transactionId": transactionId]
        )
        let response = try #require(value as? [String: Any])
        #expect(response["bodyText"] as? String == "ok")
        let sentCookie = try #require(LoginTransactionURLProtocol.capturedHeader(
            named: "Cookie",
            for: "/capture-direct-private"
        ))
        #expect(sentCookie.contains("jar=explicit"))
        #expect(!sentCookie.contains("jar=original"))
        #expect(sentCookie.contains("shared=from-jar"))
        #expect(sentCookie.contains("plugin=two"))

        let setCookies = try #require(response["setCookies"] as? [String])
        #expect(setCookies.isEmpty)
        let headers = try #require(response["headers"] as? [String: String])
        #expect(!headers.keys.contains { $0.caseInsensitiveCompare("Set-Cookie") == .orderedSame })

        let callbackCookie = try await store.cookieHeader(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            for: URL(string: "https://login-transaction.invalid/callback/result")
        )
        #expect(callbackCookie.contains("server=three"))
        #expect(callbackCookie.contains("callback=four"))
    }

    @Test("create and poll automatically share transaction Cookies across manifest login domains")
    func loginChallengeAutomaticallyRoutesCrossDomainTransactionCookies() async throws {
        let owner = "cross-domain-fixture.plugin"
        let vaultSnapshot = LiveParsePlatformSessionVault.session(for: owner)
        defer { LiveParsePlatformSessionVault.restore(platformId: owner, session: vaultSnapshot) }
        LiveParsePlatformSessionVault.update(
            platformId: owner,
            cookie: "account=committed-user-value",
            uid: nil
        )

        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: owner)
        try await store.absorb(
            pluginId: owner,
            transactionId: transactionId,
            setCookieHeaders: ["anonymous_device=transaction-value; Path=/; Secure"],
            responseURL: try #require(URL(string: "https://registration-source.invalid/register/"))
        )
        let normallyScoped = try await store.cookieHeader(
            pluginId: owner,
            transactionId: transactionId,
            for: URL(string: "https://login-destination.invalid/check/")
        )
        #expect(normallyScoped.isEmpty)

        let createPath = "/capture-create-transaction-cookie"
        let pollPath = "/capture-poll-transaction-cookie"
        LoginTransactionURLProtocol.resetCapturedHeaders(for: createPath)
        LoginTransactionURLProtocol.resetCapturedHeaders(for: pollPath)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginTransactionURLProtocol.self]
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let runtime = JSRuntime(
            pluginId: owner,
            session: session,
            loginTransactionStore: store,
            credentialDomains: ["login-destination.invalid"]
        )
        try await runtime.evaluate(script: """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              async createLoginChallenge(input) {
                return await Host.http.request({
                  url: "https://login-destination.invalid" + input.path,
                  authMode: "login_transaction",
                  transactionId: input.transactionId
                });
              },
              async pollLoginChallenge(input) {
                return await Host.http.request({
                  url: "https://login-destination.invalid" + input.path,
                  authMode: "login_transaction",
                  transactionId: input.transactionId
                });
              }
            };
            """)

        let createValue = try await runtime.callPluginFunction(
            name: "createLoginChallenge",
            payload: ["transactionId": transactionId, "path": createPath]
        )
        let pollValue = try await runtime.callPluginFunction(
            name: "pollLoginChallenge",
            payload: ["transactionId": transactionId, "path": pollPath]
        )
        #expect((createValue as? [String: Any])?["bodyText"] as? String == "ok")
        #expect((pollValue as? [String: Any])?["bodyText"] as? String == "ok")
        let createCookie = try #require(LoginTransactionURLProtocol.capturedHeader(
            named: "Cookie",
            for: createPath
        ))
        let pollCookie = try #require(LoginTransactionURLProtocol.capturedHeader(
            named: "Cookie",
            for: pollPath
        ))
        #expect(createCookie.contains("anonymous_device=transaction-value"))
        #expect(pollCookie.contains("anonymous_device=transaction-value"))
        #expect(!createCookie.contains("committed-user-value"))
        #expect(!pollCookie.contains("committed-user-value"))
    }

    @Test("cross-domain transaction Cookie injection is skipped outside manifest destinations")
    func crossDomainTransactionCookieInjectionSkipsNonManifestDomain() async throws {
        let owner = "cross-domain-fixture.plugin"
        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: owner)
        try await store.absorb(
            pluginId: owner,
            transactionId: transactionId,
            setCookieHeaders: ["anonymous_device=transaction-value; Path=/; Secure"],
            responseURL: try #require(URL(string: "https://registration-source.invalid/register/"))
        )

        let path = "/capture-nonmanifest-explicit-inject"
        LoginTransactionURLProtocol.resetCapturedHeaders(for: path)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginTransactionURLProtocol.self]
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let runtime = JSRuntime(
            pluginId: owner,
            session: session,
            loginTransactionStore: store,
            credentialDomains: ["allowed-destination.invalid"]
        )
        try await runtime.evaluate(script: """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              async probe(input) {
                return await Host.http.request({
                  url: "https://unlisted-destination.invalid" + input.path,
                  authMode: "login_transaction",
                  transactionId: input.transactionId,
                  cookieInject: [{
                    cookieName: "anonymous_device",
                    target: "header",
                    headerName: "Cookie",
                    prefix: "anonymous_device="
                  }]
                });
              }
            };
            """)

        let value = try await runtime.callPluginFunction(
            name: "probe",
            payload: ["transactionId": transactionId, "path": path]
        )
        #expect((value as? [String: Any])?["bodyText"] as? String == "ok")
        #expect(LoginTransactionURLProtocol.capturedHeader(named: "Cookie", for: path) == nil)
    }

    @Test("external transaction bootstrap can create a Cookie for a later manifest login request")
    func externalBootstrapFeedsManifestLoginRequest() async throws {
        let owner = "external-bootstrap-fixture.plugin"
        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: owner)
        let registerPath = "/register-anonymous-cookie"
        let loginPath = "/capture-allowed-after-register"
        LoginTransactionURLProtocol.resetCapturedHeaders(for: registerPath)
        LoginTransactionURLProtocol.resetCapturedHeaders(for: loginPath)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginTransactionURLProtocol.self]
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let runtime = JSRuntime(
            pluginId: owner,
            session: session,
            loginTransactionStore: store,
            credentialDomains: ["allowed-destination.invalid"]
        )
        try await runtime.evaluate(script: """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              async probe(input) {
                var injection = [{
                  cookieName: "anonymous_device",
                  target: "header",
                  headerName: "Cookie",
                  prefix: "anonymous_device="
                }];
                await Host.http.request({
                  url: "https://registration-source.invalid" + input.registerPath,
                  authMode: "login_transaction",
                  transactionId: input.transactionId,
                  cookieInject: injection
                });
                await Host.session.seedTransactionCookies(
                  input.transactionId,
                  { anonymous_device: "credential-value" },
                  { domain: "allowed-destination.invalid", path: "/", secure: true }
                );
                return await Host.http.request({
                  url: "https://allowed-destination.invalid" + input.loginPath,
                  authMode: "login_transaction",
                  transactionId: input.transactionId,
                  cookieInject: injection
                });
              }
            };
            """)

        let value = try await runtime.callPluginFunction(
            name: "probe",
            payload: [
                "transactionId": transactionId,
                "registerPath": registerPath,
                "loginPath": loginPath
            ]
        )
        #expect((value as? [String: Any])?["bodyText"] as? String == "ok")
        #expect(LoginTransactionURLProtocol.capturedHeader(named: "Cookie", for: registerPath) == nil)
        #expect(LoginTransactionURLProtocol.capturedHeader(
            named: "Cookie",
            for: loginPath
        )?.contains("anonymous_device=credential-value") == true)
        #expect(LoginTransactionURLProtocol.capturedHeader(
            named: "Cookie",
            for: loginPath
        )?.contains("anonymous_device=transaction-value") == false)
    }

    @Test("automatic transaction Cookie routing stays inside manifest login domains")
    func automaticTransactionCookieRoutingRequiresManifestDomain() async throws {
        let owner = "scoped-auto-route.plugin"
        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: owner)
        try await store.absorb(
            pluginId: owner,
            transactionId: transactionId,
            setCookieHeaders: ["anonymous_device=transaction-value; Path=/; Secure"],
            responseURL: try #require(URL(string: "https://registration-source.invalid/register/"))
        )

        let path = "/capture-nonmanifest-auto-route"
        LoginTransactionURLProtocol.resetCapturedHeaders(for: path)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginTransactionURLProtocol.self]
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let runtime = JSRuntime(
            pluginId: owner,
            session: session,
            loginTransactionStore: store,
            credentialDomains: ["allowed-destination.invalid"]
        )
        try await runtime.evaluate(script: """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              async probe(input) {
                return await Host.http.request({
                  url: "https://unlisted-destination.invalid" + input.path,
                  authMode: "login_transaction",
                  transactionId: input.transactionId
                });
              }
            };
            """)

        let value = try await runtime.callPluginFunction(
            name: "probe",
            payload: ["transactionId": transactionId, "path": path]
        )
        #expect((value as? [String: Any])?["bodyText"] as? String == "ok")
        #expect(LoginTransactionURLProtocol.capturedHeader(named: "Cookie", for: path) == nil)
    }
}
