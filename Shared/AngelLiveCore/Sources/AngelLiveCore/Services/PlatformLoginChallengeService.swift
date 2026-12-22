import Foundation
import Observation

@MainActor
@Observable
public final class PlatformLoginChallengeService {
    public private(set) var state: PlatformLoginChallengeState = .idle

    @ObservationIgnored let dependencies: PlatformLoginChallengeDependencies
    @ObservationIgnored private var runningTask: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt = 0
    @ObservationIgnored private var lastRequest: StartRequest?
    @ObservationIgnored private var activeContext: OperationContext?
    @ObservationIgnored private var cleanupTasks: [String: CleanupRecord] = [:]
    @ObservationIgnored private var finalizedTransactionIds: Set<String> = []
    @ObservationIgnored private var cancelledChallengeKeys: Set<ChallengeCancellationKey> = []
    @ObservationIgnored private var verificationActionContinuation: AsyncStream<VerificationAction>.Continuation?

    public convenience init() {
        self.init(dependencies: .live)
    }

    init(dependencies: PlatformLoginChallengeDependencies) {
        self.dependencies = dependencies
    }

    public func start(entry: LoginPlatformEntry, platform: LoginChallengeHostPlatform) {
        guard let challenge = entry.loginChallenge else {
            transitionToUnsupported(message: "该插件未声明扫码登录能力")
            return
        }
        guard challenge.isSupportedByCurrentHost else {
            transitionToUnsupported(message: "该插件的扫码登录协议暂不受当前宿主支持")
            return
        }

        let request = StartRequest(entry: entry, challenge: challenge, platform: platform)
        lastRequest = request
        launch(request)
    }

    public func retry() {
        guard let lastRequest else { return }
        launch(lastRequest)
    }

    /// Sends a transient user-entered code to the active plugin challenge. The
    /// value is never stored in observable state or a platform session.
    public func submitVerificationCode(_ value: String) {
        guard case .awaitingVerification(let presentation) = state else { return }
        let code = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, code.count <= Limits.verificationCodeCharacters else {
            state = .awaitingVerification(presentation.withError("请输入有效的短信验证码"))
            return
        }
        state = .submittingVerification(presentation.withError(nil))
        sendVerificationAction(.submit(code))
    }

    public func resendVerificationCode() {
        guard case .awaitingVerification(let presentation) = state,
              presentation.canResend,
              presentation.resendAvailableAt.map({ $0 <= dependencies.now() }) ?? true else {
            return
        }
        state = .requestingVerificationCode(presentation.withError(nil))
        sendVerificationAction(.resend)
    }

    public func cancel() {
        generation &+= 1
        finishVerificationActions()
        runningTask?.cancel()
        runningTask = nil
        let context = activeContext
        activeContext = nil
        // A succeeded state represents a durable host commit. Closing the UI
        // may stop nickname enrichment, but cannot roll the model back to idle.
        if case .succeeded = state {
            return
        }
        state = .idle
        guard let context else { return }
        scheduleCleanup(context)
    }

    func waitForCurrentOperation() async {
        let operation = runningTask
        await operation?.value
        // run 的 defer 可能在 operation 完成时才登记 cleanup，因此完成主任务后
        // 再取快照；按 transaction 建账，不能只等待最后一次 cleanup。
        let cleanups = cleanupTasks.values.map(\.task)
        for cleanup in cleanups {
            await cleanup.value
        }
    }

    private func transitionToUnsupported(message: String) {
        generation &+= 1
        lastRequest = nil
        runningTask?.cancel()
        runningTask = nil
        let context = activeContext
        activeContext = nil
        if let context {
            scheduleCleanup(context)
        }
        state = .failed(LoginChallengeFailure(
            kind: .unsupported,
            message: message,
            canRetry: false,
            canFallbackToWebLogin: true
        ))
    }

    private func launch(_ request: StartRequest) {
        generation &+= 1
        finishVerificationActions()
        let operationGeneration = generation
        let previousOperation = runningTask
        previousOperation?.cancel()
        let eagerCleanup: Task<Void, Never>?
        if let context = activeContext {
            eagerCleanup = scheduleCleanup(context)
        } else {
            eagerCleanup = nil
        }
        activeContext = nil
        state = .creating
        runningTask = Task { [weak self] in
            // 同一 stateful plugin runtime 的旧 create/poll 必须先退出，且它的
            // cancel/discard 要在新 begin 前完成，防止旧事务迟到后挤掉新事务。
            await previousOperation?.value
            await eagerCleanup?.value
            guard let self else { return }
            await self.waitForCleanup(pluginId: request.entry.pluginId)
            guard self.generation == operationGeneration, !Task.isCancelled else { return }
            await self.run(request, generation: operationGeneration)
        }
    }

    private func run(_ request: StartRequest, generation operationGeneration: UInt) async {
        var cleanupContext: OperationContext?
        var operationTransactionId: String?
        var activePush: LoginChallengePushHandle?
        defer {
            activePush?.cancel()
            finishVerificationActions()
            if let cleanupContext {
                scheduleCleanup(cleanupContext)
            }
            if let operationTransactionId {
                // A pending cleanup still needs the leased runtime to invoke
                // the matching version's cancel function. Promoted/finalized
                // paths have no cleanup, so release their lease directly.
                if cleanupContext == nil {
                    dependencies.releaseRuntimeLease(
                        request.entry.pluginId,
                        operationTransactionId
                    )
                }
                pruneTerminalBookkeeping(transactionId: operationTransactionId)
            }
            if generation == operationGeneration {
                activeContext = nil
                runningTask = nil
            }
        }

        do {
            try ensureCurrent(operationGeneration)
            let transactionId = try await dependencies.beginTransaction(
                request.entry.pluginId,
                request.entry.version
            )
            operationTransactionId = transactionId
            var context = OperationContext(
                pluginId: request.entry.pluginId,
                transactionId: transactionId,
                cancelFunction: request.challenge.functions.cancel,
                challengeId: nil
            )
            cleanupContext = context
            try ensureCurrent(operationGeneration)
            activeContext = context

            let deadline = dependencies.now().addingTimeInterval(TimeInterval(request.challenge.timeoutSeconds))
            var refreshCount = 0
            var bootstrapResult: LoginChallengeBootstrapResult?
            if let configuration = request.challenge.bootstrap,
               configuration.runnableURL != nil,
               dependencies.supportsBootstrap {
                do {
                    bootstrapResult = try await dependencies.bootstrap(
                        request.entry.pluginId,
                        transactionId,
                        configuration
                    )
                    try ensureCurrent(operationGeneration)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try ensureCurrent(operationGeneration)
                    bootstrapResult = LoginChallengeBootstrapResult(state: .failed)
                }
            }

            challengeLoop: while true {
                try ensureWithinDeadline(deadline, generation: operationGeneration)
                state = .creating

                let pluginId = request.entry.pluginId
                let createFunction = request.challenge.functions.create
                let createRequest = LoginChallengeCreateRequest(
                    transactionId: transactionId,
                    platform: request.platform,
                    bootstrap: bootstrapResult
                )
                let created = try await withPluginDeadline(deadline) {
                    try await self.dependencies.create(pluginId, createFunction, createRequest)
                }
                if bootstrapResult != nil {
                    bootstrapResult = .skipped
                }
                try ensureCurrent(operationGeneration)
                guard created.kind == .qrcode else {
                    throw ServiceError.invalidResponse("插件返回了不受支持的登录挑战类型")
                }

                let challengeId = created.challengeId
                let qrContent = created.qrContent
                let qrImageData = Self.pngData(from: created.qrImage)
                guard !challengeId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !qrContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw ServiceError.invalidResponse("插件返回的二维码挑战缺少必要字段")
                }
                if let rawImage = created.qrImage?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !rawImage.isEmpty,
                   qrImageData == nil {
                    throw ServiceError.invalidResponse("插件返回的二维码图片无效")
                }
                guard challengeId.utf8.count <= Limits.challengeIdBytes else {
                    throw ServiceError.invalidResponse("插件返回的登录挑战标识过长")
                }
                guard qrContent.utf8.count <= Limits.qrContentBytes else {
                    throw ServiceError.invalidResponse("插件返回的二维码内容过长")
                }
                if let qrImageData, qrImageData.count > Limits.qrImageBytes {
                    throw ServiceError.invalidResponse("插件返回的二维码图片过大")
                }

                context.challengeId = challengeId
                cleanupContext = context
                activeContext = context

                let expiresAt = Self.expirationDate(fromUnixMilliseconds: created.expiresAt)
                let presentation = LoginChallengePresentation(
                    qrContent: qrContent,
                    hint: Self.normalizedHint(created.hint)
                        ?? request.challenge.hint
                        ?? "请使用对应平台 App 扫描二维码并确认登录",
                    expiresAt: expiresAt,
                    refreshCount: refreshCount,
                    qrImageData: qrImageData
                )
                state = .presenting(presentation)

                let pollIntervalMs = created.pollIntervalMs ?? request.challenge.pollIntervalMs
                let initialPollDelayMs = created.initialPollDelayMs ?? pollIntervalMs
                if let pushPlan = created.push, pushPlan.kind == .websocket {
                    activePush = try? await dependencies.openPush(
                        pluginId,
                        request.challenge.functions.push,
                        transactionId,
                        challengeId,
                        pushPlan
                    )
                }
                var pollImmediately = false
                var isFirstPoll = true
                while true {
                    try ensureWithinDeadline(deadline, generation: operationGeneration)
                    if let expiresAt, expiresAt <= dependencies.now() {
                        await activePush?.close()
                        activePush = nil
                        if try await refreshIfAllowed(
                            request: request,
                            context: &context,
                            refreshCount: &refreshCount,
                            generation: operationGeneration
                        ) {
                            cleanupContext = context
                            activeContext = context
                            continue challengeLoop
                        }
                        throw ServiceError.expired
                    }

                    if pollImmediately {
                        pollImmediately = false
                    } else {
                        let delayMs = isFirstPoll ? initialPollDelayMs : pollIntervalMs
                        try await waitForPollingTurn(
                            delay: .milliseconds(delayMs),
                            push: activePush
                        )
                    }
                    isFirstPoll = false
                    try ensureWithinDeadline(deadline, generation: operationGeneration)

                    let pollFunction = request.challenge.functions.poll
                    let pollRequest = LoginChallengePollRequest(
                        transactionId: transactionId,
                        challengeId: challengeId
                    )
                    let polled = try await withPluginDeadline(deadline) {
                        try await self.dependencies.poll(pluginId, pollFunction, pollRequest)
                    }
                    try ensureCurrent(operationGeneration)

                    guard !polled.hasContradictoryCredentialReadiness else {
                        throw ServiceError.invalidResponse("插件返回了互相矛盾的凭据就绪状态")
                    }

                    switch polled.state {
                    case .waiting:
                        state = .presenting(presentation)
                    case .scanned:
                        state = .scanned(presentation)
                    case .verificationRequired:
                        guard request.challenge.minLoginChallengeProtocol >= 2 else {
                            throw ServiceError.invalidResponse(
                                "插件返回了协议 v2 二次验证状态，但 manifest 未声明 v2"
                            )
                        }
                        guard let verification = polled.verification else {
                            throw ServiceError.invalidResponse("插件请求短信验证但未提供验证信息")
                        }
                        try await handleVerification(
                            verification,
                            request: request,
                            transactionId: transactionId,
                            challengeId: challengeId,
                            deadline: deadline,
                            generation: operationGeneration
                        )
                        state = .scanned(presentation)
                        pollImmediately = true
                    case .expired:
                        await activePush?.close()
                        activePush = nil
                        if try await refreshIfAllowed(
                            request: request,
                            context: &context,
                            refreshCount: &refreshCount,
                            generation: operationGeneration
                        ) {
                            cleanupContext = context
                            activeContext = context
                            continue challengeLoop
                        }
                        throw ServiceError.expired
                    case .failed:
                        throw ServiceError.plugin(Self.normalizedMessage(polled.message) ?? "扫码登录失败")
                    case .confirmed:
                        await activePush?.close()
                        activePush = nil
                        state = .validating
                        try ensureWithinDeadline(deadline, generation: operationGeneration)
                        let cookie = try await dependencies.promoteTransaction(
                            request.entry.pluginId,
                            transactionId
                        ).trimmingCharacters(in: .whitespacesAndNewlines)
                        // promote 已销毁事务，confirmed challenge 也已终结；成功或
                        // 后续校验失败都不能再从 defer 重复 cancel/discard。
                        markTransactionFinalized(transactionId)
                        cleanupContext = nil
                        activeContext = nil
                        try ensureCurrent(operationGeneration)
                        guard !cookie.isEmpty else {
                            throw ServiceError.invalidResponse("登录事务未生成有效凭据")
                        }

                        let uid = polled.uid
                        let liveType = request.entry.liveType
                        let remainingValidationSeconds = min(
                            30,
                            deadline.timeIntervalSince(dependencies.now())
                        )
                        guard remainingValidationSeconds > 0 else {
                            throw ServiceError.timedOut
                        }
                        // The session manager owns the validation-only timeout
                        // and returns only after the durable commit decision.
                        // Do not race that commit with this presentation timer.
                        let validation = await dependencies.login(
                            pluginId,
                            transactionId,
                            cookie,
                            uid,
                            liveType,
                            .seconds(remainingValidationSeconds)
                        )
                        switch validation {
                        case .valid:
                            // Refresh host-visible login state immediately in a
                            // task independent of this sheet's lifecycle. It
                            // updates local state before any optional iCloud I/O.
                            let didLogin = dependencies.didLogin
                            Task { await didLogin(pluginId) }

                            guard generation == operationGeneration else { return }
                            state = .succeeded(LoginChallengeSuccess(userId: polled.uid))
                            // `.valid` is the irreversible host commit receipt.
                            // Nickname enrichment and sync are best-effort and
                            // must never turn a stored login into failed/idle.
                            let status: CredentialStatus?
                            do {
                                status = try await withOperationTimeout(
                                    .seconds(5),
                                    timeoutError: ServiceError.timedOut
                                ) {
                                    await self.dependencies.credentialStatus(pluginId)
                                }
                            } catch {
                                status = nil
                            }
                            if generation == operationGeneration, !Task.isCancelled,
                               let status {
                                state = .succeeded(LoginChallengeSuccess(
                                    userId: status.userId ?? polled.uid,
                                    userName: status.userName
                                ))
                            }
                            return
                        case .expired:
                            try ensureCurrent(operationGeneration)
                            throw ServiceError.validation("扫码凭据已过期")
                        case .invalid(let reason):
                            try ensureCurrent(operationGeneration)
                            throw ServiceError.validation(reason)
                        case .networkError(let reason):
                            try ensureCurrent(operationGeneration)
                            throw ServiceError.network(reason)
                        }
                    }
                }
            }
        } catch is CancellationError {
            await activePush?.close()
            activePush = nil
            return
        } catch {
            await activePush?.close()
            activePush = nil
            guard generation == operationGeneration else { return }
            state = .failed(Self.failure(from: error))
        }
    }

    private func handleVerification(
        _ initialDescriptor: LoginChallengeVerificationDescriptor,
        request: StartRequest,
        transactionId: String,
        challengeId: String,
        deadline: Date,
        generation operationGeneration: UInt
    ) async throws {
        var descriptor = initialDescriptor
        var presentation = try verificationPresentation(from: descriptor, errorMessage: nil)

        while true {
            try ensureWithinDeadline(deadline, generation: operationGeneration)
            let action = try await awaitVerificationAction(
                presentation: presentation,
                deadline: deadline
            )
            try ensureCurrent(operationGeneration)

            switch action {
            case .submit(let code):
                state = .submittingVerification(presentation.withError(nil))
                let verificationRequest = LoginChallengeVerificationRequest(
                    transactionId: transactionId,
                    challengeId: challengeId,
                    verificationId: descriptor.verificationId,
                    code: code
                )
                let response = try await withPluginDeadline(deadline) {
                    try await self.dependencies.submitVerification(
                        request.entry.pluginId,
                        request.challenge.functions.submitVerification,
                        verificationRequest
                    )
                }
                try ensureCurrent(operationGeneration)
                switch response.state {
                case .accepted:
                    return
                case .rejected:
                    if let updated = response.verification {
                        descriptor = updated
                    }
                    presentation = try verificationPresentation(
                        from: descriptor,
                        errorMessage: Self.normalizedMessage(response.message) ?? "验证码不正确，请重新输入"
                    )
                }

            case .resend:
                state = .requestingVerificationCode(presentation.withError(nil))
                let resendRequest = LoginChallengeVerificationResendRequest(
                    transactionId: transactionId,
                    challengeId: challengeId,
                    verificationId: descriptor.verificationId
                )
                descriptor = try await withPluginDeadline(deadline) {
                    try await self.dependencies.resendVerification(
                        request.entry.pluginId,
                        request.challenge.functions.resendVerification,
                        resendRequest
                    )
                }
                try ensureCurrent(operationGeneration)
                presentation = try verificationPresentation(
                    from: descriptor,
                    errorMessage: "验证码已重新发送"
                )
            }
        }
    }

    private func awaitVerificationAction(
        presentation: LoginChallengeVerificationPresentation,
        deadline: Date
    ) async throws -> VerificationAction {
        let pair = AsyncStream.makeStream(
            of: VerificationAction.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        verificationActionContinuation = pair.continuation
        state = .awaitingVerification(presentation)
        defer {
            pair.continuation.finish()
            verificationActionContinuation = nil
        }
        return try await withPluginDeadline(deadline) {
            for await action in pair.stream {
                return action
            }
            throw CancellationError()
        }
    }

    private func sendVerificationAction(_ action: VerificationAction) {
        verificationActionContinuation?.yield(action)
        verificationActionContinuation?.finish()
        verificationActionContinuation = nil
    }

    private func finishVerificationActions() {
        verificationActionContinuation?.finish()
        verificationActionContinuation = nil
    }

    func ensureCurrent(_ operationGeneration: UInt) throws {
        try Task.checkCancellation()
        guard generation == operationGeneration else { throw CancellationError() }
    }

    private func ensureWithinDeadline(_ deadline: Date, generation operationGeneration: UInt) throws {
        try ensureCurrent(operationGeneration)
        guard dependencies.now() < deadline else { throw ServiceError.timedOut }
    }

    @discardableResult
    private func scheduleCleanup(_ context: OperationContext) -> Task<Void, Never>? {
        if finalizedTransactionIds.contains(context.transactionId) {
            return cleanupTasks[context.transactionId]?.task
        }
        finalizedTransactionIds.insert(context.transactionId)
        let dependencies = dependencies
        let shouldCancel: Bool
        if let challengeId = context.challengeId {
            shouldCancel = markChallengeCancellation(context, challengeId: challengeId)
        } else {
            shouldCancel = false
        }
        let task = Task { [self] in
            if shouldCancel, let challengeId = context.challengeId {
                let request = LoginChallengePollRequest(
                    transactionId: context.transactionId,
                    challengeId: challengeId
                )
                try? await withOperationTimeout(
                    dependencies.cleanupPluginCallTimeout,
                    timeoutError: ServiceError.timedOut
                ) {
                    try await dependencies.cancel(context.pluginId, context.cancelFunction, request)
                }
            }
            try? await dependencies.discardTransaction(context.pluginId, context.transactionId)
            dependencies.releaseRuntimeLease(context.pluginId, context.transactionId)
            cleanupTasks.removeValue(forKey: context.transactionId)
        }
        cleanupTasks[context.transactionId] = CleanupRecord(pluginId: context.pluginId, task: task)
        return task
    }

    private func waitForCleanup(pluginId: String) async {
        let tasks = cleanupTasks.values
            .filter { $0.pluginId == pluginId }
            .map(\.task)
        for task in tasks {
            await task.value
        }
    }

    func markChallengeCancellation(
        _ context: OperationContext,
        challengeId: String
    ) -> Bool {
        cancelledChallengeKeys.insert(ChallengeCancellationKey(
            transactionId: context.transactionId,
            challengeId: challengeId
        )).inserted
    }

    private func markTransactionFinalized(_ transactionId: String) {
        finalizedTransactionIds.insert(transactionId)
        cancelledChallengeKeys = cancelledChallengeKeys.filter { $0.transactionId != transactionId }
    }

    private func pruneTerminalBookkeeping(transactionId: String) {
        finalizedTransactionIds.remove(transactionId)
        cancelledChallengeKeys = cancelledChallengeKeys.filter { $0.transactionId != transactionId }
    }
}

private extension PlatformLoginChallengeService {
    struct CleanupRecord {
        let pluginId: String
        let task: Task<Void, Never>
    }

    struct ChallengeCancellationKey: Hashable {
        let transactionId: String
        let challengeId: String
    }

    enum VerificationAction: Sendable {
        case submit(String)
        case resend
    }
}
