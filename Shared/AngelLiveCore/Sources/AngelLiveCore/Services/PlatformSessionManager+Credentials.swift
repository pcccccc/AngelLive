import Foundation

extension PlatformSessionManager {
    @discardableResult
    public func loginWithCookie(
        pluginId: String,
        cookie: String,
        uid: String? = nil,
        liveType: String? = nil,
        source: PlatformSessionSource = .local,
        validateBeforeSave: Bool = true,
        /// 扫码等替换式登录应传 true：只有新凭据校验为 valid 才覆盖旧会话；
        /// expired/invalid/网络失败或任务取消都会恢复校验前的运行时凭据。
        preserveExistingSessionOnFailure: Bool = false,
        /// 旧网页登录为兼容历史插件允许 fail-open；扫码协议必须传 true，
        /// 只有 validateCredential 明确返回 state=valid 才能提交正式凭据。
        requireExplicitValid: Bool = false,
        /// Optional validation-only deadline. It ends before the durable save,
        /// so a timeout can restore the previous vault session without racing
        /// an already-committed login result.
        validationTimeout: Duration? = nil
    ) async -> PlatformSessionValidationResult {
        await loginWithCookie(
            pluginId: pluginId,
            cookie: cookie,
            uid: uid,
            liveType: liveType,
            source: source,
            validateBeforeSave: validateBeforeSave,
            preserveExistingSessionOnFailure: preserveExistingSessionOnFailure,
            requireExplicitValid: requireExplicitValid,
            validationTimeout: validationTimeout,
            runtimeLease: nil
        )
    }

    @discardableResult
    func loginWithCookie(
        pluginId: String,
        cookie: String,
        uid: String?,
        liveType: String?,
        source: PlatformSessionSource,
        validateBeforeSave: Bool,
        preserveExistingSessionOnFailure: Bool,
        requireExplicitValid: Bool,
        validationTimeout: Duration?,
        runtimeLease: LiveParsePluginRuntimeLease?
    ) async -> PlatformSessionValidationResult {
        let outcome = await performLoginWithCookie(
            pluginId: pluginId, cookie: cookie, uid: uid, liveType: liveType,
            source: source, validateBeforeSave: validateBeforeSave,
            preserveExistingSessionOnFailure: preserveExistingSessionOnFailure,
            requireExplicitValid: requireExplicitValid,
            validationTimeout: validationTimeout, runtimeLease: runtimeLease,
            expectedMetadataRevision: nil
        )
        switch outcome {
        case .completed(let result): return result
        case .stale: return .networkError("本地登录状态已变化")
        }
    }

    /// A retry of a user-authorized download must not overwrite a later logout
    /// or login. Validation and the final conditional commit share this actor.
    public func loginWithCookieIfUnchanged(
        pluginId: String,
        cookie: String,
        uid: String? = nil,
        liveType: String? = nil,
        source: PlatformSessionSource = .iCloud,
        expectedMetadataRevision: String
    ) async -> ConditionalSessionLoginResult {
        await performLoginWithCookie(
            pluginId: pluginId, cookie: cookie, uid: uid, liveType: liveType,
            source: source, validateBeforeSave: true,
            preserveExistingSessionOnFailure: true, requireExplicitValid: false,
            validationTimeout: nil, runtimeLease: nil,
            expectedMetadataRevision: expectedMetadataRevision
        )
    }

    private func performLoginWithCookie(
        pluginId: String,
        cookie: String,
        uid: String?,
        liveType: String?,
        source: PlatformSessionSource,
        validateBeforeSave: Bool,
        preserveExistingSessionOnFailure: Bool,
        requireExplicitValid: Bool,
        validationTimeout: Duration?,
        runtimeLease: LiveParsePluginRuntimeLease?,
        expectedMetadataRevision: String?
    ) async -> ConditionalSessionLoginResult {
        if let expectedMetadataRevision,
           metadataRevision(pluginId: pluginId) != expectedMetadataRevision {
            return .stale
        }
        let normalizedCookie = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        let cookieLength = normalizedCookie.count
        guard !normalizedCookie.isEmpty else {
            // 空输入不是一次候选登录，不能让它 supersede 正在校验的事务。
            let entryId = await MainActor.run {
                PluginConsoleService.shared.log(tag: "Credential", method: "login", status: .loading)
            }
            await PluginConsoleService.shared.updateRequestAsync(
                id: entryId,
                body: "pluginId: \(pluginId)\ncookieLength: 0"
            )
            await Self.finishCredentialEntry(
                id: entryId,
                start: Date(),
                status: .error,
                errorMessage: "Cookie 为空"
            )
            return .completed(.invalid(reason: "Cookie 为空"))
        }

        // 必须在第一个 await 之前登记。actor 方法可重入，较新的登录应使较旧
        // 校验结果失效，避免迟到结果覆盖用户刚完成的另一条登录/同步操作。
        let attempt = beginLoginAttempt(pluginId: pluginId)
        let acquisitionClock = ContinuousClock()
        let acquisitionStartedAt = acquisitionClock.now
        do {
            try await acquireCredentialOperation(
                for: attempt.pluginKey,
                timeout: validationTimeout
            )
        } catch is CancellationError {
            restoreAndFinishLoginAttemptIfCurrent(
                attempt,
                shouldRestore: preserveExistingSessionOnFailure
            )
            return cancelledLoginResult(pluginId: pluginId, expectedRevision: expectedMetadataRevision)
        } catch {
            restoreAndFinishLoginAttemptIfCurrent(
                attempt,
                shouldRestore: preserveExistingSessionOnFailure
            )
            return .completed(.networkError("扫码凭据校验超时"))
        }
        defer { releaseCredentialOperation(for: attempt.pluginKey) }
        let remainingValidationTimeout: Duration?
        if let validationTimeout {
            let elapsed = acquisitionStartedAt.duration(to: acquisitionClock.now)
            let remaining = validationTimeout - elapsed
            guard remaining > .zero else {
                restoreAndFinishLoginAttemptIfCurrent(
                    attempt,
                    shouldRestore: preserveExistingSessionOnFailure
                )
                return .completed(.networkError("扫码凭据校验超时"))
            }
            remainingValidationTimeout = remaining
        } else {
            remainingValidationTimeout = nil
        }
        let consoleEntryId = await MainActor.run {
            PluginConsoleService.shared.log(tag: "Credential", method: "login", status: .loading)
        }
        let consoleStart = Date()
        await PluginConsoleService.shared.updateRequestAsync(
            id: consoleEntryId,
            body: """
            pluginId: \(pluginId)
            hasUID: \(uid?.isEmpty == false)
            liveType: \(liveType ?? "-")
            source: \(source)
            validateBeforeSave: \(validateBeforeSave)
            cookieLength: \(cookieLength)
            """
        )
        guard isCurrentLoginAttempt(attempt), !Task.isCancelled else {
            restoreAndFinishLoginAttemptIfCurrent(
                attempt,
                shouldRestore: preserveExistingSessionOnFailure
            )
            await Self.finishCredentialEntry(
                id: consoleEntryId,
                start: consoleStart,
                status: .error,
                errorMessage: "登录已取消或被新的操作替代"
            )
            return cancelledLoginResult(pluginId: pluginId, expectedRevision: expectedMetadataRevision)
        }

        let validationResult: PlatformSessionValidationResult
        if validateBeforeSave {
            if let remainingValidationTimeout {
                validationResult = await validateCookie(
                    pluginId: pluginId,
                    cookie: normalizedCookie,
                    uid: uid,
                    useIsolatedCredential: true,
                    runtimeLease: runtimeLease,
                    requireExplicitValid: requireExplicitValid,
                    timeout: remainingValidationTimeout
                )
            } else {
                validationResult = await validateCookie(
                    pluginId: pluginId,
                    cookie: normalizedCookie,
                    uid: uid,
                    useIsolatedCredential: true,
                    runtimeLease: runtimeLease,
                    requireExplicitValid: requireExplicitValid
                )
            }
        } else {
            validationResult = .valid
        }

        // 校验可能忽略协作式取消。持久化前必须重新检查，且下面直到
        // updateSession 之间没有 suspension point，避免已取消扫码覆盖旧账号。
        guard isCurrentLoginAttempt(attempt), !Task.isCancelled,
              expectedMetadataRevision == nil || metadataRevision(pluginId: pluginId) == expectedMetadataRevision else {
            restoreAndFinishLoginAttemptIfCurrent(
                attempt,
                shouldRestore: preserveExistingSessionOnFailure
            )
            await Self.finishCredentialEntry(
                id: consoleEntryId,
                start: consoleStart,
                status: .error,
                errorMessage: "登录已取消或被新的操作替代"
            )
            return cancelledLoginResult(pluginId: pluginId, expectedRevision: expectedMetadataRevision)
        }

        var committedResult = validationResult
        switch validationResult {
        case .valid:
            let sessionData = PlatformSessionData(
                cookie: normalizedCookie,
                uid: uid,
                source: source,
                state: .authenticated,
                liveType: liveType
            )
            do {
                try persistSession(pluginId: pluginId, data: sessionData)
            } catch {
                restoreVaultSession(for: attempt)
                committedResult = .invalid(reason: "无法安全保存登录凭据")
            }
        case .expired:
            if preserveExistingSessionOnFailure {
                restoreVaultSession(for: attempt)
            } else {
                let sessionData = PlatformSessionData(
                    cookie: normalizedCookie,
                    uid: uid,
                    source: source,
                    state: .expired,
                    liveType: liveType
                )
                do {
                    try persistSession(pluginId: pluginId, data: sessionData)
                } catch {
                    restoreVaultSession(for: attempt)
                    committedResult = .invalid(reason: "无法安全保存登录凭据")
                }
            }
        case .invalid, .networkError:
            if preserveExistingSessionOnFailure {
                restoreVaultSession(for: attempt)
            }
        }
        finishLoginAttemptIfCurrent(attempt)

        let consoleSummary = Self.credentialDescription(for: committedResult)
        let consoleStatus: PluginConsoleEntryStatus
        switch committedResult {
        case .valid, .expired:
            consoleStatus = .success
        case .invalid, .networkError:
            consoleStatus = .error
        }
        await Self.finishCredentialEntry(
            id: consoleEntryId,
            start: consoleStart,
            status: consoleStatus,
            responseBody: consoleStatus == .success ? consoleSummary : nil,
            errorMessage: consoleStatus == .error ? consoleSummary : nil
        )

        return .completed(committedResult)
    }

    private func cancelledLoginResult(
        pluginId: String,
        expectedRevision: String?
    ) -> ConditionalSessionLoginResult {
        if let expectedRevision, metadataRevision(pluginId: pluginId) != expectedRevision {
            return .stale
        }
        return .completed(.networkError("登录已取消或被新的操作替代"))
    }

    public func validateSession(pluginId: String) async -> PlatformSessionValidationResult {
        await validateSession(pluginId: pluginId, pluginManager: LiveParsePlugins.shared)
    }

    func validateSession(
        pluginId: String, pluginManager: LiveParsePluginManager
    ) async -> PlatformSessionValidationResult {
        let pluginKey = LiveParsePlatformSessionVault.canonicalPlatformId(pluginId)
        do {
            try await acquireCredentialOperation(for: pluginKey, timeout: .seconds(30))
        } catch is CancellationError {
            return .networkError("凭据校验已取消")
        } catch {
            return .networkError("凭据校验等待超时")
        }
        defer { releaseCredentialOperation(for: pluginKey) }
        let consoleEntryId = await MainActor.run {
            PluginConsoleService.shared.log(tag: "Credential", method: "validate", status: .loading)
        }
        let consoleStart = Date()
        await PluginConsoleService.shared.updateRequestAsync(id: consoleEntryId, body: "pluginId: \(pluginId)")
        guard let session = getSession(pluginId: pluginId),
              let cookie = session.cookie,
              !cookie.isEmpty else {
            await Self.finishCredentialEntry(
                id: consoleEntryId,
                start: consoleStart,
                status: .error,
                errorMessage: "本地无有效会话"
            )
            return .invalid(reason: "Cookie 为空")
        }

        var result = await validateCookie(
            pluginId: pluginId,
            cookie: cookie,
            uid: session.uid,
            useIsolatedCredential: false,
            runtimeLease: nil,
            requireExplicitValid: false,
            pluginManager: pluginManager,
            timeout: .seconds(30)
        )
        if case .expired = result, await renewSessionLocked(
            pluginId: pluginId, rejectedVaultRevision: nil,
            pluginManager: pluginManager, postMetadataNotification: true
        ) {
            result = .valid
        }
        let summary = Self.credentialDescription(for: result)
        let consoleStatus: PluginConsoleEntryStatus
        switch result {
        case .valid, .expired:
            consoleStatus = .success
        case .invalid, .networkError:
            consoleStatus = .error
        }
        await Self.finishCredentialEntry(
            id: consoleEntryId,
            start: consoleStart,
            status: consoleStatus,
            responseBody: consoleStatus == .success ? summary : nil,
            errorMessage: consoleStatus == .error ? summary : nil
        )
        return result
    }

    private static func credentialDescription(for result: PlatformSessionValidationResult) -> String {
        switch result {
        case .valid:
            return "valid"
        case .expired:
            return "expired"
        case .invalid:
            return "invalid"
        case .networkError:
            return "networkError"
        }
    }

    private static func finishCredentialEntry(
        id: UUID,
        start: Date,
        status: PluginConsoleEntryStatus,
        responseBody: String? = nil,
        errorMessage: String? = nil
    ) async {
        let duration = Date().timeIntervalSince(start)
        await PluginConsoleService.shared.updateStatusAsync(
            id: id,
            status: status,
            duration: duration,
            responseBody: responseBody,
            errorMessage: errorMessage
        )
    }

    /// 调用插件 `validateCredential`，返回完整的 CredentialStatus（含 userId / userName / message / state）。
    /// 与 `validateSession` 的区别：后者把插件返回值归一化成 valid/expired/invalid/networkError，丢掉 userName。
    /// UI 需要展示昵称时用这个。
    public func fetchCredentialStatus(pluginId: String) async -> CredentialStatus? {
        await fetchCredentialStatus(pluginId: pluginId, pluginManager: LiveParsePlugins.shared)
    }

    func fetchCredentialStatus(pluginId: String, pluginManager: LiveParsePluginManager) async -> CredentialStatus? {
        let pluginKey = LiveParsePlatformSessionVault.canonicalPlatformId(pluginId)
        do {
            try await acquireCredentialOperation(for: pluginKey, timeout: .seconds(5))
        } catch {
            return nil
        }
        defer { releaseCredentialOperation(for: pluginKey) }
        guard let session = getSession(pluginId: pluginId),
              let cookie = session.cookie,
              !cookie.isEmpty else {
            return nil
        }

        LiveParsePlatformSessionVault.update(platformId: pluginId, cookie: cookie, uid: session.uid)

        let status = await Self.fetchCredentialStatusFromPlugin(pluginId: pluginId, pluginManager: pluginManager)
        if status?.state.lowercased() == "expired", await renewSessionLocked(
            pluginId: pluginId, rejectedVaultRevision: nil,
            pluginManager: pluginManager, postMetadataNotification: true
        ) {
            return await Self.fetchCredentialStatusFromPlugin(pluginId: pluginId, pluginManager: pluginManager)
        }
        return status
    }

    private static func fetchCredentialStatusFromPlugin(
        pluginId: String, pluginManager: LiveParsePluginManager
    ) async -> CredentialStatus? {
        try? await AsyncDeadline.run(timeout: .seconds(5)) {
            try await pluginManager.callDecodable(
                pluginId: pluginId, function: "validateCredential", payload: ["credentialAvailable": true]
            )
        }
    }

    // MARK: - 插件驱动的凭证校验

    private func validateCookie(
        pluginId: String,
        cookie: String,
        uid: String?,
        useIsolatedCredential: Bool,
        runtimeLease: LiveParsePluginRuntimeLease?,
        requireExplicitValid: Bool,
        pluginManager: LiveParsePluginManager = LiveParsePlugins.shared
    ) async -> PlatformSessionValidationResult {
        // Validation receives only a capability hint. For an isolated QR
        // candidate, `cookie` is supplied to JSRuntime as native-only state and
        // can be consumed solely by Host.http's protected credential modes.
        let payload: [String: Any] = ["credentialAvailable": true]

        do {
            let status: CredentialStatus
            if useIsolatedCredential {
                status = try await pluginManager.callDecodableUsingIsolatedCredential(
                    pluginId: pluginId,
                    function: "validateCredential",
                    payload: payload,
                    cookie: cookie,
                    uid: uid,
                    runtimeLease: runtimeLease
                )
            } else {
                // This is an already-persisted session. A no-op update keeps
                // its bridge revision stable while making cold-start runtime
                // validation compatible with platform_cookie plugins.
                LiveParsePlatformSessionVault.update(
                    platformId: pluginId,
                    cookie: cookie,
                    uid: uid
                )
                status = try await pluginManager.callDecodable(
                    pluginId: pluginId,
                    function: "validateCredential",
                    payload: payload
                )
            }
            return mapStatus(
                status,
                cookieFallback: cookie,
                requireExplicitValid: requireExplicitValid
            )
        } catch let error as LiveParsePluginError {
            switch error {
            case .pluginNotFound:
                // 插件尚未安装：cookie 暂无法校验，但保留本地会话（下次插件就绪再复验）。
                return requireExplicitValid
                    ? .invalid(reason: "插件不可用，无法明确校验扫码凭据")
                    : .valid
            case .jsException(let message), .invalidReturnValue(let message), .invalidManifest(let message):
                if message.lowercased().contains("network") {
                    return .networkError(requireExplicitValid ? "扫码凭据校验网络失败" : message)
                }
                // JS 未实现 validateCredential / 返回异常：按未知处理，不阻断登录。
                return requireExplicitValid
                    ? .invalid(reason: "插件未明确确认扫码凭据有效")
                    : .valid
            case .standardized(let std):
                switch std.code {
                case .network, .timeout:
                    return .networkError(requireExplicitValid ? "扫码凭据校验网络失败" : std.message)
                case .authRequired:
                    return .expired
                case .blocked:
                    return .invalid(reason: requireExplicitValid ? "扫码凭据校验被平台拒绝" : std.message)
                default:
                    return requireExplicitValid
                        ? .invalid(reason: "插件未明确确认扫码凭据有效")
                        : .valid
                }
            default:
                return .networkError(requireExplicitValid ? "扫码凭据校验失败" : error.localizedDescription)
            }
        } catch {
            return .networkError(requireExplicitValid ? "扫码凭据校验失败" : error.localizedDescription)
        }
    }

    private struct CookieValidationTimeoutError: Error {}

    func validateCookie(
        pluginId: String,
        cookie: String,
        uid: String?,
        useIsolatedCredential: Bool,
        runtimeLease: LiveParsePluginRuntimeLease?,
        requireExplicitValid: Bool,
        pluginManager: LiveParsePluginManager = LiveParsePlugins.shared,
        timeout: Duration
    ) async -> PlatformSessionValidationResult {
        do {
            return try await AsyncDeadline.run(
                timeout: timeout,
                timeoutError: CookieValidationTimeoutError()
            ) {
                await self.validateCookie(
                    pluginId: pluginId,
                    cookie: cookie,
                    uid: uid,
                    useIsolatedCredential: useIsolatedCredential,
                    runtimeLease: runtimeLease,
                    requireExplicitValid: requireExplicitValid,
                    pluginManager: pluginManager
                )
            }
        } catch is CancellationError {
            return .networkError("扫码凭据校验已取消")
        } catch is CookieValidationTimeoutError {
            return .networkError("扫码凭据校验超时")
        } catch {
            return .networkError("扫码凭据校验失败")
        }
    }

    func mapStatus(
        _ status: CredentialStatus,
        cookieFallback: String,
        requireExplicitValid: Bool
    ) -> PlatformSessionValidationResult {
        switch status.state.lowercased() {
        case "valid":
            return .valid
        case "expired":
            return .expired
        case "invalid", "missing", "risk_control":
            return .invalid(reason: requireExplicitValid ? "扫码凭据校验失败" : (status.message ?? status.state))
        case "unknown":
            // 插件无法判定：只要 cookie 非空就暂按有效处理（由上层业务 401 触发再登录）。
            if requireExplicitValid {
                return .invalid(reason: "插件未明确确认扫码凭据有效")
            }
            return cookieFallback.isEmpty ? .invalid(reason: "Cookie 为空") : .valid
        default:
            return requireExplicitValid
                ? .invalid(reason: "插件返回未知凭据状态")
                : .valid
        }
    }
}
