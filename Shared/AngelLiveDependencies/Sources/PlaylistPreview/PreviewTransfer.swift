import AngelLiveCore
import Foundation
import FFmpegKit

enum PreviewResource: CaseIterable, Sendable {
    case session, avio, format, packet, frame, decoder, scaler, scaled
}

typealias PreviewReleaseObserver = @Sendable (PreviewResource, Bool) -> Void

/// URLSession 委托是生产者，只有独立的同步 AVIO 线程会等待数据。
/// condition 保护所有可变字段，不在持有它时 await、调用会话或执行解码。
final class PreviewTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let condition = NSCondition()
    private let events = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private let closed = AsyncStream<Void>.makeStream()
    let deadline: ContinuousClock.Instant
    let release: PreviewReleaseObserver?
    private let limit: Int
    private var body = Data()
    private var offset = 0
    private var response: HTTPURLResponse?
    private var ended = false
    private var failure: PreviewFrameFailure?
    private var count = 0
    private var manifest: Bool
    private var errorResponse = false

    init(limit: Int, deadline: ContinuousClock.Instant, manifest: Bool, prefix: Data, release: PreviewReleaseObserver?) {
        self.release = release
        self.limit = limit
        self.deadline = deadline
        self.manifest = manifest
        body = prefix
    }

    private func synchronized<T>(_ block: () -> T) -> T {
        condition.lock()
        defer { condition.unlock() }
        return block()
    }

    var received: Int { synchronized { count } }
    var issue: PreviewFrameFailure? { synchronized { failure } }
    var interrupted: Bool { ContinuousClock.now >= deadline || issue != nil }

    func cancel(_ reason: PreviewFrameFailure) {
        synchronized {
            if failure == nil { failure = reason }
            condition.broadcast()
        }
        events.continuation.finish()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else { cancel(.unsupported); completionHandler(.cancel); return }
        let allow = synchronized {
            self.response = http
            errorResponse = http.statusCode != 200
            if http.mimeType?.lowercased().contains("mpegurl") == true { manifest = true }
            if !errorResponse && http.expectedContentLength > (manifest ? min(limit, 256 << 10) : limit) {
                failure = .budget
            }
            return !errorResponse && failure == nil
        }
        events.continuation.yield()
        completionHandler(allow ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let stop = synchronized {
            guard failure == nil, !errorResponse else { return true }
            if count == 0 && body.isEmpty && data.starts(with: "#EXTM3U".utf8) { manifest = true }
            let capacity = manifest ? min(limit, 256 << 10) : limit
            let accepted = min(data.count, max(0, capacity - count))
            body.append(data.prefix(accepted))
            count += accepted
            if !manifest && body.starts(with: "#EXTM3U".utf8) { manifest = true }
            if accepted < data.count || (manifest && count > 256 << 10) { failure = .budget }
            condition.broadcast()
            return failure != nil
        }
        events.continuation.yield()
        if stop { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        synchronized {
            ended = true
            if failure == nil, !errorResponse, let error {
                switch (error as? URLError)?.code {
                case .noPermissionsToReadFile, .unsupportedURL, .badURL,
                     .redirectToNonExistentLocation, .httpTooManyRedirects:
                    failure = .accessDenied
                case .timedOut: failure = .timeout
                case .cancelled: failure = .cancelled
                default: failure = .offline
                }
            }
            condition.broadcast()
        }
        events.continuation.finish()
    }

    func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) {
        release?(.session, true)
        closed.continuation.finish()
    }

    func waitForClosure() async {
        // 已取消任务的 AsyncStream.next 会立即返回。独立等待失效回调后再归还并发名额。
        await Task { [closed] in
            for await _ in closed.stream {}
        }.value
    }

    /// 先嗅探有限的头部，在数据到齐前即可把直接流交给解码线程。
    func open() async throws -> (HTTPURLResponse, Data, Bool) {
        for await _ in events.stream {
            if let issue { throw issue }
            if let result = synchronized({ () -> (HTTPURLResponse, Data, Bool)? in
                guard let response, errorResponse || ended || body.count >= 12 else { return nil }
                return (response, body.prefix(12), manifest)
            }) { return result }
        }
        if let issue { throw issue }
        guard let result = synchronized({ response.map { ($0, Data(body.prefix(12)), manifest) } }) else {
            throw PreviewFrameFailure.offline
        }
        return result
    }

    func collect() async throws -> Data {
        for await _ in events.stream { if let issue { throw issue } }
        if let issue { throw issue }
        try Task.checkCancellation()
        return synchronized { body }
    }

    /// FFmpeg 同步回调，缓冲与游标都不逃逸至其它线程。
    func read(_ destination: UnsafeMutablePointer<UInt8>, count: Int) -> Int32 {
        synchronized {
            while offset >= body.count && !ended && failure == nil {
                guard ContinuousClock.now < deadline else { failure = .timeout; break }
                condition.wait()
            }
            guard failure == nil, ContinuousClock.now < deadline else { return -1 }
            let length = min(count, body.count - offset)
            guard length > 0 else { return swift_AVERROR_EOF }
            body.copyBytes(to: destination, from: offset..<(offset + length))
            offset += length
            return Int32(length)
        }
    }
}
