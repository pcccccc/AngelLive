import AngelLiveDependencies
import SwiftUI

struct MacPlaylistCard: View {
    let name: String
    let group: String
    let guide: PlaylistCardGuide
    let artwork: PlaylistArtwork?
    var badge: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ChannelLogoSurface(name: name, artwork: artwork, size: .desktop, progress: guide.progress, badge: badge != nil)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay(alignment: .bottomTrailing) {
                    if let badge {
                        let metrics = PlaylistCoverSize.desktop.metrics
                        Text(verbatim: badge).font(.system(size: 11, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(.white).padding(.horizontal, 7).frame(height: 19)
                            .background(.black.opacity(0.65), in: Capsule(style: .continuous))
                            .padding(.bottom, metrics.badge).padding(.trailing, metrics.horizontal)
                    }
                }
            HStack(spacing: 8) {
                ChannelLogoSurface(name: name, artwork: artwork, size: .desktop, avatar: true)
                    .frame(width: 28, height: 28)
                MacPlaylistCaption(name: name, guide: guide, group: group)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [name, badge, guide.spoken(group: group)].compactMap { $0 }.joined(separator: "，")))
    }
}

struct MacPlaylistSwitcherRow: View {
    let name: String
    let group: String
    let guide: PlaylistCardGuide
    let artwork: PlaylistArtwork?
    let isCurrent: Bool
    var isSwitching = false
    var failure: String?
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 12) {
            ChannelLogoSurface(name: name, artwork: artwork, size: .switcher, progress: guide.progress)
                .frame(width: 104, height: 58.5)
            MacPlaylistCaption(name: name, guide: guide, group: group, switcher: true, failure: failure)
            if isSwitching { ProgressView().controlSize(.small).accessibilityLabel("正在换台") }
        }
        .padding(8)
        .background(isCurrent ? Color.guideRGB(0xE04E2A).opacity(0.16) : Color.primary.opacity(hovered ? 0.04 : 0),
                    in: .rect(cornerRadius: 15, style: .continuous))
        .contentShape(.rect)
        .onHover { hovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: name + "，" + (failure ?? guide.spoken(group: group))))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityValue(isSwitching ? "正在换台" : "")
    }
}

private struct MacPlaylistCaption: View {
    let name: String
    let guide: PlaylistCardGuide
    let group: String
    var switcher = false
    var failure: String?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
            Text(verbatim: failure ?? guide.subtitle(group: group, showTimeRange: switcher))
                .font(.system(size: 11.5))
                .foregroundStyle(failure != nil ? Color.red : (guide.current == nil ? .secondary
                    : Color.guideRGB(scheme == .dark ? 0xAEB4C0 : 0x525866)))
        }
        .monospacedDigit().lineLimit(1, reservesSpace: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
