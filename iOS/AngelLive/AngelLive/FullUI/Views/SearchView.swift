//
//  SearchView.swift
//  AngelLive
//
//  Created by pangchong on 10/17/25.
//

import SwiftUI
import SharedAssets
import AngelLiveDependencies
import AngelLiveCore

/// 与平台目录一起在后台解析，搜索页不在主线程扫描插件清单。
nonisolated struct IOSRoomSearchCatalog: Equatable, Sendable {
    let keywords: [LiveParseJSPlatform]
    let shares: [LiveParseJSPlatform]

    init(platforms: [LiveParseJSPlatform] = []) {
        keywords = platforms.filter { PlatformCapability.supports(.search, for: $0.liveType) }
        shares = platforms.filter { PlatformCapability.supports(.shareResolve, for: $0.liveType) }
    }
}

struct PlatformRoomSearchView: View {
    let platform: Platformdescription
    @State private var viewModel = SearchViewModel()

    var body: some View {
        SearchView(platform: platform)
            .environment(viewModel)
    }

    static func availableSearchKinds(
        for platform: Platformdescription,
        pluginAvailability: PluginAvailabilityService
    ) -> [RoomSearchKind] {
        // An update can change capabilities without changing the installed plugin IDs.
        _ = pluginAvailability.catalogRevision
        let isInstalled = pluginAvailability.isPluginInstalled(for: platform.pluginId)
        guard isInstalled || PlaylistPlatformIdentity.isPlaylist(platform.liveType)
            || DirectStreamPlatformIdentity.isDirectStream(platform.liveType) else { return [] }
        return RoomSearchKind.platformOptions(for: platform.liveType)
    }
}

struct SearchView: View {
    @Environment(SearchViewModel.self) private var viewModel
    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @Environment(\.applicationCapabilities) private var capabilities
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var searchRequest = SearchRequestModel.makeLiveModel()
    @State private var selectedSearchPluginID: String?
    @State private var submittedStreamSearch: RoomSearchRequest?
    @State private var authenticationRecoveryRequest: AuthenticationRecoveryRequest?
    @FocusState private var platformFieldFocused: Bool
    private var horizontalPadding: CGFloat { horizontalSizeClass == .regular ? 20 : 16 }
    @State private var selectedKind: RoomSearchKind

    private let platform: Platformdescription?
    private let catalog: IOSRoomSearchCatalog

    /// 共享导航状态 - 在旋转时保持稳定，避免重复请求API
    @State private var navigationState = LiveRoomNavigationState()
    /// 共享命名空间 - 用于 zoom 过渡动画
    @Namespace private var roomTransitionNamespace

    init(platform: Platformdescription? = nil, catalog: IOSRoomSearchCatalog = .init()) {
        self.platform = platform
        self.catalog = catalog
        _selectedKind = State(initialValue: platform == nil ? .share : .keyword)
    }

    var body: some View {
        searchPage
            .roomPlayerZoomCover(navigationState, namespace: roomTransitionNamespace) { route in
                playerDestination(route)
            }
    }

    // MARK: - 播放器导航

    @ViewBuilder
    private func playerDestination(_ route: RoomPlayerRoute) -> some View {
        DetailPlayerView(route)
            .roomEntryTransition(route.animation)
            .fullUITabBarHidden()
    }

    private var searchTitle: String {
        guard let platform else { return String(localized: "搜索") }
        return String(localized: "在 \(platform.title) 搜索")
    }

    private var searchPrompt: String {
        if activeSearchKind == .share {
            return platform == nil ? String(localized: "输入链接、分享口令或房间号") : String(localized: "输入分享链接或口令")
        }
        return String(localized: "输入关键词搜索")
    }

    private var searchPlatformOptions: [LiveParseJSPlatform] {
        activeSearchKind == .share ? catalog.shares : catalog.keywords
    }

    private var searchPlatformSelection: Binding<String?> {
        Binding(
            get: { selectedSearchPluginID },
            set: { updateSelectedSearchPlatform($0) }
        )
    }

    private var selectedSearchPlatformName: String? {
        guard let selectedSearchPluginID else { return nil }
        return searchPlatformOptions.first { $0.pluginId == selectedSearchPluginID }?.displayName
            ?? selectedSearchPluginID
    }

    private var searchKinds: [RoomSearchKind] {
        if let platform {
            return PlatformRoomSearchView.availableSearchKinds(for: platform, pluginAvailability: pluginAvailability)
        }
        var kinds = [RoomSearchKind]()
        if capabilities.hasInstalledPlugins, !catalog.shares.isEmpty { kinds.append(.share) }
        if capabilities.hasPlaylists || capabilities.hasDirectStreams || !catalog.keywords.isEmpty {
            kinds.append(.keyword)
        }
        return kinds
    }

    private var activeSearchKind: RoomSearchKind? {
        let kinds = searchKinds
        return kinds.contains(selectedKind) ? selectedKind : kinds.first
    }

    @ViewBuilder
    private var searchPage: some View {
        if platform != nil {
            searchContent
                .toolbar(.visible, for: .navigationBar)
        } else {
            NavigationStack {
                searchContent
                    .fullUITabBarVisibilityRoot()
            }
        }
    }

    @ViewBuilder
    private var searchContent: some View {
        @Bindable var viewModel = viewModel
        let content = Group {
            if activeSearchKind == nil {
                FullUIEmptyStateView(
                    icon: .search, tone: .neutral, surface: .page,
                    title: "暂时无法搜索",
                    message: "当前来源不支持搜索。"
                )
            } else if platform == nil {
                searchLayout
                    .searchable(
                        text: $viewModel.searchText,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: searchPrompt
                    )
                    .onSubmit(of: .search) { performSearch() }
            } else {
                VStack(spacing: 0) {
                    HStack {
                        KubaiLineIcon(.search, progress: 0, size: 18, strokeWidth: 2.1,
                                      variant: .outline, color: .secondary)
                            .accessibilityHidden(true)
                        TextField(searchPrompt, text: $viewModel.searchText)
                            .focused($platformFieldFocused)
                            .submitLabel(.search)
                            .onSubmit { performSearch() }
                        if !viewModel.searchText.isEmpty {
                            Button {
                                viewModel.searchText = ""
                                platformFieldFocused = true
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("清除搜索内容")
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal, horizontalPadding)
                    searchLayout
                }
                .onAppear { platformFieldFocused = !searchRequest.hasSearched }
            }
        }
        .navigationTitle(searchTitle)
        .navigationBarTitleDisplayMode(platform == nil ? .large : .inline)
        .onChange(of: viewModel.searchText) { _, newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searchRequest.clear()
            }
        }
        .onChange(of: activeSearchKind) { _, kind in
            searchRequest.clear()
            if platform != nil { viewModel.searchText = "" }
            if kind == nil { platformFieldFocused = false }
        }
        .onChange(of: searchPlatformOptions) { _, options in
            guard let selectedSearchPluginID,
                  !options.contains(where: { $0.pluginId == selectedSearchPluginID }) else { return }
            // 所选来源移除后不自动把原查询发送给其他来源。
            self.selectedSearchPluginID = nil
            searchRequest.clear()
        }
        .onChange(of: StreamBookmarkService.shared.bookmarks, refreshStreamSearch)
        .onDisappear { searchRequest.cancel() }
        .sheet(item: $authenticationRecoveryRequest) { request in
            NavigationStack {
                PlatformAccountLoginView(recoveryPluginIDs: request.pluginIDs)
            }
        }

        content.roomPlayerPushDestination(navigationState) { route in
            playerDestination(route)
        }
    }

    private var searchLayout: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                if searchKinds.count > 1 {
                    searchTypePicker(selection: $selectedKind) {
                        ForEach(searchKinds, id: \.self) { kind in
                            Text(kind == .share ? "链接/口令" : "关键词")
                                .tag(kind)
                        }
                    }
                }
                if platform == nil && !searchPlatformOptions.isEmpty {
                    SearchPlatformFilter(
                        platforms: searchPlatformOptions,
                        selection: searchPlatformSelection
                    )
                    .padding(.horizontal, horizontalPadding)
                }

                Group {
                    if searchRequest.isLoading && (platform == nil || searchRequest.rooms.isEmpty) {
                        searchSkeletonGrid(geometry: geometry)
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

    private func searchTypePicker<Selection: Hashable, Options: View>(
        selection: Binding<Selection>,
        @ViewBuilder options: () -> Options
    ) -> some View {
        Picker("搜索类型", selection: selection, content: options)
            .pickerStyle(.segmented)
            .padding(.horizontal, horizontalPadding)
            .padding(.top, AppConstants.Spacing.sm)
            .padding(.bottom, AppConstants.Spacing.md)
    }

    private var searchEmptyMessage: String {
        if activeSearchKind == .share {
            return platform == nil ? String(localized: "输入分享链接、口令或房间号。") : String(localized: "粘贴当前平台的分享链接或口令。")
        }
        return String(localized: "输入名称或标题开始搜索。")
    }

    @ViewBuilder
    private func searchEmptyState() -> some View {
        FullUIEmptyStateView(
            icon: .search, tone: .accent, surface: .page,
            title: String(localized: "搜索直播间"),
            message: searchEmptyMessage
        )
        .verticalOpticalOffset(0)
        .contentShape(Rectangle())
        .onTapGesture {
            hideKeyboard()
        }
    }

    @ViewBuilder
    private func searchNoResultsState() -> some View {
        FullUIEmptyStateView(
            icon: .search, tone: .neutral, surface: .page,
            title: String(localized: "暂无搜索结果"),
            message: searchNoResultsMessage
        )
        .verticalOpticalOffset(0)
        .contentShape(Rectangle())
        .onTapGesture {
            hideKeyboard()
        }
    }

    private var searchNoResultsMessage: String {
        if platform != nil {
            return activeSearchKind == .share
                ? String(localized: "请检查分享链接或口令是否属于当前平台。")
                : String(localized: "换个名称或标题试试。")
        }

        if let selectedSearchPlatformName {
            return String(localized: "当前筛选平台：\(selectedSearchPlatformName)。换个关键词试试，或切换平台后重试。")
        }
        return activeSearchKind == .share
            ? String(localized: "请检查分享链接、口令或房间号。")
            : String(localized: "换个关键词试试，也可以切换平台筛选。")
    }

    
    private func searchResultsGrid(geometry: GeometryProxy) -> some View {
        let columns = horizontalSizeClass == .regular ? 3 : 2
        let horizontalSpacing: CGFloat = 15
        let verticalSpacing: CGFloat = 24
        let screenWidth = geometry.size.width
        let totalHorizontalSpacing = horizontalPadding * 2 + horizontalSpacing * CGFloat(columns - 1)
        let cardWidth = (screenWidth - totalHorizontalSpacing) / CGFloat(columns)
        let cardHeight = AppConstants.AspectRatio.cardHeight(width: cardWidth, dynamicTypeSize: dynamicTypeSize)

        return VStack(spacing: 0) {
            if !searchRequest.authenticationRequiredPluginIDs.isEmpty {
                Button {
                    authenticationRecoveryRequest = AuthenticationRecoveryRequest(
                        pluginIDs: searchRequest.authenticationRequiredPluginIDs
                    )
                } label: {
                    Label(
                        platform == nil ? "部分平台需要登录" : "登录平台账号",
                        systemImage: "person.crop.circle.badge.exclamationmark"
                    )
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)
                .padding(.horizontal, horizontalPadding)
                .padding(.top, AppConstants.Spacing.sm)
            }

            ScrollView {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.fixed(cardWidth), spacing: horizontalSpacing), count: columns),
                    spacing: verticalSpacing
                ) {
                    ForEach(searchRequest.rooms, id: \.id) { room in
                        LiveRoomCard(room: room, referenceWidth: cardWidth, showsCoverBadge: true)
                            .environment(\.liveRoomNavigationState, navigationState)
                            .environment(\.roomTransitionNamespace, roomTransitionNamespace)
                            .frame(width: cardWidth, height: cardHeight)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, AppConstants.Spacing.md)

                if platform != nil && searchRequest.hasMore {
                    Group {
                        if searchRequest.isLoading {
                            ProgressView()
                                .accessibilityLabel("正在加载更多直播间")
                        } else {
                            Button("加载更多") { searchRequest.loadMore() }
                                .buttonStyle(.bordered)
                        }
                    }
                    .padding(.bottom, AppConstants.Spacing.md)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func searchSkeletonGrid(geometry: GeometryProxy) -> some View {
        let columns = horizontalSizeClass == .regular ? 3 : 2
        let horizontalSpacing: CGFloat = 15
        let verticalSpacing: CGFloat = 24
        let screenWidth = geometry.size.width
        let totalHorizontalSpacing = horizontalPadding * 2 + horizontalSpacing * CGFloat(columns - 1)
        let cardWidth = (screenWidth - totalHorizontalSpacing) / CGFloat(columns)

        ScrollView {
            LazyVGrid(
                columns: Array(repeating: GridItem(.fixed(cardWidth), spacing: horizontalSpacing), count: columns),
                spacing: verticalSpacing
            ) {
                ForEach(0..<columns * 2, id: \.self) { _ in
                    LiveRoomCardSkeleton(width: cardWidth)
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, AppConstants.Spacing.md)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder
    private func searchErrorState(error: Error) -> some View {
        ErrorView(
            title: error.isAuthRequired ? "搜索失败-请登录相关账号并检查官方页面" : "搜索失败",
            message: error.liveParseMessage,
            detailMessage: error.liveParseDetail,
            curlCommand: error.liveParseCurl,
            showDismiss: false,
            showRetry: true,
            showLoginButton: error.showsLoginAction,
            showDetailButton: error.liveParseDetail != nil && !error.liveParseDetail!.isEmpty,
            onDismiss: nil,
            onRetry: {
                if platform != nil, !searchRequest.rooms.isEmpty, searchRequest.hasMore {
                    searchRequest.loadMore()
                } else {
                    performSearch()
                }
            },
            onLogin: error.showsLoginAction ? {
                authenticationRecoveryRequest = AuthenticationRecoveryRequest(
                    pluginIDs: error.authRequiredPluginIDs
                )
            } : nil
        )
    }

    private func performSearch() {
        guard let kind = activeSearchKind else { return }
        let pluginID = platform?.pluginId ?? selectedSearchPluginID
        let input = viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        hideKeyboard()

        // 直链可按私有标题或地址搜索，诊断不记录这类输入。
        let includesStreams = kind == .keyword && (pluginID.map(DirectStreamPlatformIdentity.isDirectStream) ?? capabilities.hasDirectStreams)
        if includesStreams != (submittedStreamSearch != nil) {
            searchRequest.cancel()
            searchRequest = includesStreams ? SearchRequestModel(fetchOutcome: { request in
                try await LiveService.searchRoomsWithOutcome(
                    keyword: request.input, page: request.page, pluginID: request.pluginID
                )
            }) : .makeLiveModel()
        }
        submittedStreamSearch = includesStreams ? RoomSearchRequest(input: input, kind: kind, page: 1, pluginID: pluginID) : nil
        searchRequest.submit(input: input, kind: kind, pluginID: pluginID)
    }

    private func refreshStreamSearch(_ old: [StreamBookmark], _ new: [StreamBookmark]) {
        guard let request = submittedStreamSearch, searchRequest.hasSearched,
              !old.elementsEqual(new, by: { $0.id == $1.id && $0.title == $1.title && $0.url == $1.url }) else { return }
        searchRequest.submit(input: request.input, kind: request.kind, pluginID: request.pluginID)
    }

    private func updateSelectedSearchPlatform(_ pluginID: String?) {
        guard selectedSearchPluginID != pluginID else { return }
        selectedSearchPluginID = pluginID

        guard searchRequest.hasSearched,
              !viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }

        performSearch()
    }

    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

private struct SearchPlatformFilter: View {
    let platforms: [LiveParseJSPlatform]
    @Binding var selection: String?

    private var selectedPlatformAccessibilityValue: String {
        guard let selection else { return "全部平台" }
        return platforms.first { $0.pluginId == selection }?.displayName ?? selection
    }

    @ViewBuilder
    private var selectedPlatformLabel: some View {
        if let selection {
            Text(platforms.first { $0.pluginId == selection }?.displayName ?? selection)
        } else {
            Text("全部平台")
        }
    }

    var body: some View {
        HStack {
            Text("平台")
                .font(.body)
                .foregroundStyle(.primary)

            Spacer(minLength: 8)

            Menu {
                Picker("平台", selection: $selection) {
                    Text("全部平台")
                        .tag(String?.none)

                    ForEach(platforms, id: \.pluginId) { platform in
                        Text(platform.displayName)
                            .tag(Optional(platform.pluginId))
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    selectedPlatformLabel
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                }
                    .font(.subheadline)
                    .foregroundStyle(.tint)
                    .lineLimit(1)
                    .frame(minHeight: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("平台")
            .accessibilityValue(selectedPlatformAccessibilityValue)
            .accessibilityHint("选择搜索平台")
        }
        .frame(minHeight: 44)
    }
}

#Preview {
    SearchView()
        .environment(SearchViewModel())
        .environment(PluginAvailabilityService())
}
