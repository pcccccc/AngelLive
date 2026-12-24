import CommonCrypto
import CryptoKit
import Foundation

public enum PluginImageURLPolicy {
    public static func isEligible(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else {
            return false
        }
        return true
    }

    public static func normalizedHost(for url: URL) -> String? {
        guard isEligible(url), let host = url.host else { return nil }
        return ManifestDomainSyntax.normalizedHost(host)
    }

    public static func normalizedPath(for url: URL) -> String {
        let path = url.path
        return path.isEmpty ? "/" : path
    }
}

public enum PluginImageHeaderSanitizer {
    public static let maximumNameBytes = 128
    public static let maximumValueBytes = 2_048

    /// Reserved and hop-by-hop headers that plugins may never inject into image requests.
    public static let blockedHeaderNames: Set<String> = [
        "cookie",
        "authorization",
        "proxy-authorization",
        "host",
        "content-length",
        "transfer-encoding",
        "connection",
        "keep-alive",
        "proxy-connection",
        "te",
        "trailer",
        "upgrade"
    ]

    public static func sanitize(
        _ raw: [String: String],
        limit: Int = ManifestImageLoadingRule.maximumHeadersPerRule
    ) -> [String: String] {
        var result: [String: String] = [:]
        var seenLowercased: Set<String> = []

        for key in raw.keys.sorted() {
            guard result.count < limit else { break }
            let trimmedName = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidHeaderName(trimmedName) else { continue }
            let lowered = trimmedName.lowercased()
            guard !blockedHeaderNames.contains(lowered), seenLowercased.insert(lowered).inserted else {
                continue
            }
            guard let rawValue = raw[key] else { continue }
            let trimmedValue = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidHeaderValue(trimmedValue) else { continue }
            result[trimmedName] = trimmedValue
        }
        return result
    }

    /// Validates an RFC 9110 HTTP token (`tchar`) within the configured byte budget.
    static func isValidHeaderName(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        guard !bytes.isEmpty, bytes.count <= maximumNameBytes else { return false }
        return bytes.allSatisfy(isRFC9110TokenByte)
    }

    /// Rejects CR, LF, NUL, and other ASCII control characters (except HTAB).
    static func isValidHeaderValue(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard !bytes.isEmpty, bytes.count <= maximumValueBytes else { return false }
        return bytes.allSatisfy { byte in
            if byte == 0x09 { return true }
            if byte < 0x20 || byte == 0x7F { return false }
            return true
        }
    }

    private static func isRFC9110TokenByte(_ byte: UInt8) -> Bool {
        if (byte >= 0x30 && byte <= 0x39)
            || (byte >= 0x41 && byte <= 0x5A)
            || (byte >= 0x61 && byte <= 0x7A) {
            return true
        }
        switch byte {
        case 0x21, 0x23, 0x24, 0x25, 0x26, 0x27, 0x2A, 0x2B,
             0x2D, 0x2E, 0x5E, 0x5F, 0x60, 0x7C, 0x7E:
            return true
        default:
            return false
        }
    }
}

public struct ResolvedPluginImageLoadingRule: Equatable, Hashable, Sendable {
    public enum DecryptPlan: Equatable, Hashable, Sendable {
        case aesCBC(
            key: Data,
            iv: Data,
            padding: CipherPadding,
            passthroughPlainImage: Bool,
            stripOpenSSLSaltHeader: Bool
        )
        case xorPrefix(
            key: Data,
            prefixLength: Int,
            passthroughPlainImage: Bool
        )

        public enum CipherPadding: String, Equatable, Hashable, Sendable {
            case none
            case pkcs7
        }
    }

    public let hosts: [String]
    public let hostSuffixes: [String]
    public let pathPrefixes: [String]
    public let headers: [String: String]
    public let decryptPlan: DecryptPlan?
    /// Non-sensitive SHA-256 fingerprint (e.g. `"lpimg.v1.<24-hex>"`) covering version,
    /// normalized headers, and decrypt parameters. Never contains raw keys, IVs, or header values.
    public let cacheKeyFingerprint: String

    public var hasHeaders: Bool { !headers.isEmpty }
    public var hasDecrypt: Bool { decryptPlan != nil }

    public func matches(url: URL) -> Bool {
        guard let host = PluginImageURLPolicy.normalizedHost(for: url) else { return false }
        let hostMatched = hosts.contains(host) || hostSuffixes.contains { suffix in
            host == suffix || host.hasSuffix("." + suffix)
        }
        guard hostMatched else { return false }
        guard !pathPrefixes.isEmpty else { return true }
        let path = PluginImageURLPolicy.normalizedPath(for: url)
        return pathPrefixes.contains { path.hasPrefix($0) }
    }
}

public struct ResolvedPluginImageLoadingPolicy: Equatable, Hashable, Sendable {
    public let version: Int
    public let rules: [ResolvedPluginImageLoadingRule]
    public let fingerprint: String
    public let configuredHeaderNamesLowercased: Set<String>

    public var isEmpty: Bool { rules.isEmpty }

    public func matchingRule(for url: URL) -> ResolvedPluginImageLoadingRule? {
        guard PluginImageURLPolicy.isEligible(url) else { return nil }
        return rules.first { $0.matches(url: url) }
    }
}

public enum PluginImageDataTransformer {
    public static let maxPayloadBytes = 20 * 1024 * 1024
    public static let maximumXORKeyBytes = 1_024

    private static let openSSLSaltedMagic: [UInt8] = Array("Salted__".utf8)
    private static let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let riffMagic: [UInt8] = Array("RIFF".utf8)
    private static let webpMagic: [UInt8] = Array("WEBP".utf8)
    private static let gif87aMagic: [UInt8] = Array("GIF87a".utf8)
    private static let gif89aMagic: [UInt8] = Array("GIF89a".utf8)

    public static func compile(_ manifest: ManifestImageLoading) -> ResolvedPluginImageLoadingPolicy? {
        guard manifest.isSupportedByCurrentHost else { return nil }

        var compiledRules: [ResolvedPluginImageLoadingRule] = []
        compiledRules.reserveCapacity(min(manifest.rules.count, ManifestImageLoading.maximumRules))

        for rawRule in manifest.rules.prefix(ManifestImageLoading.maximumRules) {
            guard let compiled = compileRule(rawRule, version: manifest.version) else { continue }
            compiledRules.append(compiled)
        }

        guard !compiledRules.isEmpty else { return nil }

        var policyHasher = SHA256()
        hashField(&policyHasher, label: "policyVersion", value: Data("\(manifest.version)".utf8))
        for rule in compiledRules {
            hashField(&policyHasher, label: "rule", value: Data(rule.cacheKeyFingerprint.utf8))
            for host in rule.hosts {
                hashField(&policyHasher, label: "host", value: Data(host.utf8))
            }
            for suffix in rule.hostSuffixes {
                hashField(&policyHasher, label: "suffix", value: Data(suffix.utf8))
            }
            for prefix in rule.pathPrefixes {
                hashField(&policyHasher, label: "path", value: Data(prefix.utf8))
            }
        }
        let policyHex = shortHex(from: policyHasher.finalize(), hexLength: 24)
        let headerNames = Set(compiledRules.flatMap { $0.headers.keys.map { $0.lowercased() } })

        return ResolvedPluginImageLoadingPolicy(
            version: manifest.version,
            rules: compiledRules,
            fingerprint: "lpimg.policy.v\(manifest.version).\(policyHex)",
            configuredHeaderNamesLowercased: headerNames
        )
    }

    public static func transform(_ data: Data, using rule: ResolvedPluginImageLoadingRule) -> Data? {
        guard !data.isEmpty, data.count <= maxPayloadBytes else { return nil }
        guard let plan = rule.decryptPlan else { return data }

        switch plan {
        case .aesCBC(let key, let iv, let padding, let passthroughPlainImage, let stripOpenSSLSaltHeader):
            if passthroughPlainImage, isStrongPlainImage(data) {
                return data
            }
            let payload: Data
            if stripOpenSSLSaltHeader,
               data.count > 16,
               hasPrefixBytes(data, openSSLSaltedMagic) {
                // Only skips the fixed 16-byte OpenSSL header; does not perform KDF.
                payload = Data(data.dropFirst(16))
            } else {
                payload = data
            }
            return decryptAESCBC(payload, key: key, iv: iv, padding: padding)

        case .xorPrefix(let key, let prefixLength, let passthroughPlainImage):
            if passthroughPlainImage, isStrongPlainImage(data) {
                return data
            }
            return decryptXORPrefix(data, key: key, prefixLength: prefixLength)
        }
    }

    /// Checks only high-entropy 6–12 byte plain image signatures (WebP, PNG, GIF).
    /// Intentionally excludes the 3-byte JPEG marker (`FF D8 FF`) so random ciphertext is not misclassified.
    static func isStrongPlainImage(_ data: Data) -> Bool {
        if data.count >= 12,
           hasPrefixBytes(data, riffMagic),
           hasBytes(data, at: 8, matching: webpMagic) {
            return true
        }
        if data.count >= 8, hasPrefixBytes(data, pngMagic) {
            return true
        }
        if data.count >= 6,
           hasPrefixBytes(data, gif87aMagic) || hasPrefixBytes(data, gif89aMagic) {
            return true
        }
        return false
    }

    // MARK: - Rule Compilation

    private static func compileRule(
        _ rule: ManifestImageLoadingRule,
        version: Int
    ) -> ResolvedPluginImageLoadingRule? {
        guard !rule.hosts.isEmpty || !rule.hostSuffixes.isEmpty else { return nil }

        let headers = rule.headers.map {
            PluginImageHeaderSanitizer.sanitize($0, limit: ManifestImageLoadingRule.maximumHeadersPerRule)
        } ?? [:]

        let decryptPlan: ResolvedPluginImageLoadingRule.DecryptPlan?
        if let rawDecrypt = rule.decrypt {
            // Invalid decrypt declarations invalidate the entire rule rather than falling back silently.
            guard let compiledPlan = compileDecrypt(rawDecrypt) else { return nil }
            decryptPlan = compiledPlan
        } else {
            decryptPlan = nil
        }

        guard !headers.isEmpty || decryptPlan != nil else { return nil }

        let fingerprint = computeRuleFingerprint(
            version: version,
            headers: headers,
            decryptPlan: decryptPlan
        )

        return ResolvedPluginImageLoadingRule(
            hosts: rule.hosts,
            hostSuffixes: rule.hostSuffixes,
            pathPrefixes: rule.pathPrefixes ?? [],
            headers: headers,
            decryptPlan: decryptPlan,
            cacheKeyFingerprint: fingerprint
        )
    }

    private static func compileDecrypt(
        _ decrypt: ManifestImageDecrypt
    ) -> ResolvedPluginImageLoadingRule.DecryptPlan? {
        guard let keyBytes = decodeBytes(decrypt.key, encoding: decrypt.keyEncoding) else {
            return nil
        }

        switch decrypt.algorithm {
        case .aes128CBC:
            guard keyBytes.count == kCCKeySizeAES128,
                  let ivRaw = decrypt.iv,
                  let ivBytes = decodeBytes(ivRaw, encoding: decrypt.keyEncoding),
                  ivBytes.count == kCCBlockSizeAES128,
                  let padding = resolvedPadding(decrypt.padding) else {
                return nil
            }
            return .aesCBC(
                key: keyBytes,
                iv: ivBytes,
                padding: padding,
                passthroughPlainImage: decrypt.passthroughPlainImage,
                stripOpenSSLSaltHeader: decrypt.stripOpenSSLSaltHeader
            )

        case .aes256CBC:
            guard keyBytes.count == kCCKeySizeAES256,
                  let ivRaw = decrypt.iv,
                  let ivBytes = decodeBytes(ivRaw, encoding: decrypt.keyEncoding),
                  ivBytes.count == kCCBlockSizeAES128,
                  let padding = resolvedPadding(decrypt.padding) else {
                return nil
            }
            return .aesCBC(
                key: keyBytes,
                iv: ivBytes,
                padding: padding,
                passthroughPlainImage: decrypt.passthroughPlainImage,
                stripOpenSSLSaltHeader: decrypt.stripOpenSSLSaltHeader
            )

        case .xorPrefix:
            guard !keyBytes.isEmpty, keyBytes.count <= maximumXORKeyBytes else {
                return nil
            }
            let effectivePrefixLength: Int
            if let explicitLength = decrypt.prefixLength {
                guard explicitLength >= 1 else { return nil }
                effectivePrefixLength = min(explicitLength, ManifestImageDecrypt.maximumXORPrefixLength)
            } else {
                effectivePrefixLength = ManifestImageDecrypt.defaultXORPrefixLength
            }
            return .xorPrefix(
                key: keyBytes,
                prefixLength: effectivePrefixLength,
                passthroughPlainImage: decrypt.passthroughPlainImage
            )

        case .unsupported:
            return nil
        }
    }

    private static func resolvedPadding(
        _ padding: ManifestImageCipherPadding
    ) -> ResolvedPluginImageLoadingRule.DecryptPlan.CipherPadding? {
        switch padding {
        case .none:
            return ResolvedPluginImageLoadingRule.DecryptPlan.CipherPadding.none
        case .pkcs7:
            return .pkcs7
        case .unsupported:
            return nil
        }
    }

    private static func decodeBytes(_ value: String, encoding: ManifestImageKeyEncoding) -> Data? {
        switch encoding {
        case .utf8:
            let data = Data(value.utf8)
            return data.isEmpty ? nil : data
        case .hex:
            return decodeStrictHex(value)
        case .base64:
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let data = Data(base64Encoded: trimmed), !data.isEmpty else {
                return nil
            }
            return data
        case .unsupported:
            return nil
        }
    }

    private static func decodeStrictHex(_ value: String) -> Data? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let utf8 = Array(trimmed.utf8)
        guard !utf8.isEmpty, utf8.count % 2 == 0 else { return nil }

        var bytes: [UInt8] = []
        bytes.reserveCapacity(utf8.count / 2)

        var index = 0
        while index < utf8.count {
            guard let hi = hexNibble(utf8[index]),
                  let lo = hexNibble(utf8[index + 1]) else {
                return nil
            }
            bytes.append((hi << 4) | lo)
            index += 2
        }
        return Data(bytes)
    }

    private static func hexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39:
            return byte - 0x30
        case 0x41...0x46:
            return byte - 0x41 + 10
        case 0x61...0x66:
            return byte - 0x61 + 10
        default:
            return nil
        }
    }

    // MARK: - Crypto

    private static func decryptAESCBC(
        _ input: Data,
        key: Data,
        iv: Data,
        padding: ResolvedPluginImageLoadingRule.DecryptPlan.CipherPadding
    ) -> Data? {
        let targetLength = input.count
        guard targetLength > 0, targetLength <= maxPayloadBytes else { return nil }

        switch padding {
        case .none:
            let remainder = targetLength % kCCBlockSizeAES128
            let alignedLength = remainder == 0
                ? targetLength
                : targetLength + (kCCBlockSizeAES128 - remainder)

            var work = input
            if alignedLength > targetLength {
                work.append(contentsOf: repeatElement(UInt8(0), count: alignedLength - targetLength))
            }

            var output = Data(count: alignedLength)
            var decryptedCount = 0
            let status: CCCryptorStatus = output.withUnsafeMutableBytes { outBuf in
                work.withUnsafeBytes { inBuf in
                    key.withUnsafeBytes { keyBuf in
                        iv.withUnsafeBytes { ivBuf in
                            CCCrypt(
                                CCOperation(kCCDecrypt),
                                CCAlgorithm(kCCAlgorithmAES),
                                CCOptions(0),
                                keyBuf.baseAddress,
                                key.count,
                                ivBuf.baseAddress,
                                inBuf.baseAddress,
                                alignedLength,
                                outBuf.baseAddress,
                                alignedLength,
                                &decryptedCount
                            )
                        }
                    }
                }
            }
            guard status == kCCSuccess, decryptedCount >= targetLength else { return nil }
            return output.prefix(targetLength)

        case .pkcs7:
            guard targetLength % kCCBlockSizeAES128 == 0 else { return nil }
            let outputCapacity = targetLength + kCCBlockSizeAES128
            var output = Data(count: outputCapacity)
            var decryptedCount = 0
            let status: CCCryptorStatus = output.withUnsafeMutableBytes { outBuf in
                input.withUnsafeBytes { inBuf in
                    key.withUnsafeBytes { keyBuf in
                        iv.withUnsafeBytes { ivBuf in
                            CCCrypt(
                                CCOperation(kCCDecrypt),
                                CCAlgorithm(kCCAlgorithmAES),
                                CCOptions(kCCOptionPKCS7Padding),
                                keyBuf.baseAddress,
                                key.count,
                                ivBuf.baseAddress,
                                inBuf.baseAddress,
                                targetLength,
                                outBuf.baseAddress,
                                outputCapacity,
                                &decryptedCount
                            )
                        }
                    }
                }
            }
            guard status == kCCSuccess, decryptedCount <= outputCapacity else { return nil }
            return output.prefix(decryptedCount)
        }
    }

    private static func decryptXORPrefix(_ input: Data, key: Data, prefixLength: Int) -> Data? {
        guard !key.isEmpty, !input.isEmpty, input.count <= maxPayloadBytes else { return nil }
        let limit = min(prefixLength, input.count)
        guard limit > 0 else { return nil }

        let keyBytes = Array(key)
        let keyCount = keyBytes.count
        var output = Array(input)
        for index in 0..<limit {
            output[index] ^= keyBytes[index % keyCount]
        }
        return Data(output)
    }

    // MARK: - Fingerprinting & Byte Helpers

    private static func computeRuleFingerprint(
        version: Int,
        headers: [String: String],
        decryptPlan: ResolvedPluginImageLoadingRule.DecryptPlan?
    ) -> String {
        var hasher = SHA256()
        hashField(&hasher, label: "version", value: Data("\(version)".utf8))

        let sortedHeaders = headers
            .map { (name: $0.key.lowercased(), value: $0.value) }
            .sorted { lhs, rhs in
                if lhs.name != rhs.name { return lhs.name < rhs.name }
                return lhs.value < rhs.value
            }
        hashField(&hasher, label: "headerCount", value: Data("\(sortedHeaders.count)".utf8))
        for item in sortedHeaders {
            hashField(&hasher, label: "hName", value: Data(item.name.utf8))
            hashField(&hasher, label: "hVal", value: Data(item.value.utf8))
        }

        switch decryptPlan {
        case .none:
            hashField(&hasher, label: "decrypt", value: Data("none".utf8))
        case .aesCBC(let key, let iv, let padding, let passthrough, let stripSalt):
            hashField(&hasher, label: "decrypt", value: Data("aes-cbc-\(key.count * 8)".utf8))
            hashField(&hasher, label: "key", value: key)
            hashField(&hasher, label: "iv", value: iv)
            hashField(&hasher, label: "padding", value: Data(padding.rawValue.utf8))
            hashField(&hasher, label: "passthrough", value: Data([passthrough ? 1 : 0]))
            hashField(&hasher, label: "stripSalt", value: Data([stripSalt ? 1 : 0]))
        case .xorPrefix(let key, let prefixLength, let passthrough):
            hashField(&hasher, label: "decrypt", value: Data("xor-prefix".utf8))
            hashField(&hasher, label: "key", value: key)
            hashField(&hasher, label: "prefixLength", value: Data("\(prefixLength)".utf8))
            hashField(&hasher, label: "passthrough", value: Data([passthrough ? 1 : 0]))
        }

        let hex = shortHex(from: hasher.finalize(), hexLength: 24)
        return "lpimg.v\(version).\(hex)"
    }

    private static func hashField(_ hasher: inout SHA256, label: String, value: Data) {
        let labelBytes = Data(label.utf8)
        hasher.update(data: labelBytes)
        hasher.update(data: Data([0x3A])) // ":"
        var length = UInt64(value.count).bigEndian
        withUnsafeBytes(of: &length) { hasher.update(bufferPointer: $0) }
        hasher.update(data: value)
        hasher.update(data: Data([0x00]))
    }

    private static func shortHex(from digest: SHA256Digest, hexLength: Int) -> String {
        let full = digest.map { String(format: "%02x", $0) }.joined()
        return String(full.prefix(hexLength))
    }

    private static func hasPrefixBytes(_ data: Data, _ magic: [UInt8]) -> Bool {
        hasBytes(data, at: 0, matching: magic)
    }

    private static func hasBytes(_ data: Data, at offset: Int, matching magic: [UInt8]) -> Bool {
        guard offset >= 0, data.count >= offset + magic.count else { return false }
        let start = data.index(data.startIndex, offsetBy: offset)
        let end = data.index(start, offsetBy: magic.count)
        return data[start..<end].elementsEqual(magic)
    }
}
