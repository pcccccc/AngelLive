//
//  SearchView.swift
//  AngelLiveMacOS
//
//  Created by pc on 11/11/25.
//  Supported by AI助手Claude
//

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
    @State private var authenticationRecoveryRequest: AuthenticationRecoveryRequest?
    @State private var searchKind: RoomSearchKind
    @State private var availableSearchKinds: [RoomSearchKind]?
    @State private var nativeRevision: UInt = 0
    private let platform: Platformdescription?

    private var searchKinds: [RoomSearchKind] { availableSearchKinds ?? [] }

    init(platform: Platformdescription? = nil) {
        self.platform = platform
        _searchKind = State(initialValue: platform == nil ? .share : .keyword)
    }

    @concurrent
    private static func availableKinds(installedPluginIDs: [String], platformID: String?) async -> [RoomSearchKind] {
        let sources = SandboxPluginCatalog.availablePlatforms(installedPluginIds: installedPluginIDs)
        var kinds = Set<RoomSearchKind>()
        for source in sources where platformID == nil || source.pluginId == platformID {
            kinds.formUnion(RoomSearchKind.platformOptions(for: source.liveType))
        }
        return [.share, .keyword].filter(kinds.contains)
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
            // 当搜索框清空时，恢复到初始状态
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searchRequest.clear()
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
            let kinds = await Self.availableKinds(
                installedPluginIDs: pluginAvailability.installedPluginIds, platformID: platform?.pluginId
            )
            guard !Task.isCancelled else { return }
            if kinds != availableSearchKinds {
                searchRequest.clear()
                availableSearchKinds = kinds
            }
            if !kinds.contains(searchKind), let replacement = kinds.first {
                searchKind = replacement
            }
        }
        .onChange(of: searchKind) { _, _ in
            searchRequest.clear()
            if platform != nil { viewModel.searchText = "" }
        }
        .onDisappear { searchRequest.cancel() }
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
                .padding(.bottom, 20)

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

    @ViewBuilder
    private func searchEmptyState() -> some View {
        ErrorView.empty(
            title: isShareSearch ? "解析分享链接或口令" : "搜索内容",
            message: searchEmptyMessage,
            symbolName: isShareSearch ? "link" : "magnifyingglass.circle",
            tint: .secondary
        )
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
            tint: .secondary
        )
    }

    private var searchNoResultsMessage: String {
        return isShareSearch
            ? "请检查分享链接或口令是否完整。"
            : "换个关键词试试。"
    }

    private func searchResultsGrid(geometry: GeometryProxy) -> some View {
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
                LazyVGrid(
                    columns: [
                        GridItem(.adaptive(minimum: 180, maximum: 260), spacing: horizontalSpacing)
                    ],
                    spacing: verticalSpacing
                ) {
                    ForEach(searchRequest.rooms, id: \.id) { room in
                        LiveRoomCardButton(room: room) {
                            LiveRoomCard(room: room, showsCoverBadge: true)
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, 16)

                if !searchRequest.rooms.isEmpty && searchRequest.hasMore {
                    if searchRequest.isLoading {
                        ProgressView("加载更多…")
                            .padding(.bottom, 16)
                    } else {
                        Button("加载更多", action: searchRequest.loadMore)
                            .padding(.bottom, 16)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func searchSkeletonGrid() -> some View {
        ScrollView {
            LiveRoomSkeletonGrid(count: 12)
                .padding(.vertical, 16)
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

    private func performSearch() {
        let input = searchInput
        guard !input.isEmpty else { return }

        guard searchKinds.contains(searchKind) else { return }
        searchRequest.submit(
            input: input,
            kind: searchKind,
            pluginID: platform?.pluginId
        )
    }
}

#Preview {
    SearchView()
        .environment(SearchViewModel())
        .environment(PluginAvailabilityService())
        .environment(StreamBookmarkService.shared)
}
