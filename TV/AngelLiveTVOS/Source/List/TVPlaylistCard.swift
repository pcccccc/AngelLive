import AngelLiveDependencies
import SwiftUI

struct TVPlaylistCard: View {
    let name: String
    let group: String
    let guide: PlaylistCardGuide
    let artwork: PlaylistArtwork?
    let width: CGFloat
    var switcher = false
    var badge: String?
    var checking = false
    var onFocus: (Bool) -> Void = { _ in }
    let select: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var focused = false

    var body: some View {
        let size: PlaylistCoverSize = switcher ? .televisionSwitcher : .television
        let height = (width * 9 / 16).rounded()
        VStack(alignment: .leading, spacing: TVLayout.roomInfoSpacing) {
            Button(action: select) {
                ChannelLogoSurface(name: name, artwork: artwork, size: size, progress: guide.progress, badge: badge != nil)
                    .frame(width: width, height: height)
                    .overlay(alignment: .bottomTrailing) {
                        if !switcher, let badge {
                            Text(verbatim: badge).font(TVTypography.badge)
                                .foregroundStyle(.white).padding(.horizontal, 12).frame(height: 36)
                                .background(.black.opacity(0.65), in: Capsule(style: .continuous))
                                .padding(.trailing, size.metrics.horizontal).padding(.bottom, size.metrics.badge)
                        }
                    }
                    .overlay {
                        if checking {
                            ProgressView().tint(.white).padding(12).background(.black.opacity(0.58), in: Circle())
                        }
                    }
                    .scaleEffect(focused && !reduceMotion ? 1.045 : 1)
                    .modifier(CardCoverFocusObserver {
                        focused = $0
                        onFocus($0)
                    })
            }
            .buttonStyle(TVSettingButtonStyle()).focusEffectDisabled()
            .accessibilityLabel(Text(verbatim: [name, badge, guide.spoken(group: group)].compactMap { $0 }.joined(separator: "，")))
            .accessibilityValue(checking ? "正在核验直播状态" : "")
            VStack(alignment: .leading, spacing: TVLayout.roomTitleSpacing) {
                Text(verbatim: name).font(TVTypography.cardTitle).foregroundStyle(.white)
                Text(verbatim: guide.subtitle(group: group))
                    .font(TVTypography.cardMeta)
                    .foregroundStyle(.white.opacity(guide.current == nil ? 0.72 : 0.86))
            }
            .frame(width: width, alignment: .leading)
            .lineLimit(1, reservesSpace: true)
            .offset(y: focused && !reduceMotion ? TVLayout.roomFocusOffset : 0)
            .padding(.bottom, TVLayout.roomFocusOffset)
            .accessibilityHidden(true)
        }
        .monospacedDigit()
        .frame(width: width, alignment: .leading)
        .frame(minHeight: height + TVLayout.roomInfoHeight, alignment: .top)
        .opacity(reduceMotion && !focused ? 0.82 : 1)
        .animation(TVMotion.focusLift(reduceMotion: reduceMotion), value: focused)
    }
}
