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
    private var posterEnvironment = PosterGridEnvironment()

    private var searchesPosters: Bool {
        let type = platform?.liveType ?? searchPlatformOptions.first { $0.pluginId == selectedSearchPluginID }?.liveType
        return type.map { PlatformHostBehavior.isOnDemand($0) } ?? false
    }
    @Environment(SearchViewModel.self) private var viewModel
    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @Environment(\.applicationCapabilities) private var capabilities
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var searchRequest = SearchRequestModel.makeLiveModel()
    @State private var selectedSearchPluginID: String?
    @State private var submittedStreamSearch: RoomSearchRequest?
    @State private var authenticationRecoveryRequest: AuthenticationRecoveryRequest?
    @FocusState private var platformFieldFocused: Bool
    @ScaledMetric(relativeTo: .body) private var platformLabelSize: CGFloat = 17
    private enum KindChangeBehavior {
        case normal
        case preserveTextOnly
        case preserveSearch
    }

    @State private var selectedKind: RoomSearchKind
    @State private var kindChangeBehavior: KindChangeBehavior = .normal
    @State private var userOverrodeToKeyword = false
    @State private var clipboardBannerChangeCount: Int?
    private static var clipboardTracker = ClipboardPromptTracker()
    private var historyStore: SearchHistoryStore { SearchHistoryStore.shared }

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
            #if DEBUG
            .task {
                if PosterDemoPage.current != nil, !searchRequest.hasSearched {
                    viewModel.searchText = "演示"
                    performSearch()
                }
            }
            #endif
            .roomPlayerZoomCover(navigationState, namespace: roomTransitionNamespace) { route in
                playerDestination(route)
            }
    }

    // MARK: - 播放器导航

    @ViewBuilder
    private func playerDestination(_ route: RoomPlayerRoute) -> some View {
        DetailPlayerView(route)
            .roomEntryTransition(route.animation)
            .tabBarHidden()
    }

    private var searchTitle: String {
        guard let platform else { return String(localized: "搜索") }
        return String(localized: "在 \(platform.title) 搜索")
    }

    private var searchPrompt: String {
        if activeSearchKind == .share {
            return platform == nil ? String(localized: "输入链接、分享口令或房间号") : String(localized: "输入分享链接或口令")
        }
        return searchesPosters ? "搜索片名或剧名" : String(localized: "输入关键词搜索")
    }

    private var searchPlatformOptions: [LiveParseJSPlatform] {
        activeSearchKind == .share ? catalog.shares : catalog.keywords
    }

    private var showsPlatformFilter: Bool {
        platform == nil && !searchPlatformOptions.isEmpty
    }

    private var contentTopInset: CGFloat {
        let belowPlatform = showsPlatformFilter && clipboardBannerChangeCount == nil
            && searchRequest.authenticationRequiredPluginIDs.isEmpty
        return SearchResultMetrics.contentTopInset(belowPlatform: belowPlatform, labelSize: platformLabelSize)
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
                    .tabBarVisibilityRoot()
            }
        }
    }

    @ViewBuilder
    private var searchContent: some View {
        @Bindable var viewModel = viewModel
        let content = Group {
            if activeSearchKind == nil {
                AppEmptyStateView(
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
                searchLayout
                    .onAppear { platformFieldFocused = !searchRequest.hasSearched }
            }
        }
        .navigationTitle(searchTitle)
        .navigationBarTitleDisplayMode(platform == nil ? .large : .inline)
        .onChange(of: viewModel.searchText) { _, newValue in
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                userOverrodeToKeyword = false
                searchRequest.clear()
                return
            }
            if let currentKind = activeSearchKind,
               SearchShareInputDetector.shouldAutoSwitchToShare(
                   newText: trimmed,
                   currentKind: currentKind,
                   supportedKinds: searchKinds,
                   userOverrodeToKeyword: userOverrodeToKeyword,
                   platforms: catalog.shares
               ) {
                kindChangeBehavior = .preserveTextOnly
                selectedKind = .share
            }
        }
        .onChange(of: activeSearchKind) { oldKind, kind in
            let behavior = kindChangeBehavior
            kindChangeBehavior = .normal
            switch behavior {
            case .preserveSearch:
                if kind == nil { platformFieldFocused = false }
                return
            case .preserveTextOnly:
                searchRequest.clear()
                if kind == nil { platformFieldFocused = false }
                return
            case .normal:
                break
            }
            if oldKind == .share, kind == .keyword,
               !viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                userOverrodeToKeyword = true
            }
            searchRequest.clear()
            if platform != nil { viewModel.searchText = "" }
            if kind == nil { platformFieldFocused = false }
        }
        .onAppear { inspectPasteboardForShareLink() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                inspectPasteboardForShareLink()
            }
        }
        .onChange(of: searchKinds) { _, kinds in
            if kinds.contains(.share) {
                inspectPasteboardForShareLink()
            } else {
                clipboardBannerChangeCount = nil
            }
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

    private var platformSearchField: some View {
        @Bindable var viewModel = viewModel
        return HStack {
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
    }

    private var searchLayout: some View {
        GeometryReader { geometry in
            let horizontalPadding = PosterGridMetrics.pageMargin(for: geometry.size.width)
            VStack(spacing: 0) {
                if platform != nil {
                    platformSearchField.padding(.horizontal, horizontalPadding)
                }
                if searchKinds.count > 1 {
                    searchTypePicker(selection: $selectedKind, horizontalPadding: horizontalPadding) {
                        ForEach(searchKinds, id: \.self) { kind in
                            Text(kind == .share ? "链接/口令" : "关键词")
                                .tag(kind)
                        }
                    }
                }
                if showsPlatformFilter {
                    SearchPlatformFilter(
                        platforms: searchPlatformOptions,
                        selection: searchPlatformSelection
                    )
                    .padding(.horizontal, horizontalPadding)
                    .padding(.top, SearchResultMetrics.platformTopInset(belowPicker: searchKinds.count > 1,
                                                                      labelSize: platformLabelSize))
                }
                if let bannerChangeCount = clipboardBannerChangeCount, searchKinds.contains(.share) {
                    clipboardShareBanner(changeCount: bannerChangeCount)
                        .padding(.horizontal, horizontalPadding)
                        .padding(.top, AppConstants.Spacing.xs)
                        .padding(.bottom, AppConstants.Spacing.sm)
                        .transition(.move(edge: .top).combined(with: .opacity))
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
                            searchEmptyState(horizontalPadding: horizontalPadding)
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
        selection: Binding<Selection>, horizontalPadding: CGFloat,
        @ViewBuilder options: () -> Options
    ) -> some View {
        Picker("搜索类型", selection: selection, content: options)
            .pickerStyle(.segmented)
            .padding(.horizontal, horizontalPadding)
            .padding(.top, AppConstants.Spacing.sm)
    }

    private var searchEmptyMessage: String {
        if activeSearchKind == .share {
            return platform == nil ? String(localized: "输入分享链接、口令或房间号。") : String(localized: "粘贴当前平台的分享链接或口令。")
        }
        return String(localized: "输入名称或标题开始搜索。")
    }

    private var visibleHistoryEntries: [SearchHistoryEntry] {
        historyStore.entries(matching: searchKinds)
    }

    @ViewBuilder
    private func clipboardShareBanner(changeCount: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "link.badge.plus")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("识别到剪贴板分享链接")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                Text("点击自动填入并解析直播间")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)

            Spacer(minLength: 8)

            Button("填入解析") {
                applyClipboardShareLink(changeCount: changeCount)
            }
            .buttonStyle(AppCTAButtonStyle(.secondaryTinted, size: .compact))

            Button {
                dismissClipboardBanner(changeCount: changeCount)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭剪贴板提示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    private func searchEmptyState(horizontalPadding: CGFloat) -> some View {
        let entries = visibleHistoryEntries
        if entries.isEmpty {
            AppEmptyStateView(
                icon: .search, tone: .accent, surface: .page,
                title: searchesPosters ? "搜索片名或剧名" : String(localized: "搜索直播间"),
                message: searchEmptyMessage
            )
            .verticalOpticalOffset(0)
            .contentShape(Rectangle())
            .onTapGesture {
                hideKeyboard()
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("搜索历史")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("清空") {
                            historyStore.clearAll()
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }

                    VStack(spacing: 0) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            HStack(spacing: 10) {
                                Button {
                                    applyHistoryEntry(entry)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: entry.kind == .share ? "link" : "clock")
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                            .frame(width: 20)
                                        Text(entry.query)
                                            .font(.body)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer(minLength: 8)
                                        if searchKinds.count > 1 && entry.kind == .share {
                                            Text("链接")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    historyStore.remove(entry)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.tertiary)
                                        .frame(width: 36, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("删除搜索记录")
                            }
                            .padding(.leading, 14)
                            .padding(.trailing, 6)

                            if index < entries.count - 1 {
                                Divider()
                                    .padding(.leading, 44)
                            }
                        }
                    }
                    .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .padding(.horizontal, horizontalPadding)
                .padding(.top, contentTopInset)
                .padding(.bottom, AppConstants.Spacing.sm)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    @ViewBuilder
    private func searchNoResultsState() -> some View {
        AppEmptyStateView(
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

    /// 按标题的可见上沿计算组间距，不将字号上方的半行留白再算一次。
    private var sectionTitleInset: CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        let font = UIFont.preferredFont(forTextStyle: .title3, compatibleWith: traits)
        return (ceil(font.lineHeight) - font.pointSize) / 2
    }

    private func liveGrid<Content: View>(
        availableWidth: CGFloat, @ViewBuilder content: (CGFloat, Int) -> Content
    ) -> some View {
        let columns = horizontalSizeClass == .regular ? 3 : 2
        let spacing: CGFloat = 15
        let width = max(0, availableWidth - spacing * CGFloat(columns - 1)) / CGFloat(columns)
        let column = GridItem(.fixed(width), spacing: spacing, alignment: .top)
        return LazyVGrid(columns: Array(repeating: column, count: columns), spacing: SearchResultMetrics.liveRowSpacing) {
            content(width, columns)
        }
    }

    private func searchResultsGrid(geometry: GeometryProxy) -> some View {
        let sections = RoomSearchSection.sections(for: searchRequest.rooms)
        let poster = posterEnvironment.metrics(in: geometry.size.width)
        let horizontalPadding = poster.horizontalPadding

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
                }
                .buttonStyle(AppCTAButtonStyle(.secondaryTinted, size: .compact, hasIcon: true))
                .padding(.horizontal, horizontalPadding)
                .padding(.top, AppConstants.Spacing.sm)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: SearchResultMetrics.sectionSpacing) {
                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: AppConstants.Spacing.md) {
                            if sections.count > 1 {
                                Text(section.displayTitle)
                                    .font(.title3.bold())
                                    .padding(.top, -sectionTitleInset)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            if section.usesPosters {
                                LazyVGrid(columns: poster.gridItems, spacing: poster.lineSpacing) {
                                    ForEach(section.items) { item in
                                        Button { navigationState.navigate(to: item.room) } label: {
                                            PosterCardView(room: item.room, compact: poster.compact,
                                                           namespace: roomTransitionNamespace, showsSource: platform == nil,
                                                           cornerRadius: SearchResultMetrics.posterRadius)
                                        }
                                        .buttonStyle(.plain)
                                        .liveRoomCardContextMenu(for: item.room)
                                    }
                                }
                            } else {
                                liveGrid(availableWidth: geometry.size.width - 2 * horizontalPadding) { width, _ in
                                    ForEach(section.items) { item in
                                        LiveRoomCard(room: item.room, width: width, showsCoverBadge: true)
                                            .environment(\.liveRoomNavigationState, navigationState)
                                            .environment(\.roomTransitionNamespace, roomTransitionNamespace)
                                            .transition(.opacity.combined(with: .move(edge: .top)))
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, horizontalPadding)
                .padding(.bottom, AppConstants.Spacing.md)

                if platform != nil && searchRequest.hasMore {
                    Group {
                        if searchRequest.isLoading {
                            ProgressView()
                                .accessibilityLabel("正在加载更多内容")
                        } else {
                            Button("加载更多") { searchRequest.loadMore() }
                                .buttonStyle(AppCTAButtonStyle(.secondaryNeutral, size: .compact))
                        }
                    }
                    .padding(.bottom, AppConstants.Spacing.md)
                }
            }
            .contentMargins(.top, contentTopInset, for: .scrollContent)
            .defaultScrollAnchor(.top)
            .appNavigationStyle()
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .toolbar {
            if sections.contains(where: \.usesPosters) {
                ToolbarItem(placement: .topBarTrailing) { LiveRoomDensityToolbarMenu() }
            }
        }
    }

    @ViewBuilder
    private func searchSkeletonGrid(geometry: GeometryProxy) -> some View {
        if searchesPosters {
            ScrollView {
                posterEnvironment.metrics(in: geometry.size.width).skeletonRows(cornerRadius: SearchResultMetrics.posterRadius)
            }
            .contentMargins(.top, contentTopInset, for: .scrollContent)
            .contentMargins(.bottom, AppConstants.Spacing.md, for: .scrollContent)
            .scrollDisabled(true)
        } else {
            liveSkeletonGrid(geometry: geometry)
        }
    }

    private func liveSkeletonGrid(geometry: GeometryProxy) -> some View {
        let horizontalPadding = PosterGridMetrics.pageMargin(for: geometry.size.width)

        return ScrollView {
            liveGrid(availableWidth: geometry.size.width - 2 * horizontalPadding) { cardWidth, columns in
                ForEach(0..<columns * 2, id: \.self) { _ in
                    LiveRoomCardSkeleton(width: cardWidth)
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.bottom, AppConstants.Spacing.md)
        }
        .contentMargins(.top, contentTopInset, for: .scrollContent)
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
        historyStore.record(query: input, kind: kind)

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

    private func applyHistoryEntry(_ entry: SearchHistoryEntry) {
        if searchKinds.contains(entry.kind), selectedKind != entry.kind {
            kindChangeBehavior = .preserveSearch
            selectedKind = entry.kind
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
            clipboardBannerChangeCount = nil
            return
        }
        let pasteboard = UIPasteboard.general
        let changeCount = pasteboard.changeCount
        guard Self.clipboardTracker.shouldPrompt(changeCount: changeCount) else {
            if clipboardBannerChangeCount != changeCount {
                clipboardBannerChangeCount = nil
            }
            return
        }
        guard pasteboard.hasStrings else {
            clipboardBannerChangeCount = nil
            return
        }
        // 使用 detectPatterns 避免进入搜索页时触发系统剪贴板权限弹窗。
        pasteboard.detectPatterns(for: [.probableWebURL]) { result in
            let hasURL: Bool
            switch result {
            case .success(let patterns):
                hasURL = patterns.contains(.probableWebURL)
            case .failure:
                hasURL = false
            }
            Task { @MainActor in
                guard UIPasteboard.general.changeCount == changeCount,
                      Self.clipboardTracker.shouldPrompt(changeCount: changeCount) else {
                    return
                }
                clipboardBannerChangeCount = hasURL ? changeCount : nil
            }
        }
    }

    private func applyClipboardShareLink(changeCount: Int) {
        clipboardBannerChangeCount = nil
        let pasted = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        Self.clipboardTracker.markHandled(changeCount: changeCount, content: pasted.isEmpty ? nil : pasted)
        guard !pasted.isEmpty else { return }
        userOverrodeToKeyword = false
        if searchKinds.contains(.share), selectedKind != .share {
            kindChangeBehavior = .preserveSearch
            selectedKind = .share
        }
        viewModel.searchText = pasted
        performSearch()
    }

    private func dismissClipboardBanner(changeCount: Int) {
        Self.clipboardTracker.markHandled(changeCount: changeCount)
        clipboardBannerChangeCount = nil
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
                    .frame(minHeight: SearchResultMetrics.platformHitHeight, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .accessibilityLabel("平台")
            .accessibilityValue(selectedPlatformAccessibilityValue)
            .accessibilityHint("选择搜索平台")
        }
        .frame(minHeight: SearchResultMetrics.platformHitHeight)
    }
}

#Preview {
    SearchView()
        .environment(SearchViewModel())
        .environment(PluginAvailabilityService())
}
