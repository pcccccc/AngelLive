import SharedAssets
import SwiftUI
import Observation
import AngelLiveCore
import AngelLiveDependencies

/// 收藏成员变化只更新菜单项。操作使用打开菜单的房间，异步返回时焦点可以已移走。
struct CardFavoriteMenuButton<OriginalLinkButton: View>: View {
    let room: LiveModel
    let appViewModel: AppState
    let presentToast: @MainActor (Bool, String) -> Void
    @ViewBuilder let originalLinkButton: () -> OriginalLinkButton
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let favorites = appViewModel.favoriteViewModel
        let isFavorite = favorites.isFavorited(room: room)
        let favoriteButton = Button(role: isFavorite ? .destructive : nil) {
            Task {
                do {
                    if isFavorite {
                        try await favorites.removeFavoriteRoom(room: room)
                    } else {
                        var favorite = room
                        if !PlatformHostBehavior.isOnDemand(room.liveType),
                           room.liveState?.isEmpty != false {
                            favorite.liveState = try await ApiManager.getCurrentRoomLiveState(
                                roomId: room.roomId, userId: room.userId, liveType: room.liveType
                            ).rawValue
                        }
                        try await favorites.addFavorite(room: favorite)
                    }
                    presentToast(true, isFavorite ? "取消收藏成功" : "收藏成功")
                    TopShelfManager.publish(favorites: favorites.liveRoomList)
                } catch {
                    presentToast(false, FavoriteService.formatErrorCode(error: error))
                }
            }
        } label: {
            Label(isFavorite ? "取消收藏" : "收藏", kubaiMenuIcon: .heart,
                  variant: isFavorite ? .outline : .fill, displayScale: displayScale)
        }
        if !isFavorite { favoriteButton }
        originalLinkButton()
        if isFavorite { favoriteButton }
    }
}
