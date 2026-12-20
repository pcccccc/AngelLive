#if canImport(KSPlayer)
import CoreGraphics
import Foundation
import KSPlayer
import Observation
import os
import Testing
@testable import AngelLiveCore
@testable import AngelLiveDependencies

@Suite("Seek previews", .timeLimit(.minutes(1)))
@MainActor
struct SeekPreviewModelTests {
    @Test("A thumbnail batch resumes on its own executor and only a new bucket invalidates the preview")
    func publishesOnlyNewThumbnails() async throws {
        let image = try makeImage()
        let worker = SeekThumbnailWorker { _, _, progress in
            if #available(macOS 15, iOS 18, tvOS 18, *) {
                let executor = withUnsafeCurrentTask { $0?.unownedTaskExecutor }
                #expect(executor != nil)
                #expect(executor != globalConcurrentExecutor.asUnownedTaskExecutor())
                await Task.yield()
                #expect(withUnsafeCurrentTask { $0?.unownedTaskExecutor } == executor)
            }
            progress(image, 10, 0)
            progress(image, 20, 1)
        }
        let model = SeekPreviewModel(thumbnailWorker: worker)
        defer { model.cancel() }
        let url = try #require(URL(string: "https://media.example.invalid/preview.m3u8"))
        let id = UUID()
        let quality = quality(for: url)
        func scrub(_ time: Double) {
            model.update(id: id, url: url, quality: quality, targetTime: time)
        }

        scrub(10)
        await model.waitForCurrentThumbnails()
        #expect(frameTime(model.state) == 10)
        await confirmation(expectedCount: 0) { changed in
            _ = withObservationTracking { model.state } onChange: { changed() }
            for time in [10.1, 11, 13, 14.9] { scrub(time) }
        }
        await confirmation { changed in
            _ = withObservationTracking { model.state } onChange: { changed() }
            scrub(15.1)
        }
        #expect(frameTime(model.state) == 20)
        model.endScrubbing()
        scrub(16)
        #expect(frameTime(model.state) == 20)
    }

    @Test("Cancellation rejects late images and prevents queued batches from opening", arguments: [false, true])
    func cancelsReplacedBatch(cancelQueued: Bool) async throws {
        let image = try makeImage()
        let first = try #require(URL(string: "https://media.example.invalid/first.m3u8"))
        let last = try #require(URL(string: "https://media.example.invalid/last.m3u8"))
        let (reads, continuation) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
        defer { continuation.finish() }
        let worker = SeekThumbnailWorker { url, _, progress in
            if url == first {
                await withCheckedContinuation { continuation.yield($0) }
                #expect(Task.isCancelled)
                progress(image, 10, 0)
            } else {
                #expect(url == last)
                progress(image, 20, 0)
            }
        }
        let model = SeekPreviewModel(thumbnailWorker: worker)
        defer { model.cancel() }
        model.update(id: UUID(), url: first, quality: quality(for: first), targetTime: 10)
        var iterator = reads.makeAsyncIterator()
        let releaseRead = try #require(await iterator.next())
        do {
            defer { releaseRead.resume() }
            if cancelQueued {
                let queued = try #require(URL(string: "https://media.example.invalid/queued.m3u8"))
                model.update(id: UUID(), url: queued, quality: quality(for: queued), targetTime: 10)
                // Cancel only after the batch is waiting behind the suspended first read.
                while await worker.queuedBatchCount == 0 {
                    try Task.checkCancellation()
                    await Task.yield()
                }
            }
            model.update(id: UUID(), url: last, quality: quality(for: last), targetTime: 10)
        }
        await model.waitForCurrentThumbnails()
        #expect(frameTime(model.state) == 20)
    }

    @Test("The pre-task-executor path decodes local video on the utility queue")
    func decodesLegacyThumbnails() async throws {
        let url = try #require(Bundle.module.url(forResource: "media-transform-plain", withExtension: "m3u8"))
        let options = KSOptions()
        try await confirmation(expectedCount: 2) { delivered in
            let frames = await LegacySeekThumbnails.generate(url: url, options: options, count: 2) { _ in
                #expect(!Thread.isMainThread)
                #expect(withUnsafeCurrentTask { $0 == nil })
                delivered()
            }
            try #require(frames.count == 2)
            #expect(frames[0].time < frames[1].time)
            #expect(frames.allSatisfy { $0.time.isFinite && $0.time >= 0 && max($0.image.width, $0.image.height) <= 320 })
            // Decoder buffers have been released before these pixels are read.
            for frame in frames {
                let pixels = try #require(frame.image.dataProvider?.data) as Data
                #expect(pixels.count == frame.image.bytesPerRow * frame.image.height)
                #expect(pixels.contains { $0 != 0 })
            }
        }
    }

    @Test("Cancellation after the first local thumbnail interrupts the remaining seeks")
    func cancelsLegacyRead() async throws {
        let url = try #require(Bundle.module.url(forResource: "media-transform-plain", withExtension: "m3u8"))
        let options = KSOptions()
        await confirmation { delivered in
            // The main actor installs the handle before the task starts. The queue
            // only reads the handle synchronously and cancels outside the lock.
            let handle = OSAllocatedUnfairLock<Task<[SeekPreviewFrame], Never>?>(initialState: nil)
            let task = Task {
                await LegacySeekThumbnails.generate(url: url, options: options, count: 2) { _ in
                    delivered()
                    let read = handle.withLock { $0 }
                    read?.cancel()
                }
            }
            handle.withLock { $0 = task }
            let frames = await task.value
            #expect(task.isCancelled)
            #expect(frames.isEmpty)
        }
    }

    private func quality(for url: URL) -> LiveQualityDetail {
        .init(roomId: "room", title: "Preview", qn: 1, url: url.absoluteString, liveCodeType: .hls,
              liveType: "fixture.plugin", playbackHints: .init(isLive: false))
    }

    private func makeImage() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try #require(context.makeImage())
    }

    private func frameTime(_ state: SeekPreviewState) -> Double? {
        guard case let .frame(_, time) = state else { return nil }
        return time
    }
}
#endif
