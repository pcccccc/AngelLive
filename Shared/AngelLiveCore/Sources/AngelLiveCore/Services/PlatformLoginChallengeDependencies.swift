import Foundation

struct PlatformLoginChallengeDependencies: Sendable {
    var beginTransaction: @Sendable (_ pluginId: String, _ expectedVersion: String) async throws -> String
    var promoteTransaction: @Sendable (_ pluginId: String, _ transactionId: String) async throws -> String
    var discardTransaction: @Sendable (_ pluginId: String, _ transactionId: String) async throws -> Void
    var supportsBootstrap: Bool
    var bootstrap: @Sendable (_ pluginId: String, _ transactionId: String, _ configuration: ManifestLoginChallengeBootstrap) async throws -> LoginChallengeBootstrapResult
    var create: @Sendable (_ pluginId: String, _ function: String, _ request: LoginChallengeCreateRequest) async throws -> LoginChallengeCreateResponse
    var poll: @Sendable (_ pluginId: String, _ function: String, _ request: LoginChallengePollRequest) async throws -> LoginChallengePollResponse
    var submitVerification: @Sendable (_ pluginId: String, _ function: String, _ request: LoginChallengeVerificationRequest) async throws -> LoginChallengeVerificationSubmitResponse
    var resendVerification: @Sendable (_ pluginId: String, _ function: String, _ request: LoginChallengeVerificationResendRequest) async throws -> LoginChallengeVerificationDescriptor
    var cancel: @Sendable (_ pluginId: String, _ function: String, _ request: LoginChallengePollRequest) async throws -> Void
    var openPush: @Sendable (_ pluginId: String, _ function: String, _ transactionId: String, _ challengeId: String, _ plan: LoginChallengePushPlan) async throws -> LoginChallengePushHandle
    var login: @Sendable (_ pluginId: String, _ transactionId: String, _ cookie: String, _ uid: String?, _ liveType: String, _ validationTimeout: Duration) async -> PlatformSessionValidationResult
    var releaseRuntimeLease: @Sendable (_ pluginId: String, _ transactionId: String) -> Void
    var credentialStatus: @Sendable (_ pluginId: String) async -> CredentialStatus?
    var didLogin: @MainActor @Sendable (_ pluginId: String) async -> Void
    var sleep: @Sendable (_ duration: Duration) async throws -> Void
    var now: @Sendable () -> Date
    var cleanupPluginCallTimeout: Duration
}

extension PlatformLoginChallengeDependencies {
    static var live: Self {
        let runtimeLeases = LoginChallengePluginRuntimeLeaseStore()
        return Self(
            beginTransaction: { pluginId, expectedVersion in
                let lease = try await LiveParsePlugins.shared.makeRuntimeLease(pluginId: pluginId)
                guard lease.version == expectedVersion else {
                    throw LiveParsePluginError.pluginNotFound(
                        "插件版本已更新，请重新打开登录页面"
                    )
                }
                let transactionId = try await LoginTransactionStore.shared.begin(pluginId: pluginId)
                runtimeLeases.bind(
                    lease,
                    pluginId: pluginId,
                    transactionId: transactionId
                )
                return transactionId
            },
            promoteTransaction: { pluginId, transactionId in
                let lease = try runtimeLeases.lease(
                    pluginId: pluginId,
                    transactionId: transactionId
                )
                return try await LoginTransactionStore.shared.promote(
                    pluginId: pluginId,
                    transactionId: transactionId,
                    preferredDomains: lease.credentialDomains
                )
            },
            discardTransaction: { pluginId, transactionId in
                do {
                    try await LoginTransactionStore.shared.discard(
                        pluginId: pluginId,
                        transactionId: transactionId
                    )
                    runtimeLeases.release(pluginId: pluginId, transactionId: transactionId)
                } catch {
                    runtimeLeases.release(pluginId: pluginId, transactionId: transactionId)
                    throw error
                }
            },
            supportsBootstrap: LoginChallengeWebViewBootstrapRunner.isSupported,
            bootstrap: { pluginId, transactionId, configuration in
                try await LoginChallengeWebViewBootstrapRunner.run(
                    pluginId: pluginId,
                    transactionId: transactionId,
                    configuration: configuration
                )
            },
            create: { pluginId, function, request in
                let lease = try runtimeLeases.lease(
                    pluginId: pluginId,
                    transactionId: request.transactionId
                )
                var payload: [String: Any] = [
                    "transactionId": request.transactionId,
                    "platform": request.platform.rawValue
                ]
                if let bootstrap = request.bootstrap {
                    payload["bootstrap"] = bootstrap.pluginPayload
                }
                return try await LiveParsePlugins.shared.callDecodable(
                    using: lease,
                    function: function,
                    payload: payload,
                    sensitive: true,
                    sensitiveConsolePolicy: .loginChallenge(.create)
                )
            },
            poll: { pluginId, function, request in
                let lease = try runtimeLeases.lease(
                    pluginId: pluginId,
                    transactionId: request.transactionId
                )
                return try await LiveParsePlugins.shared.callDecodable(
                    using: lease,
                    function: function,
                    payload: [
                        "transactionId": request.transactionId,
                        "challengeId": request.challengeId
                    ],
                    sensitive: true,
                    sensitiveConsolePolicy: .loginChallenge(.poll)
                )
            },
            submitVerification: { pluginId, function, request in
                let lease = try runtimeLeases.lease(
                    pluginId: pluginId,
                    transactionId: request.transactionId
                )
                return try await LiveParsePlugins.shared.callDecodable(
                    using: lease,
                    function: function,
                    payload: [
                        "transactionId": request.transactionId,
                        "challengeId": request.challengeId,
                        "verificationId": request.verificationId,
                        "code": request.code
                    ],
                    sensitive: true,
                    sensitiveConsolePolicy: .loginChallenge(.submitVerification)
                )
            },
            resendVerification: { pluginId, function, request in
                let lease = try runtimeLeases.lease(
                    pluginId: pluginId,
                    transactionId: request.transactionId
                )
                return try await LiveParsePlugins.shared.callDecodable(
                    using: lease,
                    function: function,
                    payload: [
                        "transactionId": request.transactionId,
                        "challengeId": request.challengeId,
                        "verificationId": request.verificationId
                    ],
                    sensitive: true,
                    sensitiveConsolePolicy: .loginChallenge(.resendVerification)
                )
            },
            cancel: { pluginId, function, request in
                let lease = try runtimeLeases.lease(
                    pluginId: pluginId,
                    transactionId: request.transactionId
                )
                let response: LoginChallengeCancelResponse = try await LiveParsePlugins.shared.callDecodable(
                    using: lease,
                    function: function,
                    payload: [
                        "transactionId": request.transactionId,
                        "challengeId": request.challengeId
                    ],
                    sensitive: true,
                    sensitiveConsolePolicy: .loginChallenge(.cancel)
                )
                guard response.ok else {
                    throw LiveParsePluginError.invalidReturnValue(
                        "\(function) returned ok=false"
                    )
                }
            },
            openPush: { pluginId, function, transactionId, challengeId, plan in
                let lease = try runtimeLeases.lease(
                    pluginId: pluginId,
                    transactionId: transactionId
                )
                return try await LoginChallengePushCoordinator.open(
                    pluginId: pluginId,
                    transactionId: transactionId,
                    challengeId: challengeId,
                    plan: plan
                ) { event in
                    var payload: [String: Any] = [
                        "transactionId": transactionId,
                        "challengeId": challengeId,
                        "event": event.kind.rawValue
                    ]
                    if let frame = event.frame {
                        var encodedFrame: [String: Any] = ["type": frame.type.rawValue]
                        if let text = frame.text { encodedFrame["text"] = text }
                        if let bytesBase64 = frame.bytesBase64 {
                            encodedFrame["bytesBase64"] = bytesBase64
                        }
                        payload["frame"] = encodedFrame
                    }
                    return try await LiveParsePlugins.shared.callDecodable(
                        using: lease,
                        function: function,
                        payload: payload,
                        sensitive: true,
                        sensitiveConsolePolicy: .loginChallenge(.push)
                    )
                }
            },
            login: { pluginId, transactionId, cookie, uid, liveType, validationTimeout in
                guard let lease = try? runtimeLeases.lease(
                    pluginId: pluginId,
                    transactionId: transactionId
                ) else {
                    return .networkError("扫码登录运行时已失效")
                }
                return await PlatformSessionManager.shared.loginWithCookie(
                    pluginId: pluginId,
                    cookie: cookie,
                    uid: uid,
                    liveType: liveType,
                    source: .local,
                    validateBeforeSave: true,
                    preserveExistingSessionOnFailure: true,
                    requireExplicitValid: true,
                    validationTimeout: validationTimeout,
                    runtimeLease: lease
                )
            },
            releaseRuntimeLease: { pluginId, transactionId in
                runtimeLeases.release(pluginId: pluginId, transactionId: transactionId)
            },
            credentialStatus: { pluginId in
                await PlatformSessionManager.shared.fetchCredentialStatus(pluginId: pluginId)
            },
            didLogin: { pluginId in
                let syncService = PlatformCredentialSyncService.shared
                await syncService.refreshLoginStatus(pluginId: pluginId)
                if syncService.iCloudSyncEnabled {
                    _ = await syncService.syncAllToICloud()
                }
            },
            sleep: { duration in
                try await Task.sleep(for: duration)
            },
            now: Date.init,
            cleanupPluginCallTimeout: .seconds(2)
        )
    }
}

/// Pins one effective plugin runtime for the complete create → poll → optional
/// verification → cancel / validate lifecycle. Plugin reloads and pin changes may replace the manager's
/// cache, but they cannot splice a newer implementation into an active challenge.
private final class LoginChallengePluginRuntimeLeaseStore: @unchecked Sendable {
    private struct Entry {
        let pluginId: String
        let lease: LiveParsePluginRuntimeLease
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    func bind(
        _ lease: LiveParsePluginRuntimeLease,
        pluginId: String,
        transactionId: String
    ) {
        lock.withLock {
            entries[transactionId] = Entry(pluginId: pluginId, lease: lease)
        }
    }

    func lease(
        pluginId: String,
        transactionId: String
    ) throws -> LiveParsePluginRuntimeLease {
        try lock.withLock {
            guard let entry = entries[transactionId], entry.pluginId == pluginId else {
                throw LiveParsePluginError.pluginNotFound(
                    "Login challenge runtime lease is no longer active"
                )
            }
            return entry.lease
        }
    }

    func release(pluginId: String, transactionId: String) {
        lock.withLock {
            guard entries[transactionId]?.pluginId == pluginId else { return }
            entries.removeValue(forKey: transactionId)
        }
    }
}

final class LoginChallengePushHandle: Sendable {
    let pollSignals: AsyncStream<Void>
    private let closeAction: @Sendable () async -> Void
    private let cancelAction: @Sendable () -> Void

    init(
        pollSignals: AsyncStream<Void>,
        close: @escaping @Sendable () async -> Void,
        cancel: @escaping @Sendable () -> Void
    ) {
        self.pollSignals = pollSignals
        closeAction = close
        cancelAction = cancel
    }

    func close() async {
        await closeAction()
    }

    func cancel() {
        cancelAction()
    }
}
