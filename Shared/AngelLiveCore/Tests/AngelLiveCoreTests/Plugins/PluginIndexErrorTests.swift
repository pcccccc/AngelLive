import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Plugin index errors")
struct PluginIndexErrorTests {

    @Test("non-JSON responses include response diagnostics")
    func nonJSONResponseDescription() {
        let diagnostics = LiveParsePluginIndexResponseDiagnostics(
            url: URL(string: "https://example.com/plugins.json")!,
            statusCode: 200,
            contentType: "text/html",
            bodyPreview: "<html>blocked</html>"
        )

        let description = PluginSourceManager.detailedErrorDescription(
            LiveParsePluginIndexFetchError.nonJSONResponse(diagnostics)
        )

        #expect(description.contains("返回的不是 JSON"))
        #expect(description.contains("https://example.com/plugins.json"))
        #expect(description.contains("HTTP 200"))
        #expect(description.contains("text/html"))
        #expect(description.contains("<html>blocked</html>"))
    }

    @Test("wrapped decoding errors keep coding path and response diagnostics")
    func wrappedDecodingErrorDescription() {
        let diagnostics = LiveParsePluginIndexResponseDiagnostics(
            url: URL(string: "https://example.com/plugins.json")!,
            statusCode: 200,
            contentType: "application/json",
            bodyPreview: "{\"apiVersion\":\"1\"}"
        )
        let context = DecodingError.Context(
            codingPath: [AnyCodingKey(stringValue: "apiVersion")!],
            debugDescription: "Expected to decode Int but found a string instead."
        )

        let description = PluginSourceManager.detailedErrorDescription(
            LiveParsePluginIndexFetchError.decodingFailed(
                diagnostics,
                .typeMismatch(Int.self, context)
            )
        )

        #expect(description.contains("类型不匹配"))
        #expect(description.contains("apiVersion"))
        #expect(description.contains("application/json"))
        #expect(description.contains("{\"apiVersion\":\"1\"}"))
    }
}
