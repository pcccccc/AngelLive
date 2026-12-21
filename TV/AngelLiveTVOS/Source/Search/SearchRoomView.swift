//
//  SearchRoomView.swift
//  SimpleLiveTVOS
//
//  Created by pangchong on 2023/11/30.
//

import SwiftUI
import Combine
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets

struct TVPlatformSearchView: View {
    let platform: Platformdescription
    @Environment(\.dismiss) private var dismiss
    @State private var liveViewModel: LiveViewModel

    init(platform: Platformdescription, appViewModel: AppState) {
        self.platform = platform
        _liveViewModel = State(initialValue: LiveViewModel(
            roomListType: .search,
            liveType: platform.liveType,
            appViewModel: appViewModel
        ))
    }

    var body: some View {
        SearchRoomView(platform: platform, onClose: { dismiss() })
            .environment(liveViewModel)
            .environment(liveViewModel.appViewModel)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .interactiveDismissDisabled()
    }
}

struct SearchRoomView: View {
    private enum InputFocus: Hashable {
        case mode(RoomSearchKind)
        case field, submit, scan
    }

    private enum Layout {
        static let contentWidth: CGFloat = 1440
        static let inputHeight: CGFloat = 72
    }

    private let platform: Platformdescription?
    private let onClose: (() -> Void)?
    @Environment(LiveViewModel.self) private var liveViewModel
    @Environment(AppState.self) private var appViewModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var platformSearchText = ""
    @State private var platformSearchKind: RoomSearchKind
    @State private var supportsGlobalShare = false
    @State private var authenticationRecovery: AuthenticationRecoveryRequest?
    @State private var isShowingRoomCover = false
    @State private var isVisible = false
    @State private var lastRemoteInputID: UUID?
    @State private var showsRemoteInput = false
    @State private var remoteInputReturnFocus: InputFocus = .scan
    @FocusState private var inputFocus: InputFocus?

    init(platform: Platformdescription? = nil, onClose: (() -> Void)? = nil) {
        self.platform = platform
        self.onClose = onClose
        let options = platform.map { RoomSearchKind.platformOptions(for: $0.liveType) } ?? []
        _platformSearchKind = State(initialValue: options.contains(.keyword) ? .keyword : .share)
    }

    private var request: SearchRequestModel { liveViewModel.searchRequest }

    private var searchOptions: [RoomSearchKind] {
        if let platform { return RoomSearchKind.platformOptions(for: platform.liveType) }
        return supportsGlobalShare && appViewModel.capabilities.hasInstalledPlugins ? [.share, .keyword] : [.keyword]
    }

    @concurrent
    private static func hasShareResolver(installedIDs: [String]) async -> Bool {
        !installedIDs.isEmpty && SandboxPluginCatalog.availablePlatforms(installedPluginIds: installedIDs)
            .contains { PlatformCapability.supports(.shareResolve, for: $0.liveType) }
    }

    private var searchKind: RoomSearchKind {
        if platform != nil {
            let options = searchOptions
            return options.contains(platformSearchKind) ? platformSearchKind : (options.first ?? .keyword)
        }
        // 沿用共享搜索模型的顺序，只在电视端替换显示文案。
        return appViewModel.searchViewModel.searchTypeIndex == 1 || !searchOptions.contains(.share) ? .keyword : .share
    }

    private var searchText: String {
        platform == nil ? appViewModel.searchViewModel.searchText : platformSearchText
    }

    private var searchPrompt: String {
        if searchKind == .keyword {
            if let platform, DirectStreamPlatformIdentity.isDirectStream(platform.liveType) { return "直链名称或地址" }
            if let platform, PlaylistPlatformIdentity.isPlaylist(platform.liveType) { return "频道名称或关键词" }
            return "输入名称或关键词"
        }
        return platform == nil ? "直播间链接、分享口令或房间号" : "当前平台的链接或分享口令"
    }

    private var isSelectedSearch: Bool {
        // 两个入口属于不同的 Tab，隐藏的 Tab 仍可能收到同一次远程输入通知。
        scenePhase == .active && appViewModel.selection == (platform == nil ? 2 : 1)
            && authenticationRecovery == nil && !isShowingRoomCover
            && !appViewModel.showDeepLinkPlayer && !appViewModel.showPluginManagement && !appViewModel.isAddingSource
    }

    private var isActiveSearch: Bool {
        isVisible && !showsRemoteInput && isSelectedSearch
    }

    private var canSubmit: Bool {
        !request.isLoading && !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && searchOptions.contains(searchKind)
    }

    var body: some View {
        searchWithPresentations
            .onAppear {
                appViewModel.remoteInputService.refreshNetworkAddressIfNeeded()
                if !showsRemoteInput { lastRemoteInputID = appViewModel.remoteInputService.lastEvent?.id }
                isVisible = true
            }
            .onDisappear {
                isVisible = false
                cancelPendingRequest()
            }
            .task(id: appViewModel.pluginAvailability.catalogRevision) {
                guard platform == nil else { return }
                let ids = appViewModel.pluginAvailability.installedPluginIds
                let supportsShare = await Self.hasShareResolver(installedIDs: ids)
                guard !Task.isCancelled else { return }
                supportsGlobalShare = supportsShare
            }
            .onChange(of: isActiveSearch) { refreshSearchSources() }
            .onChange(of: appViewModel.pluginAvailability.catalogRevision) { refreshSearchSources() }
            .onChange(of: appViewModel.bookmarkService.bookmarks) { refreshSearchSources() }
            .onReceive(NotificationCenter.default.publisher(for: .playlistInstancesDidChange)) { _ in
                refreshSearchSources()
            }
            .onPlayPauseCommand {
                guard request.error == nil else { return }
                submitSearch()
            }
            .onChange(of: appViewModel.remoteInputService.lastEvent?.id) { _, id in
                if !showsRemoteInput { receiveRemoteInput(id) }
            }
    }

    private var searchSurface: some View {
        ZStack {
            if let error = request.error, !isShowingRoomCover {
                searchError(error)
            } else {
                searchContent
            }
        }
        .background { TVFullUICanvasBackground() }
        // 平台内搜索的关闭动作与弹层状态在同一层判定，全局搜索把返回交给系统侧栏。
        .tvFullUIBackCommand(
            enabled: onClose != nil && request.error == nil && authenticationRecovery == nil
                && !isShowingRoomCover && !showsRemoteInput
        ) {
            onClose?()
        }
    }

    private var searchWithPresentations: some View {
        @Bindable var liveModel = liveViewModel
        return searchSurface.tvFullUIModalPresentation(fullUI: true, isPresented: $showsRemoteInput, onDismiss: {
            inputFocus = remoteInputReturnFocus
        }) {
            TVFullUIModalCard(
                title: "手机扫码输入",
                subtitle: "将手机和电视连接到同一局域网，扫码发送内容后在电视上选择「搜索」。",
                closeIdentifier: "tv.search.scan.close",
                onClose: { showsRemoteInput = false }
            ) {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    RemoteInputCode(service: appViewModel.remoteInputService)
                        .padding(28)
                        .frame(width: 360)
                        .tvInnerGroupSurface(cornerRadius: 28)
                    Spacer(minLength: 0)
                }
            }
            // 弹窗可能使搜索页暂时离屏，弹窗挂载期间由它接收输入。
            .onChange(of: appViewModel.remoteInputService.lastEvent?.id, initial: true) { _, id in
                if showsRemoteInput { receiveRemoteInput(id) }
            }
        }
        .fullScreenCover(item: $authenticationRecovery) { request in
            AccountManagementView(recoveryPluginIDs: request.pluginIDs)
                .frame(maxWidth: 1000)
                .padding(TVFullUILayout.horizontalSafeArea)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.ultraThinMaterial)
        }
        .simpleToast(isPresented: $liveModel.showToast, options: liveModel.toastOptions) {
            VStack(alignment: .leading) {
                Label("提示", systemImage: liveModel.toastTypeIsSuccess ? "checkmark.circle" : "xmark.circle")
                    .font(.headline.bold())
                Text(liveModel.toastTitle)
                    .font(TVFullUIType.body)
                    .tvReadableCopy()
            }
            .padding()
            .background(.black.opacity(0.6))
            .foregroundStyle(.white)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private func refreshSearchSources() {
        guard isActiveSearch else { return }
        if let platform, RoomSearchKind.platformOptions(for: platform.liveType).isEmpty {
            liveViewModel.clearSearch()
            onClose?()
            return
        }
        liveViewModel.refreshSearchSourcesIfNeeded()
    }

    private func receiveRemoteInput(_ id: UUID?) {
        guard isSelectedSearch, isVisible || showsRemoteInput, request.error == nil, id != lastRemoteInputID,
              let event = appViewModel.remoteInputService.lastEvent,
              event.id == id, event.field == .search else { return }
        lastRemoteInputID = event.id
        updateSearchText(event.value)
        if showsRemoteInput {
            remoteInputReturnFocus = canSubmit ? .submit : .field
            showsRemoteInput = false
        } else if canSubmit {
            inputFocus = .submit
        }
    }

    private var searchContent: some View {
        GeometryReader { geometry in
            let inset = TVFullUILayout.horizontalSafeArea
            let available = geometry.size.width - 2 * inset
            let width = TVFullUILayout.roomCardWidth(in: available)
            let columns = CGFloat(TVFullUILayout.gridColumns)
            let gridWidth = columns * width + (columns - 1) * TVFullUILayout.gridCardSpacing
            let margin = max(inset, (geometry.size.width - gridWidth) / 2)
            VStack(spacing: 0) {
                searchHeader
                    .padding(.horizontal, margin)
                    .padding(.top, max(TVFullUILayout.verticalSafeArea, geometry.safeAreaInsets.top))
                if !request.hasSearched || (!request.isLoading && request.rooms.isEmpty) {
                    searchEmptyState
                        .padding(.horizontal, margin)
                        .padding(.bottom, TVFullUILayout.verticalSafeArea)
                } else {
                    resultGrid(cardWidth: width, margin: margin)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .ignoresSafeArea(.container)
    }

    private var searchHeader: some View {
        VStack(spacing: 32) {
            searchModes
            searchInput
        }
        .frame(maxWidth: Layout.contentWidth)
    }

    private var searchModes: some View {
        let options = searchOptions
        let loginIDs = request.authenticationRequiredPluginIDs
        let showsScanButton = request.hasSearched && !request.rooms.isEmpty
        return HStack(spacing: 24) {
            // 左右两列等宽，平台名称和登录入口都不改变中间分段栏的位置。
            HStack(spacing: 0) {
                if let platform {
                    Text(verbatim: platform.title)
                        .font(TVFullUIType.cardTitle)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 0)
            }
            .frame(minWidth: 0, maxWidth: .infinity)

            if options.count > 1 {
                let slot = RoundedRectangle(cornerRadius: 32, style: .continuous)
                HStack(spacing: 6) {
                    ForEach(options, id: \.self) { kind in
                        searchModeButton(kind)
                    }
                }
                .padding(6)
                .frame(height: 64)
                .background(Color.white.opacity(0.08), in: slot)
                .overlay {
                    slot.strokeBorder(TVFullUISurface.cardBorder, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
                .layoutPriority(1)
            }

            HStack(spacing: 16) {
                Spacer(minLength: 0)
                if !loginIDs.isEmpty {
                    Button(showsScanButton ? "平台登录" : "部分平台需要登录") {
                        presentLogin(pluginIDs: loginIDs)
                    }
                    .buttonStyle(TVFullUIPillButtonStyle(idleFill: .white.opacity(0.08)))
                    .focusEffectDisabled()
                    .accessibilityLabel("部分平台需要登录")
                }
                if showsScanButton {
                    Button {
                        appViewModel.remoteInputService.refreshNetworkAddressIfNeeded()
                        lastRemoteInputID = appViewModel.remoteInputService.lastEvent?.id
                        remoteInputReturnFocus = .scan
                        showsRemoteInput = true
                    } label: {
                        Label("扫码输入", systemImage: "qrcode")
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(TVFullUIPillButtonStyle(idleFill: .white.opacity(0.08)))
                    .focusEffectDisabled()
                    .focused($inputFocus, equals: .scan)
                    .accessibilityHint("显示手机输入二维码和局域网地址")
                    .accessibilityIdentifier("tv.search.scan")
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity)
        }
        .focusSection()
    }

    private func searchModeButton(_ kind: RoomSearchKind) -> some View {
        let selected = searchKind == kind
        let focused = inputFocus == .mode(kind)
        // 方向键交给系统焦点引擎，只有按下确认键才切换搜索模式。
        return Button {
            guard !selected else { return }
            liveViewModel.clearSearch()
            if platform == nil {
                appViewModel.searchViewModel.searchTypeIndex = kind == .keyword ? 1 : 0
            } else {
                platformSearchKind = kind
            }
        } label: {
            Group {
                if kind == .keyword {
                    Label("名称 / 关键词", systemImage: "magnifyingglass")
                } else {
                    Label("链接 / 口令", systemImage: "link")
                }
            }
            .labelStyle(.titleAndIcon)
            .font(TVFullUIType.cardTitle)
            .lineLimit(1)
            .padding(.horizontal, 24)
            .frame(height: 52)
            .tvFullUIRowSurface(isFocused: focused, isSelected: selected, cornerRadius: 26, idleFill: .clear)
            .animation(TVFullUIMotion.focusCrossfade(reduceMotion: reduceMotion), value: selected)
            .animation(TVFullUIMotion.focusLift(reduceMotion: reduceMotion), value: focused)
        }
        .buttonStyle(SearchButtonStyle())
        .focusEffectDisabled()
        .focused($inputFocus, equals: .mode(kind))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var searchInput: some View {
        HStack(spacing: 16) {
            searchField
            submitButton
        }
        .focusSection()
    }

    private var searchField: some View {
        TextField(
            searchPrompt,
            text: Binding(get: { searchText }, set: updateSearchText),
            prompt: Text(searchPrompt).foregroundStyle(
                inputFocus == .field ? Color.black.opacity(0.50) : Color.white.opacity(0.45)
            )
        )
        .font(TVFullUIType.body)
        .focused($inputFocus, equals: .field)
        .accessibilityLabel(searchPrompt)
        .submitLabel(.search)
        .onSubmit(submitSearch)
        .frame(maxWidth: .infinity)
        .frame(height: Layout.inputHeight)
    }

    private var submitButton: some View {
        let isSearching = request.isLoading && request.rooms.isEmpty
        let enabled = canSubmit
        let focused = enabled && inputFocus == .submit
        let fill = enabled ? TVFullUISurface.brandCoral : Color.white.opacity(0.05)
        let shape = Capsule()
        return Button(action: submitSearch) {
            Text("搜索")
                .font(TVFullUIType.cardTitle)
                .foregroundStyle(focused ? TVFullUISurface.focusForeground : Color.white.opacity(enabled ? 1 : 0.28))
                .opacity(isSearching ? 0 : 1)
                .overlay {
                    if isSearching { ProgressView().controlSize(.small) }
                }
                .frame(width: 168, height: Layout.inputHeight)
                .background {
                    shape.fill(focused ? TVFullUISurface.focusFill : fill)
                        .shadow(color: focused ? TVFullUISurface.focusShadow : .clear, radius: 22, y: 12)
                }
                .contentShape(shape)
                .scaleEffect(focused && !reduceMotion ? 1.03 : 1)
                .animation(TVFullUIMotion.focusLift(reduceMotion: reduceMotion), value: focused)
        }
        .buttonStyle(SearchButtonStyle())
        .focusEffectDisabled()
        .focused($inputFocus, equals: .submit)
        .accessibilityLabel(isSearching ? "正在搜索" : "搜索")
        .disabled(!enabled)
    }

    private struct SearchButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.8 : 1)
        }
    }

    private var searchEmptyState: some View {
        let hasSearched = request.hasSearched
        let keyword = searchKind == .keyword
        let service = appViewModel.remoteInputService
        let guide = service.isRunning && !service.localIPAddress.isEmpty
            ? "用遥控器输入，或用同一局域网内的手机扫码，再选择「搜索」"
            : "请使用遥控器输入内容，再选择「搜索」"
        return HStack(alignment: .center, spacing: 80) {
            VStack(alignment: .leading, spacing: 14) {
                AngelLiveKubaiBadgeIcon(
                    hasSearched || keyword ? .search : .link,
                    tone: hasSearched ? .neutral : .accent,
                    size: 64,
                    triggerKey: searchKind
                )
                VStack(alignment: .leading, spacing: 10) {
                    Text(hasSearched ? "暂无搜索结果" : (keyword ? "按名称或关键词搜索" : "解析分享内容"))
                        .font(TVFullUIType.sectionTitle)
                        .foregroundStyle(.white)
                        .accessibilityAddTraits(.isHeader)
                    Text(hasSearched ? "请检查输入内容，或换个搜索词再试。" : guide)
                        .font(.system(size: 25))
                        .foregroundStyle(Color.white.opacity(0.60))
                        .lineLimit(2)
                        .minimumScaleFactor(0.92)
                }
                .tvReadableCopy(maxWidth: 452)
            }
            .frame(width: 452, alignment: .leading)
            .accessibilityElement(children: .contain)

            VStack(alignment: .center, spacing: 16) {
                Text("手机扫码输入")
                    .font(TVFullUIType.panelSection)
                    .foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                RemoteInputCode(service: service)
            }
            .padding(28)
            .frame(width: 360)
            .tvInnerGroupSurface(cornerRadius: 28)
            .accessibilityElement(children: .contain)
        }
        .frame(maxWidth: Layout.contentWidth, maxHeight: .infinity, alignment: .center)
    }

    private func resultGrid(cardWidth: CGFloat, margin: CGFloat) -> some View {
        let spacing = TVFullUILayout.gridCardSpacing
        let columns = Array(repeating: GridItem(.fixed(cardWidth), spacing: spacing), count: TVFullUILayout.gridColumns)
        let coverHeight = TVFullUILayout.roomCoverHeight(for: cardWidth)
        let cardHeight = TVFullUILayout.roomCardHeight(for: cardWidth)
        return ScrollView {
            Group {
                if request.isLoading && request.rooms.isEmpty {
                    TVRoomSkeletonGrid(
                        columns: columns, spacing: spacing, cardWidth: cardWidth,
                        coverHeight: coverHeight, cardHeight: cardHeight
                    )
                } else {
                    LazyVGrid(columns: columns, alignment: .center, spacing: spacing) {
                        ForEach(request.rooms.tvIndexedRooms, id: \.element.id) { index, room in
                            LiveCardView(
                                index: index, currentLiveModel: room,
                                cardWidth: cardWidth, coverHeight: coverHeight,
                                onCoverPresentationChange: { isShowingRoomCover = $0 }
                            )
                            .frame(minHeight: cardHeight, alignment: .top)
                        }
                        if request.isLoading {
                            ProgressView()
                                .accessibilityLabel("正在加载更多结果")
                                .frame(width: cardWidth, height: cardHeight)
                        }
                    }
                }
            }
            .padding(.horizontal, margin)
            .padding(.top, 32)
            .padding(.bottom, TVFullUILayout.verticalSafeArea)
        }
        .focusSection()
    }

    private func searchError(_ error: Error) -> some View {
        ErrorView(
            title: error.isAuthRequired ? "搜索需要登录" : "搜索失败",
            message: error.liveParseMessage,
            detailMessage: error.liveParseDetail,
            curlCommand: error.liveParseCurl,
            showRetry: true,
            showLoginButton: error.showsLoginAction,
            onDismiss: {
                guard authenticationRecovery == nil else { return }
                if request.rooms.isEmpty {
                    liveViewModel.clearSearch()
                } else {
                    request.dismissError()
                }
            },
            onRetry: {
                guard isActiveSearch, !request.isLoading else { return }
                if request.rooms.isEmpty {
                    submitSearch()
                } else {
                    request.loadMore()
                }
            },
            onLogin: { presentLogin(pluginIDs: error.authRequiredPluginIDs) }
        )
    }

    private func presentLogin(pluginIDs: [String]) {
        guard isActiveSearch else { return }
        authenticationRecovery = AuthenticationRecoveryRequest(pluginIDs: pluginIDs)
    }

    private func updateSearchText(_ text: String) {
        guard text != searchText else { return }
        if platform == nil {
            appViewModel.searchViewModel.searchText = text
        } else {
            platformSearchText = text
        }
        // 输入与取消同步完成，不能继续翻页或刷新上一个搜索词的结果。
        liveViewModel.clearSearch()
    }

    private func cancelPendingRequest() {
        guard request.isLoading else { return }
        // cancel 保留 hasSearched，取消首屏请求应回到引导页，翻页取消则保留原房间。
        if request.rooms.isEmpty {
            liveViewModel.clearSearch()
        } else {
            request.cancel()
        }
    }

    private func submitSearch() {
        guard isActiveSearch, canSubmit else { return }
        liveViewModel.submitSearch(input: searchText, kind: searchKind, pluginID: platform?.pluginId)
    }

    private struct RemoteInputCode: View {
        let service: RemoteInputService
        @Environment(\.scenePhase) private var scenePhase

        private var remoteInputURL: URL? {
            let address = service.localIPAddress
            guard service.isRunning, !address.isEmpty else { return nil }
            return URL(string: "http://\(address):\(service.port)/search")
        }

        var body: some View {
            let url = remoteInputURL
            VStack(spacing: 16) {
                if let url {
                    TVQRCodeContent(payload: url.absoluteString) { image in
                        if let image {
                            image
                                .accessibilityLabel("手机输入二维码")
                                .accessibilityIdentifier("tv.search.scan.qr")
                        } else {
                            Text("无法生成二维码，请在手机浏览器中打开下方地址。")
                                .tvReadableCopy(maxWidth: 304, centered: true)
                                .frame(minHeight: 304)
                        }
                    }
                    Text(verbatim: url.absoluteString)
                        .font(TVFullUIType.cardMeta)
                        .monospacedDigit()
                        .lineLimit(2)
                        .frame(maxWidth: 304)
                } else if service.isStarting {
                    ProgressView("正在准备扫码输入…")
                        .frame(minHeight: 304)
                } else {
                    VStack(spacing: 16) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(TVFullUIType.sectionTitle)
                            .accessibilityHidden(true)
                        Text(service.isRunning ? "未获取到局域网地址，请检查电视的网络连接。" : "扫码输入暂时不可用，请稍后重试。")
                            .tvReadableCopy(maxWidth: 304, centered: true)
                        Button("重试", action: service.refreshNetworkAddressIfNeeded)
                            .buttonStyle(TVFullUIPillButtonStyle(idleFill: .white.opacity(0.08)))
                            .focusEffectDisabled()
                            .accessibilityLabel("重新连接扫码输入服务")
                            .accessibilityIdentifier("tv.search.scan.retry")
                    }
                    .frame(minHeight: 304)
                }
            }
            .font(TVFullUIType.cardMeta)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(width: 304)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { service.refreshNetworkAddressIfNeeded() }
            }
        }
    }
}
