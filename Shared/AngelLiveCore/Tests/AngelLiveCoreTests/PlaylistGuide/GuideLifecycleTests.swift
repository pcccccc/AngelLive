import Foundation
import Testing
@testable import AngelLiveCore

struct GuideLifecycleTests {
    let h = GuideHarness()

    @Test func consentNormalizationPriorityAndIsolation() throws {
        let playlist = try M3UPlaylistParser.parse(text: """
        #EXTM3U url-tvg='https://GUIDE.example.invalid:443/data?q=a%2Cb#fragment' tvg-url=https://other.example.invalid/item
        #EXTINF:-1 tvg-id=a,A
        https://stream.example.invalid/a
        """)
        let catalog = PlaylistCatalogSnapshot(instance: h.instance, playlist: playlist)
        let ref = try #require(catalog.candidates.first?.reference)
        var settings = GuideSettings(instance: h.instance)
        var registry = GuideSourceRegistry(privacy: h.privacy)
        settings.enabled = true
        registry.include(catalog, settings: settings)
        #expect(registry.sources.isEmpty)
        settings.automatic = [ref: true]
        settings.manual = [.init(address: h.url), .init(address: "https://guide.example.invalid/data?q=a,b")]
        settings.order = [settings.manual[1].reference, ref]
        registry.include(catalog, settings: settings)
        #expect(registry.sources.count == 2)
        let item = try #require(registry.sources.values.first { $0.url.absoluteString == h.url })
        #expect(item.members[h.instance.id]?.priority == 1)
        #expect(item.interval == 43200)
        for invalid in ["file:///fixture", "https://user:pass@example.invalid/a", "https://example.invalid/\n",
                        "not-an-address", "https://", "https://example.invalid:65536"] {
            #expect(PlaylistGuideCandidate.normalized(invalid) == nil)
        }
        let replacement = PlaylistInstance(id: h.instance.id, name: "new", iconURL: nil,
                                           sourceURL: "https://source-b.example.invalid/list")
        var changed = GuideSourceRegistry(privacy: h.privacy)
        changed.include(PlaylistCatalogSnapshot(instance: replacement, playlist: playlist), settings: settings)
        #expect(changed.sources.isEmpty)
    }

    @Test func sharedSourceAndLastReferenceRemoval() async throws {
        let dir = try GuideFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let other = PlaylistInstance(name: "other", iconURL: nil, sourceURL: "https://example.invalid/list-b")
        var registry = try h.registry(["tvg-id=a"])
        let firstOnly = registry.sources
        let second = try h.registry(["tvg-id=b"], other: other)
        let member = try #require(second.sources.values.first?.members[other.id])
        var settings = GuideSettings(instance: other)
        settings.enabled = true
        settings.manual = [.init(address: h.url)]
        settings.frequency = .sixHours
        registry.include(member.catalog, settings: settings)
        let s = try #require(registry.sources.values.first)
        #expect(registry.sources.count == 1 && s.members.count == 2 && s.interval == 21600)
        let feed = GuideFeed(GuideHarness.xml)
        let coordinator = GuideRefreshCoordinator(directory: dir, download: feed)
        try await coordinator.replace(registry.sources)
        let gate = AsyncTestGate()
        await feed.respond(GuideHarness.xml, gate: gate)
        let first = Task { try await coordinator.refresh(s.key, automatic: true, date: h.date) }
        await gate.waitUntilEntered()
        let joined = Task { try await coordinator.refresh(s.key, automatic: true, date: h.date) }
        await gate.release()
        try await first.value
        try await joined.value
        #expect(await feed.history.count == 1)
        let reader = GuideReader(directory: dir)
        let a = try await reader.status(instanceID: h.instance.id, sources: [s])
        let b = try await reader.status(instanceID: other.id, sources: [s])
        #expect(a.first?.programmeCount == 5)
        #expect(b.first?.programmeCount == 1)
        try await coordinator.replace(firstOnly)
        let after = try await reader.status(instanceID: h.instance.id, sources: Array(firstOnly.values))
        #expect(after.first?.shared == false && after.first?.programmeCount == 5)
        try await coordinator.replace([:])
        let db = try GuideDatabase(dir.appendingPathComponent("guide.sqlite"), readOnly: true)
        #expect(try db.scalar("SELECT count(*) FROM programme") == 0)
        #expect(try db.scalar("SELECT count(*) FROM source_state") == 0)
        await coordinator.stop()
        await reader.close()
    }

    @Test func coldStartReleasesOrphanedSource() async throws {
        let dir = try GuideFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = try h.source()
        let feed = GuideFeed(GuideHarness.xml)
        let first = GuideRefreshCoordinator(directory: dir, download: feed)
        try await first.replace([source.key: source])
        try await first.refresh(source.key, automatic: false, date: h.date)
        await first.stop()
        let restarted = GuideRefreshCoordinator(directory: dir, download: feed)
        try await restarted.replace([:])
        let db = try GuideDatabase(dir.appendingPathComponent("guide.sqlite"), readOnly: true)
        #expect(try db.scalar("SELECT count(*) FROM source_state") == 0)
        #expect(try db.scalar("SELECT count(*) FROM programme") == 0)
        #expect(try db.scalar("SELECT count(*) FROM import_run") == 0)
        await restarted.stop()
    }

    @Test func pagedSchedulesRejectOldCursorAndRecoverInterruptedImport() async throws {
        let dir = try GuideFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("input")
        try Data(GuideHarness.xml.utf8).write(to: file)
        let source = try h.source()
        let key = h.key(source)
        let day = DateInterval(start: h.date, duration: 86400)
        let reader = GuideReader(directory: dir)
        let writer = GuideIndexWriter(directory: dir)
        let first = try await writer.publish(file, source: source, retained: .required(at: h.date),
                                             validators: .init(etag: "opaque"), date: h.date,
                                             deadline: .now.advanced(by: .seconds(10)))
        let head = try await reader.schedule(key, interval: day, cursor: nil, sources: [source], pageSize: 2)
        let cursor = try #require(head.cursor)
        let page = try await reader.schedule(key, interval: day, cursor: cursor, sources: [source], pageSize: 2)
        #expect(page.programmes.map(\.title) == ["Missing end", "Unknown"])
        await writer.close()
        let db = try GuideDatabase(dir.appendingPathComponent("guide.sqlite"))
        let importer = GuideImporter(db: db, source: source, window: .required(at: h.date),
                                     directory: dir, deadline: .now.advanced(by: .seconds(10)))
        _ = try importer.stage(file)
        #expect(try db.scalar("SELECT count(*) FROM import_run") == 2)
        let snapshot = try await reader.nowNext([key], date: h.date, sources: [source], failed: [])
        #expect(snapshot[key]?.generation == first.0)
        let state = try await writer.state(source, required: .required(at: h.date))
        #expect(state?.validators?.etag == "opaque")
        #expect(try db.scalar("SELECT count(*) FROM import_run") == 1)
        _ = try await writer.publish(file, source: source, retained: .required(at: h.date),
                                     validators: .init(), date: h.date, deadline: .now.advanced(by: .seconds(10)))
        await #expect(throws: GuideIssue.obsolete) {
            try await reader.schedule(key, interval: day, cursor: cursor, sources: [source])
        }
        await reader.close()
        await writer.close()
    }
}
