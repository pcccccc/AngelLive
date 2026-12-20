//
//  PluginConsoleView.swift
//  AngelLiveCore
//
//  开发者控制台主视图(跨端复用):头部 + 搜索 + 筛选 + 日志列表 + 详情 sheet。
//  各端的"容器"(iOS 浮动球+底部 sheet / macOS NSWindow / tvOS 设置页 push)在各端自己实现,
//  内容统一从这里走。
//

import SharedAssets
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

@available(iOS 17.0, macOS 14.0, tvOS 17.0, *)
public struct PluginConsoleView: View {
    @Bindable private var service: PluginConsoleService
    private let onClose: (() -> Void)?
    private let usesFullUIEmptyState: Bool

    @State private var searchText = ""
    @State private var query = ""
    @State private var availableTags: [String] = []
    @State private var matches: (filter: ConsoleEntryFilter, entries: [PluginConsoleEntry])?
    @State private var selectedStatus: ConsoleStatusFilter = .all
    @State private var selectedTag: String? = nil
    @FocusState private var isSearchFocused: Bool

    /// - Parameters:
    ///   - service: 共享 PluginConsoleService 实例(通常传 `.shared`)。
    ///   - onClose: 关闭按钮回调。传 nil 表示当前容器自己有关闭手段(如 macOS NSWindow 标题栏),
    ///     这种情况下视图不显示关闭按钮。
    public init(
        service: PluginConsoleService = .shared,
        usesFullUIEmptyState: Bool = false,
        onClose: (() -> Void)? = nil
    ) {
        self.service = service
        self.onClose = onClose
        self.usesFullUIEmptyState = usesFullUIEmptyState
    }

    public var body: some View {
        let entries = service.entries
        let filter = ConsoleEntryFilter(query: query, status: selectedStatus, tag: selectedTag)
        let update = FilterUpdate(filter: filter, revision: service.entriesRevision, service: ObjectIdentifier(service))
        let filteredEntries = filter.isActive ? matches?.entries ?? [] : entries
        VStack(spacing: 0) {
            header
            if !entries.isEmpty {
                searchBar
                filterChipsRow
            }
            if entries.isEmpty {
                if usesFullUIEmptyState {
                    FullUIEmptyStateView(icon: .fileText, tone: .neutral, surface: .overlay,
                                         title: "暂无插件调用记录", message: "插件运行时日志将在此显示")
                } else {
                    emptyState
                }
            } else if filter.isActive && matches?.filter != filter {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredEntries.isEmpty {
                if usesFullUIEmptyState {
                    FullUIEmptyStateView(icon: .search, tone: .neutral, surface: .overlay, title: "没有匹配的记录") {
                        clearFilterButton
                    }
                } else {
                    noMatchState
                }
            } else {
                entryList(filteredEntries)
            }
        }
        .task(id: searchText) {
            let text = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled else { return }
            query = text
        }
        // Tags are immutable. The service only prepends, evicts the tail, or clears.
        .task(id: entries.first?.id) {
            let tags = await ConsoleEntryFilter.tags(in: entries)
            guard !Task.isCancelled else { return }
            if tags != availableTags { availableTags = tags }
        }
        .task(id: update) {
            guard filter.isActive, !entries.isEmpty else {
                if matches != nil { matches = nil }
                return
            }
            let result = await filter.apply(to: entries)
            guard !Task.isCancelled, update.revision == service.entriesRevision else { return }
            matches = (filter, result)
        }
    }

    private struct FilterUpdate: Equatable {
        let filter: ConsoleEntryFilter
        let revision: UInt64
        let service: ObjectIdentifier
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "ladybug.fill")
                .font(.system(size: 16))
                .foregroundStyle(.red)

            Text("插件控制台")
                .font(.system(.headline, design: .rounded))

            Spacer()

            if !service.entries.isEmpty {
                headerIconButton(systemName: "trash") {
                    withAnimation { service.clear() }
                }
            }

            if let onClose {
                headerIconButton(systemName: "xmark", isSmall: true, action: onClose)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func headerIconButton(systemName: String, isSmall: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: isSmall ? 10 : 13, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(.thinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 搜索栏

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
            TextField("搜索 tag / method / 内容", text: $searchText)
                .font(.system(.subheadline, design: .rounded))
                .textFieldStyle(.plain)
                .autocorrectionDisabled(true)
                .focused($isSearchFocused)
                #if !os(macOS)
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                #endif
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.secondary.opacity(0.12), in: Capsule())
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    // MARK: - 筛选 chips

    private var filterChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(ConsoleStatusFilter.allCases, id: \.self) { filter in
                    chip(
                        text: filter.label,
                        isSelected: selectedStatus == filter,
                        accent: filter.accent
                    ) {
                        selectedStatus = filter
                    }
                }

                Rectangle()
                    .fill(.secondary.opacity(0.25))
                    .frame(width: 1, height: 16)
                    .padding(.horizontal, 4)

                chip(
                    text: "全部",
                    isSelected: selectedTag == nil,
                    accent: .secondary
                ) {
                    selectedTag = nil
                }
                ForEach(availableTags, id: \.self) { tag in
                    chip(
                        text: tag,
                        isSelected: selectedTag == tag,
                        accent: ConsoleColorPalette.color(forTag: tag)
                    ) {
                        selectedTag = (selectedTag == tag) ? nil : tag
                    }
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.bottom, 8)
    }

    private func chip(
        text: String,
        isSelected: Bool,
        accent: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(text)
                .font(.system(.caption, design: .rounded))
                .fontWeight(isSelected ? .semibold : .medium)
                .foregroundStyle(isSelected ? .white : .secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule().fill(
                        isSelected
                            ? accent.opacity(0.9)
                            : Color.secondary.opacity(0.12)
                    )
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 空态 / 列表

    private var emptyState: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "text.magnifyingglass")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tertiary)
            Text("暂无插件调用记录")
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(.secondary)
            Text("插件运行时日志将在此显示")
                .font(.caption)
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var noMatchState: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.tertiary)
            Text("没有匹配的记录")
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(.secondary)
            clearFilterButton
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var clearFilterButton: some View {
        Button("清除筛选") {
            searchText = ""
            selectedStatus = .all
            selectedTag = nil
        }
        .font(.caption)
    }

    private func entryList(_ filteredEntries: [PluginConsoleEntry]) -> some View {
        List {
            ForEach(filteredEntries) { entry in
                row(for: entry)
            }
        }
        .listStyle(.plain)
        #if !os(tvOS)
        .scrollContentBackground(.hidden)
        #endif
    }

    @ViewBuilder
    private func row(for entry: PluginConsoleEntry) -> some View {
        let base = ConsoleEntryRow(entry: entry)
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            .listRowBackground(Color.clear)
        #if os(tvOS)
        // tvOS 的 List 不提供 listRowSeparatorTint,直接挂 base 即可。
        base
        #else
        base.listRowSeparatorTint(.secondary.opacity(0.15))
        #endif
    }
}

// MARK: - 状态筛选

/// 在后台对日志快照应用筛选条件。
struct ConsoleEntryFilter: Sendable, Equatable {
    let query: String
    let status: ConsoleStatusFilter
    let tag: String?

    var isActive: Bool { !query.isEmpty || status != .all || tag != nil }

    @concurrent
    static func tags(in entries: [PluginConsoleEntry]) async -> [String] {
        var seen = Set<String>()
        return entries.compactMap { seen.insert($0.tag).inserted ? $0.tag : nil }
    }

    @concurrent
    func apply(to entries: [PluginConsoleEntry]) async -> [PluginConsoleEntry] {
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
enum ConsoleStatusFilter: CaseIterable, Hashable, Sendable {
    case all, loading, success, error

    var label: String {
        switch self {
        case .all:     return "全部"
        case .loading: return "进行中"
        case .success: return "成功"
        case .error:   return "失败"
        }
    }

    var accent: Color {
        switch self {
        case .all:     return .secondary
        case .loading: return .orange
        case .success: return .green
        case .error:   return .red
        }
    }
}

// MARK: - 颜色调色板

/// tag → 颜色。宿主功能域固定配色,其它(插件 ID)一律灰。
enum ConsoleColorPalette {
    static func color(forTag tag: String) -> Color {
        switch tag {
        case "Favorite":      return .pink
        case "FavoriteSync":  return .purple
        case "Danmaku":       return .teal
        case "Player":        return .indigo
        case "Plugin":        return .blue
        case "Credential":    return .yellow
        default:              return .gray
        }
    }
}

// MARK: - 共享时间格式

let consoleTimeFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss.SSS"
    return f
}()

// MARK: - 跨端 View helper

extension View {
    /// tvOS 没有 textSelection,直接 no-op。
    @ViewBuilder
    func consoleSelectableText() -> some View {
        #if !os(tvOS)
        self.textSelection(.enabled)
        #else
        self
        #endif
    }
}

/// tvOS 没有 DisclosureGroup,这里退化成"标题 + 内容"的常驻折叠态。
struct ConsoleDisclosure<Content: View>: View {
    let title: String
    let content: () -> Content

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(.caption, design: .rounded))
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
            content()
        }
        #else
        DisclosureGroup(title, content: content)
            .font(.system(.caption, design: .rounded))
        #endif
    }
}

// MARK: - 跨端剪贴板

enum ConsolePasteboard {
    static func copy(_ string: String) {
        #if canImport(UIKit) && !os(tvOS)
        UIPasteboard.general.string = string
        #elseif canImport(AppKit)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(string, forType: .string)
        #endif
        // tvOS: 无系统剪贴板,静默丢弃
    }

    static var isAvailable: Bool {
        #if canImport(UIKit) && !os(tvOS)
        return true
        #elseif canImport(AppKit)
        return true
        #else
        return false
        #endif
    }
}
