import Foundation
@testable import AngelLiveCore

extension PlatformLoginChallengeServiceTests {
    func makeService(
        driver: ChallengeDriver,
        supportsBootstrap: Bool = true
    ) -> PlatformLoginChallengeService {
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        return PlatformLoginChallengeService(dependencies: .init(
            beginTransaction: { pluginId, _ in
                await driver.begin(pluginId: pluginId)
            },
            promoteTransaction: { pluginId, transactionId in
                await driver.promote(pluginId: pluginId, transactionId: transactionId)
            },
            discardTransaction: { pluginId, transactionId in
                await driver.discard(pluginId: pluginId, transactionId: transactionId)
            },
            supportsBootstrap: supportsBootstrap,
            bootstrap: { pluginId, transactionId, configuration in
                try await driver.bootstrap(
                    pluginId: pluginId,
                    transactionId: transactionId,
                    configuration: configuration
                )
            },
            create: { pluginId, function, request in
                try await driver.create(pluginId: pluginId, function: function, request: request)
            },
            poll: { pluginId, function, request in
                try await driver.poll(pluginId: pluginId, function: function, request: request)
            },
            submitVerification: { pluginId, function, request in
                try await driver.submitVerification(
                    pluginId: pluginId,
                    function: function,
                    request: request
                )
            },
            resendVerification: { pluginId, function, request in
                try await driver.resendVerification(
                    pluginId: pluginId,
                    function: function,
                    request: request
                )
            },
            cancel: { pluginId, function, request in
                try await driver.cancel(pluginId: pluginId, function: function, request: request)
            },
            openPush: { pluginId, function, transactionId, challengeId, plan in
                try await driver.openPush(
                    pluginId: pluginId,
                    function: function,
                    transactionId: transactionId,
                    challengeId: challengeId,
                    plan: plan
                )
            },
            login: { pluginId, _, cookie, uid, liveType, _ in
                await driver.login(pluginId: pluginId, cookie: cookie, uid: uid, liveType: liveType)
            },
            releaseRuntimeLease: { _, _ in },
            credentialStatus: { pluginId in
                await driver.credentialStatus(pluginId: pluginId)
            },
            didLogin: { pluginId in
                await driver.didLogin(pluginId: pluginId)
            },
            sleep: { duration in await driver.didSleep(duration) },
            now: { fixedNow },
            cleanupPluginCallTimeout: .milliseconds(25)
        ))
    }

    func eventually(_ predicate: () async -> Bool) async -> Bool {
        for _ in 0..<1_000 {
            if await predicate() { return true }
            await Task.yield()
        }
        return false
    }
}

extension LoginPlatformEntry {
    static func fixture(challenge: ManifestLoginChallenge? = .fixture()) -> Self {
        Self(
            pluginId: "fixture.login",
            displayName: "Fixture",
            liveType: "fixture",
            loginFlow: .init(
                loginURL: "https://example.invalid/login",
                cookieDomains: ["example.invalid"],
                authSignalCookies: ["session"]
            ),
            loginChallenge: challenge,
            auth: nil,
            version: "1.0.0"
        )
    }
}

extension ManifestLoginChallenge {
    static func fixture(
        maxRefreshes: Int = 1,
        minProtocol: Int = 1,
        bootstrap: ManifestLoginChallengeBootstrap? = nil
    ) -> Self {
        Self(
            kind: .qrcode,
            minLoginChallengeProtocol: minProtocol,
            pollIntervalMs: 1_000,
            timeoutSeconds: 180,
            maxRefreshes: maxRefreshes,
            hint: "Scan now",
            bootstrap: bootstrap,
            preferOn: ["tvos"]
        )
    }
}

extension LoginChallengeCreateResponse {
    static func fixture(id: String = "challenge", qr: String = "qr-content") -> Self {
        Self(kind: .qrcode, challengeId: id, qrContent: qr, pollIntervalMs: 1_000)
    }
}

actor ChallengeDriver {
    struct Snapshot: Sendable {
        let beginCount: Int
        let createCount: Int
        let promoteCount: Int
        let discardCount: Int
        let loginCount: Int
        let didLoginCount: Int
        let createFunctions: [String]
        let pollFunctions: [String]
        let cancelledChallengeIds: [String]
        let verificationSubmitCount: Int
        let verificationSubmitFunctions: [String]
        let verificationResendCount: Int
        let verificationResendFunctions: [String]
        let pushOpenCount: Int
        let pushCloseCount: Int
        let pushFunctions: [String]
        let bootstrapCount: Int
        let createBootstrapResults: [LoginChallengeBootstrapResult?]
        let events: [String]
        let sleepDurations: [Duration]
    }

    enum DriverError: Error {
        case missingCreate
        case missingPoll
        case cancelRejected
        case missingVerificationSubmit
        case missingVerificationResend
        case pushOpenRejected
        case bootstrapRejected
    }

    private var creates: [LoginChallengeCreateResponse]
    private var polls: [LoginChallengePollResponse]
    private var verificationSubmits: [LoginChallengeVerificationSubmitResponse]
    private var verificationResends: [LoginChallengeVerificationDescriptor]
    private var suspendFirstCreate: Bool
    private var suspendedCreate: CheckedContinuation<LoginChallengeCreateResponse, Never>?
    private let suspendedSleeps: Set<Int>
    private var sleepContinuations: [Int: CheckedContinuation<Void, Never>] = [:]
    private var sleepCount = 0
    private var beginCount = 0
    private var createCount = 0
    private var promoteCount = 0
    private var discardCount = 0
    private var loginCount = 0
    private var didLoginCount = 0
    private var createFunctions: [String] = []
    private var pollFunctions: [String] = []
    private var cancelledChallengeIds: [String] = []
    private var verificationSubmitCount = 0
    private var verificationSubmitFunctions: [String] = []
    private var verificationResendCount = 0
    private var verificationResendFunctions: [String] = []
    private var pushOpenCount = 0
    private var pushCloseCount = 0
    private var pushFunctions: [String] = []
    private var bootstrapCount = 0
    private var createBootstrapResults: [LoginChallengeBootstrapResult?] = []
    private var events: [String] = []
    private let bootstrapResult: LoginChallengeBootstrapResult
    private var pushContinuation: AsyncStream<Void>.Continuation?
    private var sleepDurations: [Duration] = []
    private var suspendFirstCancel: Bool
    private var rejectFirstCancel: Bool
    private var rejectPushOpen: Bool
    private let rejectBootstrap: Bool
    private var suspendedCancel: CheckedContinuation<Void, Never>?

    init(
        creates: [LoginChallengeCreateResponse],
        polls: [LoginChallengePollResponse],
        verificationSubmits: [LoginChallengeVerificationSubmitResponse] = [],
        verificationResends: [LoginChallengeVerificationDescriptor] = [],
        suspendFirstCreate: Bool = false,
        suspendFirstCancel: Bool = false,
        rejectFirstCancel: Bool = false,
        rejectPushOpen: Bool = false,
        rejectBootstrap: Bool = false,
        bootstrapResult: LoginChallengeBootstrapResult = .init(state: .ok),
        suspendedSleeps: Set<Int> = []
    ) {
        self.creates = creates
        self.polls = polls
        self.verificationSubmits = verificationSubmits
        self.verificationResends = verificationResends
        self.suspendFirstCreate = suspendFirstCreate
        self.suspendFirstCancel = suspendFirstCancel
        self.rejectFirstCancel = rejectFirstCancel
        self.rejectPushOpen = rejectPushOpen
        self.rejectBootstrap = rejectBootstrap
        self.bootstrapResult = bootstrapResult
        self.suspendedSleeps = suspendedSleeps
    }

    func begin(pluginId: String) -> String {
        beginCount += 1
        events.append("begin")
        return "transaction-\(beginCount)-for-\(pluginId)"
    }

    func promote(pluginId: String, transactionId: String) -> String {
        promoteCount += 1
        return "session=valid"
    }

    func discard(pluginId: String, transactionId: String) {
        discardCount += 1
    }

    func bootstrap(
        pluginId: String,
        transactionId: String,
        configuration: ManifestLoginChallengeBootstrap
    ) throws -> LoginChallengeBootstrapResult {
        bootstrapCount += 1
        events.append("bootstrap")
        if rejectBootstrap {
            throw DriverError.bootstrapRejected
        }
        return bootstrapResult
    }

    func create(
        pluginId: String,
        function: String,
        request: LoginChallengeCreateRequest
    ) async throws -> LoginChallengeCreateResponse {
        createCount += 1
        events.append("create")
        createFunctions.append(function)
        createBootstrapResults.append(request.bootstrap)
        if suspendFirstCreate {
            suspendFirstCreate = false
            return await withCheckedContinuation { continuation in
                suspendedCreate = continuation
            }
        }
        guard !creates.isEmpty else { throw DriverError.missingCreate }
        return creates.removeFirst()
    }

    func poll(
        pluginId: String,
        function: String,
        request: LoginChallengePollRequest
    ) throws -> LoginChallengePollResponse {
        pollFunctions.append(function)
        events.append("poll")
        guard !polls.isEmpty else { throw DriverError.missingPoll }
        return polls.removeFirst()
    }

    func submitVerification(
        pluginId: String,
        function: String,
        request: LoginChallengeVerificationRequest
    ) throws -> LoginChallengeVerificationSubmitResponse {
        verificationSubmitCount += 1
        verificationSubmitFunctions.append(function)
        guard !verificationSubmits.isEmpty else { throw DriverError.missingVerificationSubmit }
        return verificationSubmits.removeFirst()
    }

    func resendVerification(
        pluginId: String,
        function: String,
        request: LoginChallengeVerificationResendRequest
    ) throws -> LoginChallengeVerificationDescriptor {
        verificationResendCount += 1
        verificationResendFunctions.append(function)
        guard !verificationResends.isEmpty else { throw DriverError.missingVerificationResend }
        return verificationResends.removeFirst()
    }

    func cancel(pluginId: String, function: String, request: LoginChallengePollRequest) async throws {
        cancelledChallengeIds.append(request.challengeId)
        if rejectFirstCancel {
            rejectFirstCancel = false
            throw DriverError.cancelRejected
        }
        if suspendFirstCancel {
            suspendFirstCancel = false
            await withCheckedContinuation { continuation in
                suspendedCancel = continuation
            }
        }
    }

    func openPush(
        pluginId: String,
        function: String,
        transactionId: String,
        challengeId: String,
        plan: LoginChallengePushPlan
    ) throws -> LoginChallengePushHandle {
        pushOpenCount += 1
        pushFunctions.append(function)
        if rejectPushOpen {
            throw DriverError.pushOpenRejected
        }
        let (signals, continuation) = AsyncStream<Void>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        pushContinuation = continuation
        return LoginChallengePushHandle(
            pollSignals: signals,
            close: { await self.closePush() },
            cancel: { Task { await self.closePush() } }
        )
    }

    func emitPushPollSignal() {
        pushContinuation?.yield(())
    }

    func closePush() {
        guard pushContinuation != nil else { return }
        pushCloseCount += 1
        pushContinuation?.finish()
        pushContinuation = nil
    }

    func login(
        pluginId: String,
        cookie: String,
        uid: String?,
        liveType: String
    ) -> PlatformSessionValidationResult {
        loginCount += 1
        return .valid
    }

    func credentialStatus(pluginId: String) -> CredentialStatus? {
        CredentialStatus(state: "valid", userId: "status-user", userName: "Fixture User")
    }

    func didLogin(pluginId: String) {
        didLoginCount += 1
    }

    func didSleep(_ duration: Duration) async {
        sleepDurations.append(duration)
        sleepCount += 1
        let count = sleepCount
        guard suspendedSleeps.contains(count) else { return }
        await withCheckedContinuation { continuation in
            sleepContinuations[count] = continuation
        }
    }

    func hasSuspendedSleep(_ count: Int) -> Bool {
        sleepContinuations[count] != nil
    }

    func resumeSleep(_ count: Int) {
        sleepContinuations.removeValue(forKey: count)?.resume()
    }

    func hasSuspendedCreate() -> Bool {
        suspendedCreate != nil
    }

    func resumeSuspendedCreate(with response: LoginChallengeCreateResponse) {
        suspendedCreate?.resume(returning: response)
        suspendedCreate = nil
    }

    func snapshot() -> Snapshot {
        Snapshot(
            beginCount: beginCount,
            createCount: createCount,
            promoteCount: promoteCount,
            discardCount: discardCount,
            loginCount: loginCount,
            didLoginCount: didLoginCount,
            createFunctions: createFunctions,
            pollFunctions: pollFunctions,
            cancelledChallengeIds: cancelledChallengeIds,
            verificationSubmitCount: verificationSubmitCount,
            verificationSubmitFunctions: verificationSubmitFunctions,
            verificationResendCount: verificationResendCount,
            verificationResendFunctions: verificationResendFunctions,
            pushOpenCount: pushOpenCount,
            pushCloseCount: pushCloseCount,
            pushFunctions: pushFunctions,
            bootstrapCount: bootstrapCount,
            createBootstrapResults: createBootstrapResults,
            events: events,
            sleepDurations: sleepDurations
        )
    }
}
