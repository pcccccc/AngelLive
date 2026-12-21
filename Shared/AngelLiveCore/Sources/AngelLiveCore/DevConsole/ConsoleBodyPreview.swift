import Foundation

package struct ConsoleBodyPreview: Sendable {
    static let byteLimit = 64 * 1_024
    package let text: String
    package let isTruncated: Bool

    @concurrent
    package static func make(_ raw: String) async -> Self {
        // Don't build an unbounded JSON tree just to show its first few lines.
        let value = raw.utf8.count > byteLimit ? raw : prettyJSON(raw)
        guard value.utf8.count > byteLimit else { return Self(text: value, isTruncated: false) }
        let prefix = SupportDiagnosticSanitizer.characterPrefix(of: value, maxBytes: byteLimit)
        return Self(text: String(prefix), isTruncated: true)
    }

    private static func prettyJSON(_ raw: String) -> String {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: pretty, encoding: .utf8) else {
            return raw
        }
        return str
    }

    @concurrent
    package static func buildCurl(for record: PluginConsoleHTTPRecord) async -> String {
        let escaped = { (s: String) in s.replacingOccurrences(of: "'", with: "'\\''") }
        var parts = ["curl -X \(record.method) '\(escaped(record.url))'"]

        for (key, value) in record.headers.sorted(by: { $0.key < $1.key }) {
            parts.append("  -H '\(key): \(escaped(value))'")
        }

        if let body = record.body, !body.isEmpty {
            parts.append("  -d '\(escaped(body))'")
        }

        return parts.joined(separator: " \\\n")
    }
}
