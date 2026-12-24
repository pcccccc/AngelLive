import AngelLiveCore
import AngelLiveDependencies
import Foundation
import Observation
import os

nonisolated struct TVHomeArtworkCandidate: Hashable, Sendable {
    let url: URL
    let liveType: LiveType
}

nonisolated struct TVHomeArtworkFilterRequest: Equatable {
    let candidates: [TVHomeArtworkCandidate]
    let processor: TVHomeArtworkProcessor?
    let isActive: Bool
    let isRefreshing: Bool
}

/// Owns only the TV presentation decision. The shared feed and its room rails stay intact.
@MainActor
@Observable
final class TVHomeArtworkFilter {
    nonisolated enum Verdict: Sendable, Equatable { case accepted, rejected, unavailable }
    typealias Loader = @Sendable (TVHomeArtworkCandidate, TVHomeArtworkProcessor) async -> Verdict

    private(set) var verdicts: [TVHomeArtworkCandidate: Verdict] = [:]
    private(set) var processorIdentifier: String?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var checkedAt: [TVHomeArtworkCandidate: Date] = [:]
#if DEBUG
    private static let logger = Logger(subsystem: "AngelLive", category: "TVHomeArtworkFilter")
#endif

    nonisolated static func artworkURL(for entry: HomeBannerEntry) -> URL? {
        if let url = entry.banner.imageURL { return url }
        if case .room(let room) = entry.banner.target, !room.roomCover.isEmpty {
            return URL(string: room.roomCover)
        }
        return nil
    }

    nonisolated static func candidate(for entry: HomeBannerEntry) -> TVHomeArtworkCandidate? {
        artworkURL(for: entry).map { TVHomeArtworkCandidate(url: $0, liveType: entry.liveType) }
    }

    func accepts(_ entry: HomeBannerEntry, processor: TVHomeArtworkProcessor) -> Bool {
        guard processorIdentifier == processor.identifier,
              let candidate = Self.candidate(for: entry) else { return false }
        return verdicts[candidate] == .accepted
    }

    func hasPending(_ candidates: [TVHomeArtworkCandidate], processor: TVHomeArtworkProcessor) -> Bool {
        guard processorIdentifier == processor.identifier else { return !candidates.isEmpty }
        return candidates.contains { verdicts[$0] == nil }
    }

    func evaluate(_ request: TVHomeArtworkFilterRequest, loader: @escaping Loader = TVHomeArtworkFilter.load) async {
        generation &+= 1
        let currentGeneration = generation
        guard let processor = request.processor else {
            verdicts = [:]
            checkedAt = [:]
            processorIdentifier = nil
            return
        }
        var seen = Set<TVHomeArtworkCandidate>()
        let candidates = request.candidates.filter { seen.insert($0).inserted }
        let requestedCandidates = Set(candidates)
        if processorIdentifier != processor.identifier {
            verdicts = [:]
            checkedAt = [:]
            processorIdentifier = processor.identifier
        } else {
            // Bound decisions to this feed. Network failures are retried on the next
            // refresh/activation; they must not become permanent quality rejections.
            let now = Date()
            verdicts = verdicts.filter {
                requestedCandidates.contains($0.key) && $0.value != .unavailable
                    && now.timeIntervalSince(checkedAt[$0.key] ?? .distantPast) < 300
            }
            checkedAt = checkedAt.filter { verdicts[$0.key] != nil }
        }
        guard request.isActive else { return }
        let pending = candidates.filter { verdicts[$0] == nil }

        await withTaskGroup(of: (TVHomeArtworkCandidate, Verdict).self) { group in
            var next = 0
            func enqueue() {
                guard next < pending.count, !Task.isCancelled else { return }
                let candidate = pending[next]
                next += 1
                group.addTask { (candidate, await loader(candidate, processor)) }
            }
            enqueue()
            enqueue()
            while let (candidate, verdict) = await group.next() {
                guard !Task.isCancelled, generation == currentGeneration else {
                    group.cancelAll()
                    return
                }
                verdicts[candidate] = verdict
                checkedAt[candidate] = Date()
                enqueue()
            }
        }
#if DEBUG
        if !Task.isCancelled, generation == currentGeneration {
            let accepted = verdicts.values.filter { $0 == .accepted }.count
            let rejected = verdicts.values.filter { $0 == .rejected }.count
            let unavailable = verdicts.values.filter { $0 == .unavailable }.count
            Self.logger.debug("result=completed candidates=\(candidates.count) accepted=\(accepted) rejected=\(rejected) unavailable=\(unavailable)")
        }
#endif
    }

    nonisolated private static func load(
        _ candidate: TVHomeArtworkCandidate,
        processor: TVHomeArtworkProcessor
    ) async -> Verdict {
        do {
            // The same processor/cache key and plugin image loading policy are used by the visible image and prefetch.
            // Kingfisher decrypts in its downloader delegate and runs quality analysis on its processing queue.
            guard let source = PluginImageLoading.source(for: candidate.url, liveType: candidate.liveType) else {
                return .unavailable
            }
            let options: KingfisherOptionsInfo = [
                .processor(processor), .cacheSerializer(TVHomeArtworkCacheSerializer.shared),
                .scaleFactor(1), .cacheOriginalImage, .onlyLoadFirstFrame, .downloadPriority(0.25)
            ] + PluginImageLoading.options(for: candidate.liveType)
            _ = try await KingfisherManager.shared.retrieveImage(with: source, options: options)
            return .accepted
        } catch let error as KingfisherError {
            if case .processorError = error { return .rejected }
            return .unavailable
        } catch {
            return .unavailable
        }
    }
}
