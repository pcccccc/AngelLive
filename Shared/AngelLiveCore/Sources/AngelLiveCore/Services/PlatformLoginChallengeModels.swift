import Foundation

public struct LoginChallengePresentation: Equatable, Sendable {
    public let qrContent: String
    public let qrImageData: Data?
    public let hint: String
    public let expiresAt: Date?
    public let refreshCount: Int

    public init(
        qrContent: String,
        hint: String,
        expiresAt: Date?,
        refreshCount: Int,
        qrImageData: Data? = nil
    ) {
        self.qrContent = qrContent
        self.qrImageData = qrImageData
        self.hint = hint
        self.expiresAt = expiresAt
        self.refreshCount = refreshCount
    }
}

public struct LoginChallengeSuccess: Equatable, Sendable {
    public let userId: String?
    public let userName: String?

    public init(userId: String? = nil, userName: String? = nil) {
        self.userId = userId
        self.userName = userName
    }
}

public enum LoginChallengeBootstrapState: String, Codable, Equatable, Sendable {
    case ok
    case timeout
    case failed
    case skipped
}

/// Non-secret summary passed to `createLoginChallenge` after host-side preparation.
public struct LoginChallengeBootstrapResult: Codable, Equatable, Sendable {
    public let state: LoginChallengeBootstrapState
    public let cookieNames: [String]
    public let navigations: Int?
    public let elapsedMs: Int?

    public init(
        state: LoginChallengeBootstrapState,
        cookieNames: [String] = [],
        navigations: Int? = nil,
        elapsedMs: Int? = nil
    ) {
        self.state = state
        self.cookieNames = Array(Set(cookieNames)).sorted()
        self.navigations = navigations
        self.elapsedMs = elapsedMs
    }

    static var skipped: Self {
        Self(state: .skipped)
    }

    var pluginPayload: [String: Any] {
        var payload: [String: Any] = [
            "state": state.rawValue,
            "cookieNames": cookieNames
        ]
        if let navigations { payload["navigations"] = navigations }
        if let elapsedMs { payload["elapsedMs"] = elapsedMs }
        return payload
    }
}

public enum LoginChallengeVerificationKind: Codable, Equatable, Sendable {
    case smsCode
    case unsupported(String)

    public init(from decoder: Decoder) throws {
        let rawValue = try decoder.singleValueContainer().decode(String.self)
        self = rawValue.lowercased() == "sms_code" ? .smsCode : .unsupported(rawValue)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .smsCode:
            try container.encode("sms_code")
        case .unsupported(let rawValue):
            try container.encode(rawValue)
        }
    }
}

/// Non-secret display metadata for a host-collected login verification step.
public struct LoginChallengeVerificationPresentation: Equatable, Sendable {
    public let kind: LoginChallengeVerificationKind
    public let prompt: String
    public let maskedDestination: String?
    public let codeLength: Int
    public let canResend: Bool
    public let resendAvailableAt: Date?
    public let errorMessage: String?

    public init(
        kind: LoginChallengeVerificationKind,
        prompt: String,
        maskedDestination: String?,
        codeLength: Int,
        canResend: Bool,
        resendAvailableAt: Date?,
        errorMessage: String? = nil
    ) {
        self.kind = kind
        self.prompt = prompt
        self.maskedDestination = maskedDestination
        self.codeLength = codeLength
        self.canResend = canResend
        self.resendAvailableAt = resendAvailableAt
        self.errorMessage = errorMessage
    }

    func withError(_ errorMessage: String?) -> Self {
        Self(
            kind: kind,
            prompt: prompt,
            maskedDestination: maskedDestination,
            codeLength: codeLength,
            canResend: canResend,
            resendAvailableAt: resendAvailableAt,
            errorMessage: errorMessage
        )
    }
}

public struct LoginChallengeFailure: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case unsupported
        case timedOut
        case expired
        case invalidResponse
        case validation
        case plugin
    }

    public let kind: Kind
    public let message: String
    public let canRetry: Bool
    public let canFallbackToWebLogin: Bool

    public init(
        kind: Kind,
        message: String,
        canRetry: Bool,
        canFallbackToWebLogin: Bool
    ) {
        self.kind = kind
        self.message = message
        self.canRetry = canRetry
        self.canFallbackToWebLogin = canFallbackToWebLogin
    }
}

/// UI 订阅的单一登录挑战状态，避免多组布尔值形成互相矛盾的组合。
public enum PlatformLoginChallengeState: Equatable, Sendable {
    case idle
    case creating
    case presenting(LoginChallengePresentation)
    case scanned(LoginChallengePresentation)
    case awaitingVerification(LoginChallengeVerificationPresentation)
    case submittingVerification(LoginChallengeVerificationPresentation)
    case requestingVerificationCode(LoginChallengeVerificationPresentation)
    case validating
    case succeeded(LoginChallengeSuccess)
    case failed(LoginChallengeFailure)
}

public struct LoginChallengeCreateResponse: Codable, Equatable, Sendable {
    public let kind: ManifestLoginChallengeKind
    public let challengeId: String
    public let qrContent: String
    public let qrImage: String?
    public let pollIntervalMs: Int?
    public let initialPollDelayMs: Int?
    public let expiresAt: Double?
    public let hint: String?
    public let push: LoginChallengePushPlan?

    public init(
        kind: ManifestLoginChallengeKind,
        challengeId: String,
        qrContent: String,
        pollIntervalMs: Int? = nil,
        initialPollDelayMs: Int? = nil,
        expiresAt: Double? = nil,
        hint: String? = nil,
        qrImage: String? = nil,
        push: LoginChallengePushPlan? = nil
    ) {
        self.kind = kind
        self.challengeId = challengeId
        self.qrContent = qrContent
        self.qrImage = qrImage
        self.pollIntervalMs = pollIntervalMs.map { min(max($0, 1_000), 60_000) }
        self.initialPollDelayMs = initialPollDelayMs.map { min(max($0, 1_000), 60_000) }
        self.expiresAt = expiresAt
        self.hint = hint
        self.push = push
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case challengeId
        case qrContent
        case qrImage
        case pollIntervalMs
        case initialPollDelayMs
        case expiresAt
        case hint
        case push
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            kind: try container.decode(ManifestLoginChallengeKind.self, forKey: .kind),
            challengeId: try container.decode(String.self, forKey: .challengeId),
            qrContent: try container.decode(String.self, forKey: .qrContent),
            pollIntervalMs: try container.decodeIfPresent(Int.self, forKey: .pollIntervalMs),
            initialPollDelayMs: try container.decodeIfPresent(Int.self, forKey: .initialPollDelayMs),
            expiresAt: try container.decodeIfPresent(Double.self, forKey: .expiresAt),
            hint: try container.decodeIfPresent(String.self, forKey: .hint),
            qrImage: try container.decodeIfPresent(String.self, forKey: .qrImage),
            push: try container.decodeIfPresent(LoginChallengePushPlan.self, forKey: .push)
        )
    }
}

public enum LoginChallengePushKind: Codable, Equatable, Sendable {
    case websocket
    case unsupported(String)

    public init(from decoder: Decoder) throws {
        let rawValue = try decoder.singleValueContainer().decode(String.self)
        self = rawValue.lowercased() == "websocket" ? .websocket : .unsupported(rawValue)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .websocket:
            try container.encode("websocket")
        case .unsupported(let rawValue):
            try container.encode(rawValue)
        }
    }
}

public enum LoginChallengePushFrameType: String, Codable, Equatable, Sendable {
    case binary
    case text
}

/// Optional v2 extension for a host-managed login push connection.
public struct LoginChallengePushPlan: Codable, Equatable, Sendable {
    public let kind: LoginChallengePushKind
    public let url: String
    public let frameType: LoginChallengePushFrameType
    public let pingIntervalMs: Int?

    public init(
        kind: LoginChallengePushKind,
        url: String,
        frameType: LoginChallengePushFrameType,
        pingIntervalMs: Int? = nil
    ) {
        self.kind = kind
        self.url = url
        self.frameType = frameType
        self.pingIntervalMs = pingIntervalMs.map { min(max($0, 1_000), 60_000) }
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case url
        case frameType
        case pingIntervalMs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            kind: try container.decode(LoginChallengePushKind.self, forKey: .kind),
            url: try container.decode(String.self, forKey: .url),
            frameType: try container.decode(LoginChallengePushFrameType.self, forKey: .frameType),
            pingIntervalMs: try container.decodeIfPresent(Int.self, forKey: .pingIntervalMs)
        )
    }
}

enum LoginChallengePushEventKind: String, Sendable {
    case message
    case tick
}

struct LoginChallengePushFrame: Codable, Equatable, Sendable {
    let type: LoginChallengePushFrameType
    let text: String?
    let bytesBase64: String?

    init(type: LoginChallengePushFrameType, text: String? = nil, bytesBase64: String? = nil) {
        self.type = type
        self.text = text
        self.bytesBase64 = bytesBase64
    }

    init(text: String) {
        self.init(type: .text, text: text)
    }

    init(binary data: Data) {
        self.init(type: .binary, bytesBase64: data.base64EncodedString())
    }

    var isValid: Bool {
        switch type {
        case .binary:
            return text == nil && bytesBase64.flatMap { Data(base64Encoded: $0) } != nil
        case .text:
            return bytesBase64 == nil && text != nil
        }
    }
}

struct LoginChallengePushEvent: Sendable {
    let kind: LoginChallengePushEventKind
    let frame: LoginChallengePushFrame?
}

struct LoginChallengePushAction: Codable, Equatable, Sendable {
    let pollNow: Bool?
    let send: [LoginChallengePushFrame]?
    let close: Bool?
}

public enum LoginChallengePollState: String, Codable, Equatable, Sendable {
    case waiting
    case scanned
    case verificationRequired = "verification_required"
    case confirmed
    case expired
    case failed
}

public struct LoginChallengeVerificationDescriptor: Codable, Equatable, Sendable {
    public let kind: LoginChallengeVerificationKind
    public let verificationId: String
    public let prompt: String?
    public let maskedDestination: String?
    public let codeLength: Int?
    public let canResend: Bool?
    public let resendAfterMs: Int?

    public init(
        kind: LoginChallengeVerificationKind,
        verificationId: String,
        prompt: String? = nil,
        maskedDestination: String? = nil,
        codeLength: Int? = nil,
        canResend: Bool? = nil,
        resendAfterMs: Int? = nil
    ) {
        self.kind = kind
        self.verificationId = verificationId
        self.prompt = prompt
        self.maskedDestination = maskedDestination
        self.codeLength = codeLength
        self.canResend = canResend
        self.resendAfterMs = resendAfterMs
    }
}

public struct LoginChallengePollResponse: Codable, Equatable, Sendable {
    public let state: LoginChallengePollState
    public let rawStatus: Int?
    public let message: String?
    /// 兼容早期草案。nil 表示插件遵循“confirmed 即凭据就绪”的最终语义。
    public let credentialReady: Bool?
    public let uid: String?
    public let verification: LoginChallengeVerificationDescriptor?

    public init(
        state: LoginChallengePollState,
        rawStatus: Int? = nil,
        message: String? = nil,
        credentialReady: Bool? = nil,
        uid: String? = nil,
        verification: LoginChallengeVerificationDescriptor? = nil
    ) {
        self.state = state
        self.rawStatus = rawStatus
        self.message = message
        self.credentialReady = credentialReady
        self.uid = uid
        self.verification = verification
    }

    var hasContradictoryCredentialReadiness: Bool {
        guard let credentialReady else { return false }
        return credentialReady != (state == .confirmed)
    }
}

struct LoginChallengeVerificationRequest: Equatable, Sendable {
    let transactionId: String
    let challengeId: String
    let verificationId: String
    let code: String
}

struct LoginChallengeVerificationResendRequest: Equatable, Sendable {
    let transactionId: String
    let challengeId: String
    let verificationId: String
}

public enum LoginChallengeVerificationSubmitState: String, Codable, Equatable, Sendable {
    case accepted
    case rejected
}

public struct LoginChallengeVerificationSubmitResponse: Codable, Equatable, Sendable {
    public let state: LoginChallengeVerificationSubmitState
    public let message: String?
    public let verification: LoginChallengeVerificationDescriptor?

    public init(
        state: LoginChallengeVerificationSubmitState,
        message: String? = nil,
        verification: LoginChallengeVerificationDescriptor? = nil
    ) {
        self.state = state
        self.message = message
        self.verification = verification
    }
}

struct LoginChallengeCreateRequest: Equatable, Sendable {
    let transactionId: String
    let platform: LoginChallengeHostPlatform
    let bootstrap: LoginChallengeBootstrapResult?
}

struct LoginChallengePollRequest: Equatable, Sendable {
    let transactionId: String
    let challengeId: String
}

struct LoginChallengeCancelResponse: Codable, Sendable {
    let ok: Bool
}
