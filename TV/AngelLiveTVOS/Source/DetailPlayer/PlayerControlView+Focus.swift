import SwiftUI
import AngelLiveCore
#if DEBUG
import os
#endif

enum PlayControlFocusableField: Hashable {
    case playPause
    case refresh
    case favorite
    case playQuality
    case guide
    case danmu
    case settings
    case progress
    case reveal
}

enum PlayControlTopField: Hashable {
    case section(Int)
    case list(Int)
}

extension PlayerControlView {
    #if DEBUG
    private static let navigationLog = OSLog(
        subsystem: Bundle.main.bundleIdentifier ?? "AngelLiveTVOS",
        category: "PlayerNavigation"
    )
    #endif

    func logNavigation(_ event: String) {
        let message = "PlayerNavigation \(event) top=\(roomInfoViewModel.showTop) controls=\(roomInfoViewModel.showControl) focus=\(String(describing: state)) topFocus=\(String(describing: topState))"
        Logger.debug(message, category: .ui)
        #if DEBUG
        os_log("%{public}@", log: Self.navigationLog, type: .default, message)
        #endif
    }

    func revealControls() {
        guard !roomInfoViewModel.showControl else { return }
        roomInfoViewModel.lastOptionState = .playPause
        withAnimation(visibilityAnimation) { roomInfoViewModel.showControl = true }
    }

    func hideControls() {
        withAnimation(visibilityAnimation) { roomInfoViewModel.showControl = false }
    }

    // MARK: - Hidden controls

    var shouldShowHiddenControlAnchors: Bool {
        !roomInfoViewModel.showControl && !hasOpenPanel
    }

    var hiddenControlAnchorOverlay: some View {
        Button(action: revealControls) {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(TVHiddenControlButtonStyle())
        .focused($state, equals: .reveal)
        .defaultFocus($state, .reveal)
        .accessibilityLabel("显示播放控制")
        .onMoveCommand { direction in
            if direction == .down { showRelatedRoomsPanel() }
            else { revealControls() }
        }
    }

    // MARK: - Focus restoration and movement

    func restoreControlFocus() {
        guard !hasOpenPanel else { return }
        state = resolvedVisibleControlFocus(from: roomInfoViewModel.lastOptionState)
    }

    func restoreHiddenControlFocus() {
        guard shouldShowHiddenControlAnchors else {
            return
        }
        state = .reveal
    }

    func resolvedVisibleControlFocus(from candidate: PlayControlFocusableField?) -> PlayControlFocusableField {
        switch candidate {
        case .refresh: return .refresh
        case .favorite: return .favorite
        case .danmu: return firstRightControl
        case .playQuality: return .playQuality
        case .guide: return roomInfoViewModel.currentRoom.playlistChannel == nil ? .playPause : .guide
        case .settings: return .settings
        default: return .playPause
        }
    }

    private var firstRightControl: PlayControlFocusableField {
        roomInfoViewModel.supportsDanmu ? .danmu : .playQuality
    }
}
