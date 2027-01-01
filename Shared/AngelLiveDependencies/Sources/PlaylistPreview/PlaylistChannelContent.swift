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
    @ViewBuilder let content: (PlaylistCardGuide, PlaylistArtwork?) -> Content

    @State private var model = PlaylistGuideCardModel()
    @State private var artwork: PlaylistArtwork?
    @Environment(\.scenePhase) private var phase
    @Environment(\.displayScale) private var scale

    private struct Request: Equatable {
        let logo: String
        let channel: PlaylistChannelID
        let pixels: Int
        let generation: String?
        let scope: String
        let active: Bool
    }

    public init(channel: PlaylistChannelID, logo: String, width: CGFloat,
                @ViewBuilder content: @escaping (PlaylistCardGuide, PlaylistArtwork?) -> Content) {
        self.channel = channel
        self.logo = logo
        self.width = width
        self.content = content
    }

    public var body: some View {
        let request = Request(logo: logo, channel: channel, pixels: Int(ceil(width * scale)),
                              generation: logo.isEmpty ? model.binding?.generation : nil,
                              scope: logo.isEmpty ? model.binding?.key.scope ?? "playlist" : "playlist",
                              active: phase == .active)
        content(model.guide, artwork)
            .task(id: phase) {
                if phase == .active { await model.observe(channel) }
            }
            .task(id: request) {
                guard request.active else { return }
                artwork = nil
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
