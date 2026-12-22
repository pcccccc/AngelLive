import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Plugin QR-code login protocol")
struct PlatformLoginChallengeManifestTests {
    @Test("loginChallenge is explicit and independent from loginFlow and auth")
    func explicitCapabilityDeclaration() throws {
        let withoutChallenge = try decodeManifest("""
        {
          "pluginId": "fixture.login",
          "version": "1.0.0",
          "apiVersion": 1,
          "liveTypes": ["fixture"],
          "entry": "index.js",
          "auth": { "required": true },
          "loginFlow": {
            "loginURL": "https://example.invalid/login",
            "cookieDomains": ["example.invalid"],
            "authSignalCookies": ["session"]
          }
        }
        """)

        #expect(withoutChallenge.loginChallenge == nil)

        let withChallenge = try decodeManifest("""
        {
          "pluginId": "fixture.login",
          "version": "1.0.0",
          "apiVersion": 1,
          "liveTypes": ["fixture"],
          "entry": "index.js",
          "loginChallenge": {
            "kind": "qrcode",
            "minLoginChallengeProtocol": 1
          }
        }
        """)

        #expect(withChallenge.loginFlow == nil)
        #expect(withChallenge.loginChallenge?.kind == .qrcode)
        #expect(withChallenge.loginChallenge?.isSupportedByCurrentHost == true)
    }

    @Test("manifest defaults and clamps untrusted scheduling values")
    func defaultsAndClamps() throws {
        let manifest = try decodeManifest("""
        {
          "pluginId": "fixture.login",
          "version": "1.0.0",
          "apiVersion": 1,
          "liveTypes": ["fixture"],
          "entry": "index.js",
          "loginChallenge": {
            "kind": "qrcode",
            "minLoginChallengeProtocol": -4,
            "functions": { "create": " ", "poll": "customPoll" },
            "pollIntervalMs": -1,
            "timeoutSeconds": 999999,
            "maxRefreshes": 500,
            "hint": "  Scan in the app  ",
            "preferOn": ["TVOS", "futureOS"]
          }
        }
        """)
        let challenge = try #require(manifest.loginChallenge)

        #expect(challenge.minLoginChallengeProtocol == 1)
        #expect(challenge.pollIntervalMs == 1_000)
        #expect(challenge.timeoutSeconds == 600)
        #expect(challenge.maxRefreshes == 10)
        #expect(challenge.functions.create == ManifestLoginChallengeFunctions.defaultCreate)
        #expect(challenge.functions.poll == "customPoll")
        #expect(challenge.functions.cancel == ManifestLoginChallengeFunctions.defaultCancel)
        #expect(challenge.functions.submitVerification == ManifestLoginChallengeFunctions.defaultSubmitVerification)
        #expect(challenge.functions.resendVerification == ManifestLoginChallengeFunctions.defaultResendVerification)
        #expect(challenge.functions.push == ManifestLoginChallengeFunctions.defaultPush)
        #expect(challenge.hint == "Scan in the app")
        #expect(challenge.prefers(.tvOS))
        #expect(!challenge.prefers(.macOS))
    }

    @Test("webview bootstrap is manifest-driven and clamps host resource limits")
    func bootstrapManifestDecoding() throws {
        let manifest = try decodeManifest("""
        {
          "pluginId": "fixture.login",
          "version": "1.0.0",
          "apiVersion": 1,
          "liveTypes": ["fixture"],
          "entry": "index.js",
          "loginChallenge": {
            "kind": "qrcode",
            "minLoginChallengeProtocol": 2,
            "bootstrap": {
              "kind": "webview",
              "url": "https://login.example.invalid/bootstrap",
              "userAgent": " Fixture Agent ",
              "cookieDomains": [".EXAMPLE.INVALID", "example.invalid", "bad domain"],
              "readyCookies": ["ready", "ready"],
              "reportCookies": ["ready", "anonymous_device"],
              "timeoutMs": 999999,
              "maxNavigations": 1
            }
          }
        }
        """)
        let bootstrap = try #require(manifest.loginChallenge?.bootstrap)

        #expect(PlatformLoginChallengeProtocol.currentVersion == 2)
        #expect(bootstrap.kind == .webview)
        #expect(bootstrap.runnableURL?.host == "login.example.invalid")
        #expect(bootstrap.userAgent == "Fixture Agent")
        #expect(bootstrap.cookieDomains == ["example.invalid"])
        #expect(bootstrap.readyCookies == ["ready"])
        #expect(bootstrap.reportedCookieNames == ["ready", "anonymous_device"])
        #expect(bootstrap.timeoutMs == ManifestLoginChallengeBootstrap.maximumTimeoutMs)
        #expect(bootstrap.maxNavigations == 2)
    }

    @Test("invalid or unknown bootstrap declarations do not disable QR login")
    func invalidBootstrapIsIgnored() throws {
        let bootstrap = ManifestLoginChallengeBootstrap(
            kind: .unsupported("browser"),
            url: "http://login.example.invalid/bootstrap",
            userAgent: "Fixture Agent",
            cookieDomains: ["example.invalid"],
            readyCookies: []
        )
        let challenge = ManifestLoginChallenge(kind: .qrcode, bootstrap: bootstrap)

        #expect(bootstrap.runnableURL == nil)
        #expect(challenge.isSupportedByCurrentHost)
    }

    @Test("unknown challenge kinds survive decoding but are unsupported")
    func unknownKind() throws {
        let manifest = try decodeManifest("""
        {
          "pluginId": "fixture.login",
          "version": "1.0.0",
          "apiVersion": 1,
          "liveTypes": ["fixture"],
          "entry": "index.js",
          "loginChallenge": { "kind": "device_code" }
        }
        """)
        let challenge = try #require(manifest.loginChallenge)

        #expect(challenge.kind == .unsupported("device_code"))
        #expect(!challenge.isSupportedByCurrentHost)
    }

    @Test("optional push plan decodes without changing protocol v2")
    func pushPlanDecoding() throws {
        let response = try JSONDecoder().decode(
            LoginChallengeCreateResponse.self,
            from: Data(#"""
            {
              "kind": "qrcode",
              "challengeId": "challenge",
              "qrContent": "content",
              "initialPollDelayMs": 25,
              "pollIntervalMs": 90000,
              "push": {
                "kind": "websocket",
                "url": "wss://push.example.invalid/login?opaque=value",
                "frameType": "binary",
                "pingIntervalMs": 120000
              }
            }
            """#.utf8)
        )

        #expect(PlatformLoginChallengeProtocol.currentVersion == 2)
        #expect(response.initialPollDelayMs == 1_000)
        #expect(response.pollIntervalMs == 60_000)
        #expect(response.push?.kind == .websocket)
        #expect(response.push?.frameType == .binary)
        #expect(response.push?.pingIntervalMs == 60_000)
    }

    @Test("challenge functions cannot alias host credential mutators")
    func reservedCredentialFunctionIsUnsupported() throws {
        let manifest = try decodeManifest("""
        {
          "pluginId": "fixture.login",
          "version": "1.0.0",
          "apiVersion": 1,
          "liveTypes": ["fixture"],
          "entry": "index.js",
          "loginChallenge": {
            "kind": "qrcode",
            "functions": { "create": " setCredential " }
          }
        }
        """)
        let challenge = try #require(manifest.loginChallenge)

        #expect(challenge.functions.usesReservedCredentialFunction)
        #expect(!challenge.isSupportedByCurrentHost)
    }

    @Test("UNSUPPORTED is a standardized plugin error")
    func unsupportedStandardError() {
        let error = LiveParsePluginError.fromJSException(
            #"LP_PLUGIN_ERROR:{"code":"UNSUPPORTED","message":"host is too old"}"#
        )
        guard case .standardized(let standard) = error else {
            Issue.record("Expected a standardized error")
            return
        }
        #expect(standard.code == .unsupported)
    }

    private func decodeManifest(_ json: String) throws -> LiveParsePluginManifest {
        try JSONDecoder().decode(LiveParsePluginManifest.self, from: Data(json.utf8))
    }
}
