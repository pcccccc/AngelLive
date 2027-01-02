import AngelLiveCore
import Foundation
import Testing
@testable import AngelLiveDependencies

@MainActor
struct PlaylistPreviewHostTests {
    @Test func railOnlyWhereContentNeedsIt() {
        let heights: [(PlaylistCoverSize, CGFloat)] = [
            (.standard, 24), (.compact, 18), (.desktop, 24),
            (.television, 38), (.switcher, 16), (.televisionSwitcher, 28)
        ]
        for (size, height) in heights {
            #expect(size.railHeight(progress: nil, badge: false) == 0)
            #expect(size.railHeight(progress: .nan, badge: false) == 0)
            #expect(size.railHeight(progress: 0, badge: false) == height)
            #expect(size.railHeight(progress: 0.7, badge: true) == ([.standard, .desktop].contains(size) ? 36 : height))
            if size.switcher { #expect(size.railHeight(progress: nil, badge: true) == 0) }
        }
    }

    @Test func posterSafeCropEndpoints() {
        for w in [380, 444, 505] {
            #expect(!PlaylistPosterGeometry.needsBackdrop(.init(width: w, height: 250)))
        }
        for w in [350, 379, 506, 525] {
            #expect(PlaylistPosterGeometry.needsBackdrop(.init(width: w, height: 250)))
        }
    }

    @Test func clippedAreaAndMotion() {
        let rect = CGRect(x: 0, y: 0, width: 100, height: 100)
        #expect(PlaylistCellViewport(frame: rect, viewport: rect.offsetBy(dx: 40, dy: 0)).fraction == 0.6)
        #expect(PlaylistCellViewport(frame: rect, viewport: rect.offsetBy(dx: 40, dy: 1)).fraction < 0.6)
        #expect(PlaylistCellViewport(frame: rect, viewport: rect, scrolling: true).fraction == 0)
        #expect(PlaylistCellViewport(frame: .zero, viewport: rect).fraction == 0)
    }

    #if DEBUG
    @Test func datesFollowChannelBindingEvenOnDaysWithoutProgrammes() {
        let data = PlaylistGuideDemoFixtures()
        #expect(!data.timeline(empty: true).showsDates)
        #expect(data.bindingTimeline(scene: "timeline-rebind").showsDates)
        #expect(data.bindingTimeline(scene: "binding-picker").showsDates)
        let muted = data.bindingTimeline(scene: "unbound-empty")
        #expect(!muted.showsDates)
        muted.picker.choose(.automatic)
        #expect(muted.showsDates)
        let missing = data.bindingTimeline(scene: "unmatched-empty")
        #expect(!missing.showsDates)
        missing.picker.choose(missing.picker.samples[0].choice)
        #expect(missing.showsDates)
        let bound = PlaylistTimelineModel(snapshot: .init(phase: .ready, programmes: [], now: data.now))
        #expect(bound.phase == .empty && bound.showsDates)
        let live = PlaylistTimelineModel(channel: .init(instanceID: UUID(), roomID: "room"))
        #expect(!live.showsDates)
        live.picker.chosen = .init(source: "source-a", xml: "channel-1")
        #expect(live.showsDates)
        live.picker.chosen = nil
        #expect(!live.showsDates)
    }

    @Test func portraitScheduleStartsOnWholeRowBelowFixedHeader() throws {
        let data = PlaylistGuideDemoFixtures()
        let timeline = data.bindingTimeline(scene: "timeline-rebind")
        let rows = timeline.programmes
        let layout = PlaylistGuideLayout(programmes: rows, day: 0, now: timeline.now)
        let first = try #require(layout.firstVisibleRow(in: rows, viewportHeight: 504.3))
        let live = try #require(layout.current)
        #expect(first == live - 3 * 1800)
        #expect(layout.firstVisibleRow(in: rows, viewportHeight: 100) == live)
        #expect(layout.firstVisibleRow(in: rows, viewportHeight: 0) == nil)
        #expect(layout.firstVisibleRow(in: [], viewportHeight: 504.3) == nil)
        let short = Array(rows.suffix(from: 6))
        let start = PlaylistGuideLayout(programmes: short, day: 0, now: timeline.now)
        #expect(start.firstVisibleRow(in: short, viewportHeight: 504.3) == nil)
        #expect(PosterGridMetrics.pageMargin(for: 413.9) == 16)
        #expect(PosterGridMetrics.pageMargin(for: 414) == 20)
        #expect(PosterGridMetrics.pageMargin(for: 440) == 20)
    }

    @Test func fourLayersUseMemoryOnly() {
        let data = PlaylistGuideDemoFixtures(mixed: true)
        #expect(data.channels.map { $0.photo?.candidate.level ?? .logo } ==
            [.watchedSnapshot, .networkFrame, .programmePoster, .logo])
        #expect(data.channels.prefix(3).allSatisfy { $0.guide.progress != nil })
        #expect(data.channels[3].guide.current == nil && data.channels[3].guide.next != nil)
        #expect(data.channels[2].photo?.soft == true)
        #expect(data.channels.allSatisfy { $0.artwork != nil })
    }

    @Test func pickerFilteringAndBindingModes() async throws {
        let data = PlaylistGuideDemoFixtures()
        let picker = data.bindingTimeline(scene: "binding-picker").picker
        #expect(picker.presented && picker.manual && picker.query.isEmpty)
        await picker.load(picker.search)
        #expect(picker.recommended.count == 3)
        #expect(picker.total == 24 && picker.results.count == 21)
        #expect(picker.resultsTitle == "其他节目单频道 (21)")
        let visible = picker.recommended + picker.results
        #expect(Set(visible.map(\.id)) == Set(picker.samples.map(\.id)))
        #expect(visible.filter { $0.id == picker.chosen }.count == 1)
        #expect(Set(picker.recommended.map(\.id)).isDisjoint(with: picker.results.map(\.id)))
        picker.appendPage(picker.recommended + picker.results)
        #expect(picker.recommended + picker.results == visible)
        picker.source = "source-b"
        picker.query = "CHANNEL-0"
        await picker.load(picker.search)
        #expect(picker.recommended.isEmpty && !picker.results.isEmpty)
        #expect(picker.resultsTitle == "搜索结果")
        #expect(picker.results.allSatisfy { $0.id.source == "source-b" && $0.id.xml.hasPrefix("channel-0") })
        let value = try #require(picker.results.last)
        picker.choose(value.choice)
        #expect(picker.chosen == value.id && picker.feedback == 1)
        try await Task.sleep(for: .milliseconds(250))
        #expect(!picker.presented)
        let stale = data.bindingTimeline(scene: "timeline-rebind").picker
        #expect(stale.manual && stale.warning != nil)
        let muted = data.bindingTimeline(scene: "unbound-empty")
        #expect(muted.picker.unbound && muted.picker.warning == nil && muted.phase == .empty)
        let unmatched = data.bindingTimeline(scene: "unmatched-empty")
        #expect(!unmatched.picker.unbound && unmatched.phase == .empty)
        unmatched.picker.choose(value.choice)
        #expect(unmatched.phase == .ready && unmatched.picker.manual)
        muted.picker.choose(.automatic)
        #expect(muted.phase == .ready && !muted.picker.unbound)
        stale.choose(.automatic)
        #expect(!stale.manual && stale.warning == nil)
    }

    @Test func recommendationsRankExactMatchesAcrossSourcesAndKeepDistinctSourceIDs() async {
        let picker = PlaylistGuideDemoFixtures().bindingTimeline(scene: "binding-picker").picker
        func item(_ source: String, _ xml: String, _ name: String, ambiguous: Bool = false)
            -> ChannelBindingPickerModel.Item {
            .init(id: .init(source: source, xml: xml), name: name, host: "guide.example.invalid",
                  preview: "", ambiguous: ambiguous)
        }
        let near = item("source-a", "a1", "综合频道 1 高清")
        let sameID = item("source-b", "a1", "体育频道 2")
        let exact = item("source-b", "b1", picker.name)
        let target = item("source-b", picker.tvgID, "文艺频道 5")
        let conflict = item("source-a", picker.tvgID, picker.name, ambiguous: true)
        picker.samples = [near, sameID, conflict, exact, target]
        await picker.load(picker.search)
        #expect(picker.recommended == [target, exact, near])
        #expect(picker.results == [sameID, conflict])
        picker.query = "a1"
        await picker.load(picker.search)
        #expect(picker.recommended.isEmpty && picker.results == [near, sameID])
        picker.source = "source-b"
        picker.query = ""
        await picker.load(picker.search)
        #expect(picker.recommended == [target, exact])
        #expect(picker.results == [sameID])
    }

    @Test func previewSettingsAndClearRemainIsolated() async {
        let store = PlaylistPreviewSettingsStore.inMemoryPreview()
        #expect(store.settings.liveStreamPreviewMode == .off && store.settings.saveWatchSnapshots)
        #expect(store.settings.useProgrammePosters && !store.settings.allowExternalPosterDomains)
        PreviewSettingField.posters.toggle(in: store)?.wrappedValue = false
        store.binding(\.liveStreamPreviewMode).wrappedValue = .wifiOnly
        #expect(!store.settings.useProgrammePosters && store.settings.liveStreamPreviewMode == .wifiOnly)
        #expect(!store.settings.allowExternalPosterDomains)
        let cache = PlaylistCacheSettings(samplePlaylist: 42_600_000, total: 110_000_000)
        #expect(cache.sizeLabel == "42.6 MB")
        #expect(cache.totalLabel == "110.0 MB")
        await cache.clear(all: false)
        #expect(cache.playlist == 0 && cache.total == 67_400_000)
        #expect(cache.sizeLabel == "0.0 MB" && cache.totalLabel == "67.4 MB")
        await cache.clear(all: true)
        #expect(cache.total == 0 && !cache.clearing)
        #expect(cache.totalLabel == "0.0 MB")
    }
    #endif
}
