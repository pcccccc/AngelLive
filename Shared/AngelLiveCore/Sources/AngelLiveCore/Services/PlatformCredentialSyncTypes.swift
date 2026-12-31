import CryptoKit
import Foundation

// MARK: - Cookie 同步数据模型

/// Cookie 同步来源
public enum CookieSyncSource: String, Codable, Sendable {
    case local = "local"
    case iCloud = "icloud"
    case bonjour = "bonjour"
    case manual = "manual"
}

/// 同步的 Cookie 数据
public struct SyncedCookieData: Codable, Sendable {
    public let cookie: String
    public let uid: String?
    public let timestamp: Date
    public let source: CookieSyncSource
    public let deviceName: String?
    public let platformId: String?

    public init(cookie: String, uid: String?, timestamp: Date = Date(), source: CookieSyncSource, deviceName: String? = nil, platformId: String? = nil) {
        self.cookie = cookie
        self.uid = uid
        self.timestamp = timestamp
        self.source = source
        self.deviceName = deviceName
        self.platformId = platformId
    }
}

/// 多平台同步载荷
public struct MultiPlatformSyncPayload: Codable, Sendable {
    public let sessions: [SyncedCookieData]
    public let deviceName: String?
    public let timestamp: Date

    public init(sessions: [SyncedCookieData], deviceName: String? = nil) {
        self.sessions = sessions
        self.deviceName = deviceName
        self.timestamp = Date()
    }
}

struct BonjourPayloadBuffer: Sendable {
    static let maximumSize = 1_048_576

    enum BufferError: Error {
        case payloadTooLarge
    }

    private var bytes = Data()
    private let limit: Int

    init(limit: Int = Self.maximumSize) {
        self.limit = limit
    }

    mutating func append(_ chunk: Data?, isComplete: Bool) throws -> Data? {
        if let chunk {
            guard chunk.count <= limit - bytes.count else {
                throw BufferError.payloadTooLarge
            }
            bytes.append(chunk)
        }
        return isComplete ? bytes : nil
    }
}

// MARK: - Bonjour pairing

enum BonjourCredentialPairing {
    enum Role: UInt8 {
        case sender, receiver

        var peer: Self { self == .sender ? .receiver : .sender }
    }

    enum PairingError: Error { case authentication, invalidFrame }

    static func newCode(excluding previous: String? = nil) -> String {
        var code: String
        repeat {
            // Int.random uses SystemRandomNumberGenerator and unbiased range sampling.
            code = String(format: "%06d", Int.random(in: 0..<1_000_000))
        } while code == previous
        return code
    }

    // One authenticated message per connection. Separate keys for credentials and the receipt.
    @MainActor
    final class Channel {
        private var payloadKey: SymmetricKey?
        private let receiptKey: SymmetricKey

        fileprivate init(payloadKey: SymmetricKey, receiptKey: SymmetricKey) {
            self.payloadKey = payloadKey
            self.receiptKey = receiptKey
        }

        private func takeKey() throws -> SymmetricKey {
            guard let key = payloadKey else { throw PairingError.authentication }
            payloadKey = nil
            return key
        }

        func seal(_ plaintext: Data) throws -> Data {
            guard let sealed = try AES.GCM.seal(plaintext, using: takeKey()).combined else {
                throw PairingError.invalidFrame
            }
            return sealed
        }

        func open(_ ciphertext: Data) throws -> Data {
            let key = try takeKey()
            return try AES.GCM.open(AES.GCM.SealedBox(combined: ciphertext), using: key)
        }

        func receipt(for ciphertext: Data) -> Data {
            Data(HMAC<SHA256>.authenticationCode(for: ciphertext, using: receiptKey))
        }

        func verifyReceipt(_ receipt: Data, for ciphertext: Data) -> Bool {
            HMAC<SHA256>.isValidAuthenticationCode(receipt, authenticating: ciphertext, using: receiptKey)
        }
    }

    // EC-SPEKE: the full passcode selects a P-256 point whose discrete logarithm is
    // unknown. Hashing the code to a *private scalar* and multiplying the standard
    // generator would reveal the relation between generators and is not equivalent.
    struct Passkey {
        fileprivate let generator: P256.KeyAgreement.PublicKey

        init(code: String) throws {
            guard code.utf8.count == 6, code.utf8.allSatisfy({ (48...57).contains($0) }) else {
                throw PairingError.authentication
            }
            // Construct the local code's point before opening the socket or displaying the
            // code. The peer supplies no input to point selection. Always try the same
            // number of compressed encodings; choose the first valid x with even y.
            let seed = Data(("AngelLive/credential-pairing/SPEKE-P256/v1/" + code).utf8)
            var selected: P256.KeyAgreement.PublicKey?
            for counter in UInt8(0)..<64 {
                let x = SHA256.hash(data: seed + [counter])
                let candidate = try? P256.KeyAgreement.PublicKey(compressedRepresentation: Data([2]) + x)
                if selected == nil { selected = candidate }
            }
            guard let selected else { throw PairingError.authentication }
            generator = selected
        }
    }

    @MainActor
    static func authenticate(
        role: Role, passkey: Passkey,
        send: (Data) async throws -> Void,
        receive: (Int) async throws -> Data
    ) async throws -> Channel {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        // CryptoKit ECDH returns the x-coordinate of scalar × point. Either sign
        // of a received share gives the same final x-coordinate on this prime-order curve.
        let share = try ephemeral.sharedSecretFromKeyAgreement(with: passkey.generator).withUnsafeBytes { Data($0) }
        let version = Data("ALCP1".utf8)
        try await send(version + share)
        let hello = try await receive(version.count + 32)
        guard hello.count == version.count + 32, hello.starts(with: version) else {
            throw PairingError.invalidFrame
        }
        let peerShare = Data(hello.suffix(32))
        guard peerShare != share else { throw PairingError.authentication }
        let peer = try P256.KeyAgreement.PublicKey(compressedRepresentation: Data([2]) + peerShare)
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: peer)
        // Bind both shares in role order. Confirmation, payload and receipt keys are
        // independent. A peer gets one all-or-nothing check of the entire passcode.
        let transcript = version + (role == .sender ? share + peerShare : peerShare + share)
        func key(for purpose: String) -> SymmetricKey {
            shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript,
                sharedInfo: Data(purpose.utf8), outputByteCount: 32)
        }
        let confirmationKey = key(for: "confirmation")
        let proof = HMAC<SHA256>.authenticationCode(for: Data([role.rawValue]), using: confirmationKey)
        try await send(Data(proof))
        let peerProof = try await receive(32)
        guard HMAC<SHA256>.isValidAuthenticationCode(
            peerProof, authenticating: Data([role.peer.rawValue]), using: confirmationKey
        ) else { throw PairingError.authentication }
        return Channel(payloadKey: key(for: "payload"), receiptKey: key(for: "receipt"))
    }
}

struct SessionPlatformNames {
    private let runtime: [String: String]
    private let installed: [String: SandboxPluginMetadata]

    init(platforms: [LiveParseJSPlatform] = LiveParseJSPlatformManager.availablePlatforms,
         installed: [String: SandboxPluginMetadata] = SandboxPluginCatalog.installedPluginMap()) {
        self.installed = installed
        runtime = platforms.reduce(into: [:]) { names, platform in
            names[platform.pluginId] = platform.platformName ?? ""
        }
    }

    func displayName(for pluginID: String) -> String {
        for candidate in [runtime[pluginID], installed[pluginID]?.displayName] {
            if let name = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty, name != pluginID {
                return name
            }
        }
        return runtime[pluginID] == nil && installed[pluginID] == nil ? "未安装插件" : "未命名插件"
    }
}
