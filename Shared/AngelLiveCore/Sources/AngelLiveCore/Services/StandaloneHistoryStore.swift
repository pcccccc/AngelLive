import Foundation
import Observation

public struct StandaloneHistoryItem: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public var title: String
    public var url: String
    public var playedAt: Date

    public init(id: String = UUID().uuidString, title: String, url: String, playedAt: Date = Date()) {
        self.id = id
        self.title = title
        self.url = url
        self.playedAt = playedAt
    }

    /// A read-only view of this history item for the direct stream resolver.
    var asBookmark: StreamBookmark {
        StreamBookmark(id: id, title: title, url: url, addedAt: playedAt, lastPlayedAt: playedAt)
    }
}

@MainActor @Observable
public final class StandaloneHistoryStore {
    private static let limit = 100
    nonisolated private static let cacheKey = "AngelLive.ShellHistory.Cache"
    private static let standardWrites = Writes { UserDefaults.standard.set($0, forKey: cacheKey) }
    private let writes: Writes
    let cacheReadable: Bool
    public private(set) var items: [StandaloneHistoryItem]

    public convenience init() {
        self.init(defaults: .standard, writes: Self.standardWrites)
    }

    init(defaults: UserDefaults, writes: Writes) {
        self.writes = writes
        if let pending = writes.pending {
            items = pending
            cacheReadable = true
        } else if let value = defaults.object(forKey: Self.cacheKey) {
            do {
                guard let data = value as? Data else { throw CocoaError(.coderReadCorrupt) }
                let decoded = try JSONDecoder().decode([StandaloneHistoryItem].self, from: data)
                items = decoded
                cacheReadable = true
            } catch {
                Logger.warning("独立播放历史暂时无法读取")
                items = []
                cacheReadable = false
            }
        } else {
            items = []
            cacheReadable = true
        }
    }

    func bookmark(id: String) -> StreamBookmark? {
        items.first { $0.id == id }?.asBookmark
    }

    public func addHistory(title: String, url: String) {
        var next = items.filter { $0.url != url }
        next.insert(StandaloneHistoryItem(title: title, url: url), at: 0)
        items = Array(next.prefix(Self.limit))
        writes.schedule(items)
    }

    public func removeHistory(_ item: StandaloneHistoryItem) {
        items.removeAll { $0.id == item.id }
        writes.schedule(items)
    }

    public func clearAll() {
        items.removeAll()
        writes.schedule(items)
    }

    public func flush() async {
        await writes.flush()
    }

    /// A newly opened window can read the latest snapshot during the debounce.
    /// Chain writes so a slow encode cannot overwrite a later deletion or flush.
    @MainActor
    final class Writes {
        private let save: @Sendable (Data) -> Void
        private var task: Task<Void, Never>?
        private(set) var pending: [StandaloneHistoryItem]?

        init(save: @escaping @Sendable (Data) -> Void) {
            self.save = save
        }

        func schedule(_ items: [StandaloneHistoryItem], delay: Duration = .milliseconds(150)) {
            pending = items
            task?.cancel()
            task = Task(priority: .utility) { [previous = task, save] in
                await previous?.value
                do {
                    if delay > .zero { try await Task.sleep(for: delay) }
                    try await Self.persist(items, save: save)
                    guard !Task.isCancelled else { return }
                    pending = nil
                    task = nil
                } catch is CancellationError {
                    // A newer snapshot owns the write.
                } catch {
                    Logger.warning("独立播放历史暂时无法保存")
                }
            }
        }

        func flush() async {
            guard let pending else { return }
            schedule(pending, delay: .zero)
            await task?.value
        }

        @concurrent private static func persist(
            _ items: [StandaloneHistoryItem], save: @Sendable (Data) -> Void
        ) async throws {
            try Task.checkCancellation()
            let data = try JSONEncoder().encode(items)
            try Task.checkCancellation()
            save(data)
        }
    }
}
