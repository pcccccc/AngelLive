//
//  PluginAppGroupSync.swift
//  AngelLiveTVOS
//
//  将主 App 沙盒中的插件同步到 App Group 共享容器，
//  供 TopShelf 扩展访问。
//

import Darwin
import Foundation
import AngelLiveCore

actor PluginAppGroupSync {
    private static let shared = PluginAppGroupSync()
    private var revision: UInt64 = 0
    private var worker: Task<Void, Never>?

    static func syncToAppGroupAsync() async {
        await shared.requestSync()
    }

    // The configuration screen also requests a sync from synchronous callbacks.
    static func syncToAppGroup() {
        Task { await syncToAppGroupAsync() }
    }

    private func requestSync() async {
        revision &+= 1
        if let worker {
            await worker.value
            return
        }
        let task = Task(priority: .utility) { await drain() }
        worker = task
        await task.value
    }

    private func drain() async {
        defer { worker = nil }
        repeat {
            let requested = revision
            do {
                if let staged = try await Self.stage() {
                    // After a swap this path holds the previous generation.
                    defer { try? FileManager.default.removeItem(at: staged) }
                    if requested == revision {
                        let destination = staged.deletingLastPathComponent().appendingPathComponent("LiveParse", isDirectory: true)
                        let flags = FileManager.default.fileExists(atPath: destination.path) ? RENAME_SWAP : RENAME_EXCL
                        guard renamex_np(staged.path, destination.path, UInt32(flags)) == 0 else {
                            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                        }
                    }
                }
            } catch {
                Logger.warning("[PluginSync] Failed to publish plugin directory.", category: .sync)
            }
            if requested == revision { return }
        } while true
    }

    // Keep the actor free to coalesce mutations while copying. Nothing beneath
    // the published path changes until both the packages and state are ready.
    @concurrent
    private static func stage() async throws -> URL? {
        let fm = FileManager.default
        guard let container = fm.containerURL(
            forSecurityApplicationGroupIdentifier: TopShelfSnapshotStore.appGroupIdentifier
        ) else {
            Logger.warning("[PluginSync] App Group unavailable.", category: .sync)
            return nil
        }
        let source = LiveParsePlugins.shared.storage
        guard fm.fileExists(atPath: source.pluginsRootDirectory.path) else { return nil }
        let staged = container.appendingPathComponent(".LiveParse-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staged, withIntermediateDirectories: false)
        do {
            try fm.copyItem(at: source.pluginsRootDirectory, to: staged.appendingPathComponent("plugins", isDirectory: true))
            if fm.fileExists(atPath: source.stateFileURL.path) {
                try fm.copyItem(at: source.stateFileURL, to: staged.appendingPathComponent("state.json"))
            }
            return staged
        } catch {
            try? fm.removeItem(at: staged)
            throw error
        }
    }
}
