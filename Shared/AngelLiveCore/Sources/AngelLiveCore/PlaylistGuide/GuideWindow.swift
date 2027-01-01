import Foundation

public struct GuideWindow: Equatable, Sendable {
    let lower: Int64
    let upper: Int64

    init(lower: Int64, upper: Int64) {
        self.lower = lower
        self.upper = upper
    }

    public static func day(containing date: Date, calendar: Calendar = .current) -> DateInterval? {
        calendar.dateInterval(of: .day, for: date)
    }

    static func required(at date: Date, calendar: Calendar = .current) -> Self {
        let today = calendar.startOfDay(for: date)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let afterTomorrow = calendar.date(byAdding: .day, value: 2, to: today) ?? today
        let seconds = Int64(date.timeIntervalSince1970.rounded(.down))
        return Self(lower: min(seconds - 86400, Int64(yesterday.timeIntervalSince1970)),
                    upper: max(seconds + 3 * 86400, Int64(afterTomorrow.timeIntervalSince1970)))
    }

    func retaining(extra: TimeInterval) -> Self { Self(lower: lower, upper: upper + Int64(extra)) }
    func covers(_ other: Self) -> Bool { lower <= other.lower && upper >= other.upper }
}

/// 一次只为整组可见项安排一个唤醒。分钟更新不触发节目批读。
public struct GuideClock: Sendable {
    public struct Tick: Sendable, Equatable {
        public let date: Date
        public let reread: Set<ChannelKey>
    }

    public static func next(visible: [ChannelKey: GuideNowNext], after date: Date, active: Bool = true) -> Tick? {
        guard active, !visible.isEmpty else { return nil }
        let now = date.timeIntervalSince1970
        var wake = (floor(now / 60) + 1) * 60
        var keys = Set<ChannelKey>()
        for (key, value) in visible {
            for boundary in [value.current?.endUTC, value.next?.startUTC].compactMap({ $0 }) {
                let point = Double(boundary)
                guard point > now, point <= wake else { continue }
                if point < wake { wake = point; keys.removeAll() }
                keys.insert(key)
            }
        }
        return Tick(date: Date(timeIntervalSince1970: wake), reread: keys)
    }
}
