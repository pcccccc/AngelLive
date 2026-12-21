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

    /// Capture the order on the main actor. During a write only the latest list
    /// waits, including an empty list when FullUI is no longer available.
    static func publish(favorites: [LiveModel]) {
        pending = favorites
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
            if try store.save(TopShelfSnapshot(favorites: favorites)) {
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
