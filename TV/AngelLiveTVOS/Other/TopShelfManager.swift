//
//  TopShelfManager.swift
//  AngelLiveTVOS
//
//  通知 Top Shelf Extension 刷新内容
//

import Foundation
import TVServices
import AngelLiveCore

@MainActor
enum TopShelfManager {
    private static let writer = TopShelfSnapshotWriter()
    private static var pending: [LiveModel]?
    private static var isPublishing = false

    /// Capture the order on the main actor. During a write only the latest list waits.
    static func publish(favorites: [LiveModel]) {
        #if DEBUG
        guard PosterDemoPage.current == nil else { return }
        #endif
        // 冷启动可能直接传入本地快照，尚未经过 AppFavoriteModel 的分段投影。
        pending = favorites.filter { PlatformHostBehavior.resolvedContentCategory(for: $0) == .live }
        guard !isPublishing else { return }
        isPublishing = true
        Task(priority: .utility) {
            defer { isPublishing = false }
            while let favorites = pending {
                pending = nil
                await writer.publish(favorites)
            }
        }
    }

    // Legacy callers refresh the extension's cloud fallback without a snapshot.
    static func notifyContentChanged() {
        #if DEBUG
        guard PosterDemoPage.current == nil else { return }
        #endif
        Task { await writer.notifyContentChanged() }
    }
}

private actor TopShelfSnapshotWriter {
    func publish(_ favorites: [LiveModel]) {
        guard let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: TopShelfSnapshotStore.appGroupIdentifier
        ) else {
            Logger.warning("[TopShelf] Shared container unavailable.", category: .app)
            return
        }

        do {
            let store = TopShelfSnapshotStore(containerURL: container)
            // A bookmark rename changes its display title without changing the favorite's identity.
            let titles = TVDirectStreamTitles(bookmarks: StreamBookmarkService.shared.currentBookmarksSnapshot())
            if try store.save(TopShelfSnapshot(favorites: titles.applying(to: favorites))) {
                notifyContentChanged()
            }
        } catch {
            Logger.warning("[TopShelf] Failed to publish favorite snapshot.", category: .app)
        }
    }

    func notifyContentChanged() {
        TVTopShelfContentProvider.topShelfContentDidChange()
    }
}
