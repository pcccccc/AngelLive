import Foundation

public enum CoverLevel: Int, Sendable, CaseIterable {
    case watchedSnapshot = 1, networkFrame, programmePoster, logo
}

public struct PreviewIdentity: Hashable, Sendable {
    public let key: ChannelKey
    public let sourceRevision: String
    public let contentRevision: String

    public init(key: ChannelKey, sourceRevision: String, contentRevision: String) {
        self.key = key
        self.sourceRevision = sourceRevision
        self.contentRevision = contentRevision
    }
}

public struct PreviewCandidate: Equatable, Sendable {
    public let level: CoverLevel
    public let identity: PreviewIdentity
    public let reference: String
    public let capturedAt: Date
    public let programme: DateInterval?
    public let pixels: CGSize?
    public let purgeGeneration: UInt64

    public init(level: CoverLevel, identity: PreviewIdentity, reference: String, capturedAt: Date,
                programme: DateInterval? = nil, pixels: CGSize? = nil, purgeGeneration: UInt64 = 0) {
        self.level = level
        self.identity = identity
        self.reference = reference
        self.capturedAt = capturedAt
        self.programme = programme
        self.pixels = pixels
        self.purgeGeneration = purgeGeneration
    }
}

public struct PreviewPolicy: Sendable {
    public var watchedSnapshots: Bool
    public var networkFrames: Bool
    public var programmePosters: Bool

    public init(watchedSnapshots: Bool = false, networkFrames: Bool = false, programmePosters: Bool = false) {
        self.watchedSnapshots = watchedSnapshots
        self.networkFrames = networkFrames
        self.programmePosters = programmePosters
    }

    public static let phaseOne = Self()
}

public protocol WatchedSnapshotReading: Sendable {
    func cachedSnapshot(for identity: PreviewIdentity) async throws -> PreviewCandidate?
}

public protocol PreviewFrameProviding: Sendable {
    func frame(for identity: PreviewIdentity) async throws -> PreviewCandidate?
}

public protocol ProgrammePosterProviding: Sendable {
    func poster(for identity: PreviewIdentity, programme: GuideProgramme) async throws -> PreviewCandidate?
}

/// 只允许有界加载台标，不接受文件路径、播放请求头或节目源的验证头。
public enum PlaylistLogoDownload {
    public static func data(from url: URL) async throws -> Data {
        try await GuideDownload.artwork(url)
    }
}
