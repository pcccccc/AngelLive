import Testing
@testable import AngelLiveCore

@Suite("Plugin error card parsing")
struct PluginErrorCardParsingTests {

    @Test("structured plugin error message exposes summary and diagnostics")
    func structuredMessageParsing() {
        let message = "拉取插件索引失败: 返回的不是 JSON。URL https://example.com/plugins.json, HTTP 200, Content-Type text/html, 响应片段 <html>blocked</html>"
        let parsed = ParsedPluginSourceErrorMessage(message: message)

        #expect(parsed.summary == "拉取插件索引失败: 返回的不是 JSON")
        #expect(parsed.details.map(\.label) == ["URL", "HTTP", "Content-Type", "响应片段"])
        #expect(parsed.details[0].value == "https://example.com/plugins.json")
        #expect(parsed.details[1].value == "200")
        #expect(parsed.details[2].value == "text/html")
        #expect(parsed.details[3].value == "<html>blocked</html>")
        #expect(parsed.details[0].isURL)
        #expect(parsed.details[3].isResponsePreview)
    }

    @Test("plain plugin error message remains a single summary")
    func plainMessageParsing() {
        let message = "拉取插件索引失败: 请求超时"
        let parsed = ParsedPluginSourceErrorMessage(message: message)

        #expect(parsed.summary == message)
        #expect(parsed.details.isEmpty)
    }
}
