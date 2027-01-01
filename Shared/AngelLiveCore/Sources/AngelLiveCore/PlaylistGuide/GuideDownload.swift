import Foundation
import Darwin

enum GuideFiles {
    static func prepare(_ directory: URL) throws {
        var url = directory
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        #if !os(macOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                              ofItemAtPath: url.path)
        #endif
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try url.setResourceValues(flags)
    }

    static func checkSpace(at directory: URL) throws {
        let capacity = try directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        if let capacity, capacity < 8 << 20 { throw GuideIssue.space }
    }
}

struct GuideValidators: Codable, Sendable, Equatable {
    var etag: String?
    var modified: String?

    var empty: Bool { etag == nil && modified == nil }
    func merging(_ other: Self) -> Self {
        .init(etag: other.etag ?? etag, modified: other.modified ?? modified)
    }
}

enum GuideResponse: Sendable {
    case notModified(GuideValidators)
    case downloaded(GuideValidators)
}

protocol GuideDownloading: Sendable {
    func fetch(url: URL, validators: GuideValidators?, file: URL, automatic: Bool) async throws -> GuideResponse
}

/// 禁止会话私自跟随跳转（尤其是带验证头时）。每次仅授权同源、同协议地址。
private final class GuideRequestDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct GuideDownload: GuideDownloading {
    private static let maxBytes = 192 << 20
    var allowLocalNetwork = false

    private static func session(automatic: Bool) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 300
        configuration.allowsConstrainedNetworkAccess = !automatic
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration, delegate: GuideRequestDelegate(), delegateQueue: nil)
    }

    private func open(url: URL, validators: GuideValidators?, session: URLSession, limit: Int)
        async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        guard var current = PlaylistGuideCandidate.normalized(url.absoluteString) else { throw GuideIssue.invalidAddress }
        for _ in 0...2 {
            try Task.checkCancellation()
            guard let host = current.host(percentEncoded: false) else { throw GuideIssue.invalidAddress }
            if !allowLocalNetwork { try await Self.validatePublicHost(host) }
            var request = URLRequest(url: current)
            request.setValue(validators?.etag, forHTTPHeaderField: "If-None-Match")
            request.setValue(validators?.modified, forHTTPHeaderField: "If-Modified-Since")
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw GuideIssue.response }
            switch http.statusCode {
            case 200:
                guard http.expectedContentLength <= limit else { throw GuideIssue.limit }
                return (bytes, http)
            case 304 where validators?.empty == false:
                return (bytes, http)
            case 301, 302, 303, 307, 308:
                bytes.task.cancel()
                guard let value = http.value(forHTTPHeaderField: "Location"),
                      let raw = URL(string: value, relativeTo: current)?.absoluteURL,
                      let next = PlaylistGuideCandidate.normalized(raw.absoluteString),
                      current.host == next.host, current.port == next.port, current.scheme == next.scheme else {
                    throw GuideIssue.accessDenied
                }
                current = next
            case 401, 403: throw GuideIssue.accessDenied
            case 429, 503:
                let raw = http.value(forHTTPHeaderField: "Retry-After") ?? ""
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
                let seconds = TimeInterval(raw) ?? formatter.date(from: raw)?.timeIntervalSinceNow ?? 0
                throw GuideIssue.rateLimited(seconds.isFinite ? max(0, seconds) : 0)
            default: throw GuideIssue.response
            }
        }
        throw GuideIssue.response
    }

    func fetch(url: URL, validators: GuideValidators?, file: URL, automatic: Bool) async throws -> GuideResponse {
        try GuideFiles.checkSpace(at: file.deletingLastPathComponent())
        let session = Self.session(automatic: automatic)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await open(url: url, validators: validators, session: session, limit: Self.maxBytes)
        let tags = GuideValidators(etag: response.value(forHTTPHeaderField: "ETag"),
                                   modified: response.value(forHTTPHeaderField: "Last-Modified"))
        if response.statusCode == 304 { return .notModified(tags) }
        guard response.mimeType != "text/html", response.mimeType != "application/json" else { throw GuideIssue.response }
        let directory = file.deletingLastPathComponent()
        try GuideFiles.checkSpace(at: directory)
        try Data().write(to: file, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        let task = bytes.task
        try await withTaskCancellationHandler {
            var count = 0
            var buffer = Data(capacity: 65536)
            for try await byte in bytes {
                count += 1
                guard count <= Self.maxBytes else { throw GuideIssue.limit }
                buffer.append(byte)
                if buffer.count == 65536 {
                    try Task.checkCancellation()
                    if count.isMultiple(of: 1 << 20) { try GuideFiles.checkSpace(at: directory) }
                    try handle.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            try Task.checkCancellation()
            try handle.write(contentsOf: buffer)
            guard count > 0 else { throw GuideIssue.response }
        } onCancel: { task.cancel() }
        return .downloaded(tags)
    }

    /// HTTP 数据到达时即计量，不让图片库先接收未经约束的完整原图。
    static func artwork(_ url: URL) async throws -> Data {
        let limit = 2 << 20
        let session = Self.session(automatic: true)
        defer { session.invalidateAndCancel() }
        let (bytes, _) = try await GuideDownload().open(url: url, validators: nil, session: session, limit: limit)
        let task = bytes.task
        return try await withTaskCancellationHandler {
            var result = Data()
            for try await byte in bytes {
                guard result.count < limit else { throw GuideIssue.limit }
                result.append(byte)
            }
            try Task.checkCancellation()
            return result
        } onCancel: { task.cancel() }
    }

    @concurrent
    private static func validatePublicHost(_ host: String) async throws {
        let name = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        guard !name.hasSuffix(".local"), name.contains(".") || name.contains(":") else { throw GuideIssue.accessDenied }
        var addresses: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, nil, nil, &addresses) == 0, let first = addresses else { throw GuideIssue.offline }
        defer { freeaddrinfo(first) }
        var current = addresses
        while let address = current?.pointee {
            try Task.checkCancellation()
            guard let pointer = address.ai_addr else { throw GuideIssue.accessDenied }
            let raw = UnsafeRawPointer(pointer)
            switch address.ai_family {
            case AF_INET:
                let ip = raw.load(as: sockaddr_in.self).sin_addr.s_addr.bigEndian
                guard isPublic(ip) else { throw GuideIssue.accessDenied }
            case AF_INET6:
                var ip = raw.load(as: sockaddr_in6.self).sin6_addr
                let valid = withUnsafeBytes(of: &ip) { bytes in
                    if bytes.prefix(12).elementsEqual([0,0,0,0,0,0,0,0,0,0,255,255]) {
                        return isPublic(bytes.loadUnaligned(fromByteOffset: 12, as: UInt32.self).bigEndian)
                    }
                    return bytes[0] & 0xe0 == 0x20
                }
                guard valid else { throw GuideIssue.accessDenied }
            default: throw GuideIssue.accessDenied
            }
            current = address.ai_next
        }
    }

    private static func isPublic(_ ip: UInt32) -> Bool {
        let a = ip >> 24
        let b = ip >> 16 & 255
        return a != 0 && a != 10 && a != 127 && a < 224 &&
            !(a == 100 && (64...127).contains(b)) && !(a == 169 && b == 254) &&
            !(a == 172 && (16...31).contains(b)) && !(a == 192 && b == 168) &&
            !(a == 198 && (18...19).contains(b))
    }
}
