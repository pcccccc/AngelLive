import Foundation

/// 保留在内存，一次只交付一条经过授权的原始线路。
public struct PlaylistPreviewInput: Sendable, CustomStringConvertible {
    public let identity: PreviewIdentity
    public let url: URL
    public let manifestHeaders: [String: String]
    public let streamHeaders: [String: String]
    public var description: String { "PlaylistPreviewInput" }

    public static func validatePublicDestination(_ url: URL) async throws {
        guard let url = PlaylistGuideCandidate.normalized(url.absoluteString),
              let host = url.host(percentEncoded: false) else { throw GuideIssue.invalidAddress }
        try await GuideDownload.validatePublicHost(host)
    }

    public init?(identity: PreviewIdentity, url: URL, manifestHeaders: [String: String] = [:],
                 streamHeaders: [String: String] = [:]) {
        guard let url = PlaylistGuideCandidate.normalized(url.absoluteString) else { return nil }
        self.identity = identity
        self.url = url
        self.manifestHeaders = Self.filtered(manifestHeaders)
        self.streamHeaders = Self.filtered(streamHeaders)
    }

    static func filtered(_ input: [String: String]) -> [String: String] {
        let blocked: Set<String> = ["host", "cookie", "cookie2", "proxy-authorization", "proxy-connection",
            "connection", "transfer-encoding", "content-length", "range", "accept-encoding", "upgrade", "te", "trailer"]
        var result: [String: String] = [:]
        for (key, value) in input.sorted(by: { $0.key < $1.key }) {
            let name = key.lowercased()
            guard key.wholeMatch(of: /[a-zA-Z0-9!#$%&'*+.^_\x60|~-]+/) != nil,
                  !blocked.contains(name), !value.isEmpty,
                  value.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { continue }
            result[name] = value
        }
        return result
    }

    static func select(_ channel: M3UPlaylistChannel, key: ChannelKey, source: String,
                       preferred: String?, privacy: GuidePrivacy) -> Self? {
        let lines = channel.lines
        let line = preferred.flatMap { digest in lines.first { privacy.key([$0.url]) == digest } }
        guard let line = line ?? lines.first(where: { PlaylistGuideCandidate.normalized($0.url) != nil }),
              let url = PlaylistGuideCandidate.normalized(line.url) else { return nil }
        let manifest = filtered(line.lineMetadata?.manifestHeaders ?? [:])
        let stream = filtered(line.lineMetadata?.streamHeaders ?? [:])
        func components(_ headers: [String: String]) -> [String] {
            headers.sorted { $0.key < $1.key }.flatMap { [$0.key, $0.value] }
        }
        let parts = [channel.group, channel.name, line.url, "manifest", String(manifest.count)]
            + components(manifest) + ["stream"] + components(stream)
        let identity = PreviewIdentity(key: key, sourceRevision: privacy.key([source]), contentRevision: privacy.key(parts))
        return Self(identity: identity, url: url, manifestHeaders: manifest, streamHeaders: stream)
    }
}

struct PreviewLineHeaders {
    var userAgent: String?
    var values: [String: String] = [:]
    mutating func merge(_ other: Self) {
        userAgent = other.userAgent ?? userAgent
        values.merge(other.values) { _, latest in latest }
    }
    var headers: [String: String] {
        var result = values
        if let userAgent { result["User-Agent"] = userAgent }
        return result
    }
}
