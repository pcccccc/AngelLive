import Foundation

public struct SearchShareInputDetector: Sendable {
    private static let explicitURLPattern = #"https?:\/\/[a-z0-9-]+(?:\.[a-z0-9-]+)+(?::\d+)?(?:\/[^\s]*)?"#
    private static let schemeLessPathURLPattern = #"(?<![a-z0-9@._-])(?:[a-z0-9-]+\.)+[a-z]{2,}(?::\d+)?\/[^\s]+"#
    private static let hostPattern = #"(?:(?:[a-z][a-z0-9+\-.]*):\/\/)?(?:www\.)?([a-z0-9-]+(?:\.[a-z0-9-]+)+)"#

    public static func isLikelyShareInput(
        _ text: String,
        platforms: [LiveParseJSPlatform]
    ) -> Bool {
        isLikelyShareInput(text, shareResolveRules: platforms.compactMap(\.shareResolve))
    }

    public static func isLikelyShareInput(
        _ text: String,
        shareResolveRules: [ManifestShareResolve] = []
    ) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if matchesPattern(explicitURLPattern, in: trimmed) {
            return true
        }

        if matchesShareResolveRules(trimmed, rules: shareResolveRules) {
            return true
        }

        if matchesPattern(schemeLessPathURLPattern, in: trimmed) {
            return true
        }

        return false
    }

    public static func shouldAutoSwitchToShare(
        newText: String,
        currentKind: RoomSearchKind,
        supportedKinds: [RoomSearchKind],
        userOverrodeToKeyword: Bool,
        platforms: [LiveParseJSPlatform]
    ) -> Bool {
        shouldAutoSwitchToShare(
            newText: newText,
            currentKind: currentKind,
            supportedKinds: supportedKinds,
            userOverrodeToKeyword: userOverrodeToKeyword,
            shareResolveRules: platforms.compactMap(\.shareResolve)
        )
    }

    public static func shouldAutoSwitchToShare(
        newText: String,
        currentKind: RoomSearchKind,
        supportedKinds: [RoomSearchKind],
        userOverrodeToKeyword: Bool,
        shareResolveRules: [ManifestShareResolve]
    ) -> Bool {
        guard currentKind == .keyword,
              supportedKinds.contains(.share),
              !userOverrodeToKeyword else {
            return false
        }
        return isLikelyShareInput(newText, shareResolveRules: shareResolveRules)
    }

    public static func matchesShareResolveRules(
        _ text: String,
        rules: [ManifestShareResolve]
    ) -> Bool {
        guard !rules.isEmpty else { return false }
        let normalizedText = text.lowercased()
        let inputHosts = extractHosts(from: normalizedText)

        for rule in rules {
            let hostMatched = normalizedValues(rule.hosts).contains { ruleHost in
                inputHosts.contains { inputHost in
                    inputHost == ruleHost || inputHost.hasSuffix(".\(ruleHost)")
                }
            }
            if hostMatched {
                return true
            }

            let keywordMatched = normalizedValues(rule.keywords).contains { keyword in
                normalizedText.contains(keyword)
            }
            if keywordMatched {
                return true
            }
        }
        return false
    }

    public static func extractHosts(from text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: hostPattern, options: [.caseInsensitive]) else {
            return []
        }

        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, options: [], range: range)
        var hosts: [String] = []
        var seen = Set<String>()

        for match in matches where match.numberOfRanges > 1 {
            guard let hostRange = Range(match.range(at: 1), in: text) else { continue }
            let host = String(text[hostRange]).trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard !host.isEmpty, !seen.contains(host) else { continue }
            seen.insert(host)
            hosts.append(host)
        }

        return hosts
    }

    public static func previewText(for text: String, maxLength: Int = 60) -> String {
        let collapsed = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard collapsed.count > maxLength else { return collapsed }
        return String(collapsed.prefix(max(1, maxLength - 1))) + "…"
    }

    private static func normalizedValues(_ values: [String]?) -> [String] {
        values?
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty } ?? []
    }

    private static func matchesPattern(_ pattern: String, in text: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return false
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }
}

public struct ClipboardPromptTracker: Sendable, Equatable {
    private var handledChangeCount: Int?
    private var handledNormalizedContent: String?

    public init() {}

    /// Pattern detection may complete on a private queue. Only the match flag
    /// crosses to the main actor, never the platform's pattern set or error.
    public nonisolated static func detectionHandler<Pattern: Hashable & SendableMetatype>(
        _ update: @escaping @MainActor @Sendable (Bool) -> Void
    ) -> @Sendable (Result<Set<Pattern>, any Error>) -> Void {
        { result in
            let matched = (try? result.get())?.isEmpty == false
            Task { @MainActor in update(matched) }
        }
    }

    public func shouldPrompt(changeCount: Int, content: String? = nil) -> Bool {
        if handledChangeCount == changeCount {
            return false
        }
        if let content {
            let normalized = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !normalized.isEmpty, handledNormalizedContent == normalized {
                return false
            }
        }
        return true
    }

    public mutating func markHandled(changeCount: Int, content: String? = nil) {
        handledChangeCount = changeCount
        if let content {
            let normalized = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !normalized.isEmpty {
                handledNormalizedContent = normalized
            }
        }
    }
}
