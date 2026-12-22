import Foundation

extension LiveParsePluginManager {
    func cookieSessionManager(for pluginId: String, function: String) -> PlatformSessionManager? {
        guard let manager = hostSessionManager, !Self.isCredentialManagementFunction(function),
              let manifest = try? resolveManifest(pluginId: pluginId).manifest,
              !Self.usesTokenCredentials(manifest) else { return nil }
        if let hooks = manifest.loginChallenge?.functions,
           [hooks.create, hooks.poll, hooks.cancel, hooks.submitVerification, hooks.resendVerification, hooks.push]
            .contains(function) { return nil }
        return manager
    }

    static func usesTokenCredentials(_ manifest: LiveParsePluginManifest) -> Bool {
        manifest.auth?.credentialKinds?.contains {
            ["token", "client_credentials", "oauth_device_code"].contains($0)
        } == true
    }

    private static func isCredentialManagementFunction(_ function: String) -> Bool {
        switch function.lowercased() {
        case "setcookie", "clearcookie", "setcredential", "clearcredential", "validatecredential",
             "getcredentialstatus", "refreshcredential", "startdevicelogin", "polldevicelogin",
             "canceldevicelogin", "refreshdevicecredential", "resetdeviceauth",
             "createloginchallenge", "pollloginchallenge", "cancelloginchallenge",
             "submitloginchallengeverification", "resendloginchallengeverification", "onloginchallengepush":
            return true
        default:
            return false
        }
    }

    enum CredentialRefreshResult: Sendable {
        case notImplemented, expired, unsupported, completed(uid: String?)
    }

    func callOptionalRefreshCredential(
        using lease: LiveParsePluginRuntimeLease, transactionId: String
    ) async throws -> CredentialRefreshResult {
        #if os(iOS)
        let platform = LoginChallengeHostPlatform.iOS
        #elseif os(tvOS)
        let platform = LoginChallengeHostPlatform.tvOS
        #else
        let platform = LoginChallengeHostPlatform.macOS
        #endif
        do {
            let result = try await performCall(
                pluginId: lease.pluginId, function: "refreshCredential",
                payload: ["transactionId": transactionId, "platform": platform.rawValue],
                sensitive: true, sensitiveConsolePolicy: .omitted, hostManagesCredentialVault: true,
                isolatedPlatformSession: nil, runtimeLease: lease
            ) as? [String: Any]
            switch (result?["state"] as? String)?.lowercased() {
            case "expired": return .expired
            case "unsupported": return .unsupported
            default:
                let uid = (result?["uid"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return .completed(uid: uid.flatMap { !$0.isEmpty && $0.count <= 256 ? $0 : nil })
            }
        } catch LiveParsePluginError.invalidReturnValue(let message) where message.contains("Missing function") {
            return .notImplemented
        } catch LiveParsePluginError.standardized(let error) where error.code == .authRequired {
            return .expired
        }
    }

    public func call(
        pluginId: String,
        function: String,
        payload: [String: Any] = [:],
        sensitive: Bool = false,
        hostManagesCredentialVault: Bool = false
    ) async throws -> Any {
        let deviceSnapshot: PlatformAPITokenVault.Snapshot?
        if await apiTokenVault.isEnabled, APITokenCallPolicy.functions.contains(function),
           try resolve(pluginId: pluginId).manifest.auth?.credentialKinds?.contains("oauth_device_code") == true,
           try await apiTokenVault.record(pluginId: pluginId)?.deviceCredential != nil {
            deviceSnapshot = try await deviceAuth.ensure(pluginId: pluginId, manager: self)
        } else { deviceSnapshot = nil }

        let cookieManager = cookieSessionManager(for: pluginId, function: function)
        await cookieManager?.ensureHydratedToRuntime(pluginId: pluginId)
        let before = cookieManager == nil ? nil : LiveParsePlatformSessionVault.session(for: pluginId)
        do {
            return try await performCall(
            pluginId: pluginId,
            function: function,
            payload: payload,
            sensitive: sensitive,
            sensitiveConsolePolicy: .omitted,
            hostManagesCredentialVault: hostManagesCredentialVault,
            isolatedPlatformSession: nil,
            runtimeLease: nil
        )
        } catch {
            if let cookieManager, let before, !before.cookie.isEmpty,
               case let LiveParsePluginError.standardized(value) = error, value.code == .authRequired,
               await cookieManager.renewSessionIfNeeded(
                   pluginId: pluginId, rejectedVaultRevision: before.revision,
                   pluginManager: self, postMetadataNotification: true
               ) {
                try Task.checkCancellation()
                return try await performCall(
                    pluginId: pluginId, function: function, payload: payload, sensitive: sensitive,
                    sensitiveConsolePolicy: .omitted, hostManagesCredentialVault: hostManagesCredentialVault,
                    isolatedPlatformSession: nil, runtimeLease: nil
                )
            }
            guard let deviceSnapshot, let credential = deviceSnapshot.record?.deviceCredential,
                  case let LiveParsePluginError.standardized(value) = error, value.code == .authRequired else { throw error }
            if PlatformDeviceAuthCoordinator.isReauth(error) {
                try await deviceAuth.reject(pluginId: pluginId, generation: deviceSnapshot.generation, manager: self)
                throw error
            }
            try await apiTokenVault.check(pluginId: pluginId, generation: deviceSnapshot.generation)
            _ = try await deviceAuth.ensure(pluginId: pluginId, manager: self, rejectedToken: credential.accessToken)
            do {
                return try await performCall(pluginId: pluginId, function: function, payload: payload,
                    sensitive: true, sensitiveConsolePolicy: .omitted, hostManagesCredentialVault: hostManagesCredentialVault,
                    isolatedPlatformSession: nil, runtimeLease: nil)
            } catch {
                if case let LiveParsePluginError.standardized(value) = error, value.code == .authRequired {
                    try await deviceAuth.reject(pluginId: pluginId, generation: deviceSnapshot.generation, manager: self)
                }
                throw error
            }
        }
    }

    private func performCall(
        pluginId: String,
        function: String,
        payload: [String: Any],
        sensitive: Bool,
        sensitiveConsolePolicy: SensitivePluginConsolePolicy,
        hostManagesCredentialVault: Bool,
        isolatedPlatformSession: LiveParsePlatformSession?,
        runtimeLease: LiveParsePluginRuntimeLease?
    ) async throws -> Any {
        if function == "setCookie" || function == "setCredential" {
            let (cookie, uid): (String, String?)
            if function == "setCredential" {
                (cookie, uid) = extractCredentialCookie(from: payload)
            } else {
                cookie = (payload["cookie"] as? String) ?? ""
                uid = payload["uid"] as? String
            }
            if !hostManagesCredentialVault {
                LiveParsePlatformSessionVault.update(platformId: pluginId, cookie: cookie, uid: uid)
                evict(pluginId: pluginId)
            }
            return ["ok": true, "managedByHost": true, "hasCookie": !cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty]
        }
        if function == "clearCookie" || function == "clearCredential" {
            if !hostManagesCredentialVault {
                LiveParsePlatformSessionVault.clear(platformId: pluginId)
                evict(pluginId: pluginId)
            }
            return ["ok": true, "managedByHost": true, "hasCookie": false]
        }

        if runtimeLease == nil, isolatedPlatformSession == nil,
           LiveParsePlatformSessionVault.session(for: pluginId) == nil {
            await hostSessionManager?.ensureHydratedToRuntime(pluginId: pluginId)
            try Task.checkCancellation()
        }
        var payload = payload
        let selectedPlugin = try runtimeLease?.plugin ?? resolve(pluginId: pluginId)
        let isVodEntryPoint = VodProtocol.entryPoints.contains(function)
        if isVodEntryPoint, !VodPluginPolicy.isSupported(selectedPlugin) {
            throw VodCatalogError.unsupportedPlugin
        }
        let requiresCacheRuntimeGate = runtimeLease == nil && isolatedPlatformSession == nil
        let tokenPlugin = Self.usesTokenCredentials(selectedPlugin.manifest)
        let tokenFeatureEnabled = await apiTokenVault.isEnabled
        let tokenEnabled = tokenPlugin && (isolatedPlatformSession != nil || tokenFeatureEnabled)
        var tokenSnapshot: PlatformAPITokenVault.Snapshot?
        if tokenEnabled, isolatedPlatformSession == nil {
            // Callers cannot override committed API credentials or send them to playback/danmaku.
            payload.removeValue(forKey: "apiToken")
            payload.removeValue(forKey: "clientId")
            payload.removeValue(forKey: "clientSecret")
            payload.removeValue(forKey: "credentialKind")
            payload.removeValue(forKey: "userId")
            payload.removeValue(forKey: "refreshToken")
            payload.removeValue(forKey: "accessToken")
            payload.removeValue(forKey: "credential")
            if APITokenCallPolicy.functions.contains(function) {
                let snapshot = try await apiTokenVault.snapshot(pluginId: pluginId)
                tokenSnapshot = snapshot
                if let record = snapshot.record {
                    for (key, value) in record.payload { payload[key] = value }
                }
            } else {
                tokenSnapshot = await apiTokenVault.generationSnapshot(pluginId: pluginId)
            }
        }

        // 开发者控制台关闭时完全跳过记录。收藏批量刷新会并发调用上百次，
        // 即使 UI 不展示，无条件写 @Observable entries 仍会造成主 actor 压力。
        let sensitivePluginCall = sensitive || isVodEntryPoint
            || tokenEnabled
            || Self.isSensitivePluginFunction(function)
            || Self.containsSensitiveConsoleValue(payload)
        let console = PluginConsoleService.shared
        let consoleEntryId: UUID?
        let consoleInvocationContext: PluginConsoleInvocationContext?
        let consoleEntryKind = Self.consoleEntryKind(function: function)
        let invocationTimestamp = Date()
        let invocationDiagnosticSessionID = console.diagnosticSessionID
        if console.isEnabled {
            // 敏感调用默认整段省略；登录挑战只输出宿主定义的字段白名单摘要。
            // 绝不对任意插件 JSON 做“猜测式”放行。
            let payloadStr: String
            if sensitivePluginCall {
                payloadStr = Self.sensitiveRequestSummary(
                    policy: sensitiveConsolePolicy,
                    payload: payload
                )
            } else {
                let consolePayload = Self.redactedLoginTransactionConsoleValue(payload)
                payloadStr = (try? String(
                    data: JSONSerialization.data(withJSONObject: consolePayload),
                    encoding: .utf8
                )) ?? "{}"
            }
            let entryId = await console.log(
                tag: pluginId,
                method: function,
                kind: consoleEntryKind,
                timestamp: invocationTimestamp,
                pluginVersion: selectedPlugin.manifest.version,
                diagnosticSessionID: invocationDiagnosticSessionID,
                operationID: SupportDiagnosticContext.operationID,
                captureCurrentDiagnosticSession: false
            )
            consoleEntryId = entryId
            consoleInvocationContext = await console.invocationContext(for: entryId)
            let recordedPayload = consoleEntryKind == .highFrequency
                    && consoleInvocationContext?.diagnosticSessionID != nil
                ? Self.highFrequencyRequestSummary(function: function, payload: payload)
                : payloadStr
            await console.updateRequestAsync(id: entryId, body: recordedPayload)
        } else {
            consoleEntryId = nil
            consoleInvocationContext = nil
        }
        let startTime = CFAbsoluteTimeGetCurrent()

        do {
            if let runtimeLease, runtimeLease.pluginId != pluginId {
                throw LiveParsePluginError.pluginNotFound(
                    "Runtime lease owner mismatch for \(pluginId)"
                )
            }

            let selected = selectedPlugin
            if requiresCacheRuntimeGate,
               !isCurrentRuntime(selected.runtime, pluginId: pluginId) {
                throw CancellationError()
            }
            let plugin: LiveParseLoadedPlugin
            if let isolatedPlatformSession {
                plugin = LiveParseLoadedPlugin(
                    manifest: selected.manifest,
                    rootDirectory: selected.rootDirectory,
                    location: selected.location,
                    runtime: JSRuntime(
                        pluginId: selected.manifest.pluginId,
                        session: session,
                        nativeStream: selected.manifest.nativeStream,
                        loginTransactionStore: .shared,
                        credentialDomains: selected.manifest.hostManagedCredentialDomains,
                        platformSessionOverride: isolatedPlatformSession,
                        logHandler: logHandler,
                        // Validation may read its isolated candidate for plugin-side signing.
                        isolatesRenewalCredentials: false
                    )
                )
            } else {
                plugin = selected
            }
            if sensitivePluginCall {
                await plugin.runtime.beginSensitiveLoggingSuppression(
                    apiTokenSession: tokenEnabled,
                    loginDiagnosticSecrets: tokenEnabled && isolatedPlatformSession != nil && function == "validateCredential"
                        ? [payload["apiToken"] as? String, payload["clientSecret"] as? String].compactMap { $0 } : []
                )
            }
            do {
                if let tokenSnapshot {
                    try await apiTokenVault.register(plugin.runtime, pluginId: pluginId, generation: tokenSnapshot.generation)
                }
                try await plugin.load()
                try Task.checkCancellation()
                if requiresCacheRuntimeGate,
                   !isCurrentRuntime(selected.runtime, pluginId: pluginId) {
                    throw CancellationError()
                }
                let result = try await plugin.runtime.callPluginFunction(
                    name: function,
                    payload: payload,
                    checkSynchronousException: tokenEnabled || plugin.runtime.isolatesRenewalCredentials,
                    consoleContext: consoleInvocationContext
                )
                try Task.checkCancellation()
                if tokenEnabled, !JSONSerialization.isValidJSONObject(result) {
                    throw LiveParsePluginError.invalidReturnValue("API 插件返回了无效响应。")
                }
                if tokenEnabled, isolatedPlatformSession != nil {
                    await plugin.runtime.retireCredentialGeneration()
                }
                if let tokenSnapshot {
                    try await apiTokenVault.check(pluginId: pluginId, generation: tokenSnapshot.generation)
                }
                if requiresCacheRuntimeGate,
                   !isCurrentRuntime(selected.runtime, pluginId: pluginId) {
                    throw CancellationError()
                }
                if sensitivePluginCall && !tokenEnabled && !plugin.runtime.isolatesRenewalCredentials {
                    await plugin.runtime.endSensitiveLoggingSuppression()
                }

                let elapsed = CFAbsoluteTimeGetCurrent() - startTime
#if DEBUG
                if case .loginChallenge = sensitiveConsolePolicy {
                    Logger.debug(
                        """
                        [PluginLogin][FUNCTION]
                        pluginId=\(pluginId)
                        function=\(function)
                        request=\(Self.sensitiveRequestSummary(policy: sensitiveConsolePolicy, payload: payload))
                        response=\(Self.sensitiveResponseSummary(policy: sensitiveConsolePolicy, value: result))
                        duration=\(String(format: "%.3f", elapsed))s
                        """,
                        category: .plugin
                    )
                }
#endif
                if let consoleEntryId {
                    let responseStr: String?
                    if sensitivePluginCall {
                        responseStr = Self.sensitiveResponseSummary(
                            policy: sensitiveConsolePolicy,
                            value: result
                        )
                    } else if consoleEntryKind == .highFrequency,
                              consoleInvocationContext?.diagnosticSessionID != nil {
                        responseStr = Self.highFrequencyResponseSummary(
                            function: function,
                            value: result
                        )
                    } else if consoleInvocationContext?.diagnosticSessionID != nil,
                              let string = result as? String {
                        // A string result may itself be the wire HTML/JSON text.
                        // Keep it verbatim for diagnostics instead of wrapping it
                        // as an escaped JSON string.
                        responseStr = Self.redactedMediaTransformConsoleText(string)
                    } else {
                        let consoleResult = Self.redactedLoginTransactionConsoleValue(result)
                        let serialized = (try? String(
                            data: JSONSerialization.data(
                                withJSONObject: consoleResult,
                                options: [.fragmentsAllowed]
                            ),
                            encoding: .utf8
                        ))
                        responseStr = consoleInvocationContext?.diagnosticSessionID == nil
                            ? serialized.map { String($0.prefix(2_000)) }
                            : serialized
                    }
                    await console.updateStatusAsync(
                        id: consoleEntryId,
                        status: .success,
                        duration: elapsed,
                        responseBody: responseStr
                    )
                }
                if requiresCacheRuntimeGate,
                   !isCurrentRuntime(selected.runtime, pluginId: pluginId) {
                    throw CancellationError()
                }
                return result
            } catch {
                if tokenEnabled, isolatedPlatformSession != nil {
                    await plugin.runtime.retireCredentialGeneration()
                }
                if sensitivePluginCall {
                    if error is CancellationError {
                        // A JavaScript Promise cannot be force-cancelled. Its
                        // late continuation could still print credential text,
                        // so leave the old runtime permanently muted and ensure
                        // future calls resolve a fresh runtime.
                        await plugin.runtime.abandonInFlightOperations()
                        evict(pluginId: pluginId, ifRuntime: plugin.runtime)
                    } else if !tokenEnabled && !plugin.runtime.isolatesRenewalCredentials {
                        await plugin.runtime.endSensitiveLoggingSuppression()
                    }
                }
                throw error
            }
        } catch {
            if requiresCacheRuntimeGate,
               !isCurrentRuntime(selectedPlugin.runtime, pluginId: pluginId) {
                throw CancellationError()
            }
            let elapsed = CFAbsoluteTimeGetCurrent() - startTime
#if DEBUG
            if case .loginChallenge = sensitiveConsolePolicy {
                Logger.debug(
                    """
                    [PluginLogin][FUNCTION][FAILURE]
                    pluginId=\(pluginId)
                    function=\(function)
                    request=\(Self.sensitiveRequestSummary(policy: sensitiveConsolePolicy, payload: payload))
                    error=\(Self.sensitiveErrorSummary(policy: sensitiveConsolePolicy, error: error))
                    duration=\(String(format: "%.3f", elapsed))s
                    """,
                    category: .plugin
                )
            }
#endif
            if let consoleEntryId {
                let errorMessage = consoleEntryKind == .highFrequency
                        && consoleInvocationContext?.diagnosticSessionID != nil
                        && !sensitivePluginCall
                    ? "High-frequency plugin call failed [details omitted]"
                    : sensitivePluginCall
                        ? Self.sensitiveErrorSummary(
                            policy: sensitiveConsolePolicy,
                            error: error
                        )
                        : error.localizedDescription
                await console.updateStatusAsync(
                    id: consoleEntryId,
                    status: .error,
                    duration: elapsed,
                    errorMessage: errorMessage
                )
            }
            if let tokenSnapshot, tokenSnapshot.record?.deviceCredential == nil, self === LiveParsePlugins.shared,
               case let LiveParsePluginError.standardized(value) = error, value.code == .authRequired {
                let reason = value.context["reason"] ?? ""
                if ["api_token_invalid", "api_token_expired", "api_token_revoked"].contains(reason) {
                    await PlatformAPITokenService.shared.recordUnavailable(
                        pluginId: pluginId, generation: tokenSnapshot.generation,
                        state: reason == "api_token_expired" ? "expired" : "invalid"
                    )
                }
            }
            throw tokenEnabled ? APITokenCallPolicy.safeError(error) : error
        }
    }

    public func callDecodable<T: Decodable>(
        pluginId: String,
        function: String,
        payload: [String: Any] = [:],
        sensitive: Bool = false,
        decoder: JSONDecoder = JSONDecoder()
    ) async throws -> T {
        do {
            let value = try await call(
                pluginId: pluginId,
                function: function,
                payload: payload,
                sensitive: sensitive
            )
            // The runtime maps null/undefined to NSNull. Allow it through JSON
            // serialization so JSONDecoder can report a typed decoding error
            // instead of Foundation raising an uncaught Objective-C exception.
            let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
            return try decoder.decode(T.self, from: data)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as LiveParsePluginError {
            throw error
        } catch let error as VodCatalogError {
            throw error
        } catch {
            throw LiveParsePluginError.invalidReturnValue(
                "Decoding \(String(describing: T.self)) failed in \(pluginId).\(function): \(error.localizedDescription)"
            )
        }
    }

    /// Validate an uncommitted credential in a short-lived runtime. Host
    /// Native `platform_cookie` and `cookieInject` requests in that runtime use
    /// the candidate; JavaScript cannot read it, and cached business runtimes
    /// continue to use only the canonical committed vault entry.
    func callDecodableUsingIsolatedCredential<T: Decodable>(
        pluginId: String,
        function: String,
        payload: [String: Any],
        cookie: String,
        uid: String?,
        runtimeLease: LiveParsePluginRuntimeLease? = nil,
        decoder: JSONDecoder = JSONDecoder()
    ) async throws -> T {
        let isolatedSession = LiveParsePlatformSession(
            cookie: cookie.trimmingCharacters(in: .whitespacesAndNewlines),
            uid: uid?.trimmingCharacters(in: .whitespacesAndNewlines),
            updatedAt: .now
        )
        do {
            let value = try await performCall(
                pluginId: pluginId,
                function: function,
                payload: payload,
                sensitive: true,
                sensitiveConsolePolicy: .omitted,
                hostManagesCredentialVault: true,
                isolatedPlatformSession: isolatedSession,
                runtimeLease: runtimeLease
            )
            let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
            return try decoder.decode(T.self, from: data)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as LiveParsePluginError {
            throw error
        } catch {
            throw LiveParsePluginError.invalidReturnValue(
                "Decoding \(String(describing: T.self)) failed in \(pluginId).\(function): \(error.localizedDescription)"
            )
        }
    }

    func callDecodable<T: Decodable>(
        using runtimeLease: LiveParsePluginRuntimeLease,
        function: String,
        payload: [String: Any],
        sensitive: Bool,
        sensitiveConsolePolicy: SensitivePluginConsolePolicy = .omitted,
        decoder: JSONDecoder = JSONDecoder()
    ) async throws -> T {
        do {
            let value = try await performCall(
                pluginId: runtimeLease.pluginId,
                function: function,
                payload: payload,
                sensitive: sensitive,
                sensitiveConsolePolicy: sensitiveConsolePolicy,
                // Challenge function names are manifest-controlled. They must
                // never trigger the manager's reserved credential mutators.
                hostManagesCredentialVault: true,
                isolatedPlatformSession: nil,
                runtimeLease: runtimeLease
            )
            let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
            return try decoder.decode(T.self, from: data)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as LiveParsePluginError {
            throw error
        } catch {
            throw LiveParsePluginError.invalidReturnValue(
                "Decoding \(String(describing: T.self)) failed in \(runtimeLease.pluginId).\(function): \(error.localizedDescription)"
            )
        }
    }

    private func extractCredentialCookie(from payload: [String: Any]) -> (String, String?) {
        // 支持 payload = { credential: { cookie, uid } } 或扁平 { cookie, uid }
        if let credential = payload["credential"] as? [String: Any] {
            let cookie = (credential["cookie"] as? String)
                ?? (credential["Cookie"] as? String)
                ?? ""
            let uid = credential["uid"] as? String
            return (cookie, uid)
        }
        if let cookie = payload["cookie"] as? String {
            return (cookie, payload["uid"] as? String)
        }
        return ("", nil)
    }
}
