import AngelLiveCore
import Foundation
import Kingfisher
import os.lock

/// Registers host image loading capability and owns policy-isolated Kingfisher downloaders.
public enum PluginImageLoadingSupport {
    public static func registerHostCapability() {
        LiveParseHostImageCapabilities.enableImageLoadingV1()
    }
}

/// Bounded LRU pool of dedicated `ImageDownloader` instances keyed by compiled policy fingerprint.
/// Isolating downloaders prevents in-flight URL coalescing from mixing custom headers or decrypt rules
/// across plugins or rule revisions, while preserving Kingfisher cancellation and prefetch semantics.
public final class PluginImageDownloaderPool: @unchecked Sendable {
    public static let shared = PluginImageDownloaderPool()

    private struct Entry {
        let downloader: ImageDownloader
        // `ImageDownloader.delegate` is weak, so the pool retains the delegate alongside the downloader.
        let delegate: PluginImageDownloaderDelegate
    }

    private struct State {
        var entries: [String: Entry] = [:]
        var lruOrder: [String] = []
    }

    private let maxEntries: Int
    private let maxPayloadBytes: Int
    private let baseConfiguration: URLSessionConfiguration
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init(
        maxEntries: Int = 8,
        maxPayloadBytes: Int = PluginImageDataTransformer.maxPayloadBytes,
        configuration: URLSessionConfiguration = .ephemeral
    ) {
        self.maxEntries = max(1, maxEntries)
        self.maxPayloadBytes = maxPayloadBytes
        let copied = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
        // Kingfisher persists decrypted images in its own ImageCache; disabling URLCache prevents
        // raw ciphertext storage and header-unaware response reuse across rules.
        copied.urlCache = nil
        copied.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.baseConfiguration = copied
    }

    public func downloader(for policy: ResolvedPluginImageLoadingPolicy) -> ImageDownloader {
        let key = policy.fingerprint
        return state.withLock { state in
            if let existing = state.entries[key] {
                if let idx = state.lruOrder.firstIndex(of: key) {
                    state.lruOrder.remove(at: idx)
                    state.lruOrder.append(key)
                }
                return existing.downloader
            }

            let downloader = ImageDownloader(name: "angellive.plugin-image.\(key)")
            let configuration = (baseConfiguration.copy() as? URLSessionConfiguration) ?? .ephemeral
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            downloader.sessionConfiguration = configuration

            let sessionDelegate = PluginImageSessionDelegate(maxPayloadBytes: maxPayloadBytes)
            let delegate = PluginImageDownloaderDelegate(policy: policy, maxPayloadBytes: maxPayloadBytes)
            downloader.sessionDelegate = sessionDelegate
            downloader.delegate = delegate

            state.entries[key] = Entry(downloader: downloader, delegate: delegate)
            state.lruOrder.append(key)

            while state.lruOrder.count > maxEntries {
                let evictedKey = state.lruOrder.removeFirst()
                state.entries.removeValue(forKey: evictedKey)
            }
            return downloader
        }
    }
}

/// Enforces a streaming payload ceiling on `URLSessionDataTask` before chunks accumulate in `mutableData`.
/// All mutable byte counters are guarded by `OSAllocatedUnfairLock`.
final class PluginImageSessionDelegate: Kingfisher.SessionDelegate, @unchecked Sendable {
    private let maxPayloadBytes: Int
    private let receivedCounts = OSAllocatedUnfairLock(initialState: [Int: Int]())

    init(maxPayloadBytes: Int) {
        self.maxPayloadBytes = maxPayloadBytes
        super.init()
    }

    override func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let exceeded = receivedCounts.withLock { counts -> Bool in
            let nextCount = (counts[dataTask.taskIdentifier] ?? 0) + data.count
            if nextCount > maxPayloadBytes {
                counts[dataTask.taskIdentifier] = nextCount
                return true
            }
            counts[dataTask.taskIdentifier] = nextCount
            return false
        }
        if exceeded {
            dataTask.cancel()
            return
        }
        super.urlSession(session, dataTask: dataTask, didReceive: data)
    }

    override func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        receivedCounts.withLock { _ = $0.removeValue(forKey: task.taskIdentifier) }
        super.urlSession(session, task: task, didCompleteWithError: error)
    }
}

/// Kingfisher's native download-stage hook for pre-download size checks and byte decryption.
/// Decrypting here ensures downstream processors (`DownsamplingImageProcessor`, `TVHomeArtworkProcessor`,
/// `WebPProcessor`), `CacheSerializer`, and `.cacheOriginalImage()` all receive plain image bytes.
final class PluginImageDownloaderDelegate: ImageDownloaderDelegate, Sendable {
    let policy: ResolvedPluginImageLoadingPolicy
    let maxPayloadBytes: Int

    init(policy: ResolvedPluginImageLoadingPolicy, maxPayloadBytes: Int) {
        self.policy = policy
        self.maxPayloadBytes = maxPayloadBytes
    }

    func imageDownloader(
        _ downloader: ImageDownloader,
        didReceive response: URLResponse
    ) async -> URLSession.ResponseDisposition {
        if response.expectedContentLength > Int64(maxPayloadBytes) {
            return .cancel
        }
        return .allow
    }

    func imageDownloader(
        _ downloader: ImageDownloader,
        didDownload data: Data,
        with task: SessionDataTask
    ) -> Data? {
        guard !data.isEmpty, data.count <= maxPayloadBytes else { return nil }
        guard let finalURL = task.task.currentRequest?.url ?? task.originalURL else { return data }
        guard let rule = policy.matchingRule(for: finalURL), rule.hasDecrypt else {
            return data
        }
        return PluginImageDataTransformer.transform(data, using: rule)
    }
}

/// Injects rule-scoped custom headers for initial requests matching the plugin policy.
public struct PluginImageRequestModifier: ImageDownloadRequestModifier, Sendable {
    public let policy: ResolvedPluginImageLoadingPolicy

    public init(policy: ResolvedPluginImageLoadingPolicy) {
        self.policy = policy
    }

    public func modified(for request: URLRequest) -> URLRequest? {
        guard let url = request.url,
              let rule = policy.matchingRule(for: url),
              rule.hasHeaders else {
            return request
        }
        var updated = request
        for (name, value) in rule.headers {
            updated.setValue(value, forHTTPHeaderField: name)
        }
        return updated
    }
}

/// Strips policy-configured headers across HTTP 301/302/307/308 redirects and re-evaluates the
/// redirect target against the policy so headers never leak to unrelated domains.
public struct PluginImageRedirectHandler: ImageDownloadRedirectHandler, Sendable {
    public let policy: ResolvedPluginImageLoadingPolicy

    public init(policy: ResolvedPluginImageLoadingPolicy) {
        self.policy = policy
    }

    public func handleHTTPRedirection(
        for task: SessionDataTask,
        response: HTTPURLResponse,
        newRequest: URLRequest
    ) async -> URLRequest? {
        guard let targetURL = newRequest.url,
              PluginImageURLPolicy.isEligible(targetURL) else {
            return nil
        }

        var updated = newRequest
        if !policy.configuredHeaderNamesLowercased.isEmpty,
           let existingFields = updated.allHTTPHeaderFields {
            for fieldName in existingFields.keys where policy.configuredHeaderNamesLowercased.contains(fieldName.lowercased()) {
                updated.setValue(nil, forHTTPHeaderField: fieldName)
            }
        }

        if let nextRule = policy.matchingRule(for: targetURL), nextRule.hasHeaders {
            for (name, value) in nextRule.headers {
                updated.setValue(value, forHTTPHeaderField: name)
            }
        }
        return updated
    }
}
