//
//  LiveCardView.swift
//  SimpleLiveTVOS
//
//  Created by pangchong on 2023/10/9.
//

import SharedAssets
import SwiftUI
import Observation
import AngelLiveCore
import AngelLiveDependencies

struct LiveCardView: View {

    @Environment(LiveViewModel.self) var liveViewModel
    @Environment(AppState.self) var appViewModel
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    let index: Int
    var externalFocusState: FocusState<FocusableField?>.Binding?
    var onMoveCommand: ((MoveCommandDirection) -> Void)? = nil
    var currentLiveModel: LiveModel? = nil
    var parentHandlesRoomFocus = false
    var onToast: (@MainActor (Bool, String) -> Void)? = nil
    // LiveModel 的相等判断只比较房间身份。收藏数据版本作为独立输入，
    // 让同一房间的新封面、标题等内容触发视图更新，不重建卡片或焦点状态。
    var contentRevision: Int = 0
    var cardWidth: CGFloat = TVLayout.gridCardWidth
    var coverHeight: CGFloat = TVLayout.roomCoverHeight(for: TVLayout.gridCardWidth)
    var usesPoster = false
    var posterProgress: OnDemandFavoriteProgressSummary?
    var showsPinAction = false
    var homeSelection: (@MainActor () -> Void)? = nil
    var onCoverPresentationChange: (@MainActor (Bool) -> Void)? = nil
    /// History owns selection and deletion by stable record identity.
    var historySelection: (() -> Void)? = nil
    var historyDeletion: (() -> Void)? = nil
    var historyFocusID: String? = nil
    /// 短剧、点播卡片的显示模型用标题和进度替代了原房间信息。
    var historyOriginalRoom: LiveModel? = nil
    var showsPlatformBadge: Bool = true
    var isCheckingHomeRoom = false
    var cancelHomeCheck: (@MainActor () -> Void)? = nil
    @State private var isLive: Bool = false
    @State private var qrCodeSheetRoom: LiveModel?
    @State private var editingBookmark: StreamBookmark?
    @State private var deletingBookmark: StreamBookmark?
    @State private var playbackCheckTask: Task<Void, Never>?
    @FocusState private var internalFocusState: FocusableField?
    @State private var coverIsFocused = false

    /// 卡片底部渐变，用于显示观看人数
    private let cardGradient = LinearGradient(stops: [
        .init(color: .black.opacity(0.6), location: 0.0),
        .init(color: .black.opacity(0.3), location: 0.5),
        .init(color: .clear, location: 1.0)
    ], startPoint: .bottom, endPoint: .top)
    private var isFocused: Bool { coverIsFocused }

    private var coverSize: CGSize {
        CGSize(width: cardWidth, height: coverHeight)
    }

    private var isCheckingPlayback: Bool {
        playbackCheckTask != nil || isCheckingHomeRoom
    }

    private var focusValue: FocusableField {
        historyFocusID.map(FocusableField.historyContent) ?? .mainContent(index)
    }

    private var displayedRoom: LiveModel? {
        if let currentLiveModel { return currentLiveModel }
        let rooms = liveViewModel.roomList
        return rooms.indices.contains(index) ? rooms[index] : nil
    }

    var body: some View {
        if let room = displayedRoom {
            Group {
                if usesPoster {
                    TVPosterCardView(room: room, width: cardWidth, isFocused: isFocused,
                                     showsSource: isMixedPlatformList, progress: posterProgress,
                                     loadsProgress: liveViewModel.roomListType != .favorite) { artwork in
                        coverSection(currentLiveModel: room, poster: artwork)
                            .accessibilityLabel(room.roomTitle)
                            .accessibilityValue(posterProgress?.displayText ?? "")
                    }
                } else {
                    VStack(alignment: .leading, spacing: TVLayout.roomInfoSpacing) {
                        coverSection(currentLiveModel: room)
                        streamerInfoSection(currentLiveModel: room)
                    }
                    .frame(width: cardWidth)
                    .frame(minHeight: coverHeight + TVLayout.roomInfoHeight, alignment: .top)
                }
            }
            .onChange(of: room) { cancelPlaybackCheck() }
            .onChange(of: room.userId) { cancelPlaybackCheck() }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { cancelPlaybackCheck() }
            }
            .onDisappear { cancelPlaybackCheck() }
            .fullScreenCover(item: $qrCodeSheetRoom, onDismiss: finishCardPresentation) { selected in
                TVRoomOriginalLinkQRCodeSheet(room: selected)
                    .presentationBackground(.clear)
            }
            .fullScreenCover(item: $editingBookmark, onDismiss: finishCardPresentation) { bookmark in
                TVDirectStreamEditView(bookmark: bookmark)
                    .environment(appViewModel)
                    .presentationBackground(.clear)
            }
            .alert("删除直链？", isPresented: deletionPresented, presenting: deletingBookmark) { bookmark in
                Button("取消", role: .cancel) {}
                Button("删除直链", role: .destructive) {
                    Task {
                        await appViewModel.bookmarkService.remove(bookmark)
                        if let error = appViewModel.bookmarkService.syncError {
                            presentToast(false, title: error)
                        }
                    }
                }
            } message: { bookmark in
                Text("将从「我的直链」移除“\(bookmark.title)”。已有收藏和历史记录会保留，但可能无法继续播放。")
            }
        }
    }

    private var deletionPresented: Binding<Bool> {
        Binding(get: { deletingBookmark != nil }, set: { presented in
            if !presented {
                deletingBookmark = nil
                onCoverPresentationChange?(false)
            }
        })
    }

    private func finishCardPresentation() {
        onCoverPresentationChange?(false)
        restoreCardFocus()
    }

    // MARK: - 封面区域
    @ViewBuilder
    private func coverSection(currentLiveModel: LiveModel, poster: OnDemandPosterArtwork? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: TVLayout.roomCoverRadius, style: .continuous)
        Button {
            enterDetailRoom(currentLiveModel)
        } label: {
            Group {
                if let poster {
                    poster
                        .frame(width: cardWidth, height: cardWidth / OnDemandListProfile.posterAspectRatio)
                } else {
                    coverArtwork(for: currentLiveModel)
                        .overlay(alignment: .top) { coverBadges(for: currentLiveModel) }
                }
            }
                .overlay {
                    if isCheckingPlayback {
                        ProgressView()
                            .tint(.white)
                            .padding(12)
                            .background(.black.opacity(0.58), in: Circle())
                            .accessibilityLabel("正在核验直播状态")
                            .allowsHitTesting(false)
                    }
                }
                .clipShape(shape)
                .overlay {
                    if reduceMotion, isFocused {
                        shape.strokeBorder(.white, lineWidth: 3)
                            .allowsHitTesting(false)
                    }
                }
                .modifier(CardCoverFocusObserver { focused in
                    coverIsFocused = focused
                    if !focused { cancelPlaybackCheck() }
                    if focused && !parentHandlesRoomFocus { handleRoomFocus(currentLiveModel) }
                })
        }
        .buttonStyle(.card)
        .focusEffectDisabled(reduceMotion)
        .accessibilityIdentifier(historyFocusID.map { "history.card.\($0)" } ?? "live.card.\(currentLiveModel.id)")
        .focused(externalFocusState ?? $internalFocusState, equals: focusValue)
        .onMoveCommand { direction in
            Logger.debug("LiveCardView onMoveCommand index=\(index) direction=\(direction)", category: .ui)
            onMoveCommand?(direction)
        }
        .contextMenu { contextMenuContent(for: currentLiveModel) }
        .accessibilityActions { directStreamActions(for: currentLiveModel) }
        .fullScreenCover(isPresented: $isLive, onDismiss: {
            onCoverPresentationChange?(false)
            restoreOnDemandCardFocus()
            guard !usesPoster else { return }
            let exitedRoom = liveViewModel.roomInfoViewModel?.currentRoom ?? currentLiveModel
            Task { @MainActor in
                await appViewModel.favoriteViewModel.refreshRoomAfterPlaybackExit(exitedRoom)
            }
        }) {
            playerFullScreenContent
        }
    }

    private func cardImage(_ url: URL?, size: CGSize, liveType: LiveType) -> KFImage {
        KFImage.tvListThumbnail(url: url, size: size, displayScale: displayScale, liveType: liveType)
    }

    @ViewBuilder
    private func coverArtwork(for room: LiveModel) -> some View {
        let native = PlaylistPlatformIdentity.isPlaylist(room.liveType) || DirectStreamPlatformIdentity.isDirectStream(room.liveType)
        let count = native ? "" : (room.liveWatchedCount?.formatWatchedCount() ?? "")
        ZStack(alignment: .topLeading) {
            if native {
                playlistLogoCover(room)
            } else {
                roomCover(for: room)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(native ? room.roomTitle.orDash : room.userName.orDash)
        .accessibilityValue(count.isEmpty ? "" : "观看人数 \(count)")
    }

    private func roomCover(for room: LiveModel) -> some View {
        let size = coverSize
        let url = URL(string: room.roomCover)
        return ZStack(alignment: .bottom) {
            coverBackground(url, liveType: room.liveType)
            cardImage(url, size: CGSize(width: size.width * 1.25, height: size.height * 1.25), liveType: room.liveType)
                .onFailure { _ in
                    Logger.warning("Room cover image loading failed", category: .ui)
                }
                .placeholder { placeholderImage }
                .resizable()
                .scaledToFit()
                .frame(width: size.width, height: size.height)

            Rectangle()
                .fill(cardGradient)
                .frame(height: 50)

            if let watchedCount = room.liveWatchedCount, !watchedCount.isEmpty {
                HStack {
                    Spacer()
                    watchedCountBadge(count: watchedCount)
                }
                .padding(.trailing, 10)
                .padding(.bottom, 10)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    @ViewBuilder
    private func coverBackground(_ url: URL?, liveType: LiveType) -> some View {
        KFImage.tvListThumbnail(
            url: url,
            size: CGSize(width: 96, height: 54),
            displayScale: 1,
            blurRadius: 10,
            liveType: liveType
        )
            .placeholder { placeholderImage }
            .resizable()
            .scaledToFill()
            .frame(width: coverSize.width, height: coverSize.height)
            .clipped()
            .overlay {
                RadialGradient(
                    colors: [.clear, .black.opacity(0.28)], center: .center,
                    startRadius: 0, endRadius: cardWidth / 2
                )
            }
    }

    // MARK: - 主播信息区域
    @ViewBuilder
    private func streamerInfoSection(currentLiveModel: LiveModel) -> some View {
        let isDirect = DirectStreamPlatformIdentity.isDirectStream(currentLiveModel.liveType)
        let isPlaylist = PlaylistPlatformIdentity.isPlaylist(currentLiveModel.liveType)
        let avatarSize = TVLayout.roomAvatarSize
        HStack(spacing: TVLayout.roomAvatarSpacing) {
            // 主播头像
            Group {
                if isDirect {
                    Circle().fill(.quaternary)
                        .overlay {
                            Image(systemName: TVPlatformIconProvider.directStreamSymbol)
                                .font(TVTypography.cardMeta)
                                .accessibilityHidden(true)
                        }
                } else if isPlaylist {
                    ZStack {
                        Circle().fill(.quaternary)
                        if let avatarURL = URL(string: currentLiveModel.userHeadImg), !currentLiveModel.userHeadImg.isEmpty {
                            cardImage(avatarURL, size: CGSize(width: 30, height: 30), liveType: currentLiveModel.liveType)
                                .placeholder { playlistMonogram(currentLiveModel, size: 23) }
                                .resizable()
                                .scaledToFit()
                                .padding(7)
                        } else {
                            playlistMonogram(currentLiveModel, size: 23)
                        }
                    }
                } else if !currentLiveModel.userHeadImg.isEmpty,
                   let avatarURL = URL(string: currentLiveModel.userHeadImg) {
                    cardImage(avatarURL, size: CGSize(width: avatarSize, height: avatarSize), liveType: currentLiveModel.liveType)
                        .placeholder { avatarFallback }
                        .resizable()
                        .scaledToFill()
                } else {
                    avatarFallback
                }
            }
            .frame(width: avatarSize, height: avatarSize)
            .clipShape(Circle())
            .overlay {
                Circle().strokeBorder(.white.opacity(isFocused ? 0.8 : 0), lineWidth: 1 / max(1, displayScale))
            }

            VStack(alignment: .leading, spacing: TVLayout.roomTitleSpacing) {
                Text(verbatim: isPlaylist || isDirect ? currentLiveModel.roomTitle.orDash : currentLiveModel.userName.orDash)
                    .font(TVTypography.cardTitle)
                    .opacity(isFocused ? 1 : 0.88)
                    .lineLimit(1)
                Group {
                    if isDirect {
                        Text(verbatim: DirectStreamPlatformIdentity.displayName)
                    } else if isPlaylist {
                        Text(currentLiveModel.userName.orDash)
                    } else if historySelection == nil {
                        TranslatedRoomTitle(currentLiveModel.roomTitle.orDash)
                    } else {
                        Text(currentLiveModel.roomTitle.orDash)
                    }
                }
                .font(historySelection != nil ? TVTypography.cardMeta.monospacedDigit() : TVTypography.cardMeta)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .offset(y: isFocused && !reduceMotion ? TVLayout.roomFocusOffset : 0)
        .padding(.bottom, TVLayout.roomFocusOffset)
        .animation(TVMotion.focusLift(reduceMotion: reduceMotion), value: isFocused)
    }

    // MARK: - 播放列表台标

    /// 直链和播放列表频道没有直播截图，使用台标或标题首字。
    private func playlistLogoCover(_ model: LiveModel) -> some View {
        ZStack {
            Rectangle()
                .fill(.quaternary)
            if let url = URL(string: model.roomCover), !model.roomCover.isEmpty {
                let inset = coverSize.height * 0.18
                cardImage(
                    url,
                    size: CGSize(width: coverSize.width - 2 * inset, height: coverSize.height - 2 * inset),
                    liveType: model.liveType
                )
                    .placeholder { playlistMonogram(model, size: coverSize.height * 0.4) }
                    .resizable()
                    .scaledToFit()
                    .padding(inset)
            } else {
                playlistMonogram(model, size: coverSize.height * 0.4)
            }
        }
        .frame(width: coverSize.width, height: coverSize.height)
    }

    private func playlistMonogram(_ model: LiveModel, size: CGFloat) -> some View {
        Text(PlaylistIconCache.monogram(for: model.roomTitle))
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }

    // MARK: - 子视图组件

    /// 占位图
    private var placeholderImage: some View {
        Image("placeholder")
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: coverSize.width, height: coverSize.height)
    }

    /// 头像兜底（URL 空 / 加载失败）
    private var avatarFallback: some View {
        Circle()
            .fill(Color.gray.opacity(0.3))
            .overlay(
                Image(systemName: "person.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundColor(.white.opacity(0.7))
                    .padding(6)
            )
    }

    private var isMixedPlatformList: Bool {
        switch liveViewModel.roomListType {
        case .live: false
        case .search: liveViewModel.liveType == .placeholder
        case .favorite, .history: true
        }
    }

    private func coverBadges(for room: LiveModel) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if showsPinAction, room.pinnedAt != nil {
                Image(systemName: "pin.fill")
                    .font(TVTypography.badge)
                    .frame(width: 40, height: 40)
                    .background(.black.opacity(0.58), in: Circle())
                    .accessibilityLabel("已置顶")
            }
            if showsPlatformBadge, isMixedPlatformList, room.liveType != .placeholder {
                Text(LiveParseTools.getLivePlatformName(room.liveType))
                    .font(TVTypography.cardMeta)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(.black.opacity(0.62), in: Capsule())
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(10)
        .allowsHitTesting(false)
    }

    private func watchedCountBadge(count: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "eye.fill")
                .font(.system(size: 16))
            Text(count.formatWatchedCount())
                .font(TVTypography.cardMeta.monospacedDigit())
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(
            LinearGradient(colors: [.black.opacity(0.54), .black.opacity(0.72)], startPoint: .top, endPoint: .bottom),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
    }

    @ViewBuilder
    private func contextMenuContent(for room: LiveModel) -> some View {
        if historySelection != nil {
            originalLinkQRCodeButton(for: historyOriginalRoom ?? room)
        } else {
            if !usesPoster, !PlatformHostBehavior.isOnDemand(room.liveType),
               liveViewModel.roomListType != .history, room.liveType != .placeholder {
                Button {
                    Task { @MainActor in
                        let result = await appViewModel.favoriteViewModel.refreshRoom(room)
                        if result.succeeded {
                            let statusText = result.updatedRoom.liveState == LiveState.live.rawValue ? "正在直播" : "暂未开播"
                            presentToast(true, title: "状态已更新：\(statusText)")
                        } else {
                            presentToast(false, title: "刷新直播状态失败")
                        }
                    }
                } label: {
                    Label("刷新直播状态", systemImage: "arrow.clockwise")
                }
            }
            if showsPinAction {
                FavoritePinButton(favorites: appViewModel.favoriteViewModel, room: room)
            }
            CardFavoriteMenuButton(room: room, appViewModel: appViewModel, presentToast: presentToast) {
                originalLinkQRCodeButton(for: room)
            }
        }
        if liveViewModel.roomListType == .history || historyDeletion != nil {
            historyDeleteButton
        }
        directStreamActions(for: room)
    }

    @ViewBuilder
    private func directStreamActions(for room: LiveModel) -> some View {
        // 未匹配书签的旧历史仍可回放，不能用旧历史 ID 编辑或删除书签。
        if DirectStreamPlatformIdentity.isDirectStream(room.liveType),
           appViewModel.bookmarkService.bookmarks.contains(where: { $0.id == room.roomId }) {
            Button {
                guard let bookmark = appViewModel.bookmarkService.bookmark(id: room.roomId) else { return }
                cancelPlaybackCheck()
                onCoverPresentationChange?(true)
                editingBookmark = bookmark
            } label: {
                Label("编辑直链", systemImage: "pencil")
            }
            .accessibilityIdentifier("tv.directStream.edit")
            Button(role: .destructive) {
                guard let bookmark = appViewModel.bookmarkService.bookmark(id: room.roomId) else { return }
                cancelPlaybackCheck()
                onCoverPresentationChange?(true)
                deletingBookmark = bookmark
            } label: {
                Label("删除直链", kubaiMenuIcon: .trash, displayScale: displayScale)
            }
            .accessibilityIdentifier("tv.directStream.delete")
        }
    }

    @ViewBuilder
    private func originalLinkQRCodeButton(for room: LiveModel) -> some View {
        if room.liveType != .placeholder {
            Button {
                cancelPlaybackCheck()
                onCoverPresentationChange?(true)
                qrCodeSheetRoom = room
            } label: {
                Label("原链接二维码", kubaiMenuIcon: .qrCode, displayScale: displayScale)
            }
            .disabled(!PlatformHostBehavior.canResolveOriginalRoomURL(for: room))
        }
    }

    private var historyDeleteButton: some View {
        Button(role: .destructive) {
            if let historyDeletion {
                historyDeletion()
            } else {
                liveViewModel.deleteHistory(index: index)
            }
        } label: {
            Label("删除此记录", kubaiMenuIcon: .trash, displayScale: displayScale)
        }
        .accessibilityIdentifier("history.delete")
    }

    /// 播放器全屏内容
    @ViewBuilder
    private var playerFullScreenContent: some View {
        if let room = liveViewModel.vodRoom {
            TVVodContainerView(room: room, settings: appViewModel.generalSettingsViewModel) {
                isLive = false
            }
            .id(room.id)
        } else if let room = liveViewModel.shortDramaRoom {
            TVShortDramaPlayerView(room: room) {
                isLive = false
            }
            .id(room.id)
        } else if let player = liveViewModel.roomInfoViewModel {
            DetailPlayerView { isLive, _ in self.isLive = isLive }
            .environment(player)
            .environment(appViewModel)
            .edgesIgnoringSafeArea(.all)
        }
    }

    // MARK: - 事件处理

    private func presentToast(_ success: Bool, title: String) {
        if let onToast {
            onToast(success, title)
        } else {
            liveViewModel.showToast(success, title: title)
        }
    }

    private func restoreOnDemandCardFocus() {
        // Keep the on-demand content alive through cover dismissal;
        // clearing it in onExit removes its focused view before the transition ends.
        guard liveViewModel.shortDramaRoom != nil || liveViewModel.vodRoom != nil else { return }
        liveViewModel.shortDramaRoom = nil
        liveViewModel.vodRoom = nil
        restoreCardFocus()
    }

    private func restoreCardFocus() {
        if usesPoster, showsPinAction, let externalFocusState {
            let rooms = liveViewModel.roomList
            if let currentLiveModel, let target = rooms.firstIndex(of: currentLiveModel) {
                externalFocusState.wrappedValue = .mainContent(target)
            } else if !rooms.isEmpty {
                externalFocusState.wrappedValue = .mainContent(min(index, rooms.count - 1))
            } else {
                externalFocusState.wrappedValue = .favoriteKind(.onDemand)
            }
            return
        }
        if let externalFocusState {
            externalFocusState.wrappedValue = focusValue
        } else {
            internalFocusState = focusValue
        }
    }

    private var boundFavoriteRoom: LiveModel? {
        liveViewModel.roomListType == .favorite ? currentLiveModel : nil
    }

    private func selectBoundFavorite(_ room: LiveModel) {
        let favorites = appViewModel.favoriteViewModel
        guard showsPinAction, !usesPoster else {
            liveViewModel.currentRoom = room
            liveViewModel.selectedRoomListIndex = favorites.indexOfFavorite(room, in: liveViewModel.roomList) ?? index
            return
        }
        let rooms = favorites.liveRoomList
        if !rooms.isTriviallyIdentical(to: liveViewModel.roomList) {
            liveViewModel.roomList = rooms
        }
        let selected = favorites.indexOfFavorite(room, in: rooms, preferredIndex: index)
        liveViewModel.currentRoom = selected.map { rooms[$0] }
        liveViewModel.selectedRoomListIndex = selected ?? -1
    }

    private func handleRoomFocus(_ room: LiveModel) {
        guard historySelection == nil else { return }
        if let room = boundFavoriteRoom {
            selectBoundFavorite(room)
            return
        }
        liveViewModel.currentRoom = room
        liveViewModel.selectedRoomListIndex = index
        guard historyDeletion == nil else { return }
        if liveViewModel.roomListType == .search {
            let columns = usesPoster ? TVPosterLayout.posterGridColumns : TVLayout.gridColumns
            if index >= liveViewModel.roomList.count - columns {
                liveViewModel.searchRequest.loadMore()
            }
        } else if liveViewModel.roomListType == .live, liveViewModel.usesCategoryRoomCache,
                  index >= liveViewModel.roomList.count - (usesPoster ? TVPosterLayout.posterGridColumns : TVLayout.gridColumns) {
            liveViewModel.loadMoreDisplayedRooms()
        }
    }

    private func enterDetailRoom(_ room: LiveModel) {
        guard !isCheckingPlayback, !isLive, qrCodeSheetRoom == nil,
              editingBookmark == nil, deletingBookmark == nil else { return }
        if let homeSelection {
            homeSelection()
            return
        }
        if let historySelection {
            historySelection()
            return
        }
        if let room = boundFavoriteRoom {
            selectBoundFavorite(room)
        } else {
            liveViewModel.currentRoom = room
            liveViewModel.selectedRoomListIndex = index
        }

        guard let room = liveViewModel.currentRoom else { return }
        if TVVodRoute.matches(room: room, appViewModel: appViewModel)
            || TVShortDramaRoute.matches(room: room, appViewModel: appViewModel) {
            proceedToPlayer()
            return
        }

        if usesPoster {
            presentToast(false, title: "当前来源不可用，请检查来源配置")
            return
        }
        if PlatformHostBehavior.isPlayableRoom(room, includesOnDemand: true) {
            proceedToPlayer()
            return
        }
        if liveViewModel.roomListType == .live,
           !PlatformCapability.supports(.liveState, for: room.liveType) {
            proceedToPlayer()
            return
        }

        let category = liveViewModel.displayedCategoryModel
        let tab = appViewModel.selection
        let playbackTask = Task { @MainActor in
            guard !Task.isCancelled else { return }
            defer {
                // 取消时已同步释放卡片，旧请求结束不能清掉下一次点击的任务。
                if !Task.isCancelled { playbackCheckTask = nil }
            }
            do {
                let state = try await ApiManager.getCurrentRoomLiveState(
                    roomId: room.roomId,
                    userId: room.userId,
                    liveType: room.liveType
                )
                guard let target = currentPlaybackTarget(room, category: category, tab: tab) else { return }
                var updatedRoom = target.room
                updatedRoom.liveState = state.rawValue
                if liveViewModel.roomListType == .search {
                    liveViewModel.searchRequest.updateRoomLiveState(id: room.id, state: state.rawValue)
                } else {
                    if showsPinAction {
                        liveViewModel.roomList = appViewModel.favoriteViewModel.liveRoomList
                        liveViewModel.selectedRoomListIndex = target.index
                    }
                    liveViewModel.roomList[target.index] = updatedRoom
                }
                liveViewModel.currentRoom = updatedRoom
                if PlatformHostBehavior.isPlayableRoom(updatedRoom, includesOnDemand: true) {
                    proceedToPlayer()
                } else if state != .close || DirectStreamPlatformIdentity.isDirectStream(updatedRoom.liveType) {
                    presentToast(false, title: "该房间暂不可播放")
                } else {
                    presentToast(false, title: "主播已经下播")
                }
            } catch {
                guard currentPlaybackTarget(room, category: category, tab: tab) != nil else { return }
                presentToast(false, title: "状态获取失败,请稍后再试")
            }
        }
        playbackCheckTask = playbackTask
    }

    private func cancelPlaybackCheck() {
        if let playbackCheckTask {
            playbackCheckTask.cancel()
            self.playbackCheckTask = nil
        }
        cancelHomeCheck?()
    }

    /// 查询期间收藏可能重排，分类可能切换，详情刷新也可能更新同一房间的标题与封面。
    private func currentPlaybackTarget(
        _ room: LiveModel, category: CategoryRoomListModel?, tab: Int
    ) -> (index: Int, room: LiveModel)? {
        guard !Task.isCancelled, liveViewModel.currentRoom?.id == room.id else { return nil }
        guard coverIsFocused, appViewModel.selection == tab, !liveViewModel.isSidebarExpanded,
              liveViewModel.displayedCategoryModel === category,
              liveViewModel.currentRoom?.userId == room.userId else { return nil }
        let rooms = showsPinAction ? appViewModel.favoriteViewModel.liveRoomList : liveViewModel.roomList
        let targetIndex: Int? = showsPinAction
            ? appViewModel.favoriteViewModel.indexOfFavorite(room, in: rooms, preferredIndex: index)
            : liveViewModel.selectedRoomListIndex
        guard let targetIndex, showsPinAction || targetIndex == index, rooms.indices.contains(targetIndex),
              rooms[targetIndex] == room, rooms[targetIndex].userId == room.userId else { return nil }
        return (targetIndex, rooms[targetIndex])
    }

    private func proceedToPlayer() {
        guard let currentRoom = liveViewModel.currentRoom else { return }
        if !TVVodRoute.matches(room: currentRoom, appViewModel: appViewModel),
           !TVShortDramaRoute.matches(room: currentRoom, appViewModel: appViewModel) {
            appViewModel.historyViewModel.addHistory(room: currentRoom)
        }
        liveViewModel.createCurrentRoomViewModel(enterFromLive: liveViewModel.roomListType == .live)
        onCoverPresentationChange?(true)
        isLive = true
    }
}

/// 按钮标签收到原生焦点变化，按钮外的主播信息只更新本张卡片。
private struct CardCoverFocusObserver: ViewModifier {
    @Environment(\.isFocused) private var isFocused
    let onChange: @MainActor (Bool) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: isFocused, initial: true) { _, focused in
            onChange(focused)
        }
    }
}

private extension AppFavoriteModel {
    @MainActor
    func indexOfFavorite(_ room: LiveModel, in rooms: [LiveModel], preferredIndex: Int? = nil) -> Int? {
        let key = favoriteKey(for: room)
        func matches(_ candidate: LiveModel) -> Bool {
            candidate.liveType == room.liveType && favoriteKey(for: candidate) == key
        }
        if let preferredIndex, rooms.indices.contains(preferredIndex), matches(rooms[preferredIndex]) {
            return preferredIndex
        }
        return rooms.firstIndex(where: matches)
    }
}

/// 收藏成员变化只更新菜单项。操作使用打开菜单的房间，异步返回时焦点可以已移走。
private struct CardFavoriteMenuButton<OriginalLinkButton: View>: View {
    let room: LiveModel
    let appViewModel: AppState
    let presentToast: @MainActor (Bool, String) -> Void
    @ViewBuilder let originalLinkButton: () -> OriginalLinkButton
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let favorites = appViewModel.favoriteViewModel
        let isFavorite = favorites.isFavorited(room: room)
        let favoriteButton = Button(role: isFavorite ? .destructive : nil) {
            Task {
                do {
                    if isFavorite {
                        try await favorites.removeFavoriteRoom(room: room)
                    } else {
                        var favorite = room
                        if !PlatformHostBehavior.isOnDemand(room.liveType),
                           room.liveState?.isEmpty != false {
                            favorite.liveState = try await ApiManager.getCurrentRoomLiveState(
                                roomId: room.roomId, userId: room.userId, liveType: room.liveType
                            ).rawValue
                        }
                        try await favorites.addFavorite(room: favorite)
                    }
                    presentToast(true, isFavorite ? "取消收藏成功" : "收藏成功")
                    TopShelfManager.publish(favorites: favorites.liveRoomList)
                } catch {
                    presentToast(false, FavoriteService.formatErrorCode(error: error))
                }
            }
        } label: {
            Label(isFavorite ? "取消收藏" : "收藏", kubaiMenuIcon: .heart,
                  variant: isFavorite ? .outline : .fill, displayScale: displayScale)
        }
        if !isFavorite { favoriteButton }
        originalLinkButton()
        if isFavorite { favoriteButton }
    }
}
