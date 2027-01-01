import AngelLiveCore
import Foundation
import Observation

/// 编辑草稿与已授权的下载来源分离。关闭开关只折叠表单，取消编辑不启动任何新地址的请求。
@MainActor @Observable
public final class PlaylistGuideDraft {
    public init() {}

    public struct Source: Identifiable, Equatable {
        public let candidate: PlaylistGuideCandidate
        public let manual: ManualGuideSource?
        public var id: String { candidate.reference }
    }

    public struct Health {
        public enum Kind { case idle, ready, loading, failed }
        public var kind: Kind
        public var text: String

        static func status(_ source: GuideSourceStatus) -> Self {
            switch source.phase {
            case .waiting: return .init(kind: .idle, text: "等待更新")
            case .downloading, .indexing: return .init(kind: .loading, text: "正在同步节目单…")
            case .failed: return .init(kind: .failed, text: "同步失败：" + message(source.issue))
            case .ready:
                let age = source.succeededAt.map { $0.formatted(.relative(presentation: .numeric)) } ?? ""
                let text = "已匹配 \(source.matched)/\(source.channelCount) 台 · \(source.programmeCount.formatted()) 条节目"
                return .init(kind: .ready, text: text + (age.isEmpty ? "" : " · " + age))
            }
        }

        private static func message(_ issue: GuideIssue?) -> String {
            switch issue {
            case .accessDenied: "访问被拒绝"
            case .compression: "压缩文件无效"
            case .invalidAddress: "地址无效"
            case .malformedXML: "XML 解析失败"
            case .rateLimited: "请求频繁，请稍后重试"
            case .offline: "网络不可用"
            case .limit: "文件超出限制"
            case .space: "存储空间不足"
            case .emptyImport: "没有有效节目"
            case .response: "服务器响应异常"
            case .database, .incompatibleSchema: "无法更新本地索引"
            default: "暂时无法更新"
            }
        }
    }

    public struct Coverage {
        public var matched = 0
        public var total = 0
        public var programmes = 0
        public var updated: Date?
    }

    public var enabled = false
    public internal(set) var automatic: [String: Bool] = [:]
    public internal(set) var manual: [ManualGuideSource] = []
    public var frequency = GuideFrequency.twelveHours
    public internal(set) var discovered: [PlaylistGuideCandidate] = []
    public internal(set) var channelCount = 0
    public internal(set) var coverage = Coverage()
    public var displayedCoverage: Coverage {
        newAddress ? Coverage(total: channelCount) : coverage
    }
    public internal(set) var health: [String: Health] = [:]
    public internal(set) var editor: String?
    public var address = ""
    public internal(set) var error: String?
    public internal(set) var unavailable = false
    public internal(set) var loaded = false
    public internal(set) var refreshing = Set<String>()
    #if DEBUG
    var isFixture = false
    #endif
    private var baseline: GuideSettings?
    private var newAddress = false
    private var sourceKeys: [String: String] = [:]
    private var savedCatalog: PlaylistCatalogSnapshot?
    private var readID = UUID()
    private var pendingChange = false
    private var storedManual: [ManualGuideSource] = []
    private var savedAutomatic: [String: Bool] = [:]
    private var savedEnabled = false

    public var changed: Bool {
        enabled != (baseline?.enabled ?? false) || frequency != (baseline?.frequency ?? .twelveHours)
            || automatic != (baseline?.automatic ?? [:]) || manual != (baseline?.manual ?? [])
            || pendingChange
    }

    public var automaticRows: [Source] {
        discovered.map { .init(candidate: $0, manual: nil) }
    }
    public var customRows: [Source] {
        manual.map { .init(candidate: $0.candidate, manual: $0) }
    }

    public func load(_ instance: PlaylistInstance?) async {
        guard !loaded else { return }
        defer { if !Task.isCancelled { loaded = true } }
        guard let instance else { return }
        do {
            let settings = try await GuideSettingsStore.shared.settings(for: instance)
            let catalog = await PlaylistPlatformService.shared.cachedCatalog(instanceID: instance.id)
            guard !Task.isCancelled else { return }
            baseline = settings
            enabled = settings.enabled
            frequency = settings.frequency
            manual = settings.manual
            automatic = settings.automatic
            savedCatalog = catalog
            discovered = catalog?.candidates ?? []
            channelCount = catalog?.channels.count ?? 0
        } catch {
            unavailable = true
            self.error = "暂时无法读取节目单设置，请稍后重试。"
        }
    }

    public func sourceDidChange(_ changed: Bool, preview: PlaylistPreview?) {
        if changed && !newAddress && baseline != nil {
            storedManual = manual
            savedAutomatic = automatic
            savedEnabled = enabled
            enabled = false
            automatic = [:]
            manual = []
            pendingChange = false
            cancelEditor()
        } else if !changed && newAddress {
            manual = storedManual
            automatic = savedAutomatic
            enabled = savedEnabled
            cancelEditor()
        }
        if changed && preview == nil { automatic.removeAll() }
        newAddress = changed
        discovered = changed ? (preview?.guideCandidates ?? []) : (savedCatalog?.candidates ?? [])
        channelCount = changed ? (preview?.channelCount ?? 0) : (savedCatalog?.channels.count ?? 0)
    }

    public func refreshCatalog(_ instance: PlaylistInstance) async {
        let catalog = await PlaylistPlatformService.shared.cachedCatalog(instanceID: instance.id)
        guard !Task.isCancelled else { return }
        savedCatalog = catalog
        if !newAddress { sourceDidChange(false, preview: nil) }
    }

    public func observe(_ id: UUID) async {
        let events = await GuideRepository.shared.changes()
        await read(id)
        for await _ in events {
            if Task.isCancelled { return }
            await read(id)
        }
    }

    private func read(_ id: UUID) async {
        let stamp = UUID()
        readID = stamp
        do {
            let summary = try await GuideRepository.shared.summary(instanceID: id)
            guard !Task.isCancelled, stamp == readID else { return }
            sourceKeys = [:]
            health = [:]
            for status in summary.sources {
                sourceKeys[status.reference] = status.sourceKey
                health[status.reference] = Health.status(status)
            }
            coverage = .init(matched: summary.matched, total: summary.channelCount,
                             programmes: summary.programmes, updated: summary.lastUpdate)
        } catch {
            if !Task.isCancelled { self.error = "无法读取节目单索引。" }
        }
    }

    public func selected(_ source: Source) -> Bool { source.manual?.enabled ?? (automatic[source.id] == true) }

    public func toggle(_ source: Source) {
        if source.manual == nil {
            automatic[source.id] = !selected(source)
        } else if let index = manual.firstIndex(where: { $0.reference == source.id }) {
            manual[index].enabled.toggle()
        }
    }

    public func begin(_ source: Source? = nil) {
        editor = source?.id ?? ""
        address = source?.manual?.address ?? ""
        error = nil
    }

    public func cancelEditor() {
        address = ""
        editor = nil
        error = nil
    }

    public func applyAddress() {
        guard let editor else { return }
        let new = ManualGuideSource(address: address.trimmingCharacters(in: .whitespacesAndNewlines))
        guard new.candidate.host != nil else { error = "请输入有效的 HTTP 或 HTTPS 地址。"; return }
        guard !discovered.contains(where: { $0.reference == new.reference }),
              !manual.contains(where: { $0.reference == new.reference && $0.reference != editor }) else {
            error = "该节目源已在列表中。"
            return
        }
        if editor.isEmpty {
            manual.append(new)
        } else if let index = manual.firstIndex(where: { $0.reference == editor }) {
            manual[index].address = new.address
        }
        cancelEditor()
    }

    public func delete(_ id: String) {
        if editor == id { cancelEditor() }
        manual.removeAll { $0.reference == id }
    }

    public func neighbor(of source: Source, offset: Int) -> String? {
        guard let index = manual.firstIndex(where: { $0.reference == source.id }),
              manual.indices.contains(index + offset) else { return nil }
        return manual[index + offset].reference
    }

    public func move(_ id: String, to target: String) {
        guard let from = manual.firstIndex(where: { $0.reference == id }),
              let to = manual.firstIndex(where: { $0.reference == target }), from != to else { return }
        let item = manual.remove(at: from)
        manual.insert(item, at: to)
    }

    public func status(_ source: Source) -> Health {
        if !selected(source) { return .init(kind: .idle, text: "未启用") }
        if refreshing.contains(source.id) { return .init(kind: .loading, text: "正在同步节目单…") }
        if !newAddress, let status = health[source.id] { return status }
        return .init(kind: .idle, text: "保存后可更新")
    }

    public func refresh(_ single: Source?) async {
        guard refreshing.isEmpty else { return }
        let enabled = (single.map { [$0] } ?? (automaticRows + customRows)).filter { selected($0) }
        guard !enabled.isEmpty else { error = "请先启用节目源。"; return }
        #if DEBUG
        if isFixture {
            refreshing = Set(enabled.map(\.id))
            defer { refreshing.removeAll() }
            try? await Task.sleep(for: .seconds(2))
            return
        }
        #endif
        guard !newAddress, enabled.allSatisfy({ sourceKeys[$0.id] != nil }) else {
            error = "请先保存播放列表，再更新新增的节目源。"
            return
        }
        error = nil
        refreshing = Set(enabled.map(\.id))
        defer { refreshing.removeAll() }
        for source in enabled {
            guard !Task.isCancelled, let key = sourceKeys[source.id] else { return }
            do { try await GuideRepository.shared.refresh(sourceKey: key) }
            catch { continue } // 具体错误通过来源状态展示。
        }
    }

    public func save(for instance: PlaylistInstance) async throws {
        #if DEBUG
        guard !isFixture else { return }
        #endif
        guard !unavailable, changed else { return }
        var value = GuideSettings(instance: instance)
        value.manual = manual
        value.enabled = enabled
        value.automatic = automatic
        value.frequency = frequency
        var seen = Set<String>()
        value.order = (automaticRows + customRows).map(\.id).filter { seen.insert($0).inserted }
        if baseline?.sourceRevision == value.sourceRevision {
            value.sourceFrequencies = baseline?.sourceFrequencies.filter { seen.contains($0.key) } ?? [:]
        }
        pendingChange = true
        try await GuideSettingsStore.shared.save(value)
        pendingChange = false
        baseline = value
    }
}

public extension GuideFrequency {
    var guideTitle: String {
        switch self {
        case .manual: "手动"
        case .sixHours: "每 6 小时"
        case .twelveHours: "每 12 小时"
        case .daily: "每日"
        }
    }
}

public extension PlaylistGuideDraft {
    static let syncNote = "节目源地址、启停开关与优先级排序将随 iCloud 自动同步；下载的节目单缓存仅保存在本机。"

    var coverageTitle: String {
        let summary = displayedCoverage
        let total = channelCount > 0 ? channelCount : summary.total
        return "有效覆盖 \(summary.matched) / \(total) 个频道"
    }

    var coverageDetail: String {
        let summary = displayedCoverage
        let updated = summary.updated.map { " · 上次更新 " + PlaylistProgramme.time($0) } ?? ""
        return "共 \(summary.programmes.formatted()) 条有效节目\(updated)"
    }
}
