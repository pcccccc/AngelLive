import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
import SwiftUI

struct MacPosterCard: View {
    let room: LiveModel
    var showsSource = false
    var progress: OnDemandFavoriteProgressSummary?
    @Environment(AppFavoriteModel.self) private var favorites
    @Environment(ToastManager.self) private var toast
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        OnDemandPoster(room: room, progress: progress, showsSource: showsSource) { $0 }
            .accessibilityElement(children: .combine)
            .contextMenu {
                let saved = favorites.isFavorited(room: room)
                if !saved {
                    Button { updateFavorite(false) } label: {
                        Label("收藏", kubaiMenuIcon: .heart, variant: .fill, displayScale: displayScale)
                    }
                }
                Button { MacRoomOriginalLink.copy(for: room, toastManager: toast) } label: {
                    Label("复制原链接", kubaiMenuIcon: .copy, displayScale: displayScale)
                }
                .disabled(!PlatformHostBehavior.canResolveOriginalRoomURL(for: room))
                if saved {
                    Button(role: .destructive) { updateFavorite(true) } label: {
                        Label("取消收藏", kubaiMenuIcon: .heart, displayScale: displayScale)
                    }
                }
            }
    }

    private func updateFavorite(_ saved: Bool) {
        Task {
            do {
                if saved { try await favorites.removeFavoriteRoom(room: room) }
                else { try await favorites.addFavorite(room: room) }
                toast.show(kubaiIcon: .heart, message: saved ? "已取消收藏" : "收藏成功", type: saved ? .info : .success)
            } catch {
                toast.show(kubaiIcon: .circleAlert, message: FavoriteService.syncError(for: error).displayText, type: .error)
            }
        }
    }
}

struct MacPosterSkeleton: View {
    var body: some View {
        OnDemandPoster(room: nil) { $0 }
    }
}

struct MacPosterGrid<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        let density = PlatformAppearanceStore.shared.liveRoomDensity(for: .mac)
        let widths = density.macPosterCardWidths
        let spacing = density.macPosterSpacing
        let column = GridItem(.adaptive(minimum: widths.lowerBound, maximum: widths.upperBound),
                              spacing: spacing.horizontal, alignment: .topLeading)
        LazyVGrid(columns: [column], spacing: spacing.vertical, content: content)
            .padding(spacing.horizontal)
    }
}
