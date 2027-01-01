import Foundation

// MARK: - 网络

struct PlaylistFetchResult: Sendable {
    let data: Data
    let finalURL: URL
    let truncated: Bool
    let mimeType: String?

    init(data: Data, finalURL: URL, truncated: Bool, mimeType: String? = nil) {
        self.data = data
        self.finalURL = finalURL
        self.truncated = truncated
        self.mimeType = mimeType
    }

    enum ContentType {
        case media, json, html, unknown

        init(_ mimeType: String?) {
            let type = mimeType?.prefix(while: { $0 != ";" }).trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            if type.hasPrefix("video/") || type.hasPrefix("audio/") || type == "application/octet-stream" {
                self = .media
            } else if type == "application/json" {
                self = .json
            } else if type == "text/html" || type == "application/xhtml+xml" {
                self = .html
            } else {
                self = .unknown
            }
        }
    }

    static func hasMediaSignature(_ data: Data) -> Bool {
        data.starts(with: "FLV".utf8)
            || data.starts(with: [0x1A, 0x45, 0xDF, 0xA3])
            || data.dropFirst(4).starts(with: "ftyp".utf8)
            || (data.count > 188 && data.first == 0x47 && data[data.startIndex + 188] == 0x47)
    }
}

protocol PlaylistFetching: Sendable {
    /// 最多读取 `limit` 字节。`allowTruncation == false` 时超限抛出 tooLarge。
    func fetch(
        url: URL,
        userAgent: String?,
        headers: [String: String],
        limit: Int,
        allowTruncation: Bool,
        timeout: TimeInterval
    ) async throws -> PlaylistFetchResult
}

public enum PlaylistFetchError: Error, Equatable, LocalizedError {
    case httpStatus(Int)

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let code):
            switch code {
            case 401, 403: "播放列表拒绝访问（\(code)），请检查地址是否有效。"
            case 404, 410: "播放列表不存在（\(code)）。"
            case 500...599: "播放列表服务器暂时不可用（\(code)）。"
            default: "无法获取播放列表（\(code)）。"
            }
        }
    }
}

struct URLSessionPlaylistFetcher: PlaylistFetching {
    private static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    private let session: URLSession
    private let forSourceInput: Bool

    init(session: URLSession = Self.defaultSession, forSourceInput: Bool = false) {
        self.session = session
        self.forSourceInput = forSourceInput
    }

    func fetch(
        url: URL,
        userAgent: String?,
        headers: [String: String],
        limit: Int,
        allowTruncation: Bool,
        timeout: TimeInterval
    ) async throws -> PlaylistFetchResult {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if let userAgent {
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        }

        let (bytes, response) = try await session.bytes(for: request)
        let task = bytes.task
        defer { task.cancel() }
        try Task.checkCancellation()
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw PlaylistFetchError.httpStatus(http.statusCode)
        }

        let finalURL = response.url ?? url
        let mimeType = response.mimeType
        // 只有添加入口能按响应头结束探测。播放探测仍需正文来识别 FLV 和展开 HLS 清晰度。
        if forSourceInput, allowTruncation, PlaylistFetchResult.ContentType(mimeType) != .unknown {
            return PlaylistFetchResult(data: Data(), finalURL: finalURL, truncated: true, mimeType: mimeType)
        }

        return try await withTaskCancellationHandler {
            var data = Data()
            if response.expectedContentLength > 0 {
                data.reserveCapacity(Int(min(response.expectedContentLength, Int64(limit))))
            }

            var truncated = false
            var checkedJSONPrefix = false
            for try await byte in bytes {
                data.append(byte)
                if data.count >= limit {
                    if !allowTruncation { throw M3UPlaylistError.tooLarge }
                    truncated = true
                    break
                }
                // 流媒体本体可能不会结束，每个签名凑齐时立即检查。
                if allowTruncation, data.count <= 189, PlaylistFetchResult.hasMediaSignature(data) {
                    truncated = true
                    break
                }
                // 未声明 MIME 的索引也交给订阅管理器完整校验，探测连接不等待整个索引。
                if forSourceInput, allowTruncation, !checkedJSONPrefix,
                   byte == UInt8(ascii: "{") || byte == UInt8(ascii: "[") {
                    checkedJSONPrefix = true
                    if LiveParsePluginUpdater.firstMeaningfulByte(in: data) == byte {
                        truncated = true
                        break
                    }
                }
            }
            try Task.checkCancellation()
            return PlaylistFetchResult(data: data, finalURL: finalURL, truncated: truncated, mimeType: mimeType)
        } onCancel: {
            task.cancel()
        }
    }
}
