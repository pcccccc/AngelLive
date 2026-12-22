import Foundation
@preconcurrency import JavaScriptCore

extension JSRuntime {
    // MARK: - Console

    func configureConsole(in context: JSContext, logHandler: LogHandler?) {
        let console = JSValue(newObjectIn: context)
        let log: @convention(block) (JSValue) -> Void = { [weak self, logHandler] value in
            guard self?.sensitiveLoggingDepth == 0 else { return }
            logHandler?(value.toString() ?? "")
        }
        console?.setObject(log, forKeyedSubscript: "log" as NSString)
        console?.setObject(log, forKeyedSubscript: "error" as NSString)
        context.setObject(console, forKeyedSubscript: "console" as NSString)
    }

    static func configureExceptionHandler(in context: JSContext) {
        context.exceptionHandler = { _, exception in
            _ = exception
        }
    }

    static func exceptionSnapshot(from exception: JSValue) -> LiveParseJSExceptionSnapshot {
        func stringProperty(_ name: String) -> String? {
            guard let value = exception.forProperty(name),
                  !value.isUndefined,
                  !value.isNull else { return nil }
            return value.toString()
        }
        func intProperty(_ names: [String]) -> Int? {
            for name in names {
                guard let value = exception.forProperty(name),
                      !value.isUndefined,
                      !value.isNull else { continue }
                return Int(value.toInt32())
            }
            return nil
        }

        return LiveParseJSExceptionSnapshot(
            name: stringProperty("name"),
            message: stringProperty("message") ?? exception.toString() ?? "<unknown>",
            stack: stringProperty("stack"),
            sourceURL: stringProperty("sourceURL") ?? stringProperty("fileName"),
            line: intProperty(["line", "lineNumber"]),
            column: intProperty(["column", "columnNumber"])
        )
    }

    // MARK: - Session Bridge

    struct HostPromiseCallback {
        let resolve: JSValue
        let reject: JSValue
    }

    func configureHostSession(in context: JSContext) {
        // Some platform login/signing implementations must read the complete
        // Cookie header while building their own signature. Keep the legacy
        // synchronous API, but scope it to this runtime's plugin identity so a
        // plugin cannot inspect another platform's credential. Isolated login
        // validation runtimes read their candidate override, never the
        // concurrently committed vault value.
        let getCookieHeaderBlock: @convention(block) (String) -> String = {
            [pluginId, platformSessionOverride, isolatesRenewalCredentials] requestedPlatformId in
            guard !isolatesRenewalCredentials else { return "" }
            let owner = LiveParsePlatformSessionVault.canonicalPlatformId(pluginId)
            let requested = requestedPlatformId.trimmingCharacters(in: .whitespacesAndNewlines)
            let target = requested.isEmpty
                ? owner
                : LiveParsePlatformSessionVault.canonicalPlatformId(requested)
            guard !owner.isEmpty, target == owner else { return "" }
            return LiveParsePlatformSessionVault.mergedCookieHeader(
                for: owner,
                sessionOverride: platformSessionOverride
            ) ?? ""
        }
        context.setObject(
            getCookieHeaderBlock,
            forKeyedSubscript: "__lp_host_session_get_cookie_header" as NSString
        )

        let seedTransactionCookiesBlock: @convention(block) (String, String, String, JSValue, JSValue) -> Void = {
            [weak self] transactionId, cookiesJSON, scopeJSON, resolve, reject in
            guard let self else {
                reject.call(withArguments: ["Login transaction runtime released"])
                return
            }

            let cookiesObject = Self.jsonObject(from: cookiesJSON)
            let cookies = cookiesObject.reduce(into: [String: String]()) { result, item in
                if let string = item.value as? String {
                    result[item.key] = string
                } else if let number = item.value as? NSNumber {
                    result[item.key] = number.stringValue
                }
            }
            let scope = Self.jsonObject(from: scopeJSON)
            let domain = (scope["domain"] as? String) ?? ""
            let path = (scope["path"] as? String) ?? "/"
            let secure = (scope["secure"] as? Bool) ?? false

            let callbackID = UUID()
            self.registerHostSessionCallback(HostPromiseCallback(resolve: resolve, reject: reject), id: callbackID)
            let store = self.loginTransactionStore
            let pluginId = self.pluginId
            Task { [weak self] in
                let result: Result<Void, LoginTransactionError>
                do {
                    try await store.seed(
                        pluginId: pluginId,
                        transactionId: transactionId,
                        cookies: cookies,
                        domain: domain,
                        path: path,
                        secure: secure
                    )
                    result = .success(())
                } catch let error as LoginTransactionError {
                    result = .failure(error)
                } catch {
                    result = .failure(.notFound)
                }
                self?.enqueueOnRuntimeQueue { [weak self] in
                    self?.finishHostSessionSeed(callbackID: callbackID, result: result)
                }
            }
        }
        context.setObject(
            seedTransactionCookiesBlock,
            forKeyedSubscript: "__lp_host_session_seed_transaction_cookies" as NSString
        )
    }

    /// Must run on the JavaScriptCore queue.
    private func finishHostSessionSeed(
        callbackID: UUID,
        result: Result<Void, LoginTransactionError>
    ) {
        guard let callback = takeHostSessionCallback(id: callbackID) else { return }
        switch result {
        case .success:
            callback.resolve.call(withArguments: [])
        case .failure(let error):
            callback.reject.call(withArguments: [error.localizedDescription])
        }
        drainHostPromiseJobs()
    }

    private static func jsonObject(from string: String) -> [String: Any] {
        guard let data = string.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return object
    }

    // MARK: - Native Stream Bridge

    func configureHostNativeStream(in context: JSContext) {
        let resolveNativeStream: @convention(block) (String, JSValue, JSValue) -> Void = {
            [weak context, weak self] optionsJSON, resolve, reject in
            guard let self, HostWebSocketRegistry.isActive(owner: self.hostWebSocketOwner) else {
                reject.call(withArguments: ["Native stream runtime released"])
                context?.evaluateScript("void(0)")
                return
            }

            let callbackID = UUID()
            self.registerHostNativeStreamCallback(HostPromiseCallback(resolve: resolve, reject: reject), id: callbackID)
            let declaration = self.nativeStream
            Task { [weak self] in
                let result: Result<String, Error>
                do {
                    let streamInfo = try await NativeStreamBridge.resolve(
                        options: Self.jsonObject(from: optionsJSON),
                        declaration: declaration
                    )
                    do {
                        result = .success(try Self.jsonString(from: streamInfo))
                    } catch {
                        throw LiveParsePluginError.invalidReturnValue(
                            "Native stream serialize failed: \(error.localizedDescription)"
                        )
                    }
                } catch {
                    result = .failure(error)
                }
                self?.enqueueOnRuntimeQueue { [weak self] in
                    guard let self,
                          let callback = self.takeHostNativeStreamCallback(id: callbackID),
                          HostWebSocketRegistry.isActive(owner: self.hostWebSocketOwner) else { return }
                    switch result {
                    case .success(let json):
                        callback.resolve.call(withArguments: [json])
                    case .failure(let error):
                        callback.reject.call(withArguments: [error.localizedDescription])
                    }
                    self.drainHostPromiseJobs()
                }
            }
        }

        context.setObject(resolveNativeStream, forKeyedSubscript: "__lp_host_native_stream_resolve" as NSString)
    }

    private static func jsonString(from object: Any) throws -> String {
        guard JSONSerialization.isValidJSONObject(object) else {
            throw NSError(
                domain: "LiveParse.JSRuntime",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "object is not JSON serializable"]
            )
        }
        let jsonData = try JSONSerialization.data(withJSONObject: object)
        return String(data: jsonData, encoding: .utf8) ?? "{}"
    }
}
