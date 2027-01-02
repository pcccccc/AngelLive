import Foundation

public actor PreviewBudget {
    public static let shared = PreviewBudget(persist: true)
    public static let maximumResponseBytes = 4 << 20

    public struct Reservation: Sendable {
        fileprivate let id: UUID
        fileprivate let instance: UUID
        public let limit: Int
    }

    private struct Entry: Codable {
        let date: Date
        let count: Int
    }

    private struct Ledger: Codable {
        var day = Date.distantPast
        var daily = 0
        var minute: [Entry] = []
    }

    private let defaults: UserDefaults?
    private let preference = "PlaylistPreviewBudget.v1"
    private let concurrentLimit: Int
    private let minuteLimit: Int
    private let dailyLimit: Int
    private var ledger: Ledger
    private var active: [UUID: Reservation] = [:]
    private var hosts: [UUID: Set<String>] = [:]

    init(persist: Bool = false, suite: String? = nil, minuteLimit: Int = 12 << 20,
         dailyLimit: Int = 100 << 20, concurrentLimit: Int = 2) {
        let defaults = persist ? UserDefaults(suiteName: suite) : nil
        self.defaults = defaults
        ledger = defaults?.data(forKey: preference).flatMap { try? JSONDecoder().decode(Ledger.self, from: $0) } ?? Ledger()
        self.minuteLimit = minuteLimit
        self.dailyLimit = dailyLimit
        #if os(tvOS)
        self.concurrentLimit = 1
        #else
        self.concurrentLimit = concurrentLimit
        #endif
    }

    private func roll(at date: Date) {
        let today = Calendar.current.startOfDay(for: date)
        if today != ledger.day { ledger.day = today; ledger.daily = 0 }
        ledger.minute.removeAll { date.timeIntervalSince($0.date) >= 60 }
    }

    public func remaining(at date: Date = .now) -> Int {
        roll(at: date)
        let used = ledger.minute.reduce(0) { $0 + $1.count }
        let reserved = active.values.reduce(0) { $0 + $1.limit }
        return max(0, min(minuteLimit - used, dailyLimit - ledger.daily) - reserved)
    }

    public func reserve(instanceID: UUID, host: String, at date: Date = .now) -> Reservation? {
        let host = Self.canonical(host)
        guard !host.isEmpty, active.count < concurrentLimit,
              !active.values.contains(where: { $0.instance == instanceID }),
              !hosts.values.contains(where: { $0.contains(host) }) else { return nil }
        let limit = min(remaining(at: date), Self.maximumResponseBytes)
        guard limit > 0 else { return nil }
        let slot = Reservation(id: UUID(), instance: instanceID, limit: limit)
        active[slot.id] = slot
        hosts[slot.id] = [host]
        return slot
    }

    /// 跳转和 HLS 子资源共享预留量，逐次登记主机，全部句柄关闭后再一起释放。
    public func claim(host: String, for slot: Reservation) -> Bool {
        let host = Self.canonical(host)
        guard !host.isEmpty, active[slot.id] != nil,
              !hosts.contains(where: { $0.key != slot.id && $0.value.contains(host) }) else { return false }
        hosts[slot.id, default: []].insert(host)
        return true
    }

    private static func canonical(_ host: String) -> String {
        host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    public func settle(_ slot: Reservation, received: Int, at date: Date = .now) {
        guard active.removeValue(forKey: slot.id) != nil else { return }
        hosts[slot.id] = nil
        roll(at: date)
        guard received > 0 else { return }
        ledger.minute.append(.init(date: date, count: received))
        ledger.daily += received
        if let defaults, let data = try? JSONEncoder().encode(ledger) { defaults.set(data, forKey: preference) }
    }

    public var inFlight: Int { active.count }
}
