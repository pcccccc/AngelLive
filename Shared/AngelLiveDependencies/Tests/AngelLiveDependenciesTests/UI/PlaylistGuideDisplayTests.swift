import Foundation
import Testing
@testable import AngelLiveDependencies

struct PlaylistGuideDisplayTests {
    let now = Calendar.current.startOfDay(for: .now).addingTimeInterval(12 * 3600)

    @Test func cardStatesAndInvalidIntervals() {
        let current = PlaylistProgramme(start: now - 120, end: now + 120, title: "现在")
        let next = PlaylistProgramme(start: now + 120, end: now + 240, title: "下档")
        let live = PlaylistCardGuide(current: current, next: next, at: now)
        #expect(live.subtitle(group: "分组") == "现在")
        #expect(live.subtitle(group: "分组", showTimeRange: true) == current.timeRange + "  现在")
        #expect(live.progress == 0.5)
        #expect(live.spoken(group: "分组") == "正在播放：现在，进度百分之 50")
        let pending = PlaylistCardGuide(next: next, at: now)
        #expect(pending.subtitle(group: "分组") == "接下来 " + PlaylistProgramme.time(next.start) + " · 下档")
        #expect(pending.progress == nil)
        let tomorrow = PlaylistProgramme(start: now + 86400, end: nil, title: "明日")
        #expect(PlaylistCardGuide(next: tomorrow, at: now).subtitle(group: "分组") == "分组")
        for end: Date? in [nil, now - 1, now, now + 86400] {
            let value = PlaylistProgramme(start: now - 1, end: end, title: "时间")
            #expect(value.progress(at: now) == nil)
        }
        #expect(current.progress(at: current.start) == 0)
        #expect(current.progress(at: now + 120) == nil)
    }

    @Test @MainActor func timelineUsesCalendarDaysWithoutWriting() async {
        let live = PlaylistProgramme(start: now - 60, end: now + 60, title: "一", brief: "  ")
        let tomorrow = PlaylistProgramme(start: now + 86400, end: nil, title: "二")
        let model = PlaylistTimelineModel(snapshot: .init(phase: .ready, programmes: [live, tomorrow], now: now))
        await model.observe()
        #expect(model.programmes == [live] && model.hasCurrent)
        #expect(live.brief.isEmpty)
        model.day = 1
        await model.observe()
        #expect(model.programmes == [tomorrow])
        model.day = -1
        await model.observe()
        #expect(model.phase == .empty)
    }
}
