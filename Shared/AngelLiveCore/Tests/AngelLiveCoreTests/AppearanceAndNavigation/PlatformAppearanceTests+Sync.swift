import CloudKit
import Foundation
import Observation
import Synchronization
import Testing
@testable import AngelLiveCore

extension PlatformAppearanceTests {
    @Test @MainActor
    func syncRefetchesAfterServerRecordChangedAndHydratesMissingAsset() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let assets = PlatformAppearanceAssetCache(directory: directory.appendingPathComponent("assets"))
        let store = PlatformAppearanceStore(directory: directory)
        await store.ready()
        store.updateCard("fixture.alpha") { $0.spansTwoColumns = true }

        let imageData = try makePNG(size: 64)
        let assetID = PlatformAppearanceAssetCache.assetID(for: imageData)
        var initialRemote = PlatformAppearanceSnapshot()
        initialRemote.orderUpdatedAt = older
        initialRemote.orderedPluginIds = ["fixture.beta"]
        var interveningRemote = initialRemote
        interveningRemote.orderUpdatedAt = newer
        interveningRemote.orderedPluginIds = ["fixture.gamma", "fixture.beta"]
        interveningRemote.globalBackground = .customImage(assetID: assetID, focalY: 0.3)
        interveningRemote.globalUpdatedAt = newer

        let cloud = AppearanceCloudMock(snapshot: initialRemote, conflictSnapshot: interveningRemote, assetData: [assetID: imageData])
        let service = PlatformAppearanceSyncService(store: store, assets: assets, cloud: cloud, isEnabled: { true })
        #expect(await service.sync() == .synced)
        let readback = await cloud.state()
        #expect(readback.fetches == 2)
        #expect(readback.writes == 2)
        #expect(readback.downloaded == [assetID])
        #expect(readback.snapshot.orderedPluginIds == ["fixture.gamma", "fixture.beta"])
        #expect(readback.snapshot.cardOverrides["fixture.alpha"]?.spansTwoColumns == true)
        #expect(store.snapshot == readback.snapshot)
        #expect(try await assets.data(for: assetID) == imageData)
        #expect(store.assetsRevision == 1)
    }

    @Test @MainActor
    func unavailableCloudAssetFallsBackLocallyAndNextSyncRepairsCache() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let assets = PlatformAppearanceAssetCache(directory: directory.appendingPathComponent("assets"))
        let store = PlatformAppearanceStore(directory: directory)
        let imageData = try makePNG(size: 50)
        let assetID = PlatformAppearanceAssetCache.assetID(for: imageData)
        var remote = PlatformAppearanceSnapshot()
        remote.globalBackground = .customImage(assetID: assetID, focalY: 0.5)
        remote.globalUpdatedAt = newer
        let cloud = AppearanceCloudMock(snapshot: remote)
        let service = PlatformAppearanceSyncService(store: store, assets: assets, cloud: cloud, isEnabled: { true })
        #expect(await service.sync() == .failed)
        #expect(store.snapshot.globalBackground == remote.globalBackground)
        #expect(await assets.image(for: assetID) == nil)

        await cloud.installAsset(imageData, id: assetID)
        #expect(await service.sync() == .synced)
        #expect(try await assets.data(for: assetID) == imageData)
        #expect(await cloud.state().writes == 0)
    }

    @Test @MainActor
    func sliderChangesDebounceDiskWritesAndFlushCancelsThePendingDelay() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PlatformAppearanceStore(directory: directory)
        await store.ready()
        store.updateGlobal(\.backgroundBlurRadius, to: 3)
        let first = try #require(store.saveTask)
        let start = ContinuousClock.now
        store.updateGlobal(\.backgroundBlurRadius, to: 7)
        let last = try #require(store.saveTask)
        #expect(first.isCancelled)
        #expect(!last.isCancelled)
        #expect(store.snapshot.backgroundBlurRadius == 7)
        await last.value
        #expect(start.duration(to: .now) >= .milliseconds(250))
        let saved = PlatformAppearanceStore(directory: directory)
        await saved.ready()
        #expect(saved.snapshot == store.snapshot)

        store.updateGlobal(\.backgroundBlurRadius, to: 11)
        let deferred = try #require(store.saveTask)
        try await store.flush()
        #expect(deferred.isCancelled)
        #expect(!store.persistenceFailed)
        let flushed = PlatformAppearanceStore(directory: directory)
        await flushed.ready()
        #expect(flushed.snapshot == store.snapshot)
    }

    @Test @MainActor
    func appearanceSlidersLeaveOrderLogoAndRoomDensityObserversAlone() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PlatformAppearanceStore(directory: directory)
        await store.ready()
        let pluginID = "fixture.plugin"
        let invalidations = Mutex(0)
        withObservationTracking {
            _ = store.orderedPlatforms([])
            _ = store.logoMode(for: pluginID)
            _ = store.liveRoomDensity(for: .mac)
        } onChange: {
            invalidations.withLock { $0 += 1 }
        }
        store.updateGlobal(\.backgroundBlurRadius, to: 8)
        var metrics = PlatformDeviceIdiom.mac.defaultMetrics
        metrics.cardHeight += 5
        metrics.cornerRadius += 1
        store.updateMetrics(metrics, for: .mac)
        let id = PlatformAppearanceAssetCache.assetID(for: Data("fixture-image".utf8))
        for focalY in [0.2, 0.4, 0.6] {
            store.updateCard(pluginID) { $0.backgroundOverride = .customImage(assetID: id, focalY: focalY) }
        }
        #expect(store.snapshot.appearance(for: pluginID).backgroundOverride == .customImage(assetID: id, focalY: 0.6))
        #expect(invalidations.withLock { $0 } == 0)
        store.setOrder([pluginID])
        #expect(invalidations.withLock { $0 } == 1)
        let logo = PlatformLogoMode.symbol(name: "star", tintHex: nil)
        store.updateCard(pluginID) { $0.logoMode = logo }
        store.updateLiveRoomDensity(.compact, for: .mac)
        try await store.flush()
        let restored = PlatformAppearanceStore(directory: directory)
        await restored.ready()
        #expect(restored.orderedPluginIds == [pluginID])
        #expect(restored.logoModesByPluginId == [pluginID: logo])
        #expect(restored.liveRoomDensities == [.mac: .compact])
    }

    @Test @MainActor
    func scopeSwitchPreservesThePreviousProfilesDebouncedEdit() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PlatformAppearanceStore(directory: directory)
        let scopeA = PlatformAppearanceAssetCache.digest(for: Data("fixture.alpha".utf8))
        let scopeB = PlatformAppearanceAssetCache.digest(for: Data("fixture.beta".utf8))
        try await store.bind(to: scopeA)
        store.updateGlobal(\.backgroundBlurRadius, to: 9)
        let edited = store.snapshot
        try await store.bind(to: scopeB)
        #expect(store.snapshot != edited)
        try await store.bind(to: scopeA)
        #expect(store.snapshot == edited)
    }

    @Test @MainActor
    func persistsOfflineMutationsAndKeepsAccountScopesSeparate() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PlatformAppearanceStore(directory: directory)
        await store.ready()
        store.setOrder(["fixture.beta", "fixture.alpha"])
        store.updateCard("fixture.alpha") { $0.titleVisibility = .hidden }
        try await store.flush()

        let reloaded = PlatformAppearanceStore(directory: directory)
        await reloaded.ready()
        #expect(reloaded.snapshot == store.snapshot)
        let scopeA = PlatformAppearanceAssetCache.digest(for: Data("fixture.alpha".utf8))
        let scopeB = PlatformAppearanceAssetCache.digest(for: Data("fixture.beta".utf8))
        try await reloaded.bind(to: scopeA)
        let profileA = reloaded.snapshot
        try await reloaded.bind(to: scopeB)
        #expect(reloaded.snapshot == PlatformAppearanceSnapshot())
        try await reloaded.bind(to: scopeA)
        #expect(reloaded.snapshot == profileA)
        let reopened = PlatformAppearanceStore(directory: directory)
        await reopened.ready()
        #expect(reopened.snapshot == profileA)
    }

    @Test @MainActor
    func editDuringFetchIsMergedOnTheNextPass() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PlatformAppearanceStore(directory: directory)
        let cloud = AppearanceCloudMock(snapshot: .init())
        await cloud.onNextFetch {
            await store.updateCard("fixture.alpha") { $0.spansTwoColumns = true }
        }
        let service = PlatformAppearanceSyncService(store: store, assets: .init(directory: directory), cloud: cloud, isEnabled: { true })
        #expect(await service.sync() == .synced)
        let result = await cloud.state()
        #expect(result.fetches == 2)
        #expect(result.snapshot.cardOverrides["fixture.alpha"]?.spansTwoColumns == true)
        #expect(result.snapshot == store.snapshot)
    }

    @Test @MainActor
    func accountSwitchDuringFetchDiscardsOldReplyAndNextSyncUsesNewProfile() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PlatformAppearanceStore(directory: directory)
        await store.ready()
        store.setOrder(["fixture.alpha"])
        let original = store.snapshot
        var oldRemote = PlatformAppearanceSnapshot()
        oldRemote.globalUpdatedAt = newer
        oldRemote.gridDensity = .compact
        let cloud = AppearanceCloudMock(snapshot: oldRemote)
        let originalScope = await cloud.accountScope()
        await cloud.onNextFetch { await cloud.switchAccount() }
        let service = PlatformAppearanceSyncService(store: store, assets: .init(directory: directory), cloud: cloud, isEnabled: { true })
        #expect(await service.sync() == .failed)
        #expect(await cloud.state().writes == 0)
        #expect(store.snapshot == original)
        #expect(await service.sync() == .synced)
        #expect(store.snapshot.orderedPluginIds.isEmpty)
        #expect(store.snapshot.gridDensity == .standard)
        #expect(await cloud.state().snapshot == store.snapshot)
        try await store.bind(to: originalScope)
        #expect(store.snapshot == original)
    }

    @Test @MainActor
    func repeatedRecordConflictsLeaveLastLocalSnapshotOnDisk() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PlatformAppearanceStore(directory: directory)
        await store.ready()
        store.setOrder(["fixture.alpha"])
        let local = store.snapshot
        var remote = PlatformAppearanceSnapshot()
        remote.globalUpdatedAt = newer
        remote.gridDensity = .compact
        let cloud = AppearanceCloudMock(snapshot: remote, alwaysConflicts: true)
        let service = PlatformAppearanceSyncService(store: store, assets: .init(directory: directory), cloud: cloud, isEnabled: { true })
        #expect(await service.sync() == .failed)
        let result = await cloud.state()
        #expect(result.fetches == 3)
        #expect(result.writes == 3)
        #expect(result.snapshot == remote)
        #expect(store.snapshot == local)
        let reopened = PlatformAppearanceStore(directory: directory)
        await reopened.ready()
        #expect(reopened.snapshot == local)
    }

    @Test @MainActor
    func failedAssetUploadRetriesBeforePublishingReference() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let assets = PlatformAppearanceAssetCache(directory: directory.appending(path: "assets"))
        let id = try await assets.importImage(makePNG(size: 48), kind: .logo)
        let store = PlatformAppearanceStore(directory: directory)
        await store.ready()
        store.updateCard("fixture.alpha") { $0.logoMode = .customImage(assetID: id) }
        let local = store.snapshot
        let cloud = AppearanceCloudMock(snapshot: .init(), failsFirstUpload: true)
        let service = PlatformAppearanceSyncService(store: store, assets: assets, cloud: cloud, isEnabled: { true })
        #expect(await service.sync() == .failed)
        #expect(await cloud.state().writes == 0)
        #expect(store.snapshot == local)
        #expect(await service.sync() == .synced)
        #expect(await cloud.state().writes == 1)
        #expect(await cloud.state().snapshot == local)
        #expect(try await assets.data(for: id) == cloud.fetchAsset(id))
    }

    #if os(macOS)
    @Test func unentitledProcessDoesNotCreateCloudKitContainer() async {
        guard !LivePersistentSyncRetryExecutor.hasCloudKitContainerEntitlement else { return }
        await #expect(throws: CKError.self) { try await CloudKitPlatformAppearanceStore().fetch() }
    }
    #endif
}

private actor AppearanceCloudMock: PlatformAppearanceCloudStoring {
    private var snapshot: PlatformAppearanceSnapshot
    private var conflictSnapshot: PlatformAppearanceSnapshot?
    private var assetData: [String: Data]
    private var scope = PlatformAppearanceAssetCache.digest(for: Data("fixture.account".utf8))
    private let alwaysConflicts: Bool
    private var failsFirstUpload: Bool
    private var nextFetch: (@Sendable () async -> Void)?
    private var fetches = 0
    private var writes = 0
    private var downloaded: [String] = []
    private var version = Data([1])

    init(snapshot: PlatformAppearanceSnapshot, conflictSnapshot: PlatformAppearanceSnapshot? = nil,
         assetData: [String: Data] = [:], alwaysConflicts: Bool = false, failsFirstUpload: Bool = false) {
        self.alwaysConflicts = alwaysConflicts
        self.failsFirstUpload = failsFirstUpload
        self.snapshot = snapshot
        self.conflictSnapshot = conflictSnapshot
        self.assetData = assetData
    }

    func accountScope() -> String { scope }

    func switchAccount() {
        scope = PlatformAppearanceAssetCache.digest(for: Data("fixture.other".utf8))
        snapshot = .init()
    }

    func onNextFetch(_ action: @escaping @Sendable () async -> Void) { nextFetch = action }

    func fetch() async -> PlatformAppearanceCloudPayload {
        fetches += 1
        let reply = PlatformAppearanceCloudPayload(snapshot: snapshot, systemFields: version)
        let action = nextFetch
        nextFetch = nil
        await action?()
        return reply
    }

    func save(_ snapshot: PlatformAppearanceSnapshot, over systemFields: Data?) -> PlatformAppearanceCloudWriteResult {
        writes += 1
        if alwaysConflicts { return .conflict }
        if let conflictSnapshot {
            self.conflictSnapshot = nil
            self.snapshot = conflictSnapshot
            version = Data([2])
            return .conflict
        }
        guard systemFields == version else { return .conflict }
        self.snapshot = snapshot
        return .saved
    }

    func fetchAsset(_ id: String) -> Data? {
        downloaded.append(id)
        return assetData[id]
    }

    func saveAssetIfNeeded(_ data: Data, id: String) throws {
        if failsFirstUpload {
            failsFirstUpload = false
            throw CKError(.assetFileNotFound)
        }
        if assetData[id] == nil { assetData[id] = data }
    }

    func installAsset(_ data: Data, id: String) { assetData[id] = data }

    func state() -> (snapshot: PlatformAppearanceSnapshot, fetches: Int, writes: Int, downloaded: [String]) {
        (snapshot, fetches, writes, downloaded)
    }
}
