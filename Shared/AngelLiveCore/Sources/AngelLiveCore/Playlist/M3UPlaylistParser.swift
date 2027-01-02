//
//  M3UPlaylistParser.swift
//  AngelLiveCore
//
//  宿主原生的 m3u 播放列表解析（IPTV）。纯函数、无 I/O，便于 fixture 测试。
//

import Foundation

public struct M3UPlaylistLine: Equatable, Sendable {
    public let url: String
    public let userAgent: String?
    public let headers: [String: String]

    public let lineMetadata: PlaylistLineMetadata?

    public init(url: String, userAgent: String? = nil, headers: [String: String] = [:],
                lineMetadata: PlaylistLineMetadata? = nil) {
        self.lineMetadata = lineMetadata
        self.url = url
        self.userAgent = userAgent
        self.headers = headers
    }
}

public struct M3UPlaylistChannel: Equatable, Sendable {
    public let group: String
    public let name: String
    public internal(set) var logo: String?
    public internal(set) var guide = PlaylistGuideMetadata()
    public var tvgID: String? { guide.tvgID }
    public var tvgName: String? { guide.tvgName }
    public var channelNumber: String? { guide.channelNumber }
    /// 同一 (分组, 频道名) 的多条地址按出现顺序合并为多条线路。
    public internal(set) var lines: [M3UPlaylistLine]
}

public struct M3UPlaylist: Equatable, Sendable {
    public let title: String?
    public let channels: [M3UPlaylistChannel]
    public internal(set) var guideCandidates: [PlaylistGuideCandidate] = []
    public internal(set) var defaultCatchup: CatchupDescriptor?

    /// 分组按首次出现顺序排列。
    public var groups: [String] {
        var seen = Set<String>()
        return channels.compactMap { seen.insert($0.group).inserted ? $0.group : nil }
    }
}

public enum M3UPlaylistError: Error, Equatable, LocalizedError {
    case notPlaylist
    case unsupportedEncoding
    case noChannels
    case tooLarge

    public var errorDescription: String? {
        switch self {
        case .notPlaylist: "内容不是 m3u 播放列表。"
        case .unsupportedEncoding: "无法识别播放列表的文本编码。"
        case .noChannels: "播放列表中没有识别到频道。"
        case .tooLarge: "播放列表过大，无法加载。"
        }
    }
}

public enum M3UPlaylistParser {
    public static let defaultGroupName = "未分组"
    /// 防止把非播放列表的大文件读入内存；按真实列表量级留足余量。
    public static let maxByteCount = 20 * 1024 * 1024
    public static let maxChannelCount = 50_000

    private static let playableSchemes: Set<String> = ["http", "https"]

    // IPTV 也有自定义的 #EXT-X- 指令，只匹配独立行上的完整 HLS 标签名。
    private static let hlsTags: Set<String> = [
        "#EXT-X-TARGETDURATION", "#EXT-X-MEDIA-SEQUENCE", "#EXT-X-DISCONTINUITY-SEQUENCE",
        "#EXT-X-ENDLIST", "#EXT-X-PLAYLIST-TYPE", "#EXT-X-I-FRAMES-ONLY", "#EXT-X-BYTERANGE",
        "#EXT-X-DISCONTINUITY", "#EXT-X-KEY", "#EXT-X-MAP", "#EXT-X-PROGRAM-DATE-TIME",
        "#EXT-X-DATERANGE", "#EXT-X-GAP", "#EXT-X-BITRATE", "#EXT-X-PART", "#EXT-X-PART-INF",
        "#EXT-X-SERVER-CONTROL", "#EXT-X-SKIP", "#EXT-X-PRELOAD-HINT", "#EXT-X-RENDITION-REPORT",
        "#EXT-X-MEDIA", "#EXT-X-STREAM-INF", "#EXT-X-I-FRAME-STREAM-INF", "#EXT-X-SESSION-DATA",
        "#EXT-X-SESSION-KEY", "#EXT-X-CONTENT-STEERING", "#EXT-X-INDEPENDENT-SEGMENTS",
        "#EXT-X-START", "#EXT-X-DEFINE", "#EXT-X-VERSION"
    ]

    /// 兼容已有订阅入口，只把频道列表交给播放列表平台。
    public static func looksLikePlaylist(_ data: Data) -> Bool {
        looksLikeChannelPlaylist(data)
    }

    public static func looksLikeHLSStream(_ data: Data) -> Bool {
        kind(of: data) == .hls
    }

    public static func looksLikeChannelPlaylist(_ data: Data) -> Bool {
        kind(of: data) == .channels
    }

    enum Kind { case hls, channels }

    /// 标签均为 ASCII，按字节定位，避免要求探测前缀恰好在多字节字符边界结束。
    static func kind(of data: Data) -> Kind? {
        guard hasHeader(data) else { return nil }
        var remaining = data[...]
        while let newline = remaining.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            remaining = remaining[(newline + 1)...].drop(while: isWhitespace)
            if isHLSTag(remaining) { return .hls }
        }
        return .channels
    }

    private static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    private static func hasHeader(_ data: Data) -> Bool {
        let payload = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data
        let body = payload.drop(while: isWhitespace)
        let header = "#EXTM3U".utf8
        guard body.starts(with: header) else { return false }
        return body.dropFirst(header.count).first.map(isWhitespace) ?? true
    }

    private static func isHLSTag<Bytes: Collection>(_ line: Bytes) -> Bool where Bytes.Element == UInt8 {
        guard line.starts(with: "#EXT-X-".utf8) else { return false }
        let tag = line.prefix { $0 != UInt8(ascii: ":") && $0 != 0x0A && $0 != 0x0D }
        return hlsTags.contains(String(decoding: tag, as: UTF8.self).trimmingCharacters(in: .whitespaces))
    }

    /// UTF-8 严格解码，失败回退 GB18030；仍失败不做静默乱码解析。
    public static func decodeText(_ data: Data) throws -> String {
        var payload = data
        if payload.starts(with: [0xEF, 0xBB, 0xBF]) { payload = payload.dropFirst(3) }
        if let text = String(data: payload, encoding: .utf8) {
            return text
        }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        ))
        if let text = String(data: payload, encoding: gb18030) {
            return text
        }
        throw M3UPlaylistError.unsupportedEncoding
    }

    public static func parse(_ data: Data) throws -> M3UPlaylist {
        guard data.count <= maxByteCount else { throw M3UPlaylistError.tooLarge }
        guard hasHeader(data) else { throw M3UPlaylistError.notPlaylist }
        return try parse(text: decodeText(data))
    }

    public static func parse(text: String) throws -> M3UPlaylist {
        var title: String?
        var channels: [M3UPlaylistChannel] = []
        struct Identity: Hashable { let group, name: String }
        var indexByKey: [Identity: Int] = [:]
        var candidates: [PlaylistGuideCandidate] = []
        var defaults: CatchupDescriptor?
        var scopes = Set<PlaylistLineMetadata.HeaderScope>()

        var pending: (attributes: [String: String], name: String)?
        var pendingGroup: String?
        var pendingUserAgent: String?
        var pendingHeaders: [String: String] = [:]
        var manifest = PreviewLineHeaders()
        var stream = PreviewLineHeaders()
        var sawHeader = false

        func resetPending() {
            scopes.removeAll()
            pending = nil
            pendingGroup = nil
            pendingUserAgent = nil
            pendingHeaders = [:]
            manifest = PreviewLineHeaders()
            stream = PreviewLineHeaders()
        }

        let body = text.first == "\u{FEFF}" ? text.dropFirst() : text[...]
        for rawLine in body.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            if !sawHeader {
                guard line.prefix(while: { !$0.isWhitespace }) == "#EXTM3U" else { throw M3UPlaylistError.notPlaylist }
                let header = PlaylistAttributes(line.dropFirst(7), hasDisplayName: false)
                candidates = header.candidates
                defaults = CatchupDescriptor.parse(header.values, header: true)
                sawHeader = true
                continue
            }

            if isHLSTag(line.utf8) { throw M3UPlaylistError.notPlaylist }
            if line.hasPrefix("#EXTINF:") {
                pending = parseExtInf(String(line.dropFirst("#EXTINF:".count)))
                continue
            }
            if line.hasPrefix("#PLAYLIST:") {
                let value = line.dropFirst("#PLAYLIST:".count).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty, title == nil { title = value }
                continue
            }
            if line.hasPrefix("#EXTGRP:") {
                let value = line.dropFirst("#EXTGRP:".count).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { pendingGroup = value }
                continue
            }
            if line.hasPrefix("#EXTVLCOPT:") {
                scopes.insert(.common)
                let option = String(line.dropFirst("#EXTVLCOPT:".count))
                var options = PreviewLineHeaders()
                applyVLCOption(option, userAgent: &options.userAgent, headers: &options.values)
                manifest.merge(options)
                stream.merge(options)
                applyVLCOption(String(line.dropFirst("#EXTVLCOPT:".count)), userAgent: &pendingUserAgent, headers: &pendingHeaders)
                continue
            }
            if line.hasPrefix("#KODIPROP:") {
                let key = line.prefix { $0 != "=" }.lowercased()
                let property = String(line.dropFirst("#KODIPROP:".count))
                var options = PreviewLineHeaders()
                applyKodiProperty(property, userAgent: &options.userAgent, headers: &options.values)
                if key.hasSuffix("stream_headers") {
                    scopes.insert(.stream)
                    stream.merge(options)
                }
                if key.hasSuffix("manifest_headers") {
                    scopes.insert(.manifest)
                    manifest.merge(options)
                }
                applyKodiProperty(String(line.dropFirst("#KODIPROP:".count)), userAgent: &pendingUserAgent, headers: &pendingHeaders)
                continue
            }
            if line.hasPrefix("#") {
                // 非标准扩展指令一律忽略。
                continue
            }

            // URL 行：只接受带 EXTINF 的条目，裸地址没有可展示的频道名。
            guard let info = pending else {
                resetPending()
                continue
            }
            guard let scheme = URL(string: line)?.scheme?.lowercased(), playableSchemes.contains(scheme) else {
                resetPending()
                continue
            }

            let name = info.name
            guard !name.isEmpty else {
                resetPending()
                continue
            }
            let group = nonEmpty(info.attributes["group-title"]) ?? pendingGroup ?? defaultGroupName
            var metadata = PlaylistLineMetadata(info.attributes, defaults: defaults, scopes: scopes)
            metadata.manifestHeaders = manifest.headers
            metadata.streamHeaders = stream.headers
            let entry = M3UPlaylistLine(url: line, userAgent: pendingUserAgent, headers: pendingHeaders,
                                        lineMetadata: metadata)
            let key = Identity(group: group, name: name)
            if let index = indexByKey[key] {
                channels[index].guide.include(metadata)
                if channels[index].logo == nil { channels[index].logo = metadata.logo }
                if !channels[index].lines.contains(where: { $0.url == entry.url }) {
                    channels[index].lines.append(entry)
                }
            } else {
                guard channels.count < maxChannelCount else { throw M3UPlaylistError.tooLarge }
                indexByKey[key] = channels.count
                channels.append(M3UPlaylistChannel(
                    group: group,
                    name: name,
                    logo: metadata.logo,
                    lines: [entry]
                ))
                channels[channels.count - 1].guide.include(metadata)
            }
            resetPending()
        }

        guard sawHeader else { throw M3UPlaylistError.notPlaylist }
        guard !channels.isEmpty else { throw M3UPlaylistError.noChannels }
        return M3UPlaylist(title: title, channels: channels, guideCandidates: candidates, defaultCatchup: defaults)
    }

    // MARK: - EXTINF

    /// `-1 key="value" key2="value, with comma",频道名`：频道名从属性区之后第一个引号外逗号开始，
    /// 名称本身可含 `#`、逗号与全角标点。
    static func parseExtInf(_ body: String) -> (attributes: [String: String], name: String) {
        let parsed = PlaylistAttributes(body[...], hasDisplayName: true)
        let attributes = parsed.values
        let name = parsed.name
        let fallbackName = nonEmpty(attributes["tvg-name"]) ?? ""
        return (attributes, name.isEmpty ? fallbackName : name)
    }

    // MARK: - 请求头类扩展

    private static func applyVLCOption(_ option: String, userAgent: inout String?, headers: inout [String: String]) {
        guard let equals = option.firstIndex(of: "=") else { return }
        let key = option[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
        let value = option[option.index(after: equals)...].trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return }
        switch key {
        case "http-user-agent":
            userAgent = value
        case "http-referrer", "http-referer":
            headers["Referer"] = value
        case "http-origin":
            headers["Origin"] = value
        default:
            break
        }
    }

    /// `inputstream.adaptive.stream_headers=User-Agent=a&Referer=b`（值为 URL 编码）。
    private static func applyKodiProperty(_ property: String, userAgent: inout String?, headers: inout [String: String]) {
        guard let equals = property.firstIndex(of: "=") else { return }
        let key = property[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
        guard key.hasSuffix("stream_headers") || key.hasSuffix("manifest_headers") else { return }
        let value = String(property[property.index(after: equals)...])
        for pair in value.split(separator: "&") {
            guard let pairEquals = pair.firstIndex(of: "=") else { continue }
            let rawName = String(pair[..<pairEquals])
            let rawValue = String(pair[pair.index(after: pairEquals)...])
            let name = (rawName.removingPercentEncoding ?? rawName).trimmingCharacters(in: .whitespaces)
            let headerValue = (rawValue.removingPercentEncoding ?? rawValue).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !headerValue.isEmpty else { continue }
            if name.lowercased() == "user-agent" {
                userAgent = headerValue
            } else {
                headers[name] = headerValue
            }
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        return value
    }
}
