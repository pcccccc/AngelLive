import Foundation
import Testing

@testable import AngelLiveCore

extension LoginTransactionStoreTests {
    @Test("custom login function console payloads are recursively redacted")
    func recursiveConsoleRedaction() throws {
        let original: [String: Any] = [
            "wrapper": [
                "transactionId": "transaction-secret",
                "challengeId": "challenge-secret",
                "qrContent": "qr-secret",
                "url": "https://example.com/poll?token=query-secret#fragment",
                "nested": [[
                    "Cookie": "session=cookie-secret",
                    "accessToken": "token-secret",
                    "state": "waiting"
                ]]
            ]
        ]

        #expect(LiveParsePluginManager.containsLoginTransactionIdentifier(original))
        let redacted = LiveParsePluginManager.redactedLoginTransactionConsoleValue(original)
        let data = try JSONSerialization.data(withJSONObject: redacted)
        let text = try #require(String(data: data, encoding: .utf8))

        #expect(!text.contains("transaction-secret"))
        #expect(!text.contains("challenge-secret"))
        #expect(!text.contains("qr-secret"))
        #expect(!text.contains("query-secret"))
        #expect(!text.contains("cookie-secret"))
        #expect(!text.contains("token-secret"))
        #expect(text.contains("waiting"))
        #expect(text.contains("<redacted>"))

        let promotedCredential: [String: Any] = [
            "credential": ["cookie": "promoted-secret", "uid": "user-secret"]
        ]
        #expect(LiveParsePluginManager.containsSensitiveConsoleValue(promotedCredential))
        let credentialText = try #require(String(
            data: JSONSerialization.data(
                withJSONObject: LiveParsePluginManager.redactedLoginTransactionConsoleValue(promotedCredential)
            ),
            encoding: .utf8
        ))
        #expect(!credentialText.contains("promoted-secret"))
    }

    @Test("login challenge console summaries expose state without exposing secrets")
    func loginChallengeConsoleSummaries() {
        let createRequest = LiveParsePluginManager.sensitiveRequestSummary(
            policy: .loginChallenge(.create),
            payload: [
                "transactionId": "transaction-secret",
                "platform": "macos",
                "bootstrap": [
                    "state": "ok",
                    "cookieNames": ["ready", "anonymous_device"],
                    "cookieValues": ["ready": "cookie-secret"],
                    "navigations": 2,
                    "elapsedMs": 250
                ]
            ]
        )
        #expect(createRequest.contains("cookieNameCount"))
        #expect(!createRequest.contains("ready"))
        #expect(!createRequest.contains("anonymous_device"))
        #expect(createRequest.contains("elapsedMs"))
        #expect(!createRequest.contains("transaction-secret"))
        #expect(!createRequest.contains("cookie-secret"))

        let request = LiveParsePluginManager.sensitiveRequestSummary(
            policy: .loginChallenge(.submitVerification),
            payload: [
                "transactionId": "transaction-secret",
                "challengeId": "challenge-secret",
                "verificationId": "verification-secret",
                "code": "654321"
            ]
        )
        #expect(request.contains("<redacted>"))
        #expect(!request.contains("transaction-secret"))
        #expect(!request.contains("challenge-secret"))
        #expect(!request.contains("verification-secret"))
        #expect(!request.contains("654321"))

        let response = LiveParsePluginManager.sensitiveResponseSummary(
            policy: .loginChallenge(.poll),
            value: [
                "state": "verification_required",
                "rawStatus": 1001,
                "message": "secret-ticket-in-message",
                "uid": "user-secret",
                "cookie": "session=cookie-secret",
                "verification": [
                    "kind": "sms_code",
                    "verificationId": "verification-secret",
                    "prompt": "prompt-secret",
                    "maskedDestination": "13812345678",
                    "codeLength": 6,
                    "canResend": true,
                    "resendAfterMs": 60_000
                ]
            ]
        )
        #expect(response.contains("verification_required"))
        #expect(response.contains("1001"))
        #expect(response.contains("sms_code"))
        #expect(response.contains("codeLength"))
        #expect(response.contains("hasDestination"))
        #expect(!response.contains("secret-ticket-in-message"))
        #expect(!response.contains("user-secret"))
        #expect(!response.contains("cookie-secret"))
        #expect(!response.contains("verification-secret"))
        #expect(!response.contains("prompt-secret"))
        #expect(!response.contains("13812345678"))

        let createResponse = LiveParsePluginManager.sensitiveResponseSummary(
            policy: .loginChallenge(.create),
            value: [
                "kind": "qrcode",
                "challengeId": "challenge-secret",
                "qrContent": "qr-secret",
                "pollIntervalMs": 2_000,
                "expiresAt": 1_800_000_000_000,
                "hint": "hint-secret",
                "push": [
                    "kind": "websocket",
                    "url": "wss://push.example.invalid/login?token=query-secret"
                ]
            ]
        )
        #expect(createResponse.contains("qrcode"))
        #expect(createResponse.contains("2000"))
        #expect(createResponse.contains("hasPush"))
        #expect(!createResponse.contains("challenge-secret"))
        #expect(!createResponse.contains("qr-secret"))
        #expect(!createResponse.contains("hint-secret"))
        #expect(!createResponse.contains("query-secret"))

        let pushResponse = LiveParsePluginManager.sensitiveResponseSummary(
            policy: .loginChallenge(.push),
            value: [
                "pollNow": true,
                "send": [["type": "binary", "bytesBase64": "frame-secret"]],
                "close": false
            ]
        )
        #expect(pushResponse.contains("pollNow"))
        #expect(pushResponse.contains("sendFrameCount"))
        #expect(!pushResponse.contains("frame-secret"))

        let error = LiveParsePluginError.standardized(.init(
            code: .rateLimited,
            message: "ticket-secret",
            context: ["ticket": "context-secret"]
        ))
        let errorSummary = LiveParsePluginManager.sensitiveErrorSummary(
            policy: .loginChallenge(.poll),
            error: error
        )
        #expect(errorSummary.contains("RATE_LIMITED"))
        #expect(!errorSummary.contains("ticket-secret"))
        #expect(!errorSummary.contains("context-secret"))
    }

    @Test("sensitive HTTP console reports Cookie attachment without exposing values")
    func sensitiveHTTPConsoleResponseSummary() {
        let summary = SensitivePluginHTTPConsoleSummary.responseBody(
            requestContainsCookieHeader: true
        )

        #expect(summary?.contains("cookieHeader") == true)
        #expect(summary?.contains("attached") == true)

        let missing = SensitivePluginHTTPConsoleSummary.responseBody(
            requestContainsCookieHeader: false
        )
        #expect(missing?.contains("missing") == true)
        #expect(SensitivePluginHTTPConsoleSummary.containsCookieHeader("name=value"))
        #expect(!SensitivePluginHTTPConsoleSummary.containsCookieHeader("  "))

        let cookieDiagnostics = SensitivePluginHTTPConsoleSummary.cookieHeaderDiagnostics(
            "anonymous_device=same-device-value; account_session=account-secret"
        )
        #expect(cookieDiagnostics.contains("anonymous_device{length=17,fingerprint="))
        #expect(cookieDiagnostics.contains("account_session{length=14,fingerprint="))
        #expect(!cookieDiagnostics.contains("same-device-value"))
        #expect(!cookieDiagnostics.contains("account-secret"))

        let redactedBody = SensitivePluginHTTPConsoleSummary.redactedBody(
            #"{"data":{"status":1,"error_code":0,"token":"must-hide"},"message":"waiting"}"#
        )
        #expect(redactedBody.contains(#""status" : 1"#))
        #expect(redactedBody.contains(#""error_code" : 0"#))
        #expect(redactedBody.contains("waiting"))
        #expect(redactedBody.contains("<redacted>"))
        #expect(!redactedBody.contains("must-hide"))

        let redactedHeaders = SensitivePluginHTTPConsoleSummary.redactedHeaders([
            "Content-Type": "application/json",
            "Set-Cookie": "anonymous_device=must-hide",
            "Credential": "credential-must-not-leak",
            "X-Auth": "generic-auth-must-not-leak",
            "X-CSRF": "csrf-must-not-leak",
            "X-Vault": "vault-must-not-leak"
        ])
        #expect(redactedHeaders.contains("Content-Type"))
        #expect(redactedHeaders.contains("Set-Cookie"))
        #expect(redactedHeaders.contains("present{length=26,fingerprint="))
        #expect(redactedHeaders.contains(#""Credential":"<redacted>""#))
        #expect(redactedHeaders.contains(#""X-Auth":"<redacted>""#))
        #expect(redactedHeaders.contains(#""X-CSRF":"<redacted>""#))
        #expect(redactedHeaders.contains(#""X-Vault":"<redacted>""#))
        #expect(!redactedHeaders.contains("must-hide"))
        #expect(!redactedHeaders.contains("must-not-leak"))
    }

    @Test("sensitive runtime sections suppress arbitrary JavaScript console strings")
    func sensitiveRuntimeConsoleSuppression() async throws {
        let recorder = RuntimeLogRecorder()
        let runtime = JSRuntime(pluginId: "fixture.plugin", logHandler: { message in
            recorder.append(message)
        })
        try await runtime.evaluate(script: """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              probe(input) {
                console.log("token embedded in text: " + input.secret);
                return { ok: true };
              }
            };
            """)

        await runtime.beginSensitiveLoggingSuppression()
        _ = try await runtime.callPluginFunction(name: "probe", payload: ["secret": "must-not-log"])
        await runtime.endSensitiveLoggingSuppression()
        #expect(!recorder.messages.contains { $0.contains("must-not-log") })

        _ = try await runtime.callPluginFunction(name: "probe", payload: ["secret": "visible-after-section"])
        #expect(recorder.messages.contains { $0.contains("visible-after-section") })
    }
}

private final class RuntimeLogRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var messages: [String] {
        lock.withLock { storage }
    }

    func append(_ message: String) {
        lock.withLock { storage.append(message) }
    }
}
