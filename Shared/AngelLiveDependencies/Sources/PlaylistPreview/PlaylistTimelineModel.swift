import AngelLiveCore
import Foundation
import Observation

@MainActor @Observable
public final class PlaylistTimelineModel {
    public enum Phase: Equatable, Sendable { case loading, unconfigured, empty, ready }
    public struct Snapshot: Sendable {
        public let phase: Phase
        public let programmes: [PlaylistProgramme]
        public let now: Date

        public init(phase: Phase, programmes: [PlaylistProgramme], now: Date) {
            self.phase = phase
            self.programmes = programmes
            self.now = now
        }
    }

    public let picker: ChannelBindingPickerModel
    private var loadedPhase = Phase.loading
    private var awaitingMatch: Bool {
        #if DEBUG
        startsUnmatched && picker.feedback == 0
        #else
        false
        #endif
    }
    public var phase: Phase {
        awaitingMatch || picker.unbound ? .empty : loadedPhase
    }
    /// 关联由来源与原始 XML 频道标识决定。某天没有排期时仍允许切换日期。
    public var showsDates: Bool {
        guard phase != .unconfigured, !picker.unbound, !awaitingMatch else { return false }
        if let snapshot { return snapshot.phase == .ready }
        guard let match = picker.chosen else { return false }
        return !match.source.isEmpty && !match.xml.isEmpty
    }
    #if DEBUG
    var startsUnmatched = false
    #endif
    public private(set) var programmes: [PlaylistProgramme] = []
    public private(set) var now = Date.now
    public private(set) var refreshing = false
    public private(set) var sources: [GuideSourceStatus] = []
    public private(set) var hasCurrent = false
    public var day = 0 {
        didSet {
            guard oldValue != day else { return }
            requestID = UUID()
            loadedDay = nil
            if let snapshot { display(snapshot) }
            else {
                programmes = []
                loadedPhase = .loading
            }
        }
    }
    private let channel: PlaylistChannelID?
    private let snapshot: Snapshot?
    private var requestID = UUID()

    public init(channel: PlaylistChannelID) {
        picker = .init(channel: channel)
        self.channel = channel
        snapshot = nil
    }

    public init(snapshot: Snapshot) {
        picker = .init(channel: nil)
        self.snapshot = snapshot
        channel = nil
        now = snapshot.now
        display(snapshot)
    }

    // 首帧和切日必须直接交付单日数据，避免同一个现播 ID 在布局后大幅移位。
    private func display(_ snapshot: Snapshot) {
        guard let date = Calendar.current.date(byAdding: .day, value: day, to: snapshot.now),
              let interval = GuideWindow.day(containing: date) else {
            loadedPhase = .empty
            programmes = []
            return
        }
        programmes = snapshot.programmes.filter { item in
            item.start < interval.end && (item.end.map { $0 > interval.start } ?? (item.start >= interval.start))
        }
        loadedPhase = snapshot.phase == .ready && programmes.isEmpty ? .empty : snapshot.phase
        hasCurrent = snapshot.programmes.contains { $0.progress(at: snapshot.now) != nil }
    }

    /// 每个日期或前台周期只持有一份事件订阅。未切换日期时更新数据不重置滚动位置。
    public func observe() async {
        guard let channel else { return }
        let selected = day
        let id = UUID()
        requestID = id
        let events = await GuideRepository.shared.changes()
        guard !Task.isCancelled, id == requestID else { return }
        if selected != loadedDay { loadedPhase = .loading }
        let clock = Task { await self.tick(channel, id: id) }
        defer { clock.cancel() }
        await read(channel, id: id)
        for await _ in events {
            guard !Task.isCancelled, requestID == id else { return }
            await read(channel, id: id)
        }
    }

    private var loadedDay: Int?
    private var revision = UUID()

    private func read(_ channel: PlaylistChannelID, id: UUID) async {
        guard id == requestID, !Task.isCancelled else { return }
        let stamp = UUID()
        revision = stamp
        let date = Date.now
        let repo = GuideRepository.shared
        do {
            let statuses = try await repo.sourceStatus(instanceID: channel.instanceID)
            var rows: [PlaylistProgramme] = []
            var live = false
            let key = await repo.channelKey(instanceID: channel.instanceID, roomID: channel.roomID)
            var value: GuideNowNext?
            var saved: BindingDiagnostics?
            if let key,
               let target = Calendar.autoupdatingCurrent.date(byAdding: .day, value: day, to: date),
               let interval = GuideWindow.day(containing: target) {
                value = try await repo.nowNext(keys: [key], at: date)[key]
                if value == nil { saved = await repo.savedBinding(for: key) }
                var cursor: GuideCursor?
                repeat {
                    try Task.checkCancellation()
                    let page = try await repo.schedule(key: key, interval: interval, cursor: cursor)
                    rows += page.programmes.map(PlaylistProgramme.init)
                    cursor = page.cursor
                } while cursor != nil
                if day == 0 {
                    live = rows.contains { $0.progress(at: date) != nil }
                } else {
                    live = value?.current != nil
                }
            }
            guard !Task.isCancelled, id == requestID, revision == stamp else { return }
            loadedDay = day
            picker.sync(key: key, binding: value, saved: saved, statuses: statuses)
            sources = statuses
            hasCurrent = live
            programmes = rows
            now = date
            if !rows.isEmpty { loadedPhase = .ready }
            else if statuses.isEmpty { loadedPhase = .unconfigured }
            else if statuses.contains(where: { $0.phase == .downloading || $0.phase == .indexing }) { loadedPhase = .loading }
            else { loadedPhase = .empty }
        } catch {
            guard !Task.isCancelled, id == requestID, revision == stamp else { return }
            loadedPhase = .empty
            programmes = []
        }
    }

    private func tick(_ channel: PlaylistChannelID, id: UUID) async {
        while !Task.isCancelled, id == requestID {
            let date = Date.now
            let next = Date(timeIntervalSince1970: (floor(date.timeIntervalSince1970 / 30) + 1) * 30)
            let wake = programmes.reduce(next) { limit, row in
                let end = row.end ?? limit
                return min(limit, row.start > date ? row.start : limit, end > date ? end : limit)
            }
            do { try await Task.sleep(for: .seconds(max(0, wake.timeIntervalSinceNow))) } catch { return }
            guard id == requestID else { return }
            let current = Date.now
            if !Calendar.autoupdatingCurrent.isDate(now, inSameDayAs: current) {
                await read(channel, id: id)
            } else {
                now = current
                if day == 0 { hasCurrent = programmes.contains { $0.progress(at: current) != nil } }
            }
        }
    }

    public func refresh(reference: String? = nil) async {
        guard let channel, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        let repo = GuideRepository.shared
        for source in sources where reference == nil || source.reference == reference {
            guard !Task.isCancelled else { return }
            do { try await repo.refresh(sourceKey: source.sourceKey) }
            catch { continue } // 失败状态由来源事件发布，仍刷新其它已授权来源。
        }
        if !Task.isCancelled { await read(channel, id: requestID) }
    }
}
