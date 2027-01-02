import AngelLiveCore
import SwiftUI

public extension LiveModel {
    var playlistChannel: PlaylistChannelID? {
        guard let id = PlaylistPlatformIdentity.instanceID(from: liveType.rawValue) else { return nil }
        return .init(instanceID: id, roomID: roomId)
    }
}

public extension Color {
    static func guideRGB(_ rgb: Int) -> Self { LogoColor(rgb: rgb).swiftUIColor }
}

public struct PlaylistChannelContent<Content: View>: View {
    let channel: PlaylistChannelID
    let logo: String
    let width: CGFloat
    let selected: Bool
    @ViewBuilder let content: (PlaylistCardGuide, PlaylistArtwork?) -> Content

    @State private var model = PlaylistGuideCardModel()
    @State private var controller = PlaylistCoverController()
    @State private var expiration = UUID()
    private let preferences = PlaylistPreviewSettingsStore.shared
    @State private var artwork: PlaylistArtwork?
    @Environment(\.scenePhase) private var phase
    @Environment(\.displayScale) private var scale

    private struct CoverTask: Equatable {
        let request: PlaylistCoverController.Request
        let expiration: UUID
        let lineChange: UUID
    }

    private struct Request: Equatable {
        let logo: String
        let channel: PlaylistChannelID
        let pixels: Int
        let generation: String?
        let scope: String
        let active: Bool
        let epoch: UUID
        let purge: UInt64?
    }

    public init(channel: PlaylistChannelID, logo: String, width: CGFloat, selected: Bool = false,
                @ViewBuilder content: @escaping (PlaylistCardGuide, PlaylistArtwork?) -> Content) {
        self.channel = channel
        self.logo = logo
        self.width = width
        self.selected = selected
        self.content = content
    }

    public var body: some View {
        let request = Request(logo: logo, channel: channel, pixels: Int(ceil(width * scale)),
                              generation: logo.isEmpty ? model.binding?.generation : nil,
                              scope: logo.isEmpty ? model.binding?.key.scope ?? "playlist" : "playlist",
                              active: phase == .active && preferences.state?.paused != true, epoch: preferences.epoch,
                              purge: preferences.state?.purgeGeneration)
        let cover = PlaylistCoverController.Request(channel: channel, epoch: request.epoch, binding: model.binding,
                                                    active: request.active, state: preferences.state, policy: preferences.settings)
        let demand = controller.identity.flatMap { identity -> PlaylistPreviewDemand? in
            guard request.active, preferences.settings.liveStreamPreviewMode != .off,
                  preferences.state?.settings == preferences.settings, PlaylistChannelID(identity.key) == channel else { return nil }
            return PlaylistPreviewDemand(identity: identity, interval: cover.interval, selected: selected)
        }
        content(model.guide, artwork)
            .environment(\.playlistPhoto, controller.display(cover))
            #if os(tvOS)
            .environment(\.televisionDemand, demand)
            #else
            .modifier(VisiblePreviewLease(demand: demand))
            #endif
            .task(id: CoverTask(request: cover, expiration: expiration, lineChange: controller.lineChange)) { await controller.observe(cover) }
            .task(id: controller.expiry) {
                guard let expiry = controller.expiry else { return }
                do { try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow))) } catch { return }
                expiration = UUID()
            }
            .task(id: phase) {
                if phase == .active { await model.observe(channel) }
            }
            .task(id: request) {
                artwork = nil
                guard request.active else { return }
                let key = ChannelKey(scope: request.scope, instanceID: channel.instanceID, roomID: channel.roomID)
                let revision = request.generation ?? String(
                    PlaylistInstanceStore.shared.instance(id: channel.instanceID)?.updatedAt.timeIntervalSince1970 ?? 0
                )
                let identity = PreviewIdentity(key: key, sourceRevision: revision, contentRevision: logo)
                var alternate: URL?
                if logo.isEmpty, let binding = model.binding {
                    alternate = try? await GuideRepository.shared.channelLogoURL(for: binding)
                }
                let selection = CoverSelection.select(identity: identity, candidates: [], playlistLogo: logo,
                                                       authorizedChannelLogo: alternate?.absoluteString)
                guard !Task.isCancelled, let raw = selection.reference, let url = URL(string: raw) else { return }
                let value = try? await PlaylistArtworkProvider.shared.artwork(
                    url: url, instanceID: channel.instanceID, revision: revision, scope: request.scope, pixels: request.pixels
                )
                if !Task.isCancelled { artwork = value }
            }
    }
}
