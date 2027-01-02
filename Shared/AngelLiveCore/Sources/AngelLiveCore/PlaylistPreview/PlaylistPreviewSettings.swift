import Foundation

public enum LiveStreamPreviewMode: String, Codable, Sendable, CaseIterable {
    case off, wifiOnly, automatic
}

public struct PlaylistPreviewSettings: Codable, Sendable, Equatable {
    public var saveWatchSnapshots: Bool
    public var useProgrammePosters: Bool
    public var allowExternalPosterDomains: Bool
    public var liveStreamPreviewMode: LiveStreamPreviewMode

    public init(saveWatchSnapshots: Bool = true, useProgrammePosters: Bool = true,
                allowExternalPosterDomains: Bool = false, liveStreamPreviewMode: LiveStreamPreviewMode = .off) {
        self.saveWatchSnapshots = saveWatchSnapshots
        self.useProgrammePosters = useProgrammePosters
        self.allowExternalPosterDomains = allowExternalPosterDomains
        self.liveStreamPreviewMode = liveStreamPreviewMode
    }

    public var policy: PreviewPolicy {
        .init(watchedSnapshots: saveWatchSnapshots, networkFrames: liveStreamPreviewMode != .off,
              programmePosters: useProgrammePosters, allowExternalPosterDomains: allowExternalPosterDomains)
    }

    func allows(_ kind: PreviewSnapshotKind) -> Bool {
        kind == .watchSnapshot ? saveWatchSnapshots : liveStreamPreviewMode != .off
    }
}

public struct PreviewSettingsState: Sendable, Equatable {
    public let settings: PlaylistPreviewSettings
    public let purgeGeneration: UInt64
    public let paused: Bool
}

public enum PreviewChange: Sendable, Equatable {
    case settings(PreviewSettingsState)
    case captured(PreviewIdentity, PreviewSnapshotKind)
    case removed(UUID?)
}

public enum PreviewSnapshotKind: String, Codable, Sendable, CaseIterable {
    case watchSnapshot, liveStreamFrame
    public var level: CoverLevel { self == .watchSnapshot ? .watchedSnapshot : .networkFrame }
}

public struct PreviewImage: Sendable, Equatable {
    public let jpeg: Data
    public let pixelWidth: Int
    public let pixelHeight: Int

    public init(jpeg: Data, pixelWidth: Int, pixelHeight: Int) {
        self.jpeg = jpeg
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

public struct PreviewSnapshot: Sendable {
    public struct Metadata: Codable, Sendable {
        public let kind: PreviewSnapshotKind
        public let capturedAt: Date
        public var expiresAt: Date
        public let sourceRevision: String
        public let contentRevision: String
        public let byteCount: Int
        public var lastAccessedAt: Date
        public let pixelWidth: Int
        public let pixelHeight: Int
        var programme: DateInterval?
    }
    public let metadata: Metadata
    public let jpeg: Data
    public let candidate: PreviewCandidate
}
