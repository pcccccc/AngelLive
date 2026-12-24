import Foundation

public struct LiveParsePluginManifest: Codable, Equatable, Sendable {
    public let pluginId: String
    public let version: String
    public let apiVersion: Int
    public let displayName: String?
    /// 面向用户的平台简介，用于平台页等静态展示。
    public let platformDescription: String?
    /// 面向用户的简短更新日志，按条目展示。
    public let changelog: [String]?
    public let liveTypes: [String]
    public let entry: String
    public let minHostVersion: String?
    /// 插件入口脚本执行前需要预加载的脚本文件名列表（相对于插件根目录或 bundle 资源目录）
    public let preloadScripts: [String]?
    /// 凭证能力声明（可选）
    public let auth: ManifestAuth?
    /// 登录流程声明（可选）。未声明的插件不会出现在宿主的平台登录列表中。
    public let loginFlow: ManifestLoginFlow?
    /// 登录挑战能力声明（可选）。只有显式声明时宿主才展示扫码登录入口。
    public let loginChallenge: ManifestLoginChallenge?
    /// 分享链接候选匹配规则（可选）。宿主只用它筛选候选平台，最终解析仍由插件完成。
    public let shareResolve: ManifestShareResolve?
    /// 原生流能力声明（可选）。插件声明后才允许调用 Host.stream / Host.nativeStream。
    public let nativeStream: ManifestNativeStream?
    /// 宿主运行时行为声明（可选）。用于把收藏、状态轮询等宿主策略从平台枚举分支迁到资源声明。
    public let hostBehavior: ManifestHostBehavior?
    /// 旧版本凭证/session 迁移声明（可选）。宿主只按声明迁移，不内置平台映射。
    public let sessionMigration: ManifestSessionMigration?

    public init(
        pluginId: String,
        version: String,
        apiVersion: Int,
        displayName: String? = nil,
        platformDescription: String? = nil,
        changelog: [String]? = nil,
        liveTypes: [String],
        entry: String,
        minHostVersion: String? = nil,
        preloadScripts: [String]? = nil,
        auth: ManifestAuth? = nil,
        loginFlow: ManifestLoginFlow? = nil,
        loginChallenge: ManifestLoginChallenge? = nil,
        shareResolve: ManifestShareResolve? = nil,
        nativeStream: ManifestNativeStream? = nil,
        hostBehavior: ManifestHostBehavior? = nil,
        sessionMigration: ManifestSessionMigration? = nil
    ) {
        self.pluginId = pluginId
        self.version = version
        self.apiVersion = apiVersion
        self.displayName = displayName
        self.platformDescription = platformDescription
        self.changelog = changelog
        self.liveTypes = liveTypes
        self.entry = entry
        self.minHostVersion = minHostVersion
        self.preloadScripts = preloadScripts
        self.auth = auth
        self.loginFlow = loginFlow
        self.loginChallenge = loginChallenge
        self.shareResolve = shareResolve
        self.nativeStream = nativeStream
        self.hostBehavior = hostBehavior
        self.sessionMigration = sessionMigration
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pluginId = try container.decode(String.self, forKey: .pluginId)
        version = try container.decode(String.self, forKey: .version)
        try LiveParsePluginStorage.validatePathComponent(pluginId)
        try LiveParsePluginStorage.validatePathComponent(version)
        apiVersion = try container.decode(Int.self, forKey: .apiVersion)
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName)
        platformDescription = try container.decodeIfPresent(String.self, forKey: .platformDescription)
        changelog = try container.decodeIfPresent([String].self, forKey: .changelog)
        liveTypes = try container.decode([String].self, forKey: .liveTypes)
        entry = try container.decode(String.self, forKey: .entry)
        minHostVersion = try container.decodeIfPresent(String.self, forKey: .minHostVersion)
        preloadScripts = try container.decodeIfPresent([String].self, forKey: .preloadScripts)
        auth = try container.decodeIfPresent(ManifestAuth.self, forKey: .auth)
        loginFlow = try container.decodeIfPresent(ManifestLoginFlow.self, forKey: .loginFlow)
        loginChallenge = try container.decodeIfPresent(ManifestLoginChallenge.self, forKey: .loginChallenge)
        shareResolve = try container.decodeIfPresent(ManifestShareResolve.self, forKey: .shareResolve)
        nativeStream = try container.decodeIfPresent(ManifestNativeStream.self, forKey: .nativeStream)
        hostBehavior = try container.decodeIfPresent(ManifestHostBehavior.self, forKey: .hostBehavior)
        sessionMigration = try container.decodeIfPresent(ManifestSessionMigration.self, forKey: .sessionMigration)
        guard !claimsDirectStreamIdentity else {
            throw LiveParsePluginError.invalidManifest("The direct stream platform is reserved by the host.")
        }
    }

    // Validate at decode time so a spoofed manifest cannot count as an installed
    // plugin, claim a secondary live type, or redirect a legacy site ID.
    var claimsDirectStreamIdentity: Bool {
        func reserved(_ value: String) -> Bool {
            DirectStreamPlatformIdentity.isDirectStream(value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
        return reserved(pluginId) || liveTypes.contains(where: reserved)
            || sessionMigration?.legacyPluginIds?.contains(where: reserved) == true
    }
}

/// 当前宿主实现的登录挑战协议版本。该版本独立于各端的营销版本。
public enum PlatformLoginChallengeProtocol {
    /// v2 adds an optional host-collected verification step (currently SMS code).
    public static let currentVersion = 2
}

/// 登录挑战类型。未知值会被保留，但不会被宿主当作受支持能力。
public enum ManifestLoginChallengeKind: Codable, Equatable, Hashable, Sendable {
    case qrcode
    case unsupported(String)

    public init(from decoder: Decoder) throws {
        let rawValue = try decoder.singleValueContainer().decode(String.self)
        if rawValue.lowercased() == "qrcode" {
            self = .qrcode
        } else {
            self = .unsupported(rawValue)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .qrcode:
            try container.encode("qrcode")
        case .unsupported(let rawValue):
            try container.encode(rawValue)
        }
    }
}

/// Optional host-side preparation performed before a login challenge is created.
public enum ManifestLoginChallengeBootstrapKind: Codable, Equatable, Hashable, Sendable {
    case webview
    case unsupported(String)

    public init(from decoder: Decoder) throws {
        let rawValue = try decoder.singleValueContainer().decode(String.self)
        self = rawValue.lowercased() == "webview" ? .webview : .unsupported(rawValue)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .webview:
            try container.encode("webview")
        case .unsupported(let rawValue):
            try container.encode(rawValue)
        }
    }
}

/// Manifest-only configuration for an isolated, noninteractive WebView bootstrap.
/// The host treats cookie names and domains as opaque protocol data.
public struct ManifestLoginChallengeBootstrap: Codable, Equatable, Hashable, Sendable {
    public static let defaultTimeoutMs = 8_000
    public static let maximumTimeoutMs = 15_000
    public static let defaultMaxNavigations = 3
    public static let maximumNavigations = 20

    public let kind: ManifestLoginChallengeBootstrapKind
    public let url: String
    public let userAgent: String
    public let cookieDomains: [String]
    public let readyCookies: [String]
    public let reportCookies: [String]?
    public let timeoutMs: Int
    public let maxNavigations: Int

    public init(
        kind: ManifestLoginChallengeBootstrapKind,
        url: String,
        userAgent: String,
        cookieDomains: [String],
        readyCookies: [String],
        reportCookies: [String]? = nil,
        timeoutMs: Int = Self.defaultTimeoutMs,
        maxNavigations: Int = Self.defaultMaxNavigations
    ) {
        self.kind = kind
        self.url = String(url.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2_048))
        self.userAgent = String(userAgent.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2_048))
        self.cookieDomains = Self.normalizedValues(cookieDomains, maximumCount: 32, maximumLength: 253) {
            $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        }.filter(Self.isValidDomainSyntax)
        self.readyCookies = Self.normalizedValues(readyCookies, maximumCount: 64, maximumLength: 256)
        self.reportCookies = reportCookies.map {
            Self.normalizedValues($0, maximumCount: 64, maximumLength: 256)
        }
        self.timeoutMs = min(max(timeoutMs, 1), Self.maximumTimeoutMs)
        self.maxNavigations = min(max(maxNavigations, 2), Self.maximumNavigations)
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case url
        case userAgent
        case cookieDomains
        case readyCookies
        case reportCookies
        case timeoutMs
        case maxNavigations
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            kind: try container.decode(ManifestLoginChallengeBootstrapKind.self, forKey: .kind),
            url: try container.decode(String.self, forKey: .url),
            userAgent: try container.decode(String.self, forKey: .userAgent),
            cookieDomains: try container.decode([String].self, forKey: .cookieDomains),
            readyCookies: try container.decode([String].self, forKey: .readyCookies),
            reportCookies: try container.decodeIfPresent([String].self, forKey: .reportCookies),
            timeoutMs: try container.decodeIfPresent(Int.self, forKey: .timeoutMs) ?? Self.defaultTimeoutMs,
            maxNavigations: try container.decodeIfPresent(Int.self, forKey: .maxNavigations) ?? Self.defaultMaxNavigations
        )
    }

    /// Invalid or unknown declarations are ignored without disabling the login entry.
    var runnableURL: URL? {
        guard kind == .webview,
              !userAgent.isEmpty,
              !cookieDomains.isEmpty,
              let url = URL(string: url),
              url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false,
              url.user == nil,
              url.password == nil else {
            return nil
        }
        return url
    }

    var reportedCookieNames: [String] {
        reportCookies ?? readyCookies
    }

    private static func normalizedValues(
        _ values: [String],
        maximumCount: Int,
        maximumLength: Int,
        transform: (String) -> String = { $0 }
    ) -> [String] {
        var seen: Set<String> = []
        return values.prefix(maximumCount).compactMap { rawValue in
            let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = transform(String(trimmed.prefix(maximumLength)))
            guard !value.isEmpty, seen.insert(value).inserted else { return nil }
            return value
        }
    }

    private static func isValidDomainSyntax(_ domain: String) -> Bool {
        ManifestDomainSyntax.isValid(domain)
    }
}

enum ManifestDomainSyntax {
    static func normalizedHost(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !value.isEmpty, value.utf8.count <= 253, isValid(value) else { return nil }
        return value
    }

    static func normalizedSuffix(_ raw: String) -> String? {
        guard let value = normalizedHost(raw) else { return nil }
        let labels = value.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return nil }
        return value
    }

    static func isValid(_ domain: String) -> Bool {
        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty else { return false }

        return labels.allSatisfy { label in
            guard !label.isEmpty,
                  label.utf8.count <= 63,
                  label.first != "-",
                  label.last != "-" else {
                return false
            }
            return label.utf8.allSatisfy { byte in
                (byte >= 48 && byte <= 57)
                    || (byte >= 97 && byte <= 122)
                    || byte == 45
            }
        }
    }
}

/// 插件实现登录挑战时使用的函数名。
public struct ManifestLoginChallengeFunctions: Codable, Equatable, Hashable, Sendable {
    public static let defaultCreate = "createLoginChallenge"
    public static let defaultPoll = "pollLoginChallenge"
    public static let defaultCancel = "cancelLoginChallenge"
    public static let defaultSubmitVerification = "submitLoginChallengeVerification"
    public static let defaultResendVerification = "resendLoginChallengeVerification"
    public static let defaultPush = "onLoginChallengePush"

    public let create: String
    public let poll: String
    public let cancel: String
    public let submitVerification: String
    public let resendVerification: String
    public let push: String

    public var usesReservedCredentialFunction: Bool {
        [create, poll, cancel, submitVerification, resendVerification, push].contains { function in
            Self.reservedCredentialFunctions.contains(function.lowercased())
        }
    }

    public init(
        create: String = Self.defaultCreate,
        poll: String = Self.defaultPoll,
        cancel: String = Self.defaultCancel,
        submitVerification: String = Self.defaultSubmitVerification,
        resendVerification: String = Self.defaultResendVerification,
        push: String = Self.defaultPush
    ) {
        self.create = Self.normalized(create, fallback: Self.defaultCreate)
        self.poll = Self.normalized(poll, fallback: Self.defaultPoll)
        self.cancel = Self.normalized(cancel, fallback: Self.defaultCancel)
        self.submitVerification = Self.normalized(
            submitVerification,
            fallback: Self.defaultSubmitVerification
        )
        self.resendVerification = Self.normalized(
            resendVerification,
            fallback: Self.defaultResendVerification
        )
        self.push = Self.normalized(push, fallback: Self.defaultPush)
    }

    private enum CodingKeys: String, CodingKey {
        case create
        case poll
        case cancel
        case submitVerification
        case resendVerification
        case push
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            create: try container.decodeIfPresent(String.self, forKey: .create) ?? Self.defaultCreate,
            poll: try container.decodeIfPresent(String.self, forKey: .poll) ?? Self.defaultPoll,
            cancel: try container.decodeIfPresent(String.self, forKey: .cancel) ?? Self.defaultCancel,
            submitVerification: try container.decodeIfPresent(String.self, forKey: .submitVerification) ?? Self.defaultSubmitVerification,
            resendVerification: try container.decodeIfPresent(String.self, forKey: .resendVerification) ?? Self.defaultResendVerification,
            push: try container.decodeIfPresent(String.self, forKey: .push) ?? Self.defaultPush
        )
    }

    private static func normalized(_ value: String, fallback: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : String(trimmed.prefix(256))
    }

    private static let reservedCredentialFunctions: Set<String> = [
        "setcookie", "clearcookie", "setcredential", "clearcredential"
    ]
}

/// 插件显式声明的登录挑战能力。
public struct ManifestLoginChallenge: Codable, Equatable, Hashable, Sendable {
    public static let defaultPollIntervalMs = 2_000
    public static let defaultTimeoutSeconds = 180
    public static let defaultMaxRefreshes = 3

    public let kind: ManifestLoginChallengeKind
    public let minLoginChallengeProtocol: Int
    public let functions: ManifestLoginChallengeFunctions
    public let pollIntervalMs: Int
    public let timeoutSeconds: Int
    public let maxRefreshes: Int
    public let hint: String?
    public let bootstrap: ManifestLoginChallengeBootstrap?
    /// Manifest 原始平台标识。未知值会被忽略，不影响整个 manifest 解码。
    public let preferOn: [String]

    public init(
        kind: ManifestLoginChallengeKind,
        minLoginChallengeProtocol: Int = 1,
        functions: ManifestLoginChallengeFunctions = .init(),
        pollIntervalMs: Int = Self.defaultPollIntervalMs,
        timeoutSeconds: Int = Self.defaultTimeoutSeconds,
        maxRefreshes: Int = Self.defaultMaxRefreshes,
        hint: String? = nil,
        bootstrap: ManifestLoginChallengeBootstrap? = nil,
        preferOn: [String] = []
    ) {
        self.kind = kind
        self.minLoginChallengeProtocol = min(max(minLoginChallengeProtocol, 1), 1_000_000)
        self.functions = functions
        self.pollIntervalMs = min(max(pollIntervalMs, 1_000), 60_000)
        self.timeoutSeconds = min(max(timeoutSeconds, 30), 600)
        self.maxRefreshes = min(max(maxRefreshes, 0), 10)
        self.hint = hint.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500)) }.flatMap(\.nilIfEmpty)
        self.bootstrap = bootstrap
        self.preferOn = preferOn.prefix(16).compactMap {
            String($0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().prefix(32)).nilIfEmpty
        }
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case minLoginChallengeProtocol
        case functions
        case pollIntervalMs
        case timeoutSeconds
        case maxRefreshes
        case hint
        case bootstrap
        case preferOn
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            kind: try container.decode(ManifestLoginChallengeKind.self, forKey: .kind),
            minLoginChallengeProtocol: try container.decodeIfPresent(Int.self, forKey: .minLoginChallengeProtocol) ?? 1,
            functions: try container.decodeIfPresent(ManifestLoginChallengeFunctions.self, forKey: .functions) ?? .init(),
            pollIntervalMs: try container.decodeIfPresent(Int.self, forKey: .pollIntervalMs) ?? Self.defaultPollIntervalMs,
            timeoutSeconds: try container.decodeIfPresent(Int.self, forKey: .timeoutSeconds) ?? Self.defaultTimeoutSeconds,
            maxRefreshes: try container.decodeIfPresent(Int.self, forKey: .maxRefreshes) ?? Self.defaultMaxRefreshes,
            hint: try container.decodeIfPresent(String.self, forKey: .hint),
            bootstrap: try container.decodeIfPresent(ManifestLoginChallengeBootstrap.self, forKey: .bootstrap),
            preferOn: try container.decodeIfPresent([String].self, forKey: .preferOn) ?? []
        )
    }

    public var isSupportedByCurrentHost: Bool {
        kind == .qrcode
            && minLoginChallengeProtocol <= PlatformLoginChallengeProtocol.currentVersion
            && !functions.usesReservedCredentialFunction
    }

    public func prefers(_ platform: LoginChallengeHostPlatform) -> Bool {
        preferOn.contains(platform.rawValue)
    }
}

/// 宿主传给插件的运行平台标识。
public enum LoginChallengeHostPlatform: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case iOS = "ios"
    case macOS = "macos"
    case tvOS = "tvos"
}

public struct ManifestNativeStream: Codable, Equatable, Hashable, Sendable {
    /// 未显式传 provider 时使用的原生能力 ID。
    public let defaultProviderId: String?
    /// 允许调用的原生能力 ID 列表。为空时仅允许 defaultProviderId。
    public let allowedProviderIds: [String]?

    public init(defaultProviderId: String? = nil, allowedProviderIds: [String]? = nil) {
        self.defaultProviderId = defaultProviderId
        self.allowedProviderIds = allowedProviderIds
    }
}

public enum HostContentOrientation: String, Sendable, Equatable {
    case landscape
    case portrait
}

public enum ManifestImageDecryptAlgorithm: Codable, Equatable, Hashable, Sendable {
    case aes128CBC
    case aes256CBC
    case xorPrefix
    case unsupported(String)

    public init(from decoder: Decoder) throws {
        let rawValue = try decoder.singleValueContainer().decode(String.self)
        switch rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "aes-128-cbc":
            self = .aes128CBC
        case "aes-256-cbc":
            self = .aes256CBC
        case "xor-prefix":
            self = .xorPrefix
        default:
            self = .unsupported(rawValue)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .aes128CBC:
            try container.encode("aes-128-cbc")
        case .aes256CBC:
            try container.encode("aes-256-cbc")
        case .xorPrefix:
            try container.encode("xor-prefix")
        case .unsupported(let rawValue):
            try container.encode(rawValue)
        }
    }
}

public enum ManifestImageKeyEncoding: Codable, Equatable, Hashable, Sendable {
    case utf8
    case hex
    case base64
    case unsupported(String)

    public init(from decoder: Decoder) throws {
        let rawValue = try decoder.singleValueContainer().decode(String.self)
        switch rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "utf8":
            self = .utf8
        case "hex":
            self = .hex
        case "base64":
            self = .base64
        default:
            self = .unsupported(rawValue)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .utf8:
            try container.encode("utf8")
        case .hex:
            try container.encode("hex")
        case .base64:
            try container.encode("base64")
        case .unsupported(let rawValue):
            try container.encode(rawValue)
        }
    }
}

public enum ManifestImageCipherPadding: Codable, Equatable, Hashable, Sendable {
    case none
    case pkcs7
    case unsupported(String)

    public init(from decoder: Decoder) throws {
        let rawValue = try decoder.singleValueContainer().decode(String.self)
        switch rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "none":
            self = .none
        case "pkcs7":
            self = .pkcs7
        default:
            self = .unsupported(rawValue)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .none:
            try container.encode("none")
        case .pkcs7:
            try container.encode("pkcs7")
        case .unsupported(let rawValue):
            try container.encode(rawValue)
        }
    }
}

public struct ManifestImageDecrypt: Codable, Equatable, Hashable, Sendable {
    public static let defaultXORPrefixLength = 100
    public static let maximumXORPrefixLength = 65_536

    public let algorithm: ManifestImageDecryptAlgorithm
    public let keyEncoding: ManifestImageKeyEncoding
    public let key: String
    public let iv: String?
    public let padding: ManifestImageCipherPadding
    /// Omitted means `defaultXORPrefixLength` (100). Explicit values `<= 0` invalidate the rule.
    public let prefixLength: Int?
    public let passthroughPlainImage: Bool
    /// Only skips a leading 16-byte OpenSSL `"Salted__"` prefix before decrypting with the static key/iv.
    /// Does not perform EVP_BytesToKey or PBKDF2 key derivation.
    public let stripOpenSSLSaltHeader: Bool

    public init(
        algorithm: ManifestImageDecryptAlgorithm,
        keyEncoding: ManifestImageKeyEncoding = .utf8,
        key: String,
        iv: String? = nil,
        padding: ManifestImageCipherPadding = .none,
        prefixLength: Int? = nil,
        passthroughPlainImage: Bool = true,
        stripOpenSSLSaltHeader: Bool = false
    ) {
        self.algorithm = algorithm
        self.keyEncoding = keyEncoding
        self.key = key
        self.iv = iv
        self.padding = padding
        self.prefixLength = prefixLength
        self.passthroughPlainImage = passthroughPlainImage
        self.stripOpenSSLSaltHeader = stripOpenSSLSaltHeader
    }

    private enum CodingKeys: String, CodingKey {
        case algorithm
        case keyEncoding
        case key
        case iv
        case padding
        case prefixLength
        case passthroughPlainImage
        case stripOpenSSLSaltHeader
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            algorithm: try container.decode(ManifestImageDecryptAlgorithm.self, forKey: .algorithm),
            keyEncoding: try container.decodeIfPresent(ManifestImageKeyEncoding.self, forKey: .keyEncoding) ?? .utf8,
            key: try container.decode(String.self, forKey: .key),
            iv: try container.decodeIfPresent(String.self, forKey: .iv),
            padding: try container.decodeIfPresent(ManifestImageCipherPadding.self, forKey: .padding) ?? .none,
            prefixLength: try container.decodeIfPresent(Int.self, forKey: .prefixLength),
            passthroughPlainImage: try container.decodeIfPresent(Bool.self, forKey: .passthroughPlainImage) ?? true,
            stripOpenSSLSaltHeader: try container.decodeIfPresent(Bool.self, forKey: .stripOpenSSLSaltHeader) ?? false
        )
    }
}

public struct ManifestImageLoadingRule: Codable, Equatable, Hashable, Sendable {
    public static let maximumHostsPerRule = 32
    public static let maximumPathPrefixesPerRule = 32
    public static let maximumHeadersPerRule = 16

    public let hosts: [String]
    public let hostSuffixes: [String]
    public let pathPrefixes: [String]?
    public let headers: [String: String]?
    public let decrypt: ManifestImageDecrypt?

    public init(
        hosts: [String] = [],
        hostSuffixes: [String] = [],
        pathPrefixes: [String]? = nil,
        headers: [String: String]? = nil,
        decrypt: ManifestImageDecrypt? = nil
    ) {
        self.hosts = Self.normalizedHosts(hosts, suffixOnly: false)
        self.hostSuffixes = Self.normalizedHosts(hostSuffixes, suffixOnly: true)
        if let pathPrefixes {
            var seen: Set<String> = []
            let normalized = pathPrefixes.prefix(Self.maximumPathPrefixesPerRule).compactMap { raw -> String? in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return nil }
                return String(trimmed.prefix(512))
            }
            self.pathPrefixes = normalized.isEmpty ? nil : normalized
        } else {
            self.pathPrefixes = nil
        }
        if let headers {
            let sanitized = PluginImageHeaderSanitizer.sanitize(headers, limit: Self.maximumHeadersPerRule)
            self.headers = sanitized.isEmpty ? nil : sanitized
        } else {
            self.headers = nil
        }
        self.decrypt = decrypt
    }

    private enum CodingKeys: String, CodingKey {
        case hosts
        case hostSuffixes
        case pathPrefixes
        case headers
        case decrypt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            hosts: try container.decodeIfPresent([String].self, forKey: .hosts) ?? [],
            hostSuffixes: try container.decodeIfPresent([String].self, forKey: .hostSuffixes) ?? [],
            pathPrefixes: try container.decodeIfPresent([String].self, forKey: .pathPrefixes),
            headers: try container.decodeIfPresent([String: String].self, forKey: .headers),
            decrypt: try container.decodeIfPresent(ManifestImageDecrypt.self, forKey: .decrypt)
        )
    }

    private static func normalizedHosts(_ values: [String], suffixOnly: Bool) -> [String] {
        var seen: Set<String> = []
        return values.prefix(Self.maximumHostsPerRule).compactMap { raw in
            let normalized = suffixOnly
                ? ManifestDomainSyntax.normalizedSuffix(raw)
                : ManifestDomainSyntax.normalizedHost(raw)
            guard let normalized, seen.insert(normalized).inserted else { return nil }
            return normalized
        }
    }
}

public struct ManifestImageLoading: Codable, Equatable, Hashable, Sendable {
    public static let supportedVersion = 1
    public static let maximumRules = 16

    public let version: Int
    public let rules: [ManifestImageLoadingRule]

    public var isSupportedByCurrentHost: Bool {
        version == Self.supportedVersion
    }

    public init(version: Int = Self.supportedVersion, rules: [ManifestImageLoadingRule] = []) {
        self.version = version
        self.rules = Array(rules.prefix(Self.maximumRules))
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case rules
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedVersion = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.supportedVersion
        // Unknown future versions are ignored gracefully without failing manifest decoding.
        if decodedVersion > Self.supportedVersion {
            self.init(version: decodedVersion, rules: [])
            return
        }
        let decodedRules = try container.decodeIfPresent([ManifestImageLoadingRule].self, forKey: .rules) ?? []
        self.init(version: decodedVersion, rules: decodedRules)
    }
}

public struct ManifestHostBehavior: Codable, Equatable, Hashable, Sendable {
    /// 收藏记录的主匹配键。默认 roomId；当房间号会变动时可声明为 userId。
    public let favoriteIdentityKey: String?
    /// 收藏刷新成功后是否保留原收藏元信息，仅合并最新状态。
    public let preserveFavoriteRoomInfoOnRefresh: Bool?
    /// 收藏刷新失败时回填的直播状态 rawValue。默认 unknown。
    public let liveStateFailureFallback: String?
    /// 是否允许宿主定时轮询下播状态。默认跟随 liveState 能力。
    public let supportsLiveEndPolling: Bool?
    /// 允许进入播放页的直播状态 rawValue。默认仅 live。
    public let playableLiveStates: [String]?
    /// 外部打开直播间的 URL 模板，支持 {roomId}/{userId} 占位符。
    public let externalRoomURLTemplate: String?
    /// 展示用主题色，格式如 #RRGGBB 或 #AARRGGBB。
    public let themeColor: String?
    /// 内容类型。已知点播类型由宿主选择对应的播放路径。
    public let contentKind: String?
    /// 分集来源；qualityList 表示单线路的 qualitys 数组承载分集。
    public let episodeSelection: String?
    public let vodSchema: Int?
    public let orientation: String?
    /// 声明式远程图片请求头与字节解密规则（可选，v1）。
    public let imageLoading: ManifestImageLoading?

    public var declaredOrientation: HostContentOrientation? {
        orientation.flatMap {
            HostContentOrientation(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    var selectsShortDramaEpisodes: Bool {
        contentKind == "shortDrama" && episodeSelection == "qualityList"
    }

    public init(
        favoriteIdentityKey: String? = nil,
        preserveFavoriteRoomInfoOnRefresh: Bool? = nil,
        liveStateFailureFallback: String? = nil,
        supportsLiveEndPolling: Bool? = nil,
        playableLiveStates: [String]? = nil,
        externalRoomURLTemplate: String? = nil,
        themeColor: String? = nil,
        contentKind: String? = nil,
        episodeSelection: String? = nil,
        vodSchema: Int? = nil,
        orientation: String? = nil,
        imageLoading: ManifestImageLoading? = nil
    ) {
        self.favoriteIdentityKey = favoriteIdentityKey
        self.preserveFavoriteRoomInfoOnRefresh = preserveFavoriteRoomInfoOnRefresh
        self.liveStateFailureFallback = liveStateFailureFallback
        self.supportsLiveEndPolling = supportsLiveEndPolling
        self.playableLiveStates = playableLiveStates
        self.externalRoomURLTemplate = externalRoomURLTemplate
        self.themeColor = themeColor
        self.contentKind = contentKind
        self.episodeSelection = episodeSelection
        self.vodSchema = vodSchema
        self.orientation = orientation
        self.imageLoading = imageLoading
    }
}

public struct ManifestSessionMigration: Codable, Equatable, Hashable, Sendable {
    /// 旧 session/keychain 使用过的 pluginId/rawValue，迁移到当前 pluginId。
    public let legacyPluginIds: [String]?
    /// 旧 UserDefaults Cookie 键名列表，按顺序取第一个非空值。
    public let userDefaultsCookieKeys: [String]?
    /// 旧 UserDefaults UID 键名列表，按顺序取第一个非空值。
    public let userDefaultsUIDKeys: [String]?
    /// 迁移完成后需要清理的旧 UserDefaults 键名。
    public let cleanupUserDefaultsKeys: [String]?
    /// 旧 CloudKit recordName 列表，迁移到通用 recordName。
    public let legacyCloudRecordNames: [String]?
    /// 用于粗略判断旧 Cookie 是否已认证的关键片段。
    public let authCookieMarkers: [String]?
    /// 旧同步开关键名列表。
    public let legacyICloudSyncEnabledKeys: [String]?
    /// 旧同步时间键名列表。
    public let legacyICloudSyncTimeKeys: [String]?
    /// 无登录态时仍需附带的默认 Cookie。
    public let defaultCookie: String?

    public init(
        legacyPluginIds: [String]? = nil,
        userDefaultsCookieKeys: [String]? = nil,
        userDefaultsUIDKeys: [String]? = nil,
        cleanupUserDefaultsKeys: [String]? = nil,
        legacyCloudRecordNames: [String]? = nil,
        authCookieMarkers: [String]? = nil,
        legacyICloudSyncEnabledKeys: [String]? = nil,
        legacyICloudSyncTimeKeys: [String]? = nil,
        defaultCookie: String? = nil
    ) {
        self.legacyPluginIds = legacyPluginIds
        self.userDefaultsCookieKeys = userDefaultsCookieKeys
        self.userDefaultsUIDKeys = userDefaultsUIDKeys
        self.cleanupUserDefaultsKeys = cleanupUserDefaultsKeys
        self.legacyCloudRecordNames = legacyCloudRecordNames
        self.authCookieMarkers = authCookieMarkers
        self.legacyICloudSyncEnabledKeys = legacyICloudSyncEnabledKeys
        self.legacyICloudSyncTimeKeys = legacyICloudSyncTimeKeys
        self.defaultCookie = defaultCookie
    }
}

public struct ManifestShareResolve: Codable, Equatable, Hashable, Sendable {
    /// 可识别的 URL host，如 ["live.example.com", "short.example"]。
    public let hosts: [String]?
    /// 非 URL 文本兜底关键词，如 App scheme、口令前缀等。
    public let keywords: [String]?

    public init(hosts: [String]? = nil, keywords: [String]? = nil) {
        self.hosts = hosts
        self.keywords = keywords
    }
}

public struct ManifestAuth: Codable, Equatable, Sendable {
    public let required: Bool?
    public let credentialKinds: [String]?
    public let supportsStatusCheck: Bool?
    public let supportsValidation: Bool?

    /// Consent covers plugins that can receive credentials, including optional login.
    static func requiresLogin(_ auth: Self?, declaresLogin: Bool) -> Bool {
        declaresLogin || auth?.required == true || auth?.credentialKinds?.contains {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } == true
    }

    public init(
        required: Bool? = nil,
        credentialKinds: [String]? = nil,
        supportsStatusCheck: Bool? = nil,
        supportsValidation: Bool? = nil
    ) {
        self.required = required
        self.credentialKinds = credentialKinds
        self.supportsStatusCheck = supportsStatusCheck
        self.supportsValidation = supportsValidation
    }
}

public struct ManifestLoginFlow: Codable, Equatable, Sendable {
    /// 交互类型，默认 "webview"；tvOS 端仅使用通用字段做手动输入引导。
    public let kind: String?
    public let loginURL: String
    public let userAgent: String?
    public let cookieDomains: [String]
    /// 任一出现即视为登录成功。
    public let authSignalCookies: [String]
    /// 可选的 uid 源 Cookie 名称（按顺序尝试）。
    public let uidCookieNames: [String]?
    /// 成功后跳转 URL 包含该关键词。
    public let successURLKeyword: String?
    /// 成功后页面标题包含该关键词（辅助判定）。
    public let successTitleKeyword: String?
    /// 检测到成功后延迟多少秒抓取 Cookie（默认 0）。
    public let postRedirectDelay: Double?
    /// tvOS 手动输入时展示给用户的提示。
    public let requiredCookieHint: String?
    /// tvOS 手动输入帮助文本中出现的网站域名。
    public let websiteHost: String?

    public init(
        kind: String? = nil,
        loginURL: String,
        userAgent: String? = nil,
        cookieDomains: [String],
        authSignalCookies: [String],
        uidCookieNames: [String]? = nil,
        successURLKeyword: String? = nil,
        successTitleKeyword: String? = nil,
        postRedirectDelay: Double? = nil,
        requiredCookieHint: String? = nil,
        websiteHost: String? = nil
    ) {
        self.kind = kind
        self.loginURL = loginURL
        self.userAgent = userAgent
        self.cookieDomains = cookieDomains
        self.authSignalCookies = authSignalCookies
        self.uidCookieNames = uidCookieNames
        self.successURLKeyword = successURLKeyword
        self.successTitleKeyword = successTitleKeyword
        self.postRedirectDelay = postRedirectDelay
        self.requiredCookieHint = requiredCookieHint
        self.websiteHost = websiteHost
    }
}

extension LiveParsePluginManifest {
    /// Destinations eligible for native credential injection. The login URL
    /// host is included for compatibility, but plugins cannot nominate hosts at
    /// request time; changing this allowlist requires a manifest update.
    var hostManagedCredentialDomains: [String] {
        var domains = loginFlow?.cookieDomains ?? []
        if let loginURL = loginFlow?.loginURL,
           let host = URL(string: loginURL)?.host {
            domains.append(host)
        }
        return Set(domains.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        }.filter { !$0.isEmpty }).sorted()
    }

    static func load(from url: URL) throws -> LiveParsePluginManifest {
        let data = try Data(contentsOf: url)
        do {
            return try JSONDecoder().decode(LiveParsePluginManifest.self, from: data)
        } catch let error as LiveParsePluginError {
            throw error
        } catch {
            throw LiveParsePluginError.invalidManifest(error.localizedDescription)
        }
    }

    /// 该插件是否需要用户登录平台账号(用于安装前的凭证泄露风险确认)。
    public var requiresLogin: Bool {
        ManifestAuth.requiresLogin(auth, declaresLogin: loginFlow != nil || loginChallenge != nil)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
