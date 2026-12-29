#if DEBUG
import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

/// Resolves the isolated scenario before any production scene or delegate services are created.
@MainActor
enum MacUITestBootstrap {
    static let context: UITestHistoryContext? = {
        do {
            guard let configuration = try UITestLaunchConfiguration.current() else { return nil }
            return try UITestHistoryContext.prepare(configuration: configuration)
        } catch {
            // A malformed test launch must never fall back to the user's production stores.
            fatalError("UI test history setup failed: \(error)")
        }
    }()
}

/// The production history view receives the same observable dependencies through its normal seams.
struct MacHistoryUITestRoot: View {
    let context: UITestHistoryContext
    @State private var toast = ToastManager()
    @State private var player = FullscreenPlayerManager()
    @State private var search = SearchViewModel()
    @State private var showsFavorites = false

    var body: some View {
        Group {
            if PosterDemoPage.current != nil {
                PosterDemoRoot(context: context) { page in
                    if let room = player.currentRoom, player.showFullscreenPlayer {
                        MacRoomPlaybackDestination(room: room, presentation: .embedded(close: player.closeFullscreenPlayer))
                    } else {
                        NavigationStack {
                            switch page {
                            case .home, .singleHome:
                                MacHomeView(isSelected: true, window: nil) { showsFavorites = true }
                                    .navigationDestination(isPresented: $showsFavorites) { FavoriteView() }
                            case .list, .dramaList:
                                PlatformDetailView().environment(PlatformDetailViewModel(platform: page.platform))
                            case .detail, .player:
                                MacRoomPlaybackDestination(room: page.room, presentation: .embedded(close: {}))
                            case .favorite, .favoritePushed, .favoriteRootTab: FavoriteView()
                            case .history: history
                            case .search, .vodSearch: SearchView(platform: page == .vodSearch ? page.platform : nil)
                            }
                        }
                    }
                }
                .environment(search)
                .environment(StreamBookmarkService.shared)
            } else {
                NavigationStack { history }
            }
        }
        .environment(context.history)
        .environment(context.favorite)
        .environment(toast)
        .environment(player)
        .frame(minWidth: 800, minHeight: 450)
    }

    private var history: some View {
        MacHistoryView(progressStore: context.progress, vodStore: context.vodProgress)
    }
}

#endif
