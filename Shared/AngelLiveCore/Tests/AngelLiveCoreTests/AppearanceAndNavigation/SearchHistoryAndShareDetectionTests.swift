import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Search History And Share Detection Tests")
struct SearchHistoryAndShareDetectionTests {
    @Test("SearchHistoryStore trims, deduplicates, promotes latest, and enforces max count")
    @MainActor
    func searchHistoryDedupePromoteAndCap() {
        let suiteName = "SearchHistoryStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var tick = Date(timeIntervalSince1970: 1_700_000_000)
        let store = SearchHistoryStore(
            defaults: defaults,
            storageKey: "test.history",
            maxCount: 3,
            now: {
                defer { tick = tick.addingTimeInterval(10) }
                return tick
            }
        )

        store.record(query: "   ", kind: .keyword)
        #expect(store.entries.isEmpty)

        store.record(query: "Alpha", kind: .keyword)
        store.record(query: "https://live.example.invalid/1001", kind: .share)
        store.record(query: "Beta", kind: .keyword)
        store.record(query: "Gamma", kind: .keyword)

        #expect(store.entries.map(\.query) == ["Gamma", "Beta", "https://live.example.invalid/1001"])

        // Case-insensitive duplicate for same kind promotes to top without adding a duplicate.
        store.record(query: "  beta  ", kind: .keyword)
        #expect(store.entries.map(\.query) == ["beta", "Gamma", "https://live.example.invalid/1001"])
        #expect(store.entries.count == 3)

        // Same text under different kind is distinct.
        let shareFiltered = store.entries(matching: [.share])
        #expect(shareFiltered.map(\.query) == ["https://live.example.invalid/1001"])
        let keywordFiltered = store.entries(matching: [.keyword])
        #expect(keywordFiltered.map(\.query) == ["beta", "Gamma"])
    }

    @Test("SearchHistoryStore persists across instances and supports remove and clearAll")
    @MainActor
    func searchHistoryPersistenceRemoveAndClear() {
        let suiteName = "SearchHistoryStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storeA = SearchHistoryStore(defaults: defaults, storageKey: "test.history", maxCount: 20)
        storeA.record(query: "First", kind: .keyword)
        storeA.record(query: "Second", kind: .keyword)

        let storeB = SearchHistoryStore(defaults: defaults, storageKey: "test.history", maxCount: 20)
        #expect(storeB.entries.map(\.query) == ["Second", "First"])

        storeB.remove(storeB.entries[0])
        #expect(storeB.entries.map(\.query) == ["First"])

        let storeC = SearchHistoryStore(defaults: defaults, storageKey: "test.history", maxCount: 20)
        #expect(storeC.entries.map(\.query) == ["First"])

        storeC.clearAll()
        #expect(storeC.entries.isEmpty)

        let storeD = SearchHistoryStore(defaults: defaults, storageKey: "test.history", maxCount: 20)
        #expect(storeD.entries.isEmpty)
    }

    @Test("SearchShareInputDetector recognizes URLs, scheme-less links, and manifest rules without false positives")
    func shareInputDetection() {
        let rule = ManifestShareResolve(
            hosts: ["live.example.invalid", "short.example.invalid"],
            keywords: ["source-a://", "分享口令:"]
        )
        let platform = LiveParseJSPlatform(
            pluginId: "source-a",
            liveTypes: [LiveType(rawValue: "source-a")!],
            platformName: "Source A",
            shareResolve: rule
        )

        #expect(SearchShareInputDetector.isLikelyShareInput("https://live.example.invalid/room/42", platforms: [platform]))
        #expect(SearchShareInputDetector.isLikelyShareInput("快来看直播 https://any.example.invalid/999", platforms: []))
        #expect(SearchShareInputDetector.isLikelyShareInput("m.live.example.invalid/room/42", platforms: [platform]))
        #expect(SearchShareInputDetector.isLikelyShareInput("打开 source-a://room/100 观看", platforms: [platform]))
        #expect(SearchShareInputDetector.isLikelyShareInput("分享口令:ABCDEF123", platforms: [platform]))
        #expect(SearchShareInputDetector.isLikelyShareInput("stream.example.invalid/live/room88", platforms: []))

        // Ordinary keyword inputs should NOT be misclassified as share links.
        #expect(!SearchShareInputDetector.isLikelyShareInput("热门赛事", platforms: [platform]))
        #expect(!SearchShareInputDetector.isLikelyShareInput("123456", platforms: [platform]))
        #expect(!SearchShareInputDetector.isLikelyShareInput("v2.0", platforms: [platform]))
        #expect(!SearchShareInputDetector.isLikelyShareInput("   ", platforms: [platform]))
    }

    @Test("Auto-switch to share respects supported kinds and manual keyword override")
    func autoSwitchToShareDecision() {
        let rule = ManifestShareResolve(hosts: ["live.example.invalid"], keywords: nil)
        let link = "https://live.example.invalid/1001"

        #expect(SearchShareInputDetector.shouldAutoSwitchToShare(
            newText: link,
            currentKind: .keyword,
            supportedKinds: [.share, .keyword],
            userOverrodeToKeyword: false,
            shareResolveRules: [rule]
        ))

        // Respect manual switch back to keyword.
        #expect(!SearchShareInputDetector.shouldAutoSwitchToShare(
            newText: link,
            currentKind: .keyword,
            supportedKinds: [.share, .keyword],
            userOverrodeToKeyword: true,
            shareResolveRules: [rule]
        ))

        // Never switch when share mode is unavailable (e.g. 0 plugins).
        #expect(!SearchShareInputDetector.shouldAutoSwitchToShare(
            newText: link,
            currentKind: .keyword,
            supportedKinds: [.keyword],
            userOverrodeToKeyword: false,
            shareResolveRules: [rule]
        ))

        // Already in share mode.
        #expect(!SearchShareInputDetector.shouldAutoSwitchToShare(
            newText: link,
            currentKind: .share,
            supportedKinds: [.share, .keyword],
            userOverrodeToKeyword: false,
            shareResolveRules: [rule]
        ))
    }

    @Test("Pasteboard detection returns to the main actor from a background queue",
          arguments: [true, false, nil] as [Bool?])
    @MainActor
    func backgroundPasteboardCompletion(match: Bool?) async {
        struct Patterns { let url: String }

        let received: Bool = await withCheckedContinuation { continuation in
            let completion: @Sendable (Result<Set<PartialKeyPath<Patterns>>, any Error>) -> Void =
                ClipboardPromptTracker.detectionHandler { matched in
                    MainActor.preconditionIsolated()
                    continuation.resume(returning: matched)
                }
            DispatchQueue.global().async {
                dispatchPrecondition(condition: .notOnQueue(.main))
                if let match {
                    completion(.success(match ? [\.url] : []))
                } else {
                    completion(.failure(CancellationError()))
                }
            }
        }
        #expect(received == (match == true))
    }

    @Test("ClipboardPromptTracker suppresses repeated prompts for same changeCount or content")
    func clipboardPromptSuppression() {
        var tracker = ClipboardPromptTracker()
        #expect(tracker.shouldPrompt(changeCount: 1, content: "https://live.example.invalid/1"))

        tracker.markHandled(changeCount: 1, content: "https://live.example.invalid/1")
        #expect(!tracker.shouldPrompt(changeCount: 1, content: "https://live.example.invalid/1"))
        #expect(!tracker.shouldPrompt(changeCount: 1, content: nil))

        // Same content copied again increments changeCount, still suppressed.
        #expect(!tracker.shouldPrompt(changeCount: 2, content: "  https://live.example.invalid/1  "))

        // Different content with new changeCount prompts again.
        #expect(tracker.shouldPrompt(changeCount: 3, content: "https://live.example.invalid/2"))
    }

    @Test("Preview text collapses multiline share copy cleanly")
    func previewTextCollapsing() {
        let multiline = "【直播分享】\n快来一起看\nhttps://live.example.invalid/room/1234567890"
        let preview = SearchShareInputDetector.previewText(for: multiline, maxLength: 24)
        #expect(!preview.contains("\n"))
        #expect(preview.count <= 24)
        #expect(preview.hasSuffix("…"))
    }
}
