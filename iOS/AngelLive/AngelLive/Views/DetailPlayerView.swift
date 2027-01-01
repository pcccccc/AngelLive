//
//  DetailPlayerView.swift
//  AngelLive
//
//  Created by pangchong on 10/21/25.
//

import SwiftUI
import SharedAssets
import AngelLiveCore
import AngelLiveDependencies
import Combine

/// Routes explicitly declared episodic content to its own player surface.
struct DetailPlayerView: View {
    @Environment(\.roomPlayerPushed) private var isPushed
    @Environment(\.colorScheme) private var originalScheme
    @Environment(AppFavoriteModel.self) private var favoriteModel: AppFavoriteModel?
    @State private var routedOnDemandRoom: LiveModel?
    private let zoomTarget: RoomPlayerZoomTarget?
    let opensShortDramaHistory: Bool
    let viewModel: RoomInfoViewModel
    let category: RoomSwitcherCategory
    let entryRoomSource: RoomSwitchSource?

    private var presentsOverRoomList: Bool { !isPushed }

    init(
        viewModel: RoomInfoViewModel,
        category: RoomSwitcherCategory = .init(),
        entryRoomSource: RoomSwitchSource? = nil,
        opensShortDramaHistory: Bool = false,
        zoomTarget: RoomPlayerZoomTarget? = nil
    ) {
        self.opensShortDramaHistory = opensShortDramaHistory
        self.viewModel = viewModel
        self.category = category
        self.entryRoomSource = entryRoomSource
        self.zoomTarget = zoomTarget
        zoomTarget?.liveRoomID = { [weak viewModel] in viewModel?.currentRoom.id }
    }

    init(_ route: RoomPlayerRoute, entryRoomSource: RoomSwitchSource? = nil) {
        self.init(viewModel: RoomInfoViewModel(room: route.room), category: route.category,
                  entryRoomSource: entryRoomSource, opensShortDramaHistory: route.opensShortDramaHistory,
                  zoomTarget: route.zoomTarget)
    }

    var body: some View {
        let room = routedOnDemandRoom ?? viewModel.currentRoom
        let canRouteOnDemand = !room.isDirectStreamRoom
        Group {
            if canRouteOnDemand && !opensShortDramaHistory && VodRouting.usesDirectPlayer(room) {
                let player = VodDirectPlayerView(room: room)
                    .id(room.id)
                if presentsOverRoomList {
                    player.presentationBackground(.clear)
                } else {
                    player
                }
            } else if canRouteOnDemand && !opensShortDramaHistory && VodRouting.declaresVod(room) {
                let detail = VodWorkDetailView(room: room, presentsOverSource: presentsOverRoomList)
                    .id(room.id)
                    .interactiveDismissDisabled()
                if presentsOverRoomList {
                    detail.presentationBackground(.clear)
                } else {
                    detail
                }
            } else if canRouteOnDemand && (opensShortDramaHistory || ShortDramaRouting.isShortDrama(room)) {
                let player = ShortDramaPlayerView(room: room, presentsOverSource: presentsOverRoomList)
                    .id(room.id)
                    .transformPreference(LiveRoomFullscreenPreference.self) { $0 = nil }
                if presentsOverRoomList {
                    player.presentationBackground(.clear)
                } else {
                    player
                }
            } else {
                let player = LiveDetailPlayerView(
                    viewModel: viewModel,
                    category: category,
                    entryRoomSource: entryRoomSource,
                    presentsOverRoomList: presentsOverRoomList,
                    onRouteOnDemandRoom: { room in
                        zoomTarget?.onDemandRoomID = room.id
                        routedOnDemandRoom = room
                    }
                )
                .interactiveDismissDisabled()
                if presentsOverRoomList {
                    player.presentationBackground(.clear)
                } else {
                    player
                }
            }
        }
        .roomPlayerAppearance()
        .environment(\.playlistGuideScheme, originalScheme)
        .environment(\.usesPlayerSheets, true)
        .appWindowContext()
        .onDisappear {
            // 退出播放页（兼容 .zoom cover 与 .push）：平衡/自动档下永不全量刷，仅单房微刷刚退出房间。
            guard let favoriteModel else { return }
            let exitedRoom = routedOnDemandRoom ?? viewModel.currentRoom
            Task { @MainActor in
                await favoriteModel.refreshRoomAfterPlaybackExit(exitedRoom)
            }
        }
    }
}
