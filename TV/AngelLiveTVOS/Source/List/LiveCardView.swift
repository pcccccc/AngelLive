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
    @Environment(\.usesFullUI) private var usesFullUI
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
    var cardWidth: CGFloat = TVFullUILayout.gridCardWidth
    var coverHeight: CGFloat = TVFullUILayout.roomCoverHeight(for: TVFullUILayout.gridCardWidth)
    var showsPinAction = false
    var homeSelection: (@MainActor () -> Void)? = nil
    var onCoverPresentationChange: (@MainActor (Bool) -> Void)? = nil
    /// FullUI history owns selection and deletion by stable record identity.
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
    @State private var playbackCheckTask: Task<Void, Never>?
    @FocusState private var internalFocusState: FocusableField?
    @State private var coverIsFocused = false

    /// 卡片底部渐变，用于显示观看人数
    private let cardGradient = LinearGradient(stops: [
        .init(color: .black.opacity(0.6), location: 0.0),
        .init(color: .black.opacity(0.3), location: 0.5),
        .init(color: .clear, location: 1.0)
    ], startPoint: .bottom, endPoint: .top)
    private var isFocused: Bool {
        usesFullUI ? coverIsFocused : shellFocusValue == focusValue
    }

    private var coverSize: CGSize {
        usesFullUI ? CGSize(width: cardWidth, height: coverHeight) : CGSize(width: 370, height: 210)
    }

    private var isCheckingPlayback: Bool {
        playbackCheckTask != nil || isCheckingHomeRoom
    }

    private var focusValue: FocusableField {
        historyFocusID.map(FocusableField.historyContent) ?? .mainContent(index)
    }

    private var shellFocusValue: FocusableField? {
        guard !usesFullUI else { return nil }
        return externalFocusState?.wrappedValue ?? internalFocusState
    }

    private var displayedRoom: LiveModel? {
        if let currentLiveModel { return currentLiveModel }
        let rooms = liveViewModel.roomList
        return rooms.indices.contains(index) ? rooms[index] : nil
    }

    private var titleTranslationEnabled: Bool {
        historySelection == nil
            && usesFullUI
    }

    var body: some View {
        if let room = displayedRoom {
            let card = VStack(alignment: .leading, spacing: usesFullUI ? TVFullUILayout.roomInfoSpacing : 12) {
                // 封面区域
                coverSection(currentLiveModel: room)

                // 主播信息区域
                streamerInfoSection(currentLiveModel: room)
            }
            if usesFullUI {
                card
                    .frame(width: cardWidth)
                    .frame(minHeight: coverHeight + TVFullUILayout.roomInfoHeight, alignment: .top)
                    .onChange(of: room) { cancelPlaybackCheck() }
                    .onChange(of: room.userId) { cancelPlaybackCheck() }
                    .onChange(of: scenePhase) { _, phase in
                        if phase != .active { cancelPlaybackCheck() }
                    }
                    .onDisappear { cancelPlaybackCheck() }
                    .fullScreenCover(item: $qrCodeSheetRoom, onDismiss: {
                        onCoverPresentationChange?(false)
                        restoreCardFocus()
                    }) { selected in
                        TVRoomOriginalLinkQRCodeSheet(room: selected)
                            .presentationBackground(.clear)
                    }
            } else {
                card
            }
        }
    }

    // MARK: - 封面区域
    @ViewBuilder
    private func coverSection(currentLiveModel: LiveModel) -> some View {
        @Bindable var model = liveViewModel
        let shape = RoundedRectangle(cornerRadius: usesFullUI ? TVFullUILayout.roomCoverRadius : 12, style: .continuous)
        Button {
            enterDetailRoom(currentLiveModel)
        } label: {
            coverArtwork(for: currentLiveModel)
                .overlay(alignment: .top) {
                    if usesFullUI {
                        coverBadges(for: currentLiveModel)
                    }
                }
                .overlay {
                    if usesFullUI, isCheckingPlayback {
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
                    if usesFullUI, reduceMotion, isFocused {
                        shape.strokeBorder(.white, lineWidth: 3)
                            .allowsHitTesting(false)
                    }
                }
                .modifier(CardCoverFocusObserver(enabled: usesFullUI) { focused in
                    coverIsFocused = focused
                    if !focused { cancelPlaybackCheck() }
                    if focused && !parentHandlesRoomFocus { handleRoomFocus(currentLiveModel) }
                })
        }
        .buttonStyle(.card)
        .focusEffectDisabled(usesFullUI && reduceMotion)
        .accessibilityIdentifier(historyFocusID.map { "history.card.\($0)" } ?? "live.card.\(currentLiveModel.id)")
        .focused(externalFocusState ?? $internalFocusState, equals: focusValue)
        .onMoveCommand { direction in
            Logger.debug("LiveCardView onMoveCommand index=\(index) direction=\(direction)", category: .ui)
            onMoveCommand?(direction)
        }
        .onChange(of: shellFocusValue) { _, focused in
            if focused == focusValue { handleRoomFocus(currentLiveModel) }
        }
        .alert("提示", isPresented: usesFullUI ? .constant(false) : $model.showAlert) {
            alertButtons
        } message: {
            Text("确认取消收藏吗")
        }
        .contextMenu { contextMenuContent(for: currentLiveModel) }
        .fullScreenCover(isPresented: $isLive, onDismiss: {
            if usesFullUI { onCoverPresentationChange?(false) }
            restoreOnDemandCardFocus()
        }) {
            playerFullScreenContent
        }
    }

    private func cardImage(_ url: URL?, size: CGSize) -> KFImage {
        guard usesFullUI else { return KFImage(url) }
        return KFImage.tvListThumbnail(url: url, size: size, displayScale: displayScale)
    }

    @ViewBuilder
    private func coverArtwork(for room: LiveModel) -> some View {
        let isPlaylist = PlaylistPlatformIdentity.isPlaylist(room.liveType)
        let artwork = ZStack(alignment: .topLeading) {
            if isPlaylist {
                playlistLogoCover(room)
            } else {
                roomCover(for: room)
            }
        }
        if usesFullUI {
            let title = isPlaylist ? room.roomTitle.orDash : room.userName.orDash
            let count = isPlaylist ? "" : (room.liveWatchedCount?.formatWatchedCount() ?? "")
            artwork
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityValue(count.isEmpty ? "" : "观看人数 \(count)")
        } else {
            artwork
        }
    }

    private func roomCover(for room: LiveModel) -> some View {
        let size = coverSize
        let url = URL(string: room.roomCover)
        return ZStack(alignment: .bottom) {
            coverBackground(url)
            cardImage(url, size: CGSize(width: size.width * 1.25, height: size.height * 1.25))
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

            if let watchedCount = room.liveWatchedCount, !usesFullUI || !watchedCount.isEmpty {
                HStack {
                    Spacer()
                    watchedCountBadge(count: watchedCount)
                }
                .padding(.trailing, 10)
                .padding(.bottom, usesFullUI ? 10 : 8)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    @ViewBuilder
    private func coverBackground(_ url: URL?) -> some View {
        let background = (usesFullUI
            ? KFImage.tvListThumbnail(url: url, size: CGSize(width: 96, height: 54), displayScale: 1, blurRadius: 10)
            : KFImage(url))
            .placeholder { placeholderImage }
            .resizable()
            .scaledToFill()
            .frame(width: coverSize.width, height: coverSize.height)
        if usesFullUI {
            background.clipped()
                .overlay {
                    RadialGradient(
                        colors: [.clear, .black.opacity(0.28)], center: .center,
                        startRadius: 0, endRadius: cardWidth / 2
                    )
                }
        } else {
            background.blur(radius: 15).clipped()
        }
    }

    // MARK: - 主播信息区域
    @ViewBuilder
    private func streamerInfoSection(currentLiveModel: LiveModel) -> some View {
        let titleFont = usesFullUI ? TVFullUIType.cardTitle : Font.system(size: 20, weight: .semibold)
        let metaFont = usesFullUI ? TVFullUIType.cardMeta : Font.system(size: 15)
        let monogramSize: CGFloat = usesFullUI ? 23 : 18
        let avatarSize = usesFullUI ? TVFullUILayout.roomAvatarSize : 44
        let info = HStack(spacing: usesFullUI ? TVFullUILayout.roomAvatarSpacing : 12) {
            // 主播头像
            Group {
                if PlaylistPlatformIdentity.isPlaylist(currentLiveModel.liveType) {
                    ZStack {
                        Circle().fill(.quaternary)
                        if let avatarURL = URL(string: currentLiveModel.userHeadImg), !currentLiveModel.userHeadImg.isEmpty {
                            cardImage(avatarURL, size: CGSize(width: 30, height: 30))
                                .placeholder { playlistMonogram(currentLiveModel, size: monogramSize) }
                                .resizable()
                                .scaledToFit()
                                .padding(7)
                        } else {
                            playlistMonogram(currentLiveModel, size: monogramSize)
                        }
                    }
                } else if !currentLiveModel.userHeadImg.isEmpty,
                   let avatarURL = URL(string: currentLiveModel.userHeadImg) {
                    cardImage(avatarURL, size: CGSize(width: avatarSize, height: avatarSize))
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
                if usesFullUI {
                    Circle().strokeBorder(.white.opacity(isFocused ? 0.8 : 0), lineWidth: 1 / max(1, displayScale))
                } else {
                    Circle().stroke(Color.white.opacity(isFocused ? 0.3 : 0), lineWidth: 2)
                }
            }

            VStack(alignment: .leading, spacing: usesFullUI ? TVFullUILayout.roomTitleSpacing : 4) {
                // 播放列表频道：频道名为主标题，分组为副标题。
                let isPlaylist = PlaylistPlatformIdentity.isPlaylist(currentLiveModel.liveType)
                Text(isPlaylist ? currentLiveModel.roomTitle.orDash : currentLiveModel.userName.orDash)
                    .font(titleFont)
                    .opacity(usesFullUI && !isFocused ? 0.88 : 1)
                    .lineLimit(1)
                Group {
                    if isPlaylist {
                        Text(currentLiveModel.userName.orDash)
                    } else if titleTranslationEnabled {
                        TranslatedRoomTitle(currentLiveModel.roomTitle.orDash)
                    } else {
                        Text(currentLiveModel.roomTitle.orDash)
                    }
                }
                .font(usesFullUI && historySelection != nil ? metaFont.monospacedDigit() : metaFont)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: usesFullUI ? 0 : nil)
        }
        if usesFullUI {
            info
                .offset(y: isFocused && !reduceMotion ? TVFullUILayout.roomFocusOffset : 0)
                .padding(.bottom, TVFullUILayout.roomFocusOffset)
                .animation(TVFullUIMotion.focusLift(reduceMotion: reduceMotion), value: isFocused)
        } else {
            info
                .padding(.top, isFocused ? 16 : 8)
                .scaleEffect(isFocused ? 1.05 : 1.0, anchor: .leading)
                .animation(.spring(response: 0.35, dampingFraction: 0.7), value: isFocused)
        }
    }

    // MARK: - 播放列表台标

    /// 播放列表（IPTV）频道没有直播截图：台标按比例完整显示在中性底色上，无台标时显示首字。
    private func playlistLogoCover(_ model: LiveModel) -> some View {
        ZStack {
            Rectangle()
                .fill(.quaternary)
            if let url = URL(string: model.roomCover), !model.roomCover.isEmpty {
                let inset = coverSize.height * 0.18
                cardImage(url, size: CGSize(width: coverSize.width - 2 * inset, height: coverSize.height - 2 * inset))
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
                    .font(TVFullUIType.badge)
                    .frame(width: 40, height: 40)
                    .background(.black.opacity(0.58), in: Circle())
                    .accessibilityLabel("已置顶")
            }
            if showsPlatformBadge, isMixedPlatformList, room.liveType != .placeholder {
                Text(LiveParseTools.getLivePlatformName(room.liveType))
                    .font(TVFullUIType.cardMeta)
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

    /// 观看人数标签
    @ViewBuilder
    private func watchedCountBadge(count: String) -> some View {
        if usesFullUI {
            HStack(spacing: 6) {
                Image(systemName: "eye.fill")
                    .font(.system(size: 16))
                Text(count.formatWatchedCount())
                    .font(TVFullUIType.cardMeta.monospacedDigit())
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(
                LinearGradient(colors: [.black.opacity(0.54), .black.opacity(0.72)], startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
        } else {
            HStack(spacing: 4) {
                Image(systemName: "eye.fill")
                    .font(.system(size: 12))
                Text(count.formatWatchedCount())
                    .font(.system(size: 14, weight: .medium))
            }
            .foregroundColor(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.black.opacity(0.5)))
        }
    }

    /// Alert 按钮
    private var alertButtons: some View {
        Group {
            Button("取消收藏", role: .destructive) {
                guard let room = liveViewModel.currentRoom else { return }
                Task {
                    do {
                        try await appViewModel.favoriteViewModel.removeFavoriteRoom(room: room)
                        presentToast(true, title: "取消收藏成功")
                        TopShelfManager.notifyContentChanged()
                    } catch {
                        presentToast(false, title: FavoriteService.formatErrorCode(error: error))
                    }
                }
            }
            Button("再想想", role: .cancel) {
                liveViewModel.showAlert = false
            }
        }
    }

    /// 上下文菜单内容
    @ViewBuilder
    private func contextMenuContent(for room: LiveModel) -> some View {
        if historySelection != nil {
            originalLinkQRCodeButton(for: historyOriginalRoom ?? room)
            if historyDeletion != nil {
                historyDeleteButton
            }
        } else {
            standardContextMenuContent(for: room)
        }
    }

    @ViewBuilder
    private func standardContextMenuContent(for room: LiveModel) -> some View {
        if usesFullUI {
            if showsPinAction {
                FavoritePinButton(favorites: appViewModel.favoriteViewModel, room: room)
            }
            CardFavoriteMenuButton(room: room, appViewModel: appViewModel, presentToast: presentToast) {
                originalLinkQRCodeButton(for: room)
            }
        } else if liveViewModel.currentRoomIsFavorited {
            Button {
                Task {
                    do {
                        try await appViewModel.favoriteViewModel.removeFavoriteRoom(room: liveViewModel.currentRoom!)
                        presentToast(true, title: "取消收藏成功")
                        liveViewModel.currentRoomIsFavorited = false
                        TopShelfManager.notifyContentChanged()
                    } catch {
                        presentToast(false, title: FavoriteService.formatErrorCode(error: error))
                    }
                }
            } label: {
                Label("取消收藏", systemImage: "heart.slash.fill")
            }
        } else {
            Button {
                Task {
                    do {
                        if let room = liveViewModel.currentRoom,
                           !(usesFullUI && TVVodRoute.matches(room: room, appViewModel: appViewModel)),
                           room.liveState?.isEmpty != false {
                            liveViewModel.currentRoom!.liveState = try await ApiManager.getCurrentRoomLiveState(
                                roomId: liveViewModel.currentRoom!.roomId,
                                userId: liveViewModel.currentRoom!.userId,
                                liveType: liveViewModel.currentRoom!.liveType
                            ).rawValue
                        }
                        try await appViewModel.favoriteViewModel.addFavorite(room: liveViewModel.currentRoom!)
                        presentToast(true, title: "收藏成功")
                        liveViewModel.currentRoomIsFavorited = true
                        TopShelfManager.notifyContentChanged()
                    } catch {
                        presentToast(false, title: FavoriteService.formatErrorCode(error: error))
                    }
                }
            } label: {
                Label("收藏", systemImage: "heart.fill")
            }
        }

        if liveViewModel.roomListType == .history || (usesFullUI && historyDeletion != nil) {
            historyDeleteButton
        }
    }

    @ViewBuilder
    private func originalLinkQRCodeButton(for room: LiveModel) -> some View {
        if usesFullUI, room.liveType != .placeholder {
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
            if usesFullUI {
                Label("删除此记录", kubaiMenuIcon: .trash, displayScale: displayScale)
            } else {
                Label("删除", systemImage: "trash")
            }
        }
        .accessibilityIdentifier("history.delete")
    }

    /// 播放器全屏内容
    @ViewBuilder
    private var playerFullScreenContent: some View {
        if usesFullUI, let room = liveViewModel.vodRoom {
            TVVodContainerView(room: room, settings: appViewModel.generalSettingsViewModel) {
                isLive = false
            }
            .id(room.id)
        } else if let room = liveViewModel.shortDramaRoom {
            TVShortDramaPlayerView(room: room) {
                isLive = false
            }
            .id(room.id)
        } else if liveViewModel.roomInfoViewModel != nil {
            DetailPlayerView { isLive, hint in
                self.isLive = isLive
            }
            .environment(liveViewModel.roomInfoViewModel!)
            .environment(appViewModel)
            .edgesIgnoringSafeArea(.all)
            .frame(width: usesFullUI ? nil : 1920, height: usesFullUI ? nil : 1080)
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
        if let externalFocusState {
            externalFocusState.wrappedValue = focusValue
        } else {
            internalFocusState = focusValue
        }
    }

    private var boundFavoriteRoom: LiveModel? {
        usesFullUI && liveViewModel.roomListType == .favorite ? currentLiveModel : nil
    }

    private func selectBoundFavorite(_ room: LiveModel) {
        let favorites = appViewModel.favoriteViewModel
        guard usesFullUI && showsPinAction else {
            liveViewModel.currentRoom = room
            liveViewModel.selectedRoomListIndex = favorites.indexOfFavorite(room, in: liveViewModel.roomList) ?? index
            return
        }
        let rooms = favorites.roomList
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
            if index >= liveViewModel.roomList.count - 4 {
                liveViewModel.searchRequest.loadMore()
            }
        } else if liveViewModel.roomListType == .live, liveViewModel.usesCategoryRoomCache,
                  index >= liveViewModel.roomList.count - 4 {
            liveViewModel.loadMoreDisplayedRooms()
        }
    }

    private func enterDetailRoom(_ room: LiveModel) {
        if usesFullUI {
            guard !isCheckingPlayback, !isLive, qrCodeSheetRoom == nil else { return }
        }
        if usesFullUI, let homeSelection {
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
        if (usesFullUI && TVVodRoute.matches(room: room, appViewModel: appViewModel))
            || TVShortDramaRoute.matches(room: room, appViewModel: appViewModel) {
            proceedToPlayer()
            return
        }

        if PlatformHostBehavior.isPlayableRoom(room, includesOnDemand: usesFullUI) {
            proceedToPlayer()
            return
        }
        if liveViewModel.roomListType == .live,
           !usesFullUI || !PlatformCapability.supports(.liveState, for: room.liveType) {
            proceedToPlayer()
            return
        }

        let category = liveViewModel.displayedCategoryModel
        let tab = appViewModel.selection
        let playbackTask = Task { @MainActor in
            guard !Task.isCancelled else { return }
            defer {
                // 取消时已同步释放卡片，旧请求结束不能清掉下一次点击的任务。
                if usesFullUI, !Task.isCancelled { playbackCheckTask = nil }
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
                } else if usesFullUI {
                    if showsPinAction {
                        liveViewModel.roomList = appViewModel.favoriteViewModel.roomList
                        liveViewModel.selectedRoomListIndex = target.index
                    }
                    liveViewModel.roomList[target.index] = updatedRoom
                } else if let roomIndex = liveViewModel.roomList.firstIndex(where: { $0.id == room.id }) {
                    liveViewModel.roomList[roomIndex] = updatedRoom
                }
                liveViewModel.currentRoom = updatedRoom
                if PlatformHostBehavior.isPlayableRoom(updatedRoom, includesOnDemand: usesFullUI) {
                    proceedToPlayer()
                } else if usesFullUI && state != .close {
                    presentToast(false, title: "该房间暂不可播放")
                } else {
                    presentToast(false, title: "主播已经下播")
                }
            } catch {
                guard currentPlaybackTarget(room, category: category, tab: tab) != nil else { return }
                presentToast(false, title: "状态获取失败,请稍后再试")
            }
        }
        if usesFullUI { playbackCheckTask = playbackTask }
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
        guard usesFullUI else { return (index, room) }
        guard coverIsFocused, appViewModel.selection == tab, !liveViewModel.isSidebarExpanded,
              liveViewModel.displayedCategoryModel === category,
              liveViewModel.currentRoom?.userId == room.userId else { return nil }
        let rooms = showsPinAction ? appViewModel.favoriteViewModel.roomList : liveViewModel.roomList
        let targetIndex: Int? = showsPinAction
            ? appViewModel.favoriteViewModel.indexOfFavorite(room, in: rooms, preferredIndex: index)
            : liveViewModel.selectedRoomListIndex
        guard let targetIndex, showsPinAction || targetIndex == index, rooms.indices.contains(targetIndex),
              rooms[targetIndex] == room, rooms[targetIndex].userId == room.userId else { return nil }
        return (targetIndex, rooms[targetIndex])
    }

    private func proceedToPlayer() {
        guard let currentRoom = liveViewModel.currentRoom else { return }
        if !(usesFullUI && TVVodRoute.matches(room: currentRoom, appViewModel: appViewModel)),
           !TVShortDramaRoute.matches(room: currentRoom, appViewModel: appViewModel) {
            if usesFullUI {
                appViewModel.historyViewModel.addHistory(room: currentRoom)
            } else if !appViewModel.historyViewModel.watchList.contains(where: { currentRoom.roomId == $0.roomId }) {
                // ShellUI 保持原有写入行为，持久化修复仅作用于 FullUI。
                appViewModel.historyViewModel.watchList.insert(currentRoom, at: 0)
            }
        }
        let enterFromLive = liveViewModel.roomListType == .live
        liveViewModel.createCurrentRoomViewModel(enterFromLive: enterFromLive, usesFullUI: usesFullUI)
        if usesFullUI {
            onCoverPresentationChange?(true)
            isLive = true
        } else if historyDeletion != nil {
            isLive = true
        } else {
            DispatchQueue.main.async {
                isLive = true
            }
        }
    }

//    func formatLiveStateColor() -> Color {
//        let currentLiveModel = self.currentLiveModel == nil ? liveViewModel.roomList[index] : self.currentLiveModel!
//        if LiveState(rawValue: currentLiveModel.liveState ?? "3") == .live || LiveState(rawValue:currentLiveModel.liveState ?? "3") == .video {
//            return Color.green
//        }else {
//            return Color.gray
//        }
//    }
//
//    func refreshStateIfStateIsUnknow() async throws {
//        guard index < liveViewModel.roomList.count else { return }
//
//        let currentLiveModel: LiveModel
//        if let existingModel = self.currentLiveModel {
//            currentLiveModel = existingModel
//        } else {
//            currentLiveModel = liveViewModel.roomList[index]
//        }
//
//        if currentLiveModel.liveState == "" {
//            let newState = try await ApiManager.getCurrentRoomLiveState(roomId: currentLiveModel.roomId, userId: currentLiveModel.userId, liveType: currentLiveModel.liveType)
//            await MainActor.run {
//                self.currentLiveModel?.liveState = newState.rawValue
//            }
//        }
//    }
}

/// 按钮标签收到原生焦点变化，按钮外的主播信息只更新本张卡片。
private struct CardCoverFocusObserver: ViewModifier {
    @Environment(\.isFocused) private var isFocused
    let enabled: Bool
    let onChange: @MainActor (Bool) -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.onChange(of: isFocused, initial: true) { _, focused in
                onChange(focused)
            }
        } else {
            content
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
                        if !TVVodRoute.matches(room: room, appViewModel: appViewModel),
                           room.liveState?.isEmpty != false {
                            favorite.liveState = try await ApiManager.getCurrentRoomLiveState(
                                roomId: room.roomId, userId: room.userId, liveType: room.liveType
                            ).rawValue
                        }
                        try await favorites.addFavorite(room: favorite)
                    }
                    presentToast(true, isFavorite ? "取消收藏成功" : "收藏成功")
                    if appViewModel.pluginAvailability.hasAvailablePlugins {
                        TopShelfManager.publish(favorites: favorites.roomList)
                    }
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
