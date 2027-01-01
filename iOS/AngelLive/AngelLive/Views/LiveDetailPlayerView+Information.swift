import SwiftUI
import SharedAssets
import AngelLiveCore
import AngelLiveDependencies
import Combine

extension LiveDetailPlayerView {
    func resolveEntryVideoSize(_ size: CGSize) {
        guard loadingPhase == .waitingForSize, supportsEntryLoading else { return }
        if portraitPlayback.hasFailed {
            expandEntryDetails()
        } else if size.width < size.height {
            verticalModeBinding.wrappedValue = true
            loadingPhase = .resolvedLayout
        } else {
            expandEntryDetails(aspectRatio: size.width / size.height)
        }
    }

    func expandEntryDetails(aspectRatio: CGFloat = 16.0 / 9.0) {
        guard loadingPhase == .waitingForSize, supportsEntryLoading else { return }
        let animation: Animation? = accessibilityReduceMotion ? nil : Animation.spring(
            response: PortraitPlayerSpring.response, dampingFraction: PortraitPlayerSpring.dampingRatio
        ).logicallyComplete(after: 0.4)
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            loadingPhase = .expandingDetails(aspectRatio: aspectRatio)
        } completion: {
            guard loadingPhase.expandingAspectRatio != nil else { return }
            loadingPhase = portraitPlayback.hasFailed ? .finished : .resolvedLayout
        }
    }

    // MARK: - 播放器下方信息区

    private var clearChatAction: (() -> Void)? {
        guard viewModel.supportsDanmu else { return nil }
        return { clearChat() }
    }

    func configureGuide() {
        editingGuide = PlaylistInstanceStore.shared.instance(for: viewModel.currentRoom.liveType)
    }

    @ViewBuilder func informationArea(chatBottomInset: CGFloat = 0, sidebar: Bool = false) -> some View {
        if let channel = viewModel.currentRoom.playlistChannel {
            PlaylistGuidePanel(model: .init(channel: channel), chat: viewModel.supportsDanmu,
                               sidebar: sidebar, configure: configureGuide) {
                existingInformation(chatBottomInset: chatBottomInset)
                    .background(Color.black)
            }
            .id(channel)
            .environment(\.colorScheme, guideScheme)
        } else {
            existingInformation(chatBottomInset: chatBottomInset)
        }
    }

    private func existingInformation(chatBottomInset: CGFloat) -> some View {
        VStack(spacing: 0) {
            StreamerInfoView()
                .modifier(RoomHeaderSheetVisibility())
                .padding(.bottom, 20)

            RoomActionDock(
                room: viewModel.currentRoom,
                onOpenSwitcher: viewModel.showsInlineRoomSwitcher ? nil : { sheetPresented = true },
                onClearChat: clearChatAction,
                onJumpToLatestChat: chatJumpBinding.wrappedValue ? { chatScrollBinding.wrappedValue = true } : nil
            )
            .modifier(RoomHeaderSheetVisibility())
            if viewModel.showsInlineRoomSwitcher {
                RoomSwitcherPanel(
                    content: roomSwitcherContent,
                    selectedSource: roomSourceSelection,
                    onSelect: { switchRoom($0, showsConfirmation: true) },
                    onDismiss: nil
                )
            } else {
                LiveRoomChatList(
                    viewModel: viewModel,
                    safeBottom: chatBottomInset,
                    showJumpToLatest: chatJumpBinding,
                    scrollToBottomRequest: chatScrollBinding
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id(viewModel.currentRoom.id)
            }
        }
        .environment(viewModel)
        .environment(\.colorScheme, .dark)
    }

    private func clearChat() {
        withAnimation {
            viewModel.danmuMessages.removeAll()
            chatJumpBinding.wrappedValue = false
        }
    }
}
