import Foundation

public struct ChannelKey: Hashable, Sendable {
    public let scope: String
    public let instanceID: UUID
    public let roomID: String

    public init(scope: String, instanceID: UUID, roomID: String) {
        self.scope = scope
        self.instanceID = instanceID
        self.roomID = roomID
    }
}

public enum GuideMatch: Int, Sendable {
    case exactID = 1, normalizedID, name, qualitySuffix, ambiguous, unmatched
    public var isBound: Bool { rawValue <= Self.qualitySuffix.rawValue }
}

public enum ProgrammeEnd: Int, Sendable {
    case unknown, explicit, inferred, clipped
}

public struct GuideProgramme: Equatable, Sendable {
    public let startUTC: Int64
    public let endUTC: Int64?
    public let endKind: ProgrammeEnd
    public let title: String
    public let subtitle: String?
    public let brief: String?
    public let iconReference: String?

    public func progress(at date: Date) -> Double? {
        guard let endUTC, endUTC > startUTC else { return nil }
        return min(1, max(0, (date.timeIntervalSince1970 - Double(startUTC)) / Double(endUTC - startUTC)))
    }

    public func remainingMinutes(at date: Date) -> Int? {
        guard let endUTC else { return nil }
        return max(0, Int(ceil((Double(endUTC) - date.timeIntervalSince1970) / 60)))
    }
}

public struct GuideNowNext: Sendable, Equatable {
    public let key: ChannelKey
    public let sourceKey: String
    public let generation: String
    public let match: GuideMatch
    public let xmlChannelID: String?
    public let logoReference: String?
    public let current: GuideProgramme?
    public let next: GuideProgramme?
    public let stale: Bool
    public let binding: BindingDiagnostics
    public let bindingRevision: String?
    public var confidence: GuideMatch { binding.confidence }
    public var reason: BindingReason { binding.reason }
    public var isManual: Bool { binding.isManual }
    public var isAmbiguous: Bool { binding.isAmbiguous }
    public var needsAttention: Bool { binding.needsAttention }
    public var needsRebind: Bool { binding.needsRebind }
    public var matchedSourceKey: String? { binding.matchedSourceKey }
    public var matchedXMLChannelID: String? { binding.matchedXMLChannelID }
}

public struct GuideCursor: Sendable, Equatable {
    let key: ChannelKey
    let interval: DateInterval
    let source: String
    let generation: String
    let after: Int64
    let bindingRevision: String?
}

public struct GuideSchedule: Sendable, Equatable {
    public let sourceKey: String?
    public let generation: String?
    public let xmlChannelID: String?
    public let programmes: [GuideProgramme]
    public let cursor: GuideCursor?
}

public enum GuideIssue: Error, Sendable, Equatable {
    case invalidAddress, response, accessDenied, rateLimited(TimeInterval), offline, limit, space
    case compression, malformedXML, emptyImport, database, incompatibleSchema, obsolete, unavailable
}

public struct GuideSourceStatus: Equatable, Sendable {
    public enum Phase: Sendable { case waiting, downloading, indexing, ready, failed }
    public let sourceKey: String
    /// 与表单中自动或手动来源匹配，同一主机可有多个不同来源。
    public let reference: String
    public let host: String
    public let shared: Bool
    public let channelCount: Int
    public var matched = 0
    public var ambiguous = 0
    public var programmeCount = 0
    public var checkedAt: Date?
    public var succeededAt: Date?
    public var retryAt: Date?
    public var issue: GuideIssue?
    public var phase: Phase = .waiting
}

public struct GuideSummary: Sendable, Equatable {
    public internal(set) var sources: [GuideSourceStatus] = []
    public internal(set) var matched = 0
    public internal(set) var programmes = 0
    public var channelCount: Int { sources.first?.channelCount ?? 0 }
    public var lastUpdate: Date? { sources.compactMap(\.succeededAt).max() }
}

public enum GuideChange: Sendable, Equatable {
    case published(sourceKey: String, generation: String)
    case status(sourceKey: String)
    case invalidated
}

public protocol GuideReading: Sendable {
    func nowNext(keys: [ChannelKey], at date: Date) async throws -> [ChannelKey: GuideNowNext]
    func schedule(key: ChannelKey, interval: DateInterval, cursor: GuideCursor?) async throws -> GuideSchedule
    func sourceStatus(instanceID: UUID) async throws -> [GuideSourceStatus]
    func changes() async -> AsyncStream<GuideChange>
}

public struct ProgrammeSelection: Equatable, Sendable {
    public let channelKey: ChannelKey
    public let sourceKey: String
    public let xmlChannelID: String
    public let startUTC: Int64
    public let endUTC: Int64?
    public let endKind: ProgrammeEnd

    public init(channelKey: ChannelKey, sourceKey: String, xmlChannelID: String, programme: GuideProgramme) {
        self.channelKey = channelKey
        self.sourceKey = sourceKey
        self.xmlChannelID = xmlChannelID
        startUTC = programme.startUTC
        endUTC = programme.endUTC
        endKind = programme.endKind
    }
}

/// 仅保留协议。节目查询不构造请求，也没有默认回看解析器。
public protocol CatchupResolving: Sendable {
    func resolve(_ selection: ProgrammeSelection) async throws -> M3UPlaylistLine?
}
