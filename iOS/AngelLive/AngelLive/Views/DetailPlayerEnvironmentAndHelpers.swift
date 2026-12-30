import SwiftUI
import AngelLiveCore

// MARK: - iPad Fullscreen Support

/// iPad 全屏状态的 Environment Key
private struct IPadFullscreenEnvironmentKey: EnvironmentKey {
    static let defaultValue: Binding<Bool> = .constant(false)
}

extension EnvironmentValues {
    var isIPadFullscreen: Binding<Bool> {
        get { self[IPadFullscreenEnvironmentKey.self] }
        set { self[IPadFullscreenEnvironmentKey.self] = newValue }
    }
}

struct LiveRoomChatList: View {
    #if DEBUG
    @Environment(\.scenePhase) private var scenePhase
    #endif
    let viewModel: RoomInfoViewModel
    let safeBottom: CGFloat
    @Binding var showJumpToLatest: Bool
    @Binding var scrollToBottomRequest: Bool

    var body: some View {
        ChatTableView(
            messages: viewModel.danmuMessages,
            safeBottom: safeBottom,
            showJumpToLatest: $showJumpToLatest,
            scrollToBottomRequest: $scrollToBottomRequest
        )
        #if DEBUG
        .task(id: scenePhase) {
            guard scenePhase == .active, PosterDemoPage.current == .portraitLiveChat else { return }
            await PortraitLiveChatDemo.stream(into: viewModel)
        }
        #endif
    }
}

// MARK: - Room Switcher Presentation

struct RoomSwitcherOrientationReader: UIViewControllerRepresentable {
    @Binding var orientation: UIInterfaceOrientation

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.view.backgroundColor = .clear
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.orientation = $orientation
    }

    final class Controller: UIViewController {
        var orientation: Binding<UIInterfaceOrientation>?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            syncOrientation()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            syncOrientation()
        }

        override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
            super.viewWillTransition(to: size, with: coordinator)
            syncOrientation()
            coordinator.animate(alongsideTransition: { [weak self] _ in
                self?.syncOrientation()
            }, completion: { [weak self] _ in
                self?.syncOrientation()
            })
        }

        private func syncOrientation() {
            guard let current = viewIfLoaded?.window?.windowScene?.effectiveGeometry.interfaceOrientation,
                  current != .unknown, let orientation, orientation.wrappedValue != current else { return }
            // Publish after layout and drop a sample superseded by another rotation.
            Task { @MainActor [weak self] in
                guard let self, viewIfLoaded?.window?.windowScene?.effectiveGeometry.interfaceOrientation == current else { return }
                self.orientation?.wrappedValue = current
            }
        }
    }
}

private struct RoomSwitcherPresentationEnvironmentKey: EnvironmentKey {
    static let defaultValue: Binding<Bool> = .constant(false)
}

extension EnvironmentValues {
    var roomSwitcherPresentation: Binding<Bool> {
        get { self[RoomSwitcherPresentationEnvironmentKey.self] }
        set { self[RoomSwitcherPresentationEnvironmentKey.self] = newValue }
    }
}

// MARK: - Vertical Live Mode Environment Key

/// 竖屏直播模式的 Environment Key
struct VerticalLiveModeEnvironmentKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

private struct VerticalLiveControlsVisibleKey: EnvironmentKey {
    static let defaultValue: Binding<Bool> = .constant(true)
}

private struct VerticalLiveControlPopupPresentedKey: EnvironmentKey {
    static let defaultValue: Binding<Bool> = .constant(false)
}

extension EnvironmentValues {
    var verticalLiveControlsVisible: Binding<Bool> {
        get { self[VerticalLiveControlsVisibleKey.self] }
        set { self[VerticalLiveControlsVisibleKey.self] = newValue }
    }

    var verticalLiveControlPopupPresented: Binding<Bool> {
        get { self[VerticalLiveControlPopupPresentedKey.self] }
        set { self[VerticalLiveControlPopupPresentedKey.self] = newValue }
    }

    var isVerticalLiveMode: Bool {
        get { self[VerticalLiveModeEnvironmentKey.self] }
        set { self[VerticalLiveModeEnvironmentKey.self] = newValue }
    }
}
