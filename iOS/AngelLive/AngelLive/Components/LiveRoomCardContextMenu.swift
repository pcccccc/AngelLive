import SwiftUI
import UIKit
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets

extension LiveModel {
    nonisolated var isDirectStreamRoom: Bool {
        DirectStreamPlatformIdentity.isDirectStream(liveType)
    }

    nonisolated func matchesCardDisplay(_ other: LiveModel, poster: Bool) -> Bool {
        guard self == other, userName == other.userName, userId == other.userId,
              roomTitle == other.roomTitle, roomCover == other.roomCover,
              userHeadImg == other.userHeadImg, liveState == other.liveState,
              contentCategory == other.contentCategory else { return false }
        return !poster || (badgeText == other.badgeText && episodeSummary == other.episodeSummary
            && rating == other.rating && year == other.year && isCompleted == other.isCompleted)
    }

    @MainActor fileprivate var savedStreamBookmark: StreamBookmark? {
        guard isDirectStreamRoom else { return nil }
        return StreamBookmarkService.shared.bookmark(id: roomId)
    }
}

extension StreamBookmarkService {
    /// Playback updates recency too. Keep the visible grid and its zoom sources in place for those updates.
    var roomTitlesByID: [String: String] {
        Dictionary(bookmarks.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
    }
}

extension Array where Element == LiveModel {
    /// LiveModel equality only covers identity. A card and its actions also
    /// depend on the displayed metadata, streamer identity and current state.
    nonisolated func matchesRoomListContent(_ other: Self) -> Bool {
        elementsEqual(other) { lhs, rhs in
            lhs == rhs && lhs.userName == rhs.userName && lhs.userId == rhs.userId
                && lhs.roomTitle == rhs.roomTitle && lhs.roomCover == rhs.roomCover
                && lhs.userHeadImg == rhs.userHeadImg && lhs.liveState == rhs.liveState
                && lhs.liveWatchedCount == rhs.liveWatchedCount
                && lhs.badgeText == rhs.badgeText && lhs.episodeSummary == rhs.episodeSummary
                && lhs.rating == rhs.rating && lhs.year == rhs.year && lhs.isCompleted == rhs.isCompleted
        }
    }

    /// Favorites and history keep their own membership. Unmatched legacy IDs stay playable.
    @MainActor func refreshingDirectStreamTitles() -> Self {
        guard contains(where: \.isDirectStreamRoom) else { return self }
        let saved = Dictionary(StreamBookmarkService.shared.bookmarks.map { ($0.id, $0) },
                               uniquingKeysWith: { first, _ in first })
        return map { room in
            guard room.isDirectStreamRoom, let bookmark = saved[room.roomId],
                  room.roomTitle != bookmark.title || room.userName != bookmark.title else { return room }
            var refreshed = LiveModel.directStream(from: bookmark)
            refreshed.identityUpdatedAt = room.identityUpdatedAt
            refreshed.pinnedAt = room.pinnedAt
            refreshed.liveState = room.liveState
            return refreshed
        }
    }
}

extension View {
    func liveRoomCardContextMenu(for room: LiveModel, onDelete: (() -> Void)? = nil) -> some View {
        modifier(LiveRoomCardContextMenu(room: room, onDelete: onDelete))
    }
}

extension RoomOriginalLinkMenu {
    fileprivate static let deleteStreamMessage = "删除后，使用这条直链的收藏和历史记录可能无法播放。"

    func addingDirectStreamActions(
        to actions: [UIAction], for room: LiveModel, presenter: UIViewController?, toast: ((ToastValue) -> Void)?
    ) -> [UIAction] {
        guard let presenter, let bookmark = room.savedStreamBookmark else { return actions }
        var items = actions
        let edit = UIAction(title: "编辑直链", image: actionImage(.pencil)) { [weak presenter] _ in
            guard let current = room.savedStreamBookmark else { return }
            let editor = NavigationStack { DirectStreamEditorView(bookmark: current) }
                .arcLoadingStyle()
                .appWindowContext()
            let controller = UIHostingController(rootView: editor)
            controller.modalPresentationStyle = .pageSheet
            presenter?.present(controller, animated: true)
        }
        let firstDestructive = items.firstIndex { $0.attributes.contains(.destructive) } ?? items.endIndex
        items.insert(edit, at: firstDestructive)
        items.append(UIAction(title: "删除直链", image: actionImage(.trash), attributes: .destructive) { [weak presenter] _ in
            let alert = UIAlertController(title: "删除直链", message: Self.deleteStreamMessage, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            alert.addAction(UIAlertAction(title: "删除", style: .destructive) { _ in
                removeStream(bookmark, toast: toast)
            })
            presenter?.present(alert, animated: true)
        })
        return items
    }

    fileprivate func removeStream(_ bookmark: StreamBookmark, toast: ((ToastValue) -> Void)?) {
        Task {
            guard let current = StreamBookmarkService.shared.bookmark(id: bookmark.id) else {
                toast?(self.toast(.circleAlert, message: "这条直链已被删除。"))
                return
            }
            guard current.title == bookmark.title, current.url == bookmark.url else {
                toast?(self.toast(.circleAlert, message: "这条直链已更新，请重新打开后再试。"))
                return
            }
            await StreamBookmarkService.shared.remove(current)
            if let error = StreamBookmarkService.shared.syncError {
                toast?(self.toast(.circleAlert, message: error))
            }
        }
    }
}

private struct LiveRoomCardContextMenu: ViewModifier {
    let room: LiveModel
    let onDelete: (() -> Void)?
    @Environment(AppFavoriteModel.self) private var favoriteModel
    @Environment(\.presentToast) private var presentToast
    @Environment(\.displayScale) private var displayScale
    @State private var editingBookmark: StreamBookmark?
    @State private var deletingBookmark: StreamBookmark?

    private var menu: RoomOriginalLinkMenu { RoomOriginalLinkMenu(displayScale: displayScale) }

    func body(content: Content) -> some View {
        let card = content.contextMenu { menuItems }.menuOrder(.fixed)
        if room.isDirectStreamRoom {
            card
                .sheet(item: $editingBookmark) { bookmark in
                    NavigationStack { DirectStreamEditorView(bookmark: bookmark) }
                }
                .alert("删除直链", isPresented: Binding(
                    get: { deletingBookmark != nil },
                    set: { if !$0 { deletingBookmark = nil } }
                ), presenting: deletingBookmark) { bookmark in
                    Button("取消", role: .cancel) {}
                    Button("删除", role: .destructive) {
                        menu.removeStream(bookmark) { presentToast($0) }
                    }
                } message: { _ in
                    Text(RoomOriginalLinkMenu.deleteStreamMessage)
                }
        } else {
            card
        }
    }

    @ViewBuilder private var menuItems: some View {
        let saved = favoriteModel.isFavorited(room: room)
        let bookmark = room.savedStreamBookmark
        if !saved {
            Button {
                Task {
                    await addFavorite()
                }
            } label: {
                Label("收藏", kubaiMenuIcon: .heart, variant: .fill, displayScale: displayScale)
            }
        }

        if let bookmark {
            Button {
                editingBookmark = bookmark
            } label: {
                Label("编辑直链", kubaiMenuIcon: .pencil, displayScale: displayScale)
            }
        }

        menu.button(for: room) { presentToast($0) }

        if saved {
            Button(role: .destructive) {
                Task {
                    await removeFavorite()
                }
            } label: {
                Label("取消收藏", kubaiMenuIcon: .heart, displayScale: displayScale)
            }
        }

        // 删除历史记录选项（仅在提供 onDelete 回调时显示）
        if let onDelete = onDelete {
            Button(role: .destructive) {
                onDelete()
            } label: {
                Label("删除记录", kubaiMenuIcon: .trash, displayScale: displayScale)
            }
        }
        if let bookmark {
            Button(role: .destructive) {
                deletingBookmark = bookmark
            } label: {
                Label("删除直链", kubaiMenuIcon: .trash, displayScale: displayScale)
            }
        }
    }

    @MainActor
    private func addFavorite() async {
        do {
            try await favoriteModel.addFavorite(room: room)

            // 本地优先:收藏已成功;若云端同步失败,非阻塞提示原因+码。
            if favoriteModel.favoriteICloudSyncEnabled, let syncError = favoriteModel.lastSyncError {
                presentToast(menu.toast(.cloud, message: "已收藏 · iCloud 同步失败：\(syncError.displayText)"))
            } else {
                presentToast(menu.toast(.heart, variant: .fill, message: "收藏成功"))
            }
        } catch {
            // 显示失败提示
            let errorMessage = FavoriteService.formatErrorCode(error: error)
            presentToast(menu.toast(.circleAlert, message: "收藏失败：\(errorMessage)"))
            Logger.warning("收藏失败: \(error)", category: .favorite)
        }
    }

    @MainActor
    private func removeFavorite() async {
        do {
            try await favoriteModel.removeFavoriteRoom(room: room)

            if favoriteModel.favoriteICloudSyncEnabled, let syncError = favoriteModel.lastSyncError {
                presentToast(menu.toast(.cloud, message: "已取消收藏 · iCloud 同步失败：\(syncError.displayText)"))
            } else {
                presentToast(menu.toast(.heart, message: "已取消收藏"))
            }
        } catch {
            // 显示失败提示
            let errorMessage = FavoriteService.formatErrorCode(error: error)
            presentToast(menu.toast(.circleAlert, message: "取消收藏失败：\(errorMessage)"))
            Logger.warning("取消收藏失败: \(error)", category: .favorite)
        }
    }
}
