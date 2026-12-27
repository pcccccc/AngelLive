import Foundation

@MainActor
public enum VodHostRouting {
    public static func declaresVod(_ room: LiveModel) -> Bool {
        selectedManifest(for: room).map { declaresVod($0.manifest) } ?? false
    }

    public static func isVod(_ room: LiveModel) -> Bool {
        guard let resolved = selectedManifest(for: room) else { return false }
        return VodPluginPolicy.isSupported(resolved) || VodPluginPolicy.isLongVideoSupported(resolved.manifest)
    }

    public static func usesDirectPlayer(_ room: LiveModel) -> Bool {
        selectedManifest(for: room).map { usesDirectPlayer($0.manifest) } ?? false
    }

    public static func preferredOrientation(for room: LiveModel) -> HostContentOrientation {
        preferredOrientation(for: selectedManifest(for: room)?.manifest)
    }

    static func declaresVod(_ manifest: LiveParsePluginManifest) -> Bool {
        VodPluginPolicy.declaresVodContent(manifest) || VodPluginPolicy.isLongVideoSupported(manifest)
    }

    static func isVod(_ plugin: LiveParseLoadedPlugin) -> Bool {
        VodPluginPolicy.isSupported(plugin) || VodPluginPolicy.isLongVideoSupported(plugin.manifest)
    }

    static func usesDirectPlayer(_: LiveParsePluginManifest) -> Bool {
        false
    }

    static func preferredOrientation(for manifest: LiveParsePluginManifest?) -> HostContentOrientation {
        manifest?.hostBehavior?.declaredOrientation ?? .landscape
    }

    public static func model(for room: LiveModel) -> VodPlaybackModel {
        #if DEBUG
        if PosterDemoPage.current != nil, room.liveType == PosterDemoSource.vod.type {
            let work: VodDemoWork = room.roomId == "work-1" ? .movie : .series
            return work.makeModel(progressStore: .shared, roomOverride: room) { try await VodDemoMedia.shared.prepare() }
        }
        if let work = VodDemoWork.matching(room), let sandbox = try? VodDemoSandbox.current.get() {
            return work.makeModel(progressStore: sandbox.progress)
        }
        #endif
        return VodPlaybackModel(room: room)
    }

    static func selectedManifest(for room: LiveModel) -> LiveParseResolvedManifest? {
        #if DEBUG
        if VodDemoWork.isEnabled {
            guard let work = VodDemoWork.matching(room), let sandbox = try? VodDemoSandbox.current.get() else { return nil }
            return try? sandbox.pluginManager.resolveManifest(pluginId: work.pluginID)
        }
        #endif
        guard let platform = SandboxPluginCatalog.platform(for: room.liveType) else { return nil }
        return try? LiveParsePlugins.shared.resolveManifest(pluginId: platform.pluginId)
    }
}

public extension VodWorkDetail {
    func displayTags(sourceCount: Int) -> [String] {
        sourceCount > 1 ? ["多线路"] : []
    }

    func displayMetadata(formatTime: (Double) -> String) -> String {
        var parts = year.map { [String($0)] } ?? []
        parts.append(kind == .movie ? "电影" : "剧集")
        if kind == .series {
            if hasExplicitSeasons { parts.append("共 \(seasons.count) 季") }
            parts.append("\(episodes.count) 集")
        } else if let duration = episodes.first?.durationHint {
            parts.append(formatTime(duration))
        }
        return parts.joined(separator: " · ")
    }

    func playTitle(for episode: VodEpisode, snapshot: VodProgressSnapshot?, formatTime: (Double) -> String) -> String {
        let progress = snapshot?.episodes[episode.id]
        let position = progress?.completed == false ? progress?.position ?? 0 : 0
        guard position > 0 || (snapshot?.lastEpisodeID != nil && snapshot?.lastEpisodeID != episode.id) else {
            return "立即播放"
        }
        let prefix = kind == .series ? "第 \(episode.number) 集 " : ""
        return "继续观看 · \(prefix)\(formatTime(position))"
    }
}

public extension VodEpisodeProgress {
    var fractionWatched: Double? {
        guard !completed, position > 0, duration > 0 else { return nil }
        return min(1, position / duration)
    }
}
