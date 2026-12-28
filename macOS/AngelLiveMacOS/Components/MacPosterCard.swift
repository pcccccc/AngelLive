import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
import SwiftUI

@MainActor private let posterMetadataHeight: CGFloat = {
    let layout = NSLayoutManager()
    return PosterCardMetrics.standard.metadataHeight(
        titleLineHeight: layout.defaultLineHeight(for: .preferredFont(forTextStyle: .subheadline)),
        subtitleLineHeight: layout.defaultLineHeight(for: .preferredFont(forTextStyle: .caption1))
    )
}()

struct MacPosterCard: View {
    let room: LiveModel
    var showsSource = false
    var progress: OnDemandFavoriteProgressSummary?
    var loadsProgress = true
    var allowsFavoriteActions = true
    var onRemoveFromHistory: (() -> Void)?
    @Environment(AppFavoriteModel.self) private var favorites
    @Environment(ToastManager.self) private var toast
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        OnDemandPoster(room: room, progress: progress, showsSource: showsSource, loadsProgress: loadsProgress,
                       twoLineMetadataBlockHeight: posterMetadataHeight) { $0 }
            .accessibilityElement(children: .combine)
            .contextMenu {
                let saved = favorites.isFavorited(room: room)
                if allowsFavoriteActions && !saved {
                    Button { updateFavorite(false) } label: {
                        Label("收藏", kubaiMenuIcon: .heart, variant: .fill, displayScale: displayScale)
                    }
                }
                if room.liveType != .placeholder {
                    Button { MacRoomOriginalLink.copy(for: room, toastManager: toast) } label: {
                        Label("复制原链接", kubaiMenuIcon: .copy, displayScale: displayScale)
                    }
                    .disabled(!PlatformHostBehavior.canResolveOriginalRoomURL(for: room))
                }
                if allowsFavoriteActions && saved {
                    Button(role: .destructive) { updateFavorite(true) } label: {
                        Label("取消收藏", kubaiMenuIcon: .heart, displayScale: displayScale)
                    }
                }
                if let onRemoveFromHistory {
                    Button(role: .destructive, action: onRemoveFromHistory) {
                        Label("删除历史记录", kubaiMenuIcon: .trash, displayScale: displayScale)
                    }
                    .accessibilityIdentifier("history.remove")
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
        OnDemandPoster(room: nil, twoLineMetadataBlockHeight: posterMetadataHeight) { $0 }
    }
}

struct MacPosterGrid<Content: View>: View {
    var padded = true
    @ViewBuilder let content: () -> Content

    var body: some View {
        let density = PlatformAppearanceStore.shared.liveRoomDensity(for: .mac)
        let widths = density.macPosterCardWidths
        let spacing = density.macPosterSpacing
        let column = GridItem(.adaptive(minimum: widths.lowerBound, maximum: widths.upperBound),
                              spacing: spacing.horizontal, alignment: .topLeading)
        LazyVGrid(columns: [column], spacing: spacing.vertical, content: content)
            .padding(padded ? spacing.horizontal : 0)
    }
}
