//
//  FavoriteMainView.swift
//  SimpleLiveTVOS
//
//  Created by pangchong on 2023/10/11.
//

import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

struct FavoriteMainView: View {
    
    @FocusState var focusState: Int?
    @Environment(LiveViewModel.self) var liveViewModel
    @Environment(AppState.self) var appViewModel
    @Environment(\.scenePhase) var scenePhase
    @State var timer: Timer?
    @State var second = 0
    @State var firstLoad = true
    @State private var isManualRefreshRunning = false
    @State private var refreshCycle = 0
    @State private var displaySections = TVFullUIArrayProjection<LiveModel, FavoriteLiveSectionModel> {
        $0.groupedByDisplayLiveState()
    }
    @ScaledMetric(relativeTo: .body) private var emptyActionContentHeight = 36

    private var favoriteSections: [FavoriteLiveSectionModel] {
        let model = appViewModel.favoriteViewModel
        // 仅 FullUI 收藏页采用统一显示状态分组，不改共享状态或 ShellUI。
        let style = AngelLiveFavoriteStyle(
            rawValue: appViewModel.generalSettingsViewModel.globalGeneralSettingFavoriteStyle
        ) ?? .liveState
        if style == .section {
            return model.groupedRoomList
        }
        return displaySections.values(for: model.roomList)
    }

    var body: some View {
        let sections = favoriteSections
        VStack {
            if appViewModel.favoriteViewModel.roomList.isEmpty {
                emptyFavorites
            } else if sections.isEmpty {
                Text(appViewModel.favoriteViewModel.cloudKitStateString)
                    .font(.title3)
                Button {
                    getViewStateAndFavoriteList(manual: true)
                } label: {
                    Label("刷新", systemImage: "arrow.counterclockwise")
                }
            } else {
                ScrollView(.vertical) {
                    // 按直播状态分组展示：正在直播用竖向列表，其他用横向列表
                    ForEach(sections, id: \.id) { section in
                        if section.title == "正在直播" {
                            // 正在直播 - 竖向网格布局
                            VStack(alignment: .leading, spacing: 20) {
                                // Section Header
                                FavoriteSectionHeader(
                                    title: section.title,
                                    count: section.roomList.count,
                                    isLive: true,
                                    showsRefreshHint: section.id == sections.first?.id
                                )
                                    .padding(.leading, 50)

                                LazyVGrid(
                                    columns: [
                                        GridItem(.fixed(380), spacing: 50),
                                        GridItem(.fixed(380), spacing: 50),
                                        GridItem(.fixed(380), spacing: 50),
                                        GridItem(.fixed(380), spacing: 50)
                                    ],
                                    alignment: .center,
                                    spacing: 50
                                ) {
                                    ForEach(section.roomList.tvIndexedRooms, id: \.element.id) { index, room in
                                        LiveCardView(
                                            index: index,
                                            currentLiveModel: room,
                                            contentRevision: appViewModel.favoriteViewModel.listVersion
                                        )
                                            .environment(liveViewModel)
                                            .environment(appViewModel)
                                            .frame(width: 370, height: 280)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .center)
                            }
                            .padding(.bottom, 40)
                            .focusSection()
                        } else {
                            // 其他状态（已下播、回放/轮播、未知状态） - 横向滚动列表
                            VStack(alignment: .leading, spacing: 20) {
                                // Section Header
                                FavoriteSectionHeader(
                                    title: section.title,
                                    count: section.roomList.count,
                                    isLive: false,
                                    showsRefreshHint: section.id == sections.first?.id
                                )
                                    .padding(.leading, 50)

                                ScrollView(.horizontal) {
                                    LazyHGrid(rows: [GridItem(.fixed(280), spacing: 50, alignment: .leading)], spacing: 50) {
                                        ForEach(section.roomList.tvIndexedRooms, id: \.element.id) { index, room in
                                            LiveCardView(
                                                index: index,
                                                currentLiveModel: room,
                                                contentRevision: appViewModel.favoriteViewModel.listVersion
                                            )
                                                .environment(liveViewModel)
                                                .environment(appViewModel)
                                                .frame(width: 370, height: 280)
                                        }
                                    }
                                    .safeAreaPadding([.leading, .trailing], 50)
                                    .padding(.vertical, 30) // 为焦点放大效果留出空间
                                }
                                .padding(.top, -30) // 抵消上方多余的 padding
                            }
                            .padding(.bottom, 20)
                            .focusSection()
                        }
                    }
                    if appViewModel.favoriteViewModel.isLoading {
                        HStack {
                            LoadingView()
                                .frame(width: 370, height: 280)
                                .cornerRadius(5)
                                .shimmering(active: true)
                                .redacted(reason: .placeholder)
                            Spacer()
                        }
                        .padding(.leading, 50)
                    }
                }
            }
        }
        .overlay(alignment: .top) {
            TVFavoriteRefreshIndicator(
                isRefreshing: isManualRefreshRunning || appViewModel.favoriteViewModel.isFavoriteStatusRefreshing,
                refreshCycle: refreshCycle
            )
        }
        .onChange(of: appViewModel.favoriteViewModel.listVersion) { _, _ in
            // 慢请求在前台预算结束后仍会回写，播放列表也要跟随这些增量结果。
            liveViewModel.roomList = appViewModel.favoriteViewModel.roomList
            TopShelfManager.notifyContentChanged()
        }
        // ContentView owns the remote command; this view consumes it once.
        .onReceive(NotificationCenter.default.publisher(for: SimpleLiveNotificationNames.favoriteRefresh)) { _ in
            guard appViewModel.selection == 0 else { return }
            getViewStateAndFavoriteList(manual: true)
        }
        .onChange(of: scenePhase) { oldValue, newValue in
            switch newValue {
                case .active:
                    self.timer?.invalidate()
                    self.timer = nil
                    // 只有当前在收藏页面时才触发刷新
                    if second > 300 && appViewModel.selection == 0 {
                        getViewStateAndFavoriteList()
                    }
                case .background:
                    Logger.debug("background。。。。", category: .app)
                case .inactive:
                    Logger.debug("inactive。。。。", category: .app)
                    startTimer()
                @unknown default:
                    break
            }
        }
        .onAppear {
            if firstLoad {
                getViewStateAndFavoriteList()
                firstLoad = false
            }
            appViewModel.favoriteViewModel.refreshView()
            if appViewModel.favoriteViewModel.roomList.count > 0 {
                liveViewModel.roomList = appViewModel.favoriteViewModel.roomList
            }
        }
    }
    // Keep real controls mounted while an empty collection refreshes. The system
    // sidebar can then reclaim focus on Menu instead of exiting a focusless tab.
    private var emptyFavorites: some View {
        ContentUnavailableView {
            Label(
                appViewModel.favoriteViewModel.cloudReturnError ? "收藏同步失败" : "暂无收藏",
                systemImage: appViewModel.favoriteViewModel.cloudReturnError ? "icloud.slash" : "star"
            )
        } description: {
            if appViewModel.favoriteViewModel.cloudReturnError {
                Text(appViewModel.favoriteViewModel.cloudKitStateString)
            } else {
                Text("观看直播时添加收藏，即可在这里快速找到。")
            }
            if appViewModel.favoriteViewModel.isLoading {
                ProgressView("正在读取收藏…")
            }
        } actions: {
            HStack(spacing: 30) {
                Button {
                    appViewModel.selection = 1
                } label: {
                    Label {
                        Text("去观看")
                    } icon: {
                        Image(systemName: "play.fill")
                    }
                    .frame(height: emptyActionContentHeight)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .accessibilityIdentifier("favorites.browse")

                Button {
                    getViewStateAndFavoriteList(manual: true)
                } label: {
                    Label {
                        Text("刷新")
                    } icon: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .frame(height: emptyActionContentHeight)
                }
                .accessibilityIdentifier("favorites.refresh")
            }
            .focusSection()
        }
    }
}


//MARK: Events
extension FavoriteMainView {
    private func getViewStateAndFavoriteList(manual: Bool = false) {
        if manual {
            // 仅合并连续手动按键；自动刷新不能拦截用户发起的新一轮刷新。
            guard !isManualRefreshRunning else { return }
            isManualRefreshRunning = true
            refreshCycle &+= 1
        }
        Task { @MainActor in
            if manual {
                await appViewModel.favoriteViewModel.pullToRefresh()
                isManualRefreshRunning = false
            } else {
                await appViewModel.favoriteViewModel.syncWithActor()
            }
            liveViewModel.roomList = appViewModel.favoriteViewModel.roomList
            self.second = 0
            TopShelfManager.notifyContentChanged()
        }
    }
    
    func startTimer() {
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            // 线程前提:scheduledTimer 挂在当前(主)RunLoop,回调必在主线程,判断错误会 trap。
            MainActor.assumeIsolated {
                second += 1
            }
        }
        timer?.fire()
    }
}

// MARK: - Section Header
struct FavoriteSectionHeader: View {
    let title: String
    let count: Int
    let isLive: Bool
    var showsRefreshHint = false

    var body: some View {
        HStack(spacing: 12) {
            // 颜色指示条
            RoundedRectangle(cornerRadius: 3)
                .fill(isLive ? Color.green : Color.gray)
                .frame(width: 6, height: 28)

            // 标题
            Text(title)
                .font(.title2.bold())

            // 数量标签
            Text("\(count)")
                .font(.system(size: 22, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(
                    Capsule()
                        .fill(Color.gray.opacity(0.3))
                )

            Spacer()

            if showsRefreshHint {
                Label("刷新", systemImage: "playpause")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("按遥控器播放或暂停键刷新收藏")
                    .padding(.trailing, 50)
            }
        }
    }
}
