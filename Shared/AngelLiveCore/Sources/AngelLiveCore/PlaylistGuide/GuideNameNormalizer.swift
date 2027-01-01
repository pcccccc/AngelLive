import Foundation

enum GuideNameNormalizer {
    static func id(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    static func name(_ text: String) -> String {
        id(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func compact(_ text: String) -> String {
        text.filter { !$0.isWhitespace && !"-‐‑–—".contains($0) }
    }

    /// 只剥离末尾完整清晰度词。保留语言、地区、数字以及其它括号。
    static func stripped(_ text: String) -> String {
        var result = text
        for _ in 0..<3 {
            let shorter = result.replacing(
                /(?:[\s._\-‐‑–—]+(?:(?:f|u)?hd|4k|1080p)|\((?:(?:f|u)?hd|4k|1080p)\)|\[(?:(?:f|u)?hd|4k|1080p)\])$/,
                with: ""
            ).trimmingCharacters(in: .whitespaces)
            guard !shorter.isEmpty, shorter != result else { break }
            result = shorter
        }
        return result
    }

    enum Kind: Int, CaseIterable { case exactID, normalizedID, name, compact, weak }

    static func variants(_ text: String) -> [(Kind, String)] {
        let full = name(text)
        let stripped = stripped(full)
        return [(.name, full), (.compact, compact(full)), (.weak, compact(stripped))]
    }
}
