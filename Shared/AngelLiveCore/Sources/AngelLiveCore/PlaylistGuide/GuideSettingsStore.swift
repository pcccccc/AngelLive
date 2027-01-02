import Foundation

public enum GuideFrequency: Int, Codable, Sendable, CaseIterable {
    case manual = 0, sixHours = 6, twelveHours = 12, daily = 24

    var seconds: TimeInterval? { self == .manual ? nil : Double(rawValue * 3600) }
}

public struct ManualGuideSource: Codable, Sendable, Equatable, CustomStringConvertible {
    public var address: String
    public var enabled: Bool

    public init(address: String, enabled: Bool = true) {
        self.address = address
        self.enabled = enabled
    }

    public var candidate: PlaylistGuideCandidate { PlaylistGuideCandidate(address) }
    public var reference: String { PlaylistGuideCandidate(address).reference }
    public var description: String { PlaylistGuideCandidate(address).description }
}

public struct GuideSettings: Codable, Sendable, Equatable {
    public let instanceID: UUID
    /// 可跨设备比较的列表地址指纹。换址后必须重新确认配置。
    public let sourceRevision: String
    public var enabled = false
    public var automatic: [String: Bool] = [:]
    public var manual: [ManualGuideSource] = []
    public var order: [String] = []
    public var frequency: GuideFrequency = .twelveHours
    public var sourceFrequencies: [String: GuideFrequency] = [:]
    public internal(set) var updatedAt: Date

    public init(instance: PlaylistInstance, updatedAt: Date = .now) {
        instanceID = instance.id
        sourceRevision = PlaylistGuideCandidate.digest(instance.sourceURL)
        self.updatedAt = updatedAt
    }

    func validate() throws {
        guard manual.allSatisfy({ PlaylistGuideCandidate.normalized($0.address) != nil }),
              Set(order).count == order.count,
              Self.isDigest(sourceRevision), automatic.keys.allSatisfy(Self.isDigest),
              order.allSatisfy(Self.isDigest), sourceFrequencies.keys.allSatisfy(Self.isDigest) else {
            throw GuideSettingsError.invalidSettings
        }
    }

    private static func isDigest(_ string: String) -> Bool {
        Data(base64Encoded: string)?.count == 32
    }
}

public enum GuideSettingsError: Error, Sendable, Equatable {
    case unsupportedSchema, invalidSettings, staleInstance, unavailable, accountChanged
}

/// 云端和本地只编码这一份轻量配置。运行状态和索引有独立生命周期。
struct GuideSettingsSnapshot: Codable, Sendable, Equatable {
    private(set) var schemaVersion = 1
    var settings: [UUID: GuideSettings] = [:]
    var tombstones: [UUID: Date] = [:]
    static let empty = Self()

    static func decode(_ data: Data) throws -> Self {
        let result = try JSONDecoder().decode(Self.self, from: data)
        guard result.schemaVersion == 1 else { throw GuideSettingsError.unsupportedSchema }
        for (id, value) in result.settings {
            guard value.instanceID == id else { throw GuideSettingsError.invalidSettings }
            try value.validate()
        }
        return result
    }

    func merging(_ other: Self) -> Self {
        var result = self
        result.settings.merge(other.settings) { $0.updatedAt > $1.updatedAt ? $0 : $1 }
        result.tombstones.merge(other.tombstones, uniquingKeysWith: max)
        for (id, date) in result.tombstones {
            if let entry = result.settings[id], entry.updatedAt > date {
                result.tombstones[id] = nil
            } else {
                result.settings[id] = nil
            }
        }
        return result
    }
}

extension Notification.Name {
    public static let playlistGuideSettingsDidChange = Notification.Name("AngelLive.PlaylistGuideSettingsDidChange")
}

public actor GuideSettingsStore {
    public static let shared = GuideSettingsStore(
        persistence: PlaylistInstanceKeychain(account: "guide-settings-v1"), instances: .shared
    )

    private let persistence: any PlaylistInstancePersistence
    private let instances: PlaylistInstanceStore?
    private let notifications: NotificationCenter
    private var accessible = true
    private(set) var verifiedOwner: String?
    private var cachedPrivacy: GuidePrivacy?

    func currentPrivacy() throws -> GuidePrivacy {
        guard accessible else { throw GuideSettingsError.accountChanged }
        if let cachedPrivacy { return cachedPrivacy }
        let result = try GuidePrivacy.device(owner: verifiedOwner ?? "local")
        cachedPrivacy = result
        return result
    }

    /// 未配置节目源的列表仍可独立使用预览。
    public func previewKey(instanceID: UUID, roomID: String) throws -> ChannelKey {
        try .init(scope: currentPrivacy().scope, instanceID: instanceID, roomID: roomID)
    }

    init(persistence: any PlaylistInstancePersistence, instances: PlaylistInstanceStore? = nil,
         notifications: NotificationCenter = .default) {
        self.persistence = persistence
        self.instances = instances
        self.notifications = notifications
    }

    public func settings(for instance: PlaylistInstance) throws -> GuideSettings {
        guard accessible else { throw GuideSettingsError.accountChanged }
        if let value = try snapshot().settings[instance.id],
           value.sourceRevision == PlaylistGuideCandidate.digest(instance.sourceURL) { return value }
        return GuideSettings(instance: instance)
    }

    public func save(_ settings: GuideSettings, at date: Date = .now) throws {
        guard accessible else { throw GuideSettingsError.accountChanged }
        try settings.validate()
        var current = try snapshot()
        if let instances {
            guard let instance = instances.instance(id: settings.instanceID),
                  settings.sourceRevision == PlaylistGuideCandidate.digest(instance.sourceURL) else {
                throw GuideSettingsError.staleInstance
            }
        }
        var value = settings
        value.updatedAt = date
        if let deleted = current.tombstones[value.instanceID], deleted >= date {
            throw GuideSettingsError.staleInstance
        }
        current.tombstones[value.instanceID] = nil
        current.settings[value.instanceID] = value
        try commit(current, synced: false)
    }

    public func remove(instanceID: UUID, at date: Date = .now) throws {
        guard accessible else { throw GuideSettingsError.accountChanged }
        let old = try snapshot()
        let new = old.merging(.init(tombstones: [instanceID: date]))
        if old != new { try commit(new, synced: false) }
    }

    /// 列表事务中的墓碑同时作为持久删除意图。即使在两次钥匙串写入间退出，
    /// 下次读取或合并也会先补写独立墓碑，不把预热失败当作删除。
    func snapshot() throws -> GuideSettingsSnapshot {
        let local = try persistence.load().map(GuideSettingsSnapshot.decode) ?? .empty
        guard let instances else { return local }
        guard let current = instances.snapshot() else { throw GuideSettingsError.unavailable }
        let result = local.merging(.init(tombstones: current.tombstones))
        if result != local { try commit(result, synced: false) }
        return result
    }

    func apply(_ merged: GuideSettingsSnapshot, expected: GuideSettingsSnapshot) throws -> Bool {
        try Task.checkCancellation()
        guard accessible, try snapshot() == expected else { return false }
        if merged != expected { try commit(merged, synced: true) }
        return true
    }

    func authorizedSnapshot() throws -> GuideSettingsSnapshot {
        guard accessible else { throw GuideSettingsError.accountChanged }
        return try snapshot()
    }

    func setAccessible(_ value: Bool, owner: String? = nil) {
        guard value != accessible || owner != verifiedOwner else { return }
        accessible = value
        cachedPrivacy = nil
        verifiedOwner = owner
        notify(synced: true)
    }

    private func commit(_ snapshot: GuideSettingsSnapshot, synced: Bool) throws {
        try persistence.save(JSONEncoder().encode(snapshot))
        notify(synced: synced)
    }

    private func notify(synced: Bool) {
        notifications.post(name: .playlistGuideSettingsDidChange, object: self,
                           userInfo: synced ? [Notification.Name.playlistChangeSourceKey: PlaylistInstanceStore.syncChangeSource] : nil)
    }
}
