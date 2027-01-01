import AngelLiveCore
import Foundation
import Testing
@testable import AngelLiveDependencies

@MainActor
struct PlaylistGuideHostTests {
    @Test func scheduleSpacingAndRemainingTime() {
        let now = Date(timeIntervalSince1970: 50_000)
        let live = PlaylistProgramme(start: now - 60, end: now + 61, title: "现播")
        let rows = [
            PlaylistProgramme(start: now - 200, end: live.start, title: "上一档"),
            live, PlaylistProgramme(start: now + 61, end: now + 180, title: "下一档")
        ]
        let layout = PlaylistGuideLayout(programmes: rows, day: 0, now: now)
        #expect(live.remaining(at: now) == "剩余 2 分钟")
        #expect(live.remaining(at: now + 1) == "剩余 1 分钟")
        #expect(live.remaining(at: now + 2) == "即将结束")
        #expect(live.remaining(at: now + 61).isEmpty)
        #expect(!layout.showsSeparator(after: rows[0].id))
        for height: CGFloat in [44, 100] {
            let top = layout.topInset(viewportHeight: 800, drawer: height > 44, rowHeight: height)
            let bottom = layout.bottomInset(viewportHeight: 800, rowHeight: height)
            #expect(abs(top + height - 272) < 0.01)
            #expect(abs(bottom + height - 528) < 0.01)
        }
    }

    @Test func editingKeepsDisabledSourcesAndMovesPriority() throws {
        let draft = PlaylistGuideDraft()
        #expect(draft.frequency == .twelveHours)
        #expect(GuideFrequency.allCases.map(\.guideTitle) == ["手动", "每 6 小时", "每 12 小时", "每日"])
        draft.enabled = true
        for suffix in ["one", "two", "one"] {
            draft.begin()
            draft.address = "https://guide.example.invalid/\(suffix).xml"
            draft.applyAddress()
        }
        #expect(draft.error != nil)
        draft.cancelEditor()
        #expect(draft.customRows.count == 2)
        let first = try #require(draft.customRows.first)
        let second = try #require(draft.customRows.last)
        #expect(draft.neighbor(of: first, offset: -1) == nil)
        #expect(draft.neighbor(of: first, offset: 1) == second.id)
        draft.toggle(first)
        draft.move(first.id, to: second.id)
        draft.enabled = false
        #expect(draft.customRows.map(\.id) == [second.id, first.id])
        draft.enabled = true
        #expect(!draft.selected(draft.customRows[1]))
        draft.begin(second)
        draft.address = "https://guide.example.invalid/revised.xml"
        draft.applyAddress()
        #expect(draft.customRows.first?.candidate.displayName == "guide.example.invalid/revised.xml")
        draft.delete(first.id)
        #expect(draft.manual.count == 1)
    }

    #if DEBUG
    @Test func demoUsesProductionPaletteAndSchedule() throws {
        let data = PlaylistGuideDemoFixtures()
        let rows = data.channels
        #expect(rows.count == 6)
        let palettes = rows.map { $0.artwork?.palette }
        #expect(try #require(palettes[0]).foregroundLuminance > 0.68)
        #expect(try #require(palettes[1]).foregroundLuminance < 0.26)
        #expect(try #require(palettes[2]).hasWhiteBackground)
        #expect(try #require(palettes[3]).trimmedAspectRatio > 2.60)
        #expect(rows[4].artwork == nil)
        #expect(try #require(palettes[5]).trimmedAspectRatio < 1.35)
        #expect(rows[0].guide.progress != nil)
        #expect(rows[1].guide.current == nil && rows[1].guide.next != nil)
        #expect(rows[5].guide.subtitle(group: rows[5].group) == rows[5].group)
        #expect(data.timeline(empty: true).phase == .unconfigured)
        let timeline = data.timeline()
        let current = try #require(timeline.programmes.first { $0.progress(at: timeline.now) != nil })
        #expect(current.timeRange == "19:30–20:00")
        #expect(!current.brief.isEmpty)
        let draft = PlaylistGuideDraft()
        PlaylistGuideDemoFixtures.populate(draft, now: data.now)
        #expect(draft.status(draft.automaticRows[0]).kind == .ready)
        #expect(draft.status(draft.customRows[1]).kind == .failed)
        #expect(draft.coverageTitle == "有效覆盖 156 / 168 个频道")
        #expect(draft.coverageDetail.hasSuffix("19:40"))
    }
    #endif
}
