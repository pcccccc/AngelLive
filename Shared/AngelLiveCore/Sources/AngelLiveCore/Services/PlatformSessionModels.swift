import Foundation

public enum PlatformSessionState: String, Codable, Sendable {
    case anonymous
    case authenticated
    case expired
    case invalid
}

public enum PlatformSessionSource: String, Codable, Sendable {
    case local
    case iCloud
    case bonjour
    case manual
    case legacy
}

public enum PlatformSessionValidationResult: Sendable {
    case valid
    case invalid(reason: String)
    case expired
    case networkError(String)
}

public enum ConditionalSessionLoginResult: Sendable {
    case completed(PlatformSessionValidationResult)
    case stale
}

/// 插件侧 `validateCredential` / `getCredentialStatus` 的标准返回结构。
public struct CredentialStatus: Codable, Sendable {
    public let state: String
    public let expireAt: Double?
    public let userId: String?
    public let userName: String?
    public let message: String?
    public let clientId: String?
    public let credentialKind: String?
    public let authorizationType: String?
    public let tokenType: String?

    public init(
        state: String,
        expireAt: Double? = nil,
        userId: String? = nil,
        userName: String? = nil,
        message: String? = nil,
        clientId: String? = nil,
        credentialKind: String? = nil,
        authorizationType: String? = nil,
        tokenType: String? = nil
    ) {
        self.state = state
        self.expireAt = expireAt
        self.userId = userId
        self.userName = userName
        self.message = message
        self.clientId = clientId
        self.credentialKind = credentialKind
        self.authorizationType = authorizationType
        self.tokenType = tokenType
    }
}

public struct PlatformSession: Codable, Sendable {
    public let pluginId: String
    /// 关联的 liveType（rawValue），便于 UI 层查 manifest/icon。
    public var liveType: String?
    public var cookie: String?
    public var csrf: String?
    public var refreshToken: String?
    public var uid: String?
    public var expireAt: Date?
    public var source: PlatformSessionSource
    public var state: PlatformSessionState
    public var updatedAt: Date

    public init(
        pluginId: String,
        liveType: String? = nil,
        cookie: String?,
        csrf: String? = nil,
        refreshToken: String? = nil,
        uid: String? = nil,
        expireAt: Date? = nil,
        source: PlatformSessionSource = .local,
        state: PlatformSessionState = .anonymous,
        updatedAt: Date = Date()
    ) {
        self.pluginId = pluginId
        self.liveType = liveType
        self.cookie = cookie
        self.csrf = csrf
        self.refreshToken = refreshToken
        self.uid = uid
        self.expireAt = expireAt
        self.source = source
        self.state = state
        self.updatedAt = updatedAt
    }
}

public struct PlatformSessionData: Sendable {
    public var cookie: String?
    public var csrf: String?
    public var refreshToken: String?
    public var uid: String?
    public var expireAt: Date?
    public var source: PlatformSessionSource
    public var state: PlatformSessionState
    public var liveType: String?

    public init(
        cookie: String?,
        csrf: String? = nil,
        refreshToken: String? = nil,
        uid: String? = nil,
        expireAt: Date? = nil,
        source: PlatformSessionSource,
        state: PlatformSessionState,
        liveType: String? = nil
    ) {
        self.cookie = cookie
        self.csrf = csrf
        self.refreshToken = refreshToken
        self.uid = uid
        self.expireAt = expireAt
        self.source = source
        self.state = state
        self.liveType = liveType
    }
}

public extension ManifestLoginFlow {
    static func matchesWebDomain(_ domain: String, allowedDomains: [String]) -> Bool {
        func normalized(_ raw: String) -> Substring {
            raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().drop(while: { $0 == "." })
        }

        let host = normalized(domain)
        guard !host.isEmpty else { return false }
        return allowedDomains.contains {
            let allowed = normalized($0)
            return !allowed.isEmpty && (host == allowed || host.hasSuffix(".\(allowed)"))
        }
    }
}
