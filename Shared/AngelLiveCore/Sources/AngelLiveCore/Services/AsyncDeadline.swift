import Foundation

/// 脱离 `TaskGroup` 的取消安全超时竞速与并发映射辅助工具。
///
/// 背景：在 OS 27.3 RC (`26C60`) 的 `libswift_Concurrency.dylib` 中，隔离域 `TaskGroup`
/// 与 `group.next() + group.cancelAll()` 早退竞速组合存在运行时回归，子任务收尾进入
/// `swift::TaskGroup::offer` 时会读取到被提前清零的虚表指针（`0x20` 空指针访问）。
///
/// 本组件使用纯 Swift 6 `actor` 单次门闩与 `withTaskCancellationHandler` 表达超时竞速与无状态并发收集，
/// 不引入任何 `@unchecked Sendable`、锁或 `DispatchQueue`。
public enum AsyncDeadline {
    /// 在限定时长内执行单个异步操作；超时或调用方取消时均立即向底层操作传播取消。
    ///
    /// - Parameters:
    ///   - timeout: 最大等待时长。
    ///   - timeoutError: 到达截止时间（且调用方自身未被取消）时抛出的错误。
    ///   - operation: 实际业务异步操作，在协作线程池非隔离执行并继承调用方优先级与 TaskLocal。
    public static func run<Value: Sendable>(
        timeout: Duration,
        timeoutError: @autoclosure @escaping @Sendable () -> any Error = URLError(.timedOut),
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await run(
            timeout: timeout,
            timeoutError: timeoutError,
            sleepUntil: { try await Task.sleep(until: $0, clock: .continuous) },
            operation: operation
        )
    }

    static func run<Value: Sendable>(
        timeout: Duration,
        timeoutError: @escaping @Sendable () -> any Error,
        sleepUntil: @escaping @Sendable (ContinuousClock.Instant) async throws -> Void,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let gate = AsyncDeadlineGate<Value>()
        let deadline = ContinuousClock.now + timeout

        let work = Task {
            do {
                let value = try await operation()
                await gate.resolve(.success(value))
            } catch {
                await gate.resolve(.failure(error))
            }
        }

        let timer = Task {
            do {
                try await sleepUntil(deadline)
                // 先锁定超时结果再取消 work，防止 work 因取消抛出的 CancellationError 抢先覆盖 timeoutError。
                await gate.resolve(.failure(timeoutError()))
                work.cancel()
            } catch {
                // work 已完成或父任务取消时 timer 被取消，不写入 gate。
            }
        }

        defer {
            timer.cancel()
            work.cancel()
        }

        let outcome = await withTaskCancellationHandler {
            await gate.wait()
        } onCancel: {
            work.cancel()
            timer.cancel()
            Task {
                await gate.resolve(.failure(CancellationError()))
            }
        }

        try Task.checkCancellation()
        return try outcome.get()
    }

    /// 并发映射一组输入并按原始顺序返回结果；父任务取消时立即取消全部在途任务。
    public static func map<Element: Sendable, Output: Sendable>(
        _ items: [Element],
        transform: @escaping @Sendable (Element) async -> Output
    ) async -> [Output] {
        guard !items.isEmpty else { return [] }
        let tasks = items.map { item in
            Task {
                await transform(item)
            }
        }
        return await withTaskCancellationHandler {
            var results: [Output] = []
            results.reserveCapacity(tasks.count)
            for task in tasks {
                results.append(await task.value)
            }
            return results
        } onCancel: {
            for task in tasks {
                task.cancel()
            }
        }
    }
}

/// 单次决议门闩：由 actor 串行隔离 `resolved` 与 `continuation`，保证 continuation 严格只恢复一次。
private actor AsyncDeadlineGate<Value: Sendable> {
    private var continuation: CheckedContinuation<Result<Value, any Error>, Never>?
    private var resolved: Result<Value, any Error>?

    func resolve(_ outcome: Result<Value, any Error>) {
        guard resolved == nil else { return }
        resolved = outcome
        if let continuation {
            self.continuation = nil
            continuation.resume(returning: outcome)
        }
    }

    func wait() async -> Result<Value, any Error> {
        if let resolved {
            return resolved
        }
        return await withCheckedContinuation { continuation in
            if let resolved {
                continuation.resume(returning: resolved)
            } else {
                self.continuation = continuation
            }
        }
    }
}
