import SwiftUI

/// 详情页和播放器都以原始作品身份读写收藏，避免将分集信息当成作品保存。
public struct OnDemandFavoriteButton<Content: View>: View {
    private let room: LiveModel
    private let favorites: AppFavoriteModel
    private let label: (String, String) -> Content
    @State private var saving = false
    @State private var errorMessage: String?

    public init(room: LiveModel, favorites: AppFavoriteModel,
                @ViewBuilder label: @escaping (_ title: String, _ symbol: String) -> Content) {
        self.room = room
        self.favorites = favorites
        self.label = label
    }

    public var body: some View {
        let saved = favorites.isFavorited(room: room)
        Button {
            guard !saving else { return }
            saving = true
            Task { @MainActor in
                defer { saving = false }
                do {
                    if saved {
                        try await favorites.removeFavoriteRoom(room: room)
                    } else {
                        try await favorites.addFavorite(room: room)
                    }
                } catch {
                    errorMessage = FavoriteService.syncError(for: error).displayText
                }
            }
        } label: {
            label(saved ? "已收藏" : "收藏", saved ? "heart.fill" : "heart")
        }
        .disabled(saving)
        .accessibilityLabel(saved ? "已收藏" : "收藏")
        .accessibilityHint(saved ? "取消收藏" : "添加到影视与短剧")
        .alert("无法更新收藏", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: errorMessage ?? "")
        }
    }
}
