import Foundation

/// 在后台对日志快照应用筛选条件。
package struct ConsoleEntryFilter: Sendable, Equatable {
    let query: String
    let status: ConsoleStatusFilter
    let tag: String?

    package init(query: String, status: ConsoleStatusFilter, tag: String?) {
        self.query = query
        self.status = status
        self.tag = tag
    }

    package var isActive: Bool { !query.isEmpty || status != .all || tag != nil }

    @concurrent
    package static func tags(in entries: [PluginConsoleEntry]) async -> [String] {
        var seen = Set<String>()
        return entries.compactMap { seen.insert($0.tag).inserted ? $0.tag : nil }
    }

    @concurrent
    package func apply(to entries: [PluginConsoleEntry]) async -> [PluginConsoleEntry] {
        var result: [PluginConsoleEntry] = []
        for entry in entries {
            if Task.isCancelled { break }
            if let tag, entry.tag != tag { continue }
            switch status {
            case .all: break
            case .loading: guard entry.status == .loading else { continue }
            case .success: guard entry.status == .success else { continue }
            case .error: guard entry.status == .error else { continue }
            }
            if query.isEmpty || entry.tag.localizedStandardContains(query)
                || entry.method.localizedStandardContains(query)
                || contains(entry.errorMessage) || contains(entry.requestBody) || contains(entry.responseBody) {
                result.append(entry)
            }
        }
        return result
    }

    private func contains(_ value: String?) -> Bool {
        guard let value else { return false }
        let limit = ConsoleBodyPreview.byteLimit
        if value.utf8.count <= limit { return value.localizedStandardContains(query) }
        let prefix = SupportDiagnosticSanitizer.characterPrefix(of: value, maxBytes: limit)
        return String(prefix).localizedStandardContains(query)
    }
}

/// 控制台状态筛选选项。
package enum ConsoleStatusFilter: CaseIterable, Hashable, Sendable {
    case all, loading, success, error
}
