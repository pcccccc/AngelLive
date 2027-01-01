//
//  PlayerControlCardView.swift
//  SimpleLiveTVOS
//
//  Created by pc on 2024/8/23.
//

import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

struct TVRelatedRoomCard: View {
    let room: LiveModel
    let index: Int
    let section: Int
    let changeRoom: (LiveModel) -> Void
    let drawerFocus: FocusState<PlayControlTopField?>.Binding

    @Environment(AppState.self) private var appViewModel
    @Environment(\.displayScale) private var displayScale
    @State private var focused = false
    @State private var platformImage: (request: IconRequest, image: UIImage)?
    @ScaledMetric(relativeTo: .body) private var authorSize: CGFloat = 23
    @ScaledMetric(relativeTo: .body) private var titleSize: CGFloat = 25
    @State private var resolvedState: String?
    @State private var checkingState = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let channel = room.playlistChannel {
            PlaylistChannelContent(channel: channel, logo: room.roomCover, width: 336) { guide, artwork in
                TVPlaylistCard(name: room.roomTitle, group: room.userName, guide: guide, artwork: artwork,
                               width: 336, switcher: true) { changeRoom(room) }
                    .focused(drawerFocus, equals: .list(index))
                    .onMoveCommand { direction in
                        if direction == .up { drawerFocus.wrappedValue = .section(section) }
                    }
            }
            .id(channel)
        } else {
            standardCard
        }
    }

    private var standardCard: some View {
        let room = drawerRoom
        let direct = DirectStreamPlatformIdentity.isDirectStream(room.liveType)
        let subtitle = direct ? DirectStreamPlatformIdentity.displayName : room.userName.orDash
        let width: CGFloat = 336
        let size = CGSize(width: width, height: TVLayout.roomCoverHeight(for: width))
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return VStack(alignment: .leading, spacing: TVLayout.roomInfoSpacing) {
            Button { changeRoom(room) } label: {
                KFImage.tvListThumbnail(
                    url: URL(string: room.roomCover),
                    size: size,
                    displayScale: displayScale,
                    liveType: room.liveType
                )
                    .placeholder {
                        if direct {
                            Color.white.opacity(0.12)
                                .overlay { Image(systemName: TVPlatformIconProvider.directStreamSymbol).font(.title) }
                        } else {
                            Image("placeholder").resizable().scaledToFill()
                        }
                    }
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .overlay(alignment: .top) { coverBadges(room) }
                    .overlay(alignment: .bottomTrailing) { watchedCount(room) }
                    .clipShape(shape)
                    .overlay {
                        if focused && reduceMotion {
                            shape.strokeBorder(.white, lineWidth: 3)
                        }
                    }
                    .modifier(CoverFocusObserver(focused: $focused))
            }
            .buttonStyle(.card)
            .focusEffectDisabled(reduceMotion)
            .focused(drawerFocus, equals: .list(index))
            .onMoveCommand { direction in
                if direction == .up { drawerFocus.wrappedValue = .section(section) }
            }
            .accessibilityLabel(Text(verbatim: "\(room.roomTitle.orDash)，\(subtitle)"))
            .accessibilityValue(checkingState ? "正在获取直播状态" : room.liveStateFormat())

            VStack(alignment: .leading, spacing: TVLayout.roomTitleSpacing) {
                Group {
                    if direct {
                        Text(verbatim: room.roomTitle.orDash)
                    } else {
                        TranslatedRoomTitle(room.roomTitle.orDash)
                    }
                }
                .font(.system(size: max(25, titleSize), weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                Text(verbatim: subtitle)
                    .font(.system(size: max(23, authorSize), weight: .medium))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
            }
            .frame(width: width, alignment: .leading)
            .offset(y: focused && !reduceMotion ? TVLayout.roomFocusOffset : 0)
            .padding(.bottom, TVLayout.roomFocusOffset)
            .animation(TVMotion.focusLift(reduceMotion: reduceMotion), value: focused)
            .accessibilityHidden(true)
        }
        .frame(width: width)
        .task(id: focused) {
            guard focused, needsStatus(room) else {
                checkingState = false
                return
            }
            checkingState = true
            do {
                let latest = try await ApiManager.fetchLastestLiveInfo(liveModel: room)
                guard !Task.isCancelled else { return }
                resolvedState = latest.liveState
            } catch {
                guard !Task.isCancelled else { return }
                Logger.warning("获取关联房间直播状态失败", category: .network)
            }
            checkingState = false
        }
    }

    private var drawerRoom: LiveModel {
        var room = self.room
        if let resolvedState { room.liveState = resolvedState }
        return room
    }

    private struct CoverFocusObserver: ViewModifier {
        @Environment(\.isFocused) private var isFocused
        @Binding var focused: Bool

        func body(content: Content) -> some View {
            content.onChange(of: isFocused, initial: true) { _, value in focused = value }
        }
    }

    private struct IconRequest: Equatable {
        let liveType: LiveType
        let revision: UInt
    }

    private func needsStatus(_ room: LiveModel) -> Bool {
        guard let state = room.liveState, let status = LiveState(rawValue: state) else { return true }
        return status == .unknow
    }

    @ViewBuilder private func coverBadges(_ room: LiveModel) -> some View {
        if section != 2 {
            let request = IconRequest(liveType: room.liveType, revision: appViewModel.pluginAvailability.catalogRevision)
            HStack(spacing: 8) {
                if let platformImage, platformImage.request == request {
                    Image(uiImage: platformImage.image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 40, height: 40)
                        .clipShape(.rect(cornerRadius: 8, style: .continuous))
                }
                Spacer(minLength: 0)
                if checkingState {
                    ProgressView().tint(.white)
                        .frame(width: 40, height: 40)
                        .background(.black.opacity(0.58), in: Circle())
                } else {
                    HStack(spacing: 6) {
                        Circle().fill(room.liveState == LiveState.live.rawValue ? Color.green : Color.gray)
                            .frame(width: 10, height: 10)
                        Text(room.liveStateFormat()).font(TVTypography.badge).lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 40)
                    .background(.black.opacity(0.58), in: Capsule())
                }
            }
            .padding(10)
            .allowsHitTesting(false)
            .task(id: request) {
                let image = await TVPlatformIconProvider.loadTabImage(for: request.liveType, revision: request.revision)
                guard !Task.isCancelled else { return }
                platformImage = image.map { (request, $0) }
            }
        }
    }

    @ViewBuilder private func watchedCount(_ room: LiveModel) -> some View {
        if let count = room.liveWatchedCount, !count.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "eye.fill").font(.system(size: 16))
                Text(count.formatWatchedCount()).font(TVTypography.cardMeta.monospacedDigit()).lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(.black.opacity(0.64), in: .rect(cornerRadius: 10, style: .continuous))
            .padding(10)
            .allowsHitTesting(false)
        }
    }
}
