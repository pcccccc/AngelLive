import Foundation
import Testing

@testable import AngelLiveCore

extension LoginTransactionStoreTests {
    @Test("managed authentication requests bypass system cookies and URLCache")
    func managedAuthenticationRequestPolicy() async throws {
        let owner = "managed-policy-\(UUID().uuidString.lowercased()).plugin"
        let vaultSnapshot = LiveParsePlatformSessionVault.session(for: owner)
        defer { LiveParsePlatformSessionVault.restore(platformId: owner, session: vaultSnapshot) }
        LiveParsePlatformSessionVault.update(platformId: owner, cookie: "vaultSession=secret", uid: nil)

        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: owner)
        try await store.seed(
            pluginId: owner,
            transactionId: transactionId,
            cookies: ["transactionSession": "secret"],
            domain: "login-transaction.invalid"
        )
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginTransactionURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let runtime = JSRuntime(
            pluginId: owner,
            session: session,
            loginTransactionStore: store,
            credentialDomains: ["login-transaction.invalid"]
        )
        try await runtime.evaluate(script: """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              async probe(input) {
                var platform = await Host.http.request({
                  url: "https://login-transaction.invalid/policy-platform",
                  authMode: "platform_cookie",
                  platformId: "\(owner)"
                });
                var transaction = await Host.http.request({
                  url: "https://login-transaction.invalid/policy-transaction",
                  authMode: "login_transaction",
                  transactionId: input.transactionId
                });
                var injected = await Host.http.request({
                  url: "https://login-transaction.invalid/policy-injected",
                  platformId: "\(owner)",
                  cookieInject: [{
                    cookieName: "vaultSession",
                    target: "header",
                    headerName: "X-Vault"
                  }]
                });
                return [platform.bodyText, transaction.bodyText, injected.bodyText];
              }
            };
            """)

        let value = try await runtime.callPluginFunction(
            name: "probe",
            payload: ["transactionId": transactionId]
        )
        let policies = try #require(value as? [String])
        #expect(policies.count == 3)
        #expect(policies[0].contains("handlesCookies=false"))
        #expect(policies[0].contains("reloadIgnoringCache=true"))
        #expect(policies[0].contains("vaultSession=secret"))
        #expect(policies[1].contains("handlesCookies=false"))
        #expect(policies[1].contains("reloadIgnoringCache=true"))
        #expect(policies[1].contains("transactionSession=secret"))
        #expect(policies[2].contains("handlesCookies=false"))
        #expect(policies[2].contains("reloadIgnoringCache=true"))
        #expect(policies[2].contains("injected=secret"))
    }

    @Test("managed credential responses cannot seed URLCache for a later anonymous request")
    func managedResponseIsNotCached() async throws {
        let owner = "managed-cache-\(UUID().uuidString.lowercased()).plugin"
        let path = "/cacheable-\(UUID().uuidString.lowercased())"
        let url = "https://login-transaction.invalid\(path)"
        let vaultSnapshot = LiveParsePlatformSessionVault.session(for: owner)
        defer { LiveParsePlatformSessionVault.restore(platformId: owner, session: vaultSnapshot) }
        LiveParsePlatformSessionVault.update(platformId: owner, cookie: "cacheSecret=must-not-persist", uid: nil)
        LoginTransactionURLProtocol.resetCacheableRequestCount(for: path)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginTransactionURLProtocol.self]
        configuration.urlCache = URLCache(memoryCapacity: 1_000_000, diskCapacity: 0)
        configuration.requestCachePolicy = .useProtocolCachePolicy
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
                var managed = await Host.http.request({
                  url: "\(url)",
                  authMode: "platform_cookie",
                  platformId: "\(owner)"
                });
                var anonymous = await Host.http.request({ url: "\(url)" });
                return [managed.bodyText, anonymous.bodyText];
              }
            };
            """)

        let value = try await runtime.callPluginFunction(name: "probe")
        let bodies = try #require(value as? [String])
        #expect(bodies[0].contains("cacheSecret=must-not-persist"))
        #expect(!bodies[1].contains("cacheSecret=must-not-persist"))
        #expect(bodies[1].contains("hit=2"))
        #expect(LoginTransactionURLProtocol.cacheableRequestCount(for: path) == 2)
    }

    @Test("managed credentials reject non-loopback cleartext HTTP")
    func managedCredentialsRequireHTTPS() async throws {
        let owner = "managed-http-\(UUID().uuidString.lowercased()).plugin"
        let vaultSnapshot = LiveParsePlatformSessionVault.session(for: owner)
        defer { LiveParsePlatformSessionVault.restore(platformId: owner, session: vaultSnapshot) }
        LiveParsePlatformSessionVault.update(platformId: owner, cookie: "secret=value", uid: nil)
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
                try {
                  await Host.http.request({
                    url: "http://login-transaction.invalid/policy-platform",
                    authMode: "platform_cookie",
                    platformId: "\(owner)"
                  });
                  return { rejected: false };
                } catch (_) {
                  return { rejected: true };
                }
              }
            };
            """)

        let value = try await runtime.callPluginFunction(name: "probe")
        #expect((value as? [String: Any])?["rejected"] as? Bool == true)
    }

    @Test("committed credentials are restricted to manifest-declared domains")
    func managedCredentialsRequireDeclaredDomain() async throws {
        let owner = "managed-domain-\(UUID().uuidString.lowercased()).plugin"
        let path = "/capture-disallowed-\(UUID().uuidString.lowercased())"
        let vaultSnapshot = LiveParsePlatformSessionVault.session(for: owner)
        defer { LiveParsePlatformSessionVault.restore(platformId: owner, session: vaultSnapshot) }
        LiveParsePlatformSessionVault.update(platformId: owner, cookie: "secret=value", uid: nil)
        LoginTransactionURLProtocol.resetCapturedHeaders(for: path)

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
                try {
                  await Host.http.request({
                    url: "https://login-transaction-other.invalid\(path)",
                    authMode: "platform_cookie",
                    platformId: "\(owner)"
                  });
                  return { rejected: false };
                } catch (_) {
                  return { rejected: true };
                }
              }
            };
            """)

        let value = try await runtime.callPluginFunction(name: "probe")
        #expect((value as? [String: Any])?["rejected"] as? Bool == true)
        #expect(LoginTransactionURLProtocol.capturedHeader(named: "Cookie", for: path) == nil)
    }

    @Test("query credential injection is never reflected in the JavaScript response URL")
    func injectedQueryCredentialIsNotReflected() async throws {
        let owner = "managed-query-\(UUID().uuidString.lowercased()).plugin"
        let path = "/capture-query-\(UUID().uuidString.lowercased())"
        let vaultSnapshot = LiveParsePlatformSessionVault.session(for: owner)
        defer { LiveParsePlatformSessionVault.restore(platformId: owner, session: vaultSnapshot) }
        LiveParsePlatformSessionVault.update(
            platformId: owner,
            cookie: "accessToken=query-secret",
            uid: nil
        )
        LoginTransactionURLProtocol.resetCapturedHeaders(for: path)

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
                return await Host.http.request({
                  url: "https://login-transaction.invalid\(path)?public=value",
                  platformId: "\(owner)",
                  cookieInject: [{
                    cookieName: "accessToken",
                    target: "query",
                    queryName: "token"
                  }]
                });
              }
            };
            """)

        let value = try await runtime.callPluginFunction(name: "probe")
        let response = try #require(value as? [String: Any])
        let visibleURL = try #require(response["url"] as? String)
        #expect(!visibleURL.contains("query-secret"))
        #expect(!visibleURL.contains("?"))
        #expect(LoginTransactionURLProtocol.capturedURL(for: path)?.contains("token=query-secret") == true)
    }

    @Test("login_transaction bypasses both single-flight joining and response cache")
    func loginHTTPAlwaysPerformsRealRequests() async throws {
        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: "fixture.plugin")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginTransactionURLProtocol.self]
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
                var options = {
                  url: "https://login-transaction.invalid/unique",
                  authMode: "login_transaction",
                  transactionId: input.transactionId,
                  singleFlightKey: "same-key",
                  successCacheTTLms: 60000
                };
                var responses = await Promise.all([
                  Host.http.request(options),
                  Host.http.request(options)
                ]);
                var third = await Host.http.request(options);
                return [responses[0].bodyText, responses[1].bodyText, third.bodyText];
              }
            };
            """)

        let value = try await runtime.callPluginFunction(
            name: "probe",
            payload: ["transactionId": transactionId]
        )
        let bodies = try #require(value as? [String])
        #expect(bodies.count == 3)
        #expect(Set(bodies).count == 3)
    }

    @Test("API credential HTTP stops redirects and bypasses response coalescing")
    func apiCredentialHTTPIsolation() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginTransactionURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let runtime = JSRuntime(pluginId: "fixture.plugin", session: session)
        await runtime.beginSensitiveLoggingSuppression(apiTokenSession: true)
        try await runtime.evaluate(script: """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              async probe(input) {
                const redirect = await Host.http.request({
                  url: 'https://login-transaction.invalid/manual-redirect',
                  authMode: 'none', followRedirects: false,
                  headers: { Authorization: 'Bearer fixture-secret' }
                });
                const options = {
                  url: 'https://login-transaction.invalid/unique', authMode: 'none',
                  headers: { Authorization: 'Bearer fixture-secret' },
                  singleFlightKey: 'api-cache-key', successCacheTTLms: 60000
                };
                const pair = await Promise.all([Host.http.request(options), Host.http.request(options)]);
                const third = await Host.http.request(options);
                return {status: redirect.status, bodies: [pair[0].bodyText, pair[1].bodyText, third.bodyText]};
              }
            };
            """)
        let response = try #require(try await runtime.callPluginFunction(name: "probe") as? [String: Any])
        #expect(response["status"] as? Int == 302)
        let bodies = try #require(response["bodies"] as? [String])
        #expect(Set(bodies).count == 3)
        await runtime.retireCredentialGeneration()
    }
}
