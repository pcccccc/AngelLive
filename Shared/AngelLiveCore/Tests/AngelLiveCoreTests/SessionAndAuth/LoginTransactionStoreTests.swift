import Foundation
import Testing

@testable import AngelLiveCore

@Suite("Plugin login transaction Cookie jar")
struct LoginTransactionStoreTests {
    @Test("cookies honor host, domain, secure flag, and RFC path boundaries")
    func cookieScoping() async throws {
        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: "fixture.plugin")
        try await store.absorb(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            setCookieHeaders: [
                "root=one; Path=/",
                "account=two; Path=/account; Secure",
                "shared=three; Domain=example.com; Path=/"
            ],
            responseURL: try #require(URL(string: "https://login.example.com/start"))
        )

        let accountHeader = try await store.cookieHeader(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            for: URL(string: "https://login.example.com/account/profile")
        )
        #expect(accountHeader.contains("account=two"))
        #expect(accountHeader.contains("root=one"))
        #expect(accountHeader.contains("shared=three"))
        #expect(accountHeader.hasPrefix("account=two"))

        let siblingHeader = try await store.cookieHeader(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            for: URL(string: "https://api.example.com/account")
        )
        #expect(!siblingHeader.contains("root=one"))
        #expect(!siblingHeader.contains("account=two"))
        #expect(siblingHeader.contains("shared=three"))

        let wrongPathHeader = try await store.cookieHeader(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            for: URL(string: "https://login.example.com/accounting")
        )
        #expect(!wrongPathHeader.contains("account=two"))

        let insecureHeader = try await store.cookieHeader(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            for: URL(string: "http://login.example.com/account")
        )
        #expect(!insecureHeader.contains("account=two"))
    }

    @Test("response cookies reject unrelated domains and public suffixes")
    func responseDomainValidation() async throws {
        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: "fixture.plugin")
        try await store.absorb(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            setCookieHeaders: [
                "parent=allowed; Domain=example.com; Path=/",
                "foreign=blocked; Domain=evil.com; Path=/",
                "topLevel=blocked; Domain=com; Path=/"
            ],
            responseURL: try #require(URL(string: "https://login.example.com/start"))
        )
        try await store.absorb(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            setCookieHeaders: [
                "countryParent=allowed; Domain=example.co.uk; Path=/",
                "countrySuffix=blocked; Domain=co.uk; Path=/"
            ],
            responseURL: try #require(URL(string: "https://login.example.co.uk/start"))
        )
        try await store.absorb(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            setCookieHeaders: [
                "privateSuffix=blocked; Domain=github.io; Path=/",
                "privateTenant=allowed; Domain=tenant.github.io; Path=/"
            ],
            responseURL: try #require(URL(string: "https://login.tenant.github.io/start"))
        )

        let promoted = try await store.promote(pluginId: "fixture.plugin", transactionId: transactionId)
        #expect(promoted.contains("parent=allowed"))
        #expect(promoted.contains("countryParent=allowed"))
        #expect(!promoted.contains("foreign="))
        #expect(!promoted.contains("topLevel="))
        #expect(!promoted.contains("countrySuffix="))
        #expect(!promoted.contains("privateSuffix="))
        #expect(promoted.contains("privateTenant=allowed"))
    }

    @Test("secure Cookie prefixes are enforced before entering the transaction")
    func secureCookiePrefixes() async throws {
        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: "fixture.plugin")
        try await store.absorb(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            setCookieHeaders: [
                "__Host-valid=one; Secure; Path=/",
                "__Host-domain=blocked; Secure; Path=/; Domain=example.com",
                "__Host-path=blocked; Secure; Path=/account",
                "__Host-insecure=blocked; Path=/",
                "__Secure-valid=two; Secure; Path=/",
                "__Secure-insecure=blocked; Path=/"
            ],
            responseURL: try #require(URL(string: "https://login.example.com/start"))
        )
        try await store.absorb(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            setCookieHeaders: ["secureFromHTTP=blocked; Secure; Path=/"],
            responseURL: try #require(URL(string: "http://login.example.com/start"))
        )

        let header = try await store.cookieHeader(pluginId: "fixture.plugin", transactionId: transactionId)
        #expect(header.contains("__Host-valid=one"))
        #expect(header.contains("__Secure-valid=two"))
        #expect(!header.contains("__Host-domain="))
        #expect(!header.contains("__Host-path="))
        #expect(!header.contains("__Host-insecure="))
        #expect(!header.contains("__Secure-insecure="))
        #expect(!header.contains("secureFromHTTP="))
    }

    @Test("transaction ownership is enforced for every operation")
    func ownership() async throws {
        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: "owner.plugin")

        await #expect(throws: LoginTransactionError.ownershipMismatch) {
            _ = try await store.cookieHeader(
                pluginId: "other.plugin",
                transactionId: transactionId
            )
        }
        await #expect(throws: LoginTransactionError.ownershipMismatch) {
            try await store.seed(
                pluginId: "other.plugin",
                transactionId: transactionId,
                cookies: ["device": "foreign"],
                domain: "example.com"
            )
        }
        await #expect(throws: LoginTransactionError.ownershipMismatch) {
            _ = try await store.promote(
                pluginId: "other.plugin",
                transactionId: transactionId
            )
        }
        #expect(try await store.cookieHeader(pluginId: "owner.plugin", transactionId: transactionId).isEmpty)
    }

    @Test("beginning a new transaction invalidates the plugin's previous generation")
    func oneActiveTransactionPerPlugin() async throws {
        let store = LoginTransactionStore()
        let first = try await store.begin(pluginId: "fixture.plugin")
        let second = try await store.begin(pluginId: "fixture.plugin")

        #expect(first != second)
        await #expect(throws: LoginTransactionError.notFound) {
            try await store.seed(
                pluginId: "fixture.plugin",
                transactionId: first,
                cookies: ["late": "value"],
                domain: "example.com"
            )
        }
        try await store.seed(
            pluginId: "fixture.plugin",
            transactionId: second,
            cookies: ["current": "value"],
            domain: "example.com"
        )
        #expect(try await store.cookieHeader(pluginId: "fixture.plugin", transactionId: second) == "current=value")
    }

    @Test("transaction identifiers are exact opaque capabilities")
    func transactionIdentifierIsExact() async throws {
        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: "fixture.plugin")
        try await store.seed(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            cookies: ["current": "value"],
            domain: "example.com"
        )

        await #expect(throws: LoginTransactionError.notFound) {
            _ = try await store.cookieHeader(
                pluginId: "fixture.plugin",
                transactionId: transactionId.uppercased()
            )
        }
        await #expect(throws: LoginTransactionError.invalidTransactionId) {
            try await store.discard(
                pluginId: "fixture.plugin",
                transactionId: " \(transactionId) "
            )
        }

        #expect(
            try await store.cookieHeader(
                pluginId: "fixture.plugin",
                transactionId: transactionId
            ) == "current=value"
        )
        try await store.discard(pluginId: "fixture.plugin", transactionId: transactionId)
    }

    @Test("promote serializes all scoped cookies then destroys the jar")
    func promoteDestroysTransaction() async throws {
        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: "fixture.plugin")
        try await store.seed(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            cookies: ["device": "one"],
            domain: "auth.example.com",
            path: "/device"
        )
        try await store.seed(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            cookies: ["session": "two"],
            domain: "api.example.com"
        )

        let promoted = try await store.promote(pluginId: "fixture.plugin", transactionId: transactionId)
        #expect(promoted.contains("device=one"))
        #expect(promoted.contains("session=two"))
        await #expect(throws: LoginTransactionError.notFound) {
            _ = try await store.cookieHeader(pluginId: "fixture.plugin", transactionId: transactionId)
        }
    }

    @Test("webview harvest imports only manifest-authorized Cookie domains")
    func webViewCookieHarvestDomainScope() async throws {
        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: "fixture.plugin")
        let accepted = try #require(HTTPCookie(properties: [
            .name: "ready",
            .value: "accepted-value",
            .domain: ".example.com",
            .path: "/",
            .secure: "TRUE"
        ]))
        let rejected = try #require(HTTPCookie(properties: [
            .name: "foreign",
            .value: "rejected-value",
            .domain: ".other.example",
            .path: "/",
            .secure: "TRUE"
        ]))

        let names = try await store.absorbWebViewCookies(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            cookies: [accepted, rejected],
            allowedDomains: ["example.com"]
        )

        #expect(names == Set(["ready"]))
        let header = try await store.cookieHeader(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            for: URL(string: "https://login.example.com/")
        )
        #expect(header == "ready=accepted-value")
        #expect(!header.contains("rejected-value"))
    }

    @Test("bootstrap result exposes Cookie names but never values")
    func bootstrapResultContainsNamesOnly() {
        let result = LoginChallengeBootstrapResult(
            state: .ok,
            cookieNames: ["ready"],
            navigations: 2,
            elapsedMs: 250
        )

        #expect(result.pluginPayload["cookieNames"] as? [String] == ["ready"])
        #expect(Set(result.pluginPayload.keys) == ["state", "cookieNames", "navigations", "elapsedMs"])
    }

    @Test("promotion rejects conflicting values for the same scoped Cookie name")
    func promoteRejectsAmbiguousCookieNames() async throws {
        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: "fixture.plugin")
        try await store.seed(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            cookies: ["sid": "auth-account"],
            domain: "auth.example.com"
        )
        try await store.seed(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            cookies: ["sid": "api-account"],
            domain: "api.example.com"
        )

        await #expect(throws: LoginTransactionError.ambiguousCookieName) {
            _ = try await store.promote(
                pluginId: "fixture.plugin",
                transactionId: transactionId
            )
        }
        // A failed promotion does not make a secret copy; the state machine's
        // normal cleanup path still owns and can destroy the original jar.
        try await store.discard(pluginId: "fixture.plugin", transactionId: transactionId)
    }

    @Test("promotion prefers manifest credential domains over external bootstrap cookies")
    func promotePrefersCredentialDomains() async throws {
        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: "fixture.plugin")
        try await store.seed(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            cookies: ["anonymous_device": "external-value"],
            domain: "registration.example.net",
            secure: true
        )
        try await store.seed(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            cookies: ["anonymous_device": "credential-value", "session": "account-value"],
            domain: "login.example.com",
            secure: true
        )

        let promoted = try await store.promote(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            preferredDomains: ["example.com"]
        )
        #expect(promoted.contains("anonymous_device=credential-value"))
        #expect(promoted.contains("session=account-value"))
        #expect(!promoted.contains("external-value"))
    }

    @Test("hard timeout destroys the transaction", .timeLimit(.minutes(1)))
    func hardTimeout() async throws {
        let store = LoginTransactionStore(hardTimeout: .milliseconds(5))
        let transactionId = try await store.begin(pluginId: "fixture.plugin")
        try await Task.sleep(for: .milliseconds(30))

        do {
            _ = try await store.cookieHeader(pluginId: "fixture.plugin", transactionId: transactionId)
            Issue.record("expected expired transaction to be unavailable")
        } catch let error as LoginTransactionError {
            #expect(error == .notFound || error == .expired)
        }
    }

    @Test("combined Set-Cookie preserves an Expires comma and separates cookie fields")
    func combinedSetCookieParsing() {
        let fields = LoginTransactionStore.splitCombinedSetCookieHeader(
            "first=one; Expires=Wed, 09 Jun 2032 10:18:14 GMT; Path=/, second=two; Path=/"
        )

        #expect(fields.count == 2)
        #expect(fields[0].contains("Expires=Wed, 09 Jun 2032"))
        #expect(fields[1] == "second=two; Path=/")
    }

    @Test("plugin-generated anonymous Cookie can be seeded for a parent domain")
    func seedParentDomain() async throws {
        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: "fixture.plugin")
        try await store.seed(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            cookies: ["anonymous_device": "generated-value"],
            domain: "example.test",
            secure: true
        )

        let header = try await store.cookieHeader(
            pluginId: "fixture.plugin",
            transactionId: transactionId,
            for: URL(string: "https://login.example.test/check/")
        )
        #expect(header == "anonymous_device=generated-value")
    }

    @Test("discarded transactions reject late response absorption")
    func discardedTransactionRejectsLateAbsorption() async throws {
        let store = LoginTransactionStore()
        let transactionId = try await store.begin(pluginId: "fixture.plugin")
        try await store.discard(pluginId: "fixture.plugin", transactionId: transactionId)

        await #expect(throws: LoginTransactionError.notFound) {
            try await store.absorb(
                pluginId: "fixture.plugin",
                transactionId: transactionId,
                setCookieHeaders: ["late=secret; Path=/"],
                responseURL: URL(string: "https://example.com/callback")!
            )
        }
    }
}
