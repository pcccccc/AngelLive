import SwiftUI
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
import AppKit

extension LiveModel {
    var isHostProvided: Bool {
        DirectStreamPlatformIdentity.isDirectStream(liveType) || PlaylistPlatformIdentity.isPlaylist(liveType)
    }

    var macDisplayTitle: String {
        isHostProvided ? roomTitle : RoomTitleTranslationService.shared.displayTitle(for: roomTitle)
    }

    var macPlayerSubtitle: String {
        DirectStreamPlatformIdentity.isDirectStream(liveType) ? DirectStreamPlatformIdentity.displayName : macDisplayTitle.orDash
    }
}

/// 播放列表和直链由宿主提供，只有插件房间需要读取点播或短剧声明。
enum MacRoomPlaybackRouting {
    static func isOnDemand(_ room: LiveModel) -> Bool {
        declaresVod(room) || isShortDrama(room)
    }

    static func declaresVod(_ room: LiveModel) -> Bool {
        !room.isHostProvided && VodHostRouting.declaresVod(room)
    }

    static func isShortDrama(_ room: LiveModel) -> Bool {
        #if canImport(KSPlayer)
        guard !room.isHostProvided, let platform = SandboxPluginCatalog.platform(for: room.liveType),
              let plugin = try? LiveParsePlugins.shared.resolveManifest(pluginId: platform.pluginId) else { return false }
        let behavior = plugin.manifest.hostBehavior
        return behavior?.contentKind == "shortDrama" && behavior?.episodeSelection == "qualityList"
        #else
        return false
        #endif
    }
}

enum MacPlaybackPresentation {
    case navigation
    case embedded(close: @MainActor () -> Void)
    case playerWindow
}

struct MacRoomPlaybackDestination: View {
    let room: LiveModel
    let categoryRooms: CategoryRoomListModel?
    let presentation: MacPlaybackPresentation
    @Environment(\.dismiss) private var dismiss
    @Environment(\.macPlayerAcceptsCommands) private var acceptsCommands
    @Environment(AppFavoriteModel.self) private var favoriteModel: AppFavoriteModel?
    @State private var playerWindow: NSWindow?
    @State private var closeCoordinator = MacPlayerCloseCoordinator()
    @State private var windowAspectController = MacPlayerWindowAspectController()
    @State private var routedRoom: LiveModel
    @State private var windowRequestID: UUID?
    @State private var windowCategoryRooms: CategoryRoomListModel?

    private var isPlayerWindow: Bool {
        if case .playerWindow = presentation { return true }
        return false
    }

    private var activeWindowAspectController: MacPlayerWindowAspectController? {
        isPlayerWindow ? windowAspectController : nil
    }

    init(
        room: LiveModel,
        categoryRooms: CategoryRoomListModel? = nil,
        presentation: MacPlaybackPresentation = .navigation
    ) {
        self.room = room
        self.categoryRooms = categoryRooms
        self.presentation = presentation
        _routedRoom = State(initialValue: room)
    }

    var body: some View {
        Group {
            #if canImport(KSPlayer)
            if MacRoomPlaybackRouting.declaresVod(routedRoom) {
                MacVodContainerView(
                    room: routedRoom, presentation: presentation, onClose: requestClose,
                    onExitFullscreen: closeCoordinator.requestExitFullscreen
                )
                .id(routedRoom.id)
            } else if MacRoomPlaybackRouting.isShortDrama(routedRoom) {
                MacShortDramaPlayerView(
                    room: routedRoom, onClose: requestClose,
                    onExitFullscreen: closeCoordinator.requestExitFullscreen
                )
                    .id(routedRoom.id)
            } else {
                livePlayer
            }
            #else
            livePlayer
            #endif
        }
        .background(MacWindowProbe(window: $playerWindow))
        .arcLoadingStyle()
        .environment(\.macPlayerWindowAspectController, activeWindowAspectController)
        .onChange(of: playerWindow, initial: true) { _, window in
            closeCoordinator.bind(to: window)
            windowAspectController.bind(to: activeWindowAspectController != nil ? window : nil)
        }
        .onChange(of: acceptsCommands, initial: true) { _, acceptsCommands in
            closeCoordinator.suppressesFullscreenToolbar = acceptsCommands
        }
        .onChange(of: routedRoom.id) { _, _ in
            closeCoordinator.cancelPendingClose()
            windowAspectController.resetForMediaChange()
        }
        .onChange(of: room) { _, newRoom in routedRoom = newRoom }
        .onChange(of: isPlayerWindow ? MacPlayerCategoryHandoff.shared.requestID(for: room) : nil, initial: true) { _, id in
            // 同值窗口可能已切到点播，此时直播视图已退出。只接收这个窗口原房间的打开请求。
            guard id != nil, let entry = MacPlayerCategoryHandoff.shared.take(for: room) else { return }
            windowCategoryRooms = entry.model
            windowRequestID = entry.id
            routedRoom = room
        }
        .onDisappear {
            closeCoordinator.invalidate()
            windowAspectController.invalidate()
            if let favoriteModel {
                let exitedRoom = routedRoom
                Task { @MainActor in
                    await favoriteModel.refreshRoomAfterPlaybackExit(exitedRoom)
                }
            }
        }
    }

    private func requestClose() {
        guard let playerWindow else {
            switch presentation {
            case .navigation, .playerWindow: dismiss()
            case let .embedded(close): close()
            }
            return
        }
        closeCoordinator.bind(to: playerWindow)
        closeCoordinator.requestClose { window in
            switch presentation {
            case .navigation: dismiss()
            case let .embedded(close): close()
            case .playerWindow: window.performClose(nil)
            }
        }
    }

    private var livePlayer: some View {
        RoomPlayerView(
            room: routedRoom,
            categoryRooms: isPlayerWindow ? windowCategoryRooms : categoryRooms,
            windowRequestID: windowRequestID,
            onClose: requestClose,
            onExitFullscreen: closeCoordinator.requestExitFullscreen,
            onRouteShortDrama: { routedRoom = $0 }
        )
        .id(routedRoom.id)
    }
}

struct MacWindowProbe: NSViewRepresentable {
    @Binding var window: NSWindow?

    func makeNSView(context: Context) -> Probe { Probe(frame: .zero) }

    func updateNSView(_ view: Probe, context: Context) {
        view.binding = $window
        view.publishWindow()
    }

    static func dismantleNSView(_ view: Probe, coordinator: ()) {
        view.binding = nil
    }

    final class Probe: NSView {
        var binding: Binding<NSWindow?>?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            publishWindow()
        }

        func publishWindow() {
            Task { @MainActor [weak self] in
                guard let self, let binding, binding.wrappedValue !== window else { return }
                binding.wrappedValue = window
            }
        }
    }
}
