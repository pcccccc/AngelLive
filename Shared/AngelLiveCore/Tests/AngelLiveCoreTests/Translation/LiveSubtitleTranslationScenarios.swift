@testable import AngelLiveCore

struct SubtitleLanguageScenario: Sendable {
    let text: String
    let sourceLanguage: String
    let targetLanguage: String
    let expectedText: String
    let expectedRequestSource: String?

    static let cases = [
        Self(
            text: "English partial",
            sourceLanguage: "en_US",
            targetLanguage: "zh-Hans",
            expectedText: "translated",
            expectedRequestSource: "en"
        ),
        Self(
            text: "Japanese partial",
            sourceLanguage: "ja-JP",
            targetLanguage: "zh-Hans",
            expectedText: "translated",
            expectedRequestSource: "ja"
        ),
        Self(
            text: "Korean partial",
            sourceLanguage: "ko-KR",
            targetLanguage: "en-US",
            expectedText: "translated",
            expectedRequestSource: "ko"
        ),
        Self(
            text: "English passthrough",
            sourceLanguage: "en-GB",
            targetLanguage: "en-US",
            expectedText: "English passthrough",
            expectedRequestSource: nil
        ),
        Self(
            text: "Japanese passthrough",
            sourceLanguage: "ja-JP",
            targetLanguage: "ja",
            expectedText: "Japanese passthrough",
            expectedRequestSource: nil
        ),
        Self(
            text: "Korean passthrough",
            sourceLanguage: "ko_KR",
            targetLanguage: "ko-KR",
            expectedText: "Korean passthrough",
            expectedRequestSource: nil
        ),
        Self(
            text: "French partial",
            sourceLanguage: "fr-FR",
            targetLanguage: "zh-Hans",
            expectedText: "translated",
            expectedRequestSource: "fr"
        ),
        Self(
            text: "Traditional Chinese partial",
            sourceLanguage: "zh-Hant-TW",
            targetLanguage: "zh-Hans",
            expectedText: "translated",
            expectedRequestSource: "zh-Hant"
        ),
        Self(
            text: "Unknown source",
            sourceLanguage: "und",
            targetLanguage: "zh-Hans",
            expectedText: "",
            expectedRequestSource: nil
        )
    ]
}

struct SubtitleLLMFailureScenario: Sendable {
    let outcome: SubtitleProviderOutcome
    let expectedError: RoomTranslationError

    static let cases = [
        Self(outcome: .failure(.serviceUnavailable), expectedError: .serviceUnavailable),
        Self(outcome: .failure(.authentication), expectedError: .authentication),
        Self(outcome: .failure(.rateLimited), expectedError: .rateLimited),
        Self(outcome: .success("   "), expectedError: .invalidResponse)
    ]
}

enum SubtitleProviderOutcome: Sendable {
    case success(String)
    case failure(RoomTranslationError)
}
