//
//  FavoriteLocalStore.swift
//  AngelLiveCore
//
//  收藏的本地持久化。
//
//  目的:让本地成为收藏的真相来源 ——
//  - iOS / macOS:durable,断网 / 分流环境下离线可用;
//  - tvOS:落 Caches(系统可清),作为 best-effort 快取,iCloud 仍是该端兜底。
//
//  仅负责「存/取一份 [LiveModel] 快照」,不涉及 CloudKit。LiveModel 是 Codable,
//  直接落 JSON 文件,无需新增依赖。
//

import Foundation

public actor FavoriteLocalStore {
    public static let shared: FavoriteLocalStore = {
        #if DEBUG
        if let configuration = UITestLaunchConfiguration.process {
            return FavoriteLocalStore(directory: configuration.favoritesDirectory)
        }
        #endif
        return FavoriteLocalStore()
    }()

    private let fileName = "favorites.json"
    private let directoryOverride: URL?
    private let createDirectoryIfNeeded: Bool
    private var revision: UInt64 = 0
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.withoutEscapingSlashes]
        return e
    }()
    private let decoder = JSONDecoder()

    public init() {
        directoryOverride = nil
        createDirectoryIfNeeded = true
    }

    init(directory: URL, createDirectoryIfNeeded: Bool = true) {
        directoryOverride = directory
        self.createDirectoryIfNeeded = createDirectoryIfNeeded
    }

    // MARK: - 路径

    /// 存储目录:tvOS 用 Caches(唯一可写且不保证持久),其余用 Application Support。
    private func storeDirectory() -> URL {
        let fm = FileManager.default
        if let directoryOverride {
            if createDirectoryIfNeeded, !fm.fileExists(atPath: directoryOverride.path) {
                try? fm.createDirectory(at: directoryOverride, withIntermediateDirectories: true)
            }
            return directoryOverride
        }
        #if os(tvOS)
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #else
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #endif
        let dir = base.appendingPathComponent("AngelLive", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func storeURL() -> URL {
        storeDirectory().appendingPathComponent(fileName)
    }

    // MARK: - 读 / 写

    /// 读取本地收藏快照。无文件 / 解码失败返回空数组(不抛,本地缺失视作"暂无")。
    public func load() -> [LiveModel] {
        let url = storeURL()
        guard let data = try? Data(contentsOf: url) else { return [] }
        guard let rooms = try? decoder.decode([LiveModel].self, from: data) else {
            Logger.warning("本地收藏解码失败,已忽略本地缓存", category: .general)
            return []
        }
        return rooms
    }

    func loadVersioned() -> (rooms: [LiveModel], revision: UInt64) {
        (load(), revision)
    }

    /// 在同一轮 actor 执行中读取和修改最新快照。成员已被删除或操作已过期时放弃写入。
    func editRooms(_ edit: @Sendable (inout [LiveModel]) -> Bool) -> Bool {
        var rooms = load()
        guard edit(&rooms) else { return false }
        return save(rooms)
    }

    /// 原子写入本地收藏快照。
    @discardableResult
    public func save(_ rooms: [LiveModel]) -> Bool {
        write(rooms, session: nil)
    }

    private func write(_ rooms: [LiveModel], session: FavoriteSyncSession?) -> Bool {
        let url = storeURL()
        do {
            let data = try encoder.encode(rooms)
            if let session {
                let saved = try session.commit(to: url) { try data.write(to: url, options: .atomic) }
                guard saved else { return false }
            } else {
                try data.write(to: url, options: .atomic)
            }
            revision &+= 1
            return true
        } catch {
            Logger.warning("本地收藏写入失败: \(error.localizedDescription)", category: .general)
            return false
        }
    }

    /// Writes only when no other local mutation has happened since `loadVersioned()`.
    @discardableResult
    func save(_ rooms: [LiveModel], ifRevisionMatches expectedRevision: UInt64,
              session: FavoriteSyncSession? = nil) -> Bool {
        guard revision == expectedRevision, session?.isActive != false else { return false }
        return write(rooms, session: session)
    }

    /// 清空本地收藏。
    public func clear() {
        try? FileManager.default.removeItem(at: storeURL())
        revision &+= 1
    }
}
