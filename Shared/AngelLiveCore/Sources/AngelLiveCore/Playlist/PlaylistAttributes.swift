import Foundation

/// 同一个节目源键可以出现多次，不能先转成字典。
struct PlaylistAttributes {
    private(set) var entries: [(key: String, value: String)] = []
    private(set) var name = ""

    var values: [String: String] {
        Dictionary(entries.map { ($0.key, $0.value) }, uniquingKeysWith: { _, last in last })
    }

    init(_ input: Substring, hasDisplayName: Bool) {
        var rest = input
        while !rest.isEmpty {
            rest = rest.drop(while: \.isWhitespace)
            if hasDisplayName, rest.first == "," {
                name = rest.dropFirst().trimmingCharacters(in: .whitespaces)
                return
            }
            let key = rest.prefix { !$0.isWhitespace && $0 != "=" && $0 != "," }
            if key.isEmpty {
                rest = rest.dropFirst()
                continue
            }
            rest = rest[key.endIndex...].drop(while: \.isWhitespace)
            guard rest.first == "=" else { continue }
            rest = rest.dropFirst().drop(while: \.isWhitespace)
            var value = ""
            if let quote = rest.first, quote == "\"" || quote == "'" {
                rest.removeFirst()
                while let char = rest.popFirst() {
                    if char == quote { break }
                    if char == "\\", rest.first == quote {
                        value.append(rest.removeFirst())
                    } else {
                        value.append(char)
                    }
                }
            } else {
                let token = rest.prefix { !$0.isWhitespace && (!hasDisplayName || $0 != ",") }
                value = String(token)
                rest = rest[token.endIndex...]
            }
            entries.append((key.lowercased(), value.trimmingCharacters(in: .whitespaces)))
        }
    }

    var candidates: [PlaylistGuideCandidate] {
        entries.filter { ["url-tvg", "x-tvg-url", "tvg-url"].contains($0.key) }
            .flatMap { Self.addresses($0.value) }.map(PlaylistGuideCandidate.init)
    }

    private static func addresses(_ value: String) -> [String] {
        var result: [String] = []
        var start = value.startIndex
        for index in value.indices where value[index] == "," {
            let suffix = value[value.index(after: index)...].drop(while: \.isWhitespace)
            let prefix = suffix.prefix(8).lowercased()
            if prefix.hasPrefix("https://") || prefix.hasPrefix("http://") {
                result.append(value[start..<index].trimmingCharacters(in: .whitespaces))
                start = suffix.startIndex
            }
        }
        result.append(value[start...].trimmingCharacters(in: .whitespaces))
        return result
    }
}
