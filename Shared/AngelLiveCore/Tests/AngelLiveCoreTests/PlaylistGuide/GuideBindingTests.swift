import Foundation
import Testing
@testable import AngelLiveCore

struct GuideBindingTests {
    let h = GuideHarness()

    @Test func duplicateSourceNamesKeepScheduleAndUnboundSurvivesPurge() async throws {
        let root = try GuideFixture.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = GuideRepository(directory: root, download: GuideFeed(GuideHarness.xml))
        let source = try h.source(["tvg-name=Alpha"])
        let key = h.key(source)
        let catalog = try #require(source.members[h.instance.id]?.catalog)
        var config = GuideSettings(instance: h.instance)
        config.enabled = true
        config.manual = [ManualGuideSource(address: h.url),
                         ManualGuideSource(address: "https://guide.example.invalid/extra.xml")]
        var registry = GuideSourceRegistry(privacy: h.privacy)
        registry.include(catalog, settings: config)
        try await repo.replace(registry.sources)
        for source in registry.sources.values { try await repo.refresh(sourceKey: source.key, at: h.date) }
        let match = try #require(await repo.nowNext(keys: [key], at: h.date)[key])
        #expect(match.current?.title == "Old" && match.isAmbiguous && match.reason == .ambiguous)
        try await repo.setChannelUnbound(key)
        try await repo.clearCache()
        #expect(await repo.savedBinding(for: key)?.choice == .unbound)
        #expect(await repo.savedBinding(for: key)?.reason == .unbound)
    }

    @Test func programmePosterRequiresCurrentAuthorizedSourceAndDomain() async throws {
        let dir = try GuideFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = GuideHarness.xml.replacingOccurrences(of: "<title>Old</title>", with:
            "<title>Old</title><icon src='https://art.example.invalid/poster'/>")
        let repo = GuideRepository(directory: dir, download: GuideFeed(input))
        let s = try h.source()
        let key = h.key(s)
        let identity = PreviewIdentity(key: key, sourceRevision: "source", contentRevision: "line")
        try await repo.replace([s.key: s])
        try await repo.refresh(sourceKey: s.key, at: h.date)
        let programme = try #require(await repo.nowNext(keys: [key], at: h.date)[key]?.current)
        let allowed = PlaylistPreviewSettings(allowExternalPosterDomains: true)
        #expect(try await repo.programmePosterRequest(for: identity, programme: programme,
                                                      settings: allowed, at: h.date)?.isExternal == true)
        #expect(try await repo.programmePosterURL(for: identity, programme: programme, settings: .init(), at: h.date) == nil)
        #expect(try await repo.programmePosterURL(for: identity, programme: programme, settings: allowed, at: h.date)?.path == "/poster")
        #expect(try await repo.programmePosterURL(for: identity, programme: programme, settings: allowed, at: h.date + 1200) == nil)
        try await repo.setChannelUnbound(key)
        #expect(try await repo.programmePosterURL(for: identity, programme: programme, settings: allowed, at: h.date) == nil)
    }

    @Test func searchByExactThenPrefixWithCursorAndIndexedPlan() async throws {
        let root = try GuideFixture.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let xml = GuideHarness.xml.replacingOccurrences(of: "<tv>", with: """
        <tv><channel id="ab"><display-name>Alphabet</display-name><display-name>Alpha Beta</display-name></channel>
        <channel id="alpha"><display-name>Other</display-name></channel>
        """)
        let repo = GuideRepository(directory: root, download: GuideFeed(xml))
        let s = try h.source()
        try await repo.replace([s.key: s])
        try await repo.refresh(sourceKey: s.key, at: h.date)
        let first = try await repo.searchChannels(instanceID: h.instance.id, sourceKey: s.key, query: "", limit: 1)
        #expect(first.total == 4 && first.channels.count == 1 && first.cursor != nil)
        let rest = try await repo.searchChannels(instanceID: h.instance.id, sourceKey: s.key, query: "", cursor: first.cursor)
        #expect(rest.total == nil && rest.channels.count == 3)
        var cursor: GuideChannelCursor?
        var results: [GuideChannelResult] = []
        repeat {
            let page = try await repo.searchChannels(instanceID: h.instance.id, sourceKey: s.key, query: "Ａlpha",
                                                     limit: 1, cursor: cursor, at: h.date)
            results += page.channels
            cursor = page.cursor
        } while cursor != nil && results.count < 8
        #expect(results.map(\.xmlChannelID) == ["alpha", "a", "ab"])
        #expect(results[1].displayName == "Alpha")
        #expect(results[1].logoRef != nil)
        #expect(results[1].current?.title == "Old" && results[1].next?.title == "New")
        let db = try GuideDatabase(root.appendingPathComponent("guide.sqlite"), readOnly: true)
        for exact in [true, false] {
            let sql = GuideQueries.channels(exact: exact)
            var plan: [String] = []
            try db.statement("EXPLAIN QUERY PLAN " + sql).each(Array(repeating: .number(1), count: 7)) {
                plan.append($0.string(3) ?? "")
            }
            print("CHANNEL_SEARCH_PLAN", exact, plan)
            #expect(plan.contains { $0.contains("SEARCH a USING PRIMARY KEY") && $0.contains("alias") })
            #expect(plan.contains { $0.contains("SEARCH d USING PRIMARY KEY") })
            #expect(plan.contains { $0.contains("USING COVERING INDEX alias_reverse") })
            #expect(!plan.contains { $0.contains("SCAN") || $0.contains("TEMP") })
        }
    }

    @Test func overrideReplaySurvivesCacheAndDoesNotFollowIntegerOrName() async throws {
        let root = try GuideFixture.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let feed = GuideFeed(GuideHarness.xml)
        let db = root.appendingPathComponent("cache")
        let config = root.appendingPathComponent("config")
        let repo = GuideRepository(directory: db, download: feed, bindingDirectory: config)
        let s = try h.source()
        let k = h.key(s)
        try await repo.replace([s.key: s])
        try await repo.refresh(sourceKey: s.key, at: h.date)
        var events = await repo.changes().makeAsyncIterator()
        try await repo.applyManualBinding(for: k, sourceKey: s.key, xmlChannelID: "b", at: h.date)
        #expect(await events.next() == .invalidated)
        #expect(await feed.history.count == 2)
        #expect(await feed.history.allSatisfy { $0 == nil })
        let value = try #require(await repo.nowNext(keys: [k], at: h.date)[k])
        #expect(value.current?.title == "Other" && value.isManual && !value.needsAttention)
        #expect(value.bindingRevision != nil && value.matchedXMLChannelID == "b")
        try await repo.clearCache()
        let again = GuideRepository(directory: db, download: feed, bindingDirectory: config)
        try await again.replace([s.key: s])
        try await again.refresh(sourceKey: s.key, at: h.date)
        #expect(try await again.nowNext(keys: [k], at: h.date)[k]?.current?.title == "Other")
        await feed.respond(GuideHarness.xml.replacingOccurrences(of: "\"b\"", with: "\"c\""))
        try await again.refresh(sourceKey: s.key, at: h.date)
        let lost = try #require(await again.nowNext(keys: [k], at: h.date)[k])
        #expect(lost.needsRebind && lost.stale && lost.current == nil && lost.xmlChannelID == nil)
        try await again.setChannelUnbound(k)
        let off = try #require(await again.nowNext(keys: [k], at: h.date)[k])
        #expect(off.reason == .unbound && off.current == nil && !off.needsAttention)
        try await again.clearManualBinding(for: k)
        let automatic = try #require(await again.nowNext(keys: [k], at: h.date)[k])
        #expect(!automatic.isManual && automatic.current?.title == "Old" && automatic.reason == .exactID)
        try await again.replace([:])
        await #expect(throws: GuideIssue.obsolete) {
            try await again.applyManualBinding(for: k, sourceKey: s.key, xmlChannelID: "b")
        }
        #expect(await feed.history.count == 4)
    }

    @Test func explicitSelectionAfterEvictionOrGenerationChangeRefreshesOnce() async throws {
        let root = try GuideFixture.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let s = try h.source()
        let k = h.key(s)
        let feed = GuideFeed(GuideHarness.xml)
        let repo = GuideRepository(directory: root, download: feed)
        try await repo.replace([s.key: s])
        try await repo.applyManualBinding(for: k, sourceKey: s.key, xmlChannelID: "b", at: h.date)
        #expect(try await repo.nowNext(keys: [k], at: h.date)[k]?.matchedXMLChannelID == "b")
        try await repo.applyManualBinding(for: k, sourceKey: s.key, xmlChannelID: "previous", at: h.date)
        let value = try #require(await repo.nowNext(keys: [k], at: h.date)[k])
        #expect(value.needsRebind && value.stale && value.matchedXMLChannelID == nil)
        #expect(await feed.history.count == 2)
        #expect(await feed.history.allSatisfy { $0 == nil })
        try await repo.refresh(sourceKey: s.key, at: h.date)
        #expect(await feed.history.count == 3)
        #expect(await feed.history[2] != nil)
    }

    @Test func tupleChangeAndNewSourceRequireExplicitRebind() async throws {
        let root = try GuideFixture.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let s = try h.source()
        let k = h.key(s)
        let feed = GuideFeed(GuideHarness.xml)
        let repo = GuideRepository(directory: root, download: feed)
        try await repo.replace([s.key: s])
        try await repo.refresh(sourceKey: s.key, at: h.date)
        try await repo.applyManualBinding(for: k, sourceKey: s.key, xmlChannelID: "a", at: h.date)
        #expect(await feed.history.count == 1)
        let edited = try h.source(["tvg-id=a group-title=changed"])
        try await repo.replace([edited.key: edited])
        try await repo.refresh(sourceKey: edited.key, at: h.date)
        let moved = h.key(edited)
        #expect(try await repo.staleBindings(instanceID: k.instanceID) == [k])
        #expect(try await repo.nowNext(keys: [moved], at: h.date)[moved]?.needsRebind == true)
        let new = PlaylistInstance(id: h.instance.id, name: "other", iconURL: nil, sourceURL: "https://example.invalid/new")
        let changed = try h.registry(["tvg-id=a"], other: new)
        try await repo.replace(changed.sources)
        try await repo.refresh(sourceKey: s.key, at: h.date)
        #expect(try await repo.nowNext(keys: [k], at: h.date)[k]?.needsRebind == true)
        try await repo.clearManualBinding(for: k)
        try await repo.replace([edited.key: edited])
        try await repo.refresh(sourceKey: edited.key, at: h.date)
        #expect(try await repo.staleBindings(instanceID: k.instanceID).isEmpty)
        #expect(try await repo.nowNext(keys: [moved], at: h.date)[moved]?.reason == .exactID)
    }

    @Test func conflictingIDsRequireManualChoiceAndDisabledSourceCannotStart() async throws {
        let root = try GuideFixture.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let s = try h.source(["tvg-name=shared"])
        let xml = GuideHarness.xml.replacingOccurrences(of: "</display-name>", with:
            "</display-name><display-name>shared</display-name>")
        let feed = GuideFeed(xml)
        let repo = GuideRepository(directory: root, download: feed)
        let k = h.key(s)
        try await repo.replace([s.key: s])
        try await repo.refresh(sourceKey: s.key, at: h.date)
        #expect(try await repo.nowNext(keys: [k], at: h.date)[k]?.isAmbiguous == true)
        await #expect(throws: GuideIssue.accessDenied) {
            try await repo.applyManualBinding(for: k, sourceKey: "disabled", xmlChannelID: "a")
        }
        #expect(await feed.history.count == 1)
        try await repo.applyManualBinding(for: k, sourceKey: s.key, xmlChannelID: "a", at: h.date)
        #expect(try await repo.nowNext(keys: [k], at: h.date)[k]?.current?.title == "Old")
        try await repo.clearManualBinding(for: k)
        #expect(try await repo.nowNext(keys: [k], at: h.date)[k]?.isAmbiguous == true)
    }
}
