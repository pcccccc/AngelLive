//
//  PlayerControlCardView.swift
//  SimpleLiveTVOS
//
//  Created by pc on 2024/8/23.
//

import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

struct PlayerControlCardView: View {
    
    @Environment(PlayerControlCardViewModel.self) var playControlCardViewModel
    @Environment(\.usesFullUI) private var usesFullUI
    @Environment(\.displayScale) private var displayScale
    @FocusState var topState: PlayControlTopField?
    let changeRoom: (LiveModel) -> Void
    let drawerFocus: FocusState<PlayControlTopField?>.Binding

    
    let cardGradient = LinearGradient(stops: [
        .init(color: .black.opacity(0.5), location: 0.0),
        .init(color: .black.opacity(0.25), location: 0.45),
        .init(color: .black.opacity(0), location: 0.8)
    ], startPoint: .bottom, endPoint: .top)
    
    var body: some View {
        if usesFullUI {
            fullUICard
        } else {
            legacyCard
        }
    }

    private var legacyCard: some View {
        VStack {
            Button {
                changeRoom(playControlCardViewModel.liveModel)
            } label: {
                ZStack(alignment: .bottom) {
                    Group {
                        KFImage(URL(string: playControlCardViewModel.liveModel.roomCover))
                            .placeholder {
                                Image("placeholder")
                                    .resizable()
                                    .frame(width: 320, height: 210)
                            }
                            .resizable()
                            .frame(width: 320, height: 210)
                            .blur(radius: 10)
                        KFImage(URL(string: playControlCardViewModel.liveModel.roomCover))
                            .placeholder {
                                Image("placeholder")
                                    .resizable()
                                    .frame(width: 320, height: 210)
                            }
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(height: 210)
                            .background(.thinMaterial)
                    }
                    Rectangle()
                    .fill(cardGradient)
                    .shadow(radius: 10)
                    .frame(height: 40)
                    if playControlCardViewModel.liveModel.liveWatchedCount != nil {
                        HStack {
                            Spacer()
                            HStack(spacing: 5) {
                                Image(systemName: "eye")
                                    .font(.system(size: 14))
                                Text(playControlCardViewModel.liveModel.liveWatchedCount!.formatWatchedCount())
                                    .font(.system(size: 18))
                            }
                            .foregroundColor(.white)
                            .padding([.trailing], 10)
                        }
                        .frame(height: 30, alignment: .trailing)
                    }
                    if playControlCardViewModel.selectIndex != 2 { // 如果不为直播页面，则展示对应平台和直播状态
                        HStack {
                            if let platformImage = TVPlatformIconProvider.tabImage(for: playControlCardViewModel.liveModel.liveType) {
                                Image(uiImage: platformImage)
                                    .resizable()
                                    .frame(width: 40, height: 40)
                                    .cornerRadius(5)
                                    .padding(.top, 5)
                                    .padding(.leading, 5)
                            }
                            Spacer()
                            if playControlCardViewModel.liveStateLoading == true {
                                HStack {
                                    ProgressView()
                                        .frame(width: 15, height: 15)
                                }
                                .frame(width: 40)
                                .padding(.trailing, 15)
                            }else {
                                if playControlCardViewModel.liveModel.liveState != "" {
                                    HStack(spacing: 5) {
                                        HStack(spacing: 5) {
                                            Circle()
                                                .fill(LiveState(rawValue: playControlCardViewModel.liveModel.liveState ?? "3") == .live ? Color.green : Color.gray)
                                                .frame(width: 10, height: 10)
                                                .padding(.leading, 5)
                                            Text(playControlCardViewModel.liveModel.liveStateFormat())
                                                .font(.system(size: 18))
                                                .foregroundColor(Color.white)
                                                .padding(.trailing, 5)
                                                .padding(.top, 5)
                                                .padding(.bottom, 5)
                                        }
                                        .background(Color("favorite_right_hint"))
                                        .clipShape(RoundedRectangle(cornerRadius: 5))
                                    }
                                    .padding(.trailing, 5)
                                }else {
                                    HStack { //占位防止成为焦点飘移
                                        
                                    }
                                    .frame(width: 40)
                                    .padding(.trailing, 15)
                                }
                            }
                        }
                        .padding(.bottom, 165)
                    }
                }
            }
            .buttonStyle(.card)
            .focused($topState, equals: .list(playControlCardViewModel.cardIndex))
            .padding(.leading, 15)
            Text("\(playControlCardViewModel.liveModel.userName) - \(usesFullUI ? RoomTitleTranslationService.shared.displayTitle(for: playControlCardViewModel.liveModel.roomTitle) : playControlCardViewModel.liveModel.roomTitle)")
                .roomTitleTranslationTask(
                    playControlCardViewModel.liveModel.roomTitle,
                    enabled: usesFullUI
                )
                .font(.system(size: 22))
                .opacity(topState == .list(playControlCardViewModel.cardIndex) ? 1 : 0)
                .transition(.opacity)
                .frame(width: 360)
                .foregroundColor(.white)
                .padding(.leading, 15)
                .padding(.top, 10)
                .animation(.easeInOut(duration: 0.25), value: topState == .list(playControlCardViewModel.cardIndex))
        }
        .task(id: topState) {
            guard case .list = topState else { return }
            guard playControlCardViewModel.liveModel.liveState == nil
                || playControlCardViewModel.liveModel.liveState == LiveState.unknow.rawValue
                || playControlCardViewModel.liveModel.liveState == "" else { return }
            playControlCardViewModel.liveStateLoading = true
            do {
                let resp = try await ApiManager.fetchLastestLiveInfo(liveModel: playControlCardViewModel.liveModel)
                playControlCardViewModel.liveModel.liveState = resp.liveState
            } catch {
                print("获取最新直播状态失败:\(error)")
            }
            playControlCardViewModel.liveStateLoading = false
        }
        
    }

    @ScaledMetric(relativeTo: .body) private var authorSize: CGFloat = 23
    @ScaledMetric(relativeTo: .body) private var titleSize: CGFloat = 25
    @State private var resolvedState: String?
    @State private var checkingState = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var fullUICard: some View {
        let index = playControlCardViewModel.cardIndex
        let focused = drawerFocus.wrappedValue == .list(index)
        let room = drawerRoom
        let width: CGFloat = 336
        let size = CGSize(width: width, height: TVFullUILayout.roomCoverHeight(for: width))
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return VStack(alignment: .leading, spacing: TVFullUILayout.roomInfoSpacing) {
            Button { changeRoom(room) } label: {
                KFImage.tvListThumbnail(url: URL(string: room.roomCover), size: size, displayScale: displayScale)
                    .placeholder { Image("placeholder").resizable().scaledToFill() }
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
            }
            .buttonStyle(.card)
            .focusEffectDisabled(reduceMotion)
            .focused(drawerFocus, equals: .list(index))
            .onMoveCommand { direction in
                if direction == .up { drawerFocus.wrappedValue = .section(playControlCardViewModel.selectIndex) }
            }
            .accessibilityLabel(Text(verbatim: "\(room.roomTitle.orDash)，\(room.userName.orDash)"))
            .accessibilityValue(checkingState ? "正在获取直播状态" : room.liveStateFormat())

            VStack(alignment: .leading, spacing: TVFullUILayout.roomTitleSpacing) {
                TranslatedRoomTitle(room.roomTitle.orDash)
                    .font(.system(size: max(25, titleSize), weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(verbatim: room.userName.orDash)
                    .font(.system(size: max(23, authorSize), weight: .medium))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
            }
            .frame(width: width, alignment: .leading)
            .offset(y: focused && !reduceMotion ? TVFullUILayout.roomFocusOffset : 0)
            .padding(.bottom, TVFullUILayout.roomFocusOffset)
            .animation(TVFullUIMotion.focusLift(reduceMotion: reduceMotion), value: focused)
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
        var room = playControlCardViewModel.liveModel
        if let resolvedState { room.liveState = resolvedState }
        return room
    }

    private func needsStatus(_ room: LiveModel) -> Bool {
        guard let state = room.liveState, let status = LiveState(rawValue: state) else { return true }
        return status == .unknow
    }

    @ViewBuilder private func coverBadges(_ room: LiveModel) -> some View {
        if playControlCardViewModel.selectIndex != 2 {
            HStack(spacing: 8) {
                if let image = TVPlatformIconProvider.tabImage(for: room.liveType) {
                    Image(uiImage: image)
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
                        Text(room.liveStateFormat()).font(TVFullUIType.badge).lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 40)
                    .background(.black.opacity(0.58), in: Capsule())
                }
            }
            .padding(10)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder private func watchedCount(_ room: LiveModel) -> some View {
        if let count = room.liveWatchedCount, !count.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "eye.fill").font(.system(size: 16))
                Text(count.formatWatchedCount()).font(TVFullUIType.cardMeta.monospacedDigit()).lineLimit(1)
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
