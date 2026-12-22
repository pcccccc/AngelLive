import Foundation
import Testing

@testable import AngelLiveCore

extension LoginTransactionStoreTests {
    @Test("login challenge creation can read its own stored Cookie but not transaction Cookies")
    func loginChallengeCookieAccess() async throws {
        let pluginId = "fixture.plugin"
        let vaultSnapshot = LiveParsePlatformSessionVault.session(for: pluginId)
        defer { LiveParsePlatformSessionVault.restore(platformId: pluginId, session: vaultSnapshot) }
        LiveParsePlatformSessionVault.update(
            platformId: pluginId,
            cookie: "account=available-to-own-plugin",
            uid: nil
        )
        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: pluginId)
        let runtime = JSRuntime(pluginId: pluginId, loginTransactionStore: store)
        try await runtime.evaluate(script: """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              async createLoginChallenge(input) {
                await Host.session.seedTransactionCookies(
                  input.transactionId,
                  { device: "generated", numeric: 42 },
                  { domain: "example.com", path: "/login", secure: true }
                );
                return {
                  supported: Host.capabilities.loginTransaction === true,
                  loginChallengeProtocol: Host.capabilities.loginChallengeProtocol,
                  loginChallengePush: Host.capabilities.loginChallengePush === true,
                  loginChallengeBootstrap: Host.capabilities.loginChallengeBootstrap === true,
                  credentialExposure: Host.capabilities.credentialExposure,
                  storedCookie: Host.session.getCookieHeader(input.pluginId),
                  readable: await Host.session.getTransactionCookieHeader(input.transactionId)
                    .then(function () { return true; })
                    .catch(function () { return false; })
                };
              }
            };
            """)

        let value = try await runtime.callPluginFunction(
            name: "createLoginChallenge",
            payload: ["transactionId": transactionId, "pluginId": pluginId]
        )
        let result = try #require(value as? [String: Any])
        #expect(result["supported"] as? Bool == true)
        #expect(result["loginChallengeProtocol"] as? Int == PlatformLoginChallengeProtocol.currentVersion)
        #expect(result["loginChallengePush"] as? Bool == true)
        #expect(
            result["loginChallengeBootstrap"] as? Bool
                == LoginChallengeWebViewBootstrapRunner.isSupported
        )
        #expect(result["credentialExposure"] as? Bool == true)
        #expect(result["storedCookie"] as? String == "account=available-to-own-plugin")
        #expect(result["readable"] as? Bool == false)
        let cookie = try await store.cookieHeader(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            for: URL(string: "https://example.com/login")
        )
        #expect(cookie.contains("device=generated"))
        #expect(cookie.contains("numeric=42"))
    }

    @Test("Host session getter exposes only the current plugin credential")
    func hostSessionCredentialIsScopedToCurrentPlugin() async throws {
        let owner = "owner-\(UUID().uuidString.lowercased()).plugin"
        let other = "other-\(UUID().uuidString.lowercased()).plugin"
        let ownerSnapshot = LiveParsePlatformSessionVault.session(for: owner)
        let otherSnapshot = LiveParsePlatformSessionVault.session(for: other)
        defer {
            LiveParsePlatformSessionVault.restore(platformId: owner, session: ownerSnapshot)
            LiveParsePlatformSessionVault.restore(platformId: other, session: otherSnapshot)
        }
        LiveParsePlatformSessionVault.update(platformId: owner, cookie: "ownerSecret=one", uid: nil)
        LiveParsePlatformSessionVault.update(platformId: other, cookie: "otherSecret=two", uid: nil)

        let runtime = JSRuntime(pluginId: owner)
        try await runtime.evaluate(script: """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              probe() {
                return {
                  own: Host.session.getCookieHeader("\(owner)"),
                  implicitOwn: Host.session.getCookieHeader(),
                  other: Host.session.getCookieHeader("\(other)")
                };
              }
            };
            """)
        let value = try await runtime.callPluginFunction(name: "probe")
        let result = try #require(value as? [String: Any])
        #expect(result["own"] as? String == "ownerSecret=one")
        #expect(result["implicitOwn"] as? String == "ownerSecret=one")
        #expect(result["other"] as? String == "")
    }

    @Test("candidate validation runtime is isolated from concurrent committed-session calls")
    func candidateCredentialRuntimeIsolation() async throws {
        let owner = "candidate-isolation-\(UUID().uuidString.lowercased()).plugin"
        let vaultSnapshot = LiveParsePlatformSessionVault.session(for: owner)
        defer { LiveParsePlatformSessionVault.restore(platformId: owner, session: vaultSnapshot) }
        LiveParsePlatformSessionVault.update(
            platformId: owner,
            cookie: "session=committed",
            uid: "old-user"
        )

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginTransactionURLProtocol.self]
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let candidate = LiveParsePlatformSession(
            cookie: "session=candidate",
            uid: "new-user",
            updatedAt: .now
        )
        let candidateRuntime = JSRuntime(
            pluginId: owner,
            session: session,
            nativeStream: nil,
            loginTransactionStore: .shared,
            credentialDomains: ["login-transaction.invalid"],
            platformSessionOverride: candidate,
            logHandler: nil
        )
        let businessRuntime = JSRuntime(
            pluginId: owner,
            session: session,
            credentialDomains: ["login-transaction.invalid"]
        )
        let candidatePath = "/capture-candidate-\(UUID().uuidString.lowercased())"
        let businessPath = "/capture-business-\(UUID().uuidString.lowercased())"
        LoginTransactionURLProtocol.resetCapturedHeaders(for: candidatePath)
        LoginTransactionURLProtocol.resetCapturedHeaders(for: businessPath)
        let script = """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              async probe(input) {
                var response = await Host.http.request({
                  url: "https://login-transaction.invalid" + input.path,
                  authMode: "platform_cookie",
                  platformId: "\(owner)"
                });
                return {
                  cookie: Host.session.getCookieHeader("\(owner)"),
                  body: response.bodyText
                };
              }
            };
            """
        try await candidateRuntime.evaluate(script: script)
        try await businessRuntime.evaluate(script: script)

        async let candidateValue = candidateRuntime.callPluginFunction(
            name: "probe",
            payload: ["path": candidatePath]
        )
        async let businessValue = businessRuntime.callPluginFunction(
            name: "probe",
            payload: ["path": businessPath]
        )
        let candidateResult = try #require(try await candidateValue as? [String: Any])
        let businessResult = try #require(try await businessValue as? [String: Any])

        #expect(candidateResult["cookie"] as? String == "session=candidate")
        #expect(businessResult["cookie"] as? String == "session=committed")
        #expect(candidateResult["body"] as? String == "ok")
        #expect(businessResult["body"] as? String == "ok")
        #expect(LoginTransactionURLProtocol.capturedHeader(
            named: "Cookie",
            for: candidatePath
        )?.contains("session=candidate") == true)
        #expect(LoginTransactionURLProtocol.capturedHeader(
            named: "Cookie",
            for: businessPath
        )?.contains("session=committed") == true)
        #expect(LiveParsePlatformSessionVault.session(for: owner)?.cookie == "session=committed")
        #expect(LiveParsePlatformSessionVault.session(for: owner)?.uid == "old-user")
    }

    @Test(
        "cancelling a never-settling JavaScript Promise releases the caller and host continuation",
        .timeLimit(.minutes(1))
    )
    func pendingPromiseCancellation() async throws {
        let runtime = JSRuntime(pluginId: "fixture.plugin")
        try await runtime.evaluate(script: """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              never() { return new Promise(function () {}); },
              probe() { return { ok: true }; }
            };
            """)

        let call = Task<Void, Error> {
            _ = try await runtime.callPluginFunction(name: "never")
        }
        #expect(await eventually {
            await runtime.pendingPromiseCallCountForTesting() == 1
        })

        call.cancel()
        let result = await call.result
        switch result {
        case .success:
            Issue.record("Expected the cancelled Promise call to throw")
        case .failure(let error):
            #expect(error is CancellationError)
        }
        #expect(await eventually {
            await runtime.pendingPromiseCallCountForTesting() == 0
        })

        let probe = try await runtime.callPluginFunction(name: "probe")
        #expect((probe as? [String: Any])?["ok"] as? Bool == true)
    }

    @Test(
        "abandoning a sensitive runtime cancels host HTTP and clamps plugin timeout",
        .timeLimit(.minutes(1))
    )
    func abandonedRuntimeCancelsHostHTTP() async throws {
        LoginTransactionURLProtocol.resetStalledRequestState()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginTransactionURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let runtime = JSRuntime(pluginId: "fixture.plugin", session: session)
        try await runtime.evaluate(script: """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              async probe() {
                return await Host.http.request({
                  url: "https://login-transaction.invalid/stalled",
                  timeout: 999999999
                });
              }
            };
            """)

        let call = Task<Void, Error> {
            _ = try await runtime.callPluginFunction(name: "probe")
        }
        #expect(await eventually {
            LoginTransactionURLProtocol.stalledStartCount == 1
        })
        #expect(LoginTransactionURLProtocol.stalledTimeout <= 120)

        call.cancel()
        await runtime.abandonInFlightOperations()
        _ = await call.result
        #expect(await eventually {
            LoginTransactionURLProtocol.stalledStopCount == 1
        })
    }

    private func eventually(_ predicate: () async -> Bool) async -> Bool {
        for _ in 0..<1_000 {
            if await predicate() { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return false
    }
}
