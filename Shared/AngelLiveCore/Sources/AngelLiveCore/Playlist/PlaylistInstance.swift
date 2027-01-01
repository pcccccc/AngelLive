//
//  PlaylistInstance.swift
//  AngelLiveCore
//
//  用户添加的 m3u 播放列表。一个实例在宿主中呈现为一个独立平台。
//

import Foundation
import os.lock
import Security

public struct PlaylistInstance: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public var name: String
    public var iconURL: String?
    /// 订阅地址常带访问令牌，按凭据级保存，不写入日志与诊断。
    public var sourceURL: String
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        iconURL: String?,
        sourceURL: String,
        createdAt: Date = .now,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.iconURL = iconURL
        self.sourceURL = sourceURL
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var liveType: LiveType {
        PlaylistPlatformIdentity.liveType(for: id)
    }

    /// 实例平台以 liveType 原值作为平台标识，供既有按 pluginId 索引的路径使用。
    public var platform: LiveParseJSPlatform {
        LiveParseJSPlatform(
            pluginId: liveType.rawValue,
            liveTypes: [liveType],
            platformName: name,
            platformDescription: "m3u 播放列表"
        )
    }
}

/// `playlist:` 是宿主保留的平台命名空间，插件 manifest 不得声明。
public enum PlaylistPlatformIdentity {
    public static let prefix = "playlist:"

    public static func liveType(for id: UUID) -> LiveType {
        LiveType(rawValue: prefix + id.uuidString.lowercased()) ?? .placeholder
    }

    public static func isPlaylist(_ rawValue: String) -> Bool {
        rawValue.hasPrefix(prefix)
    }

    public static func isPlaylist(_ liveType: LiveType) -> Bool {
        isPlaylist(liveType.rawValue)
    }

    public static func instanceID(from rawValue: String) -> UUID? {
        guard isPlaylist(rawValue) else { return nil }
        return UUID(uuidString: String(rawValue.dropFirst(prefix.count)))
    }
}

public extension Notification.Name {
    /// 播放列表实例增删改后发出；平台目录与界面据此刷新。
    static let playlistInstancesDidChange = Notification.Name("AngelLive.PlaylistInstancesDidChange")
}

public enum PlaylistInstanceError: Error, Equatable, LocalizedError {
    case emptyName
    case duplicateName
    case invalidSourceURL
    case invalidIconURL
    case notFound
    case storage

    public var errorDescription: String? {
        switch self {
        case .emptyName: "请填写平台名称。"
        case .duplicateName: "名称已存在。"
        case .invalidSourceURL: "播放列表地址无效。"
        case .invalidIconURL: "图标地址无效。"
        case .notFound: "播放列表不存在。"
        case .storage: "无法保存播放列表。"
        }
    }
}

// MARK: - 持久化

protocol PlaylistInstancePersistence: Sendable {
    func load() throws -> Data?
    func save(_ data: Data) throws
}

struct PlaylistInstanceKeychain: PlaylistInstancePersistence {
    private let account: String

    init(account: String = "instances") { self.account = account }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.angellive.playlists",
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false,
         kSecUseDataProtectionKeychain as String: true]
    }

    func load() throws -> Data? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw PlaylistInstanceError.storage }
        return data
    }

    func save(_ data: Data) throws {
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw PlaylistInstanceError.storage }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw PlaylistInstanceError.storage }
    }
}

final class PlaylistInstanceMemoryPersistence: PlaylistInstancePersistence {
    private let storage = OSAllocatedUnfairLock<Data?>(initialState: nil)
    func load() throws -> Data? { storage.withLock { $0 } }
    func save(_ data: Data) throws { storage.withLock { $0 = data } }
}

// MARK: - Store

/// 本地持久化格式：实例 + 删除墓碑（墓碑用于把删除同步到其他设备，防止被旧副本复活）。
struct PlaylistInstanceSnapshot: Codable, Sendable, Equatable {
    var instances: [PlaylistInstance]
    var tombstones: [UUID: Date]

    static let empty = PlaylistInstanceSnapshot(instances: [], tombstones: [:])

    /// 兼容早期仅保存实例数组的格式。
    static func decode(_ data: Data) throws -> PlaylistInstanceSnapshot {
        let decoder = JSONDecoder()
        if let snapshot = try? decoder.decode(PlaylistInstanceSnapshot.self, from: data) {
            return snapshot
        }
        return PlaylistInstanceSnapshot(instances: try decoder.decode([PlaylistInstance].self, from: data), tombstones: [:])
    }
}

extension Notification.Name {
    /// userInfo 键：变更来源；值为 `PlaylistInstanceStore.syncChangeSource` 时表示由 iCloud 同步写入。
    static let playlistChangeSourceKey = "source"
}

/// 同步兼容入口与异步操作共用同一个串行执行器，保证读、校验、写入、发布按事务执行。
/// 只有已提交的内存快照允许并发读取。锁内不做编解码、钥匙串访问或通知。
private actor PlaylistInstanceDisk {
    private nonisolated let queue = DispatchSerialQueue(label: "AngelLive.PlaylistInstanceDisk", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let persistence: any PlaylistInstancePersistence
    private struct State {
        var snapshot: PlaylistInstanceSnapshot?
        var needsReload = false
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    nonisolated var cached: PlaylistInstanceSnapshot? { state.withLock { $0.snapshot } }
    nonisolated var current: PlaylistInstanceSnapshot? {
        state.withLock { $0.needsReload ? nil : $0.snapshot }
    }

    init(_ persistence: any PlaylistInstancePersistence) {
        self.persistence = persistence
    }

    // 同步宿主在迁移到异步增删改前，仍须收到真实的写入错误。
    nonisolated func readSync() -> PlaylistInstanceSnapshot? {
        if let current { return current }
        return queue.sync { try? readOnQueue() }
    }

    nonisolated private func readOnQueue(reload: Bool = false) throws -> PlaylistInstanceSnapshot {
        if !reload, let current { return current }
        do {
            let snapshot = try persistence.load().map(PlaylistInstanceSnapshot.decode) ?? .empty
            state.withLock { $0 = State(snapshot: snapshot) }
            return snapshot
        } catch {
            // 读取失败不能缓存空列表，否则后续写入会覆盖尚未读出的实例。
            // 查询仍可显示上次成功的快照，后续修改则必须先重新读到真实数据。
            if reload { state.withLock { $0.needsReload = true } }
            Logger.warning("Playlist instances could not be loaded: \(type(of: error))", category: .general)
            throw PlaylistInstanceError.storage
        }
    }

    func read(reload: Bool = false) throws -> (snapshot: PlaylistInstanceSnapshot, changed: Bool) {
        let previous = cached
        let loaded = try readOnQueue(reload: reload)
        return (loaded, previous != loaded)
    }

    nonisolated private func commitOnQueue<T>(_ change: (inout PlaylistInstanceSnapshot) throws -> T) throws -> T {
        var snapshot = try readOnQueue()
        let result = try change(&snapshot)
        do {
            try persistence.save(JSONEncoder().encode(snapshot))
        } catch {
            throw PlaylistInstanceError.storage
        }
        state.withLock { [snapshot] in $0 = State(snapshot: snapshot) }
        return result
    }

    nonisolated func commitSync<T>(_ change: (inout PlaylistInstanceSnapshot) throws -> T) throws -> T {
        try queue.sync { try commitOnQueue(change) }
    }

    func commit<T: Sendable>(_ change: @Sendable (inout PlaylistInstanceSnapshot) throws -> T) throws -> T {
        try commitOnQueue(change)
    }
}

public final class PlaylistInstanceStore: Sendable {
    public static let shared: PlaylistInstanceStore = {
        #if DEBUG
        if PosterDemoPage.current != nil {
            return PlaylistInstanceStore(persistence: PlaylistInstanceMemoryPersistence())
        }
        #endif
        return PlaylistInstanceStore(persistence: PlaylistInstanceKeychain(), warmInBackground: true)
    }()

    private let disk: PlaylistInstanceDisk
    private let warmInBackground: Bool
    static let syncChangeSource = "icloud"

    init(persistence: any PlaylistInstancePersistence, warmInBackground: Bool = false) {
        disk = PlaylistInstanceDisk(persistence)
        self.warmInBackground = warmInBackground
        if warmInBackground {
            Task { await self.warmUp() }
        }
    }

    /// 平台目录的同步查询仅访问内存。冷启动时预热完成后通过原有通知刷新目录。
    public func all() -> [PlaylistInstance] {
        (warmInBackground ? disk.cached : snapshot())?.instances ?? []
    }

    @discardableResult
    public func warmUp() async -> [PlaylistInstance] {
        if let current = disk.current { return current.instances }
        guard let loaded = try? await disk.read() else { return disk.cached?.instances ?? [] }
        if warmInBackground && loaded.changed && !loaded.snapshot.instances.isEmpty {
            Self.notify(source: Self.syncChangeSource)
        }
        return loaded.snapshot.instances
    }

    public func reload() async throws {
        let loaded = try await disk.read(reload: true)
        if loaded.changed { Self.notify(source: Self.syncChangeSource) }
    }

    /// 同步服务运行在自己的 actor 上，读失败时不得把空快照合入云端。
    func snapshot() -> PlaylistInstanceSnapshot? { disk.readSync() }

    public func instance(id: UUID) -> PlaylistInstance? {
        all().first { $0.id == id }
    }

    public func instance(for liveType: LiveType) -> PlaylistInstance? {
        PlaylistPlatformIdentity.instanceID(from: liveType.rawValue).flatMap(instance(id:))
    }

    @discardableResult
    public func add(
        name: String, iconURL: String?, sourceURL: String, reservedNames: Set<String> = []
    ) throws -> PlaylistInstance {
        let result = try disk.commitSync(Self.addition(name, iconURL, sourceURL, reservedNames))
        Self.notify()
        return result
    }

    @discardableResult
    public func addAsync(
        name: String, iconURL: String?, sourceURL: String, reservedNames: Set<String> = []
    ) async throws -> PlaylistInstance {
        let result = try await disk.commit(Self.addition(name, iconURL, sourceURL, reservedNames))
        Self.notify()
        return result
    }

    private static func addition(
        _ name: String, _ icon: String?, _ source: String, _ reserved: Set<String>
    ) throws -> @Sendable (inout PlaylistInstanceSnapshot) throws -> PlaylistInstance {
        let instance = PlaylistInstance(
            name: try validatedName(name), iconURL: try validatedIconURL(icon), sourceURL: try validatedSourceURL(source)
        )
        return { snapshot in
            try ensureUnique(instance.name, excluding: nil, in: snapshot.instances, reservedNames: reserved)
            snapshot.instances.append(instance)
            return instance
        }
    }

    @discardableResult
    public func update(
        id: UUID, name: String, iconURL: String?, sourceURL: String, reservedNames: Set<String> = []
    ) throws -> PlaylistInstance {
        let result = try disk.commitSync(Self.edit(id, name, iconURL, sourceURL, reservedNames))
        Self.notify()
        return result
    }

    @discardableResult
    public func updateAsync(
        id: UUID, name: String, iconURL: String?, sourceURL: String, reservedNames: Set<String> = []
    ) async throws -> PlaylistInstance {
        let result = try await disk.commit(Self.edit(id, name, iconURL, sourceURL, reservedNames))
        Self.notify()
        return result
    }

    private static func edit(
        _ id: UUID, _ name: String, _ icon: String?, _ source: String, _ reserved: Set<String>
    ) throws -> @Sendable (inout PlaylistInstanceSnapshot) throws -> PlaylistInstance {
        let validatedName = try validatedName(name)
        let validatedIcon = try validatedIconURL(icon)
        let validatedSource = try validatedSourceURL(source)
        return { snapshot in
            guard let index = snapshot.instances.firstIndex(where: { $0.id == id }) else {
                throw PlaylistInstanceError.notFound
            }
            try ensureUnique(validatedName, excluding: id, in: snapshot.instances, reservedNames: reserved)
            snapshot.instances[index].name = validatedName
            snapshot.instances[index].iconURL = validatedIcon
            snapshot.instances[index].sourceURL = validatedSource
            snapshot.instances[index].updatedAt = .now
            return snapshot.instances[index]
        }
    }

    public func remove(id: UUID) throws {
        try disk.commitSync(Self.removal(id))
        Self.notify()
    }

    public func removeAsync(id: UUID) async throws {
        try await disk.commit(Self.removal(id))
        Self.notify()
    }

    private static func removal(_ id: UUID) -> @Sendable (inout PlaylistInstanceSnapshot) -> Void {
        { snapshot in
            guard snapshot.instances.contains(where: { $0.id == id }) else { return }
            snapshot.instances.removeAll { $0.id == id }
            snapshot.tombstones[id] = .now
        }
    }

    func applySynced(_ snapshot: PlaylistInstanceSnapshot, expected: PlaylistInstanceSnapshot) throws -> Bool {
        let applied = try disk.commitSync { current in
            guard current == expected else { return false }
            current = snapshot
            return true
        }
        if applied { Self.notify(source: Self.syncChangeSource) }
        return applied
    }

    private static func notify(source: String? = nil) {
        @MainActor func post() {
            NotificationCenter.default.post(
                name: .playlistInstancesDidChange,
                object: nil,
                userInfo: source.map { [Notification.Name.playlistChangeSourceKey: $0] }
            )
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated { post() }
        } else {
            Task { @MainActor in post() }
        }
    }

    // MARK: - Validation

    static func validatedName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PlaylistInstanceError.emptyName }
        return trimmed
    }

    static func validatedSourceURL(_ value: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else {
            throw PlaylistInstanceError.invalidSourceURL
        }
        return trimmed
    }

    static func validatedIconURL(_ value: String?) throws -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return nil }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else {
            throw PlaylistInstanceError.invalidIconURL
        }
        return trimmed
    }

    private static func ensureUnique(
        _ name: String,
        excluding id: UUID?,
        in instances: [PlaylistInstance],
        reservedNames: Set<String>
    ) throws {
        let folded = name.lowercased()
        let clashesWithInstance = instances.contains { $0.id != id && $0.name.lowercased() == folded }
        let clashesWithReserved = reservedNames.contains { $0.lowercased() == folded }
        if clashesWithInstance || clashesWithReserved {
            throw PlaylistInstanceError.duplicateName
        }
    }
}
