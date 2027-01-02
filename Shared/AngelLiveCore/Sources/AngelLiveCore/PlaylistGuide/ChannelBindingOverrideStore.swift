import Foundation

public enum ChannelBindingOverride: Codable, Sendable, Equatable {
    case automatic
    case manual(sourceKey: String, xmlChannelID: String)
    case unbound
}

public enum BindingReason: String, Sendable {
    case exactID, normalizedID, name, qualitySuffix, ambiguous, unmatched
    case manual, unbound, needsRebind, pendingImport
}

public struct BindingDiagnostics: Sendable, Equatable {
    public let choice: ChannelBindingOverride
    public let confidence: GuideMatch
    public let reason: BindingReason
    public let matchedSourceKey: String?
    public let matchedXMLChannelID: String?
    public var isManual: Bool { if case .manual = choice { true } else { false } }
    public var isAmbiguous: Bool { confidence == .ambiguous || reason == .ambiguous }
    public var needsAttention: Bool { needsRebind || isAmbiguous || reason == .pendingImport || reason == .unmatched }
    public var needsRebind: Bool { reason == .needsRebind }
}

/// 位于本机配置区，独立于可清理的索引及云端设置。GuideRepository 串行提交。
struct ChannelBindingOverrideStore: Sendable {
    struct Entry: Codable, Sendable, Equatable {
        let sourceRevision: String
        let originalTupleHash: String
        let identifierHash: String?
        let choice: ChannelBindingOverride
        let revision: UUID
        var stale = false

        init(_ channel: PlaylistCatalogSnapshot.Channel, member: GuideSource.Member,
             privacy: GuidePrivacy, choice: ChannelBindingOverride) {
            sourceRevision = member.catalog.sourceRevision
            originalTupleHash = privacy.key([channel.group, channel.name])
            identifierHash = channel.metadata.tvgID.map { privacy.key([$0]) }
            self.choice = choice
            revision = UUID()
        }
    }

    private struct Document: Codable {
        var version = 1
        var entries: [String: Entry] = [:]
    }

    private let directory: URL?
    private var memory: [String: [String: Entry]] = [:]

    init(directory: URL? = nil) { self.directory = directory }

    private func name(_ id: UUID, _ privacy: GuidePrivacy) -> String {
        privacy.key(["bindings-v1", id.uuidString]).replacingOccurrences(of: "/", with: "_")
    }

    func load(_ id: UUID, privacy: GuidePrivacy) throws -> [String: Entry] {
        let key = name(id, privacy)
        guard let directory else { return memory[key] ?? [:] }
        #if os(tvOS)
        guard let data = try PlaylistInstanceKeychain(account: key).load() else { return [:] }
        #else
        let file = directory.appendingPathComponent(key)
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        let data = try Data(contentsOf: file)
        #endif
        let plain = try privacy.open(String(decoding: data, as: UTF8.self), context: key)
        let doc = try JSONDecoder().decode(Document.self, from: Data(plain.utf8))
        guard doc.version == 1 else { throw GuideSettingsError.unsupportedSchema }
        return doc.entries
    }

    mutating func save(_ entries: [String: Entry], id: UUID, privacy: GuidePrivacy) throws {
        let key = name(id, privacy)
        guard let directory else { memory[key] = entries; return }
        let encoded = try JSONEncoder().encode(Document(entries: entries))
        let data = try Data(privacy.seal(String(decoding: encoded, as: UTF8.self), context: key).utf8)
        #if os(tvOS)
        try PlaylistInstanceKeychain(account: key).save(data)
        #else
        try GuideFiles.prepare(directory)
        try data.write(to: directory.appendingPathComponent(key),
                       options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #endif
    }

    /// 旧房间消失时只报告陈旧的选择。即使可从原 tvg-id 识别候选，也不转移绑定。
    func applying(to sources: [String: GuideSource]) throws -> [String: GuideSource] {
        var result = sources
        var resolved: [UUID: [String: Entry]] = [:]
        for source in sources.values {
            for (id, member) in source.members {
                if resolved[id] == nil {
                    let saved = try load(id, privacy: source.privacy)
                    var values: [String: Entry] = [:]
                    if !saved.isEmpty {
                        let orphaned = saved.filter { $0.value.choice != .automatic && member.fingerprints[$0.key] == nil }
                        var byID: [String: Entry] = [:]
                        for entry in orphaned.values {
                            if let hash = entry.identifierHash { byID[hash] = entry }
                        }
                        for channel in member.catalog.channels {
                            let hash = channel.metadata.tvgID.map { source.privacy.key([$0]) }
                            guard var entry = saved[channel.roomID] ?? hash.flatMap({ byID[$0] }),
                                  entry.choice != .automatic else { continue }
                            entry.stale = channel.identityCollision || entry.sourceRevision != member.catalog.sourceRevision ||
                                entry.originalTupleHash != source.privacy.key([channel.group, channel.name])
                            values[channel.roomID] = entry
                        }
                    }
                    resolved[id] = values
                }
                result[source.key]?.members[id]?.overrides = resolved[id] ?? [:]
            }
        }
        return result
    }
}
