import AngelLiveCore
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
        #expect(model.programmes == [live])
        await model.observe()
        #expect(model.programmes == [live] && model.hasCurrent)
        #expect(live.brief.isEmpty)
        model.day = 1
        await model.observe()
        #expect(model.programmes == [tomorrow])
        model.day = -1
        await model.observe()
        #expect(model.phase == .empty)
        model.day = 0
        #expect(model.phase == .ready && model.programmes == [live])
    }

    @Test func noRoutineLiveBadge() {
        for value in [nil, "直播中", "  ", "名称 4K"] {
            #expect(PlaylistCardGuide.badge(quality: value, offline: false) == nil)
        }
        #expect(PlaylistCardGuide.badge(quality: " 4k hdr ", offline: false) == "4K HDR")
        #expect(PlaylistCardGuide.badge(quality: "HD", offline: true) == "离线")
    }

    @Test func sourceLabelLeavesTruncationToLayout() {
        let paths = ["/epg/daily.xml.gz", "/a/b/data", "/" + String(repeating: "a", count: 80) + ".xml"]
        for path in paths {
            let expected = "guide.example.invalid" + path
            let source = ManualGuideSource(address: "https://" + expected + "?q=demo#part").candidate
            #expect(source.displayName == expected)
            #expect(!source.displayName.contains("…") && !source.displayName.contains("..."))
            #expect(source.description == "guide.example.invalid")
        }
    }

    @Test @MainActor func initialDayAndSeparatorPlacement() {
        let midnight = Calendar.current.startOfDay(for: now)
        let past = PlaylistProgramme(start: midnight - 60, end: midnight, title: "前日")
        let rows = (-2...2).map { index in
            let start = now + Double(index) * 1800 - 600
            return PlaylistProgramme(start: start, end: start + 1800, title: "节目")
        }
        let model = PlaylistTimelineModel(snapshot: .init(phase: .ready, programmes: [past] + rows, now: now))
        #expect(model.programmes == rows)
        let layout = PlaylistGuideLayout(programmes: model.programmes, day: 0, now: now)
        #expect(layout.current == rows[2].id && layout.previous == rows[1].id)
        #expect(rows.map { layout.showsSeparator(after: $0.id) } == [true, false, false, true, false])
        #expect(layout.bottomInset(viewportHeight: 700) >= 700 * 0.66 - 2 * 52 - 0.001)
        let other = PlaylistGuideLayout(programmes: rows, day: 1, now: now)
        #expect(other.current == nil && other.previous == nil)
        #expect(rows.map { other.showsSeparator(after: $0.id) } == [true, true, true, true, false])
        let first = PlaylistGuideLayout(programmes: [rows[2]], day: 0, now: now)
        #expect(first.previous == nil && !first.showsSeparator(after: rows[2].id))
        #expect(abs(first.topInset(viewportHeight: 500, drawer: false) - 170) < 0.001)
        #expect(abs(first.bottomInset(viewportHeight: 500) - 330) < 0.001)
        #expect(layout.topInset(viewportHeight: 298, drawer: true) == 12)
        #expect(other.topInset(viewportHeight: 600, drawer: false) == 2)
        #expect(other.bottomInset(viewportHeight: 600) == 20)
    }

    @Test func drawerUsesPhysicalInsetsOnce() {
        #expect(PlaylistGuideLayout.anchorY == 0.34)
        #expect(PlaylistGuideLayout.sidebarWidth == 360)
        for (trailing, top, bottom): (CGFloat, CGFloat, CGFloat) in [(62, 0, 20), (0, 0, 0), (8, 24, 20)] {
            let safe = CGSize(width: 956 - 2 * trailing, height: 440 - top - bottom)
            let frame = PlaylistGuideLayout.drawerFrame(safeSize: safe, top: top, bottom: bottom, trailing: trailing)
            #expect(frame.width == 368 && frame.height == 408)
            #expect(frame.minY + top == 16 && frame.maxY + top == 424)
            #expect(956 - trailing - frame.maxX == max(trailing, 16))
        }
    }
}
