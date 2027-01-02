//
//  PlaylistPlatformService.swift
//  AngelLiveCore
//
//  播放列表平台的数据提供者：拉取、缓存、分组/频道/搜索/播放地址。
//  输出与插件返回值同构的 JSON，经由 LiveParseJSPlatformManager 统一解码。
//

import Foundation

/// 平台调用请求。只携带值类型，跨隔离域安全。
enum PlaylistPlatformRequest: Sendable, Equatable {
    case categories
    case rooms(categoryId: String, page: Int)
    case search(keyword: String, page: Int)
    case playback(roomId: String)
    case roomDetail(roomId: String)
    case liveState(roomId: String)
    case unsupported(function: String)

    /// 把插件函数名与载荷映射为请求；未知函数映射为 unsupported。
    static func make(function: String, payload: [String: Any]) -> PlaylistPlatformRequest {
        func string(_ key: String) -> String {
            if let value = payload[key] as? String { return value }
            if let value = payload[key] as? NSNumber { return value.stringValue }
            return ""
        }
        func page() -> Int {
            (payload["page"] as? Int) ?? Int(string("page")) ?? 1
        }
        switch function {
        case "getCategories", "getCategoryList":
            return .categories
        case "getRooms", "getRoomList":
            return .rooms(categoryId: string("id"), page: page())
        case "search", "searchRooms":
            return .search(keyword: string("keyword"), page: page())
        case "getPlayback", "getPlayArgs":
            return .playback(roomId: string("roomId"))
        case "getRoomDetail", "getLiveLastestInfo":
            return .roomDetail(roomId: string("roomId"))
        case "getLiveState":
            return .liveState(roomId: string("roomId"))
        default:
            return .unsupported(function: function)
        }
    }
}

public struct PlaylistPreview: Equatable, Sendable {
    public let channelCount: Int
    public let groupCount: Int
    public let title: String?
    public let guideCandidates: [PlaylistGuideCandidate]
    let sourceRevision: String
    let data: Data
}

public struct PlaylistRefreshStatus: Sendable, Equatable {
    public let fetchedAt: Date?
    public let channelCount: Int?
    public let lastErrorMessage: String?
}

// MARK: - Service

public actor PlaylistPlatformService {
    public static let shared = PlaylistPlatformService(
        store: .shared,
        fetcher: URLSessionPlaylistFetcher(),
        cacheDirectory: PlaylistPlatformService.defaultCacheDirectory()
    )

    static let pageSize = 60
    static let cacheTTL: TimeInterval = 600
    static let allCategoryId = "__all__"
    static let mainCategoryId = "channels"
    private static let probeLimit = 256 * 1024
    private static let playlistTimeout: TimeInterval = 20
    private static let probeTimeout: TimeInterval = 6

    private struct CacheEntry {
        let revision = UUID()
        let playlist: M3UPlaylist
        let fetchedAt: Date
        let sourceURL: String
    }

    private let store: PlaylistInstanceStore
    private let fetcher: any PlaylistFetching
    private let cacheDirectory: URL?
    private let now: @Sendable () -> Date

    private var memory: [UUID: CacheEntry] = [:]
    private struct Fetch {
        let id: UUID
        let source: String
        let task: Task<(M3UPlaylist, Data), Error>
    }
    private var inflight: [UUID: Fetch] = [:]
    private var catalogs = PlaylistCatalogObservers()
    private var preferredPreviewLines: [ChannelKey: String] = [:]
    private let previewPrivacy: GuidePrivacy?
    private var previewIndex: [UUID: (UUID, [String: Int])] = [:]

    public func catalogChanges() -> AsyncStream<PlaylistCatalogChange> {
        catalogs.stream { [weak self] id in await self?.unsubscribe(id) }
    }

    private func unsubscribe(_ id: UUID) { catalogs.streams[id] = nil }

    /// 只读已核验原文。启动补齐目录不发起播放列表请求，也不常驻所有列表原文。
    public func cachedCatalog(instanceID: UUID) -> PlaylistCatalogSnapshot? {
        cachedCatalog(instanceID: instanceID, publish: true)
    }

    func cachedCatalog(instanceID: UUID, publish: Bool) -> PlaylistCatalogSnapshot? {
        guard let instance = store.instance(id: instanceID) else { return nil }
        let cached = memory[instanceID]
        let valid = cached?.sourceURL == instance.sourceURL
        guard let entry = valid ? cached : readDisk(for: instance) else { return nil }
        let snapshot = PlaylistCatalogSnapshot(instance: instance, playlist: entry.playlist, revision: entry.revision)
        if !valid && publish { catalogs.publish(.published(snapshot)) }
        return snapshot
    }

    private func install(_ entry: CacheEntry, for instance: PlaylistInstance) {
        memory[instance.id] = entry
        if !catalogs.streams.isEmpty {
            catalogs.publish(.published(.init(instance: instance, playlist: entry.playlist, revision: entry.revision)))
        }
    }
    private var lastErrors: [UUID: String] = [:]

    init(
        store: PlaylistInstanceStore,
        fetcher: any PlaylistFetching,
        cacheDirectory: URL?,
        now: @escaping @Sendable () -> Date = { .now },
        previewPrivacy: GuidePrivacy? = nil
    ) {
        self.store = store
        self.fetcher = fetcher
        self.cacheDirectory = cacheDirectory
        self.now = now
        self.previewPrivacy = previewPrivacy
    }

    // MARK: 添加前预检

    /// 拉取并解析地址。用于添加/修改地址前的校验与预览。
    public func preview(sourceURL: String) async throws -> PlaylistPreview {
        let validated = try PlaylistInstanceStore.validatedSourceURL(sourceURL)
        guard let url = URL(string: validated) else { throw PlaylistInstanceError.invalidSourceURL }
        let result = try await fetcher.fetch(
            url: url,
            userAgent: nil,
            headers: [:],
            limit: M3UPlaylistParser.maxByteCount,
            allowTruncation: false,
            timeout: Self.playlistTimeout
        )
        let playlist = try M3UPlaylistParser.parse(result.data)
        return PlaylistPreview(
            channelCount: playlist.channels.count,
            groupCount: playlist.groups.count,
            title: playlist.title,
            guideCandidates: playlist.guideCandidates,
            sourceRevision: PlaylistGuideCandidate.digest(validated),
            data: result.data
        )
    }

    /// 用预检结果作为新实例的首份缓存，避免保存后再拉一次。
    public func seed(_ preview: PlaylistPreview, for instance: PlaylistInstance) {
        guard preview.sourceRevision == PlaylistGuideCandidate.digest(instance.sourceURL),
              store.instance(id: instance.id)?.sourceURL == instance.sourceURL,
              let playlist = try? M3UPlaylistParser.parse(preview.data) else { return }
        inflight.removeValue(forKey: instance.id)?.task.cancel()
        let fetchedAt = now()
        install(CacheEntry(playlist: playlist, fetchedAt: fetchedAt, sourceURL: instance.sourceURL), for: instance)
        lastErrors[instance.id] = nil
        writeDisk(preview.data, id: instance.id, sourceURL: instance.sourceURL)
    }

    // MARK: 刷新与状态

    @discardableResult
    public func refresh(instanceID: UUID) async throws -> Int {
        guard let instance = await store.warmUp().first(where: { $0.id == instanceID }) else {
            throw PlaylistInstanceError.notFound
        }
        return try await fetchAndCache(instance).channels.count
    }

    public func status(instanceID: UUID) -> PlaylistRefreshStatus {
        if let instance = store.instance(id: instanceID), memory[instanceID]?.sourceURL != instance.sourceURL {
            memory[instanceID] = nil
            if let disk = readDisk(for: instance) { install(disk, for: instance) }
        }
        let entry = memory[instanceID]
        return PlaylistRefreshStatus(
            fetchedAt: entry?.fetchedAt ?? diskFetchedAt(id: instanceID),
            channelCount: entry?.playlist.channels.count,
            lastErrorMessage: lastErrors[instanceID]
        )
    }

    public func removeCache(instanceID: UUID) async {
        previewIndex[instanceID] = nil
        preferredPreviewLines = preferredPreviewLines.filter { $0.key.instanceID != instanceID }
        memory[instanceID] = nil
        catalogs.publish(.removed(instanceID))
        inflight[instanceID]?.task.cancel()
        inflight[instanceID] = nil
        lastErrors[instanceID] = nil
        if let fileURL = diskURL(id: instanceID) {
            try? FileManager.default.removeItem(at: fileURL)
            try? FileManager.default.removeItem(at: fileURL.appendingPathExtension("source"))
        }
        guard self === Self.shared, store.instance(id: instanceID) == nil else { return }
        do {
            let privacy = try await currentPreviewPrivacy()
            try await PreviewSnapshotStore.shared.remove(scope: privacy.scope, instanceID: instanceID)
        } catch {
            Logger.warning("未能移除已删除列表的预览分区", category: .general)
        }
    }

    // MARK: 平台调用

    public func recordSuccessfulPreviewLine(for key: ChannelKey, originalURL: URL) async throws {
        let privacy = try await currentPreviewPrivacy()
        guard privacy.scope == key.scope else { throw GuideSettingsError.accountChanged }
        preferredPreviewLines[key] = privacy.key([originalURL.absoluteString])
    }

    private func currentPreviewPrivacy() async throws -> GuidePrivacy {
        if let previewPrivacy { return previewPrivacy }
        return try await GuideSettingsStore.shared.currentPrivacy()
    }

    public func cachedPreviewInput(for key: ChannelKey) async throws -> PlaylistPreviewInput? {
        try await previewSource(for: key)?.input
    }

    /// 非网络预览线路仍可使用在播帧与节目海报，绝不因此向调度器开放该线路。
    public func cachedPreviewIdentity(for key: ChannelKey) async throws -> PreviewIdentity? {
        try await previewSource(for: key)?.identity
    }

    /// 不走 playlist(for:)、缺失补拉或清晰度探测。相同 roomID 的不同元组一律拒绝。
    private func previewSource(for key: ChannelKey) async throws -> (identity: PreviewIdentity, input: PlaylistPreviewInput?)? {
        let privacy = try await currentPreviewPrivacy()
        guard privacy.scope == key.scope, let instance = store.instance(id: key.instanceID) else { return nil }
        let cached = memory[instance.id]
        guard let entry = cached?.sourceURL == instance.sourceURL ? cached : readDisk(for: instance) else { return nil }
        if previewIndex[instance.id]?.0 != entry.revision {
            var index: [String: Int] = [:]
            for (offset, channel) in entry.playlist.channels.enumerated() {
                let room = Self.roomId(for: channel)
                index[room] = index[room] == nil ? offset : -1
            }
            previewIndex[instance.id] = (entry.revision, index)
        }
        guard let index = previewIndex[instance.id]?.1[key.roomID], index >= 0 else { return nil }
        let channel = entry.playlist.channels[index]
        let input = PlaylistPreviewInput.select(channel, key: key, source: instance.sourceURL,
                                                preferred: preferredPreviewLines[key], privacy: privacy)
        if let input { return (input.identity, input) }
        let identity = PreviewIdentity(key: key, sourceRevision: privacy.key([instance.sourceURL]),
                                       contentRevision: privacy.key([channel.name, channel.group] + channel.lines.map(\.url)))
        return (identity, nil)
    }

    /// 读取频道的第一条原始线路，不探测流内容或展开清晰度。
    public func originalStreamURL(instanceID: UUID, roomId: String) async -> URL? {
        guard let instance = await store.warmUp().first(where: { $0.id == instanceID }) else { return nil }
        let roomId = roomId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !roomId.isEmpty,
              let channel = try? await channel(roomId: roomId, in: instance),
              store.instance(id: instanceID)?.sourceURL == instance.sourceURL,
              let line = channel.lines.first else { return nil }
        return PlatformHostBehavior.validatedOriginalURL(line.url.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 返回与插件同构的 JSON 数据。
    func handle(_ request: PlaylistPlatformRequest, instanceID: UUID) async throws -> Data {
        guard let instance = await store.warmUp().first(where: { $0.id == instanceID }) else {
            throw LiveParseError.liveParseError("播放列表不可用", "该播放列表已被删除或尚未同步到此设备。")
        }
        let liveType = instance.liveType.rawValue

        switch request {
        case .categories:
            let playlist = try await playlist(for: instance)
            return try json(Self.categoriesPayload(for: playlist))

        case .rooms(let categoryId, let page):
            let playlist = try await playlist(for: instance)
            let channels: [M3UPlaylistChannel]
            if categoryId == Self.allCategoryId || categoryId.isEmpty {
                channels = playlist.channels
            } else {
                channels = playlist.channels.filter { Self.groupId($0.group) == categoryId }
            }
            return try json(Self.page(channels, page: page).map(Self.roomPayload))

        case .search(let keyword, let page):
            let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return try json([[String: Any]]()) }
            let playlist = try await playlist(for: instance)
            let matches = playlist.channels.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
            return try json(Self.page(matches, page: page).map(Self.roomPayload))

        case .roomDetail(let roomId):
            let channel = try await channel(roomId: roomId, in: instance)
            return try json(Self.roomPayload(channel))

        case .liveState(let roomId):
            let exists = (try? await channel(roomId: roomId, in: instance)) != nil
            return try json(["liveState": exists ? "1" : "0"])

        case .playback(let roomId):
            let channel = try await channel(roomId: roomId, in: instance)
            let cdns = try await playbackPayload(for: channel, roomId: roomId, liveType: liveType)
            return try json(cdns)

        case .unsupported(let function):
            throw LiveParseError.liveParseError("不支持的操作", "播放列表平台不支持 \(function)。")
        }
    }

    // MARK: - 缓存

    private func playlist(for instance: PlaylistInstance) async throws -> M3UPlaylist {
        if let entry = memory[instance.id], entry.sourceURL == instance.sourceURL {
            if now().timeIntervalSince(entry.fetchedAt) >= Self.cacheTTL {
                refreshInBackground(instance)
            }
            return entry.playlist
        }
        if let disk = readDisk(for: instance) {
            install(disk, for: instance)
            if now().timeIntervalSince(disk.fetchedAt) >= Self.cacheTTL {
                refreshInBackground(instance)
            }
            return disk.playlist
        }
        return try await fetchAndCache(instance)
    }

    /// 过期后先返回旧数据，后台刷新成功再替换（stale-while-revalidate）。
    private func refreshInBackground(_ instance: PlaylistInstance) {
        guard inflight[instance.id] == nil else { return }
        Task { _ = try? await self.fetchAndCache(instance) }
    }

    private func fetchAndCache(_ instance: PlaylistInstance) async throws -> M3UPlaylist {
        if let pending = inflight[instance.id] {
            if pending.source == instance.sourceURL {
                let result = try await pending.task.value
                guard store.instance(id: instance.id)?.sourceURL == pending.source,
                      !pending.task.isCancelled else { throw CancellationError() }
                return result.0
            }
            pending.task.cancel()
        }
        let fetcher = self.fetcher
        let sourceURL = instance.sourceURL
        let task = Task<(M3UPlaylist, Data), Error> {
            guard let url = URL(string: sourceURL) else { throw PlaylistInstanceError.invalidSourceURL }
            let result = try await fetcher.fetch(
                url: url,
                userAgent: nil,
                headers: [:],
                limit: M3UPlaylistParser.maxByteCount,
                allowTruncation: false,
                timeout: Self.playlistTimeout
            )
            return (try M3UPlaylistParser.parse(result.data), result.data)
        }
        let id = UUID()
        inflight[instance.id] = Fetch(id: id, source: sourceURL, task: task)
        defer { if inflight[instance.id]?.id == id { inflight[instance.id] = nil } }

        do {
            let (playlist, data) = try await task.value
            // 等待期间实例可能已被删除或改了地址，旧请求不回写。
            guard inflight[instance.id]?.id == id, store.instance(id: instance.id)?.sourceURL == sourceURL else {
                throw CancellationError()
            }
            install(CacheEntry(playlist: playlist, fetchedAt: now(), sourceURL: sourceURL), for: instance)
            lastErrors[instance.id] = nil
            writeDisk(data, id: instance.id, sourceURL: sourceURL)
            return playlist
        } catch {
            if inflight[instance.id]?.id == id, store.instance(id: instance.id)?.sourceURL == sourceURL {
                lastErrors[instance.id] = Self.userMessage(for: error)
            }
            throw Self.presentable(error)
        }
    }

    private func channel(roomId: String, in instance: PlaylistInstance) async throws -> M3UPlaylistChannel {
        if let found = try await playlist(for: instance).channels.first(where: { Self.roomId(for: $0) == roomId }) {
            return found
        }
        // 索引未命中时强制刷新一次（频道可能刚加入列表）。
        if let found = try? await fetchAndCache(instance).channels.first(where: { Self.roomId(for: $0) == roomId }) {
            return found
        }
        throw LiveParseError.liveParseError("频道不可用", "该频道已不在播放列表中。")
    }

    // MARK: - 播放地址

    private func playbackPayload(for channel: M3UPlaylistChannel, roomId: String, liveType: String) async throws -> [[String: Any]] {
        let fetcher = self.fetcher
        let expanded = await AsyncDeadline.map(channel.lines) { line -> Result<[PlaybackQuality], Error> in
            do { return .success(try await Self.qualities(for: line, fetcher: fetcher)) }
            catch { return .failure(error) }
        }
        try Task.checkCancellation()
        return try channel.lines.indices.map { index in
            Self.linePayload(
                channel.lines[index], index: index, qualities: try expanded[index].get(),
                roomId: roomId, liveType: liveType
            )
        }
    }

    static func linePayload(
        _ line: M3UPlaylistLine, index: Int, qualities: [PlaybackQuality], roomId: String, liveType: String
    ) -> [String: Any] {
        [
            "cdn": "线路 \(index + 1)",
            "qualitys": qualities.map { quality in
                var detail: [String: Any] = [
                    "roomId": roomId,
                    "title": quality.title,
                    "qn": quality.qn,
                    "url": quality.url,
                    "liveCodeType": quality.codeType.rawValue,
                    "liveType": liveType
                ]
                if let userAgent = line.userAgent { detail["userAgent"] = userAgent }
                if !line.headers.isEmpty { detail["headers"] = line.headers }
                if let resolution = quality.resolution {
                    detail["width"] = resolution.width
                    detail["height"] = resolution.height
                }
                return detail
            }
        ]
    }

    struct PlaybackQuality: Sendable, Equatable {
        let title: String
        let url: String
        let qn: Int
        let codeType: LiveCodeType
        var resolution: LiveVideoResolution?
    }

    /// 内容嗅探：master m3u8 展开为「自动」+ 各清晰度；FLV 文件头标记为 flv；其余原样透传。
    static func qualities(for line: M3UPlaylistLine, fetcher: any PlaylistFetching) async throws -> [PlaybackQuality] {
        try Task.checkCancellation()
        let fallback = [PlaybackQuality(title: "默认", url: line.url, qn: 0, codeType: codeType(forURL: line.url))]
        guard let url = URL(string: line.url),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              !UnifiedSourceInputClassifier.isBinaryMedia(url) else { return fallback }
        let result: PlaylistFetchResult
        do {
            // URLRequest's inactivity timeout alone does not bound a slow, continuous stream.
            result = try await AsyncDeadline.run(timeout: .seconds(probeTimeout)) {
                try await fetcher.fetch(
                    url: url, userAgent: line.userAgent, headers: line.headers,
                    limit: probeLimit, allowTruncation: true, timeout: probeTimeout
                )
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return fallback
        }
        if result.data.starts(with: Array("FLV".utf8)) {
            return [PlaybackQuality(title: "默认", url: line.url, qn: 0, codeType: .flv)]
        }
        guard !result.truncated, let text = String(data: result.data, encoding: .utf8),
              let variants = HLSMasterPlaylistParser.variants(in: text, baseURL: result.finalURL) else {
            return fallback
        }
        if variants.count == 1, let variant = variants.first {
            // 只有一档时保留原地址，交给播放器按 master 处理。
            return [PlaybackQuality(title: variant.title, url: line.url, qn: 0, codeType: .hls, resolution: variant.resolution)]
        }
        let count = variants.count
        return [PlaybackQuality(title: "自动", url: line.url, qn: count + 1, codeType: .hls)]
            + variants.enumerated().map { offset, variant in
                PlaybackQuality(title: variant.title, url: variant.url, qn: count - offset, codeType: .hls, resolution: variant.resolution)
            }
    }

    static func codeType(forURL url: String) -> LiveCodeType {
        let path = URL(string: url)?.path.lowercased() ?? ""
        return path.hasSuffix(".flv") ? .flv : .hls
    }

    private func json(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed])
    }

    // MARK: - 错误

    public static func userMessage(for error: Error) -> String {
        if let error = error as? LocalizedError, let description = error.errorDescription {
            return description
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return "连接播放列表超时。"
            case .notConnectedToInternet, .networkConnectionLost: return "网络不可用。"
            case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost: return "无法连接到播放列表服务器。"
            case .appTransportSecurityRequiresSecureConnection: return "该地址需要使用 https。"
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
                return "播放列表服务器的安全连接失败。"
            default: return "无法访问播放列表。"
            }
        }
        return "无法加载播放列表。"
    }

    static func presentable(_ error: Error) -> Error {
        if error is CancellationError || error is LiveParseError { return error }
        return LiveParseError.liveParseError("播放列表加载失败", userMessage(for: error))
    }

    // MARK: - 磁盘缓存

    static func defaultCacheDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("AngelLivePlaylists", isDirectory: true)
    }

    private func diskURL(id: UUID) -> URL? {
        cacheDirectory?.appendingPathComponent(id.uuidString.lowercased(), isDirectory: false)
    }

    private func writeDisk(_ data: Data, id: UUID, sourceURL: String) {
        guard let cacheDirectory, let fileURL = diskURL(id: id) else { return }
        do {
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            // 记录来源地址的摘要而非地址本身，地址变化后旧缓存作废。
            try Data(Self.stableHash(sourceURL).utf8).write(
                to: fileURL.appendingPathExtension("source"),
                options: [.atomic]
            )
        } catch {
            Logger.warning("Playlist cache write failed: \(type(of: error))", category: .general)
        }
    }

    private func readDisk(for instance: PlaylistInstance) -> CacheEntry? {
        guard let fileURL = diskURL(id: instance.id),
              let marker = try? Data(contentsOf: fileURL.appendingPathExtension("source")),
              String(data: marker, encoding: .utf8) == Self.stableHash(instance.sourceURL),
              let data = try? Data(contentsOf: fileURL),
              let playlist = try? M3UPlaylistParser.parse(data),
              let fetchedAt = diskFetchedAt(id: instance.id) else {
            return nil
        }
        return CacheEntry(playlist: playlist, fetchedAt: fetchedAt, sourceURL: instance.sourceURL)
    }

    private func diskFetchedAt(id: UUID) -> Date? {
        guard let fileURL = diskURL(id: id) else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
    }
}
