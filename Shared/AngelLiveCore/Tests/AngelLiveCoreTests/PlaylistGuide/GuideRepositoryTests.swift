import Foundation
import Testing
import CryptoKit
@testable import AngelLiveCore

actor GuideFeed: GuideDownloading {
    var history: [GuideValidators?] = []
    private var text: String
    private var gate: AsyncTestGate?
    private var revalidate = true

    init(_ text: String) { self.text = text }
    func respond(_ text: String, gate: AsyncTestGate? = nil) {
        self.text = text
        self.gate = gate
        revalidate = false
    }

    func fetch(url: URL, validators: GuideValidators?, file: URL, automatic: Bool) async throws -> GuideResponse {
        history.append(validators)
        if let gate { await gate.wait() }
        if validators != nil, revalidate { return .notModified(.init(etag: "second")) }
        try Data(text.utf8).write(to: file)
        return .downloaded(.init(etag: "first", modified: "fixture-time"))
    }
}

struct GuideHarness {
    let privacy = GuidePrivacy(secret: SymmetricKey(size: .bits256), owner: "fixture")
    let instance = PlaylistInstance(name: "fixture", iconURL: nil, sourceURL: "https://example.invalid/list")
    let url = "https://guide.example.invalid/data?q=a%2Cb"
    let date = Date(timeIntervalSince1970: 86400)

    func registry(_ attributes: [String], other: PlaylistInstance? = nil) throws -> GuideSourceRegistry {
        let item = other ?? instance
        let list = try M3UPlaylistParser.parse(text: "#EXTM3U url-tvg='\(url)'\n" + attributes.enumerated().map {
            "#EXTINF:-1 \($0.element),Channel \($0.offset)\nhttps://example.invalid/\($0.offset)"
        }.joined(separator: "\n"))
        let catalog = PlaylistCatalogSnapshot(instance: item, playlist: list)
        var settings = GuideSettings(instance: item)
        settings.enabled = true
        settings.automatic[catalog.candidates[0].reference] = true
        var registry = GuideSourceRegistry(privacy: privacy)
        registry.include(catalog, settings: settings)
        return registry
    }

    func source(_ attributes: [String] = ["tvg-id=a"]) throws -> GuideSource {
        try #require(registry(attributes).sources.values.first)
    }

    func key(_ source: GuideSource, _ index: Int = 0) -> ChannelKey {
        .init(scope: privacy.scope, instanceID: instance.id, roomID: source.members[instance.id]!.catalog.channels[index].roomID)
    }

    static let xml = """
    <tv>
    <channel id="a"><display-name>Alpha</display-name><icon src="https://image.example.invalid/logo"/></channel>
    <channel id="b"><display-name>Beta</display-name></channel>
    <programme channel="a" start="19700101234000" stop="19700102004000"><title>Old</title></programme>
    <programme channel="a" start="19700102002000"><title>Gap candidate</title></programme>
    <programme channel="a" start="19700102002000" stop="19700102010000"><title>New</title></programme>
    <programme channel="a" start="19700102020000"><title>Missing end</title></programme>
    <programme channel="a" start="19700102030000"><title>Unknown</title></programme>
    <programme channel="a" start="19700102120000"><title>Last</title></programme>
    <programme channel="b" start="19700102000000" stop="19700102010000"><title>Other</title></programme>
    </tv>
    """
}

struct GuideRepositoryTests {
    let h = GuideHarness()

    @Test func publishQueryAndPlan() async throws {
        let root = try GuideFixture.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let feed = GuideFeed(GuideHarness.xml)
        let service = GuideRepository(directory: root, download: feed)
        let s = try h.source()
        let key = h.key(s)
        try await service.replace([s.key: s])
        var events = await service.changes().makeAsyncIterator()
        try await service.refresh(sourceKey: s.key, at: h.date)
        #expect(await events.next() == .status(sourceKey: s.key))
        #expect(await events.next() == .status(sourceKey: s.key))
        let value = try #require(await service.nowNext(keys: [key], at: h.date)[key])
        #expect(await events.next() == .published(sourceKey: s.key, generation: value.generation))
        #expect(value.current?.title == "Old")
        #expect(value.current?.endKind == .clipped)
        #expect(value.next?.title == "New")
        #expect(value.logoReference?.contains("image.example.invalid") == false)
        #expect(try await service.channelLogoURL(for: value) == nil)
        let url = try await service.channelLogoURL(for: value, allowExternalHost: true)
        #expect(url?.absoluteString == "https://image.example.invalid/logo")
        #expect(value.current?.progress(at: h.date) == 0.5)
        #expect(value.current?.remainingMinutes(at: h.date) == 20)
        let tick = GuideClock.next(visible: [key: value], after: h.date + 1199)
        #expect(tick?.date == h.date + 1200 && tick?.reread == [key])
        #expect(GuideClock.next(visible: [:], after: h.date) == nil)
        let later = try await service.nowNext(keys: [key], at: h.date + 1200)
        #expect(later[key]?.current?.title == "New")
        let empty = try await service.nowNext(keys: [key], at: h.date + 3600)
        #expect(empty[key]?.current == nil && empty[key]?.next?.title == "Missing end")
        let unknown = try await service.nowNext(keys: [key], at: h.date + 3 * 3600)
        #expect(unknown[key]?.current == nil)
        let day = DateInterval(start: h.date, duration: 86400)
        let page = try await service.schedule(key: key, interval: day)
        #expect(page.programmes.map(\.endKind) == [.clipped, .explicit, .inferred, .unknown, .unknown])
        #expect(page.programmes.first?.startUTC == 85200)
        let status = try #require(await service.sourceStatus(instanceID: h.instance.id).first)
        #expect(status.matched == 1 && status.programmeCount == 5)
        let summary = try await service.summary(instanceID: h.instance.id)
        #expect(summary.matched == 1 && summary.programmes == 5 && summary.lastUpdate == h.date)
        #expect(await service.channelKeys(for: [key.instanceID: [key.roomID, "absent"]]) == [key])
        let candidate = ManualGuideSource(address: "https://guide.example.invalid/private/feed.xml.gz?q=hidden").candidate
        #expect(candidate.displayName == "guide.example.invalid/private/feed.xml.gz")
        #expect(status.reference == PlaylistGuideCandidate(h.url).reference)
        let db = try GuideDatabase(root.appendingPathComponent("guide.sqlite"), readOnly: true)
        for sql in [GuideQueries.current, GuideQueries.next, GuideQueries.prior, GuideQueries.day] {
            var plan: [String] = []
            try db.statement("EXPLAIN QUERY PLAN " + sql).each(Array(repeating: .number(1), count: sql == GuideQueries.day ? 6 : 4)) {
                plan.append($0.string(3) ?? "")
            }
            print("GUIDE_PLAN", plan)
            #expect(plan.contains { $0.contains("SEARCH programme USING PRIMARY KEY") })
            #expect(!plan.contains { $0.contains("SCAN") || $0.contains("TEMP") })
        }
        try await service.replace([:])
        #expect(try await service.channelLogoURL(for: value, allowExternalHost: true) == nil)
    }

    @Test func summaryKeepsWinningSourceAndCountsSharedScheduleOnlyOnce() async throws {
        let dir = try GuideFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let feed = GuideFeed(GuideHarness.xml)
        let service = GuideRepository(directory: dir, download: feed)
        let first = try h.source(["tvg-id=a", "tvg-name=Alpha", "tvg-id=b"])
        let catalog = try #require(first.members[h.instance.id]?.catalog)
        var settings = GuideSettings(instance: h.instance)
        settings.enabled = true
        settings.manual = [ManualGuideSource(address: h.url),
                           ManualGuideSource(address: "https://guide.example.invalid/other.xml")]
        var registry = GuideSourceRegistry(privacy: h.privacy)
        registry.include(catalog, settings: settings)
        try await service.replace(registry.sources)
        for source in registry.sources.values {
            try await service.refresh(sourceKey: source.key, at: h.date)
        }
        let summary = try await service.summary(instanceID: h.instance.id)
        #expect(summary.sources.map(\.matched) == [3, 3])
        #expect(summary.sources.map(\.programmeCount) == [6, 6])
        #expect(summary.matched == 3 && summary.programmes == 6 && summary.channelCount == 3)
        #expect(summary.sources.first?.reference == settings.manual.first?.reference)
    }

    @Test func validatorCoverageAndPurge() async throws {
        let root = try GuideFixture.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let feed = GuideFeed(GuideHarness.xml)
        let service = GuideRepository(directory: root, download: feed)
        let one = try h.source()
        let two = try h.source(["tvg-id=a", "tvg-id=b"])
        try await service.replace([one.key: one])
        try await service.refresh(sourceKey: one.key, at: h.date)
        try await service.refresh(sourceKey: one.key, at: h.date + 60)
        let status = try #require(await service.sourceStatus(instanceID: h.instance.id).first)
        #expect(status.checkedAt == h.date + 60 && status.succeededAt == h.date)
        try await service.replace([two.key: two])
        try await service.refresh(sourceKey: two.key, at: h.date + 120)
        let key = h.key(two, 1)
        #expect(try await service.nowNext(keys: [key], at: h.date)[key]?.current?.title == "Other")
        try await service.replace([one.key: one])
        try await service.refresh(sourceKey: one.key, at: h.date + 180)
        #expect(try await service.nowNext(keys: [key], at: h.date).isEmpty)
        try await service.refresh(sourceKey: one.key, at: h.date + 86400)
        #expect(await service.cacheBytes() > 0)
        try await service.clearCache()
        #expect(await service.cacheBytes() == 0)
        try await service.refresh(sourceKey: one.key, at: h.date + 86401)
        let requests = await feed.history
        #expect(requests.map { $0?.etag } == [nil, "first", nil, "first", nil, nil])
        #expect(requests[1]?.modified == "fixture-time")
    }

    @Test func failureKeepsOldGenerationAndLateWritesStayCancelled() async throws {
        let dir = try GuideFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let feed = GuideFeed(GuideHarness.xml)
        let service = GuideRepository(directory: dir, download: feed)
        let source = try h.source()
        let key = h.key(source)
        try await service.replace([source.key: source])
        try await service.refresh(sourceKey: source.key, at: h.date)
        let baseline = try await service.nowNext(keys: [key], at: h.date)[key]
        await feed.respond("<tv><channel id='a'/><programme channel='a' start='bad'/></tv>")
        await #expect(throws: GuideIssue.emptyImport) { try await service.refresh(sourceKey: source.key, at: h.date) }
        let old = try await service.nowNext(keys: [key], at: h.date)[key]
        #expect(old?.generation == baseline?.generation && old?.stale == true)
        let gate = AsyncTestGate()
        await feed.respond(GuideHarness.xml, gate: gate)
        let job = Task { try await service.refresh(sourceKey: source.key, at: h.date) }
        await gate.waitUntilEntered()
        #expect(try await service.nowNext(keys: [key], at: h.date)[key]?.current?.title == "Old")
        await service.cancel(sourceKey: source.key)
        await gate.release()
        await #expect(throws: CancellationError.self) { try await job.value }
        try await service.replace([:])
        #expect(try await service.nowNext(keys: [key], at: h.date).isEmpty)
    }

    @Test func lateDeclarationsAndMissingDirectory() async throws {
        let dir = try GuideFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let body = "<programme start='19700102000000' stop='19700102010000' channel='a'><title>A</title></programme>"
        let feed = GuideFeed("<tv>" + body + "</tv>")
        let service = GuideRepository(directory: dir, download: feed)
        let source = try h.source(["tvg-id=a", "tvg-name=Alpha"])
        let keys = [h.key(source), h.key(source, 1)]
        try await service.replace([source.key: source])
        try await service.refresh(sourceKey: source.key, at: h.date)
        let first = try await service.nowNext(keys: keys, at: h.date)
        #expect(first[keys[0]]?.current?.title == "A" && first[keys[1]]?.match == .unmatched)
        await feed.respond("<tv>" + body + "<channel id='a'><display-name>Alpha</display-name></channel></tv>")
        try await service.refresh(sourceKey: source.key, at: h.date)
        let second = try await service.nowNext(keys: keys, at: h.date)
        #expect(second[keys[1]]?.current?.title == "A" && second[keys[1]]?.match == .name)
        try await service.clearCache()
    }

    @Test func strictGradesAndAmbiguity() async throws {
        let dir = try GuideFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let xml = """
        <tv>
        <channel id="a"><display-name>Alpha</display-name><display-name>News</display-name></channel>
        <channel id="b"><display-name>Beta</display-name><display-name>News</display-name></channel>
        <channel id="ID"><display-name>First</display-name></channel>
        <channel id="Id"><display-name>Second</display-name></channel>
        <channel id="dup"><display-name>X</display-name></channel>
        <channel id="dup"><display-name>Y</display-name></channel>
        </tv>
        """
        let repo = GuideRepository(directory: dir, download: GuideFeed(xml))
        let source = try h.source(["tvg-id=a", "tvg-id=B", "tvg-name=Ａｌｐｈａ", "tvg-name='Beta (HD)'",
                                   "tvg-name=News", "tvg-id=id", "tvg-id=dup", "tvg-name=Beta1", "tvg-name='Beta (en)'"])
        let keys = (0..<9).map { h.key(source, $0) }
        try await repo.replace([source.key: source])
        try await repo.refresh(sourceKey: source.key, at: h.date)
        let values = try await repo.nowNext(keys: keys, at: h.date)
        let grades = keys.compactMap { values[$0]?.match }
        #expect(grades == [.exactID, .normalizedID, .name, .qualitySuffix, .ambiguous, .ambiguous,
                           .ambiguous, .unmatched, .unmatched])
    }
}
