import CommonCrypto
import Foundation
import os.lock
import Testing
@testable import AngelLiveCore

@Suite("Plugin image loading protocol, crypto, and fetch client")
struct PluginImageLoadingTests {

    // MARK: - Synthetic Crypto Test Helpers

    private static func aesCBCEncrypt(
        _ plaintext: Data,
        key: Data,
        iv: Data,
        pkcs7: Bool
    ) throws -> Data {
        let input: Data
        let options: CCOptions
        if pkcs7 {
            input = plaintext
            options = CCOptions(kCCOptionPKCS7Padding)
        } else {
            let remainder = plaintext.count % kCCBlockSizeAES128
            let aligned = remainder == 0 ? plaintext.count : plaintext.count + (kCCBlockSizeAES128 - remainder)
            var padded = plaintext
            if aligned > plaintext.count {
                padded.append(contentsOf: repeatElement(UInt8(0), count: aligned - plaintext.count))
            }
            input = padded
            options = 0
        }

        let capacity = input.count + kCCBlockSizeAES128
        var output = Data(count: capacity)
        var moved = 0
        let status: CCCryptorStatus = output.withUnsafeMutableBytes { outBuf in
            input.withUnsafeBytes { inBuf in
                key.withUnsafeBytes { keyBuf in
                    iv.withUnsafeBytes { ivBuf in
                        CCCrypt(
                            CCOperation(kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            options,
                            keyBuf.baseAddress,
                            key.count,
                            ivBuf.baseAddress,
                            inBuf.baseAddress,
                            input.count,
                            outBuf.baseAddress,
                            capacity,
                            &moved
                        )
                    }
                }
            }
        }
        try #require(status == kCCSuccess)
        return output.prefix(moved)
    }

    private static func xorPrefixTransform(_ input: Data, key: Data, prefixLength: Int) -> Data {
        let keyBytes = Array(key)
        var bytes = Array(input)
        let limit = min(prefixLength, bytes.count)
        for index in 0..<limit {
            bytes[index] ^= keyBytes[index % keyBytes.count]
        }
        return Data(bytes)
    }

    // MARK: - 1. Manifest Decoding & Sanitization

    @Test("Manifest tolerates unknown version and unknown decrypt enums without failing decode")
    func tolerantManifestDecoding() throws {
        let futureVersionJSON = #"""
        {
          "pluginId": "fixture.plugin",
          "version": "1.0.0",
          "apiVersion": 1,
          "liveTypes": ["fixture"],
          "entry": "index.js",
          "hostBehavior": {
            "imageLoading": {
              "version": 99,
              "rules": [{"unsupportedFutureShape": true}]
            }
          }
        }
        """#
        let futureManifest = try JSONDecoder().decode(LiveParsePluginManifest.self, from: Data(futureVersionJSON.utf8))
        let futureImageLoading = try #require(futureManifest.hostBehavior?.imageLoading)
        #expect(futureImageLoading.version == 99)
        #expect(!futureImageLoading.isSupportedByCurrentHost)
        #expect(PluginImageDataTransformer.compile(futureImageLoading) == nil)

        let mixedRulesJSON = #"""
        {
          "pluginId": "fixture.plugin",
          "version": "1.0.0",
          "apiVersion": 1,
          "liveTypes": ["fixture"],
          "entry": "index.js",
          "hostBehavior": {
            "imageLoading": {
              "version": 1,
              "rules": [
                {
                  "hosts": ["img.example.invalid"],
                  "headers": {
                    "Referer": "https://portal.example.invalid/",
                    "Cookie": "secret=1",
                    "Authorization": "Bearer secret",
                    "Proxy-Authorization": "Basic secret",
                    "Host": "spoof.example.invalid",
                    "Content-Length": "999",
                    "Transfer-Encoding": "chunked",
                    "Connection": "keep-alive",
                    "Keep-Alive": "timeout=5",
                    "Proxy-Connection": "keep-alive",
                    "TE": "trailers",
                    "Trailer": "X-Foo",
                    "Upgrade": "h2c",
                    "Bad Name": "value",
                    "X-Injected": "ok\r\nEvil: 1"
                  },
                  "decrypt": {
                    "algorithm": "chacha20",
                    "keyEncoding": "utf8",
                    "key": "0123456789abcdef"
                  }
                },
                {
                  "hosts": ["img.example.invalid"],
                  "headers": {
                    "Referer": "https://portal.example.invalid/",
                    "X-Custom-Token": "alpha",
                    "Cookie": "blocked=1",
                    "X-CRLF": "bad\nvalue"
                  }
                }
              ]
            }
          }
        }
        """#
        let manifest = try JSONDecoder().decode(LiveParsePluginManifest.self, from: Data(mixedRulesJSON.utf8))
        let imageLoading = try #require(manifest.hostBehavior?.imageLoading)
        #expect(imageLoading.rules.count == 2)
        #expect(imageLoading.rules[0].decrypt?.algorithm == .unsupported("chacha20"))

        // Invalid decrypt rule is dropped entirely; compilation falls through to the second valid rule.
        let policy = try #require(PluginImageDataTransformer.compile(imageLoading))
        #expect(policy.rules.count == 1)
        let rule = try #require(policy.matchingRule(for: URL(string: "https://img.example.invalid/poster.jpg")!))
        #expect(rule.headers == [
            "Referer": "https://portal.example.invalid/",
            "X-Custom-Token": "alpha"
        ])
        #expect(!rule.hasDecrypt)
    }

    @Test("DNS label boundaries, single-label suffix rejection, empty path normalization, and URL eligibility")
    func domainAndPathMatchingBoundaries() throws {
        let declaration = ManifestImageLoading(
            version: 1,
            rules: [
                ManifestImageLoadingRule(
                    hosts: ["IMG.EXAMPLE.INVALID."],
                    hostSuffixes: ["invalid", "sub.example.invalid"],
                    pathPrefixes: ["", "/"],
                    headers: ["Referer": "https://first.example.invalid/"]
                ),
                ManifestImageLoadingRule(
                    hostSuffixes: ["example.invalid"],
                    headers: ["Referer": "https://second.example.invalid/"]
                )
            ]
        )
        let policy = try #require(PluginImageDataTransformer.compile(declaration))
        #expect(policy.rules[0].hostSuffixes == ["sub.example.invalid"])

        // Exact host match with empty URL path normalized to "/".
        let rootMatch = try #require(policy.matchingRule(for: URL(string: "https://img.example.invalid")!))
        #expect(rootMatch.headers["Referer"] == "https://first.example.invalid/")

        // Suffix matches exact suffix and subdomains, never partial label suffix.
        let subMatch = try #require(policy.matchingRule(for: URL(string: "https://a.sub.example.invalid/x.jpg")!))
        #expect(subMatch.headers["Referer"] == "https://first.example.invalid/")
        #expect(policy.matchingRule(for: URL(string: "https://evilexample.invalid/x.jpg")!) == nil)

        // First matching rule wins.
        let secondMatch = try #require(policy.matchingRule(for: URL(string: "https://other.example.invalid/x.jpg")!))
        #expect(secondMatch.headers["Referer"] == "https://second.example.invalid/")

        // Non-http(s) and credentialed URLs are rejected.
        #expect(policy.matchingRule(for: URL(string: "file:///tmp/img.example.invalid/a.jpg")!) == nil)
        #expect(policy.matchingRule(for: URL(string: "https://user:pass@img.example.invalid/a.jpg")!) == nil)
    }

    @Test("Invalid key lengths, malformed hex, and non-positive XOR prefixLength invalidate the rule")
    func invalidCryptoDeclarationsAreRejected() {
        let invalidRules: [ManifestImageLoadingRule] = [
            // AES-128 key too short
            ManifestImageLoadingRule(
                hosts: ["img.example.invalid"],
                decrypt: ManifestImageDecrypt(algorithm: .aes128CBC, keyEncoding: .utf8, key: "short", iv: "0123456789abcdef")
            ),
            // AES-256 key wrong length (16 instead of 32)
            ManifestImageLoadingRule(
                hosts: ["img.example.invalid"],
                decrypt: ManifestImageDecrypt(algorithm: .aes256CBC, keyEncoding: .utf8, key: "0123456789abcdef", iv: "0123456789abcdef")
            ),
            // Odd-length hex key
            ManifestImageLoadingRule(
                hosts: ["img.example.invalid"],
                decrypt: ManifestImageDecrypt(algorithm: .aes128CBC, keyEncoding: .hex, key: "abc", iv: "00112233445566778899aabbccddeeff")
            ),
            // Non-hex characters
            ManifestImageLoadingRule(
                hosts: ["img.example.invalid"],
                decrypt: ManifestImageDecrypt(algorithm: .aes128CBC, keyEncoding: .hex, key: String(repeating: "zz", count: 16), iv: String(repeating: "11", count: 16))
            ),
            // Explicit prefixLength <= 0 rejected
            ManifestImageLoadingRule(
                hosts: ["img.example.invalid"],
                decrypt: ManifestImageDecrypt(algorithm: .xorPrefix, keyEncoding: .utf8, key: "fixture-key", prefixLength: 0)
            ),
            ManifestImageLoadingRule(
                hosts: ["img.example.invalid"],
                decrypt: ManifestImageDecrypt(algorithm: .xorPrefix, keyEncoding: .utf8, key: "fixture-key", prefixLength: -10)
            ),
            // Unsupported padding
            ManifestImageLoadingRule(
                hosts: ["img.example.invalid"],
                decrypt: ManifestImageDecrypt(algorithm: .aes128CBC, keyEncoding: .utf8, key: "0123456789abcdef", iv: "fedcba9876543210", padding: .unsupported("iso10126"))
            )
        ]

        let compiled = PluginImageDataTransformer.compile(ManifestImageLoading(version: 1, rules: invalidRules))
        #expect(compiled == nil)
    }

    // MARK: - 2. Synthetic Crypto Vectors & Plain-Image Passthrough

    @Test("Synthetic AES-128-CBC NoPadding (aligned & unaligned), PKCS7, OpenSSL header, AES-256-CBC hex/base64, and XOR-prefix")
    func syntheticDecryptVectors() throws {
        let key128 = Data("0123456789abcdef".utf8)
        let iv128 = Data("fedcba9876543210".utf8)

        // Vector 1: AES-128-CBC / NoPadding, 32-byte aligned
        let plainAligned = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0x00, 0x01])
            + Data(repeating: 0x22, count: 16)
        let cipherAligned = try Self.aesCBCEncrypt(plainAligned, key: key128, iv: iv128, pkcs7: false)

        let ruleNoPad = try #require(PluginImageDataTransformer.compile(ManifestImageLoading(rules: [
            ManifestImageLoadingRule(
                hosts: ["img.example.invalid"],
                decrypt: ManifestImageDecrypt(
                    algorithm: .aes128CBC,
                    keyEncoding: .utf8,
                    key: "0123456789abcdef",
                    iv: "fedcba9876543210",
                    padding: .none
                )
            )
        ]))?.rules.first)
        #expect(PluginImageDataTransformer.transform(cipherAligned, using: ruleNoPad) == plainAligned)

        // Vector 2: AES-128-CBC / NoPadding, 19-byte unaligned tail (zero-pad to 32B, decrypt, truncate back to 19B)
        let unalignedCipher = cipherAligned.prefix(16) + Data([0x11, 0x22, 0x33])
        var paddedForExpected = unalignedCipher
        paddedForExpected.append(contentsOf: repeatElement(UInt8(0), count: 13))
        let expectedFull = try #require(PluginImageDataTransformer.transform(paddedForExpected, using: ruleNoPad))
        let decryptedUnaligned = try #require(PluginImageDataTransformer.transform(unalignedCipher, using: ruleNoPad))
        #expect(decryptedUnaligned.count == 19)
        #expect(decryptedUnaligned == expectedFull.prefix(19))

        // Vector 3: AES-128-CBC / PKCS7
        let plain16 = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0x00, 0x01])
        let cipherPKCS7 = try Self.aesCBCEncrypt(plain16, key: key128, iv: iv128, pkcs7: true)
        #expect(cipherPKCS7.count == 32)
        let rulePKCS7 = try #require(PluginImageDataTransformer.compile(ManifestImageLoading(rules: [
            ManifestImageLoadingRule(
                hosts: ["img.example.invalid"],
                decrypt: ManifestImageDecrypt(
                    algorithm: .aes128CBC,
                    keyEncoding: .utf8,
                    key: "0123456789abcdef",
                    iv: "fedcba9876543210",
                    padding: .pkcs7
                )
            )
        ]))?.rules.first)
        #expect(PluginImageDataTransformer.transform(cipherPKCS7, using: rulePKCS7) == plain16)

        // Vector 4: stripOpenSSLSaltHeader skips fixed 16-byte "Salted__" + 8-byte salt prefix without KDF
        let saltedPayload = Data("Salted__12345678".utf8) + cipherAligned
        let ruleSalted = try #require(PluginImageDataTransformer.compile(ManifestImageLoading(rules: [
            ManifestImageLoadingRule(
                hosts: ["img.example.invalid"],
                decrypt: ManifestImageDecrypt(
                    algorithm: .aes128CBC,
                    keyEncoding: .utf8,
                    key: "0123456789abcdef",
                    iv: "fedcba9876543210",
                    padding: .none,
                    stripOpenSSLSaltHeader: true
                )
            )
        ]))?.rules.first)
        #expect(PluginImageDataTransformer.transform(saltedPayload, using: ruleSalted) == plainAligned)

        // Vector 5: AES-256-CBC with hex encoding & base64 encoding
        let key256 = Data((0..<32).map { UInt8($0) })
        let iv256 = Data((100..<116).map { UInt8($0) })
        let cipher256 = try Self.aesCBCEncrypt(plainAligned, key: key256, iv: iv256, pkcs7: false)
        let key256Hex = key256.map { String(format: "%02x", $0) }.joined()
        let iv256Hex = iv256.map { String(format: "%02x", $0) }.joined()
        let rule256Hex = try #require(PluginImageDataTransformer.compile(ManifestImageLoading(rules: [
            ManifestImageLoadingRule(
                hosts: ["img.example.invalid"],
                decrypt: ManifestImageDecrypt(
                    algorithm: .aes256CBC,
                    keyEncoding: .hex,
                    key: key256Hex,
                    iv: iv256Hex,
                    padding: .none
                )
            )
        ]))?.rules.first)
        #expect(PluginImageDataTransformer.transform(cipher256, using: rule256Hex) == plainAligned)

        let rule256Base64 = try #require(PluginImageDataTransformer.compile(ManifestImageLoading(rules: [
            ManifestImageLoadingRule(
                hosts: ["img.example.invalid"],
                decrypt: ManifestImageDecrypt(
                    algorithm: .aes256CBC,
                    keyEncoding: .base64,
                    key: key256.base64EncodedString(),
                    iv: iv256.base64EncodedString(),
                    padding: .none
                )
            )
        ]))?.rules.first)
        #expect(PluginImageDataTransformer.transform(cipher256, using: rule256Base64) == plainAligned)

        // Vector 6: XOR-Prefix (first 100 bytes XORed cyclically, bytes >= 100 unchanged; clamped max prefixLength)
        let xorKey = Data("fixture-xor-key-01".utf8)
        let plainXOR = Data([0xFF, 0xD8, 0xFF, 0xE0])
            + Data(repeating: 0xAA, count: 96)
            + Data([0x11, 0x22, 0x33, 0x44])
        let cipherXOR = Self.xorPrefixTransform(plainXOR, key: xorKey, prefixLength: 100)
        #expect(cipherXOR.suffix(4) == Data([0x11, 0x22, 0x33, 0x44]))

        let ruleXOR = try #require(PluginImageDataTransformer.compile(ManifestImageLoading(rules: [
            ManifestImageLoadingRule(
                hosts: ["alt.example.invalid"],
                decrypt: ManifestImageDecrypt(
                    algorithm: .xorPrefix,
                    keyEncoding: .utf8,
                    key: "fixture-xor-key-01"
                )
            )
        ]))?.rules.first)
        #expect(PluginImageDataTransformer.transform(cipherXOR, using: ruleXOR) == plainXOR)

        // Empty and > 20 MiB payloads safely return nil.
        #expect(PluginImageDataTransformer.transform(Data(), using: ruleNoPad) == nil)
        let oversized = Data(count: PluginImageDataTransformer.maxPayloadBytes + 1)
        #expect(PluginImageDataTransformer.transform(oversized, using: ruleNoPad) == nil)
    }

    @Test("Strong plain-image magic bytes passthrough PNG/WebP/GIF but never 3-byte JPEG marker")
    func strongMagicPassthrough() throws {
        let key = Data("0123456789abcdef".utf8)
        let iv = Data("fedcba9876543210".utf8)
        let rule = try #require(PluginImageDataTransformer.compile(ManifestImageLoading(rules: [
            ManifestImageLoadingRule(
                hosts: ["img.example.invalid"],
                decrypt: ManifestImageDecrypt(
                    algorithm: .aes128CBC,
                    keyEncoding: .utf8,
                    key: "0123456789abcdef",
                    iv: "fedcba9876543210",
                    padding: .none,
                    passthroughPlainImage: true
                )
            )
        ]))?.rules.first)

        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01])
        let webp = Data("RIFF".utf8) + Data([0x10, 0x00, 0x00, 0x00]) + Data("WEBP".utf8) + Data([0x01, 0x02])
        let gif87 = Data("GIF87a".utf8) + Data([0x01, 0x00])
        let gif89 = Data("GIF89a".utf8) + Data([0x01, 0x00])
        #expect(PluginImageDataTransformer.transform(png, using: rule) == png)
        #expect(PluginImageDataTransformer.transform(webp, using: rule) == webp)
        #expect(PluginImageDataTransformer.transform(gif87, using: rule) == gif87)
        #expect(PluginImageDataTransformer.transform(gif89, using: rule) == gif89)

        // A 16-byte ciphertext starting with FF D8 FF must still be decrypted, never treated as plain JPEG.
        let fakeJPEGCipher = Data([0xFF, 0xD8, 0xFF, 0x01, 0x02, 0x03, 0x04, 0x05,
                                   0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D])
        let decrypted = try #require(PluginImageDataTransformer.transform(fakeJPEGCipher, using: rule))
        #expect(decrypted != fakeJPEGCipher)
        #expect(try Self.aesCBCEncrypt(decrypted, key: key, iv: iv, pkcs7: false) == fakeJPEGCipher)

        // When passthroughPlainImage is false, PNG bytes are still decrypted.
        let strictRule = try #require(PluginImageDataTransformer.compile(ManifestImageLoading(rules: [
            ManifestImageLoadingRule(
                hosts: ["img.example.invalid"],
                decrypt: ManifestImageDecrypt(
                    algorithm: .xorPrefix,
                    keyEncoding: .utf8,
                    key: "fixture-key",
                    prefixLength: 8,
                    passthroughPlainImage: false
                )
            )
        ]))?.rules.first)
        #expect(PluginImageDataTransformer.transform(png, using: strictRule) != png)
    }

    @Test("cacheKeyFingerprint hides raw secrets and changes whenever key, iv, or headers change")
    func fingerprintHygieneAndSensitivity() throws {
        func compileSingle(
            headers: [String: String]? = nil,
            key: String? = nil,
            iv: String? = nil
        ) throws -> ResolvedPluginImageLoadingRule {
            let decrypt = key.map {
                ManifestImageDecrypt(
                    algorithm: .aes128CBC,
                    keyEncoding: .utf8,
                    key: $0,
                    iv: iv ?? "fedcba9876543210",
                    padding: .none
                )
            }
            let policy = try #require(PluginImageDataTransformer.compile(ManifestImageLoading(rules: [
                ManifestImageLoadingRule(hosts: ["img.example.invalid"], headers: headers, decrypt: decrypt)
            ])))
            return try #require(policy.rules.first)
        }

        let r1 = try compileSingle(headers: ["Referer": "https://a.example.invalid/"], key: "0123456789abcdef")
        let r2 = try compileSingle(headers: ["Referer": "https://b.example.invalid/"], key: "0123456789abcdef")
        let r3 = try compileSingle(headers: ["Referer": "https://a.example.invalid/"], key: "abcdef0123456789")
        let headerOnlyA = try compileSingle(headers: ["Referer": "https://a.example.invalid/"])
        let headerOnlyB = try compileSingle(headers: ["Referer": "https://b.example.invalid/"])

        #expect(r1.cacheKeyFingerprint.hasPrefix("lpimg.v1."))
        #expect(!r1.cacheKeyFingerprint.contains("0123456789abcdef"))
        #expect(!r1.cacheKeyFingerprint.contains("fedcba9876543210"))
        #expect(!r1.cacheKeyFingerprint.contains("a.example.invalid"))
        #expect(r1.cacheKeyFingerprint != r2.cacheKeyFingerprint)
        #expect(r1.cacheKeyFingerprint != r3.cacheKeyFingerprint)
        #expect(headerOnlyA.cacheKeyFingerprint != headerOnlyB.cacheKeyFingerprint)
    }

    // MARK: - 3. PlatformHostBehavior Revision Cache Invalidation

    @Test("PlatformHostBehavior invalidates compiled image policy when same plugin version is overwritten and reloaded")
    func hostBehaviorCacheInvalidatesOnOverwrite() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PluginImagePolicyTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let pluginDir = root.appendingPathComponent("plugins/fixture.plugin/1.0.0", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        try Data("globalThis.LiveParsePlugin = { apiVersion: 1 };".utf8)
            .write(to: pluginDir.appendingPathComponent("index.js"))

        let manifestURL = pluginDir.appendingPathComponent("manifest.json")
        let storage = try LiveParsePluginStorage(baseDirectory: root)
        let manager = LiveParsePluginManager(storage: storage)

        func writeManifest(referer: String) throws {
            let json = """
            {
              "pluginId": "fixture.plugin",
              "version": "1.0.0",
              "apiVersion": 1,
              "liveTypes": ["fixture"],
              "entry": "index.js",
              "hostBehavior": {
                "imageLoading": {
                  "version": 1,
                  "rules": [
                    {
                      "hosts": ["img.example.invalid"],
                      "headers": { "Referer": "\(referer)" }
                    }
                  ]
                }
              }
            }
            """
            try Data(json.utf8).write(to: manifestURL)
            LiveParsePluginStorage.bumpMutationRevision()
            try manager.reload()
        }

        try writeManifest(referer: "https://rev1.example.invalid/")
        let policy1 = try #require(PlatformHostBehavior.imageLoadingPolicy(forPluginId: "fixture.plugin", manager: manager))
        #expect(policy1.rules.first?.headers["Referer"] == "https://rev1.example.invalid/")

        try writeManifest(referer: "https://rev2.example.invalid/")
        let policy2 = try #require(PlatformHostBehavior.imageLoadingPolicy(forPluginId: "fixture.plugin", manager: manager))
        #expect(policy2.rules.first?.headers["Referer"] == "https://rev2.example.invalid/")
        #expect(policy1.fingerprint != policy2.fingerprint)
    }

    // MARK: - 4. PluginImageFetchClient Redirect & Size Guard

    @Test("PluginImageFetchClient strips headers on cross-domain 302 redirect, switches rule on matched redirect, and enforces size cap")
    func fetchClientRedirectAndSizeCap() async throws {
        let key = Data("0123456789abcdef".utf8)
        let iv = Data("fedcba9876543210".utf8)
        let plain = Data([0xFF, 0xD8, 0xFF, 0xE0]) + Data(repeating: 0x55, count: 28)
        let xorKey = Data("fixture-xor-key".utf8)
        let cipherXOR = Self.xorPrefixTransform(plain, key: xorKey, prefixLength: 16)
        let cipherAES = try Self.aesCBCEncrypt(plain, key: key, iv: iv, pkcs7: false)

        let policy = try #require(PluginImageDataTransformer.compile(ManifestImageLoading(rules: [
            ManifestImageLoadingRule(
                hosts: ["img.example.invalid"],
                headers: ["X-Source-Token": "alpha", "Referer": "https://portal.example.invalid/"],
                decrypt: ManifestImageDecrypt(
                    algorithm: .aes128CBC,
                    keyEncoding: .utf8,
                    key: "0123456789abcdef",
                    iv: "fedcba9876543210",
                    padding: .none
                )
            ),
            ManifestImageLoadingRule(
                hosts: ["alt.example.invalid"],
                headers: ["X-Alt-Ref": "beta"],
                decrypt: ManifestImageDecrypt(
                    algorithm: .xorPrefix,
                    keyEncoding: .utf8,
                    key: "fixture-xor-key",
                    prefixLength: 16
                )
            )
        ])))

        let capturedHeaders = OSAllocatedUnfairLock(initialState: [String: [String: String]]())
        let sessionID = UUID().uuidString
        CoreMockImageURLProtocol.register(sessionID: sessionID) { request in
            let url = request.url!
            capturedHeaders.withLock { $0[url.absoluteString] = request.allHTTPHeaderFields ?? [:] }

            switch url.path {
            case "/direct-aes":
                return .data(statusCode: 200, headers: [:], body: cipherAES)
            case "/redirect-to-plain":
                return .redirect(location: "https://third.example.invalid/plain-target")
            case "/plain-target":
                return .data(statusCode: 200, headers: [:], body: plain)
            case "/redirect-to-alt":
                return .redirect(location: "https://alt.example.invalid/alt-target")
            case "/alt-target":
                return .data(statusCode: 200, headers: [:], body: cipherXOR)
            case "/redirect-to-file":
                return .redirect(location: "file:///etc/passwd")
            case "/oversized-header":
                return .data(statusCode: 200, headers: ["Content-Length": "4096"], body: Data(repeating: 0x01, count: 16))
            case "/oversized-stream":
                return .chunked(statusCode: 200, chunks: [Data(repeating: 0x02, count: 40), Data(repeating: 0x03, count: 40)])
            default:
                return .data(statusCode: 404, headers: [:], body: Data())
            }
        }
        defer { CoreMockImageURLProtocol.unregister(sessionID: sessionID) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoreMockImageURLProtocol.self]
        config.httpAdditionalHeaders = ["X-Test-Session": sessionID]
        let client = PluginImageFetchClient(configuration: config, maxPayloadBytes: 64)

        // 1. Direct encrypted image fetch.
        let directData = try await client.fetchImageData(
            from: URL(string: "https://img.example.invalid/direct-aes")!,
            policy: policy
        )
        #expect(directData == plain)
        let directReqHeaders = capturedHeaders.withLock { $0["https://img.example.invalid/direct-aes"] ?? [:] }
        #expect(directReqHeaders["X-Source-Token"] == "alpha")

        // 2. 302 to unmatched third-party host strips old headers and returns plain bytes untouched.
        let redirectedPlain = try await client.fetchImageData(
            from: URL(string: "https://img.example.invalid/redirect-to-plain")!,
            policy: policy
        )
        #expect(redirectedPlain == plain)
        let thirdHeaders = capturedHeaders.withLock { $0["https://third.example.invalid/plain-target"] ?? [:] }
        #expect(thirdHeaders["X-Source-Token"] == nil)
        #expect(thirdHeaders["Referer"] == nil)

        // 3. 302 to another matched host swaps headers and decrypts with the destination rule.
        let redirectedAlt = try await client.fetchImageData(
            from: URL(string: "https://img.example.invalid/redirect-to-alt")!,
            policy: policy
        )
        #expect(redirectedAlt == plain)
        let altHeaders = capturedHeaders.withLock { $0["https://alt.example.invalid/alt-target"] ?? [:] }
        #expect(altHeaders["X-Source-Token"] == nil)
        #expect(altHeaders["Referer"] == nil)
        #expect(altHeaders["X-Alt-Ref"] == "beta")

        // 4. 302 to ineligible scheme is rejected.
        do {
            _ = try await client.fetchImageData(
                from: URL(string: "https://img.example.invalid/redirect-to-file")!,
                policy: policy
            )
            Issue.record("Expected ineligible redirect to fail")
        } catch let error as PluginImageFetchError {
            #expect(error == .ineligibleURL)
        }

        // 5. Oversized Content-Length pre-check cancels before reading full payload.
        do {
            _ = try await client.fetchImageData(
                from: URL(string: "https://img.example.invalid/oversized-header")!,
                policy: policy
            )
            Issue.record("Expected Content-Length guard to reject oversized response")
        } catch let error as PluginImageFetchError {
            #expect(error == .payloadTooLarge)
        }

        // 6. Streaming chunked response exceeding maxPayloadBytes is cancelled.
        do {
            _ = try await client.fetchImageData(
                from: URL(string: "https://img.example.invalid/oversized-stream")!,
                policy: policy
            )
            Issue.record("Expected streaming guard to reject oversized chunked response")
        } catch let error as PluginImageFetchError {
            #expect(error == .payloadTooLarge)
        }
    }

    // MARK: - 5. Host.capabilities.imageLoading Read-Only Registration

    @Test("Host.capabilities.imageLoading reflects live registration and cannot be overwritten by plugin JS")
    func imageLoadingCapabilityIsLiveAndReadOnly() async throws {
        let registry = LiveParseHostImageCapabilityRegistry()
        let runtime = JSRuntime(
            pluginId: "fixture.plugin",
            session: .shared,
            nativeStream: nil,
            loginTransactionStore: .shared,
            credentialDomains: [],
            platformSessionOverride: nil,
            logHandler: nil,
            imageLoadingVersionProvider: { registry.imageLoadingVersion }
        )

        try await runtime.evaluate(script: """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              async inspect() {
                Host.capabilities.imageLoading = 99;
                var deleted = delete Host.capabilities.imageLoading;
                var replaced = false;
                try {
                  Object.defineProperty(Host.capabilities, "imageLoading", { value: 99 });
                  replaced = true;
                } catch (_) {}
                return { version: Host.capabilities.imageLoading, deleted: deleted, replaced: replaced };
              }
            };
            """)

        let before = try #require(try await runtime.callPluginFunction(name: "inspect") as? [String: Any])
        #expect(before["version"] as? Int == 0)
        #expect(before["deleted"] as? Bool == false)
        #expect(before["replaced"] as? Bool == false)

        registry.enableImageLoadingV1()
        registry.enableImageLoadingV1()

        let after = try #require(try await runtime.callPluginFunction(name: "inspect") as? [String: Any])
        #expect(after["version"] as? Int == 1)
        #expect(after["deleted"] as? Bool == false)
        #expect(after["replaced"] as? Bool == false)
        #expect(LiveParseHostImageCapabilityRegistry().imageLoadingVersion == 0)
    }
}

// MARK: - Isolated Mock URLProtocol

private final class CoreMockImageURLProtocol: URLProtocol {
    enum Action: Sendable {
        case data(statusCode: Int, headers: [String: String], body: Data)
        case chunked(statusCode: Int, chunks: [Data])
        case redirect(location: String)
    }

    private static let handlers = OSAllocatedUnfairLock(
        initialState: [String: @Sendable (URLRequest) -> Action]()
    )

    static func register(sessionID: String, handler: @escaping @Sendable (URLRequest) -> Action) {
        handlers.withLock { $0[sessionID] = handler }
    }

    static func unregister(sessionID: String) {
        handlers.withLock { _ = $0.removeValue(forKey: sessionID) }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "X-Test-Session") != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let sessionID = request.value(forHTTPHeaderField: "X-Test-Session"),
              let handler = Self.handlers.withLock({ $0[sessionID] }),
              let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        switch handler(request) {
        case .data(let statusCode, let headers, let body):
            let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !body.isEmpty {
                client?.urlProtocol(self, didLoad: body)
            }
            client?.urlProtocolDidFinishLoading(self)

        case .chunked(let statusCode, let chunks):
            let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: [:])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in chunks {
                client?.urlProtocol(self, didLoad: chunk)
            }
            client?.urlProtocolDidFinishLoading(self)

        case .redirect(let location):
            let response = HTTPURLResponse(
                url: url,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": location]
            )!
            var nextRequest = URLRequest(url: URL(string: location)!)
            if let fields = request.allHTTPHeaderFields {
                for (name, value) in fields {
                    nextRequest.setValue(value, forHTTPHeaderField: name)
                }
            }
            client?.urlProtocol(self, wasRedirectedTo: nextRequest, redirectResponse: response)
        }
    }

    override func stopLoading() {}
}
