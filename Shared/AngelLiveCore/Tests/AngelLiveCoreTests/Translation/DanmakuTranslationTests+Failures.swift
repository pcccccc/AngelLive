import Foundation
import Testing
@testable import AngelLiveCore

extension DanmakuTranslationTests {
    @Test @MainActor
    func nativeFailuresNotifyOnceAcrossSegmentsAndMessagesUntilConfigurationOrReset() async {
        let fixture = DanmakuSettingsFixture()
        fixture.settings.isDanmakuEnabled = true
        fixture.settings.engine = .apple
        let provider = DanmakuFailingProvider(error: RoomTranslationError.languageResourcesRequired)
        let pipeline = makePipeline(fixture: fixture, provider: provider)
        var failures: [RoomTranslationError] = []
        let original = DanmakuDisplayMessage(
            text: "First textSecond text",
            nickname: "viewer-a",
            color: 0xFFFFFF,
            segments: [.text("First text"), .text("Second text")]
        )
        #expect(await deliveredMessage(from: pipeline, message: message("No callback")) == message("No callback"))
        #expect(await deliveredMessage(
            from: pipeline,
            message: original,
            onNativeTranslationFailure: { failures.append($0) }
        ) == original)
        #expect(failures == [.languageResourcesRequired])

        _ = await deliveredMessage(
            from: pipeline,
            message: message("Another text"),
            onNativeTranslationFailure: { failures.append($0) }
        )
        #expect(failures == [.languageResourcesRequired])

        fixture.settings.targetLanguage = "ja"
        _ = await deliveredMessage(
            from: pipeline,
            message: message("Changed configuration"),
            onNativeTranslationFailure: { failures.append($0) }
        )
        #expect(failures == [.languageResourcesRequired, .languageResourcesRequired])

        pipeline.reset()
        _ = await deliveredMessage(
            from: pipeline,
            message: message("New room cycle"),
            onNativeTranslationFailure: { failures.append($0) }
        )
        #expect(failures == [.languageResourcesRequired, .languageResourcesRequired, .languageResourcesRequired])
        #expect(fixture.settings.engine == .apple)
    }

    @Test(arguments: [false, true])
    @MainActor
    func providerServiceFailureNotifiesForTypedAndUnknownErrors(unknownError: Bool) async {
        let fixture = DanmakuSettingsFixture()
        fixture.settings.isDanmakuEnabled = true
        fixture.settings.engine = .apple
        let error: any Error = unknownError ? URLError(.timedOut) : RoomTranslationError.serviceUnavailable
        let pipeline = makePipeline(fixture: fixture, provider: DanmakuFailingProvider(error: error))
        var failures: [RoomTranslationError] = []
        let original = message("Provider failure")
        #expect(await deliveredMessage(
            from: pipeline,
            message: original,
            onNativeTranslationFailure: { failures.append($0) }
        ) == original)
        #expect(failures == [.serviceUnavailable])
    }

    @Test(arguments: [
        RoomTranslationError.busy, .rateLimited, .authentication, .unsupportedSourceLanguage
    ])
    @MainActor
    func unrelatedNativeFailuresDoNotRecommendAnotherEngine(_ error: RoomTranslationError) async {
        let fixture = DanmakuSettingsFixture()
        fixture.settings.isDanmakuEnabled = true
        fixture.settings.engine = .apple
        let pipeline = makePipeline(fixture: fixture, provider: DanmakuFailingProvider(error: error))
        var failures: [RoomTranslationError] = []
        let original = message("A neutral message")
        #expect(await deliveredMessage(
            from: pipeline,
            message: original,
            onNativeTranslationFailure: { failures.append($0) }
        ) == original)
        #expect(failures.isEmpty)
    }

    @Test @MainActor
    func cloudFailureAndProviderCancellationDoNotRecommendAnotherEngine() async throws {
        let fixture = DanmakuSettingsFixture()
        fixture.settings.isDanmakuEnabled = true
        fixture.settings.engine = .llm
        try fixture.settings.saveCloudConfiguration(
            baseURL: "https://translation.example.invalid/v1",
            model: "fixture-model",
            apiKey: "fixture-secret"
        )
        let pipeline = makePipeline(
            fixture: fixture,
            provider: DanmakuFailingProvider(error: RoomTranslationError.serviceUnavailable)
        )
        var failures: [RoomTranslationError] = []
        let original = message("Cloud failure")
        #expect(await deliveredMessage(
            from: pipeline,
            message: original,
            onNativeTranslationFailure: { failures.append($0) }
        ) == original)

        fixture.settings.engine = .apple
        let cancelledPipeline = makePipeline(
            fixture: fixture,
            provider: DanmakuFailingProvider(error: CancellationError())
        )
        let cancelled = message("Cancelled translation")
        #expect(await deliveredMessage(
            from: cancelledPipeline,
            message: cancelled,
            onNativeTranslationFailure: { failures.append($0) }
        ) == cancelled)
        #expect(failures.isEmpty)
    }

    @Test(arguments: ["target", "engine", "disabled"])
    @MainActor
    func delayedNativeFailureCannotNotifyAfterConfigurationChange(_ change: String) async {
        let fixture = DanmakuSettingsFixture()
        fixture.settings.isDanmakuEnabled = true
        fixture.settings.engine = .apple
        let provider = DanmakuControlledProvider(behaviors: ["Delayed text": .hold])
        let pipeline = makePipeline(fixture: fixture, provider: provider)
        let log = DanmakuDeliveryLog()
        var failures: [RoomTranslationError] = []
        let original = message("Delayed text")
        pipeline.enqueue(original, onNativeTranslationFailure: { failures.append($0) }) {
            log.messages.append($0)
        }
        await provider.waitForCallCount(1)
        switch change {
        case "target": fixture.settings.targetLanguage = "ja"
        case "engine": fixture.settings.engine = .llm
        default: fixture.settings.isDanmakuEnabled = false
        }
        await provider.resume("Delayed text", throwing: RoomTranslationError.languageResourcesRequired)
        await waitForDeliveryCount(1, in: log)
        #expect(log.messages == [original])
        #expect(failures.isEmpty)
    }
}

private struct DanmakuFailingProvider: RoomTranslationProvider {
    let error: any Error

    func translate(_ request: RoomTranslationRequest) async throws -> String {
        throw error
    }
}
