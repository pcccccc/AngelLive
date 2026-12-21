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
    case danmu
    case listContent(Int)
    case list
    case left
    case right
    case danmuSetting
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

    func revealFullUIControls() {
        guard !roomInfoViewModel.showControl else { return }
        roomInfoViewModel.lastOptionState = .playPause
        withAnimation(visibilityAnimation) { roomInfoViewModel.showControl = true }
    }

    func hideFullUIControls() {
        withAnimation(visibilityAnimation) { roomInfoViewModel.showControl = false }
    }

    // MARK: - Hidden controls

    var shouldShowHiddenControlAnchors: Bool {
        !roomInfoViewModel.showControl && !hasOpenPanel
    }

    @ViewBuilder
    var hiddenControlAnchorOverlay: some View {
        if usesFullUI {
            fullUIHiddenControlAnchorOverlay
        } else {
            legacyHiddenControlAnchorOverlay
        }
    }

    private var fullUIHiddenControlAnchorOverlay: some View {
        Button(action: revealFullUIControls) {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(TVFullUIHiddenControlButtonStyle())
        .focused($state, equals: .reveal)
        .defaultFocus($state, .reveal)
        .accessibilityLabel("显示播放控制")
        .onMoveCommand { direction in
            if direction == .down { showRelatedRoomsPanel() }
            else { revealFullUIControls() }
        }
    }

    private var legacyHiddenControlAnchorOverlay: some View {
        VStack {
            Spacer()
            HStack(alignment: .bottom, spacing: 15) {
                hiddenControlAnchor(width: 40, height: 40, focus: .left)
                    .padding(.leading, -80)

                VStack(spacing: 20) {
                    HStack(spacing: usesFullUI ? TVFullUIPlayerControlMetrics.spacing : 0) {
                        hiddenControlAnchor(width: usesFullUI ? 70 : 50, height: usesFullUI ? 70 : 60, focus: .playPause)
                        hiddenControlAnchor(width: usesFullUI ? 70 : 50, height: usesFullUI ? 70 : 60, focus: .refresh)
                        hiddenControlAnchor(width: usesFullUI ? 70 : 50, height: usesFullUI ? 70 : 60, focus: .favorite)
                    }
                    .padding(.horizontal, usesFullUI ? TVFullUIPlayerControlMetrics.inset : 5)
                    .padding(.vertical, usesFullUI ? TVFullUIPlayerControlMetrics.inset : 10)

                    if !usesFullUI {
                    hiddenControlAnchor(width: 150, height: 40, focus: .list)
                    }
                }

                Spacer()

                VStack(spacing: 20) {
                    HStack(spacing: usesFullUI ? TVFullUIPlayerControlMetrics.spacing : 0) {
                        hiddenControlAnchor(width: 150, height: 60, focus: .playQuality)
                        if roomInfoViewModel.supportsDanmu {
                            Color.clear.frame(width: 15)
                            hiddenControlAnchor(width: 50, height: 60, focus: .danmuSetting)
                            hiddenControlAnchor(width: 50, height: 60, focus: .danmu)
                        }
                    }
                    .padding(.leading, usesFullUI ? TVFullUIPlayerControlMetrics.inset : 15)
                    .padding(.trailing, usesFullUI ? TVFullUIPlayerControlMetrics.inset : 0)
                    .padding(.vertical, usesFullUI ? TVFullUIPlayerControlMetrics.inset : 10)

                    if !usesFullUI {
                    hiddenControlAnchor(width: 150, height: 40, focus: .list)
                    }
                }

                hiddenControlAnchor(width: 40, height: 40, focus: .right)
                    .padding(.trailing, -80)
            }
            .frame(height: 150)
            .offset(y: 220)
        }
        .ignoresSafeArea()
    }

    private func hiddenControlAnchor(width: CGFloat, height: CGFloat, focus: PlayControlFocusableField) -> some View {
        Button(action: {
            pendingVisibleFocusAfterReveal = resolvedVisibleControlFocus(from: focus)
            roomInfoViewModel.showControl = true
        }) {
            Color.clear
                .frame(width: width, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($state, equals: focus)
        .onMoveCommand { direction in
            handleHiddenAnchorMove(from: focus, direction: direction)
        }
    }

    // MARK: - Focus restoration and movement

    func restoreControlFocus() {
        guard !hasOpenPanel else { return }
        if usesFullUI {
            state = resolvedVisibleControlFocus(from: roomInfoViewModel.lastOptionState)
            return
        }

        let preferredFocus = pendingVisibleFocusAfterReveal ?? (state == .list ? roomInfoViewModel.lastOptionState : (state ?? roomInfoViewModel.lastOptionState))
        let target = resolvedVisibleControlFocus(from: preferredFocus)
        let generation = subtitleFocusGeneration
        DispatchQueue.main.async {
            guard generation == subtitleFocusGeneration, !showSubtitleLanguages else { return }
            state = nil
            DispatchQueue.main.async {
                guard generation == subtitleFocusGeneration, !showSubtitleLanguages else { return }
                state = target
                pendingVisibleFocusAfterReveal = nil
            }
        }
    }

    private func handleHiddenAnchorMove(from focus: PlayControlFocusableField, direction: MoveCommandDirection) {
        guard shouldShowHiddenControlAnchors else {
            return
        }


        switch direction {
        case .down:
            showRelatedRoomsPanel()
        case .left, .right:
            guard let target = nextVisibleFocus(from: focus, direction: direction) else {
                return
            }

            pendingVisibleFocusAfterReveal = target
            withAnimation(.easeInOut(duration: 0.2)) {
                roomInfoViewModel.showControl = true
            }
        default:
            break
        }
    }

    func restoreHiddenControlFocus() {
        guard shouldShowHiddenControlAnchors else {
            return
        }
        if usesFullUI {
            state = .reveal
            return
        }

        let preferredFocus = state == .list ? roomInfoViewModel.lastOptionState : (state ?? roomInfoViewModel.lastOptionState)
        let target = resolvedHiddenAnchorFocus(from: preferredFocus)
        let generation = subtitleFocusGeneration

        suppressHiddenFocusActivation = true
        DispatchQueue.main.async {
            guard generation == subtitleFocusGeneration, !showSubtitleLanguages else { return }
            state = nil
            DispatchQueue.main.async {
                guard generation == subtitleFocusGeneration, !showSubtitleLanguages else { return }
                state = target
            }
        }
    }

    func resolvedVisibleControlFocus(from candidate: PlayControlFocusableField?) -> PlayControlFocusableField {
        if usesFullUI {
            switch candidate {
            case .refresh: return .refresh
            case .favorite: return .favorite
            case .danmu, .danmuSetting: return firstRightControl
            case .playQuality: return .playQuality
            case .settings: return .settings
            default: return .playPause
            }
        }
        switch candidate {
        case .danmu, .danmuSetting:
            return roomInfoViewModel.supportsDanmu ? (candidate ?? .playQuality) : .playQuality
        case .refresh, .favorite, .playQuality, .left, .right:
            return candidate ?? .playPause
        case .playPause:
            return .playPause
        default:
            return .playPause
        }
    }

    private var firstRightControl: PlayControlFocusableField {
        roomInfoViewModel.supportsDanmu ? .danmu : .playQuality
    }

    private func resolvedHiddenAnchorFocus(from candidate: PlayControlFocusableField?) -> PlayControlFocusableField {
        switch candidate {
        case .danmu, .danmuSetting:
            return roomInfoViewModel.supportsDanmu ? (candidate ?? .playQuality) : .playQuality
        case .playPause, .refresh, .favorite, .playQuality, .list, .left, .right:
            return candidate ?? .playPause
        default:
            return .playPause
        }
    }

    private func nextVisibleFocus(from focus: PlayControlFocusableField, direction: MoveCommandDirection) -> PlayControlFocusableField? {
        switch (focus, direction) {
        case (.left, .right):
            return .playPause
        case (.playPause, .left):
            return .left
        case (.playPause, .right):
            return .refresh
        case (.refresh, .left):
            return .playPause
        case (.refresh, .right):
            return .favorite
        case (.favorite, .left):
            return .refresh
        case (.favorite, .right):
            return .playQuality
        case (.playQuality, .left):
            return .favorite
        case (.playQuality, .right):
            return roomInfoViewModel.supportsDanmu ? .danmuSetting : .right
        case (.danmuSetting, .left):
            return .playQuality
        case (.danmuSetting, .right):
            return .danmu
        case (.danmu, .left):
            return .danmuSetting
        case (.danmu, .right):
            return .right
        case (.right, .left):
            return roomInfoViewModel.supportsDanmu ? .danmu : .playQuality
        default:
            return nil
        }
    }

    func isListContentField(_ field: PlayControlFocusableField?) -> Bool {
        if case .listContent(_) = field {
            return true
        }
        return false
    }
}
