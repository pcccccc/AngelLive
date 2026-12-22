import Foundation
import Testing

@testable import AngelLiveCore

extension LoginTransactionStoreTests {
    @Test("redirect hops are absorbed before the redirected request is sent")
    func redirectCookies() async throws {
        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: "fixture.plugin")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginTransactionURLProtocol.self]
        configuration.httpCookieStorage = nil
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
                  url: "https://login-transaction.invalid/redirect-start",
                  authMode: "login_transaction",
                  transactionId: input.transactionId
                });
              }
            };
            """)

        let value = try await runtime.callPluginFunction(
            name: "probe",
            payload: ["transactionId": transactionId]
        )
        let response = try #require(value as? [String: Any])
        #expect(response["status"] as? Int == 200)
        #expect(response["bodyText"] as? String == "ok")
        #expect(LoginTransactionURLProtocol.capturedHeader(
            named: "Cookie",
            for: "/redirect-final"
        )?.contains("hop=middle") == true)
        let setCookies = try #require(response["setCookies"] as? [String])
        #expect(setCookies.isEmpty)
    }

    @Test("followRedirects false returns the 3xx response after absorbing its Cookie")
    func stopsRedirects() async throws {
        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: "fixture.plugin")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginTransactionURLProtocol.self]
        configuration.httpCookieStorage = nil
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
                  url: "https://login-transaction.invalid/manual-redirect",
                  authMode: "login_transaction",
                  transactionId: input.transactionId,
                  followRedirects: false
                });
              }
            };
            """)

        let value = try await runtime.callPluginFunction(
            name: "probe",
            payload: ["transactionId": transactionId]
        )
        let response = try #require(value as? [String: Any])
        #expect(response["status"] as? Int == 302)
        let transactionCookie = try await store.cookieHeader(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            for: URL(string: "https://login-transaction.invalid/redirect-final")
        )
        #expect(transactionCookie.contains("hop=middle"))
    }

    @Test("cross-origin redirects never forward the plugin's explicit Cookie header")
    func crossOriginRedirectDoesNotLeakExplicitCookie() async throws {
        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: "fixture.plugin")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginTransactionURLProtocol.self]
        configuration.httpCookieStorage = nil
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
                  url: "https://login-transaction.invalid/cross-start",
                  headers: {
                    Cookie: "explicitSecret=must-not-leak",
                    "X-Token": "header-token-must-not-leak",
                    "X-CSRF": "csrf-must-not-leak",
                    "X-Auth": "generic-auth-must-not-leak",
                    Credential: "credential-must-not-leak"
                  },
                  authMode: "login_transaction",
                  transactionId: input.transactionId
                });
              }
            };
            """)

        let value = try await runtime.callPluginFunction(
            name: "probe",
            payload: ["transactionId": transactionId]
        )
        let response = try #require(value as? [String: Any])
        let echoedCookie = (response["bodyText"] as? String) ?? ""
        #expect(!echoedCookie.contains("explicitSecret"))
        #expect(!echoedCookie.contains("initialHostOnly"))
        #expect(!echoedCookie.contains("header-token-must-not-leak"))
        #expect(!echoedCookie.contains("csrf-must-not-leak"))
        #expect(!echoedCookie.contains("generic-auth-must-not-leak"))
        #expect(!echoedCookie.contains("credential-must-not-leak"))
    }

    @Test("cross-origin redirects strip platform and dynamically injected credential headers")
    func managedCrossOriginRedirectStripsCredentials() async throws {
        let owner = "managed-redirect-\(UUID().uuidString.lowercased()).plugin"
        let vaultSnapshot = LiveParsePlatformSessionVault.session(for: owner)
        defer { LiveParsePlatformSessionVault.restore(platformId: owner, session: vaultSnapshot) }
        LiveParsePlatformSessionVault.update(
            platformId: owner,
            cookie: "vaultSession=redirect-secret",
            uid: nil
        )
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginTransactionURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let runtime = JSRuntime(
            pluginId: owner,
            session: session,
            credentialDomains: ["login-transaction.invalid"]
        )
        try await runtime.evaluate(script: """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              async probe() {
                var platform = await Host.http.request({
                  url: "https://login-transaction.invalid/cross-start",
                  headers: { "X-Token": "plugin-secret" },
                  authMode: "platform_cookie",
                  platformId: "\(owner)"
                });
                var injected = await Host.http.request({
                  url: "https://login-transaction.invalid/cross-start",
                  platformId: "\(owner)",
                  cookieInject: [{
                    cookieName: "vaultSession",
                    target: "header",
                    headerName: "X-Token"
                  }]
                });
                return [platform.bodyText, injected.bodyText];
              }
            };
            """)

        let value = try await runtime.callPluginFunction(name: "probe")
        let bodies = try #require(value as? [String])
        #expect(bodies.count == 2)
        #expect(!bodies[0].contains("redirect-secret"))
        #expect(!bodies[0].contains("plugin-secret"))
        #expect(!bodies[1].contains("redirect-secret"))
    }

    @Test("loopback HTTP cannot redirect a transaction Cookie to cleartext remote HTTP")
    func loopbackRedirectCannotEscapeToCleartextRemoteHost() async throws {
        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: "fixture.plugin")
        try await store.seed(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            cookies: ["session": "must-stay-private"],
            domain: "login-transaction.invalid"
        )
        LoginTransactionURLProtocol.resetCleartextRedirectHitCount()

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
                  url: "http://127.0.0.1/loopback-redirect",
                  authMode: "login_transaction",
                  transactionId: input.transactionId,
                  timeoutMs: 100
                });
              }
            };
            """)

        do {
            _ = try await runtime.callPluginFunction(
                name: "probe",
                payload: ["transactionId": transactionId]
            )
            Issue.record("Expected an unsafe redirect to be rejected")
        } catch {
            // Expected: the host rejects before URLSession follows the hop.
        }
        #expect(LoginTransactionURLProtocol.cleartextRedirectHitCount == 0)
        #expect(await store.isActive(pluginId: "fixture.plugin", transactionId: transactionId))
    }

    @Test("device authorization refuses redirects even when a plugin enables them", arguments: [false, true])
    func deviceAuthorizationStopsRedirects(deviceSession: Bool) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginTransactionURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let runtime = JSRuntime(pluginId: "fixture.plugin", session: session)
        let startPath = "/device-redirect-\(deviceSession)-start"
        let finalPath = "/device-redirect-\(deviceSession)-final"
        LoginTransactionURLProtocol.resetCapturedHeaders(for: finalPath)
        await runtime.beginSensitiveLoggingSuppression(apiTokenSession: true, deviceAuthSession: deviceSession)
        try await runtime.evaluate(script: """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              async probe() {
                const response = await Host.http.request({
                  url: 'https://login-transaction.invalid\(startPath)',
                  authMode: 'none', followRedirects: true, timeoutMs: 200,
                  headers: { Authorization: 'Bearer fixture-secret' }
                });
                return {status: response.status};
              }
            };
            """)
        do {
            let response = try #require(try await runtime.callPluginFunction(name: "probe") as? [String: Any])
            #expect(response["status"] as? Int == (deviceSession ? 302 : 200))
        } catch {
            // URLProtocol doesn't finish the original response when its redirect
            // is declined. Assert the destination was never requested, and use
            // the non-device control to prove this stub really follows redirects.
            guard deviceSession, case let LiveParsePluginError.standardized(value) = error,
                  value.code == .timeout else { throw error }
        }
        #expect(LoginTransactionURLProtocol.capturedURL(for: startPath) != nil)
        #expect((LoginTransactionURLProtocol.capturedURL(for: finalPath) == nil) == deviceSession)
        await runtime.retireCredentialGeneration(resetDeviceAuth: true)
    }
}
