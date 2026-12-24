import Foundation
@preconcurrency import JavaScriptCore

/// 一次性所有权转移盒 —— **本文件私有,用途只有一个**:把插件调用的 `payload`
/// 从调用方隔离域搬进 JSContext 所在的串行队列。
///
/// ## 为什么需要逃生舱
///
/// `[String: Any]` 不是 `Sendable`(`Any` 可能装引用类型),而 `JSValue(object:)`
/// 必须在 JSContext 的队列上构造,payload 无法避免跨隔离域。
///
/// ## 为什么不用别的办法
///
/// - **`sending` 修饰符**:实测会沿调用链向上传播,`LiveParsePluginManager.call` /
///   `callDecodable`、`PluginJSDanmakuDriver.call`、`LiveParsePluginUpdater`、
///   `LiveParseJSPlatformManager` 逐个被要求标注,公开 API 被污染,
///   且警告总数不降反升(13 → 16),JSRuntime 内部那条始终未清。已回退,见 commit 30a0b41。
/// - **跨域前 JSON 序列化**:`JSValue(object:)` 能桥接 `Date` 等
///   `JSONSerialization` 会拒绝的类型。现有代码对 payload 序列化用的是 `try?`,
///   说明 payload 不保证 JSON 安全,改走 JSON 会把「容忍失败」变成「抛错」,
///   属运行时行为变更。
///
/// ## 安全依据
///
/// `Dictionary` 是值类型,传参即拷贝(COW),调用方后续修改不会影响盒内的值。
/// 残余风险仅在于 `Any` 内部可能嵌有引用类型;插件 payload 按契约只含
/// 字符串/数字/布尔/嵌套字典与数组,不含共享可变对象。
///
/// **不要把这个类型挪出本文件或用于其他场景。**
private struct PluginPayloadTransferBox: @unchecked Sendable {
    let value: [String: Any]
}

/// A task may be cancelled while JavaScriptCore is evaluating a function or
/// waiting for a Promise that the plugin never settles. Keep continuation
/// completion one-shot and cancellation-aware without moving JSValue objects
/// off the runtime's serial queue.
private final class PluginCallCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Any, Error>?
    private var completed = false

    var isCompleted: Bool {
        lock.withLock { completed }
    }

    func install(_ continuation: CheckedContinuation<Any, Error>) {
        let wasCancelled = lock.withLock { () -> Bool in
            if completed { return true }
            self.continuation = continuation
            return false
        }
        if wasCancelled { continuation.resume(throwing: CancellationError()) }
    }

    func resume(returning value: sending Any) {
        let continuation = lock.withLock { () -> CheckedContinuation<Any, Error>? in
            guard !completed else { return nil }
            completed = true
            let continuation = self.continuation
            self.continuation = nil
            return continuation
        }
        continuation?.resume(returning: value)
    }

    func resume(throwing error: Error) {
        let continuation = lock.withLock { () -> CheckedContinuation<Any, Error>? in
            guard !completed else { return nil }
            completed = true
            let continuation = self.continuation
            self.continuation = nil
            return continuation
        }
        continuation?.resume(throwing: error)
    }

    func cancel() {
        resume(throwing: CancellationError())
    }
}

private final class PluginEvaluationCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var completed = false

    var isCompleted: Bool {
        lock.withLock { completed }
    }

    func install(_ continuation: CheckedContinuation<Void, Error>) {
        let wasCancelled = lock.withLock { () -> Bool in
            if completed { return true }
            self.continuation = continuation
            return false
        }
        if wasCancelled { continuation.resume(throwing: CancellationError()) }
    }

    func resume() {
        takeContinuation()?.resume()
    }

    func resume(throwing error: Error) {
        takeContinuation()?.resume(throwing: error)
    }

    func cancel() {
        resume(throwing: CancellationError())
    }

    private func takeContinuation() -> CheckedContinuation<Void, Error>? {
        lock.withLock {
            guard !completed else { return nil }
            completed = true
            let continuation = self.continuation
            self.continuation = nil
            return continuation
        }
    }
}

public final class JSRuntime: @unchecked Sendable {
    public typealias LogHandler = @Sendable (String) -> Void

    private struct PendingPromiseCall {
        let globalKey: String
        let completion: PluginCallCompletion
        let consoleContext: PluginConsoleInvocationContext?
    }

    public static let supportedAPIVersion = 1

    private let queue: DispatchQueue
    private let context: JSContext
    let pluginId: String
    let session: URLSession
    let console: PluginConsoleService
    let nativeStream: ManifestNativeStream?
    let httpFlightCoordinator: PluginHTTPFlightCoordinator
    let loginTransactionStore: LoginTransactionStore
    let hostWebSocketOwner: UUID
    /// Manifest-declared platform hosts that may receive a committed or
    /// isolated credential through native Host.http injection.
    let credentialDomains: [String]
    /// An isolated candidate credential used only by this runtime. Login
    /// validation uses a short-lived runtime so an unconfirmed Cookie never
    /// enters the canonical vault observed by concurrent business calls.
    let platformSessionOverride: LiveParsePlatformSession?
    /// 只允许在 `queue` 上读写。敏感插件调用执行期间，JS console 与
    /// runtime 异常日志都静默，防止插件把 Cookie/token 拼进任意字符串。
    private(set) var sensitiveLoggingDepth = 0
    private(set) var apiTokenSession = false
    private(set) var deviceAuthSession = false
    /// Set only on the isolated runtime for manual API credential validation.
    private(set) var loginDiagnosticSecrets: [String] = []
    private(set) var credentialRetired = false
    var hostWebSocketHandlers: [String: JSValue] = [:]
    /// 只允许在 `queue` 上读写；JSValue 永不跨出 JavaScriptCore 串行队列。
    private var hostHTTPCallbacks: [UUID: HostHTTPCallback] = [:]
    /// Retain cancellable host request tasks until their matching JS callback
    /// is finished. An evicted sensitive runtime must not keep network work
    /// alive and deliver a late credential-bearing response.
    private var hostHTTPTasks: [UUID: Task<Void, Never>] = [:]
    /// 只允许在 `queue` 上读写；actor 任务仅携带 UUID 回到该队列。
    private var hostSessionCallbacks: [UUID: HostPromiseCallback] = [:]
    private var hostNativeStreamCallbacks: [UUID: HostPromiseCallback] = [:]
    /// 只允许在 `queue` 上读写。Promise 的 JS reaction 只捕获 call id；
    /// Swift continuation 在取消时会从这里移除，避免永不 settle 的插件
    /// Promise 永久保留 continuation 和敏感调用生命周期。
    private var pendingPromiseCalls: [String: PendingPromiseCall] = [:]
#if DEBUG
    /// Deterministic test barrier resumed on the JavaScriptCore queue when a
    /// plugin Promise has been registered. This avoids timing-based polling.
    private var pendingPromiseCallWaitersForTesting: [(minimumCount: Int, continuation: CheckedContinuation<Void, Never>)] = []
#endif
    /// 仅在插件函数的同步 invoke 区间非空。异步 Promise reaction 不冒充
    /// 精确上下文，而是从 pendingPromiseCalls 生成候选集合。
    private(set) var currentInvocationContext: PluginConsoleInvocationContext?
    /// 异常先在 JSContext 队列提取为值类型，再由等待该调用的 Swift task
    /// 消费；JSValue 永不跨队列。
    private var exceptionSnapshotsByCallID: [String: LiveParseJSExceptionSnapshot] = [:]

    typealias SlidingCookieRotation = @Sendable (String, String, [String: String], Set<String>) async -> Void
    let onSlidingCookieRotation: SlidingCookieRotation?
    let isolatesRenewalCredentials: Bool

    public convenience init(
        pluginId: String,
        session: URLSession = .shared,
        nativeStream: ManifestNativeStream? = nil,
        loginTransactionStore: LoginTransactionStore = .shared,
        credentialDomains: [String] = [],
        logHandler: LogHandler? = nil
    ) {
        self.init(
            pluginId: pluginId,
            session: session,
            nativeStream: nativeStream,
            loginTransactionStore: loginTransactionStore,
            credentialDomains: credentialDomains,
            platformSessionOverride: nil,
            logHandler: logHandler
        )
    }

    init(
        pluginId: String,
        session: URLSession,
        nativeStream: ManifestNativeStream?,
        loginTransactionStore: LoginTransactionStore,
        credentialDomains: [String],
        platformSessionOverride: LiveParsePlatformSession?,
        logHandler: LogHandler?,
        console: PluginConsoleService = .shared,
        onSlidingCookieRotation: SlidingCookieRotation? = nil,
        isolatesRenewalCredentials: Bool = false,
        mediaTransformVersionProvider: @escaping @Sendable () -> Int = {
            LiveParseHostPlaybackCapabilities.mediaTransformVersion
        },
        dualStreamProvider: @escaping @Sendable () -> Bool = {
            LiveParseHostPlaybackCapabilities.dualStream
        },
        imageLoadingVersionProvider: @escaping @Sendable () -> Int = {
            LiveParseHostImageCapabilities.imageLoadingVersion
        }
    ) {
        self.queue = DispatchQueue(label: "liveparse.jsruntime.\(UUID().uuidString)")
        self.pluginId = pluginId
        self.session = session
        self.console = console
        self.nativeStream = nativeStream
        self.httpFlightCoordinator = PluginHTTPFlightCoordinator()
        self.hostWebSocketOwner = HostWebSocketRegistry.registerOwner()
        self.loginTransactionStore = loginTransactionStore
        self.credentialDomains = credentialDomains
        self.platformSessionOverride = platformSessionOverride
        self.onSlidingCookieRotation = onSlidingCookieRotation
        self.isolatesRenewalCredentials = isolatesRenewalCredentials

        var createdContext: JSContext?
        queue.sync {
            createdContext = JSContext()
        }
        self.context = createdContext!

        queue.sync {
            self.configureConsole(in: context, logHandler: logHandler)
            Self.configureExceptionHandler(in: context)
            self.configureHostHTTP(in: context)
            Self.configureHostCrypto(in: context)
            self.configureHostSession(in: context)
            self.configureHostPromiseCallbacks(in: context)
            Self.configureHostRuntime(in: context)
            Self.configureHostBootstrap(
                in: context,
                mediaTransformVersionProvider: mediaTransformVersionProvider,
                dualStreamProvider: dualStreamProvider,
                imageLoadingVersionProvider: imageLoadingVersionProvider
            )
            self.configureHostNativeStream(in: context)
            self.configureHostWebSocket(in: context)
        }
    }

    deinit {
        for session in HostWebSocketRegistry.invalidate(owner: hostWebSocketOwner) {
            session.tearDown()
        }
    }

    public func evaluate(script: String, sourceURL: URL? = nil) async throws {
        let completion = PluginEvaluationCompletion()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                completion.install(continuation)
                queue.async {
                    guard !completion.isCompleted else { return }
                    guard !self.credentialRetired,
                          HostWebSocketRegistry.isActive(owner: self.hostWebSocketOwner) else {
                        completion.cancel(); return
                    }
                    self.context.exception = nil
                    if let sourceURL {
                        self.context.evaluateScript(script, withSourceURL: sourceURL)
                    } else {
                        self.context.evaluateScript(script)
                    }
                    if let exception = self.context.exception {
                        completion.resume(throwing: LiveParsePluginError.fromJSException(
                            exception.toString() ?? "<unknown>"
                        ))
                    } else {
                        completion.resume()
                    }
                }
            }
        } onCancel: {
            completion.cancel()
        }
    }

    public func evaluate(contentsOf url: URL) async throws {
        let script = try String(contentsOf: url, encoding: .utf8)
        try await evaluate(script: script, sourceURL: url)
    }

    public func pluginAPIVersion() async throws -> Int {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    guard let pluginObject = self.context.objectForKeyedSubscript("LiveParsePlugin") else {
                        throw LiveParsePluginError.invalidReturnValue("Missing globalThis.LiveParsePlugin")
                    }
                    let apiVersionValue = pluginObject.forProperty("apiVersion")
                    let apiVersion = apiVersionValue?.toInt32() ?? 0
                    continuation.resume(returning: Int(apiVersion))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func callPluginFunction(
        name: String,
        payload: [String: Any] = [:],
        checkSynchronousException: Bool = false,
        consoleContext: PluginConsoleInvocationContext? = nil
    ) async throws -> Any {
        // payload 必须跨到 JSContext 的串行队列才能构造 JSValue;
        // 装盒完成一次性所有权转移,理由与安全依据见 PluginPayloadTransferBox 文档。
        let payloadBox = PluginPayloadTransferBox(value: payload)
        let callID = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let completion = PluginCallCompletion()
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    completion.install(continuation)
                    queue.async {
                        guard !completion.isCompleted else { return }
                        do {
                            guard let pluginObject = self.context.objectForKeyedSubscript("LiveParsePlugin") else {
                                throw LiveParsePluginError.invalidReturnValue("Missing globalThis.LiveParsePlugin")
                            }
                            guard !self.credentialRetired,
                                  HostWebSocketRegistry.isActive(owner: self.hostWebSocketOwner) else {
                                throw CancellationError()
                            }
                            guard let fn = pluginObject.objectForKeyedSubscript(name), fn.isObject else {
                                throw LiveParsePluginError.invalidReturnValue("Missing function: \(name)")
                            }

                            let jsPayload = JSValue(object: payloadBox.value, in: self.context) as Any
                            let previousExceptionHandler = self.context.exceptionHandler
                            let previousInvocationContext = self.currentInvocationContext
                            self.context.exception = nil
                            self.context.exceptionHandler = { context, exception in
                                context?.exception = exception
                            }
                            self.currentInvocationContext = consoleContext
                            defer {
                                self.currentInvocationContext = previousInvocationContext
                                self.context.exceptionHandler = previousExceptionHandler
                            }
                            let result = pluginObject.invokeMethod(name, withArguments: [jsPayload])
                            if let exception = self.context.exception {
                                self.recordException(exception, callID: callID)
                                throw LiveParsePluginError.fromJSException(
                                    exception.toString() ?? "<unknown>"
                                )
                            }
                            guard let result else {
                                throw LiveParsePluginError.invalidReturnValue("Function returned nil")
                            }

                            guard !completion.isCompleted else { return }
                            if Self.isPromise(result) {
                                self.awaitPromise(
                                    result,
                                    callID: callID,
                                    completion: completion,
                                    consoleContext: consoleContext
                                )
                                return
                            }

                            completion.resume(returning: try Self.convertToJSONObject(result, in: self.context))
                        } catch {
                            if self.sensitiveLoggingDepth == 0 {
                                Logger.warning("[JSRuntime:\(self.pluginId)] callPluginFunction(\(name)) 异常: \(error)", category: .plugin)
                            }
                            completion.resume(throwing: error)
                        }
                    }
                }
            } onCancel: {
                completion.cancel()
                queue.async {
                    self.cancelPendingPromise(callID: callID)
                }
            }
        } catch {
            if let snapshot = await takeExceptionSnapshot(callID: callID),
               let entryID = consoleContext?.entryID {
                await console.updateException(
                    id: entryID,
                    exception: snapshot
                )
            }
            throw error
        }
    }

    private func takeExceptionSnapshot(callID: String) async -> LiveParseJSExceptionSnapshot? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.exceptionSnapshotsByCallID.removeValue(forKey: callID))
            }
        }
    }

    public func invalidateHTTPFailureCache() async {
        await httpFlightCoordinator.invalidateFailures()
    }

    func pendingPromiseCallCountForTesting() async -> Int {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.pendingPromiseCalls.count)
            }
        }
    }

#if DEBUG
    func waitForPendingPromiseCallForTesting(minimumCount: Int = 1) async {
        await withCheckedContinuation { continuation in
            queue.async {
                if self.pendingPromiseCalls.count < minimumCount {
                    self.pendingPromiseCallWaitersForTesting.append((minimumCount, continuation))
                } else {
                    continuation.resume()
                }
            }
        }
    }
#endif

    /// 覆盖插件加载和函数调用的完整敏感区间。计数而非 Bool 是为了让同一
    /// runtime 的重叠调用保持保守静默，直到最后一个敏感调用结束。
    func beginSensitiveLoggingSuppression(apiTokenSession: Bool = false, deviceAuthSession: Bool = false, loginDiagnosticSecrets: [String] = []) async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.sensitiveLoggingDepth += 1
                self.apiTokenSession = self.apiTokenSession || apiTokenSession
                self.deviceAuthSession = self.deviceAuthSession || deviceAuthSession
                if apiTokenSession, !loginDiagnosticSecrets.isEmpty { self.loginDiagnosticSecrets = loginDiagnosticSecrets }
                continuation.resume()
            }
        }
    }

    func endSensitiveLoggingSuppression() async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.sensitiveLoggingDepth = max(0, self.sensitiveLoggingDepth - 1)
                continuation.resume()
            }
        }
    }

    /// Stop all host HTTP work owned by a runtime that will never be reused.
    /// Dropping callbacks is intentional: the parent plugin continuation has
    /// already been cancelled, so there is no remaining JS consumer to notify.
    func abandonInFlightOperations() async {
        invalidateOwnedResources()
        await httpFlightCoordinator.cancelAll()
        await withCheckedContinuation { continuation in
            queue.async {
                for task in self.hostHTTPTasks.values {
                    task.cancel()
                }
                self.hostHTTPTasks.removeAll()
                self.hostHTTPCallbacks.removeAll()
                continuation.resume()
            }
        }
    }

    func invalidateOwnedResources() {
        let sessions = HostWebSocketRegistry.invalidate(owner: hostWebSocketOwner)
        for session in sessions { session.tearDown() }
        queue.async {
            _ = self.context.globalObject.deleteProperty("__lp_host_native_stream_resolve")
            self.hostNativeStreamCallbacks.removeAll()
            self.hostWebSocketHandlers.removeAll()
            for task in self.hostHTTPTasks.values { task.cancel() }
            self.hostHTTPTasks.removeAll()
            self.hostHTTPCallbacks.removeAll()
            for callID in Array(self.pendingPromiseCalls.keys) {
                self.pendingPromiseCalls[callID]?.completion.cancel()
                self.cancelPendingPromise(callID: callID)
            }
        }
        Task { await self.httpFlightCoordinator.cancelAll() }
    }

    /// Retire a credential generation, including pending JS promises and late logs.
    func retireCredentialGeneration(resetDeviceAuth: Bool = false) async {
        invalidateOwnedResources()
        await withCheckedContinuation { continuation in
            queue.async {
                self.sensitiveLoggingDepth += 1
                if resetDeviceAuth,
                   let plugin = self.context.objectForKeyedSubscript("LiveParsePlugin"),
                   plugin.objectForKeyedSubscript("resetDeviceAuth")?.isObject == true {
                    _ = plugin.invokeMethod("resetDeviceAuth", withArguments: [[:]])
                    self.context.exception = nil
                }
                self.credentialRetired = true
                for callID in Array(self.pendingPromiseCalls.keys) {
                    self.pendingPromiseCalls[callID]?.completion.cancel()
                    self.cancelPendingPromise(callID: callID)
                }
                continuation.resume()
            }
        }
        await abandonInFlightOperations()
    }

    // MARK: - Host bridge callbacks

    /// All asynchronous host callbacks return to this queue. The JSContext
    /// and callback tables stay private to the runtime.
    func enqueueOnRuntimeQueue(_ operation: @escaping @Sendable () -> Void) {
        queue.async(execute: operation)
    }

    func drainHostPromiseJobs() {
        dispatchPrecondition(condition: .onQueue(queue))
        context.evaluateScript("void(0)")
    }

    var pendingPromiseConsoleContexts: [PluginConsoleInvocationContext] {
        dispatchPrecondition(condition: .onQueue(queue))
        return pendingPromiseCalls.values.compactMap(\.consoleContext)
    }

    func registerHostHTTPCallback(_ callback: HostHTTPCallback, id: UUID) {
        dispatchPrecondition(condition: .onQueue(queue))
        hostHTTPCallbacks[id] = callback
    }

    func trackHostHTTPTask(_ task: Task<Void, Never>, id: UUID) {
        dispatchPrecondition(condition: .onQueue(queue))
        hostHTTPTasks[id] = task
    }

    func takeHostHTTPCallback(id: UUID) -> HostHTTPCallback? {
        dispatchPrecondition(condition: .onQueue(queue))
        hostHTTPTasks.removeValue(forKey: id)
        return hostHTTPCallbacks.removeValue(forKey: id)
    }

    func registerHostSessionCallback(_ callback: HostPromiseCallback, id: UUID) {
        dispatchPrecondition(condition: .onQueue(queue))
        hostSessionCallbacks[id] = callback
    }

    func takeHostSessionCallback(id: UUID) -> HostPromiseCallback? {
        dispatchPrecondition(condition: .onQueue(queue))
        return hostSessionCallbacks.removeValue(forKey: id)
    }

    func registerHostNativeStreamCallback(_ callback: HostPromiseCallback, id: UUID) {
        dispatchPrecondition(condition: .onQueue(queue))
        hostNativeStreamCallbacks[id] = callback
    }

    func takeHostNativeStreamCallback(id: UUID) -> HostPromiseCallback? {
        dispatchPrecondition(condition: .onQueue(queue))
        return hostNativeStreamCallbacks.removeValue(forKey: id)
    }
}

private extension JSRuntime {
    func recordException(_ exception: JSValue, callID: String) {
        guard sensitiveLoggingDepth == 0 else { return }
        exceptionSnapshotsByCallID[callID] = Self.exceptionSnapshot(from: exception)
    }

    static func isPromise(_ value: JSValue) -> Bool {
        guard value.isObject else { return false }
        let then = value.forProperty("then")
        return then?.isObject == true
    }

    func configureHostPromiseCallbacks(in context: JSContext) {
        let resolve: @convention(block) (String, JSValue) -> Void = { [weak self] callID, value in
            self?.finishPendingPromise(callID: callID, value: value, isRejection: false)
        }
        let reject: @convention(block) (String, JSValue) -> Void = { [weak self] callID, value in
            self?.finishPendingPromise(callID: callID, value: value, isRejection: true)
        }
        context.setObject(resolve, forKeyedSubscript: "__lp_host_promise_resolve" as NSString)
        context.setObject(reject, forKeyedSubscript: "__lp_host_promise_reject" as NSString)
    }

    /// Must run on the JavaScriptCore queue. Per-call JS reactions capture only
    /// an opaque id and invoke shared host callbacks; they never retain a Swift
    /// continuation if a plugin Promise remains pending forever.
    func awaitPromise(
        _ promise: JSValue,
        callID: String,
        completion: PluginCallCompletion,
        consoleContext: PluginConsoleInvocationContext?
    ) {
        let key = "_lp_await_\(callID)"
        pendingPromiseCalls[callID] = PendingPromiseCall(
            globalKey: key,
            completion: completion,
            consoleContext: consoleContext
        )
#if DEBUG
        let count = pendingPromiseCalls.count
        pendingPromiseCallWaitersForTesting.removeAll { waiter in
            guard count >= waiter.minimumCount else { return false }
            waiter.continuation.resume()
            return true
        }
#endif
        context.setObject(promise, forKeyedSubscript: key as NSString)
        context.evaluateScript("""
        globalThis.\(key).then(
          function(value) { __lp_host_promise_resolve("\(callID)", value); },
          function(error) { __lp_host_promise_reject("\(callID)", error); }
        );
        delete globalThis.\(key);
        """)
        if let exception = context.exception {
            pendingPromiseCalls.removeValue(forKey: callID)
            context.evaluateScript("delete globalThis.\(key);")
            recordException(exception, callID: callID)
            completion.resume(throwing:
                LiveParsePluginError.fromJSException(exception.toString() ?? "<unknown>")
            )
        }
    }

    /// Must run on the JavaScriptCore queue.
    func finishPendingPromise(callID: String, value: JSValue, isRejection: Bool) {
        guard let pending = pendingPromiseCalls.removeValue(forKey: callID) else { return }
        context.evaluateScript("delete globalThis.\(pending.globalKey);")
        if isRejection {
            recordException(value, callID: callID)
            pending.completion.resume(throwing:
                LiveParsePluginError.fromJSException(value.toString() ?? "<unknown>")
            )
            return
        }
        do {
            pending.completion.resume(returning: try Self.convertToJSONObject(value, in: context))
        } catch {
            pending.completion.resume(throwing: error)
        }
    }

    /// Must run on the JavaScriptCore queue.
    func cancelPendingPromise(callID: String) {
        guard let pending = pendingPromiseCalls.removeValue(forKey: callID) else { return }
        context.evaluateScript("delete globalThis.\(pending.globalKey);")
        exceptionSnapshotsByCallID.removeValue(forKey: callID)
    }

    static func convertToJSONObject(_ value: JSValue, in context: JSContext) throws -> Any {
        if value.isUndefined || value.isNull {
            return NSNull()
        }

        let json = context.objectForKeyedSubscript("JSON")
        guard let jsonStringValue = json?.invokeMethod("stringify", withArguments: [value]),
              let jsonString = jsonStringValue.toString()
        else {
            throw LiveParsePluginError.invalidReturnValue("JSON.stringify failed")
        }

        guard let data = jsonString.data(using: .utf8) else {
            throw LiveParsePluginError.invalidReturnValue("Invalid UTF-8 JSON")
        }
        return try JSONSerialization.jsonObject(with: data)
    }
}
