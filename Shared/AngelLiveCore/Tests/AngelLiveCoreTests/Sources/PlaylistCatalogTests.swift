import Foundation
import Testing
@testable import AngelLiveCore

struct PlaylistCatalogTests {
    static let text = """
    #EXTM3U URL-TVG="https://guide.example.invalid/a?q=x,y, https://guide.example.invalid/b" x-tvg-url='https://guide.example.invalid/c' tvg-url=https://guide.example.invalid/d url-tvg="" catchup='future' catchup-source='token/{start}' catchup-days=3
    #EXTINF:-1 tvg-name='Alias, One' tvg-id='001' tvg-chno="007" group-title="Group" url-tvg='https://ignored.example.invalid',Channel, One
    https://a.example.invalid/one
    #EXTINF:-1 tvg-logo=https://image.example.invalid/a tvg-id="002" catchup-source="other" group-title=Group,Channel, One
    https://a.example.invalid/one
    #EXTINF:-1 group-title=Group catchup=off tvg-id=001,Channel, One
    https://a.example.invalid/two
    #EXTINF:-1 tvg-name='Alias' catchup-days="-5",
    https://a.example.invalid/three
    """

    @Test func orderedAttributesAndLinePrivacy() throws {
        let list = try M3UPlaylistParser.parse(text: Self.text)
        #expect(list.guideCandidates.map(\.address) == [
            "https://guide.example.invalid/a?q=x,y", "https://guide.example.invalid/b",
            "https://guide.example.invalid/c", "https://guide.example.invalid/d", ""
        ])
        #expect(list.guideCandidates.last?.host == nil)
        #expect(list.channels.count == 2)
        let first = list.channels[0]
        #expect(first.tvgName == "Alias, One")
        #expect(first.channelNumber == "007")
        #expect(first.tvgID == nil && first.guide.hasConflictingIDs)
        #expect(first.logo == "https://image.example.invalid/a")
        #expect(first.lines.count == 2)
        #expect(first.lines[0].lineMetadata?.catchup?.templateRef == "token/{start}")
        #expect(first.lines[0].lineMetadata?.catchup?.supportState == .metadataOnly)
        #expect(first.lines[1].lineMetadata?.catchup?.supportState == .disabled)
        #expect(first.lines[1].lineMetadata?.catchup?.templateRef == nil)
        #expect(list.channels[1].name == "Alias")
        #expect(list.channels[1].lines[0].lineMetadata?.catchup?.days == nil)
        let payload = PlaylistPlatformService.roomPayload(first)
        #expect(payload["roomTitle"] as? String == "Channel, One")
        #expect(payload["userName"] as? String == "Group")
        #expect(payload["roomId"] as? String == PlaylistPlatformService.stableHash("Group|Channel, One"))
        #expect(payload.count == 7)
    }

    @Test func diskReplayAndRevision() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let harness = PlaylistPlatformServiceTests.Harness()
        let instance = try harness.addInstance()
        harness.fetcher.set(instance.sourceURL, Self.text)
        func service() -> PlaylistPlatformService {
            PlaylistPlatformService(store: harness.store, fetcher: harness.fetcher, cacheDirectory: directory)
        }
        let first = service()
        let preview = try await first.preview(sourceURL: instance.sourceURL)
        #expect(preview.guideCandidates.count == 5)
        var events = await first.catalogChanges().makeAsyncIterator()
        await first.seed(preview, for: instance)
        guard case let .published(seeded) = await events.next() else { Issue.record("Missing seed"); return }
        let second = service()
        var replay = await second.catalogChanges().makeAsyncIterator()
        let disk = await second.cachedCatalog(instanceID: instance.id)
        guard case let .published(loaded) = await replay.next() else { Issue.record("Missing replay"); return }
        #expect(loaded == disk)
        #expect(loaded.channels == seeded.channels)
        #expect(loaded.revision != seeded.revision)
        #expect(harness.fetcher.requestCount(instance.sourceURL) == 1)
        harness.fetcher.set(instance.sourceURL, Self.text.replacingOccurrences(of: "Alias", with: "Updated"))
        try await first.refresh(instanceID: instance.id)
        guard case let .published(new) = await events.next() else { Issue.record("Missing update"); return }
        #expect(new.revision != seeded.revision && new.channels != seeded.channels)
        _ = try harness.store.update(id: instance.id, name: "fixture", iconURL: nil,
                                     sourceURL: "https://source-b.example.invalid/list")
        #expect(await first.cachedCatalog(instanceID: instance.id) == nil)
        await first.removeCache(instanceID: instance.id)
        guard case let .removed(id) = await events.next() else { Issue.record("Missing removal"); return }
        #expect(id == instance.id)
    }

    @Test func stableHashCollisionBlocksBothIdentities() throws {
        let list = try M3UPlaylistParser.parse(text: """
        #EXTM3U
        #EXTINF:-1 group-title='A|B',C
        https://example.invalid/a
        #EXTINF:-1 group-title='A',B|C
        https://example.invalid/b
        """)
        let instance = try PlaylistPlatformServiceTests.Harness().addInstance()
        let catalog = PlaylistCatalogSnapshot(instance: instance, playlist: list)
        #expect(catalog.channels.count == 2)
        #expect(catalog.channels.allSatisfy { $0.identityCollision })
    }
}
