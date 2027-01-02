import AngelLiveCore
import Foundation
import Observation

/// 展示值不持有播放线路、授权标头或节目图片引用。
public struct PlaylistProgramme: Equatable, Sendable, Identifiable {
    public let start: Date
    public let end: Date?
    public let title: String
    public let brief: String
    public var id: Date { start }

    public init(start: Date, end: Date?, title: String, brief: String = "") {
        self.start = start
        self.end = end
        self.title = title
        self.brief = brief.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    init(_ programme: GuideProgramme) {
        self.init(start: Date(timeIntervalSince1970: Double(programme.startUTC)),
                  end: programme.endUTC.map { Date(timeIntervalSince1970: Double($0)) },
                  title: programme.title, brief: programme.brief ?? "")
    }

    public func progress(at date: Date) -> Double? {
        guard let end, start <= date, date < end, end.timeIntervalSince(start) <= 86_400 else { return nil }
        return date.timeIntervalSince(start) / end.timeIntervalSince(start)
    }

    public static func time(_ date: Date) -> String {
        date.formatted(Date.VerbatimFormatStyle(format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                                                timeZone: .autoupdatingCurrent, calendar: .autoupdatingCurrent))
    }

    public var timeRange: String {
        Self.time(start) + (end.map { "–" + Self.time($0) } ?? "")
    }
}

public struct PlaylistCardGuide: Sendable, Equatable {
    public let current: PlaylistProgramme?
    public let next: PlaylistProgramme?
    public let progress: Double?

    public init(current: PlaylistProgramme? = nil, next: PlaylistProgramme? = nil, at date: Date = .now) {
        progress = current?.progress(at: date)
        self.current = progress == nil ? nil : current
        self.next = next.flatMap { $0.start > date && Calendar.current.isDate($0.start, inSameDayAs: date) ? $0 : nil }
    }

    /// 仅使用来源明确提供的画质标签。常态直播、未知状态均不额外占用封面空间。
    public static func badge(quality: String?, offline: Bool) -> String? {
        if offline { return "离线" }
        guard let quality = quality?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              !quality.isEmpty else { return nil }
        let labels = ["4K", "8K", "HDR", "HD", "FHD", "UHD", "720P", "1080P", "1440P", "2160P", "高清", "超清", "标清"]
        return quality.split(separator: " ").allSatisfy { labels.contains(String($0)) } ? quality : nil
    }

    public func subtitle(group: String, showTimeRange: Bool = false) -> String {
        if let current { return (showTimeRange ? current.timeRange + "  " : "") + current.title }
        if let next { return "接下来 \(PlaylistProgramme.time(next.start)) · \(next.title)" }
        return group
    }

    public func spoken(group: String) -> String {
        guard let current, let progress else { return subtitle(group: group) }
        return "正在播放：\(current.title)，进度百分之 \(Int(progress * 100))"
    }
}

public struct PlaylistChannelID: Hashable, Sendable {
    public let instanceID: UUID
    public let roomID: String

    public init(instanceID: UUID, roomID: String) {
        self.instanceID = instanceID
        self.roomID = roomID
    }

    init(_ key: ChannelKey) { self.init(instanceID: key.instanceID, roomID: key.roomID) }
}

@MainActor @Observable
public final class PlaylistGuideCardModel {
    public private(set) var guide = PlaylistCardGuide()
    public private(set) var binding: GuideNowNext?
    public init() {}

    /// 由卡片可见期的 task 持有。复用或进入后台时取消订阅。
    public func observe(_ channel: PlaylistChannelID) async {
        binding = nil
        guide = .init()
        let (updates, output) = AsyncStream<VisibleGuideBatch.Update>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let batch = VisibleGuideBatch.shared
        let id = batch.insert(channel, output)
        defer { batch.remove(id) }
        for await update in updates {
            guard !Task.isCancelled else { break }
            if guide != update.guide { guide = update.guide }
            if binding != update.binding { binding = update.binding }
        }
    }
}

@MainActor
private final class VisibleGuideBatch {
    struct Update: Sendable {
        let guide: PlaylistCardGuide
        let binding: GuideNowNext?
    }
    static let shared = VisibleGuideBatch()
    private let repository = GuideRepository.shared
    private var visible: [UUID: (PlaylistChannelID, AsyncStream<Update>.Continuation)] = [:]
    private var events: Task<Void, Never>?
    private var read: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var values: [ChannelKey: GuideNowNext] = [:]

    func insert(_ channel: PlaylistChannelID, _ output: AsyncStream<Update>.Continuation) -> UUID {
        let token = UUID()
        visible[token] = (channel, output)
        if events == nil {
            events = Task {
                let stream = await repository.changes()
                guard !Task.isCancelled else { return }
                request()
                for await event in stream {
                    guard !Task.isCancelled else { break }
                    if case .status = event { continue }
                    if case .invalidated = event {
                        values = [:]
                        publish(at: .now)
                    }
                    request()
                }
            }
        }
        request()
        return token
    }

    func remove(_ id: UUID) {
        visible.removeValue(forKey: id)?.1.finish()
        if visible.isEmpty {
            events?.cancel()
            events = nil
            read?.cancel()
            read = nil
            timer?.cancel()
            timer = nil
            values = [:]
        } else {
            let live = Set(visible.values.map(\.0))
            values = values.filter { live.contains(PlaylistChannelID($0.key)) }
        }
    }

    private func request() {
        read?.cancel()
        read = Task {
            do {
                try await Task.sleep(for: .milliseconds(12))
                var rooms: [UUID: Set<String>] = [:]
                for (channel, _) in visible.values { rooms[channel.instanceID, default: []].insert(channel.roomID) }
                let keys = await repository.channelKeys(for: rooms)
                try Task.checkCancellation()
                let date = Date.now
                let snapshot = keys.isEmpty ? [:] : try await repository.nowNext(keys: keys, at: date)
                try Task.checkCancellation()
                let live = Set(visible.values.map(\.0))
                values = snapshot.filter { live.contains(PlaylistChannelID($0.key)) }
                publish(at: date)
            } catch {
                if Task.isCancelled { return }
                values = [:]
                publish(at: .now)
            }
        }
    }

    private func publish(at date: Date) {
        timer?.cancel()
        var byChannel: [PlaylistChannelID: GuideNowNext] = [:]
        for (key, value) in values { byChannel[PlaylistChannelID(key)] = value }
        for (channel, output) in visible.values {
            let v = byChannel[channel]
            output.yield(Update(guide: PlaylistCardGuide(current: v?.current.map(PlaylistProgramme.init),
                                                         next: v?.next.map(PlaylistProgramme.init), at: date), binding: v))
        }
        guard let tick = GuideClock.next(visible: values, after: date) else { return }
        let halfMinute = Date(timeIntervalSince1970: (floor(date.timeIntervalSince1970 / 30) + 1) * 30)
        let wake = min(halfMinute, tick.date)
        timer = Task {
            do { try await Task.sleep(for: .seconds(max(0, wake.timeIntervalSinceNow))) } catch { return }
            let now = Date.now
            if (!tick.reread.isEmpty && now >= tick.date) || now.timeIntervalSince(date) > 60 { request() }
            else { publish(at: now) }
        }
    }
}
