//
//  UnifiedSourceInputClassifier.swift
//  AngelLiveCore
//

import Foundation

public enum UnifiedSourceInputMode: String, CaseIterable, Sendable {
    case auto, directStream, playlist, pluginSource
}

public enum UnifiedSourceInputResolution: Equatable, Sendable {
    case pluginSources(urls: [String])
    case playlist(url: String, preview: PlaylistPreview)
    case directStream(url: String, suggestedTitle: String)
    case failure(message: String)
}

protocol UnifiedPluginSourceResolving: Sendable {
    func isKey(_ input: String) async -> Bool
    func addSourceFromInput(_ input: String, requireValidIndex: Bool) async -> [String]
}

actor ManagedPluginSourceResolver: UnifiedPluginSourceResolving {
    private var manager: PluginSourceManager?

    init(manager: PluginSourceManager? = nil) {
        self.manager = manager
    }

    func isKey(_ input: String) async -> Bool {
        let keys = PluginSourceKeyService.shared
        // 明确的二进制媒体地址只查缓存，不为其下载口令目录。
        let media = UnifiedSourceInputClassifier.playableURL(input).map(UnifiedSourceInputClassifier.isBinaryMedia)
        if media != true { await keys.fetchKeys() }
        return await keys.resolveKey(input) != nil
    }

    func addSourceFromInput(_ input: String, requireValidIndex: Bool) async -> [String] {
        let sourceManager = manager ?? PluginSourceManager()
        manager = sourceManager
        if requireValidIndex {
            return await sourceManager.addSourceFromInput(input, requireValidIndex: true)
        }
        return await sourceManager.addSourceFromInput(input)
    }
}

/// 插件源交由现有管理器验证和保存。频道列表只返回预览，直播流保留用户输入的原地址。
public struct UnifiedSourceInputClassifier: Sendable {
    private let fetcher: any PlaylistFetching
    private let pluginResolver: any UnifiedPluginSourceResolving
    private let playlistService: PlaylistPlatformService
    private static let probeLimit = 64 * 1024
    private static let probeTimeout: TimeInterval = 8
    private static let invalidAddress = UnifiedSourceInputResolution.failure(message: "请输入有效的链接地址或订阅口令")
    private static let unknownContent = UnifiedSourceInputResolution.failure(message: "无法识别地址内容，请检查地址或手动选择类型")
    private static let cancelled = UnifiedSourceInputResolution.failure(message: "已取消")

    public init() {
        self.init(pluginResolver: ManagedPluginSourceResolver())
    }

    /// 宿主已有管理器时复用其订阅目录和健康状态。
    public init(pluginSourceManager: PluginSourceManager) {
        self.init(pluginResolver: ManagedPluginSourceResolver(manager: pluginSourceManager))
    }

    init(
        fetcher: any PlaylistFetching = URLSessionPlaylistFetcher(forSourceInput: true),
        pluginResolver: any UnifiedPluginSourceResolving,
        playlistService: PlaylistPlatformService = .shared
    ) {
        self.fetcher = fetcher
        self.pluginResolver = pluginResolver
        self.playlistService = playlistService
    }

    public func resolve(_ input: String, mode: UnifiedSourceInputMode = .auto) async -> UnifiedSourceInputResolution {
        guard !Task.isCancelled else { return Self.cancelled }
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(message: "请输入有效的地址或订阅口令") }

        switch mode {
        case .directStream:
            guard let url = Self.playableURL(trimmed) else { return Self.invalidAddress }
            return Self.stream(trimmed, url: url)
        case .playlist:
            return await preview(trimmed)
        case .pluginSource:
            return await addPluginSource(trimmed)
        case .auto:
            break
        }

        let url = Self.playableURL(trimmed)
        if let url, let scheme = url.scheme?.lowercased(), scheme != "http", scheme != "https" {
            return Self.stream(trimmed, url: url)
        }
        if await pluginResolver.isKey(trimmed) {
            return await addPluginSource(trimmed)
        }
        guard !Task.isCancelled else { return Self.cancelled }
        guard let url else { return Self.invalidAddress }
        if url.pathExtension.lowercased() == "json" { return await addPluginSource(trimmed) }
        if Self.isBinaryMedia(url) { return Self.stream(trimmed, url: url) }
        return await probe(trimmed, url: url)
    }

    private func probe(_ input: String, url: URL) async -> UnifiedSourceInputResolution {
        let result: PlaylistFetchResult
        do {
            // URLRequest 的超时只限制空闲时长。持续返回字节的直播连接也要按总时长取消。
            result = try await AsyncDeadline.run(timeout: .seconds(Self.probeTimeout)) {
                try await fetcher.fetch(
                    url: url, userAgent: nil, headers: [:],
                    limit: Self.probeLimit, allowTruncation: true, timeout: Self.probeTimeout
                )
            }
        } catch {
            guard !Self.isCancellation(error) else { return Self.cancelled }
            switch url.pathExtension.lowercased() {
            case "m3u8": return Self.stream(input, url: url)
            case "m3u": return .failure(message: "无法获取播放列表，请检查地址是否可访问")
            default: return .failure(message: "无法访问该地址，请检查网络或地址是否有效")
            }
        }
        guard !Task.isCancelled else { return Self.cancelled }
        switch PlaylistFetchResult.ContentType(result.mimeType) {
        case .media: return Self.stream(input, url: url)
        case .json: return await addPluginSource(input)
        case .html: return Self.unknownContent
        case .unknown: break
        }
        if PlaylistFetchResult.hasMediaSignature(result.data) { return Self.stream(input, url: url) }
        switch M3UPlaylistParser.kind(of: result.data) {
        case .hls: return Self.stream(input, url: url)
        case .channels: return await preview(input)
        case nil: break
        }

        // 普通网页或任意 JSON 不能触发订阅源的乐观保存。
        let first = LiveParsePluginUpdater.firstMeaningfulByte(in: result.data)
        guard first == UInt8(ascii: "{") || first == UInt8(ascii: "[") else { return Self.unknownContent }
        return await addPluginSource(input, requireValidIndex: true)
    }

    private func addPluginSource(_ input: String, requireValidIndex: Bool = false) async -> UnifiedSourceInputResolution {
        guard !Task.isCancelled else { return Self.cancelled }
        let urls = await pluginResolver.addSourceFromInput(input, requireValidIndex: requireValidIndex)
        guard !Task.isCancelled else { return Self.cancelled }
        if requireValidIndex, urls.isEmpty { return .failure(message: "内容不是有效的插件订阅源") }
        guard !urls.isEmpty else { return .failure(message: "无法添加订阅源，请检查地址或订阅口令") }
        return .pluginSources(urls: urls)
    }

    private func preview(_ input: String) async -> UnifiedSourceInputResolution {
        guard !Task.isCancelled else { return Self.cancelled }
        do {
            let preview = try await playlistService.preview(sourceURL: input)
            try Task.checkCancellation()
            return .playlist(url: input, preview: preview)
        } catch {
            guard !Self.isCancellation(error) else { return Self.cancelled }
            return .failure(message: PlaylistPlatformService.userMessage(for: error))
        }
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    private static func stream(_ input: String, url: URL) -> UnifiedSourceInputResolution {
        .directStream(url: input, suggestedTitle: suggestedTitle(from: url))
    }

    static func playableURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "rtmp", "rtmps", "rtsp", "rtsps", "mms", "srt"].contains(scheme),
              url.host?.isEmpty == false else { return nil }
        return url
    }

    static func isBinaryMedia(_ url: URL) -> Bool {
        ["flv", "mp4", "mkv", "ts", "webm", "mov", "m4v", "mp3", "aac", "f4v"].contains(url.pathExtension.lowercased())
    }

    public static func suggestedTitle(from url: URL) -> String {
        let component = url.path(percentEncoded: true).split(separator: "/").last.map(String.init) ?? ""
        let name = (component.removingPercentEncoding ?? component).prefix { $0 != "?" && $0 != "#" }
        let stem = (String(name) as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        if !stem.isEmpty, stem != ".", stem != ".." { return stem }
        return url.host ?? "直播流"
    }
}
