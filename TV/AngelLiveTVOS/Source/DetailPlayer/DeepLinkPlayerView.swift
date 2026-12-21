//
//  DeepLinkPlayerView.swift
//  AngelLiveTVOS
//
//  Created for Top Shelf Deep Link handling
//

import SwiftUI
import SharedAssets
import AngelLiveCore
import AngelLiveDependencies

/// 处理从 Top Shelf Deep Link 进入的播放器视图
struct DeepLinkPlayerView: View {

    var appViewModel: AppState
    @State private var roomInfoViewModel: RoomInfoViewModel?
    @State private var shortDramaRoom: LiveModel?
    @State private var vodRoom: LiveModel?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if isLoading {
                loadingView
            } else if let error = errorMessage {
                errorView(message: error)
            } else if let room = vodRoom {
                TVVodContainerView(room: room, settings: appViewModel.generalSettingsViewModel,
                                   onExit: cleanupAndDismiss)
                    .id(room.id)
            } else if let room = shortDramaRoom {
                TVShortDramaPlayerView(room: room, onExit: cleanupAndDismiss)
                    .id(room.id)
            } else if let viewModel = roomInfoViewModel {
                DetailPlayerView { _, _ in
                    cleanupAndDismiss()
                }
                .environment(viewModel)
                .environment(appViewModel)
                .edgesIgnoringSafeArea(.all)
            }
        }
        .fullUIArcLoadingStyle()
        .task {
            await loadRoomInfo()
        }
        .tvFullUIBackCommand(enabled: isLoading || errorMessage != nil) { cleanupAndDismiss() }
    }

    private var loadingView: some View {
        VStack(spacing: 16) {
            ProgressView()
                .fullUIArcLoadingStyle(size: 64, lineWidth: 2.5)
                .tint(.white)
            Text("正在获取直播信息...")
                .font(.headline)
                .foregroundColor(.white)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }

    private func errorView(message: String) -> some View {
        VStack(spacing: 20) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 60))
                .foregroundColor(.yellow)

            Text("无法播放")
                .font(.title)
                .foregroundColor(.white)

            Text(message)
                .font(.body)
                .foregroundColor(.gray)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)

            Button("返回") {
                cleanupAndDismiss()
            }
            .padding(.top, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }

    @MainActor
    private func loadRoomInfo() async {
        guard let room = appViewModel.pendingDeepLinkRoom else {
            errorMessage = "无效的直播间信息"
            isLoading = false
            return
        }

        if TVVodRoute.matches(room: room, appViewModel: appViewModel) {
            vodRoom = room
            isLoading = false
            return
        }

        if TVShortDramaRoute.matches(room: room, appViewModel: appViewModel) {
            shortDramaRoom = room
            isLoading = false
            return
        }

        do {
            // 获取最新的直播间信息
            let latestInfo = try await ApiManager.fetchLastestLiveInfo(liveModel: room)
            guard !Task.isCancelled else { return }

            // 检查是否正在直播
            guard latestInfo.liveState == LiveState.live.rawValue else {
                errorMessage = "当前内容暂时无法播放"
                isLoading = false
                return
            }

            appViewModel.historyViewModel.addHistory(room: latestInfo)

            // 创建 RoomInfoViewModel
            roomInfoViewModel = RoomInfoViewModel(
                currentRoom: latestInfo,
                appViewModel: appViewModel,
                enterFromLive: false,
                roomType: .favorite
            )

            isLoading = false

        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.liveParseMessage
            isLoading = false
        }
    }

    private func cleanupAndDismiss() {
        roomInfoViewModel?.disConnectSocket()
        appViewModel.pendingDeepLinkRoom = nil
        appViewModel.showDeepLinkPlayer = false
        dismiss()
    }
}
