import Foundation

enum ChannelMatcher {
    typealias Kind = GuideNameNormalizer.Kind

    struct Match: Equatable {
        let channel: Int64?
        let grade: GuideMatch
        let evidence: Kind?
        static let conflict = Match(channel: nil, grade: .ambiguous, evidence: nil)
        static let none = Match(channel: nil, grade: .unmatched, evidence: nil)
    }

    /// lookup 每次最多返回两个不同的整型频道键，负值标记同 ID 的矛盾声明。
    static func resolve(_ channel: PlaylistCatalogSnapshot.Channel, exactOnly: Bool = false,
                        lookup: (Kind, String) throws -> [Int64]) rethrows -> Match {
        let attributes = channel.metadata
        guard !channel.identityCollision, !attributes.hasConflictingIDs else { return .conflict }
        if let id = attributes.tvgID {
            for kind in [Kind.exactID, .normalizedID] {
                if exactOnly, kind != .exactID { break }
                let matches = try lookup(kind, kind == .exactID ? id : GuideNameNormalizer.id(id))
                if let c = matches.first {
                    guard matches.count == 1, c > 0 else { return .conflict }
                    return Match(channel: c, grade: kind == .exactID ? .exactID : .normalizedID, evidence: kind)
                }
            }
        }
        guard !exactOnly else { return .none }
        guard attributes.names.count <= 1 else { return .conflict }
        let names = [attributes.tvgName, channel.name].compactMap { $0 }.map(GuideNameNormalizer.variants)
        for kind in [Kind.name, .compact, .weak] {
            var ids = Set<Int64>()
            for variants in names {
                for (variant, key) in variants where variant == kind && !key.isEmpty {
                    ids.formUnion(try lookup(kind, key))
                }
            }
            if let id = ids.first {
                guard ids.count == 1, id > 0 else { return .conflict }
                return Match(channel: id, grade: kind == .weak ? .qualitySuffix : .name, evidence: kind)
            }
        }
        return .none
    }
}
