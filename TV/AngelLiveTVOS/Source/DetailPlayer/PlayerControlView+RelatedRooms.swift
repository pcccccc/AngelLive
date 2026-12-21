import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

struct TVRelatedRoomSection: Identifiable {
    let id: Int
    let title: LocalizedStringKey
    let rooms: [LiveModel]
}

extension PlayerControlView {
    var fullUIRelatedRoomsDrawer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: TVFullUIPlayerControlMetrics.spacing) {
                ForEach(relatedSections) { section in
                    relatedRoomTab(section)
                }
            }
            .padding(.horizontal, TVFullUILayout.horizontalSafeArea)
            .focusSection()
            .onChange(of: topState) { _, focus in
                if case .section(let index) = focus { selectIndex = index }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: TVFullUILayout.gridCardSpacing) {
                    relatedRoomCards
                }
                // 渐隐遮罩内给系统卡片的聚焦放大留出上沿空间。
                .padding(.top, 24)
            }
            .id(selectIndex)
            .contentMargins(.horizontal, TVFullUILayout.horizontalSafeArea, for: .scrollContent)
            .fixedSize(horizontal: false, vertical: true)
            .scrollClipDisabled()
            .mask {
                HStack(spacing: 0) {
                    Color.white
                    LinearGradient(colors: [.white, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 48)
                }
            }
            .focusSection()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, TVFullUILayout.verticalSafeArea)
        .padding(.bottom, 64)
        .background {
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black.opacity(0.62), location: 0.16),
                .init(color: .black.opacity(0.82), location: 0.55),
                .init(color: .black.opacity(0.94), location: 1)
            ], startPoint: .top, endPoint: .bottom)
            .allowsHitTesting(false)
        }
        .environment(\.colorScheme, .dark)
        .defaultFocus($topState, .section(selectIndex))
    }

    private func relatedRoomTab(_ section: TVRelatedRoomSection) -> some View {
        let isFocused = topState == .section(section.id)
        let selected = selectIndex == section.id
        return Button {
            selectIndex = section.id
            topState = .list(0)
        } label: {
            Text(section.title)
                .font(TVFullUIType.panelSection)
                .lineLimit(1)
        }
        .buttonStyle(TVLivePlayerControlButtonStyle(isFocused: isFocused, shape: .capsule, isSelected: selected))
        .focusEffectDisabled()
        .animation(TVFullUIMotion.focusCrossfade(reduceMotion: reduceMotion), value: selected && !isFocused)
        .focused($topState, equals: .section(section.id))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onMoveCommand { direction in
            if direction == .down { topState = .list(0) }
        }
    }

    @ViewBuilder
    var relatedRoomCards: some View {
        if let section = relatedSections.first(where: { $0.id == selectIndex }) {
            ForEach(section.rooms.tvIndexedRooms, id: \.element.id) { index, room in
                TVRelatedRoomCard(room: room, index: index, section: section.id,
                                  changeRoom: changeRoom, drawerFocus: $topState)
            }
        }
    }

    func openRelatedRoomsDrawer(request: UUID) async {
        let current = roomInfoViewModel.currentRoom
        let sections = await availableRelatedSections()
        guard !Task.isCancelled, relatedRoomsRequest == request else { return }
        relatedRoomsRequest = nil
        guard current == roomInfoViewModel.currentRoom, !hasOpenPanel, scenePhase == .active else { return }
        guard let initial = sections.first(where: { $0.id == preferredTopSectionIndex() }) ?? sections.first else {
            roomInfoViewModel.showToast(false, title: "暂无关联房间")
            return
        }
        logNavigation("openRelatedRooms")
        if roomInfoViewModel.showControl {
            roomInfoViewModel.lastOptionState = resolvedVisibleControlFocus(from: state)
        }
        relatedSections = sections
        selectIndex = initial.id
        withAnimation(TVFullUIMotion.drawerPresent(reduceMotion: reduceMotion)) {
            roomInfoViewModel.showTop = true
        }
    }

    func closeRelatedRoomsDrawer() {
        topState = nil
        withAnimation(TVFullUIMotion.drawerDismiss(reduceMotion: reduceMotion)) {
            roomInfoViewModel.showTop = false
        }
    }

    private func availableRelatedSections() async -> [TVRelatedRoomSection] {
        #if DEBUG
        if roomInfoViewModel.isTVUIAuditFixture { return [] }
        #endif
        let current = roomInfoViewModel.currentRoom
        let history = appViewModel.historyViewModel.watchList
        let store = ShortDramaProgressStore.shared
        let classification = await store.historyClassificationAsync(for: history)
        guard !Task.isCancelled else { return [] }
        if !history.isEmpty { await store.loadHistoryAsync(classification: classification) }
        guard !Task.isCancelled else { return [] }
        let liveHistory = store.liveHistory(from: history, classification: classification)
        let favorites = await Self.favoriteCandidates(current: current, rooms: appViewModel.favoriteViewModel.roomList)
        let recent = RoomSwitchCandidates.rooms(
            for: .history, currentRoom: current, favorites: [], history: liveHistory, category: []
        )
        let category = RoomSwitchCandidates.rooms(
            for: .category, currentRoom: current, favorites: [], history: [],
            category: roomInfoViewModel.roomType == .live ? roomInfoViewModel.roomList : []
        )
        return [
            TVRelatedRoomSection(id: 0, title: "收藏", rooms: favorites),
            TVRelatedRoomSection(id: 1, title: "历史", rooms: recent),
            TVRelatedRoomSection(id: 2, title: "分区", rooms: category)
        ].filter { !$0.rooms.isEmpty }
    }

    // Favorites may need manifest resolution for on-demand rooms.
    @concurrent
    private nonisolated static func favoriteCandidates(current: LiveModel, rooms: [LiveModel]) async -> [LiveModel] {
        RoomSwitchCandidates.rooms(for: .favorite, currentRoom: current, favorites: rooms,
                                   history: [], category: [], includesOnDemand: true)
    }

    /// 顶部面板是否显示「收藏」Tab。本地优先(Core 模型):有本地收藏就显示,不依赖 iCloud 是否就绪。
    var showsFavoriteTopTab: Bool {
        !appViewModel.favoriteViewModel.roomList.isEmpty
    }

    func preferredTopSectionIndex() -> Int {
        if roomInfoViewModel.roomType == .live {
            return 2
        }
        // 收藏 Tab 渲染了才默认聚焦它,否则退到「历史」(section 1),避免聚焦未渲染的 Tab。
        return showsFavoriteTopTab ? 0 : 1
    }

    func changeList(_ index: Int) {
        selectIndex = index
        switch index {
        case 0:
            sectionList = appViewModel.favoriteViewModel.roomList.filter { $0.liveState == LiveState.live.rawValue }
        case 1:
            sectionList = appViewModel.historyViewModel.watchList
        case 2:
            sectionList = roomInfoViewModel.roomList
        default:
            sectionList = []
        }
    }

    // MARK: - Room selection and refresh

    @MainActor func changeRoom(_ liveModel: LiveModel) {
        #if DEBUG
        if roomInfoViewModel.isTVUIAuditFixture { closeRelatedRoomsDrawer(); return }
        #endif
        #if canImport(KSPlayer)
        if usesFullUI, TVVodRoute.matches(room: liveModel, appViewModel: appViewModel)
            || TVShortDramaRoute.matches(room: liveModel, appViewModel: appViewModel) {
            closeRelatedRoomsDrawer()
            onRouteOnDemandRoom(liveModel)
            return
        }
        #endif
        if liveModel.liveState == "" || liveModel.liveState == LiveState.unknow.rawValue
            || (usesFullUI && liveModel.liveState.flatMap(LiveState.init(rawValue:)) == nil) {
            roomInfoViewModel.showToast(false, title: "请等待房间状态同步")
        }else if liveModel.liveState == LiveState.close.rawValue {
            roomInfoViewModel.showToast(false, title: "主播已经下播")
        }else {
            if usesFullUI { closeRelatedRoomsDrawer() }
            roomInfoViewModel.reloadRoom(liveModel: liveModel)
            if usesFullUI {
                // 与 iOS / macOS 一致：换台后把新房间记为最近观看。
                appViewModel.historyViewModel.addHistory(room: liveModel)
            }
        }
    }

    func refreshAction() {
        guard ensureControlVisible() else { return }
        roomInfoViewModel.refreshPlayback()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: {
            if playerCoordinator.playerLayer?.player.isPlaying ?? false == false {
                playerCoordinator.playerLayer?.play()
                DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: {
                    roomInfoViewModel.showControlView = false
                })
            }
        })
    }

    // MARK: - Favorites

    func toggleFullUIFavorite() {
        guard !roomInfoViewModel.currentRoomLikeLoading else { return }
        #if DEBUG
        if roomInfoViewModel.isTVUIAuditFixture {
            roomInfoViewModel.currentRoomIsLiked.toggle()
            roomInfoViewModel.showToast(true, title: roomInfoViewModel.currentRoomIsLiked ? "收藏成功" : "取消收藏成功")
            return
        }
        #endif
        let requestedRoom = roomInfoViewModel.currentRoom
        roomInfoViewModel.currentRoomLikeLoading = true
        let isAdding = !appViewModel.favoriteViewModel.isFavorited(room: requestedRoom)
        Task { @MainActor in
            // 换台后仍完成原房间的收藏操作，但不给新房间写入状态或提示。
            @MainActor func isCurrentRoom() -> Bool { roomInfoViewModel.currentRoom == requestedRoom }
            defer {
                if isCurrentRoom() { roomInfoViewModel.currentRoomLikeLoading = false }
            }
            do {
                var room = requestedRoom
                if isAdding {
                    room.liveState = try await ApiManager.getCurrentRoomLiveState(
                        roomId: room.roomId, userId: room.userId, liveType: room.liveType
                    ).rawValue
                    if isCurrentRoom() { roomInfoViewModel.currentRoom.liveState = room.liveState }
                    try await appViewModel.favoriteViewModel.addFavorite(room: room)
                } else {
                    try await appViewModel.favoriteViewModel.removeFavoriteRoom(room: room)
                }
                TopShelfManager.publish(favorites: appViewModel.favoriteViewModel.roomList)
                guard isCurrentRoom() else { return }
                roomInfoViewModel.currentRoomIsLiked = isAdding
                roomInfoViewModel.showToast(true, title: isAdding ? "收藏成功" : "取消收藏成功")
            } catch {
                guard isCurrentRoom() else { return }
                let detail = FavoriteService.formatErrorCode(error: error)
                roomInfoViewModel.showToast(false, title: isAdding ? "收藏失败：\(detail)" : "取消收藏失败：\(detail)")
            }
        }
    }

    func favoriteAction() {
        #if DEBUG
        if roomInfoViewModel.isTVUIAuditFixture { roomInfoViewModel.currentRoomIsLiked.toggle(); return }
        #endif
        roomInfoViewModel.currentRoomLikeLoading = true
        let isAdding = appViewModel.favoriteViewModel.roomList.contains(where: { roomInfoViewModel.currentRoom == $0 }) == false
        Task { @MainActor in
            defer { roomInfoViewModel.currentRoomLikeLoading = false }
            do {
                if isAdding {
                    roomInfoViewModel.currentRoom.liveState = try await ApiManager.getCurrentRoomLiveState(
                        roomId: roomInfoViewModel.currentRoom.roomId,
                        userId: roomInfoViewModel.currentRoom.userId,
                        liveType: roomInfoViewModel.currentRoom.liveType
                    ).rawValue
                    try await appViewModel.favoriteViewModel.addFavorite(room: roomInfoViewModel.currentRoom)
                    roomInfoViewModel.currentRoomIsLiked = true
                    roomInfoViewModel.showToast(true, title: "收藏成功")
                } else {
                    try await appViewModel.favoriteViewModel.removeFavoriteRoom(room: roomInfoViewModel.currentRoom)
                    roomInfoViewModel.currentRoomIsLiked = false
                    roomInfoViewModel.showToast(true, title: "取消收藏成功")
                }
                TopShelfManager.notifyContentChanged()
            } catch {
                let detail = FavoriteService.formatErrorCode(error: error)
                roomInfoViewModel.showToast(false, title: isAdding ? "收藏失败：\(detail)" : "取消收藏失败：\(detail)")
            }
        }
    }

    func favoriteBtnAction() {
        guard ensureControlVisible() else { return }
        favoriteAction()
    }
}
