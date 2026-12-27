import Foundation
import Observation

public struct SearchHistoryEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let query: String
    public let kind: RoomSearchKind
    public let timestamp: Date

    public init(query: String, kind: RoomSearchKind, timestamp: Date = Date()) {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        self.query = normalized
        self.kind = kind
        self.timestamp = timestamp
        self.id = Self.makeID(query: normalized, kind: kind)
    }

    public static func makeID(query: String, kind: RoomSearchKind) -> String {
        "\(kind.rawValue)::\(query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
    }
}

@MainActor
@Observable
public final class SearchHistoryStore {
    public static let shared: SearchHistoryStore = {
        #if DEBUG
        if let configuration = UITestLaunchConfiguration.process {
            return SearchHistoryStore(defaults: configuration.defaults)
        }
        #endif
        return SearchHistoryStore()
    }()
    public static let defaultMaxCount = 20
    public static let defaultStorageKey = "AngelLive.SearchHistory.v1"

    public private(set) var entries: [SearchHistoryEntry] = []

    private let defaults: UserDefaults
    private let storageKey: String
    private let maxCount: Int
    private let now: () -> Date

    public init(
        defaults: UserDefaults = .standard,
        storageKey: String = SearchHistoryStore.defaultStorageKey,
        maxCount: Int = SearchHistoryStore.defaultMaxCount,
        now: @escaping () -> Date = Date.init
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.maxCount = max(1, maxCount)
        self.now = now
        self.entries = Self.loadEntries(from: defaults, key: storageKey, maxCount: self.maxCount)
    }

    public func record(query: String, kind: RoomSearchKind) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let entry = SearchHistoryEntry(query: trimmed, kind: kind, timestamp: now())
        var updated = entries.filter { $0.id != entry.id }
        updated.insert(entry, at: 0)
        if updated.count > maxCount {
            updated = Array(updated.prefix(maxCount))
        }
        entries = updated
        persist()
    }

    public func remove(_ entry: SearchHistoryEntry) {
        remove(id: entry.id)
    }

    public func remove(id: String) {
        let updated = entries.filter { $0.id != id }
        guard updated.count != entries.count else { return }
        entries = updated
        persist()
    }

    public func clearAll() {
        guard !entries.isEmpty || defaults.object(forKey: storageKey) != nil else { return }
        entries = []
        defaults.removeObject(forKey: storageKey)
    }

    public func entries(matching allowedKinds: [RoomSearchKind]) -> [SearchHistoryEntry] {
        guard !allowedKinds.isEmpty else { return [] }
        return entries.filter { allowedKinds.contains($0.kind) }
    }

    private func persist() {
        if entries.isEmpty {
            defaults.removeObject(forKey: storageKey)
            return
        }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: storageKey)
    }

    private static func loadEntries(
        from defaults: UserDefaults,
        key: String,
        maxCount: Int
    ) -> [SearchHistoryEntry] {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([SearchHistoryEntry].self, from: data) else {
            return []
        }
        var seen = Set<String>()
        var normalized: [SearchHistoryEntry] = []
        for entry in decoded {
            let trimmed = entry.query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let id = SearchHistoryEntry.makeID(query: trimmed, kind: entry.kind)
            guard seen.insert(id).inserted else { continue }
            normalized.append(SearchHistoryEntry(query: trimmed, kind: entry.kind, timestamp: entry.timestamp))
            if normalized.count >= maxCount {
                break
            }
        }
        return normalized
    }
}
