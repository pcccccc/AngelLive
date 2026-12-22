import CloudKit
import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Playlist account isolation", .serialized)
struct PlaylistAccountIsolationTests {
    @Test("Switching accounts while a fetch is suspended never uploads the old snapshot")
    func accountChangeDuringFetch() async throws {
        let store = PlaylistInstanceStore(persistence: PlaylistInstanceMemoryPersistence())
        let item = try store.add(name: "private", iconURL: nil, sourceURL: "https://source-a.example.invalid/list")
        let scope = PlaylistTestScope("account-a")
        let gate = AsyncTestGate()
        let cloud = PlaylistAccountCloud(firstFetch: gate)
        let service = PlaylistSyncService(store: store, cloud: cloud, isEnabled: { true },
                                          currentAccountScope: { await scope.current() },
                                          accountBinding: PlaylistInstanceMemoryPersistence(),
                                          notificationCenter: NotificationCenter())
        let running = Task { await service.sync() }
        await gate.waitUntilEntered()
        await scope.set("account-b")
        await service.accountDidChange()
        await gate.release()
        #expect(await running.value == .skipped)
        #expect(await service.sync() == .skipped)
        #expect(await cloud.saveCount() == 0)
        #expect(store.all().map(\.id) == [item.id])
    }

    @Test("Persisted account ownership survives restart and permits the original account")
    func accountBindingSurvivesRestart() async throws {
        let store = PlaylistInstanceStore(persistence: PlaylistInstanceMemoryPersistence())
        let item = try store.add(name: "private", iconURL: nil, sourceURL: "https://source-a.example.invalid/list")
        let scope = PlaylistTestScope("account-a")
        let cloud = PlaylistAccountCloud()
        let binding = PlaylistInstanceMemoryPersistence()
        let first = PlaylistSyncService(store: store, cloud: cloud, isEnabled: { true },
                                        currentAccountScope: { await scope.current() }, accountBinding: binding,
                                        notificationCenter: NotificationCenter())
        #expect(await first.sync() == .synced(changedLocally: false))
        let baseline = await cloud.saveCount()
        await scope.set("account-b")
        let restarted = PlaylistSyncService(store: store, cloud: cloud, isEnabled: { true },
                                            currentAccountScope: { await scope.current() }, accountBinding: binding,
                                            notificationCenter: NotificationCenter())
        #expect(await restarted.sync() == .skipped)
        #expect(await cloud.saveCount() == baseline)
        #expect(store.all().map(\.id) == [item.id])
        await scope.set("account-a")
        #expect(await restarted.sync() == .synced(changedLocally: false))
        #expect(await cloud.saveCount() == baseline)
    }
}

private actor PlaylistTestScope {
    private var value: String
    init(_ value: String) { self.value = value }
    func current() -> String { value }
    func set(_ value: String) { self.value = value }
}

private actor PlaylistAccountCloud: PlaylistCloudStoring {
    private var snapshot: PlaylistInstanceSnapshot?
    private var saves = 0
    private var firstFetch: AsyncTestGate?
    private let marker = CKRecord(recordType: "fixture", recordID: CKRecord.ID(recordName: "fixture"))

    init(firstFetch: AsyncTestGate? = nil) { self.firstFetch = firstFetch }

    func fetch() async throws -> PlaylistCloudPayload {
        if let gate = firstFetch {
            firstFetch = nil
            await gate.wait()
        }
        return PlaylistCloudPayload(snapshot: snapshot ?? .empty, version: snapshot == nil ? nil : marker)
    }

    func save(_ snapshot: PlaylistInstanceSnapshot, over version: CKRecord?) async throws -> PlaylistCloudWriteResult {
        self.snapshot = snapshot
        saves += 1
        return .saved
    }

    func saveCount() -> Int { saves }
}
