import Foundation

actor GuideRefreshCoordinator {
    private struct Job {
        let id: UUID
        let task: Task<Void, Error>
        var leases: Set<UUID>
    }
    private struct Failure {
        let issue: GuideIssue
        let retry: Date?
        let attempt: Int
    }

    private let directory: URL
    private let download: any GuideDownloading
    private let writer: GuideIndexWriter
    private var sources: [String: GuideSource] = [:]
    private var jobs: [String: Job] = [:]
    private var tail: Task<Void, Error>?
    private var phases: [String: GuideSourceStatus.Phase] = [:]
    private var failures: [String: Failure] = [:]
    private var subscriptions: [UUID: AsyncStream<GuideChange>.Continuation] = [:]
    private var reconciled = false
    private var paused = false

    init(directory: URL, download: any GuideDownloading) {
        self.directory = directory
        self.download = download
        writer = GuideIndexWriter(directory: directory)
    }

    func changes() -> AsyncStream<GuideChange> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<GuideChange>.makeStream(bufferingPolicy: .bufferingNewest(64))
        subscriptions[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        return stream
    }

    private func unsubscribe(_ id: UUID) { subscriptions[id] = nil }
    private func emit(_ event: GuideChange) {
        for continuation in subscriptions.values {
            if case .dropped = continuation.yield(event) { continuation.yield(.invalidated) }
        }
    }

    @discardableResult
    func replace(_ values: [String: GuideSource]) async throws -> [String: Set<String>] {
        guard !paused else { throw GuideIssue.obsolete }
        let old = sources
        sources = values
        for (key, source) in old where values[key]?.identity != source.identity {
            jobs[key]?.task.cancel()
            jobs[key] = nil
            failures[key] = nil
            phases[key] = nil
        }
        let missing = try await writer.reconcile(values)
        emit(.invalidated)
        if !reconciled || old.keys.contains(where: { values[$0] == nil }) {
            reconciled = false
            try await writer.retainSources(Set(values.keys))
            reconciled = true
        }
        return missing
    }

    func cancel(_ key: String) { jobs[key]?.task.cancel() }

    func refresh(_ key: String, automatic: Bool, date: Date, unconditional: Bool = false) async throws {
        try Task.checkCancellation()
        guard !paused, let source = sources[key] else { throw GuideIssue.obsolete }
        let lease = UUID()
        let job: Job
        if var existing = jobs[key], !existing.task.isCancelled {
            existing.leases.insert(lease)
            jobs[key] = existing
            job = existing
        } else {
            if automatic {
                guard source.interval != nil else { return }
                if let failure = failures[key], failure.retry.map({ date < $0 }) ?? true { return }
            }
            let id = UUID()
            let previous = tail
            let task = Task(priority: .utility) {
                // 串行有界接收、解析及发布。上一项的失败不影响其它源。
                _ = await previous?.result
                try await self.run(source, id: id, automatic: automatic, date: date, unconditional: unconditional)
            }
            job = Job(id: id, task: task, leases: [lease])
            jobs[key] = job
            tail = task
        }
        try await withTaskCancellationHandler {
            try await job.task.value
            try Task.checkCancellation()
        } onCancel: {
            Task { await self.release(lease, key: key, job: job.id) }
        }
    }

    private func release(_ lease: UUID, key: String, job: UUID) {
        guard jobs[key]?.id == job else { return }
        jobs[key]?.leases.remove(lease)
        if jobs[key]?.leases.isEmpty == true { jobs[key]?.task.cancel() }
    }

    private func valid(_ source: GuideSource, _ id: UUID) throws {
        try Task.checkCancellation()
        guard !paused, jobs[source.key]?.id == id, sources[source.key]?.identity == source.identity else {
            throw GuideIssue.obsolete
        }
    }

    private func run(_ source: GuideSource, id: UUID, automatic: Bool, date: Date, unconditional: Bool) async throws {
        let key = source.key
        let file = directory.appendingPathComponent(id.uuidString).appendingPathExtension("partial")
        defer {
            if FileManager.default.fileExists(atPath: file.path) {
                do { try FileManager.default.removeItem(at: file) }
                catch { Logger.warning("Guide input cleanup deferred", category: .general) }
            }
            if jobs[key]?.id == id {
                jobs[key] = nil
                phases[key] = nil
                emit(.status(sourceKey: key))
            }
        }
        do {
            try valid(source, id)
            let deadline = ContinuousClock.now.advanced(by: .seconds(300))
            let required = GuideWindow.required(at: date)
            let old = try await writer.state(source, required: required)
            try valid(source, id)
            if automatic, let old, old.covers, let frequency = source.interval,
               (0..<frequency).contains(date.timeIntervalSince(old.checked)) { return }
            phases[key] = .downloading
            emit(.status(sourceKey: key))
            let validators = unconditional ? nil : old?.validators
            let response = try await download.fetch(url: source.url, validators: validators,
                                                    file: file, automatic: automatic)
            try valid(source, id)
            switch response {
            case .notModified(let tags):
                guard let old, old.covers, validators != nil else { throw GuideIssue.response }
                try await writer.revalidated(source, old: old, validators: tags, at: date)
            case .downloaded(let tags):
                phases[key] = .indexing
                emit(.status(sourceKey: key))
                let result = try await writer.publish(file, source: source,
                    retained: required.retaining(extra: source.interval ?? 86400),
                    validators: tags, date: date, deadline: deadline)
                try valid(source, id)
                emit(.published(sourceKey: key, generation: result.0))
            }
            failures[key] = nil
        } catch {
            guard jobs[key]?.id == id, !Task.isCancelled, !(error is CancellationError) else {
                throw CancellationError()
            }
            let issue: GuideIssue
            if let problem = error as? GuideIssue { issue = problem }
            else if let network = error as? URLError, [.notConnectedToInternet, .networkConnectionLost].contains(network.code) {
                issue = .offline
            } else if (error as? CocoaError)?.code == .fileWriteOutOfSpace { issue = .space }
            else { issue = .response }
            let attempt = (failures[key]?.attempt ?? 0) + 1
            let delay: TimeInterval = [900, 3600, 21600][min(2, attempt - 1)]
            let retry: Date?
            switch issue {
            case .invalidAddress, .accessDenied, .malformedXML, .compression, .limit: retry = nil
            case .rateLimited(let seconds): retry = date.addingTimeInterval(max(delay, seconds))
            default: retry = date.addingTimeInterval(delay)
            }
            failures[key] = Failure(issue: issue, retry: retry, attempt: attempt)
            throw issue
        }
    }

    func failedKeys() -> Set<String> { Set(failures.keys) }

    func annotate(_ statuses: [GuideSourceStatus]) -> [GuideSourceStatus] {
        statuses.map { value in
            var result = value
            if let failure = failures[value.sourceKey] {
                result.issue = failure.issue
                result.retryAt = failure.retry
                result.phase = .failed
            }
            if let phase = phases[value.sourceKey] { result.phase = phase }
            return result
        }
    }

    func stop() async {
        paused = true
        reconciled = false
        for job in jobs.values { job.task.cancel() }
        _ = await tail?.result
        tail = nil
        jobs.removeAll()
        failures.removeAll()
        phases.removeAll()
        await writer.close()
        emit(.invalidated)
    }

    func resume() {
        paused = false
        emit(.invalidated)
    }
}
