import Foundation

extension PlatformLoginChallengeService {
    func refreshIfAllowed(
        request: StartRequest,
        context: inout OperationContext,
        refreshCount: inout Int,
        generation operationGeneration: UInt
    ) async throws -> Bool {
        guard refreshCount < request.challenge.maxRefreshes else { return false }
        if let challengeId = context.challengeId {
            let cancellationContext = context
            if markChallengeCancellation(cancellationContext, challengeId: challengeId) {
                let dependencies = dependencies
                let cancelRequest = LoginChallengePollRequest(
                        transactionId: context.transactionId,
                        challengeId: challengeId
                    )
                let pluginId = context.pluginId
                let cancelFunction = context.cancelFunction
                try await withOperationTimeout(
                    dependencies.cleanupPluginCallTimeout,
                    timeoutError: ServiceError.timedOut
                ) {
                    try await dependencies.cancel(
                        pluginId,
                        cancelFunction,
                        cancelRequest
                    )
                }
            }
            try ensureCurrent(operationGeneration)
        }
        context.challengeId = nil
        refreshCount += 1
        return true
    }

    func verificationPresentation(
        from descriptor: LoginChallengeVerificationDescriptor,
        errorMessage: String?
    ) throws -> LoginChallengeVerificationPresentation {
        guard descriptor.kind == .smsCode else {
            throw ServiceError.invalidResponse("插件请求了宿主不支持的二次验证方式")
        }
        let verificationId = descriptor.verificationId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !verificationId.isEmpty, verificationId.utf8.count <= Limits.verificationIdBytes else {
            throw ServiceError.invalidResponse("插件返回的二次验证标识无效")
        }
        let prompt = Self.normalizedHint(descriptor.prompt) ?? "请输入短信验证码"
        let maskedDestination = Self.normalizedMaskedDestination(descriptor.maskedDestination)
        let codeLength = min(max(descriptor.codeLength ?? 6, 1), Limits.verificationCodeCharacters)
        let canResend = descriptor.canResend ?? (descriptor.resendAfterMs != nil)
        let resendAfterMs = min(max(descriptor.resendAfterMs ?? 0, 0), Limits.maxResendAfterMs)
        let resendAvailableAt = canResend
            ? dependencies.now().addingTimeInterval(Double(resendAfterMs) / 1_000)
            : nil
        return LoginChallengeVerificationPresentation(
            kind: descriptor.kind,
            prompt: prompt,
            maskedDestination: maskedDestination,
            codeLength: codeLength,
            canResend: canResend,
            resendAvailableAt: resendAvailableAt,
            errorMessage: Self.normalizedMessage(errorMessage)
        )
    }

    func withPluginDeadline<Value: Sendable>(
        _ deadline: Date,
        operation: @escaping @MainActor @Sendable () async throws -> Value
    ) async throws -> Value {
        let remaining = deadline.timeIntervalSince(dependencies.now())
        guard remaining > 0 else { throw ServiceError.timedOut }
        return try await withOperationTimeout(
            .seconds(remaining),
            timeoutError: ServiceError.timedOut,
            operation: operation
        )
    }

    /// Waits for the regular polling deadline or one coalesced push signal.
    /// Push is advisory: a closed stream simply leaves the HTTP timer in charge.
    func waitForPollingTurn(
        delay: Duration,
        push: LoginChallengePushHandle?
    ) async throws {
        guard let push else {
            try await dependencies.sleep(delay)
            return
        }

        let first = LoginChallengeFirstResult<Void>()
        let sleep = dependencies.sleep
        let timerTask = Task {
            do {
                try await sleep(delay)
                await first.resolve(.success(()))
            } catch {
                await first.resolve(.failure(error))
            }
        }
        let signalTask = Task {
            for await _ in push.pollSignals {
                await first.resolve(.success(()))
                return
            }
        }

        try await withTaskCancellationHandler {
            defer {
                timerTask.cancel()
                signalTask.cancel()
            }
            try await first.value()
        } onCancel: {
            timerTask.cancel()
            signalTask.cancel()
            Task { await first.resolve(.failure(CancellationError())) }
        }
    }

    /// 插件 Promise 可能永不 settle；不能让它使 manifest deadline、取消和
    /// retry 永久失效。这里让状态机只等待第一个结果，迟到插件任务不会再
    /// 获得提交事务的机会，最终由 transaction ownership/expiry 丢弃结果。
    func withOperationTimeout<Value: Sendable>(
        _ timeout: Duration,
        timeoutError: any Error,
        operation: @escaping @MainActor @Sendable () async throws -> Value
    ) async throws -> Value {
        let first = LoginChallengeFirstResult<Value>()
        let operationTask = Task {
            do {
                await first.resolve(.success(try await operation()))
            } catch {
                await first.resolve(.failure(error))
            }
        }
        let timeoutTask = Task {
            do {
                try await Task.sleep(for: timeout)
                await first.resolve(.failure(timeoutError))
            } catch {
                // Winning operation/caller cancellation stops this watchdog.
            }
        }

        return try await withTaskCancellationHandler {
            defer {
                operationTask.cancel()
                timeoutTask.cancel()
            }
            return try await first.value()
        } onCancel: {
            operationTask.cancel()
            timeoutTask.cancel()
            Task {
                await first.resolve(.failure(CancellationError()))
            }
        }
    }

    static func expirationDate(fromUnixMilliseconds value: Double?) -> Date? {
        guard let value, value > 0, value.isFinite else { return nil }
        return Date(timeIntervalSince1970: value / 1_000)
    }

    static func normalizedHint(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : String(trimmed.prefix(Limits.hintCharacters))
    }

    private static let pngMagic = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    static func pngData(from qrImage: String?) -> Data? {
        var payload = qrImage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !payload.isEmpty else { return nil }
        if let range = payload.range(of: "base64,", options: .caseInsensitive) {
            payload = String(payload[range.upperBound...])
        }
        guard let data = Data(base64Encoded: payload, options: [.ignoreUnknownCharacters]),
              data.count >= pngMagic.count,
              data.prefix(pngMagic.count) == pngMagic else {
            return nil
        }
        return data
    }

    static func normalizedMessage(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : String(trimmed.prefix(Limits.messageCharacters))
    }

    private static func normalizedMaskedDestination(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : String(trimmed.prefix(Limits.maskedDestinationCharacters))
    }

    static func failure(from error: Error) -> LoginChallengeFailure {
        if let serviceError = error as? ServiceError {
            switch serviceError {
            case .timedOut:
                return .init(kind: .timedOut, message: "扫码登录超时，请重试", canRetry: true, canFallbackToWebLogin: true)
            case .expired:
                return .init(kind: .expired, message: "二维码已过期，请重试", canRetry: true, canFallbackToWebLogin: true)
            case .invalidResponse(let message):
                return .init(kind: .invalidResponse, message: normalizedMessage(message) ?? "插件返回无效响应", canRetry: true, canFallbackToWebLogin: true)
            case .validation(let message):
                return .init(kind: .validation, message: normalizedMessage(message) ?? "登录凭据校验失败", canRetry: true, canFallbackToWebLogin: true)
            case .network(let message), .plugin(let message):
                return .init(kind: .plugin, message: normalizedMessage(message) ?? "扫码登录失败", canRetry: true, canFallbackToWebLogin: true)
            }
        }

        if let pluginError = error as? LiveParsePluginError,
           case .standardized(let standard) = pluginError {
            switch standard.code {
            case .unsupported:
                return .init(kind: .unsupported, message: normalizedMessage(standard.message) ?? "当前宿主不支持该扫码登录协议", canRetry: false, canFallbackToWebLogin: true)
            case .blocked:
                return .init(kind: .plugin, message: normalizedMessage(standard.message) ?? "扫码登录被平台拦截", canRetry: false, canFallbackToWebLogin: true)
            default:
                return .init(kind: .plugin, message: normalizedMessage(standard.message) ?? "扫码登录失败", canRetry: true, canFallbackToWebLogin: true)
            }
        }

        return .init(
            kind: .plugin,
            message: normalizedMessage(error.localizedDescription) ?? "扫码登录失败",
            canRetry: true,
            canFallbackToWebLogin: true
        )
    }
}

extension PlatformLoginChallengeService {
    enum Limits {
        static let challengeIdBytes = 4_096
        /// 三端 Core Image 生成器默认使用 M 级纠错；Version 40 字节模式最大 2331 字节。
        static let qrContentBytes = 2_331
        static let qrImageBytes = 32_768
        static let hintCharacters = 500
        static let messageCharacters = 1_000
        static let verificationIdBytes = 4_096
        static let verificationCodeCharacters = 32
        static let maskedDestinationCharacters = 100
        static let maxResendAfterMs = 300_000
    }

    struct StartRequest: Sendable {
        let entry: LoginPlatformEntry
        let challenge: ManifestLoginChallenge
        let platform: LoginChallengeHostPlatform
    }

    struct OperationContext: Sendable {
        let pluginId: String
        let transactionId: String
        let cancelFunction: String
        var challengeId: String?
    }

    enum ServiceError: Error {
        case timedOut
        case expired
        case invalidResponse(String)
        case validation(String)
        case network(String)
        case plugin(String)
    }
}

/// One-shot result cell used to race an untrusted plugin Promise against a host
/// timeout/cancellation without structurally waiting for a non-cooperative loser.
private actor LoginChallengeFirstResult<Value: Sendable> {
    private var isResolved = false
    private var storedResult: Result<Value, any Error>?
    private var continuation: CheckedContinuation<Value, any Error>?

    func resolve(_ result: Result<Value, any Error>) {
        guard !isResolved else { return }
        isResolved = true
        if let continuation {
            self.continuation = nil
            continuation.resume(with: result)
        } else {
            storedResult = result
        }
    }

    func value() async throws -> Value {
        if let storedResult {
            self.storedResult = nil
            return try storedResult.get()
        }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
        }
    }
}
