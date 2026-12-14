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
    let index: Int
    var externalFocusState: FocusState<FocusableField?>.Binding?
    var onMoveCommand: ((MoveCommandDirection) -> Void)? = nil
    var currentLiveModel: LiveModel? = nil
    var parentHandlesRoomFocus = false
    var onToast: (@MainActor (Bool, String) -> Void)? = nil
    // LiveModel 的相等判断只比较房间身份。收藏数据版本作为独立输入，
    // 让同一房间的新封面、标题等内容触发视图更新，不重建卡片或焦点状态。
    var contentRevision: Int = 0
    var cardWidth: CGFloat = 370
    var coverHeight: CGFloat = 210
    /// FullUI history owns selection and deletion by stable record identity.
    var historySelection: (() -> Void)? = nil
    var historyDeletion: (() -> Void)? = nil
    var historyFocusID: String? = nil
    /// 短剧卡片的显示模型用标题和进度替代了原房间信息。
    var historyOriginalRoom: LiveModel? = nil
    @State private var isLive: Bool = false
    @State private var qrCodeSheetRoom: LiveModel?
    @State private var historyPlaybackTask: Task<Void, Never>?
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
            let card = VStack(alignment: .leading, spacing: 12) {
                // 封面区域
                coverSection(currentLiveModel: room)

                // 主播信息区域
                streamerInfoSection(currentLiveModel: room)
            }
            if usesFullUI {
                card.fullScreenCover(item: $qrCodeSheetRoom, onDismiss: restoreCardFocus) { selected in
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
        Button {
            enterDetailRoom(currentLiveModel)
        } label: {
            ZStack(alignment: .topLeading) {
                if PlaylistPlatformIdentity.isPlaylist(currentLiveModel.liveType) {
                    playlistLogoCover(currentLiveModel)
                } else {
                ZStack(alignment: .bottom) {
                    // 背景模糊层
                    coverBackground(URL(string: currentLiveModel.roomCover))

                    // 前景封面图
                    cardImage(URL(string: currentLiveModel.roomCover),
                              size: CGSize(width: cardWidth * 1.25, height: coverHeight * 1.25))
                        .onFailure { _ in
                            Logger.warning("Room cover image loading failed", category: .ui)
                        }
                        .placeholder {
                            placeholderImage
                        }
                        .resizable()
                        .scaledToFit()
                        .frame(width: cardWidth, height: coverHeight)

                    // 底部渐变遮罩
                    Rectangle()
                        .fill(cardGradient)
                        .frame(height: 50)

                    // 观看人数标签
                    if let watchedCount = currentLiveModel.liveWatchedCount {
                        HStack {
                            Spacer()
                            watchedCountBadge(count: watchedCount)
                        }
                        .padding(.trailing, 10)
                        .padding(.bottom, 8)
                    }
                }
                .frame(width: cardWidth, height: coverHeight)
                }

                // TODO: 平台图标和直播状态暂时隐藏，待重新设计后恢复
//                // 平台和直播状态标签（非直播列表页面显示）
//                if liveViewModel.roomListType != .live {
//                    platformAndStatusOverlay(currentLiveModel: currentLiveModel)
//                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .modifier(CardCoverFocusObserver(enabled: usesFullUI) { focused in
                coverIsFocused = focused
                if focused && !parentHandlesRoomFocus { handleRoomFocus(currentLiveModel) }
            })
        }
        .buttonStyle(.card)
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
        .fullScreenCover(isPresented: $isLive, onDismiss: restoreOnDemandCardFocus) {
            playerFullScreenContent
        }
        .onDisappear {
            guard historyDeletion != nil else { return }
            historyPlaybackTask?.cancel()
            historyPlaybackTask = nil
        }
    }

    private func cardImage(_ url: URL?, size: CGSize) -> KFImage {
        guard usesFullUI else { return KFImage(url) }
        return KFImage.tvListThumbnail(url: url, size: size, displayScale: displayScale)
    }

    @ViewBuilder
    private func coverBackground(_ url: URL?) -> some View {
        let background = (usesFullUI
            ? KFImage.tvListThumbnail(url: url, size: CGSize(width: 96, height: 54), displayScale: 1, blurRadius: 10)
            : KFImage(url))
            .placeholder { placeholderImage }
            .resizable()
            .scaledToFill()
            .frame(width: cardWidth, height: coverHeight)
        if usesFullUI {
            background.clipped()
        } else {
            background.blur(radius: 15).clipped()
        }
    }

    // MARK: - 主播信息区域
    @ViewBuilder
    private func streamerInfoSection(currentLiveModel: LiveModel) -> some View {
        HStack(spacing: 12) {
            // 主播头像
            Group {
                if PlaylistPlatformIdentity.isPlaylist(currentLiveModel.liveType) {
                    ZStack {
                        Circle().fill(.quaternary)
                        if let avatarURL = URL(string: currentLiveModel.userHeadImg), !currentLiveModel.userHeadImg.isEmpty {
                            cardImage(avatarURL, size: CGSize(width: 30, height: 30))
                                .placeholder { playlistMonogram(currentLiveModel, size: 18) }
                                .resizable()
                                .scaledToFit()
                                .padding(7)
                        } else {
                            playlistMonogram(currentLiveModel, size: 18)
                        }
                    }
                } else if !currentLiveModel.userHeadImg.isEmpty,
                   let avatarURL = URL(string: currentLiveModel.userHeadImg) {
                    cardImage(avatarURL, size: CGSize(width: 44, height: 44))
                        .placeholder { avatarFallback }
                        .resizable()
                        .scaledToFill()
                } else {
                    avatarFallback
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(Circle())
            .overlay(
                Circle()
                    .stroke(Color.white.opacity(isFocused ? 0.3 : 0), lineWidth: 2)
            )

            VStack(alignment: .leading, spacing: 4) {
                // 播放列表频道：频道名为主标题，分组为副标题。
                if PlaylistPlatformIdentity.isPlaylist(currentLiveModel.liveType) {
                    Text(currentLiveModel.roomTitle.orDash)
                        .font(.system(size: 20, weight: .semibold))
                        .lineLimit(1)
                    Text(currentLiveModel.userName.orDash)
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                Text(currentLiveModel.userName.orDash)
                    .font(.system(size: 20, weight: .semibold))
                    .lineLimit(1)
                Group {
                    if titleTranslationEnabled {
                        TranslatedRoomTitle(currentLiveModel.roomTitle.orDash)
                    } else {
                        Text(currentLiveModel.roomTitle.orDash)
                    }
                }
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            }
            Spacer()
        }
        .padding(.top, isFocused ? 16 : 8)
        .scaleEffect(isFocused ? 1.05 : 1.0, anchor: .leading)
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: isFocused)
    }

    // MARK: - 播放列表台标

    /// 播放列表（IPTV）频道没有直播截图：台标按比例完整显示在中性底色上，无台标时显示首字。
    private func playlistLogoCover(_ model: LiveModel) -> some View {
        ZStack {
            Rectangle()
                .fill(.quaternary)
            if let url = URL(string: model.roomCover), !model.roomCover.isEmpty {
                let inset = coverHeight * 0.18
                cardImage(url, size: CGSize(width: cardWidth - 2 * inset, height: coverHeight - 2 * inset))
                    .placeholder { playlistMonogram(model, size: coverHeight * 0.4) }
                    .resizable()
                    .scaledToFit()
                    .padding(inset)
            } else {
                playlistMonogram(model, size: coverHeight * 0.4)
            }
        }
        .frame(width: cardWidth, height: coverHeight)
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
            .frame(width: cardWidth, height: coverHeight)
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

    /// 观看人数标签
    private func watchedCountBadge(count: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "eye.fill")
                .font(.system(size: 12))
            Text(count.formatWatchedCount())
                .font(.system(size: 14, weight: .medium))
        }
        .foregroundColor(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(Color.black.opacity(0.5))
        )
    }

    // TODO: 平台图标和直播状态暂时隐藏，待重新设计后恢复
//    /// 平台和直播状态覆盖层
//    @ViewBuilder
//    private func platformAndStatusOverlay(currentLiveModel: LiveModel) -> some View {
//        HStack {
//            // 平台图标
//            Image(uiImage: TVPlatformIconProvider.tabImage(for: currentLiveModel.liveType) ?? UIImage())
//                .resizable()
//                .frame(width: 36, height: 36)
//                .clipShape(RoundedRectangle(cornerRadius: 6))
//                .shadow(color: .black.opacity(0.3), radius: 4, x: 0, y: 2)
//                .padding(.top, 8)
//                .padding(.leading, 8)
//
//            Spacer()
//
//            // 直播状态标签
//            liveStatusBadge(currentLiveModel: currentLiveModel)
//                .padding(.top, 8)
//                .padding(.trailing, 8)
//        }
//        .task {
//            do {
//                try await refreshStateIfStateIsUnknow()
//            } catch {
//                // 静默处理错误
//            }
//        }
//    }
//
//    /// 直播状态标签
//    private func liveStatusBadge(currentLiveModel: LiveModel) -> some View {
//        HStack(spacing: 5) {
//            Circle()
//                .fill(formatLiveStateColor())
//                .frame(width: 8, height: 8)
//            Text(currentLiveModel.liveStateFormat())
//                .font(.system(size: 14, weight: .medium))
//                .foregroundColor(.white)
//        }
//        .padding(.horizontal, 10)
//        .padding(.vertical, 6)
//        .background(
//            Capsule()
//                .fill(Color.black.opacity(0.6))
//        )
//    }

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
                Label("删除", kubaiMenuIcon: .trash, displayScale: displayScale)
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
        liveViewModel.currentRoom = room
        liveViewModel.selectedRoomListIndex = appViewModel.favoriteViewModel.indexOfFavorite(
            room, in: liveViewModel.roomList
        ) ?? index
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
        if let historySelection {
            historySelection()
            return
        }
        if historyDeletion != nil {
            historyPlaybackTask?.cancel()
            historyPlaybackTask = nil
        }
        if let room = boundFavoriteRoom {
            selectBoundFavorite(room)
        } else {
            liveViewModel.currentRoom = room
            liveViewModel.selectedRoomListIndex = index
        }

        if let room = liveViewModel.currentRoom,
           (usesFullUI && TVVodRoute.matches(room: room, appViewModel: appViewModel))
            || TVShortDramaRoute.matches(room: room, appViewModel: appViewModel) {
            proceedToPlayer()
            return
        }

        let isPlayableRoom = liveViewModel.currentRoom.map {
            PlatformHostBehavior.isPlayableRoom($0, includesOnDemand: usesFullUI)
        } ?? false

        if isPlayableRoom || liveViewModel.roomListType == .live {
            proceedToPlayer()
            return
        }

        // 搜索/收藏/历史等列表的 liveState 可能为空或过期,先拉一次实时状态再判定
        guard let room = liveViewModel.currentRoom else { return }
        let playbackTask = Task {
            do {
                let state = try await ApiManager.getCurrentRoomLiveState(
                    roomId: room.roomId,
                    userId: room.userId,
                    liveType: room.liveType
                )
                await MainActor.run {
                    guard !Task.isCancelled, liveViewModel.currentRoom?.id == room.id else { return }
                    var updatedRoom = room
                    updatedRoom.liveState = state.rawValue
                    if liveViewModel.roomListType == .search {
                        liveViewModel.searchRequest.updateRoomLiveState(id: room.id, state: state.rawValue)
                    } else if let roomIndex = liveViewModel.roomList.firstIndex(where: { $0.id == room.id }) {
                        liveViewModel.roomList[roomIndex] = updatedRoom
                    }
                    liveViewModel.currentRoom = updatedRoom
                    if PlatformHostBehavior.isPlayableRoom(updatedRoom, includesOnDemand: usesFullUI) {
                        proceedToPlayer()
                    } else {
                        presentToast(false, title: "主播已经下播")
                    }
                }
            } catch {
                await MainActor.run {
                    guard !Task.isCancelled, liveViewModel.currentRoom?.id == room.id else { return }
                    presentToast(false, title: "状态获取失败,请稍后再试")
                }
            }
        }
        if historyDeletion != nil { historyPlaybackTask = playbackTask }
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
        if historyDeletion != nil {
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
    func indexOfFavorite(_ room: LiveModel, in rooms: [LiveModel]) -> Int? {
        let key = favoriteKey(for: room)
        return rooms.firstIndex { $0.liveType == room.liveType && favoriteKey(for: $0) == key }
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
        let isFavorite = favorites.indexOfFavorite(room, in: favorites.roomList) != nil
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
                    TopShelfManager.notifyContentChanged()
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
