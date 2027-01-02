import Foundation

/// 仅比较已到达的候选，不拉流、不解析播放地址、不执行异步请求。
public struct CoverSelection: Equatable, Sendable {
    public let level: CoverLevel
    public let reference: String?
    public let expiresAt: Date?

    public static func select(identity: PreviewIdentity, candidates: [PreviewCandidate],
                              policy: PreviewPolicy = .phaseOne, at now: Date = .now,
                              current: DateInterval? = nil, playlistLogo: String? = nil,
                              authorizedChannelLogo: String? = nil, purgeGeneration: UInt64 = 0) -> Self {
        let interval = current.flatMap { $0.start <= now && now < $0.end ? $0 : nil }
        var selected: PreviewCandidate?
        var expiry: Date?
        for candidate in candidates where candidate.identity == identity && !candidate.reference.isEmpty &&
            candidate.purgeGeneration == purgeGeneration {
            if let selected {
                if selected.level.rawValue < candidate.level.rawValue { continue }
                if selected.level == candidate.level && selected.capturedAt >= candidate.capturedAt { continue }
            }
            guard candidate.capturedAt <= now else { continue }
            let deadline: Date
            switch candidate.level {
            case .watchedSnapshot, .networkFrame:
                guard candidate.level == .watchedSnapshot ? policy.watchedSnapshots : policy.networkFrames,
                      interval.map({ candidate.capturedAt >= $0.start }) ?? true,
                      candidate.programme.map({ $0.start <= candidate.capturedAt && now < $0.end &&
                          (interval == nil || interval == $0) }) ?? true else { continue }
                deadline = min(candidate.capturedAt.addingTimeInterval(600), interval?.end ?? .distantFuture,
                               candidate.programme?.end ?? .distantFuture)
            case .programmePoster:
                guard policy.programmePosters, !candidate.isExternalPoster || policy.allowExternalPosterDomains,
                      let interval, candidate.programme == interval,
                      let size = candidate.pixels, size.width >= 320, size.height >= 180,
                      size.width * size.height <= 12_000_000,
                      (1.4...2.1).contains(size.width / size.height) else { continue }
                deadline = interval.end
            case .logo:
                continue
            }
            if deadline > now {
                selected = candidate
                expiry = deadline
            }
        }
        if let selected {
            return Self(level: selected.level, reference: selected.reference, expiresAt: expiry)
        }
        let logo = [playlistLogo, authorizedChannelLogo].compactMap { $0 }.first { !$0.isEmpty }
        return Self(level: .logo, reference: logo, expiresAt: nil)
    }
}

/// 每次复用创建新的值，异步回调携带当时的 subscription。保留仍有效的较高顺位。
public struct PlaylistCoverState: Sendable {
    public let identity: PreviewIdentity
    public let subscription = UUID()
    public let playlistLogo: String?
    public var authorizedChannelLogo: String?
    private var candidates: [CoverLevel: PreviewCandidate] = [:]

    public init(identity: PreviewIdentity, playlistLogo: String? = nil) {
        self.identity = identity
        self.playlistLogo = playlistLogo
    }

    public mutating func selection(_ state: PreviewSettingsState, current: DateInterval?, at now: Date = .now,
                                   receiving value: PreviewCandidate? = nil, subscription: UUID? = nil) -> CoverSelection {
        func select(_ inputs: [PreviewCandidate]) -> CoverSelection {
            CoverSelection.select(identity: identity, candidates: inputs, policy: state.settings.policy, at: now,
                                  current: current, playlistLogo: playlistLogo, authorizedChannelLogo: authorizedChannelLogo,
                                  purgeGeneration: state.purgeGeneration)
        }
        if state.paused { candidates.removeAll(); return select([]) }
        let valid = candidates.filter { select([$0.value]).level != .logo }
        candidates = valid
        if let value, self.subscription == subscription, select([value]).level != .logo,
           (candidates[value.level]?.capturedAt ?? .distantPast) <= value.capturedAt {
            candidates[value.level] = value
        }
        return select(Array(candidates.values))
    }
}
