import Foundation

/// 全目录的不可变投影，不携带播放地址、请求头或回看模板。
public struct PlaylistCatalogSnapshot: Sendable, Equatable {
    public struct Channel: Sendable, Equatable {
        public let roomID: String
        public let name: String
        public let logo: String?
        public let group: String
        public let metadata: PlaylistGuideMetadata
        public let identityCollision: Bool
    }

    public let instanceID: UUID
    public let sourceRevision: String
    public let revision: UUID
    public let channels: [Channel]
    public let candidates: [PlaylistGuideCandidate]

    init(instance: PlaylistInstance, playlist: M3UPlaylist, revision: UUID = UUID()) {
        self.instanceID = instance.id
        self.sourceRevision = PlaylistGuideCandidate.digest(instance.sourceURL)
        self.revision = revision
        candidates = playlist.guideCandidates
        var seen = Set<String>()
        var collisions = Set<String>()
        let ids = playlist.channels.map { channel in
            let id = PlaylistPlatformService.roomId(for: channel)
            if !seen.insert(id).inserted { collisions.insert(id) }
            return id
        }
        channels = zip(ids, playlist.channels).map { id, channel in
            Channel(roomID: id, name: channel.name, logo: channel.logo, group: channel.group, metadata: channel.guide,
                    identityCollision: collisions.contains(id))
        }
    }
}

public enum PlaylistCatalogChange: Sendable {
    case published(PlaylistCatalogSnapshot)
    case removed(UUID)
}

/// 由列表服务的 actor 串行持有。只在目录整体重建时发送事件。
struct PlaylistCatalogObservers {
    var streams: [UUID: AsyncStream<PlaylistCatalogChange>.Continuation] = [:]

    mutating func stream(end: @escaping @Sendable (UUID) async -> Void) -> AsyncStream<PlaylistCatalogChange> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<PlaylistCatalogChange>.makeStream()
        continuation.onTermination = { _ in Task { await end(id) } }
        streams[id] = continuation
        return stream
    }

    func publish(_ change: PlaylistCatalogChange) {
        for stream in streams.values { stream.yield(change) }
    }
}
