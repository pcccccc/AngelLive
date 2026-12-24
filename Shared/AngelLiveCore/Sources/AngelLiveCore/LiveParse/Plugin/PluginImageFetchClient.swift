import Foundation
import os.lock

public enum PluginImageFetchError: Error, Equatable, Sendable {
    case ineligibleURL
    case badStatusCode(Int)
    case payloadTooLarge
    case transformFailed
    case cancelled
}

/// Shared redirect-safe, payload-bounded image fetcher for non-Kingfisher paths
/// (such as macOS `RemoteAvatarDataLoader` and iOS `NowPlayingManager`).
public final class PluginImageFetchClient: Sendable {
    public static let shared = PluginImageFetchClient()

    private let session: URLSession
    private let delegate: SessionBridge

    public init(
        configuration: URLSessionConfiguration = .default,
        maxPayloadBytes: Int = PluginImageDataTransformer.maxPayloadBytes
    ) {
        let bridge = SessionBridge(maxPayloadBytes: maxPayloadBytes)
        self.delegate = bridge
        let copied = (configuration.copy() as? URLSessionConfiguration) ?? .default
        self.session = URLSession(configuration: copied, delegate: bridge, delegateQueue: nil)
    }

    public func fetchImageData(
        from url: URL,
        policy: ResolvedPluginImageLoadingPolicy?,
        timeoutInterval: TimeInterval = 20
    ) async throws -> Data {
        try Task.checkCancellation()
        guard PluginImageURLPolicy.isEligible(url) else {
            throw PluginImageFetchError.ineligibleURL
        }

        let initialRule = policy?.matchingRule(for: url)
        var request = URLRequest(url: url)
        request.timeoutInterval = timeoutInterval
        // Avoid polluting or reusing URLCache entries that do not partition by custom headers.
        request.cachePolicy = (policy != nil) ? .reloadIgnoringLocalCacheData : .returnCacheDataElseLoad

        var appliedHeaders: Set<String> = []
        if let initialRule {
            for (name, value) in initialRule.headers {
                request.setValue(value, forHTTPHeaderField: name)
                appliedHeaders.insert(name.lowercased())
            }
        }

        let task = session.dataTask(with: request)
        let taskID = task.taskIdentifier

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.register(
                    taskID: taskID,
                    policy: policy,
                    appliedHeaderNamesLowercased: appliedHeaders,
                    continuation: continuation
                )
                if Task.isCancelled {
                    delegate.markCancelled(taskID: taskID)
                    task.cancel()
                } else {
                    task.resume()
                }
            }
        } onCancel: { [delegate] in
            delegate.markCancelled(taskID: taskID)
            task.cancel()
        }
    }

    // MARK: - Session Delegate Bridge

    /// All mutable task states are strictly guarded by `OSAllocatedUnfairLock`.
    private final class SessionBridge: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private struct FlightState {
            let policy: ResolvedPluginImageLoadingPolicy?
            var appliedHeaderNamesLowercased: Set<String>
            var buffer: Data
            var failure: Error?
            var continuation: CheckedContinuation<Data, Error>?
        }

        private let maxPayloadBytes: Int
        private let flights = OSAllocatedUnfairLock(initialState: [Int: FlightState]())

        init(maxPayloadBytes: Int) {
            self.maxPayloadBytes = maxPayloadBytes
            super.init()
        }

        func register(
            taskID: Int,
            policy: ResolvedPluginImageLoadingPolicy?,
            appliedHeaderNamesLowercased: Set<String>,
            continuation: CheckedContinuation<Data, Error>
        ) {
            flights.withLock { map in
                map[taskID] = FlightState(
                    policy: policy,
                    appliedHeaderNamesLowercased: appliedHeaderNamesLowercased,
                    buffer: Data(),
                    failure: nil,
                    continuation: continuation
                )
            }
        }

        func markCancelled(taskID: Int) {
            flights.withLock { map in
                if map[taskID]?.failure == nil {
                    map[taskID]?.failure = CancellationError()
                }
            }
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard let targetURL = request.url, PluginImageURLPolicy.isEligible(targetURL) else {
                flights.withLock { map in
                    if map[task.taskIdentifier]?.failure == nil {
                        map[task.taskIdentifier]?.failure = PluginImageFetchError.ineligibleURL
                    }
                }
                completionHandler(nil)
                task.cancel()
                return
            }

            let updatedRequest: URLRequest = flights.withLock { map in
                var mutableRequest = request
                guard var state = map[task.taskIdentifier] else { return mutableRequest }

                var namesToStrip = state.appliedHeaderNamesLowercased
                if let policy = state.policy {
                    namesToStrip.formUnion(policy.configuredHeaderNamesLowercased)
                }
                if !namesToStrip.isEmpty, let existingFields = mutableRequest.allHTTPHeaderFields {
                    for fieldName in existingFields.keys where namesToStrip.contains(fieldName.lowercased()) {
                        mutableRequest.setValue(nil, forHTTPHeaderField: fieldName)
                    }
                }

                var nextApplied: Set<String> = []
                if let nextRule = state.policy?.matchingRule(for: targetURL) {
                    for (name, value) in nextRule.headers {
                        mutableRequest.setValue(value, forHTTPHeaderField: name)
                        nextApplied.insert(name.lowercased())
                    }
                }
                state.appliedHeaderNamesLowercased = nextApplied
                map[task.taskIdentifier] = state
                return mutableRequest
            }

            completionHandler(updatedRequest)
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            if let httpResponse = response as? HTTPURLResponse,
               !(200..<300).contains(httpResponse.statusCode) {
                let code = httpResponse.statusCode
                flights.withLock { map in
                    if map[dataTask.taskIdentifier]?.failure == nil {
                        map[dataTask.taskIdentifier]?.failure = PluginImageFetchError.badStatusCode(code)
                    }
                }
                completionHandler(.cancel)
                return
            }

            if response.expectedContentLength > Int64(maxPayloadBytes) {
                flights.withLock { map in
                    if map[dataTask.taskIdentifier]?.failure == nil {
                        map[dataTask.taskIdentifier]?.failure = PluginImageFetchError.payloadTooLarge
                    }
                }
                completionHandler(.cancel)
                return
            }

            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let exceeded = flights.withLock { map -> Bool in
                guard var state = map[dataTask.taskIdentifier] else { return false }
                if state.buffer.count + data.count > maxPayloadBytes {
                    state.buffer.removeAll(keepingCapacity: false)
                    if state.failure == nil {
                        state.failure = PluginImageFetchError.payloadTooLarge
                    }
                    map[dataTask.taskIdentifier] = state
                    return true
                }
                state.buffer.append(data)
                map[dataTask.taskIdentifier] = state
                return false
            }
            if exceeded {
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let state = flights.withLock({ $0.removeValue(forKey: task.taskIdentifier) }),
                  let continuation = state.continuation else {
                return
            }

            if let recordedFailure = state.failure {
                continuation.resume(throwing: recordedFailure)
                return
            }
            if let error {
                if (error as? URLError)?.code == .cancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    continuation.resume(throwing: error)
                }
                return
            }

            guard !state.buffer.isEmpty else {
                continuation.resume(throwing: PluginImageFetchError.transformFailed)
                return
            }

            let finalURL = task.currentRequest?.url ?? task.originalRequest?.url
            if let policy = state.policy,
               let finalURL,
               let finalRule = policy.matchingRule(for: finalURL),
               finalRule.hasDecrypt {
                guard let plainData = PluginImageDataTransformer.transform(state.buffer, using: finalRule) else {
                    continuation.resume(throwing: PluginImageFetchError.transformFailed)
                    return
                }
                continuation.resume(returning: plainData)
                return
            }

            if state.buffer.count > maxPayloadBytes {
                continuation.resume(throwing: PluginImageFetchError.payloadTooLarge)
                return
            }

            continuation.resume(returning: state.buffer)
        }
    }
}
