import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Danmaku translation", .serialized, .timeLimit(.minutes(1)))
struct DanmakuTranslationTests {
    @Test @MainActor
    func settingsDefaultOffAndIndependentFromRoomTitles() {
        let fixture = DanmakuSettingsFixture()
        #expect(!fixture.settings.isEnabled)
        #expect(!fixture.settings.isDanmakuEnabled)

        let revision = fixture.settings.revision
        fixture.settings.isDanmakuEnabled = true
        #expect(!fixture.settings.isEnabled)
        #expect(fixture.settings.revision == revision + 1)

        let restored = RoomTranslationSettings(
            defaults: fixture.defaults,
            secretStorage: fixture.secrets
        )
        #expect(restored.isDanmakuEnabled)
        #expect(!restored.isEnabled)
    }

    @Test @MainActor
    func mixedSegmentsTranslateTextAndPreserveImagesAndMetadata() async throws {
        let fixture = DanmakuSettingsFixture()
        fixture.settings.isDanmakuEnabled = true
        let provider = DanmakuPrefixProvider()
        let pipeline = makePipeline(fixture: fixture, provider: provider)
        let image = DanmakuDisplayImage(
            url: try #require(URL(string: "https://media.example.invalid/reaction.png")),
            pixelSize: .init(width: 40, height: 20),
            altText: "[reaction]"
        )
        let original = DanmakuDisplayMessage(
            text: "Hello[reaction]World",
            nickname: "viewer-a",
            color: 0x123456,
            segments: [.text("Hello"), .image(image), .text("World")]
        )

        let delivered = await deliveredMessage(from: pipeline, message: original)
        #expect(delivered.text == "译:Hello[reaction]译:World")
        #expect(delivered.nickname == original.nickname)
        #expect(delivered.color == original.color)
        #expect(delivered.segments == [.text("译:Hello"), .image(image), .text("译:World")])

        let requests = await provider.requests
        #expect(requests.map(\.text) == ["Hello", "World"])
        #expect(requests.allSatisfy { $0.contentKind == .danmaku })
        #expect(requests.allSatisfy { !$0.text.contains(original.nickname) })
        #expect(requests.allSatisfy { !$0.text.contains(image.url.absoluteString) })
    }

    @Test @MainActor
    func pureImageAndUncertainOrSameLanguageTextStayOriginalWithoutProviderWork() async throws {
        let fixture = DanmakuSettingsFixture()
        fixture.settings.isDanmakuEnabled = true
        let provider = DanmakuPrefixProvider()
        let image = DanmakuDisplayImage(
            url: try #require(URL(string: "https://media.example.invalid/only-image.png")),
            pixelSize: nil,
            altText: "image"
        )
        let pureImage = DanmakuDisplayMessage(
            text: "image",
            nickname: "viewer-a",
            color: 0xFFFFFF,
            segments: [.image(image)]
        )
        let uncertain = DanmakuDisplayMessage(
            text: "2026 !!!",
            nickname: "viewer-b",
            color: 0xFFFFFF
        )

        let uncertainPipeline = makePipeline(
            fixture: fixture,
            provider: provider,
            detector: DanmakuFixedLanguageDetector(language: nil)
        )
        #expect(await deliveredMessage(from: uncertainPipeline, message: pureImage) == pureImage)
        #expect(await deliveredMessage(from: uncertainPipeline, message: uncertain) == uncertain)

        let sameLanguagePipeline = makePipeline(
            fixture: fixture,
            provider: provider,
            detector: DanmakuFixedLanguageDetector(language: "zh-Hans")
        )
        let sameLanguage = DanmakuDisplayMessage(
            text: "一条普通弹幕",
            nickname: "viewer-c",
            color: 0xFFFFFF
        )
        #expect(await deliveredMessage(from: sameLanguagePipeline, message: sameLanguage) == sameLanguage)
        #expect(await provider.callCount == 0)
    }

    @Test @MainActor
    func consecutiveDanmakuMessagesDetectTheirOwnActualLanguagesForAppleAndLLM() async throws {
        for engine in [RoomTranslationEngine.apple, .llm] {
            let fixture = DanmakuSettingsFixture()
            fixture.settings.isDanmakuEnabled = true
            fixture.settings.engine = engine
            if engine == .llm {
                try fixture.settings.saveCloudConfiguration(
                    baseURL: "https://api.example.invalid/v1",
                    model: "fixture-model",
                    apiKey: "fixture-secret"
                )
            }
            let provider = DanmakuPrefixProvider()
            let timeoutGate = DanmakuSuspendedTimeoutGate()
            let pipeline = makePipeline(
                fixture: fixture,
                provider: provider,
                detector: NaturalDanmakuLanguageDetector(),
                broker: DanmakuTranslationBroker(
                    cloudMinimumRequestInterval: .zero,
                    timeoutSleep: { try await timeoutGate.sleep(for: $0) }
                )
            )
            let texts = [
                "Bonjour tout le monde, bienvenue dans cette émission en direct",
                "Guten Abend zusammen, willkommen zu dieser Liveübertragung",
                "OK",
                "欢迎大家来到今天的直播间，我们一起分享精彩内容"
            ]
            // Each message has its own arrival budget. Suspending consumer
            // timeouts isolates text routing from unrelated suite scheduling;
            // multi-segment assembly and real deadlines have separate tests.
            for (index, text) in texts.enumerated() {
                let original = DanmakuDisplayMessage(
                    text: text,
                    nickname: "viewer-a",
                    color: 0xFFFFFF,
                    segments: [.text(text)]
                )
                let delivered = await deliveredMessage(from: pipeline, message: original)
                let expected = index < 2 ? "译:\(text)" : text
                #expect(delivered.segments == [.text(expected)])
                #expect(delivered.nickname == original.nickname)
            }
            let requests = await provider.requests
            #expect(requests.map(\.sourceLanguage) == ["fr", "de"])
            #expect(requests.map(\.text) == Array(texts.prefix(2)))
            pipeline.reset()
            await timeoutGate.finish()
        }
    }

    @Test @MainActor
    func actualAmbiguousAndMatchingDanmakuNeverCallsProvider() async {
        let fixture = DanmakuSettingsFixture()
        fixture.settings.isDanmakuEnabled = true
        fixture.settings.targetLanguage = "en-US"
        let provider = DanmakuPrefixProvider()
        let pipeline = makePipeline(
            fixture: fixture,
            provider: provider,
            detector: NaturalDanmakuLanguageDetector()
        )
        for text in ["OK", "12345 !!!", "Welcome everyone to this live broadcast today"] {
            let original = message(text)
            #expect(await deliveredMessage(from: pipeline, message: original) == original)
        }
        #expect(await provider.callCount == 0)
    }

    @Test @MainActor
    func commonDanmakuLanguageVariantTranslatesAndSameBaseTargetSkips() async {
        let fixture = DanmakuSettingsFixture()
        fixture.settings.isDanmakuEnabled = true
        let provider = DanmakuPrefixProvider()
        let translatedPipeline = makePipeline(
            fixture: fixture,
            provider: provider,
            detector: DanmakuFixedLanguageDetector(language: "ko-KR")
        )
        #expect(
            await deliveredMessage(from: translatedPipeline, message: message("fixture message")).text
                == "译:fixture message"
        )

        fixture.settings.targetLanguage = "en-US"
        let sameLanguagePipeline = makePipeline(
            fixture: fixture,
            provider: provider,
            detector: DanmakuFixedLanguageDetector(language: "en-GB")
        )
        let original = message("Same language message")
        #expect(await deliveredMessage(from: sameLanguagePipeline, message: original) == original)
        #expect(await provider.callCount == 1)
    }
}
