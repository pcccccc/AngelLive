import AngelLiveCore
import SwiftUI
import ImageIO

struct PlaylistPhoto: Sendable {
    let id = UUID()
    let image: CGImage
    let candidate: PreviewCandidate
    let soft: Bool
}

@Observable @MainActor
final class PlaylistCoverController {
    private final class Hit {
        let photo: PlaylistPhoto
        init(_ photo: PlaylistPhoto) { self.photo = photo }
    }

    private static let memory: NSCache<NSString, Hit> = {
        let cache = NSCache<NSString, Hit>()
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    static func flush() { memory.removeAllObjects() }

    private static func key(_ channel: PlaylistChannelID) -> NSString {
        (channel.instanceID.uuidString + "/" + channel.roomID) as NSString
    }

    struct Request: Equatable {
        let channel: PlaylistChannelID
        let epoch: UUID
        let binding: GuideNowNext?
        let active: Bool
        let state: PreviewSettingsState?
        let policy: PlaylistPreviewSettings
        var interval: DateInterval? { binding?.current.flatMap { PlaylistProgramme($0).interval } }
    }

    private(set) var identity: PreviewIdentity?
    private(set) var expiry: Date?
    private(set) var lineChange = UUID()
    private var request: Request?
    private var photo: PlaylistPhoto?
    @ObservationIgnored private var stamp = UUID()

    /// 在 SwiftUI 的首轮布局直接返回内存观看帧。无有效图时由底层台标接管。
    func display(_ next: Request) -> PlaylistPhoto? {
        guard next.active, let state = next.state, !state.paused else { return nil }
        if let photo, let request, request.channel == next.channel, request.epoch == next.epoch,
           photo.candidate.level != .programmePoster || request.binding == next.binding,
           Self.valid(photo, for: next, state: state) { return photo }
        guard next.policy.saveWatchSnapshots, let hit = Self.memory.object(forKey: Self.key(next.channel))?.photo,
              Self.valid(hit, for: next, state: state) else { return nil }
        return hit
    }

    private static func valid(_ photo: PlaylistPhoto, for request: Request, state: PreviewSettingsState) -> Bool {
        let value = photo.candidate
        return CoverSelection.select(identity: value.identity, candidates: [value], policy: request.policy.policy,
                                     current: request.interval, purgeGeneration: state.purgeGeneration).level != .logo
    }

    func observe(_ next: Request) async {
        let token = UUID()
        stamp = token
        photo = display(next)
        request = next
        expiry = nil
        identity = nil
        guard next.active, let state = next.state, state.settings == next.policy, !state.paused else { return }
        let store = PreviewSnapshotStore.shared
        let changes = await store.changes()
        guard let key = try? await GuideSettingsStore.shared.previewKey(instanceID: next.channel.instanceID,
                                                                       roomID: next.channel.roomID),
              let value = try? await PlaylistPlatformService.shared.cachedPreviewIdentity(for: key),
              stamp == token, !Task.isCancelled else { return }
        identity = value
        if photo?.candidate.identity != value { photo = nil }
        if let photo { publish(photo, token: token, state: state) }
        // 先看本地快照。仅在低顺位确实需要时向节目图服务发出请求。
        if state.settings.saveWatchSnapshots { await read(.watchSnapshot, for: value, token: token, state: state) }
        if state.settings.liveStreamPreviewMode != .off, photo?.candidate.level != .watchedSnapshot {
            await read(.liveStreamFrame, for: value, token: token, state: state)
        }
        guard !Task.isCancelled, stamp == token else { return }
        let poster = Task {
            guard state.settings.useProgrammePosters, let current = next.binding?.current,
                  photo == nil, current.iconReference != nil,
                  let item = try? await PlaylistArtworkProvider.shared.programmePoster(for: value, programme: current),
                  let image = await Self.prepare(item.image) else { return }
            publish(.init(image: image, candidate: item.candidate, soft: item.needsSoftBackdrop),
                    token: token, state: state)
        }
        defer { poster.cancel() }
        for await event in changes {
            guard !Task.isCancelled, token == stamp else { return }
            guard case .captured(let owner, let kind) = event, owner.key == key else { continue }
            if owner != value {
                // 另一个窗口实播成功后，优选线路可能已经改变。
                let latest = try? await PlaylistPlatformService.shared.cachedPreviewIdentity(for: key)
                if token == stamp, latest == owner, !Task.isCancelled {
                    Self.memory.removeObject(forKey: Self.key(next.channel))
                    photo = nil
                    lineChange = UUID()
                    return
                }
            } else {
                await read(kind, for: value, token: token, state: state)
            }
        }
    }

    private func read(_ kind: PreviewSnapshotKind, for value: PreviewIdentity, token: UUID,
                      state: PreviewSettingsState) async {
        guard token == stamp, !Task.isCancelled,
              let snapshot = try? await PreviewSnapshotStore.shared.snapshot(for: value, kind: kind,
                                                                              programme: request?.interval),
              !Task.isCancelled, let image = await Self.decode(snapshot.jpeg) else { return }
        publish(.init(image: image, candidate: snapshot.candidate, soft: false), token: token, state: state)
    }

    private func publish(_ incoming: PlaylistPhoto, token: UUID, state: PreviewSettingsState) {
        guard !Task.isCancelled, stamp == token, let identity, let request,
              state == PlaylistPreviewSettingsStore.shared.state, request.epoch == PlaylistPreviewSettingsStore.shared.epoch,
              state.settings == PlaylistPreviewSettingsStore.shared.settings else { return }
        let winner = CoverSelection.select(identity: identity, candidates: [photo?.candidate, incoming.candidate].compactMap { $0 },
                                           policy: state.settings.policy, current: request.interval,
                                           purgeGeneration: state.purgeGeneration)
        guard winner.level == incoming.candidate.level, winner.reference == incoming.candidate.reference else { return }
        expiry = winner.expiresAt
        if photo?.candidate != incoming.candidate { photo = incoming }
        if winner.level == .watchedSnapshot {
            Self.memory.setObject(Hit(incoming), forKey: Self.key(request.channel),
                                  cost: incoming.image.bytesPerRow * incoming.image.height)
        }
    }

    @concurrent private static func decode(_ data: Data) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0,
                  [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        return await prepare(image)
    }

    @concurrent private static func prepare(_ image: CGImage) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        #if canImport(UIKit)
        return await UIImage(cgImage: image).byPreparingForDisplay()?.cgImage ?? image
        #else
        return image
        #endif
    }
}
