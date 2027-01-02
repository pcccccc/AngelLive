import Foundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import AngelLiveCore

struct PreviewFixture {
    let id = UUID()
    let privacy = GuidePrivacy(secret: SymmetricKey(size: .bits256), owner: "fixture")
    func identity(_ room: String = "one", instance: UUID? = nil, line: String = "line") -> PreviewIdentity {
        .init(key: ChannelKey(scope: "tenant", instanceID: instance ?? id, roomID: room),
              sourceRevision: "source", contentRevision: line)
    }

    func image() throws -> PreviewImage {
        let context = try #require(CGContext(data: nil, width: 320, height: 180, bitsPerComponent: 8,
            bytesPerRow: 320 * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.8, green: 0.2, blue: 0.1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        let data = NSMutableData()
        let output = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(output))
        return PreviewImage(jpeg: data as Data, pixelWidth: 320, pixelHeight: 180)
    }
}

struct PreviewSnapshotTests {
    let f = PreviewFixture()

    @Test func expiryLateGuideAndSingleFileReplacement() async throws {
        let dir = try GuideFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date.now
        let store = PreviewSnapshotStore(directory: dir, privacy: f.privacy)
        let id = f.identity()
        let image = try f.image()
        for offset in [-50.0, -10.0] {
            #expect(try await store.capture(id, kind: .watchSnapshot, generation: 0, capturedAt: now + offset) { image })
        }
        let files = try #require(FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil))
        let urls = files.compactMap { $0 as? URL }.filter { $0.pathExtension == "snapshot" }
        #expect(urls.count == 1 && !urls[0].path.contains(id.key.instanceID.uuidString))
        #expect(try dir.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(try await store.snapshot(for: f.identity(line: "other"), kind: .watchSnapshot) == nil)
        let hit = try #require(await store.snapshot(for: id, kind: .watchSnapshot, at: now))
        #expect(hit.jpeg == image.jpeg && hit.metadata.byteCount == image.jpeg.count)
        #expect(abs(hit.metadata.expiresAt.timeIntervalSince(now) - 590) < 0.001)
        let interval = DateInterval(start: now - 20, end: now + 20)
        let current = try #require(await store.snapshot(for: id, kind: .watchSnapshot, programme: interval, at: now))
        #expect(current.metadata.expiresAt == interval.end)
        let reopened = PreviewSnapshotStore(directory: dir, privacy: f.privacy)
        #expect(try await reopened.snapshot(for: id, kind: .watchSnapshot, at: now)?.metadata.expiresAt == interval.end)
        #expect(try await store.snapshot(for: id, kind: .watchSnapshot, programme: interval, at: interval.end) == nil)
        #expect(try await store.capture(id, kind: .watchSnapshot, generation: 0, capturedAt: now - 40) { image })
        #expect(try await store.snapshot(for: id, kind: .watchSnapshot, programme: interval, at: now) == nil)
        #expect(try await store.capture(id, kind: .watchSnapshot, generation: 0, capturedAt: now) { image })
        #expect(try await store.snapshot(for: id, kind: .watchSnapshot, at: now + 600) == nil)
    }

    @Test func separatesReferencesAndInvalidatesPendingCaptures() async throws {
        let dir = try GuideFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = f.identity()
        let b = f.identity(instance: UUID())
        let store = PreviewSnapshotStore(directory: dir, privacy: f.privacy)
        let image = try f.image()
        let time = Date.now - 30
        for id in [a, b] {
            #expect(try await store.capture(id, kind: .watchSnapshot, generation: 0, capturedAt: time) { image })
        }
        let first = try #require(await store.cachedSnapshot(for: a))
        let second = try #require(await store.cachedSnapshot(for: b))
        #expect(first.reference != second.reference)
        let scheduler = PreviewScheduler(store: store)
        let gate = AsyncTestGate()
        let task = Task { try await store.capture(a, kind: .watchSnapshot, generation: 0) {
            await gate.wait()
            return image
        } }
        await gate.waitUntilEntered()
        await scheduler.invalidate(instanceID: a.key.instanceID)
        await gate.release()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(try await store.cachedSnapshot(for: a) == first)
        try await store.remove(scope: a.key.scope, instanceID: a.key.instanceID)
        #expect(try await store.cachedSnapshot(for: a) == nil)
        #expect(try await store.cachedSnapshot(for: b)?.reference == second.reference)
    }

    @Test func lazyCleanupAndLeastRecentlyUsed() throws {
        let root = try GuideFixture.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date.now
        let disk = PreviewSnapshotDisk(directory: root, limit: 1 << 20, privacy: f.privacy)
        let image = try f.image()
        func write(_ disk: PreviewSnapshotDisk, _ name: String, time: Date) throws {
            #expect(try disk.write(image, for: f.identity(name), kind: .watchSnapshot, programme: nil,
                                   capturedAt: time, now: time))
        }
        try write(disk, "a", time: now - 3)
        let allocated = disk.size()
        try write(disk, "b", time: now - 2)
        try Data([1]).write(to: root.appendingPathComponent("broken.snapshot"))
        try Data([1]).write(to: root.appendingPathComponent(".partial"))
        let reopened = PreviewSnapshotDisk(directory: root, limit: allocated * 5 / 2, privacy: f.privacy)
        func read(_ name: String) throws -> PreviewSnapshot? {
            try reopened.read(f.identity(name), kind: .watchSnapshot, programme: nil, now: now - 1, generation: 0)
        }
        #expect(try read("a") != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 1)
        try write(reopened, "c", time: now)
        #expect(try read("a") != nil)
        #expect(try read("b") == nil)
        #expect(reopened.size() <= allocated * 2)
    }

    @Test func togglesPersistAndPurgeWaitsForLateCallbacks() async throws {
        let root = try GuideFixture.directory()
        let suite = UUID().uuidString
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let store = PreviewSnapshotStore(directory: root, privacy: f.privacy, persist: true, suite: suite)
        let image = try f.image()
        let id = f.identity()
        #expect(await store.state.settings == .init())
        #expect(try await store.capture(id, kind: .liveStreamFrame, generation: 0) { image } == false)
        try await store.updateSettings(.init(liveStreamPreviewMode: .wifiOnly))
        #expect(try await store.capture(id, kind: .liveStreamFrame, generation: 0) { image })
        #expect(try await store.capture(id, kind: .watchSnapshot, generation: 0) { image })
        try await store.updateSettings(.init(saveWatchSnapshots: false))
        let reopened = PreviewSnapshotStore(directory: root, privacy: f.privacy, persist: true, suite: suite)
        #expect(await reopened.state.settings == .init(saveWatchSnapshots: false))
        #expect(try await store.snapshot(for: id, kind: .liveStreamFrame) == nil)
        try await store.updateSettings(.init(liveStreamPreviewMode: .automatic))
        #expect(try await store.cachedSnapshot(for: id) == nil)
        let gate = AsyncTestGate()
        let job = Task { try await store.capture(id, kind: .watchSnapshot, generation: 0) {
            await gate.wait()
            return image
        } }
        await gate.waitUntilEntered()
        let caches = CacheMaintenanceService.PlaylistCaches(guide: .init(measure: { 0 }, clear: {}), snapshots: store)
        #expect(try await caches.sizes().playlistPreviewSnapshots > 0)
        var events = await store.changes().makeAsyncIterator()
        _ = await events.next()
        let purge = Task { try await caches.purgeAndMeasure() }
        if case .settings(let paused) = await events.next() { #expect(paused.paused) }
        else { Issue.record("missing pause") }
        await gate.release()
        await #expect(throws: CancellationError.self) { _ = try await job.value }
        #expect(try await purge.value.total == 0)
        #expect(try await store.capture(id, kind: .watchSnapshot, generation: 0) { image } == false)
    }

    @Test func revokedExternalPermissionDropsVisibleAndLatePosters() {
        let now = Date.now
        let interval = DateInterval(start: now - 5, duration: 60)
        let enabled = PreviewSettingsState(settings: .init(allowExternalPosterDomains: true), purgeGeneration: 0, paused: false)
        let disabled = PreviewSettingsState(settings: .init(), purgeGeneration: 0, paused: false)
        var cover = PlaylistCoverState(identity: f.identity())
        let token = cover.subscription
        let poster = PreviewCandidate(level: .programmePoster, identity: f.identity(), reference: "art", capturedAt: now,
                                      programme: interval, pixels: .init(width: 640, height: 360), isExternalPoster: true)
        #expect(cover.selection(enabled, current: interval, receiving: poster, subscription: token).level == .programmePoster)
        #expect(cover.selection(disabled, current: interval).level == .logo)
        #expect(cover.selection(disabled, current: interval, receiving: poster, subscription: token).level == .logo)
    }

    @Test func lateLowerLevelsCannotReplaceVisibleHigherLevel() {
        var cover = PlaylistCoverState(identity: f.identity())
        let now = Date.now
        let interval = DateInterval(start: now - 5, duration: 60)
        let enabled = PreviewSettingsState(settings: .init(liveStreamPreviewMode: .automatic), purgeGeneration: 1, paused: false)
        #expect(cover.selection(enabled, current: interval).level == .logo)
        let subscription = cover.subscription
        for level in [CoverLevel.watchedSnapshot, .programmePoster, .networkFrame] {
            let item = PreviewCandidate(level: level, identity: f.identity(), reference: "image", capturedAt: now,
                                        programme: interval, pixels: .init(width: 640, height: 360), purgeGeneration: 1)
            #expect(cover.selection(enabled, current: interval, receiving: item, subscription: subscription).level == .watchedSnapshot)
        }
        let purged = PreviewSettingsState(settings: .init(), purgeGeneration: 2, paused: false)
        #expect(cover.selection(purged, current: interval).level == .logo)
    }
}
