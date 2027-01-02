import Foundation
import Observation
import Testing
@testable import AngelLiveCore

@Suite("Live subtitle translation", .timeLimit(.minutes(1)))
struct LiveSubtitleTranslationTests {
    @Test @MainActor
    func usesSharedCloudConfigurationWithoutTitleOrDanmakuSwitches() async throws {
        let fixture = SubtitleTranslationSettingsFixture()
        fixture.settings.engine = .llm
        try fixture.settings.saveCloudConfiguration(
            baseURL: "https://translation.example.invalid/v1",
            model: "fixture-model",
            apiKey: "fixture-secret"
        )
        fixture.settings.allowsSubtitleTextUpload = true
        #expect(!fixture.settings.isEnabled)
        #expect(!fixture.settings.isDanmakuEnabled)

        let provider = SubtitleImmediateProvider(result: "translated")
        let pipeline = LiveSubtitleTranslationPipeline(
            settings: fixture.settings,
            appleProvider: provider,
            llmProvider: provider,
            minimumRequestInterval: .zero
        )
        defer { pipeline.reset() }
        pipeline.enqueue("A progressive caption", sourceLanguage: "en-US", segmentID: "segment-a")
        try await waitUntil { pipeline.text == "translated" }

        let request = try #require(await provider.requests.first)
        #expect(request.sourceLanguage == "en")
        #expect(request.contentKind == .subtitle)
        #expect(request.purpose == .automatic)
        #expect(request.baseURL?.absoluteString == "https://translation.example.invalid/v1")
        #expect(request.model == "fixture-model")
        #expect(request.apiKey == "fixture-secret")
    }

    @Test @MainActor
    func keepsOneFlightAndOverwritesPendingTextWithLatestUpdate() async throws {
        let fixture = SubtitleTranslationSettingsFixture()
        fixture.settings.engine = .apple
        let provider = SubtitleControlledProvider()
        let pipeline = LiveSubtitleTranslationPipeline(
            settings: fixture.settings,
            appleProvider: provider,
            llmProvider: provider,
            minimumRequestInterval: .zero
        )
        defer {
            pipeline.reset()
            provider.finish()
        }

        pipeline.enqueue("first", sourceLanguage: "en-US", segmentID: "segment-a")
        try await provider.waitForCallCount(1)
        pipeline.enqueue("second", sourceLanguage: "en-US", segmentID: "segment-a")
        pipeline.enqueue("latest", sourceLanguage: "en-US", segmentID: "segment-a")
        #expect(provider.callCount == 1)

        provider.resolve(call: 0, returning: "older translation")
        try await provider.waitForCallCount(2)
        // The previous hypothesis may finish but must never pair with the latest speech.
        #expect(pipeline.text.isEmpty)
        #expect(provider.requests.map(\.text) == ["first", "latest"])

        provider.resolve(call: 1, returning: "latest translation")
        try await waitUntil { pipeline.text == "latest translation" }
        #expect(pipeline.errorMessage == nil)
    }

    @Test @MainActor
    func consentIsRequiredForFinalTextAndRevokedWhenServiceChanges() async throws {
        let fixture = SubtitleTranslationSettingsFixture()
        let settings = fixture.settings
        settings.engine = .llm
        let endpoint = "https://translation.example.invalid/v1"
        try settings.saveCloudConfiguration(baseURL: endpoint, model: "fixture-a", apiKey: "fixture-secret")
        let provider = SubtitleImmediateProvider(result: "translated")
        let pipeline = LiveSubtitleTranslationPipeline(
            settings: settings, appleProvider: provider, llmProvider: provider, minimumRequestInterval: .zero
        )
        defer { pipeline.reset() }
        #expect(!settings.allowsSubtitleTextUpload)
        pipeline.enqueue("private", sourceLanguage: "en", segmentID: "a")
        #expect(pipeline.text.isEmpty)
        #expect(pipeline.lastError == nil)
        settings.allowsSubtitleTextUpload = true
        pipeline.enqueue("partial", sourceLanguage: "en", segmentID: "a", isFinal: false)
        pipeline.enqueue("final", sourceLanguage: "en", segmentID: "a")
        try await waitUntil { pipeline.text == "translated" }
        #expect(await provider.requests.map(\.text) == ["final"])
        try settings.saveCloudConfiguration(baseURL: endpoint, model: "fixture-b", apiKey: "")
        #expect(!settings.allowsSubtitleTextUpload)
    }

    @Test @MainActor
    func cueDisplayRequiresSameEpochSegmentAndRevision() async throws {
        let fixture = SubtitleTranslationSettingsFixture()
        fixture.settings.engine = .apple
        let provider = SubtitleImmediateProvider(result: "translated")
        let pipeline = LiveSubtitleTranslationPipeline(
            settings: fixture.settings, appleProvider: provider, llmProvider: provider, minimumRequestInterval: .zero
        )
        defer { pipeline.reset() }
        var timeline = LiveSubtitleTimeline()
        let epoch = timeline.epoch
        timeline.submit("source", start: 10, end: 11, isFinal: false, epoch: epoch, playhead: 9)
        #expect(timeline.cue == nil)
        timeline.advance(to: 10)
        let cue = try #require(timeline.cue)
        pipeline.enqueue(cue.original, sourceLanguage: "en", segmentID: cue.segmentID, cueRevision: cue.revision)
        try await waitUntil { pipeline.text == "translated" }
        #expect(pipeline.lines(for: cue, bilingual: false) == ["translated"])
        #expect(pipeline.lines(for: cue, bilingual: true) == ["source", "translated"])
        timeline.submit("revised", start: 10, end: 12, isFinal: true, epoch: epoch, playhead: 11)
        let revised = try #require(timeline.cue)
        #expect(pipeline.lines(for: revised, bilingual: true) == ["revised"])
        pipeline.enqueue(revised.original, sourceLanguage: "en", segmentID: revised.segmentID, cueRevision: revised.revision)
        pipeline.enqueue(cue.original, sourceLanguage: "en", segmentID: cue.segmentID, cueRevision: cue.revision)
        try await waitUntil { pipeline.text == "translated" }
        #expect(pipeline.lines(for: revised, bilingual: true) == ["revised", "translated"])
        timeline.submit("late", start: 10, end: 12, isFinal: false, epoch: epoch, playhead: 11)
        #expect(timeline.cue == revised)
        timeline.submit("source", start: 13, end: 14, isFinal: true, epoch: epoch, playhead: 13)
        let next = try #require(timeline.cue)
        #expect(pipeline.lines(for: next, bilingual: true) == ["source"])
        timeline.reset()
        timeline.submit("source", start: 10, end: 11, isFinal: true, epoch: timeline.epoch, playhead: 10)
        let afterSeek = try #require(timeline.cue)
        #expect(pipeline.lines(for: afterSeek, bilingual: true) == ["source"])
    }

    @Test @MainActor
    func defaultIntervalKeepsOnlyLatestPendingSubtitle() async throws {
        let fixture = SubtitleTranslationSettingsFixture()
        fixture.settings.engine = .apple
        let provider = SubtitleControlledProvider()
        let pipeline = LiveSubtitleTranslationPipeline(
            settings: fixture.settings,
            appleProvider: provider,
            llmProvider: provider
        )
        defer {
            pipeline.reset()
            provider.finish()
        }

        let firstEnqueueInstant = ContinuousClock.now
        pipeline.enqueue("first", sourceLanguage: "en-US", segmentID: "segment-a")
        try await provider.waitForCallCount(1)

        pipeline.enqueue("partial two", sourceLanguage: "en-US", segmentID: "segment-a")
        pipeline.enqueue("partial three", sourceLanguage: "en-US", segmentID: "segment-a")
        pipeline.enqueue("latest", sourceLanguage: "en-US", segmentID: "segment-a")
        #expect(provider.callCount == 1)

        provider.resolve(call: 0, returning: "first translation")
        try await provider.waitForCallCount(2)

        let arrivals = provider.arrivalInstants
        try #require(arrivals.count == 2)
        // The pipeline records its request instant immediately before invoking the
        // provider, so the first enqueue is the stable lower-bound baseline.
        #expect(firstEnqueueInstant.duration(to: arrivals[1]) >= .milliseconds(600))
        #expect(provider.requests.map(\.text) == ["first", "latest"])

        provider.resolve(call: 1, returning: "latest translation")
        try await waitUntil { pipeline.text == "latest translation" }
        #expect(pipeline.errorMessage == nil)
    }

    @Test @MainActor
    func resetDropsActivePendingAndScheduledDefaultIntervalInput() async throws {
        let fixture = SubtitleTranslationSettingsFixture()
        fixture.settings.engine = .apple
        let provider = SubtitleControlledProvider()
        let pipeline = LiveSubtitleTranslationPipeline(
            settings: fixture.settings,
            appleProvider: provider,
            llmProvider: provider
        )
        defer {
            pipeline.reset()
            provider.finish()
        }

        let firstEnqueueInstant = ContinuousClock.now
        pipeline.enqueue("first", sourceLanguage: "en-US", segmentID: "segment-a")
        try await provider.waitForCallCount(1)
        pipeline.enqueue("retired pending", sourceLanguage: "en-US", segmentID: "segment-a")

        // The subtitle host calls reset when it stops or is disabled. A new
        // session must discard both in-flight and pending input. Retire one
        // more scheduled input synchronously before the MainActor can run it;
        // this avoids assuming when a sleeping task will be rescheduled.
        pipeline.reset()
        pipeline.enqueue("retired gate", sourceLanguage: "en-US", segmentID: "segment-b")
        #expect(provider.callCount == 1)
        pipeline.reset()
        pipeline.enqueue("new session", sourceLanguage: "en-US", segmentID: "segment-c")
        try await provider.waitForCallCount(2)
        #expect(provider.requests.map(\.text) == ["first", "new session"])

        let arrivals = provider.arrivalInstants
        try #require(arrivals.count == 2)
        #expect(firstEnqueueInstant.duration(to: arrivals[1]) >= .milliseconds(600))

        provider.resolve(call: 1, returning: "new translation")
        try await waitUntil { pipeline.text == "new translation" }
        #expect(pipeline.errorMessage == nil)
    }

    @Test @MainActor
    func lateResultFromPreviousSegmentNeverReplacesCurrentSegment() async throws {
        let fixture = SubtitleTranslationSettingsFixture()
        fixture.settings.engine = .apple
        let provider = SubtitleControlledProvider()
        let pipeline = LiveSubtitleTranslationPipeline(
            settings: fixture.settings,
            appleProvider: provider,
            llmProvider: provider,
            minimumRequestInterval: .zero
        )
        defer {
            pipeline.reset()
            provider.finish()
        }

        pipeline.enqueue("old segment", sourceLanguage: "en-US", segmentID: "segment-old")
        try await provider.waitForCallCount(1)
        pipeline.enqueue("new segment", sourceLanguage: "en-US", segmentID: "segment-new")
        try await provider.waitForCallCount(2)

        provider.resolve(call: 1, returning: "new translation")
        try await waitUntil { pipeline.text == "new translation" }
        provider.resolve(call: 0, returning: "late old translation")
        await Task.yield()
        await Task.yield()

        #expect(pipeline.text == "new translation")
        #expect(pipeline.errorMessage == nil)
    }

    @Test @MainActor
    func configurationRevisionDropsActiveAndPendingWork() async throws {
        let fixture = SubtitleTranslationSettingsFixture()
        fixture.settings.engine = .apple
        let provider = SubtitleControlledProvider()
        let pipeline = LiveSubtitleTranslationPipeline(
            settings: fixture.settings,
            appleProvider: provider,
            llmProvider: provider,
            minimumRequestInterval: .zero
        )
        defer {
            pipeline.reset()
            provider.finish()
        }

        pipeline.enqueue("old active", sourceLanguage: "en-US", segmentID: "segment-a")
        try await provider.waitForCallCount(1)
        pipeline.enqueue("old pending", sourceLanguage: "en-US", segmentID: "segment-a")

        fixture.settings.targetLanguage = "en-US"
        pipeline.enqueue("current revision", sourceLanguage: "ja-JP", segmentID: "segment-a")
        try await provider.waitForCallCount(2)
        #expect(provider.requests.map(\.text) == ["old active", "current revision"])
        let currentRequest = try #require(provider.requests.last)
        #expect(currentRequest.targetLanguage == "en-US")

        provider.resolve(call: 1, returning: "current translation")
        try await waitUntil { pipeline.text == "current translation" }
        provider.resolve(call: 0, returning: "retired translation")
        await Task.yield()
        await Task.yield()

        #expect(pipeline.text == "current translation")
        #expect(pipeline.errorMessage == nil)
    }

    @Test(arguments: SubtitleLanguageScenario.cases)
    @MainActor
    func routesSupportedMatchingAndUnsupportedLanguages(
        _ scenario: SubtitleLanguageScenario
    ) async throws {
        let fixture = SubtitleTranslationSettingsFixture()
        fixture.settings.engine = .apple
        fixture.settings.targetLanguage = scenario.targetLanguage
        let provider = SubtitleImmediateProvider(result: "translated")
        let pipeline = LiveSubtitleTranslationPipeline(
            settings: fixture.settings,
            appleProvider: provider,
            llmProvider: provider,
            minimumRequestInterval: .zero
        )
        defer { pipeline.reset() }

        pipeline.enqueue(
            scenario.text,
            sourceLanguage: scenario.sourceLanguage,
            segmentID: "segment-a"
        )
        if scenario.expectedRequestSource != nil {
            try await waitUntil { pipeline.text == scenario.expectedText }
        }

        #expect(pipeline.text == scenario.expectedText)
        #expect(pipeline.lastError == (scenario.sourceLanguage == "und" ? .unsupportedSourceLanguage : nil))
        if scenario.sourceLanguage == "und" {
            #expect(pipeline.errorMessage == RoomTranslationError.unsupportedSourceLanguage.localizedDescription)
        }
        let requests = await provider.requests
        let expectedRequestSources = scenario.expectedRequestSource.map { [$0] } ?? []
        #expect(requests.map(\.sourceLanguage) == expectedRequestSources)
    }

    @Test @MainActor
    func missingNativeResourcesSurfaceError() async throws {
        let fixture = SubtitleTranslationSettingsFixture()
        fixture.settings.engine = .apple
        let provider = SubtitleFailingProvider(error: .languageResourcesRequired)
        let pipeline = LiveSubtitleTranslationPipeline(
            settings: fixture.settings,
            appleProvider: provider,
            llmProvider: provider,
            minimumRequestInterval: .zero
        )
        defer { pipeline.reset() }

        pipeline.enqueue("Needs resources", sourceLanguage: "en-US", segmentID: "segment-b")
        try await waitUntil { pipeline.errorMessage != nil }

        #expect(pipeline.text.isEmpty)
        #expect(pipeline.lastError == .languageResourcesRequired)
        let message = try #require(pipeline.errorMessage)
        #expect(message.hasPrefix(RoomTranslationError.languageResourcesRequired.localizedDescription))
        #expect(message.contains(RoomTranslationEngine.llmSetupInstructions))
        #expect(fixture.settings.engine == .apple)
        let request = try #require(await provider.lastRequest)
        #expect(request.contentKind == .subtitle)
        #expect(request.purpose == .automatic)
    }

    @Test @MainActor
    func missingCloudConfigurationIsActionableWithoutSendingSubtitles() async throws {
        let fixture = SubtitleTranslationSettingsFixture()
        fixture.settings.engine = .llm
        let provider = SubtitleImmediateProvider(result: "unused")
        let pipeline = LiveSubtitleTranslationPipeline(
            settings: fixture.settings,
            appleProvider: provider,
            llmProvider: provider,
            minimumRequestInterval: .zero
        )
        defer { pipeline.reset() }

        #expect(pipeline.availabilityError(sourceLanguage: "en-US") == .cloudConfigurationRequired)
        #expect(pipeline.availabilityError(sourceLanguage: "zh-CN") == nil)
        #expect(pipeline.availabilityError(sourceLanguage: "fr-FR") == .cloudConfigurationRequired)
        #expect(pipeline.availabilityError(sourceLanguage: "und") == .unsupportedSourceLanguage)
        pipeline.enqueue("A neutral caption", sourceLanguage: "en-US", segmentID: "segment-a")
        #expect(pipeline.lastError == .cloudConfigurationRequired)
        #expect(pipeline.errorMessage == fixture.settings.availabilityMessage)
        #expect(pipeline.text.isEmpty)
        #expect(await provider.requests.isEmpty)

        try fixture.settings.saveCloudConfiguration(
            baseURL: "https://translation.example.invalid/v1",
            model: "fixture-model",
            apiKey: "fixture-secret"
        )
        fixture.settings.allowsSubtitleTextUpload = true
        #expect(fixture.settings.availabilityMessage == nil)
        pipeline.enqueue("A neutral caption", sourceLanguage: "en-US", segmentID: "segment-a")
        try await waitUntil { pipeline.text == "unused" }
        #expect(pipeline.lastError == nil)
        pipeline.reset()
        #expect(pipeline.lastError == nil)
    }

    @Test(arguments: SubtitleLLMFailureScenario.cases)
    @MainActor
    func llmFailureSurfacesThenNextPartialRecovers(
        _ scenario: SubtitleLLMFailureScenario
    ) async throws {
        let fixture = SubtitleTranslationSettingsFixture()
        fixture.settings.engine = .llm
        try fixture.settings.saveCloudConfiguration(
            baseURL: "https://translation.example.invalid/v1",
            model: "fixture-model",
            apiKey: "fixture-secret"
        )
        fixture.settings.allowsSubtitleTextUpload = true
        let provider = SubtitleScriptedProvider(
            outcomes: [scenario.outcome, .success("recovered translation")]
        )
        let pipeline = LiveSubtitleTranslationPipeline(
            settings: fixture.settings,
            appleProvider: provider,
            llmProvider: provider,
            minimumRequestInterval: .zero
        )
        defer { pipeline.reset() }

        pipeline.enqueue("failing partial", sourceLanguage: "en-US", segmentID: "segment-a")
        try await waitUntil {
            pipeline.errorMessage == scenario.expectedError.localizedDescription
        }
        #expect(pipeline.text.isEmpty)
        #expect(await provider.requests.count == 1)

        pipeline.enqueue("recovery partial", sourceLanguage: "en-US", segmentID: "segment-a")
        try await waitUntil {
            pipeline.text == "recovered translation" && pipeline.errorMessage == nil
        }
        let requests = await provider.requests
        #expect(requests.map(\.text) == ["failing partial", "recovery partial"])
        #expect(requests.allSatisfy { $0.contentKind == .subtitle })
    }

    @Test @MainActor
    func llmTransportTimeoutMapsToServiceUnavailableThenRecovers() async throws {
        SubtitleTranslationURLProtocol.reset(outcomes: [
            .failure(.timedOut),
            .success(#"{"choices":[{"message":{"content":"network recovery"}}]}"#)
        ])
        defer { SubtitleTranslationURLProtocol.reset(outcomes: []) }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SubtitleTranslationURLProtocol.self]
        let provider = OpenAICompatibleTranslationProvider(
            session: URLSession(configuration: configuration)
        )
        let fixture = SubtitleTranslationSettingsFixture()
        fixture.settings.engine = .llm
        try fixture.settings.saveCloudConfiguration(
            baseURL: "https://subtitle-translation.example.invalid/v1",
            model: "fixture-model",
            apiKey: "fixture-secret"
        )
        fixture.settings.allowsSubtitleTextUpload = true
        let pipeline = LiveSubtitleTranslationPipeline(
            settings: fixture.settings,
            appleProvider: provider,
            llmProvider: provider,
            minimumRequestInterval: .zero
        )
        defer { pipeline.reset() }

        pipeline.enqueue("timeout partial", sourceLanguage: "en-US", segmentID: "segment-a")
        try await waitUntil {
            pipeline.errorMessage == RoomTranslationError.serviceUnavailable.localizedDescription
        }

        pipeline.enqueue("network recovery partial", sourceLanguage: "en-US", segmentID: "segment-a")
        try await waitUntil {
            pipeline.text == "network recovery" && pipeline.errorMessage == nil
        }
        #expect(SubtitleTranslationURLProtocol.requestCount == 2)
    }
}

@MainActor
private func waitUntil(
    _ condition: @escaping @MainActor () -> Bool
) async throws {
    while !condition() {
        let (changes, continuation) = AsyncStream.makeStream(
            of: Void.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        withObservationTracking {
            _ = condition()
        } onChange: {
            continuation.yield()
            continuation.finish()
        }
        if condition() {
            continuation.finish()
            return
        }

        var iterator = changes.makeAsyncIterator()
        guard await iterator.next() != nil else {
            try Task.checkCancellation()
            throw SubtitleTestError.observationEnded
        }
        try Task.checkCancellation()
    }
}
