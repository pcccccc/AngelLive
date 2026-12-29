//
//  SearchView.swift
//  AngelLiveMacOS
//
//  Created by pc on 11/11/25.
//  Supported by AI助手Claude
//

import AppKit
import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

struct MacPlatformSearchView: View {
    let platform: Platformdescription
    @State private var viewModel = SearchViewModel()

    var body: some View {
        NavigationStack {
            SearchView(platform: platform)
                .environment(viewModel)
                .macSettingsPage("在\(platform.title)中搜索")
        }
        .macSettingsSheetPresentation()
        .frame(minWidth: 640, idealWidth: 720, minHeight: 460, idealHeight: 540)
    }
}

struct SearchView: View {
    @Environment(SearchViewModel.self) private var viewModel
    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @Environment(StreamBookmarkService.self) private var bookmarkService
    @FocusState private var searchFieldFocused: Bool
    @State private var searchRequest = SearchRequestModel.makeLiveModel()
    @State private var refreshCoordinator = ManualRefreshCoordinator()
    @State private var authenticationRecoveryRequest: AuthenticationRecoveryRequest?
    private enum KindChangeBehavior {
        case normal
        case preserveTextOnly
        case preserveSearch
    }

    @State private var searchKind: RoomSearchKind
    @State private var availableSearchKinds: [RoomSearchKind]?
    @State private var availableShareRules: [ManifestShareResolve] = []
    @State private var nativeRevision: UInt = 0
    @State private var kindChangeBehavior: KindChangeBehavior = .normal
    @State private var userOverrodeToKeyword = false
    @State private var clipboardSuggestion: (changeCount: Int, text: String)?
    private static var clipboardTracker = ClipboardPromptTracker()
    private var historyStore: SearchHistoryStore { SearchHistoryStore.shared }
    private let platform: Platformdescription?
    private let isSelected: Bool

    private var searchKinds: [RoomSearchKind] { availableSearchKinds ?? [] }

    init(platform: Platformdescription? = nil, isSelected: Bool = true) {
        self.platform = platform
        self.isSelected = isSelected
        _searchKind = State(initialValue: platform == nil ? .share : .keyword)
    }

    @concurrent
    private static func loadSearchCapabilities(
        installedPluginIDs: [String],
        platformID: String?
    ) async -> (kinds: [RoomSearchKind], shareRules: [ManifestShareResolve]) {
        let sources = SandboxPluginCatalog.availablePlatforms(installedPluginIds: installedPluginIDs)
        var kinds = Set<RoomSearchKind>()
        var rules: [ManifestShareResolve] = []
        for source in sources where platformID == nil || source.pluginId == platformID {
            let options = RoomSearchKind.platformOptions(for: source.liveType)
            kinds.formUnion(options)
            if options.contains(.share), let rule = source.shareResolve {
                rules.append(rule)
            }
        }
        return ([.share, .keyword].filter(kinds.contains), rules)
    }

    private func invalidateNativeResults() {
        nativeRevision &+= 1
        searchRequest.clear()
    }

    var body: some View {
        @Bindable var viewModel = viewModel

        Group {
            if availableSearchKinds?.isEmpty == true {
                ErrorView.empty(
                    title: "暂无可搜索的来源",
                    message: "请在“全部配置”中添加支持搜索的来源。",
                    symbolName: "magnifyingglass.circle",
                    tint: .secondary
                )
            } else if platform == nil {
                searchContent
                    .searchable(text: $viewModel.searchText, prompt: searchPrompt)
                    .onSubmit(of: .search, performSearch)
            } else {
                searchContent
            }
        }
        .navigationTitle(platform.map { "在\($0.title)中搜索" } ?? "搜索")
        .onChange(of: viewModel.searchText) { _, newValue in
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            // 当搜索框清空时，恢复到初始状态
            if trimmed.isEmpty {
                userOverrodeToKeyword = false
                searchRequest.clear()
                return
            }
            if SearchShareInputDetector.shouldAutoSwitchToShare(
                newText: trimmed,
                currentKind: searchKind,
                supportedKinds: searchKinds,
                userOverrodeToKeyword: userOverrodeToKeyword,
                shareResolveRules: availableShareRules
            ) {
                kindChangeBehavior = .preserveTextOnly
                searchKind = .share
            }
        }
        .onChange(of: pluginAvailability.installedPluginIds) { previous, installedIDs in
            if let platform, previous.contains(platform.pluginId) == installedIDs.contains(platform.pluginId) { return }
            searchRequest.clear()
            if let request = authenticationRecoveryRequest, request.pluginIDs.allSatisfy({ !installedIDs.contains($0) }) {
                authenticationRecoveryRequest = nil
            }
        }
        .onChange(of: bookmarkService.bookmarks) { previous, current in
            guard platform == nil || platform?.liveType == DirectStreamPlatformIdentity.liveType else { return }
            // 播放只更新最近使用时间，保留当前搜索及分页位置。
            guard !previous.elementsEqual(current, by: {
                $0.id == $1.id && $0.title == $1.title && $0.url == $1.url
            }) else { return }
            invalidateNativeResults()
        }
        .onReceive(NotificationCenter.default.publisher(for: .playlistInstancesDidChange)) { _ in
            if let platform, !PlaylistPlatformIdentity.isPlaylist(platform.liveType) { return }
            invalidateNativeResults()
        }
        .task(id: pluginAvailability.catalogRevision &+ nativeRevision) {
            let loaded = await Self.loadSearchCapabilities(
                installedPluginIDs: pluginAvailability.installedPluginIds, platformID: platform?.pluginId
            )
            guard !Task.isCancelled else { return }
            availableShareRules = loaded.shareRules
            if loaded.kinds != availableSearchKinds {
                searchRequest.clear()
                availableSearchKinds = loaded.kinds
            }
            if !loaded.kinds.contains(searchKind), let replacement = loaded.kinds.first {
                searchKind = replacement
            }
            #if DEBUG
            if PosterDemoPage.current != nil, !searchRequest.hasSearched {
                kindChangeBehavior = .preserveSearch
                searchKind = .keyword
                viewModel.searchText = "演示"
                performSearch()
            }
            #endif
            inspectPasteboardForShareLink()
        }
        .onChange(of: searchKind) { oldKind, newKind in
            let behavior = kindChangeBehavior
            kindChangeBehavior = .normal
            switch behavior {
            case .preserveSearch:
                return
            case .preserveTextOnly:
                searchRequest.clear()
                return
            case .normal:
                break
            }
            if oldKind == .share, newKind == .keyword, !searchInput.isEmpty {
                userOverrodeToKeyword = true
            }
            searchRequest.clear()
            if platform != nil { viewModel.searchText = "" }
        }
        .onAppear { inspectPasteboardForShareLink() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            inspectPasteboardForShareLink()
        }
        .onDisappear {
            refreshCoordinator.cancel()
            searchRequest.cancel()
        }
        .modifier(
            MacPageRefreshRegistration(
                isSelected: platform == nil && isSelected && canRefreshSearchResults,
                action: MacPageRefreshAction(id: ObjectIdentifier(searchRequest), perform: triggerSearchRefresh)
            )
        )
        .sheet(item: $authenticationRecoveryRequest) { request in
            NavigationStack {
                MacAccountManagementView(recoveryPluginIDs: request.pluginIDs)
            }
            .macSettingsSheetPresentation()
            .frame(minWidth: 600, minHeight: 480)
        }
    }

    private var searchContent: some View {
        @Bindable var viewModel = viewModel

        return GeometryReader { geometry in
            VStack(spacing: 0) {
                Group {
                    if platform == nil {
                        searchKindPicker
                    } else {
                        platformSearchControls(text: $viewModel.searchText)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, clipboardSuggestion == nil ? 20 : 10)

                if let suggestion = clipboardSuggestion, searchKinds.contains(.share) {
                    clipboardShareBanner(changeCount: suggestion.changeCount, text: suggestion.text)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 12)
                }

                // 搜索结果
                Group {
                    if searchRequest.isLoading && searchRequest.rooms.isEmpty {
                        searchSkeletonGrid()
                    } else if let searchError = searchRequest.error {
                        searchErrorState(error: searchError)
                    } else if searchRequest.rooms.isEmpty {
                        if searchRequest.hasSearched {
                            searchNoResultsState()
                        } else {
                            searchEmptyState()
                        }
                    } else {
                        searchResultsGrid(geometry: geometry)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(.easeInOut, value: searchRequest.isLoading)
                .animation(.easeInOut, value: searchRequest.rooms.count)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var searchKindPicker: some View {
        if searchKinds.count > 1 {
            Picker("搜索类型", selection: $searchKind) {
                ForEach(searchKinds, id: \.self) { kind in
                    Text(kind == .share ? "链接/口令" : "关键词")
                        .tag(kind)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    private func platformSearchControls(text: Binding<String>) -> some View {
        VStack(spacing: 12) {
            searchKindPicker

            HStack(spacing: 8) {
                TextField(searchPrompt, text: text)
                    .textFieldStyle(.roundedBorder)
                    .focused($searchFieldFocused)
                    .onSubmit(performSearch)

                Button(action: performSearch) {
                    Label(isShareSearch ? "解析" : "搜索", systemImage: "magnifyingglass")
                }
                .buttonStyle(.bordered)
                .disabled(searchInput.isEmpty || searchKinds.isEmpty)
            }
        }
        .onAppear { searchFieldFocused = true }
    }

    private var isShareSearch: Bool {
        searchKind == .share && searchKinds.contains(.share)
    }

    private var searchPrompt: String {
        isShareSearch ? "输入链接、分享口令或房间号…" : "输入名称或标题…"
    }

    private var visibleHistoryEntries: [SearchHistoryEntry] {
        historyStore.entries(matching: searchKinds)
    }

    @ViewBuilder
    private func clipboardShareBanner(changeCount: Int, text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "link.badge.plus")
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("识别到剪贴板分享链接")
                    .font(.subheadline.weight(.medium))
                Text(SearchShareInputDetector.previewText(for: text))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 12)

            Button("填入并解析") {
                applyClipboardShareLink(changeCount: changeCount, text: text)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button {
                dismissClipboardBanner(changeCount: changeCount, text: text)
            } label: {
                Image(systemName: "xmark")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("忽略")
            .accessibilityLabel("关闭剪贴板提示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private func searchEmptyState() -> some View {
        let entries = visibleHistoryEntries
        if entries.isEmpty {
            ErrorView.empty(
                title: isShareSearch ? "解析分享链接或口令" : "搜索内容",
                message: searchEmptyMessage,
                symbolName: isShareSearch ? "link" : "magnifyingglass.circle",
                tint: .secondary,
                layout: .compact(minHeight: 0),
                showsBackground: false
            )
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("搜索历史")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("清空") {
                            historyStore.clearAll()
                        }
                        .buttonStyle(.plain)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }

                    VStack(spacing: 0) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            HStack(spacing: 10) {
                                Button {
                                    applyHistoryEntry(entry)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: entry.kind == .share ? "link" : "clock")
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                            .frame(width: 18)
                                        Text(entry.query)
                                            .font(.body)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer(minLength: 8)
                                        if searchKinds.count > 1 && entry.kind == .share {
                                            Text("链接/口令")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.vertical, 8)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    historyStore.remove(entry)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                        .frame(width: 24, height: 24)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("删除记录")
                                .accessibilityLabel("删除搜索记录")
                            }
                            .padding(.horizontal, 12)

                            if index < entries.count - 1 {
                                Divider()
                                    .padding(.leading, 38)
                            }
                        }
                    }
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .frame(maxWidth: 680, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var searchEmptyMessage: String {
        if isShareSearch {
            return platform == nil
                ? "粘贴分享链接、口令或房间号，按回车解析。"
                : "粘贴当前平台的分享链接或口令，按回车解析。"
        }
        return "输入名称或标题，按回车搜索。"
    }

    @ViewBuilder
    private func searchNoResultsState() -> some View {
        ErrorView.empty(
            title: isShareSearch ? "未找到直播间" : "暂无搜索结果",
            message: searchNoResultsMessage,
            symbolName: "magnifyingglass",
            tint: .secondary,
            layout: .compact(minHeight: 0),
            showsBackground: false
        )
    }

    private var searchNoResultsMessage: String {
        return isShareSearch
            ? "请检查分享链接或口令是否完整。"
            : "换个关键词试试。"
    }

    private func searchResultsGrid(geometry: GeometryProxy) -> some View {
        let sections = RoomSearchSection.sections(for: searchRequest.rooms)
        let horizontalSpacing: CGFloat = 15
        let verticalSpacing: CGFloat = 24
        let horizontalPadding: CGFloat = 20

        return VStack(spacing: 0) {
            if !searchRequest.authenticationRequiredPluginIDs.isEmpty {
                Button {
                    authenticationRecoveryRequest = AuthenticationRecoveryRequest(
                        pluginIDs: searchRequest.authenticationRequiredPluginIDs
                    )
                } label: {
                    Label(
                        platform.map { "登录\($0.title)" } ?? "部分平台需要登录",
                        systemImage: "person.crop.circle.badge.exclamationmark"
                    )
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)
                .padding(.horizontal, horizontalPadding)
                .padding(.top, 12)
            }

            ScrollView {
                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: 14) {
                        if sections.count > 1 {
                            Text(section.displayTitle).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        }
                        if section.usesPosters {
                            MacPosterGrid(padded: false) {
                                ForEach(section.items) { item in
                                    LiveRoomCardButton(room: item.room) {
                                        MacPosterCard(room: item.room, showsSource: platform == nil)
                                    }
                                }
                            }
                        } else {
                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 180, maximum: 260), spacing: horizontalSpacing)],
                                spacing: verticalSpacing
                            ) {
                                ForEach(section.items) { item in
                                    LiveRoomCardButton(room: item.room) {
                                        LiveRoomCard(room: item.room, showsCoverBadge: true)
                                    }
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                                }
                            }
                        }
                    }
                    .padding(.horizontal, horizontalPadding)
                    .padding(.vertical, 16)
                }

                if !searchRequest.rooms.isEmpty && searchRequest.hasMore {
                    if searchRequest.isLoadingMore {
                        ProgressView("加载更多…")
                            .padding(.bottom, 16)
                    } else {
                        Button("加载更多", action: searchRequest.loadMore)
                            .disabled(searchRequest.isLoading)
                            .padding(.bottom, 16)
                    }
                }
            }
            .scrollBounceBehavior(.always, axes: .vertical)
            .refreshable {
                await performSearchRefresh()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func searchSkeletonGrid() -> some View {
        ScrollView {
            if let platform, PlatformHostBehavior.isOnDemand(platform.liveType) {
                MacPosterGrid(padded: false) {
                    ForEach(0..<12, id: \.self) { _ in MacPosterSkeleton() }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            } else {
                LiveRoomSkeletonGrid(count: 12).padding(.vertical, 16)
            }
        }
        .shimmering()
    }

    @ViewBuilder
    private func searchErrorState(error: Error) -> some View {
        let title = isShareSearch ? "解析失败" : "搜索失败"
        ErrorView(
            title: error.isAuthRequired ? "\(title)-请登录相关账号并检查官方页面" : title,
            message: error.liveParseMessage,
            detailMessage: error.liveParseDetail,
            curlCommand: error.liveParseCurl,
            showRetry: true,
            showLoginButton: error.showsLoginAction,
            showsBackground: false,
            onRetry: { performSearch() },
            onLogin: error.showsLoginAction ? {
                authenticationRecoveryRequest = AuthenticationRecoveryRequest(
                    pluginIDs: error.authRequiredPluginIDs
                )
            } : nil
        )
    }

    private var searchInput: String {
        viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canRefreshSearchResults: Bool {
        searchRequest.hasSearched && !searchRequest.rooms.isEmpty
    }

    private func triggerSearchRefresh() {
        guard canRefreshSearchResults else { return }
        refreshCoordinator.trigger {
            await searchRequest.refresh()
        }
    }

    @MainActor
    private func performSearchRefresh() async {
        guard canRefreshSearchResults else { return }
        await refreshCoordinator.refresh {
            await searchRequest.refresh()
        }
    }

    private func performSearch() {
        let input = searchInput
        guard !input.isEmpty else { return }

        guard searchKinds.contains(searchKind) else { return }
        historyStore.record(query: input, kind: searchKind)
        searchRequest.submit(
            input: input,
            kind: searchKind,
            pluginID: platform?.pluginId
        )
    }

    private func applyHistoryEntry(_ entry: SearchHistoryEntry) {
        if searchKinds.contains(entry.kind), searchKind != entry.kind {
            kindChangeBehavior = .preserveSearch
            searchKind = entry.kind
        }
        userOverrodeToKeyword = entry.kind == .keyword
        viewModel.searchText = entry.query
        performSearch()
    }

    private func inspectPasteboardForShareLink() {
        #if DEBUG
        if PosterDemoPage.current != nil { return }
        #endif
        guard searchKinds.contains(.share) else {
            clipboardSuggestion = nil
            return
        }
        let pasteboard = NSPasteboard.general
        let changeCount = pasteboard.changeCount
        guard Self.clipboardTracker.shouldPrompt(changeCount: changeCount) else {
            if clipboardSuggestion?.changeCount != changeCount {
                clipboardSuggestion = nil
            }
            return
        }
        guard let raw = pasteboard.string(forType: .string) else {
            clipboardSuggestion = nil
            return
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed != searchInput,
              Self.clipboardTracker.shouldPrompt(changeCount: changeCount, content: trimmed),
              SearchShareInputDetector.isLikelyShareInput(trimmed, shareResolveRules: availableShareRules) else {
            clipboardSuggestion = nil
            return
        }
        clipboardSuggestion = (changeCount, trimmed)
    }

    private func applyClipboardShareLink(changeCount: Int, text: String) {
        Self.clipboardTracker.markHandled(changeCount: changeCount, content: text)
        clipboardSuggestion = nil
        userOverrodeToKeyword = false
        if searchKinds.contains(.share), searchKind != .share {
            kindChangeBehavior = .preserveSearch
            searchKind = .share
        }
        viewModel.searchText = text
        performSearch()
    }

    private func dismissClipboardBanner(changeCount: Int, text: String) {
        Self.clipboardTracker.markHandled(changeCount: changeCount, content: text)
        clipboardSuggestion = nil
    }
}

#Preview {
    SearchView()
        .environment(SearchViewModel())
        .environment(PluginAvailabilityService())
        .environment(StreamBookmarkService.shared)
}
