import Foundation
import Testing
@testable import AngelLiveCore

private actor ImageCounter {
    var bytes: Int64 = 1024
    func clear() { bytes = 0 }
}

struct CoverSelectionTests {
    private let now = Date(timeIntervalSince1970: 10000)
    private let id = PreviewIdentity(key: .init(scope: "local", instanceID: UUID(), roomID: "a"),
                                     sourceRevision: "origin", contentRevision: "line")

    @Test func phaseOneAndOptIns() {
        let slot = DateInterval(start: now - 60, end: now + 60)
        let inputs = CoverLevel.allCases.reversed().map {
            PreviewCandidate(level: $0, identity: id, reference: "cached", capturedAt: now - 1,
                             programme: slot, pixels: CGSize(width: 640, height: 360))
        }
        func selection(_ policy: PreviewPolicy, _ candidates: [PreviewCandidate], at date: Date) -> CoverSelection {
            .select(identity: id, candidates: candidates, policy: policy, at: date, current: slot,
                    playlistLogo: "primary", authorizedChannelLogo: "fallback")
        }
        let defaultValue = selection(.phaseOne, inputs, at: now)
        #expect(defaultValue.level == .logo && defaultValue.reference == "primary")
        var policy = PreviewPolicy(watchedSnapshots: true, networkFrames: true, programmePosters: true)
        let best = selection(policy, inputs, at: now)
        #expect(best.level == .watchedSnapshot && best.expiresAt == slot.end)
        policy.watchedSnapshots = false
        #expect(selection(policy, inputs, at: now).level == .networkFrame)
        policy.networkFrames = false
        #expect(selection(policy, inputs, at: now).level == .programmePoster)
        #expect(selection(policy, inputs, at: slot.end).level == .logo)
        let fallback = CoverSelection.select(identity: id, candidates: [], authorizedChannelLogo: "fallback")
        #expect(fallback.level == .logo && fallback.reference == "fallback")
        #expect(CoverSelection.select(identity: id, candidates: []).reference == nil)
    }

    @Test func freshnessAndIdentity() {
        let other = PreviewIdentity(key: id.key, sourceRevision: id.sourceRevision, contentRevision: "other")
        let policy = PreviewPolicy(watchedSnapshots: true, programmePosters: true)
        let slot = DateInterval(start: now - 30, end: now + 60)
        let ignored = [
            PreviewCandidate(level: .watchedSnapshot, identity: other, reference: "other", capturedAt: now),
            PreviewCandidate(level: .watchedSnapshot, identity: id, reference: "future", capturedAt: now + 1),
            PreviewCandidate(level: .watchedSnapshot, identity: id, reference: "previous", capturedAt: now - 31),
            PreviewCandidate(level: .programmePoster, identity: id, reference: "portrait", capturedAt: now,
                             programme: slot, pixels: CGSize(width: 360, height: 640))
        ]
        #expect(CoverSelection.select(identity: id, candidates: ignored, policy: policy, at: now, current: slot).level == .logo)
        let item = PreviewCandidate(level: .watchedSnapshot, identity: id, reference: "first", capturedAt: now)
        #expect(CoverSelection.select(identity: id, candidates: [item], policy: policy, at: now + 599).expiresAt == now + 600)
        #expect(CoverSelection.select(identity: id, candidates: [item], policy: policy, at: now + 600).level == .logo)
    }

    @Test func asyncCachePurgeCountsOnlyDedicatedStores() async throws {
        let dir = try GuideFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let h = GuideHarness()
        let source = try h.source()
        let repo = GuideRepository(directory: dir, download: GuideFeed(GuideHarness.xml))
        try await repo.replace([source.key: source])
        try await repo.refresh(sourceKey: source.key, at: h.date)
        let image = ImageCounter()
        let caches = CacheMaintenanceService.PlaylistCaches(
            guide: .guide(repo), artwork: .init(measure: { await image.bytes }, clear: { await image.clear() })
        )
        let before = try await caches.sizes()
        #expect(before.playlistGuide > 0 && before.playlistArtwork == 1024)
        #expect(before.total == before.playlistGuide + 1024)
        let after = try await caches.purgeAndMeasure()
        #expect(after.total == 0)
        #expect(try await repo.nowNext(keys: [h.key(source)], at: h.date).isEmpty)
        #expect(try await caches.sizes() == after)
        #expect(CacheMaintenanceService.Sizes(imageCache: 1, urlCache: 2, tmp: 3, pluginOldVersions: 4).total == 10)
    }
}
