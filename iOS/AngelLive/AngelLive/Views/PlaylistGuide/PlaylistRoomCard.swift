import AngelLiveCore
import AngelLiveDependencies
import SwiftUI

struct PlaylistRoomCard: View {
    let name: String
    let group: String
    let guide: PlaylistCardGuide
    let artwork: PlaylistArtwork?
    let compact: Bool
    var badge: String?
    var transitionID: String?
    var namespace: Namespace.ID?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let size: PlaylistCoverSize = compact ? .compact : .standard
        VStack(alignment: .leading, spacing: LiveRoomCardMetrics.infoSpacing) {
            ChannelLogoSurface(name: name, artwork: artwork, size: size, progress: guide.progress, badge: badge != nil)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay(alignment: .bottomTrailing) {
                    if let badge {
                        PlaylistMediaBadge(text: badge)
                            .padding(.trailing, size.metrics.horizontal)
                            .padding(.bottom, 12)
                    }
                }
                .background {
                    if #available(iOS 18.0, *), let transitionID, let namespace {
                        RoomPlayerZoomSource(id: transitionID, namespace: namespace).accessibilityHidden(true)
                    }
                }
            HStack(spacing: 8) {
                if !compact {
                    ChannelLogoSurface(name: name, artwork: artwork, size: .standard, avatar: true)
                        .frame(width: 32, height: 32)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: name).font(compact ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(verbatim: guide.subtitle(group: group))
                        .font(compact ? .caption2 : .footnote)
                        .foregroundStyle(guide.current == nil ? Color.secondary
                            : .guideRGB(scheme == .dark ? 0xAEB4C0 : 0x525866))
                }
                .monospacedDigit().lineLimit(1, reservesSpace: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [name, badge, guide.spoken(group: group)].compactMap { $0 }.joined(separator: "，")))
    }
}

/// 离线和画质例外标签不附加直播状态圆点。
private struct PlaylistMediaBadge: View {
    let text: String
    var body: some View {
        Text(verbatim: text).font(.caption2.weight(.semibold)).lineLimit(1)
            .foregroundStyle(.white)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(.black.opacity(0.52), in: Capsule(style: .continuous))
    }
}

struct PlaylistSwitcherRow: View {
    let name: String
    let group: String
    let guide: PlaylistCardGuide
    let artwork: PlaylistArtwork?
    let showTime: Bool
    let current: Bool
    var switching = false
    var failure: String?

    var body: some View {
        HStack(spacing: 12) {
            ChannelLogoSurface(name: name, artwork: artwork, size: .switcher, progress: guide.progress)
                .frame(width: 104, height: 58.5)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(verbatim: name).font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                    if current {
                        Image(systemName: "checkmark").font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.guideRGB(0xD84622))
                    } else if switching {
                        ProgressView().controlSize(.mini)
                    }
                }
                Text(verbatim: failure ?? guide.subtitle(group: group, showTimeRange: showTime))
                    .font(.footnote).monospacedDigit()
                    .foregroundStyle(failure == nil ? Color.secondary : .red)
            }
            .lineLimit(1, reservesSpace: true)
        }
        .frame(maxWidth: .infinity, minHeight: 58.5, alignment: .leading)
        .padding(8)
        .background(current ? Color.guideRGB(0xE04E2A).opacity(0.16) : .clear,
                    in: .rect(cornerRadius: 15, style: .continuous))
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: name + "，" + (failure ?? guide.spoken(group: group))))
    }
}
