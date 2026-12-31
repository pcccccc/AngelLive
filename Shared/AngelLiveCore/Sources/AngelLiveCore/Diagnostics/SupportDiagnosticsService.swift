import Darwin
import Foundation
import Observation

@MainActor
@Observable
public final class SupportDiagnosticsService {
    public static let shared = SupportDiagnosticsService()

    public private(set) var isRecording = false
    public private(set) var isProcessing = false
    public private(set) var startedAt: Date?
    public private(set) var lastReport: SupportDiagnosticReport? {
        didSet {
            reportRevision &+= 1
            cachedReportText = nil
        }
    }
    public var currentReportRevision: UInt64 { reportRevision }
    public private(set) var errorMessage: String?

    private var reportRevision: UInt64 = 0
    @ObservationIgnored private var cachedReportText: (revision: UInt64, text: String)?
    @ObservationIgnored private var mutationGeneration: UInt64 = 0
    @ObservationIgnored private var pendingSave: Task<PreparedSave?, Never>?
    @ObservationIgnored private(set) var restoreTask: Task<Void, Never>?
    @ObservationIgnored private(set) var errorSnapshotTask: Task<Void, Never>?
    @ObservationIgnored private var exportedRevision: UInt64?

    nonisolated private static let maximumActions = 200
    nonisolated private static let maximumEntries = 280

    private let storageDirectory: URL
    private let entriesProvider: @MainActor @Sendable () -> [PluginConsoleEntry]
    private let sessionSetter: @MainActor @Sendable (UUID?) -> Void
    private let omissionSummaryProvider: @MainActor @Sendable (UUID) -> PluginConsoleOmissionSummary
    private let automaticStopDelayNanoseconds: UInt64
    private var activeSessionID: UUID?
    private var actions: [SupportDiagnosticActionRecord] = []
    private var droppedActionCount = 0
    private var pendingFailure: SupportDiagnosticFailureSummary?
    @ObservationIgnored private(set) var automaticStopTask: Task<Void, Never>?
    private var recordingEnvironment: [String: String]?

    init(
        storageDirectory: URL? = nil,
        entriesProvider: @escaping @MainActor @Sendable () -> [PluginConsoleEntry] = { PluginConsoleService.shared.diagnosticEntries },
        sessionSetter: @escaping @MainActor @Sendable (UUID?) -> Void = { PluginConsoleService.shared.setDiagnosticSessionID($0) },
        omissionSummaryProvider: @escaping @MainActor @Sendable (UUID) -> PluginConsoleOmissionSummary = { PluginConsoleService.shared.omissionSummary(sessionID: $0) },
        automaticStopDelayNanoseconds: UInt64 = 300_000_000_000,
        restoreAsynchronously: Bool = false
    ) {
        self.storageDirectory = storageDirectory ?? Self.defaultStorageDirectory()
        self.entriesProvider = entriesProvider
        self.sessionSetter = sessionSetter
        self.omissionSummaryProvider = omissionSummaryProvider
        self.automaticStopDelayNanoseconds = automaticStopDelayNanoseconds
        // Injected stores can still restore synchronously for deterministic callers.
        let fileURL = reportFileURL
        if storageDirectory != nil && !restoreAsynchronously {
            applyRestore(Self.readReport(at: fileURL))
        } else {
            let generation = mutationGeneration
            let read = Task.detached(priority: .utility) { Self.readReport(at: fileURL) }
            restoreTask = Task { [weak self] in
                let restored = await read.value
                guard let self, generation == self.mutationGeneration else { return }
                self.applyRestore(restored)
            }
        }
    }

    public func startRecording() {
        guard !isRecording else { return }
        beginMutation()
        do {
            try Self.prepareStorage(in: storageDirectory)
        } catch {
            errorMessage = "无法准备诊断缓存：\(SupportDiagnosticSanitizer.text(error.localizedDescription))"
            return
        }

        let sessionID = UUID()
        activeSessionID = sessionID
        isRecording = true
        startedAt = Date()
        recordingEnvironment = SupportDiagnosticEnvironment.snapshot()
        actions.removeAll(keepingCapacity: true)
        droppedActionCount = 0
        pendingFailure = nil
        errorMessage = nil
        sessionSetter(sessionID)
        automaticStopTask?.cancel()
        let delay = automaticStopDelayNanoseconds
        automaticStopTask = Task { @MainActor [weak self, delay] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, let self, self.activeSessionID == sessionID else { return }
            // finishRecording cancels a pending timer. It must not cancel its own save.
            self.automaticStopTask = nil
            await self.stopRecordingAsync()
        }
    }

    public func stopRecording() {
        guard let sessionID = activeSessionID else { return }
        stopRecording(sessionID: sessionID)
    }

    /// A delayed UI callback can retain this ID and will not stop a newer recording.
    public func stopRecording(sessionID: UUID) {
        guard let snapshot = finishRecording(sessionID: sessionID, processing: false) else { return }
        save(Self.makeRecordingReport(from: snapshot), errorPrefix: "无法保存诊断报告：")
    }

    public func stopRecordingAsync() async {
        guard !Task.isCancelled, let sessionID = activeSessionID,
              let snapshot = finishRecording(sessionID: sessionID, processing: true) else { return }
        await saveAsync(generation: snapshot.generation, errorPrefix: "无法保存诊断报告：") {
            Self.makeRecordingReport(from: snapshot)
        }
    }

    package func stopRecordingIfNeeded() {
        guard let sessionID = activeSessionID else { return }
        Task { [weak self] in
            guard let self, self.activeSessionID == sessionID else { return }
            await self.stopRecordingAsync()
        }
    }

    private struct RecordingSnapshot: Sendable {
        let generation: UInt64
        let sessionID: UUID
        let startedAt: Date
        let endedAt: Date
        let rawEntries: [PluginConsoleEntry]
        let actions: [SupportDiagnosticActionRecord]
        let droppedActionCount: Int
        let failure: SupportDiagnosticFailureSummary?
        let environment: [String: String]?
        let omissionSummary: PluginConsoleOmissionSummary
    }

    private func finishRecording(sessionID: UUID, processing: Bool) -> RecordingSnapshot? {
        guard sessionID == activeSessionID, let start = startedAt else { return nil }
        let generation = beginMutation(processing: processing)

        // Clear the runtime marker before taking the snapshot. Later callbacks cannot enter this report.
        sessionSetter(nil)
        automaticStopTask?.cancel()
        automaticStopTask = nil
        activeSessionID = nil
        isRecording = false
        startedAt = nil
        let capturedActions = actions
        let failure = pendingFailure
        let environment = recordingEnvironment
        let dropped = droppedActionCount
        actions.removeAll(keepingCapacity: true)
        droppedActionCount = 0
        pendingFailure = nil
        recordingEnvironment = nil
        let snapshot = RecordingSnapshot(
            generation: generation,
            sessionID: sessionID,
            startedAt: start,
            endedAt: Date(),
            rawEntries: entriesProvider(),
            actions: capturedActions,
            droppedActionCount: dropped,
            failure: failure,
            environment: environment,
            omissionSummary: omissionSummaryProvider(sessionID)
        )
        return generation == mutationGeneration ? snapshot : nil
    }

    public func discardReport() {
        beginMutation()
        lastReport = nil
        do {
            let fileURL = reportFileURL
            if FileManager.default.fileExists(atPath: fileURL.path) {
                try FileManager.default.removeItem(at: fileURL)
            }
            try invalidateExport()
            errorMessage = nil
        } catch {
            errorMessage = "无法删除诊断缓存：\(SupportDiagnosticSanitizer.text(error.localizedDescription))"
        }
    }

    @discardableResult
    public func recordAction(
        _ action: SupportDiagnosticAction,
        context: [String: String] = [:]
    ) -> UUID? {
        guard isRecording else { return nil }
        let operationID = SupportDiagnosticContext.operationID ?? UUID()
        guard actions.count < Self.maximumActions else {
            droppedActionCount += 1
            return operationID
        }
        var sanitizedContext: [String: String] = [:]
        for (key, value) in context {
            let sanitizedKey = SupportDiagnosticSanitizer.text(key, limit: 256)
            let headerValue = SupportDiagnosticSanitizer.headers([key: value])[key] ?? "<redacted>"
            sanitizedContext[sanitizedKey] = headerValue == "<redacted>"
                ? headerValue
                : SupportDiagnosticSanitizer.text(value, limit: 1_024)
        }
        actions.append(.init(
            id: UUID(),
            action: action,
            timestamp: Date(),
            context: sanitizedContext,
            operationID: operationID
        ))
        return operationID
    }

    public func updateDescription(_ description: String) {
        guard var report = lastReport else { return }
        beginMutation()
        report.userDescription = SupportDiagnosticSanitizer.text(description)
        save(report, errorPrefix: "无法保存用户补充：")
    }

    public func updateDescriptionAsync(_ description: String) async {
        guard !Task.isCancelled, var report = lastReport else { return }
        let generation = beginMutation(processing: true)
        report.userDescription = SupportDiagnosticSanitizer.text(description)
        await saveAsync(generation: generation, errorPrefix: "无法保存用户补充：") { [report] in report }
    }

    public func makeReportForError(title: String, message: String, detail: String?) {
        let generation = beginMutation()
        guard !isRecording else {
            pendingFailure = SupportDiagnosticFailureSummary(
                title: SupportDiagnosticSanitizer.text(title),
                message: SupportDiagnosticSanitizer.text(message),
                detail: detail.map { SupportDiagnosticSanitizer.text($0) }
            )
            errorMessage = "已记录当前错误；停止录制后会写入诊断报告。"
            return
        }

        let now = Date()
        let failure = SupportDiagnosticFailureSummary(
            title: SupportDiagnosticSanitizer.text(title),
            message: SupportDiagnosticSanitizer.text(message),
            detail: detail.map { SupportDiagnosticSanitizer.text($0) }
        )
        let report = SupportDiagnosticReport(
            schemaVersion: SupportDiagnosticReport.currentSchemaVersion,
            sessionID: UUID(),
            startedAt: now,
            endedAt: now,
            appVersion: Self.appVersion,
            build: Self.buildNumber,
            operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
            hostPlatform: Self.hostPlatform,
            userDescription: nil,
            actions: [],
            entries: [],
            failure: failure,
            limitations: Self.cacheLimitations(prefix: "此为当前错误快照；未启动录制，因此未采集插件调用、HTTP 请求或平台返回。"),
            environment: SupportDiagnosticEnvironment.snapshot()
        )
        lastReport = report
        errorMessage = nil
        errorSnapshotTask = Task { [weak self] in
            guard let self else { return }
            await self.saveAsync(generation: generation, errorPrefix: "无法保存错误快照：",
                                 alreadyPublished: true) { report }
        }
    }

    /// Writes a readable, sanitized text copy locally. The caller chooses whether to share the URL.
    public func exportReport() throws -> URL {
        guard lastReport != nil else {
            throw SupportDiagnosticsError.noReport
        }
        try Self.prepareStorage(in: storageDirectory)
        let outputURL = exportFileURL
        try Data(reportText.utf8).write(to: outputURL, options: [.atomic])
        exportedRevision = reportRevision
        return outputURL
    }

    public var reportText: String {
        guard let report = lastReport else { return "暂无诊断报告。" }
        if let cachedReportText, cachedReportText.revision == reportRevision { return cachedReportText.text }
        let text = Self.renderReportText(for: report)
        cachedReportText = (reportRevision, text)
        return text
    }

    public func preparePreviewAndExport(
        includeFile: Bool = true,
        maxPreviewBytes: Int = 96 * 1_024
    ) async -> SupportDiagnosticPreparedExport? {
        guard !Task.isCancelled, !isProcessing, let report = lastReport else { return nil }
        let generation = mutationGeneration
        let revision = reportRevision
        let cachedText = cachedReportText?.revision == revision ? cachedReportText?.text : nil
        let directory = storageDirectory
        let task = Task.detached(priority: .userInitiated) {
            let text = cachedText ?? Self.renderReportText(for: report)
            let preview = Self.makePreviewText(from: text, maxBytes: maxPreviewBytes)
            let file = includeFile && !Task.isCancelled ? Self.stage(Data(text.utf8), in: directory) : nil
            return (text, preview, text.utf8.count, file)
        }
        let (text, preview, byteCount, file) = await Self.waitForResult(of: task)
        guard !Task.isCancelled, generation == mutationGeneration, revision == reportRevision else {
            file?.discard()
            return nil
        }

        cachedReportText = (revision, text)
        let failure = file?.publish(to: exportFileURL)
        if includeFile, failure == nil { exportedRevision = revision }
        return SupportDiagnosticPreparedExport(
            reportRevision: revision,
            fullText: text,
            previewText: preview.text,
            isPreviewTruncated: preview.isTruncated,
            totalByteCount: byteCount,
            fileURL: includeFile && failure == nil ? exportFileURL : nil,
            exportErrorMessage: failure.map { "无法导出报告：\($0)" }
        )
    }

    nonisolated private static func makeRecordingReport(from snapshot: RecordingSnapshot) -> SupportDiagnosticReport {
        let matchingEntries = snapshot.rawEntries
            .filter { $0.diagnosticSessionID == snapshot.sessionID }
            .sorted { $0.timestamp < $1.timestamp }
        let retainedEntries = matchingEntries.suffix(Self.maximumEntries).map(Self.sanitize)
        var limitations: [String] = []
        if matchingEntries.count > retainedEntries.count {
            limitations.append("插件调用最多保留 \(Self.maximumEntries) 条；另有 \(matchingEntries.count - retainedEntries.count) 条较早调用未写入报告。")
        }
        if snapshot.droppedActionCount > 0 {
            limitations.append("业务操作最多保留 \(Self.maximumActions) 条；另有 \(snapshot.droppedActionCount) 条未写入报告。")
        }
        if retainedEntries.isEmpty {
            limitations.append("本次录制未采集到插件调用或 HTTP 请求；这不表示平台返回成功。")
        }
        let omissionSummary = snapshot.omissionSummary
        if omissionSummary.entryCount > 0 {
            limitations.append("业务调用最多保留 200 条，优先保留错误和录制起点；另有 \(omissionSummary.entryCount) 条调用未保留。")
        }
        if omissionSummary.httpRecordCount > 0 {
            limitations.append("本次录制最多保留 200 条 HTTP 记录；另有 \(omissionSummary.httpRecordCount) 条较早请求未保留。")
        }
        if omissionSummary.unassignedHTTPRecordCount > 0 {
            limitations.append("另有 \(omissionSummary.unassignedHTTPRecordCount) 条 HTTP 因跨录制归属不确定而未纳入报告。")
        }
        if omissionSummary.playerLogEntryCount > 0 {
            limitations.append("播放器日志独立保留最多 50 条；另有 \(omissionSummary.playerLogEntryCount) 条未保留，不占用业务调用名额。")
        }
        if omissionSummary.highFrequencyEntryCount > 0 {
            limitations.append("弹幕帧与定时调用独立保留最多 30 条摘要；另有 \(omissionSummary.highFrequencyEntryCount) 条未保留，不占用业务调用名额。")
        }
        if omissionSummary.bodyTruncationCount > 0 {
            limitations.append("录制缓冲的正文总量最多 32 MiB；运行中发生 \(omissionSummary.bodyTruncationCount) 次正文缩短或随记录省略，减少 \(omissionSummary.bodyOmittedByteCount) 字节占用。保留的截断正文带有明确标记。")
        }
        limitations.append("弹幕帧仅保留类型、大小和数量摘要；停止录制时尚未返回的调用标为未完成，后续响应不写入报告。")
        limitations = Self.cacheLimitations(prefix: nil, existing: limitations)
        return SupportDiagnosticReport(
            schemaVersion: SupportDiagnosticReport.currentSchemaVersion,
            sessionID: snapshot.sessionID,
            startedAt: snapshot.startedAt,
            endedAt: snapshot.endedAt,
            appVersion: Self.appVersion,
            build: Self.buildNumber,
            operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
            hostPlatform: Self.hostPlatform,
            userDescription: nil,
            actions: snapshot.actions,
            entries: retainedEntries,
            failure: snapshot.failure,
            limitations: limitations,
            environment: snapshot.environment
        )
    }

    private var reportFileURL: URL { storageDirectory.appendingPathComponent("latest.json") }
    private var exportFileURL: URL { storageDirectory.appendingPathComponent("support-report.txt") }

    nonisolated private static func prepareStorage(in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    nonisolated private static func readReport(at fileURL: URL) -> (report: SupportDiagnosticReport?, error: String?) {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return (nil, nil) }
        do {
            return (try JSONDecoder().decode(SupportDiagnosticReport.self, from: Data(contentsOf: fileURL)), nil)
        } catch {
            return (nil, "无法恢复上次诊断报告：\(SupportDiagnosticSanitizer.text(error.localizedDescription))")
        }
    }

    private func applyRestore(_ result: (report: SupportDiagnosticReport?, error: String?)) {
        if let report = result.report { lastReport = report }
        if let error = result.error { errorMessage = error }
    }

    @discardableResult
    private func beginMutation(processing: Bool = false) -> UInt64 {
        mutationGeneration &+= 1
        pendingSave?.cancel()
        pendingSave = nil
        isProcessing = processing
        return mutationGeneration
    }

    private struct PreparedSave: Sendable {
        let report: SupportDiagnosticReport
        let file: StagedFile
    }

    // Workers only write unique files. The generation check and atomic rename share one
    // main-actor turn so a late worker cannot restore a discarded or superseded file.
    private enum StagedFile: Sendable {
        case ready(URL)
        case failed(String)

        func discard() {
            if case let .ready(url) = self { try? FileManager.default.removeItem(at: url) }
        }

        func publish(to destination: URL) -> String? {
            switch self {
            case .failed(let message):
                return message
            case .ready(let url):
                guard Darwin.rename(url.path, destination.path) == 0 else {
                    let error = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    discard()
                    return SupportDiagnosticSanitizer.text(error.localizedDescription)
                }
                return nil
            }
        }
    }

    nonisolated private static func stage(_ data: Data, in directory: URL) -> StagedFile {
        do {
            try prepareStorage(in: directory)
            let url = directory.appendingPathComponent(".\(UUID().uuidString).tmp")
            try data.write(to: url, options: .atomic)
            return .ready(url)
        } catch {
            return .failed(SupportDiagnosticSanitizer.text(error.localizedDescription))
        }
    }

    nonisolated private static func prepareSave(_ report: SupportDiagnosticReport, in directory: URL) -> PreparedSave {
        do {
            let bounded = try buildBoundedReport(report)
            return PreparedSave(report: bounded.report, file: stage(bounded.encodedData, in: directory))
        } catch {
            return PreparedSave(report: report, file: .failed(SupportDiagnosticSanitizer.text(error.localizedDescription)))
        }
    }

    private func save(_ report: SupportDiagnosticReport, errorPrefix: String) {
        publish(Self.prepareSave(report, in: storageDirectory), errorPrefix: errorPrefix)
    }

    private func saveAsync(
        generation: UInt64,
        errorPrefix: String,
        alreadyPublished: Bool = false,
        makeReport: @escaping @Sendable () -> SupportDiagnosticReport
    ) async {
        guard generation == mutationGeneration else { return }
        let directory = storageDirectory
        let task = Task.detached(priority: .userInitiated) { () -> PreparedSave? in
            guard !Task.isCancelled else { return nil }
            let report = makeReport()
            guard !Task.isCancelled else { return nil }
            return Self.prepareSave(report, in: directory)
        }
        pendingSave = task
        let result = await Self.waitForResult(of: task)
        defer {
            if generation == mutationGeneration {
                pendingSave = nil
                isProcessing = false
            }
        }
        guard !Task.isCancelled, generation == mutationGeneration, let result else {
            result?.file.discard()
            return
        }
        publish(result, errorPrefix: errorPrefix, alreadyPublished: alreadyPublished)
    }

    nonisolated private static func waitForResult<Value: Sendable>(of task: Task<Value, Never>) async -> Value {
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func publish(_ prepared: PreparedSave, errorPrefix: String, alreadyPublished: Bool = false) {
        var failure = prepared.file.publish(to: reportFileURL)
        do {
            // The user can export an error snapshot while its cache write is in flight.
            if !alreadyPublished || exportedRevision != reportRevision { try invalidateExport() }
        } catch {
            failure = failure ?? SupportDiagnosticSanitizer.text(error.localizedDescription)
        }
        if !alreadyPublished { lastReport = prepared.report }
        errorMessage = failure.map { errorPrefix + $0 }
    }

    private func invalidateExport() throws {
        if Darwin.unlink(exportFileURL.path) != 0, errno != ENOENT {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    private static func defaultStorageDirectory() -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SupportDiagnostics", isDirectory: true)
    }

    nonisolated private static func cacheLimitations(prefix: String?, existing: [String] = []) -> [String] {
        var limitations = existing
        if let prefix { limitations.insert(prefix, at: 0) }
        #if os(tvOS)
        limitations.append("tvOS 的诊断报告保存在系统可清理的缓存中；系统清理后可能无法在下次启动时恢复。")
        #endif
        return limitations
    }

    nonisolated private static var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "未知"
    }

    nonisolated private static var buildNumber: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "未知"
    }

    nonisolated private static var hostPlatform: String {
        #if os(iOS)
        "iOS"
        #elseif os(tvOS)
        "tvOS"
        #elseif os(macOS)
        "macOS"
        #else
        "未知"
        #endif
    }
}
