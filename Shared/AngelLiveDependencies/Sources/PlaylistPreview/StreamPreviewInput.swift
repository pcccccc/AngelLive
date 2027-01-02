import AngelLiveCore
import Foundation

/// 每个任务持有自己的跳转次数、字节额度和单调截止。所有 HTTP 都在此层结束。
actor StreamPreviewInput {
    private enum Role { case initial, manifest, initialization, media }
    private enum Payload {
        case playlist(Data, URL)
        case initialization(Data)
        case frame(PreviewImage)
        case redirect(URL)
    }

    private let line: PlaylistPreviewInput
    private let limits: PreviewFrameLimits
    private let loopback: Bool
    private let origins: Set<URL>
    private let release: PreviewReleaseObserver?
    private var redirects = 0
    private var received = 0
    private var crossedOrigin = false

    init(line: PlaylistPreviewInput, limits: PreviewFrameLimits, loopback: Bool, origins: Set<URL>,
         release: PreviewReleaseObserver?) {
        self.release = release
        self.line = line
        self.limits = limits
        self.loopback = loopback
        self.origins = origins
    }

    func run() async -> PreviewFrameResult {
        do {
            let image = try await fetch()
            try check()
            return .init(.success(image), received: received)
        } catch {
            let reason: PreviewFrameFailure
            if Task.isCancelled { reason = .cancelled }
            else if ContinuousClock.now >= limits.deadline { reason = .timeout }
            else { reason = error as? PreviewFrameFailure ?? .offline }
            return .init(.failure(reason), received: received)
        }
    }

    private func check() throws {
        try Task.checkCancellation()
        guard ContinuousClock.now < limits.deadline else { throw PreviewFrameFailure.timeout }
    }

    private func fetch() async throws -> PreviewImage {
        let initial = try await request(line.url, role: .initial)
        if case .frame(let image) = initial { return image }
        guard case .playlist(let data, let base) = initial else { throw PreviewFrameFailure.unsupported }
        var selection = try HLSPreviewSegment.parse(data, relativeTo: base)
        var mediaBase = base
        if case .variant(let variant) = selection {
            guard case .playlist(let media, let url) = try await request(variant, role: .manifest, parent: base) else {
                throw PreviewFrameFailure.unsupported
            }
            selection = try HLSPreviewSegment.parse(media, relativeTo: url)
            mediaBase = url
        }
        guard case .segment(let initialization, let media) = selection else { throw PreviewFrameFailure.unsupported }
        var prefix = Data()
        if let initialization {
            guard case .initialization(let bytes) = try await request(initialization, role: .initialization, parent: mediaBase),
                  bytes.count >= 12, bytes.dropFirst(4).starts(with: "ftyp".utf8) else {
                throw PreviewFrameFailure.unsupported
            }
            prefix = bytes
        }
        guard case .frame(let image) = try await request(media, role: .media, parent: mediaBase, prefix: prefix) else {
            throw PreviewFrameFailure.unsupported
        }
        return image
    }

    static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        func port(_ url: URL) -> Int { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        return a.scheme?.lowercased() == b.scheme?.lowercased() && a.host?.lowercased() == b.host?.lowercased()
            && port(a) == port(b)
    }

    private func validate(_ url: URL, parent: URL) async throws {
        try check()
        guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              url.user == nil, url.password == nil, let host = url.host(percentEncoded: false), !host.isEmpty,
              url.port.map({ (1...65535).contains($0) }) ?? true,
              !(parent.scheme?.lowercased() == "https" && scheme != "https"),
              Self.sameOrigin(url, line.url) || origins.contains(where: { Self.sameOrigin($0, url) }) else {
            throw PreviewFrameFailure.accessDenied
        }
        if !Self.sameOrigin(url, line.url) { crossedOrigin = true }
        guard await limits.claimHost(host) else { throw PreviewFrameFailure.budget }
        if loopback && host == "127.0.0.1" { return }
        // 系统解析可能晚于截止才结束。它仅返回检查结果，不持有会话，也不会继续请求。
        let (stream, sink) = AsyncStream<Result<Void, PreviewFrameFailure>>.makeStream()
        let validation = Task {
            do {
                try await PlaylistPreviewInput.validatePublicDestination(url)
                sink.yield(.success(()))
            } catch GuideIssue.offline {
                sink.yield(.failure(.offline))
            } catch { sink.yield(.failure(.accessDenied)) }
            sink.finish()
        }
        let expiry = Task {
            try await Task.sleep(until: limits.deadline, clock: .continuous)
            sink.yield(.failure(.timeout))
            sink.finish()
        }
        defer { validation.cancel(); expiry.cancel(); sink.finish() }
        var iterator = stream.makeAsyncIterator()
        guard let decision = await iterator.next() else { throw PreviewFrameFailure.cancelled }
        try decision.get()
        try check()
    }

    private func request(_ url: URL, role: Role, parent: URL? = nil, prefix: Data = Data()) async throws -> Payload {
        var current = url
        var previous = parent ?? url
        while true {
            try await validate(current, parent: previous)
            guard received < limits.byteLimit else { throw PreviewFrameFailure.budget }
            let manifest = role == .manifest || (role == .initial && ["m3u8", "m3u"].contains(url.pathExtension.lowercased()))
            var request = URLRequest(url: current)
            if !crossedOrigin {
                let fields: [String: String]
                if manifest {
                    fields = line.manifestHeaders
                } else if role != .initial || ["ts", "flv", "mts", "m2ts"].contains(url.pathExtension.lowercased()) {
                    fields = line.streamHeaders
                } else {
                    // 无法从原始线路判定请求角色，只发送清单与媒体明确共有的字段。
                    fields = line.streamHeaders.filter { line.manifestHeaders[$0.key] == $0.value }
                }
                for (name, value) in fields { request.setValue(value, forHTTPHeaderField: name) }
            }
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            let result = try await transfer(request, role: role, prefix: prefix, manifest: manifest)
            guard case .redirect(let target) = result else { return result }
            guard redirects < 2 else { throw PreviewFrameFailure.accessDenied }
            redirects += 1
            previous = current
            current = target
        }
    }

    private func transfer(_ request: URLRequest, role: Role, prefix: Data, manifest: Bool) async throws -> Payload {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.allowsCellularAccess = false
        config.allowsConstrainedNetworkAccess = false
        config.allowsExpensiveNetworkAccess = false
        config.timeoutIntervalForResource = 4
        let pipe = PreviewTransfer(limit: limits.byteLimit - received, deadline: limits.deadline,
                                   manifest: manifest, prefix: prefix, release: release)
        let session = URLSession(configuration: config, delegate: pipe, delegateQueue: nil)
        let task = session.dataTask(with: request)
        let expiry = Task {
            try await Task.sleep(until: limits.deadline, clock: .continuous)
            pipe.cancel(.timeout)
            task.cancel()
        }
        let result: Result<Payload, Error>
        do {
            result = .success(try await withTaskCancellationHandler {
                try check()
                task.resume()
                return try await consume(pipe, role: role)
            } onCancel: {
                pipe.cancel(.cancelled)
                task.cancel()
            })
        } catch { result = .failure(error) }
        expiry.cancel()
        session.invalidateAndCancel()
        await pipe.waitForClosure()
        received += pipe.received
        if pipe.issue == .budget { throw PreviewFrameFailure.budget }
        try check()
        return try result.get()
    }

    private func consume(_ pipe: PreviewTransfer, role: Role) async throws -> Payload {
        let (response, signature, manifest) = try await pipe.open()
        guard let url = response.url else { throw PreviewFrameFailure.unsupported }
        switch response.statusCode {
        case 301, 302, 303, 307, 308:
            guard let value = response.value(forHTTPHeaderField: "Location"),
                  let next = URL(string: value, relativeTo: url)?.absoluteURL else { throw PreviewFrameFailure.accessDenied }
            return .redirect(next)
        case 200: break
        default:
            let raw = response.value(forHTTPHeaderField: "Retry-After") ?? ""
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
            let retry = TimeInterval(raw) ?? formatter.date(from: raw)?.timeIntervalSinceNow
            throw PreviewFrameFailure.http(response.statusCode, retryAfter: retry)
        }
        if manifest {
            guard role == .initial || role == .manifest else { throw PreviewFrameFailure.unsupported }
            return .playlist(try await pipe.collect(), url)
        }
        if role == .initialization { return .initialization(try await pipe.collect()) }
        let format: String
        if signature.starts(with: "FLV".utf8), role == .initial { format = "flv" }
        else if signature.first == 0x47 { format = "mpegts" }
        else if role == .media && signature.dropFirst(4).starts(with: "ftyp".utf8) { format = "mov" }
        else { throw PreviewFrameFailure.unsupported }
        return .frame(try await LibAVFrameReader.decode(pipe, format: format, requireIndependent: role == .media))
    }
}
