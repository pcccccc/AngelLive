import CloudKit
import Foundation
import Testing
@testable import AngelLiveCore

private actor GuideTestCloud: GuideCloudStoring {
    var value: GuideSettingsSnapshot = .empty
    var scope = "fixture-a"
    var conflicts = 0
    var saves = 0
    var fetches = 0
    var offline = false
    var gate: AsyncTestGate?

    func configure(conflicts: Int = 0, offline: Bool = false, gate: AsyncTestGate? = nil) {
        self.conflicts = conflicts
        self.offline = offline
        self.gate = gate
    }

    func switchTo(_ scope: String) { self.scope = scope }
    func session() -> GuideCloudSession { .init(scope: scope, cloud: self) }
    func fetch() async throws -> GuideCloudPayload {
        fetches += 1
        if let gate { await gate.wait() }
        if offline { throw URLError(.notConnectedToInternet) }
        return GuideCloudPayload(snapshot: value, version: value == .empty ? nil : CKRecord(recordType: "Fixture"))
    }
    func save(_ value: GuideSettingsSnapshot, over version: CKRecord?) async throws -> PlaylistCloudWriteResult {
        saves += 1
        if conflicts > 0 {
            conflicts -= 1
            return .conflict
        }
        self.value = value
        return .saved
    }
}

struct PlaylistGuideSyncTests {
    private let clock = PlaylistTestClock()
    private let cloud = GuideTestCloud()
    private let binding = PlaylistInstanceMemoryPersistence()
    private let instances = PlaylistInstanceStore(persistence: PlaylistInstanceMemoryPersistence())
    private let persistence = PlaylistInstanceMemoryPersistence()
    private let store: GuideSettingsStore
    private let instance: PlaylistInstance

    init() throws {
        instance = try instances.add(name: "fixture", iconURL: nil, sourceURL: "https://source-a.example.invalid/list")
        store = GuideSettingsStore(persistence: persistence, instances: instances, notifications: NotificationCenter())
    }

    private func service(enabled: Bool = true, local: GuideSettingsStore? = nil) -> PlaylistGuideSyncService {
        PlaylistGuideSyncService(store: local ?? store, binding: binding, notifications: NotificationCenter(),
                                 now: { clock.now }, enabled: { enabled }, session: { await cloud.session() })
    }

    @Test func roundTripAndOldRecord() async throws {
        let original = try #require(instances.snapshot())
        let encodedOld = try JSONEncoder().encode(original)
        var item = GuideSettings(instance: instance)
        item.enabled = true
        item.automatic = [PlaylistGuideCandidate("https://guide.example.invalid/auto").reference: false]
        item.manual = [ManualGuideSource(address: "https://guide.example.invalid/xml"),
                       ManualGuideSource(address: "https://guide.example.invalid/two", enabled: false)]
        item.order = item.manual.map(\.reference).reversed()
        item.frequency = .sixHours
        try await store.save(item, at: item.updatedAt)
        #expect(await service().sync() == .synced(changedLocally: false))
        let other = GuideSettingsStore(persistence: PlaylistInstanceMemoryPersistence())
        #expect(await service(local: other).sync() == .synced(changedLocally: true))
        #expect(try await other.settings(for: instance) == item)
        #expect(instances.snapshot() == original)
        #expect(try PlaylistInstanceSnapshot.decode(encodedOld) == original)
        #expect(CloudKitGuideStore.recordType != CloudKitPlaylistStore.recordType)
        #expect(CloudKitGuideStore.recordName != CloudKitPlaylistStore.recordName)
        let data = try JSONEncoder().encode(await cloud.value)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(json.keys) == ["schemaVersion", "settings", "tombstones"])
        #expect(json["schemaVersion"] as? Int == 1)
        var future = json
        future["schemaVersion"] = 2
        let unsupported = try JSONSerialization.data(withJSONObject: future)
        #expect(throws: GuideSettingsError.unsupportedSchema) { try GuideSettingsSnapshot.decode(unsupported) }
    }

    @Test func deletionWinsTieAndOfflineReconciliation() async throws {
        let item = GuideSettings(instance: instance, updatedAt: clock.now)
        let a = GuideSettingsSnapshot(settings: [instance.id: item])
        let b = GuideSettingsSnapshot(tombstones: [instance.id: clock.now])
        #expect(a.merging(b) == b)
        #expect(b.merging(a) == b)
        try await store.save(item, at: item.updatedAt)
        let sync = service()
        #expect(await sync.sync() == .synced(changedLocally: false))
        try instances.remove(id: instance.id)
        #expect(await service(enabled: false).sync() == .disabled)
        let restarted = GuideSettingsStore(persistence: persistence, instances: instances)
        let local = try await restarted.snapshot()
        #expect(local.tombstones == instances.snapshot()?.tombstones)
        #expect(local.settings.isEmpty)
        #expect(await cloud.saves == 1)
        #expect(await sync.sync() == .synced(changedLocally: false))
        #expect(await cloud.value == local)
    }

    @Test func conditionalRetryAndCooldown() async throws {
        try await store.save(GuideSettings(instance: instance))
        await cloud.configure(conflicts: 2)
        let sync = service()
        #expect(await sync.sync() == .synced(changedLocally: false))
        #expect(await cloud.saves == 3)
        clock.advance(29)
        await sync.sync(foreground: true)
        #expect(await cloud.fetches == 3)
        clock.advance(1)
        await sync.sync(foreground: true)
        #expect(await cloud.fetches == 4)
        await cloud.configure(conflicts: 3)
        try await store.remove(instanceID: instance.id)
        guard case .failed = await sync.sync() else { Issue.record("Expected conflict"); return }
        #expect(await cloud.saves == 6)
    }

    @Test func accountSwitchWhileSuspendedAndRestart() async throws {
        try await store.save(GuideSettings(instance: instance))
        let gate = AsyncTestGate()
        await cloud.configure(gate: gate)
        let sync = service()
        let run = Task { await sync.sync() }
        await gate.waitUntilEntered()
        await cloud.switchTo("fixture-b")
        await gate.release()
        #expect(await run.value == .skipped)
        #expect(await service().sync() == .skipped)
        #expect(await cloud.saves == 0)
        await #expect(throws: GuideSettingsError.accountChanged) { try await store.settings(for: instance) }
        await cloud.switchTo("fixture-a")
        await cloud.configure()
        #expect(await service().sync() == .synced(changedLocally: false))
        #expect(await cloud.saves == 1)
    }

    @Test func offlineAndChangedSource() async throws {
        let item = GuideSettings(instance: instance)
        try await store.save(item, at: item.updatedAt)
        await cloud.configure(offline: true)
        guard case .failed = await service().sync() else { Issue.record("Expected offline failure"); return }
        #expect(try await store.settings(for: instance) == item)
        let changed = try instances.update(id: instance.id, name: instance.name, iconURL: nil,
                                           sourceURL: "https://source-b.example.invalid/list")
        await #expect(throws: GuideSettingsError.staleInstance) { try await store.save(item) }
        #expect(try await store.settings(for: changed).sourceRevision != item.sourceRevision)
    }
}
