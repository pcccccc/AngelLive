import CryptoKit
import Foundation
import os.lock

struct LiveParsePluginIndexResponseDiagnostics: Sendable {
    let url: URL
    let statusCode: Int?
    let contentType: String?
    let bodyPreview: String
    /// 正文是 m3u 播放列表（按内容判断）；用于把播放列表地址与插件索引区分开。
    var isPlaylist: Bool = false

    var logDescription: String {
        let statusText = statusCode.map(String.init) ?? "n/a"
        let contentTypeText = contentType ?? "unknown"
        return "URL=\(LiveParsePluginUpdater.redactedOrigin(for: url)), HTTP=\(statusText), Content-Type=\(contentTypeText)"
    }
}

enum LiveParsePluginIndexFetchError: Error, Sendable {
    case nonJSONResponse(LiveParsePluginIndexResponseDiagnostics)
    case decodingFailed(LiveParsePluginIndexResponseDiagnostics, DecodingError)
}

public struct LiveParsePluginUpdateInfo: Equatable, Sendable {
    public let pluginId: String
    public let currentVersion: String?
    public let latestVersion: String
    public let hasUpdate: Bool
    public let changelog: [String]

    public init(
        pluginId: String,
        currentVersion: String?,
        latestVersion: String,
        hasUpdate: Bool,
        changelog: [String]
    ) {
        self.pluginId = pluginId
        self.currentVersion = currentVersion
        self.latestVersion = latestVersion
        self.hasUpdate = hasUpdate
        self.changelog = changelog
    }
}

public final class LiveParsePluginUpdater: @unchecked Sendable {
    static let httpStatusCodeUserInfoKey = "LiveParsePluginUpdater.HTTPStatusCode"

    public let storage: LiveParsePluginStorage
    public let session: URLSession
    // The two-step public install/rollback API owns only directories created by this instance.
    // Access is lock-isolated across plugin IDs; the per-plugin reservation protects disk changes.
    private let pendingDirectories = OSAllocatedUnfairLock(initialState: [URL: UInt64]())

    static func redactedOrigin(for url: URL) -> String {
        guard let scheme = url.scheme else { return "<unknown>" }
        return "\(scheme)://\(url.host ?? "")"
    }

    public init(storage: LiveParsePluginStorage, session: URLSession = .shared) {
        self.storage = storage
        self.session = session
    }

    public func fetchIndex(url: URL) async throws -> LiveParseRemotePluginIndex {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        let (data, response) = try await session.data(for: request)
        let httpResponse = response as? HTTPURLResponse
        if let httpResponse,
           !(200...299).contains(httpResponse.statusCode) {
            throw URLError(.badServerResponse, userInfo: [
                NSLocalizedDescriptionKey: "HTTP \(httpResponse.statusCode)",
                Self.httpStatusCodeUserInfoKey: httpResponse.statusCode
            ])
        }

        let diagnostics = responseDiagnostics(url: url, response: response, data: data)
        guard Self.looksLikeJSONObject(data) else {
            Logger.error("Plugin index response is not JSON. \(diagnostics.logDescription)", category: .plugin)
            throw LiveParsePluginIndexFetchError.nonJSONResponse(diagnostics)
        }

        do {
            return try JSONDecoder().decode(LiveParseRemotePluginIndex.self, from: data)
        } catch let decodingError as DecodingError {
            Logger.error("Plugin index decode failed. \(diagnostics.logDescription)", category: .plugin)
            throw LiveParsePluginIndexFetchError.decodingFailed(diagnostics, decodingError)
        }
    }

    public func downloadZip(url: URL) async throws -> Data {
        let (data, _) = try await session.data(from: url)
        return data
    }

    private func downloadZip(url: URL, progress: PluginInstallationProgressHandler) async throws -> Data {
        let (events, continuation) = AsyncThrowingStream<PluginZipDownloadDelegate.Event, Error>.makeStream(
            bufferingPolicy: .bufferingNewest(8)
        )
        let download = session.downloadTask(with: url)
        download.delegate = PluginZipDownloadDelegate(continuation: continuation)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            download.resume()
            var lastQuantized = -1.0
            for try await event in events {
                try Task.checkCancellation()
                switch event {
                case .bytes(let received, let expected):
                    guard expected > 0 else { continue }
                    let fraction = Double(received) / Double(expected)
                    let quantized = fraction >= 1 ? 1.0 : (max(0, fraction) * 50).rounded(.down) / 50
                    if quantized > lastQuantized {
                        lastQuantized = quantized
                        await progress(.downloading(quantized))
                    }
                case .archive(let data):
                    return data
                }
            }
            try Task.checkCancellation()
            throw URLError(.cannotDecodeContentData)
        } onCancel: {
            download.cancel()
        }
    }

    /// Check whether the specified plugin has a newer version in remote index.
    /// - Returns: nil when plugin does not exist in the index.
    public func checkUpdate(
        pluginId: String,
        currentVersion: String?,
        index: LiveParseRemotePluginIndex
    ) -> LiveParsePluginUpdateInfo? {
        let candidates = index.plugins.filter { $0.pluginId == pluginId }
        guard let latest = candidates.max(by: { semverCompare($0.version, $1.version) < 0 }) else {
            return nil
        }

        let normalizedCurrent = currentVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasUpdate: Bool
        if let current = normalizedCurrent, !current.isEmpty {
            hasUpdate = semverCompare(latest.version, current) > 0
        } else {
            hasUpdate = true
        }

        return LiveParsePluginUpdateInfo(
            pluginId: pluginId,
            currentVersion: normalizedCurrent,
            latestVersion: latest.version,
            hasUpdate: hasUpdate,
            changelog: latest.changelog ?? []
        )
    }

    public func install(item: LiveParseRemotePluginItem) async throws -> LiveParsePluginManifest {
        try await install(item: item, stagingDirectory: nil)
    }

    func install(
        item: LiveParseRemotePluginItem,
        stagingDirectory: URL?,
        progress: PluginInstallationProgressHandler? = nil
    ) async throws -> LiveParsePluginManifest {
        try LiveParsePluginStorage.validatePathComponent(item.pluginId)
        try LiveParsePluginStorage.validatePathComponent(item.version)
        let directory = stagingDirectory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = storage.pluginsRootDirectory.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        let stage = directory.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        guard directory.isFileURL, stage != root, !stage.hasPrefix(root + "/") else {
            throw LiveParsePluginError.installFailed("Expected a separate staging directory")
        }
        defer {
            if stagingDirectory == nil { try? FileManager.default.removeItem(at: directory) }
        }
        let entryId = await Self.consoleBegin(method: "install", request: Self.consoleRequestBody(for: item))
        let start = Date()
        do {
            let zipData = try await downloadVerifiedZip(item: item, progress: progress)
            try Task.checkCancellation()
            let manifest = try LiveParsePluginInstaller.extractPlugin(zipData: zipData, to: directory)
            guard manifest.pluginId == item.pluginId, manifest.version == item.version else {
                throw LiveParsePluginError.installFailed("Archive manifest does not match the catalog entry")
            }
            if stagingDirectory == nil {
                let reservation = try LiveParsePluginInstaller.reserve(pluginId: manifest.pluginId, storage: storage)
                defer { LiveParsePluginInstaller.release(reservation) }
                try Task.checkCancellation()
                try LiveParsePluginInstaller.placeExtractedPlugin(
                    at: directory, manifest: manifest, storage: storage, replacingExisting: false
                ) { destination in
                    let identity = try directoryNumber(at: destination)
                    pendingDirectories.withLock { $0[destination] = identity }
                }
            }
            await Self.consoleFinish(
                id: entryId, start: start, status: .success,
                responseBody: Self.consoleSuccessBody(manifest: manifest, zipBytes: zipData.count)
            )
            return manifest
        } catch {
            await Self.consoleFinish(id: entryId, start: start, status: .error, errorMessage: error.localizedDescription)
            throw error
        }
    }

    /// Checks the verified archive and requests consent while the previous installation is still active.
    @discardableResult
    public func installAndActivate(
        item: LiveParseRemotePluginItem,
        smokeFunction: String = "",
        smokePayload: [String: Any] = [:],
        manager: LiveParsePluginManager? = nil,
        sourceURL: String? = nil,
        afterInstallConsent: (@Sendable (LiveParsePluginManifest) async -> Bool)? = nil
    ) async throws -> LiveParsePluginManifest {
        let entry = await Self.consoleBegin(method: "installAndActivate", request: Self.consoleRequestBody(for: item))
        let start = Date()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            let manifest = try await install(item: item, stagingDirectory: directory)
            try await activateStaged(
                manifest: manifest, directory: directory, manager: manager, sourceURL: sourceURL,
                replacingExisting: true, progress: nil, afterInstallConsent: afterInstallConsent,
                smokeFunction: smokeFunction, smokePayload: smokePayload
            )
            await Self.consoleFinish(id: entry, start: start, status: .success,
                                     responseBody: Self.consoleSuccessBody(manifest: manifest, smokeFunction: smokeFunction))
            return manifest
        } catch {
            await Self.consoleFinish(id: entry, start: start, status: .error, errorMessage: error.localizedDescription)
            throw error
        }
    }

    func activateStaged(
        manifest: LiveParsePluginManifest,
        directory: URL,
        manager: LiveParsePluginManager?,
        sourceURL: String? = nil,
        replacingExisting: Bool = false,
        progress: PluginInstallationProgressHandler?,
        afterInstallConsent: (@Sendable (LiveParsePluginManifest) async -> Bool)? = nil,
        smokeFunction: String = "",
        smokePayload: [String: Any] = [:]
    ) async throws {
        let reservation = try LiveParsePluginInstaller.reserve(pluginId: manifest.pluginId, storage: storage)
        defer { LiveParsePluginInstaller.release(reservation) }
        try await recordActivation(manifest: manifest, smokeFunction: smokeFunction) {
            try Task.checkCancellation()
            if !replacingExisting, !storage.listInstalledVersions(pluginId: manifest.pluginId).isEmpty {
                throw CocoaError(.fileWriteFileExists)
            }
            if let afterInstallConsent, !(await afterInstallConsent(manifest)) {
                throw PluginInstallConsentError.userDeclined
            }
            try Task.checkCancellation()
            await progress?(.activating)
            try await smokeTest(manifest: manifest, directory: directory, function: smokeFunction, payload: smokePayload,
                                session: manager?.session ?? session)
            try Task.checkCancellation()
            try LiveParsePluginInstaller.placeExtractedPlugin(
                at: directory, manifest: manifest, storage: storage, replacingExisting: replacingExisting
            ) { destination in
                try commitActivation(manifest: manifest, manager: manager, sourceURL: sourceURL)
                _ = pendingDirectories.withLock { $0.removeValue(forKey: destination) }
            }
        }
    }

    /// Activates a previously installed archive. On failure only this updater's provisional install can be removed.
    public func activateInstalled(
        manifest: LiveParsePluginManifest,
        smokeFunction: String = "",
        smokePayload: [String: Any] = [:],
        manager: LiveParsePluginManager? = nil
    ) async throws {
        let reservation = try LiveParsePluginInstaller.reserve(pluginId: manifest.pluginId, storage: storage)
        defer { LiveParsePluginInstaller.release(reservation) }
        try await recordActivation(manifest: manifest, smokeFunction: smokeFunction) {
            let directory = try storage.validatedPluginVersionDirectory(pluginId: manifest.pluginId, version: manifest.version)
            let onDisk = try LiveParsePluginManifest.load(from: directory.appendingPathComponent("manifest.json"))
            guard onDisk == manifest else {
                throw LiveParsePluginError.invalidManifest("Installed manifest does not match the requested activation")
            }
            do {
                try await smokeTest(manifest: manifest, directory: directory, function: smokeFunction, payload: smokePayload,
                                    session: manager?.session ?? session)
                try commitActivation(manifest: manifest, manager: manager, sourceURL: nil)
                _ = pendingDirectories.withLock { $0.removeValue(forKey: directory) }
            } catch {
                try rollbackPending(manifest: manifest, directory: directory, manager: manager)
                throw error
            }
        }
    }

    private func commitActivation(
        manifest: LiveParsePluginManifest, manager: LiveParsePluginManager?, sourceURL: String?
    ) throws {
        try Task.checkCancellation()
        if let manager {
            try manager.setLastGoodVersion(
                pluginId: manifest.pluginId, version: manifest.version, sourceURL: sourceURL,
                approvedLoginRequired: manifest.requiresLogin, approvedCredentialDomains: manifest.hostManagedCredentialDomains
            )
        } else {
            try storage.setLastGoodVersion(
                pluginId: manifest.pluginId, version: manifest.version, sourceURL: sourceURL,
                approvedLoginRequired: manifest.requiresLogin, approvedCredentialDomains: manifest.hostManagedCredentialDomains
            )
        }
    }

    private func recordActivation(
        manifest: LiveParsePluginManifest, smokeFunction: String, activate: () async throws -> Void
    ) async throws {
        let entry = await Self.consoleBegin(
            method: "activate", request: Self.consoleSuccessBody(manifest: manifest, smokeFunction: smokeFunction)
        )
        let start = Date()
        do {
            try await activate()
            let pruned = CacheMaintenanceService.prunePluginOldVersions(pluginId: manifest.pluginId, storage: storage)
            let detail = pruned.isEmpty ? "" : "，已清理旧版本 " + pruned.joined(separator: ", ")
            await Self.consoleFinish(id: entry, start: start, status: .success,
                                     responseBody: "已激活 \(manifest.pluginId)@\(manifest.version)\(detail)")
        } catch {
            await Self.consoleFinish(id: entry, start: start, status: .error, errorMessage: error.localizedDescription)
            throw error
        }
    }

    public func rollbackInstalled(manifest: LiveParsePluginManifest, manager: LiveParsePluginManager? = nil) {
        do {
            let reservation = try LiveParsePluginInstaller.reserve(pluginId: manifest.pluginId, storage: storage)
            defer { LiveParsePluginInstaller.release(reservation) }
            let directory = try storage.validatedPluginVersionDirectory(pluginId: manifest.pluginId, version: manifest.version)
            try rollbackPending(manifest: manifest, directory: directory, manager: manager)
        } catch {
            Logger.warning("Could not roll back the provisional plugin installation", category: .plugin)
        }
    }

    private func directoryNumber(at url: URL) throws -> UInt64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let number = attributes[.systemFileNumber] as? NSNumber else {
            throw CocoaError(.fileReadUnknown)
        }
        return number.uint64Value
    }

    private func rollbackPending(manifest: LiveParsePluginManifest, directory: URL, manager: LiveParsePluginManager?) throws {
        guard let expected = pendingDirectories.withLock({ $0[directory] }) else { return }
        let record = storage.loadState().plugins[manifest.pluginId]
        if record?.lastGoodVersion != manifest.version, record?.pinnedVersion != manifest.version,
           FileManager.default.fileExists(atPath: directory.path), try directoryNumber(at: directory) == expected {
            try FileManager.default.removeItem(at: directory)
            LiveParsePluginStorage.bumpMutationRevision()
            manager?.evict(pluginId: manifest.pluginId)
        }
        _ = pendingDirectories.withLock { $0.removeValue(forKey: directory) }
    }

    func downloadVerifiedZip(
        item: LiveParseRemotePluginItem,
        progress: PluginInstallationProgressHandler? = nil
    ) async throws -> Data {
        let expected = item.sha256.lowercased()
        let candidates = item.downloadURLs
        guard !candidates.isEmpty else {
            throw LiveParsePluginError.installFailed("No zip download URL for \(item.pluginId)@\(item.version)")
        }

        var diagnostics: [String] = []

        for (index, raw) in candidates.enumerated() {
            try Task.checkCancellation()
            guard let url = URL(string: raw) else {
                diagnostics.append("invalid-url")
                continue
            }

            do {
                // A mirror retry has a different byte count. Show activity
                // until a valid archive arrives without rewinding a known ring.
                await progress?(.downloading(nil))
                try Task.checkCancellation()
                let zipData: Data
                if index == 0, let progress {
                    zipData = try await downloadZip(url: url, progress: progress)
                } else {
                    zipData = try await downloadZip(url: url)
                }
                try Task.checkCancellation()
                await progress?(.verifyingAndExtracting)
                try Task.checkCancellation()
                let actual = sha256Hex(zipData)
                guard actual == expected else {
                    diagnostics.append("checksum-mismatch(\(Self.redactedOrigin(for: url)))")
                    continue
                }
                return zipData
            } catch {
                try Task.checkCancellation()
                diagnostics.append("download-failed(\(Self.redactedOrigin(for: url)), code \((error as NSError).code))")
            }
        }

        throw LiveParsePluginError.installFailed(
            "All sources failed for \(item.pluginId)@\(item.version): \(diagnostics.joined(separator: "; "))"
        )
    }

    public func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.compactMap { String(format: "%02x", $0) }.joined()
    }

    private func smokeTest(
        manifest: LiveParsePluginManifest,
        directory: URL,
        function: String,
        payload: [String: Any] = [:],
        session: URLSession
    ) async throws {
        let plugin = makePluginForSmokeTest(manifest: manifest, directory: directory, session: session)
        defer { plugin.runtime.invalidateOwnedResources() }
        try Task.checkCancellation()
        try await plugin.load()
        let smoke = function.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !smoke.isEmpty else { return }
        try Task.checkCancellation()
        _ = try await plugin.runtime.callPluginFunction(name: smoke, payload: payload)
    }

    private func makePluginForSmokeTest(
        manifest: LiveParsePluginManifest,
        directory: URL,
        session: URLSession
    ) -> LiveParseLoadedPlugin {
        LiveParseLoadedPlugin(
            manifest: manifest,
            rootDirectory: directory,
            location: .sandbox,
            runtime: JSRuntime(
                pluginId: manifest.pluginId,
                session: session,
                nativeStream: manifest.nativeStream,
                credentialDomains: manifest.hostManagedCredentialDomains
            )
        )
    }

    func semverCompare(_ lhs: String, _ rhs: String) -> Int {
        func parts(_ value: String) -> [Int] {
            value.split(separator: ".").map { Int($0) ?? 0 } + [0, 0, 0]
        }

        let left = parts(lhs)
        let right = parts(rhs)
        for idx in 0..<3 {
            if left[idx] != right[idx] {
                return left[idx] < right[idx] ? -1 : 1
            }
        }
        return 0
    }

    private func responseDiagnostics(url: URL, response: URLResponse, data: Data) -> LiveParsePluginIndexResponseDiagnostics {
        let httpResponse = response as? HTTPURLResponse
        return LiveParsePluginIndexResponseDiagnostics(
            url: URL(string: Self.redactedOrigin(for: url)) ?? URL(fileURLWithPath: "/"),
            statusCode: httpResponse?.statusCode,
            contentType: response.mimeType,
            bodyPreview: "",
            isPlaylist: M3UPlaylistParser.looksLikePlaylist(data)
        )
    }

    private static func looksLikeJSONObject(_ data: Data) -> Bool {
        firstMeaningfulByte(in: data) == UInt8(ascii: "{")
    }

    private static func firstMeaningfulByte(in data: Data) -> UInt8? {
        var index = data.startIndex
        if data.count >= 3,
           data[index] == 0xEF,
           data[data.index(after: index)] == 0xBB,
           data[data.index(index, offsetBy: 2)] == 0xBF {
            index = data.index(index, offsetBy: 3)
        }

        while index < data.endIndex {
            let byte = data[index]
            if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
                index = data.index(after: index)
                continue
            }
            return byte
        }
        return nil
    }

}

/// Forwards native download events in delegate order. Only the stream consumer
/// publishes progress, so byte callbacks cannot arrive after the install moves
/// on to verification or cancellation cleanup.
private final class PluginZipDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    enum Event: Sendable {
        case bytes(received: Int64, expected: Int64)
        case archive(Data)
    }

    let continuation: AsyncThrowingStream<Event, Error>.Continuation

    init(continuation: AsyncThrowingStream<Event, Error>.Continuation) {
        self.continuation = continuation
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        continuation.yield(.bytes(received: totalBytesWritten, expected: totalBytesExpectedToWrite))
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        do {
            if let response = downloadTask.response as? HTTPURLResponse, !(200...299).contains(response.statusCode) {
                throw URLError(.badServerResponse, userInfo: [
                    NSLocalizedDescriptionKey: "HTTP \(response.statusCode)",
                    LiveParsePluginUpdater.httpStatusCodeUserInfoKey: response.statusCode
                ])
            }
            // The temporary URL is only valid for the duration of this callback.
            continuation.yield(.archive(try Data(contentsOf: location)))
        } catch {
            continuation.finish(throwing: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        continuation.finish(throwing: error)
    }
}

// MARK: - DevConsole 钩子

private extension LiveParsePluginUpdater {
    @MainActor
    private static func makeConsoleEntry(method: String) -> UUID {
        PluginConsoleService.shared.log(tag: "Plugin", method: method, status: .loading)
    }

    @MainActor
    private static func attachRequest(id: UUID, body: String) {
        PluginConsoleService.shared.updateRequest(id: id, body: body)
    }

    @MainActor
    private static func finishEntry(
        id: UUID,
        duration: TimeInterval,
        status: PluginConsoleEntryStatus,
        responseBody: String?,
        errorMessage: String?
    ) {
        PluginConsoleService.shared.updateStatus(
            id: id,
            status: status,
            duration: duration,
            responseBody: responseBody,
            errorMessage: errorMessage
        )
    }

    static func consoleBegin(method: String, request: String) async -> UUID {
        await MainActor.run {
            let id = makeConsoleEntry(method: method)
            attachRequest(id: id, body: request)
            return id
        }
    }

    static func consoleFinish(
        id: UUID,
        start: Date,
        status: PluginConsoleEntryStatus,
        responseBody: String? = nil,
        errorMessage: String? = nil
    ) async {
        let duration = Date().timeIntervalSince(start)
        await MainActor.run {
            finishEntry(
                id: id,
                duration: duration,
                status: status,
                responseBody: responseBody,
                errorMessage: errorMessage
            )
        }
    }

    static func consoleRequestBody(for item: LiveParseRemotePluginItem) -> String {
        let urls = item.downloadURLs.compactMap { URL(string: $0) }.map { redactedOrigin(for: $0) }.joined(separator: "\n  ")
        return """
        pluginId: \(item.pluginId)
        version: \(item.version)
        platform: \(item.platform ?? "-")
        platformName: \(item.platformName ?? "-")
        sha256: \(item.sha256)
        downloadURLs:
          \(urls.isEmpty ? "-" : urls)
        """
    }

    static func consoleSuccessBody(manifest: LiveParsePluginManifest, zipBytes: Int? = nil, smokeFunction: String = "") -> String {
        var lines: [String] = [
            "pluginId: \(manifest.pluginId)",
            "version: \(manifest.version)",
            "displayName: \(manifest.displayName ?? "-")"
        ]
        if let zipBytes {
            lines.append("zipBytes: \(zipBytes)")
        }
        if !smokeFunction.isEmpty {
            lines.append("smokeFunction: \(smokeFunction)")
        }
        return lines.joined(separator: "\n")
    }
}
