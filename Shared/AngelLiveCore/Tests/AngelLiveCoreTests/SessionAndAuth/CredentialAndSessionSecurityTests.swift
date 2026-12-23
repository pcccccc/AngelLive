import Foundation
import Testing
@testable import AngelLiveCore

@Suite(.serialized)
@MainActor
struct CredentialAndSessionSecurityTests {
    private enum PipeError: Error { case closed }

    @MainActor
    private final class Pipe {
        var buffer = Data()
        var waiter: CheckedContinuation<Void, Error>?
        var closed = false

        func send(_ data: Data) throws {
            guard !closed else { throw PipeError.closed }
            buffer.append(data)
            waiter?.resume()
            waiter = nil
        }

        func receive(_ count: Int) async throws -> Data {
            while buffer.count < count {
                guard !closed else { throw PipeError.closed }
                try await withCheckedThrowingContinuation { waiter = $0 }
            }
            let result = Data(buffer.prefix(count))
            buffer.removeFirst(count)
            return result
        }

        func close() {
            closed = true
            waiter?.resume(throwing: PipeError.closed)
            waiter = nil
        }
    }

    private func pair(_ senderCode: String, _ receiverCode: String) async -> (
        Result<BonjourCredentialPairing.Channel, Error>, Result<BonjourCredentialPairing.Channel, Error>
    ) {
        let toSender = Pipe()
        let toReceiver = Pipe()
        let sender = Task { @MainActor in
            do {
                return Result<BonjourCredentialPairing.Channel, Error>.success(try await BonjourCredentialPairing.authenticate(
                    role: .sender, passkey: try BonjourCredentialPairing.Passkey(code: senderCode),
                    send: { try toReceiver.send($0) }, receive: { try await toSender.receive($0) }
                ))
            } catch {
                toSender.close()
                toReceiver.close()
                return Result<BonjourCredentialPairing.Channel, Error>.failure(error)
            }
        }
        let receiver = Task { @MainActor in
            do {
                return Result<BonjourCredentialPairing.Channel, Error>.success(try await BonjourCredentialPairing.authenticate(
                    role: .receiver, passkey: try BonjourCredentialPairing.Passkey(code: receiverCode),
                    send: { try toSender.send($0) }, receive: { try await toReceiver.receive($0) }
                ))
            } catch {
                toSender.close()
                toReceiver.close()
                return Result<BonjourCredentialPairing.Channel, Error>.failure(error)
            }
        }
        return await (sender.value, receiver.value)
    }

    @Test func matchingCodesEncryptAndRejectReplayAndTampering() async throws {
        let (senderResult, receiverResult) = await pair("123456", "123456")
        let sender = try senderResult.get()
        let receiver = try receiverResult.get()
        let plaintext = Data("fixture credential".utf8)
        let ciphertext = try sender.seal(plaintext)
        #expect(ciphertext != plaintext)
        #expect(try receiver.open(ciphertext) == plaintext)
        #expect(throws: (any Error).self) { try receiver.open(ciphertext) }
    }

    @Test func tamperedCiphertextIsRejected() async throws {
        let (senderResult, receiverResult) = await pair("123456", "123456")
        let sender = try senderResult.get()
        let receiver = try receiverResult.get()
        var ciphertext = try sender.seal(Data("fixture".utf8))
        ciphertext[ciphertext.startIndex] ^= 1
        #expect(throws: (any Error).self) { try receiver.open(ciphertext) }
    }

    @Test(arguments: ["923456", "123457"])
    func mismatchedCodesFailBothPeers(_ other: String) async {
        let (sender, receiver) = await pair("123456", other)
        #expect(throws: (any Error).self) { try sender.get() }
        #expect(throws: (any Error).self) { try receiver.get() }
    }

    @Test(arguments: [false, true])
    func invalidOrReflectedShareCannotAuthenticate(_ reflect: Bool) async throws {
        let passkey = try BonjourCredentialPairing.Passkey(code: "123456")
        var sent = Data()
        do {
            _ = try await BonjourCredentialPairing.authenticate(
                role: .sender, passkey: passkey,
                send: { sent = $0 },
                receive: { count in
                    if reflect { return sent }
                    return Data("ALCP1".utf8) + Data(repeating: 0xff, count: max(0, count - 5))
                }
            )
            Issue.record("An invalid peer must not receive an authenticated channel")
        } catch {
            // Expected: neither a reflected share nor an invalid curve point authenticates.
        }
    }

    @Test func leadingZeroCodeIsAccepted() async throws {
        let (sender, receiver) = await pair("000123", "000123")
        let ciphertext = try sender.get().seal(Data("fixture".utf8))
        #expect(try receiver.get().open(ciphertext) == Data("fixture".utf8))
    }

    @Test(arguments: ["12345", "1234567", "12 456", "１２３４５６", "12345\n"])
    func invalidCodesAreRejected(_ code: String) async {
        let (sender, receiver) = await pair(code, code)
        #expect(throws: (any Error).self) { try sender.get() }
        #expect(throws: (any Error).self) { try receiver.get() }
    }

    @Test func receiptBindsCiphertextAndSession() async throws {
        let first = await pair("123456", "123456")
        let second = await pair("123456", "123456")
        let sender = try first.0.get()
        let receiver = try first.1.get()
        let otherSender = try second.0.get()
        let ciphertext = try sender.seal(Data("fixture".utf8))
        let receipt = receiver.receipt(for: ciphertext)
        #expect(sender.verifyReceipt(receipt, for: ciphertext))
        var alteredReceipt = receipt
        alteredReceipt[alteredReceipt.startIndex] ^= 1
        #expect(!sender.verifyReceipt(alteredReceipt, for: ciphertext))
        var alteredCiphertext = ciphertext
        alteredCiphertext[alteredCiphertext.startIndex] ^= 1
        #expect(!sender.verifyReceipt(receipt, for: alteredCiphertext))
        #expect(!otherSender.verifyReceipt(receipt, for: ciphertext))
    }

    @Test func ciphertextCannotBeReplayedAcrossSessions() async throws {
        let first = await pair("123456", "123456")
        let second = await pair("123456", "123456")
        let ciphertext = try first.0.get().seal(Data("fixture".utf8))
        let receiver = try second.1.get()
        #expect(throws: (any Error).self) { try receiver.open(ciphertext) }
    }

    @Test func migrationOnlyAcceptsTrustedUnambiguousFieldClaims() {
        let active = ManifestSessionMigration(
            userDefaultsCookieKeys: ["cookie.allowed", "cookie.untrusted", "shared"],
            userDefaultsUIDKeys: ["uid.allowed", "cross.field"],
            legacyICloudSyncEnabledKeys: ["sync.allowed"], legacyICloudSyncTimeKeys: ["time.allowed"]
        )
        let trusted = ManifestSessionMigration(
            userDefaultsCookieKeys: ["cookie.allowed", "shared", "cross.field"],
            userDefaultsUIDKeys: ["uid.allowed", "cross.field"],
            legacyICloudSyncEnabledKeys: ["sync.allowed"], legacyICloudSyncTimeKeys: ["time.allowed"]
        )
        let other = ManifestSessionMigration(userDefaultsCookieKeys: ["shared"])
        let migration = LegacySessionDefaultsMigration(
            platforms: [LiveParseJSPlatform(pluginId: "source-a", liveTypes: [], sessionMigration: active)],
            trustedMigrations: ["source-a": [trusted], "source-b": [other]]
        )
        #expect(migration.eligibleKeys(for: .cookie, pluginId: "source-a") == ["cookie.allowed"])
        #expect(migration.eligibleKeys(for: .uid, pluginId: "source-a") == ["uid.allowed"])
        #expect(migration.eligibleKeys(for: .iCloudSyncEnabled, pluginId: "source-a") == ["sync.allowed"])
        #expect(migration.eligibleKeys(for: .iCloudSyncTime, pluginId: "source-a") == ["time.allowed"])
        #expect(migration.eligibleKeys(for: .cookie, pluginId: "source-b").isEmpty)
    }

    @Test func migrationCleansOnlyAuthorizedValuesAfterSave() throws {
        let name = "credential-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let declaration = ManifestSessionMigration(userDefaultsCookieKeys: ["cookie.allowed"], userDefaultsUIDKeys: ["uid.allowed"], cleanupUserDefaultsKeys: ["cookie.allowed", "uid.allowed", "unrelated"])
        let migration = LegacySessionDefaultsMigration(
            platforms: [LiveParseJSPlatform(pluginId: "source-a", liveTypes: [], sessionMigration: declaration)],
            trustedMigrations: ["source-a": [declaration]]
        )
        defaults.set("fixture-cookie", forKey: "cookie.allowed")
        defaults.set("fixture-uid", forKey: "uid.allowed")
        defaults.set("keep", forKey: "unrelated")
        enum SaveError: Error { case failed }
        #expect(throws: SaveError.self) {
            try migration.migrateCredential(pluginId: "source-a", defaults: defaults) { _, _ in throw SaveError.failed }
        }
        #expect(defaults.string(forKey: "cookie.allowed") == "fixture-cookie")
        #expect(defaults.string(forKey: "uid.allowed") == "fixture-uid")
        var saved: (String, String?)?
        #expect(migration.migrateCredential(pluginId: "source-a", defaults: defaults) { saved = ($0, $1) })
        #expect(saved?.0 == "fixture-cookie")
        #expect(saved?.1 == "fixture-uid")
        #expect(defaults.object(forKey: "cookie.allowed") == nil)
        #expect(defaults.object(forKey: "uid.allowed") == nil)
        #expect(defaults.string(forKey: "unrelated") == "keep")
    }

    @Test(arguments: ["AngelLive.setting", "NSGlobal", "AppleSetting", "com.apple.setting", "WebKitSetting", " ", "\n", " key ", "key\n", "bad/key", "bad:key", "键"])
    func migrationRejectsUnsafeKeysEvenWhenTrusted(_ key: String) throws {
        let name = "credential-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let declaration = ManifestSessionMigration(userDefaultsCookieKeys: [key], cleanupUserDefaultsKeys: [key])
        let migration = LegacySessionDefaultsMigration(
            platforms: [LiveParseJSPlatform(pluginId: "source-a", liveTypes: [], sessionMigration: declaration)],
            trustedMigrations: ["source-a": [declaration]]
        )
        defaults.set("keep", forKey: key)
        defaults.set("keep-alias", forKey: "key")
        #expect(migration.eligibleKeys(for: .cookie, pluginId: "source-a").isEmpty)
        var saved = false
        #expect(!migration.migrateCredential(pluginId: "source-a", defaults: defaults) { _, _ in saved = true })
        #expect(!saved)
        #expect(defaults.string(forKey: key) == "keep")
        #expect(defaults.string(forKey: "key") == "keep-alias")
    }

    @Test func untrustedActiveCrossPluginClaimBlocksMigration() throws {
        let name = "credential-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let declaration = ManifestSessionMigration(userDefaultsCookieKeys: ["shared.key"], cleanupUserDefaultsKeys: ["shared.key"])
        let migration = LegacySessionDefaultsMigration(
            platforms: [
                LiveParseJSPlatform(pluginId: "source-a", liveTypes: [], sessionMigration: declaration),
                LiveParseJSPlatform(pluginId: "source-b", liveTypes: [], sessionMigration: declaration)
            ],
            trustedMigrations: ["source-a": [declaration]]
        )
        defaults.set("keep", forKey: "shared.key")
        #expect(migration.eligibleKeys(for: .cookie, pluginId: "source-a").isEmpty)
        #expect(!migration.migrateCredential(pluginId: "source-a", defaults: defaults) { _, _ in Issue.record("Unexpected save") })
        #expect(defaults.string(forKey: "shared.key") == "keep")
    }

    @Test func loginDataStoreIdentifiersAreStableAndIsolated() {
        let first = PlatformSessionManager.webLoginDataStoreIdentifier(pluginId: "source-a")
        #expect(first.uuidString == "A906D85B-58A0-82C2-9E94-888BC8DBB67D")
        #expect(first == PlatformSessionManager.webLoginDataStoreIdentifier(pluginId: "source-a"))
        #expect(first != PlatformSessionManager.webLoginDataStoreIdentifier(pluginId: "source-b"))
    }

    #if DEBUG
    @Test func diagnosticsDoNotExposeSensitiveBodies() {
        let body = Data("fixture-secret".utf8)
        func render(_ sensitive: Bool = false, _ login: [String] = [], _ auth: [String] = [], _ request: [String: String] = [:], _ response: [String: String] = [:]) -> String {
            JSRuntime.debugHTTPResponseBody(data: body, parentSensitive: sensitive, loginDiagnosticSecrets: login, authorizationSecrets: auth, requestHeaders: request, responseHeaders: response)
        }
        for output in [render(true), render(false, ["fixture"]), render(false, [], ["fixture"]), render(false, [], [], ["AuThOrIzAtIoN": "fixture"]), render(false, [], [], ["CoOkIe": "fixture"]), render(false, [], [], [:], ["SeT-CoOkIe": "fixture"])] {
            #expect(output == "<redacted sensitive response, bytes=\(body.count)>")
        }
        #expect(render().contains("fixture-secret"))

        let largeBody = Data(repeating: 0x61, count: JSRuntime.maximumDebugHTTPResponseBodyBytes + 1_024)
        let bounded = JSRuntime.debugHTTPResponseBody(
            data: largeBody, parentSensitive: false, loginDiagnosticSecrets: [], authorizationSecrets: [],
            requestHeaders: [:], responseHeaders: [:]
        )
        #expect(bounded.hasPrefix("body="))
        #expect(bounded.hasSuffix("... <truncated, bytes=\(largeBody.count)>"))
        #expect(bounded.utf8.count <= JSRuntime.maximumDebugHTTPResponseBodyBytes + 64)
    }
    #endif
}
