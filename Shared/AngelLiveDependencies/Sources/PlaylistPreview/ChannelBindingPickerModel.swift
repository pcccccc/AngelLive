import AngelLiveCore
import SwiftUI

@MainActor @Observable
public final class ChannelBindingPickerModel {
    struct Source: Hashable, Identifiable {
        let id: String
        let host: String
    }

    struct Item: Identifiable, Equatable {
        struct ID: Hashable {
            let source: String
            let xml: String
        }
        let id: ID
        let name: String
        let host: String
        let preview: String
        let ambiguous: Bool
        var choice: ChannelBindingOverride { .manual(sourceKey: id.source, xmlChannelID: id.xml) }
    }

    struct Search: Equatable {
        let text: String
        let sources: [Source]
        let revision: UUID
        let name: String
        let tvgID: String

        var terms: [String] {
            let family = name.dropLast(name.reversed().prefix { $0.isNumber || $0.isWhitespace }.count)
            var terms = [String]()
            for term in [tvgID, name, String(family)] where !term.isEmpty && !terms.contains(term) {
                terms.append(term)
            }
            return terms
        }
    }

    public var presented = false
    public private(set) var choice: ChannelBindingOverride = .automatic
    public private(set) var reason: BindingReason = .unmatched
    public var unbound: Bool { choice == .unbound && reason != .needsRebind }
    public var manual: Bool { if case .manual = choice { true } else { false } }
    public var warning: String? {
        switch reason {
        case .needsRebind: "原绑定频道在最新节目源中已失效"
        case .ambiguous: "检测到多个同名节目单频道，请确认"
        default: nil
        }
    }

    public internal(set) var name = ""
    public internal(set) var group = ""
    public internal(set) var tvgID = ""
    var artwork: PlaylistArtwork?
    var query = ""
    var source: String?
    var sources: [Source] = []
    var chosen: Item.ID?
    var results: [Item] = []
    var recommended: [Item] = []
    var total = 0
    var resultsTitle: String {
        search.text.isEmpty ? "其他节目单频道 (\(max(0, total - recommended.count)))" : "搜索结果"
    }
    var busy = false
    var saving = false
    var error: String?
    var feedback = 0
    var refreshed = UUID()
    var canLoadMore: Bool { !cursors.isEmpty }
    var search: Search {
        .init(text: query.trimmingCharacters(in: .whitespacesAndNewlines),
              sources: sources.filter { source == nil || source == $0.id }, revision: refreshed, name: name, tvgID: tvgID)
    }
    public var status: String {
        if warning != nil { return "需重新确认" }
        return unbound ? "不关联" : (manual ? "已手动绑定" : "自动匹配")
    }

    private var cursors: [String: GuideChannelCursor] = [:]
    @ObservationIgnored private var listed = Set<Item.ID>()
    private let channel: PlaylistChannelID?
    private var key: ChannelKey?
    private var lastBinding: GuideNowNext?
    private var request = UUID()
    private var session = UUID()
    private var applied = false
    #if DEBUG
    var samples: [Item] = []
    #endif

    init(channel: PlaylistChannelID?) { self.channel = channel }

    func sync(key: ChannelKey?, binding: GuideNowNext?, saved: BindingDiagnostics?, statuses: [GuideSourceStatus]) {
        self.key = key
        var labels: [String: Int] = [:]
        sources = statuses.map { status in
            labels[status.host, default: 0] += 1
            let index = labels[status.host, default: 0]
            return Source(id: status.sourceKey, host: index == 1 ? status.host : "\(status.host) \(index)")
        }
        if !sources.contains(where: { $0.id == source }) { source = nil }
        lastBinding = binding
        if saving && (!applied || binding?.binding.choice != choice) { return }
        choice = binding?.binding.choice ?? saved?.choice ?? .automatic
        reason = binding?.reason ?? saved?.reason ?? .unmatched
        chosen = nil
        if let source = binding?.matchedSourceKey, let xml = binding?.matchedXMLChannelID {
            chosen = Item.ID(source: source, xml: xml)
        }
    }

    public func open() {
        guard !saving else { return }
        session = UUID()
        source = nil
        query = ""
        results = []
        recommended = []
        if channel != nil { name = ""; group = ""; tvgID = ""; artwork = nil }
        error = nil
        presented = true
    }

    public func summary() async {
        guard let channel else { return }
        let catalog = await PlaylistPlatformService.shared.cachedCatalog(instanceID: channel.instanceID)
        guard !Task.isCancelled, let catalog,
              let info = catalog.channels.first(where: { $0.roomID == channel.roomID }) else { return }
        name = info.name
        tvgID = info.metadata.tvgID ?? ""
        group = info.group
        var url = info.logo.flatMap(URL.init(string:))
        if url == nil, let lastBinding {
            url = try? await GuideRepository.shared.channelLogoURL(for: lastBinding)
        }
        guard let url, let key, !Task.isCancelled else { return }
        let value = try? await PlaylistArtworkProvider.shared.artwork(url: url, instanceID: channel.instanceID,
            revision: catalog.sourceRevision, scope: key.scope, pixels: 132)
        if !Task.isCancelled { artwork = value }
    }

    func load(_ search: Search) async {
        let token = UUID()
        request = token
        error = nil
        busy = true
        total = 0
        results = []
        recommended = []
        cursors = [:]
        listed.removeAll()
        defer { if token == request { busy = false } }
        #if DEBUG
        if channel == nil {
            let matches = samples.filter { item in
                search.sources.contains { $0.id == item.id.source } &&
                    (search.text.isEmpty || Self.matches(item, term: search.text))
            }
            total = matches.count
            if search.text.isEmpty {
                let terms = search.terms
                recommend(matches.filter { item in terms.contains { Self.matches(item, term: $0) } }, for: search)
            }
            appendPage(matches)
            return
        }
        #endif
        guard let channel else { return }
        do {
            if !search.text.isEmpty { try await Task.sleep(for: .milliseconds(140)) }
            if search.text.isEmpty {
                let picks = try await recommendations(channel, search: search)
                guard request == token, !Task.isCancelled else { return }
                recommend(picks, for: search)
            }
            try await page(search, channel: channel, first: true, token: token)
        } catch {
            if !Task.isCancelled, token == request { self.error = "频道索引已更新，请重新查询。" }
        }
    }

    private func recommendations(_ channel: PlaylistChannelID, search: Search) async throws -> [Item] {
        var picks: [Item] = []
        for term in search.terms {
            for source in search.sources {
                try Task.checkCancellation()
                let page = try await GuideRepository.shared.searchChannels(instanceID: channel.instanceID,
                    sourceKey: source.id, query: term, limit: 5)
                picks += page.channels.map { Self.item($0, source: source) }
            }
        }
        return picks
    }

    // 跨来源先比较精确命中，再比较前缀。同分保留配置顺序和索引顺序。
    private func recommend(_ items: [Item], for search: Search) {
        func rank(_ item: Item) -> Int {
            let options: String.CompareOptions = [.caseInsensitive, .widthInsensitive]
            if !search.tvgID.isEmpty, item.id.xml.compare(search.tvgID, options: options) == .orderedSame { return 0 }
            if !search.name.isEmpty, item.name.compare(search.name, options: options) == .orderedSame { return 1 }
            if !search.name.isEmpty, Self.matches(item, term: search.name) { return 2 }
            return 3
        }
        let ordered = items.filter { !$0.ambiguous }.sorted { rank($0) < rank($1) }
        for item in ordered where listed.insert(item.id).inserted {
            recommended.append(item)
            if recommended.count == 3 { break }
        }
    }

    // 推荐项可能在任意索引页再次出现。组合键允许不同来源使用相同的 XML ID。
    func appendPage(_ page: [Item]) {
        results += page.filter { listed.insert($0.id).inserted }
    }

    func more() async {
        guard let channel, !busy, canLoadMore else { return }
        let token = request
        busy = true
        defer { if token == request { busy = false } }
        do { try await page(search, channel: channel, first: false, token: token) }
        catch {
            guard !Task.isCancelled, token == request else { return }
            cursors = [:]
            self.error = "节目源已更新，请重新查询。"
        }
    }

    private func page(_ search: Search, channel: PlaylistChannelID, first: Bool, token: UUID) async throws {
        var additions: [Item] = []
        var pages = cursors
        var count = total
        for source in search.sources where first || pages[source.id] != nil {
            try Task.checkCancellation()
            let page = try await GuideRepository.shared.searchChannels(instanceID: channel.instanceID,
                sourceKey: source.id, query: search.text, limit: 30, cursor: pages[source.id])
            guard token == request, !Task.isCancelled else { return }
            count += page.total ?? 0
            additions += page.channels.map { Self.item($0, source: source) }
            pages[source.id] = page.cursor
        }
        guard token == request, !Task.isCancelled else { return }
        appendPage(additions)
        total = count
        cursors = pages
    }

    static func matches(_ item: Item, term: String) -> Bool {
        [item.id.xml, item.name].contains { $0.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .hasPrefix(term.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)) }
    }

    private static func item(_ result: GuideChannelResult, source: Source) -> Item {
        let preview: String
        if let current = result.current.map(PlaylistProgramme.init) {
            preview = "正在播：\(current.title)（\(current.timeRange)）"
        } else if let next = result.next.map(PlaylistProgramme.init) {
            preview = "接下来 \(PlaylistProgramme.time(next.start)) · \(next.title)"
        } else { preview = "暂无节目预告" }
        return Item(id: .init(source: source.id, xml: result.xmlChannelID), name: result.displayName,
                    host: source.host, preview: preview, ambiguous: result.isAmbiguous)
    }

    func choose(_ value: ChannelBindingOverride) {
        guard !saving else { return }
        saving = true
        applied = false
        error = nil
        let stamp = session
        #if DEBUG
        if channel == nil { confirm(value, session: stamp); return }
        #endif
        guard let key else {
            self.error = "请先启用节目源并刷新频道索引。"
            saving = false
            return
        }
        Task {
            let repo = GuideRepository.shared
            do {
                switch value {
                case .automatic: try await repo.clearManualBinding(for: key)
                case .unbound: try await repo.setChannelUnbound(key)
                case .manual(let source, let xml):
                    try await repo.applyManualBinding(for: key, sourceKey: source, xmlChannelID: xml) {
                        Task { @MainActor in self.confirm(value, session: stamp) }
                    }
                }
                confirm(value, session: stamp)
            } catch {
                guard stamp == session, !applied else { return }
                saving = false
                self.error = "当前频道或节目源已变更，请刷新后重新选择。"
            }
        }
    }

    private func confirm(_ value: ChannelBindingOverride, session stamp: UUID) {
        guard session == stamp, !applied else { return }
        applied = true
        choice = value
        chosen = nil
        switch value {
        case .manual(let source, let xml):
            reason = .manual
            chosen = .init(source: source, xml: xml)
        case .automatic: reason = .unmatched
        case .unbound: reason = .unbound
        }
        if let lastBinding, lastBinding.binding.choice == choice {
            reason = lastBinding.reason
            if let source = lastBinding.matchedSourceKey, let xml = lastBinding.matchedXMLChannelID {
                chosen = Item.ID(source: source, xml: xml)
            }
        }
        feedback += 1
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard stamp == session else { return }
            saving = false
            presented = false
        }
    }

    #if DEBUG
    func seed(_ value: ChannelBindingOverride, reason: BindingReason) {
        self.choice = value
        self.reason = reason
        if case .manual(let source, let xml) = value { chosen = .init(source: source, xml: xml) }
    }
    #endif
}
