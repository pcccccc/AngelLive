import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
import SwiftUI

extension EnvironmentValues {
    @Entry var homePageMargin: CGFloat = AppConstants.Spacing.xl
}

private struct HomeRoomPresentation: Identifiable {
    let id: String
    let room: LiveModel
    let reason: String?
    let transitionSourceID: String?

    init(id: String? = nil, room: LiveModel, reason: String? = nil, transitionSourceID: String? = nil) {
        self.id = id ?? room.id
        self.room = room
        self.reason = reason
        self.transitionSourceID = transitionSourceID
    }
}

struct HomeFavoriteSection: View {
    @Environment(AppFavoriteModel.self) private var favoriteModel
    let cardWidth: CGFloat
    let safeAreaInsets: EdgeInsets
    let namespace: Namespace.ID
    let onSelect: (LiveModel) -> Void

    var body: some View {
        let rooms = favoriteModel.liveRoomList.prefix(10)
        if !rooms.isEmpty {
            HomeRoomSection(
                title: "我的收藏",
                subtitle: favoriteModel.isFavoriteStatusRefreshing ? "状态更新中" : nil,
                items: rooms.map { HomeRoomPresentation(room: $0) },
                cardWidth: cardWidth,
                safeAreaInsets: safeAreaInsets,
                emptyMessage: "收藏常看的直播间，之后可以从这里快速进入",
                emptySystemImage: "heart",
                trailing: {
                    NavigationLink {
                        FavoriteView(embeddedInNavigationStack: true)
                            .toolbar(.visible, for: .navigationBar)
                    } label: {
                        HomeSeeAllLabel()
                    }
                },
                onSelect: { item in onSelect(item.room) },
                namespace: namespace
            )
            .padding(.top, HomeNavigationMetrics.heroSectionSpacingAdjustment)
        }
    }
}

struct HomePluginRoomSection: View {
    let entry: HomeSectionEntry
    let cardWidth: CGFloat
    let safeAreaInsets: EdgeInsets
    let gridColumnCount: Int?
    let posterMetrics: PosterGridMetrics
    let namespace: Namespace.ID
    let onSelect: (LiveModel, [LiveModel], String?) -> Void

    private var rooms: [LiveModel] {
        entry.section.items.map(\.room)
    }

    private var subtitle: String {
        let source = entry.section.personalized
            ? "为你推荐 · 来自 \(entry.pluginDisplayName)"
            : "来自 \(entry.pluginDisplayName)"
        guard let subtitle = entry.section.subtitle, !subtitle.isEmpty else {
            return source
        }
        return "\(subtitle) · \(source)"
    }

    private var route: HomeCategoryRoute? {
        entry.section.seeAllTarget.map {
            HomeCategoryRoute(
                pluginId: entry.pluginId,
                liveType: entry.liveType,
                category: $0,
                fallbackTitle: entry.section.title
            )
        }
    }

    var body: some View {
        HomeRoomSection(
            title: entry.section.title,
            subtitle: subtitle,
            items: entry.section.items.map {
                HomeRoomPresentation(
                    id: $0.id,
                    room: $0.room,
                    reason: $0.reason,
                    transitionSourceID: "home-item:\($0.id)"
                )
            },
            cardWidth: cardWidth,
            safeAreaInsets: safeAreaInsets,
            gridColumnCount: gridColumnCount,
            posterMetrics: entry.usesPosters ? posterMetrics : nil,
            trailing: {
                if let route {
                    NavigationLink(value: route) {
                        HomeSeeAllLabel()
                    }
                }
            },
            onSelect: { item in onSelect(item.room, rooms, item.transitionSourceID) },
            namespace: namespace
        )
    }
}

private struct HomeRoomSection<Trailing: View>: View {
    @Environment(\.homePageMargin) private var pageMargin
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var measuredRailHeight: CGFloat = 0
    @ScaledMetric(relativeTo: .title3) private var titleSize: CGFloat = 20

    let title: String
    let subtitle: String?
    let items: [HomeRoomPresentation]
    let cardWidth: CGFloat
    let safeAreaInsets: EdgeInsets
    let gridColumnCount: Int?
    let posterMetrics: PosterGridMetrics?
    let emptyMessage: String?
    let emptySystemImage: String
    let trailing: Trailing
    let onSelect: (HomeRoomPresentation) -> Void
    let namespace: Namespace.ID

    init(
        title: String,
        subtitle: String?,
        items: [HomeRoomPresentation],
        cardWidth: CGFloat,
        safeAreaInsets: EdgeInsets,
        gridColumnCount: Int? = nil,
        posterMetrics: PosterGridMetrics? = nil,
        emptyMessage: String? = nil,
        emptySystemImage: String = "rectangle.stack",
        @ViewBuilder trailing: () -> Trailing,
        onSelect: @escaping (HomeRoomPresentation) -> Void,
        namespace: Namespace.ID
    ) {
        self.title = title
        self.subtitle = subtitle
        self.items = items
        self.posterMetrics = posterMetrics
        self.cardWidth = posterMetrics.map { gridColumnCount == nil ? $0.railWidth : $0.itemWidth } ?? cardWidth
        self.safeAreaInsets = safeAreaInsets
        self.gridColumnCount = gridColumnCount.map { posterMetrics?.columns ?? $0 }
        self.emptyMessage = emptyMessage
        self.emptySystemImage = emptySystemImage
        self.trailing = trailing()
        self.onSelect = onSelect
        self.namespace = namespace
    }

    var body: some View {
        // 单行标题旁的“全部”已有 44pt 点击区，只补足字底到卡片还差的距离。
        let titleInset = subtitle?.isEmpty == false ? 0 : max(0, (44 - titleSize) / 2)
        VStack(alignment: .leading, spacing: max(0, AppConstants.Spacing.md - titleInset)) {
            HomeSectionHeader(title: title, subtitle: subtitle) {
                trailing
            }

            if items.isEmpty, let emptyMessage {
                HomeEmptyRail(message: emptyMessage, systemImage: emptySystemImage)
            } else if let gridColumnCount {
                LazyVGrid(
                    columns: posterMetrics?.gridItems ?? Array(
                        repeating: GridItem(.fixed(cardWidth), spacing: AppConstants.Spacing.md, alignment: .top),
                        count: gridColumnCount
                    ),
                    alignment: .leading,
                    spacing: posterMetrics?.lineSpacing ?? AppConstants.Spacing.xl
                ) {
                    ForEach(items) { item in
                        roomButton(for: item)
                    }
                }
                .padding(.horizontal, pageMargin)
            } else {
                roomScroll
            }
        }
    }

    private var roomScroll: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: AppConstants.Spacing.md) {
                ForEach(items) { item in
                    roomButton(for: item)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            // Lazy horizontal layout can size itself from a short
                            // first card. Keep room for the tallest measured card
                            // so longer titles and streamer names remain visible.
                            if height > measuredRailHeight { measuredRailHeight = height }
                        }
                }
            }
            .padding(.leading, pageMargin + safeAreaInsets.leading)
            .padding(.trailing, pageMargin + safeAreaInsets.trailing)
        }
        .contentMargins(0, for: .scrollContent)
        .frame(minHeight: measuredRailHeight)
        .clipped()
        .scrollIndicators(.hidden)
        .padding(.leading, -safeAreaInsets.leading)
        .padding(.trailing, -safeAreaInsets.trailing)
        .onChange(of: cardWidth) { _, _ in measuredRailHeight = 0 }
        .onChange(of: dynamicTypeSize) { _, _ in measuredRailHeight = 0 }
        .onChange(of: items.map(\.id)) { _, _ in measuredRailHeight = 0 }
    }

    private func roomButton(for item: HomeRoomPresentation) -> some View {
        HomeRoomCardButton(item: item, cardWidth: cardWidth, posterMetrics: posterMetrics,
                           namespace: namespace, onSelect: onSelect)
    }
}

private struct HomeRoomCardButton: View {
    let item: HomeRoomPresentation
    let cardWidth: CGFloat
    let posterMetrics: PosterGridMetrics?
    let namespace: Namespace.ID
    let onSelect: (HomeRoomPresentation) -> Void

    var body: some View {
        Group {
            if item.room.playlistChannel != nil {
                cardButton
            } else {
                cardButton.accessibilityLabel("\(RoomTitleTranslationService.shared.displayTitle(for: item.room.roomTitle))，\(item.room.userName)")
            }
        }
        .accessibilityHint("打开播放页")
    }

    private var cardButton: some View {
        Button {
            onSelect(item)
        } label: {
            if let posterMetrics {
                PosterCardView(room: item.room, compact: posterMetrics.compact, namespace: namespace,
                               transitionSourceID: item.transitionSourceID)
                    .frame(width: cardWidth)
            } else {
                LiveRoomCard(
                    room: item.room,
                    width: cardWidth,
                    liveCheckMode: .none,
                    presentation: .home,
                    recommendationReason: item.reason,
                    disableTapGesture: true,
                    transitionSourceID: item.transitionSourceID
                )
                .environment(\.roomTransitionNamespace, namespace)
            }
        }
        .buttonStyle(HomeCardButtonStyle())
        .liveRoomCardContextMenu(for: item.room)
    }
}

private struct HomeSectionHeader<Trailing: View>: View {
    @Environment(\.homePageMargin) private var pageMargin
    let title: String
    let subtitle: String?
    let trailing: Trailing

    init(
        title: String,
        subtitle: String?,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: subtitle?.isEmpty == false ? .firstTextBaseline : .center, spacing: AppConstants.Spacing.md) {
            VStack(alignment: .leading, spacing: AppConstants.Spacing.xs) {
                Text(title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(AppConstants.Colors.primaryText)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(AppConstants.Colors.secondaryText)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: AppConstants.Spacing.sm)
            trailing
        }
        .padding(.horizontal, pageMargin)
    }
}

private struct HomeEmptyRail: View {
    @Environment(\.homePageMargin) private var pageMargin
    let message: String
    let systemImage: String

    private var icon: KubaiLineName {
        switch systemImage {
        case "sparkles": .sparkles
        case "tv", "play.tv": .tv
        case "heart", "heart.fill": .heart
        default: .radio
        }
    }

    var body: some View {
        HStack(spacing: AppConstants.Spacing.md) {
            KubaiLineIcon(icon, progress: 0, size: 18, strokeWidth: 2.0, color: .secondary)
                .frame(width: 34, height: 34)
                .accessibilityHidden(true)

            Text(message)
                .font(.subheadline)
                .foregroundStyle(AppConstants.Colors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, pageMargin)
        .frame(minHeight: 58)
        .accessibilityElement(children: .combine)
    }
}

private struct HomeSeeAllLabel: View {
    var body: some View {
        HStack(spacing: AppConstants.Spacing.xs) {
            Text("全部")
            Image(systemName: "chevron.right")
                .font(.caption.bold())
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(AppConstants.Colors.secondaryText)
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

struct HomeRoomSectionsLoading: View {
    let featuredCardWidth: CGFloat
    let compactCardWidth: CGFloat
    let safeAreaInsets: EdgeInsets
    let posterMetrics: PosterGridMetrics
    let showsSingleSource: Bool
    let posterSources: [Bool]

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            ForEach(0..<(showsSingleSource && posterSources.first == true ? 1 : 2), id: \.self) { index in
                HomeRoomSectionLoading(
                    cardWidth: index == 0 ? featuredCardWidth : compactCardWidth,
                    safeAreaInsets: safeAreaInsets,
                    posters: posterSources.indices.contains(index) && posterSources[index] ? posterMetrics : nil,
                    isGrid: showsSingleSource
                )
            }
        }
        .accessibilityHidden(true)
    }
}

private struct HomeRoomSectionLoading: View {
    @Environment(\.homePageMargin) private var pageMargin
    let cardWidth: CGFloat
    let safeAreaInsets: EdgeInsets
    let posters: PosterGridMetrics?
    let isGrid: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: AppConstants.Spacing.md) {
            VStack(alignment: .leading, spacing: 8) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.secondary.opacity(0.18))
                    .frame(width: 96, height: 22)
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.secondary.opacity(0.12))
                    .frame(width: 132, height: 12)
            }
            .padding(.horizontal, pageMargin)
            .safeShimmering()

            if let posters, isGrid {
                posters.skeletonRows()
            } else {
                skeletonRail
            }
        }
    }

    private var skeletonRail: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: AppConstants.Spacing.md) {
                ForEach(0..<(posters?.columns ?? 2) + 1, id: \.self) { _ in
                    if let posters {
                        PosterCardSkeleton(compact: posters.compact).frame(width: posters.railWidth).safeShimmering()
                    } else {
                        LiveRoomCardSkeleton(width: cardWidth, presentation: .home)
                    }
                }
            }
            .padding(.leading, pageMargin + safeAreaInsets.leading)
            .padding(.trailing, pageMargin + safeAreaInsets.trailing)
        }
        .contentMargins(0, for: .scrollContent)
        .scrollDisabled(true)
        .scrollIndicators(.hidden)
        .clipped()
        .padding(.leading, -safeAreaInsets.leading)
        .padding(.trailing, -safeAreaInsets.trailing)
    }
}

struct HomeFeedFailureCard: View {
    @Environment(\.homePageMargin) private var pageMargin
    let pluginNames: [String]
    let isRefreshing: Bool
    let retry: () -> Void

    var body: some View {
        HStack(spacing: AppConstants.Spacing.md) {
            SettingRowKubaiIcon(.triangleAlert, palette: .amberOrange, size: 24, frameWidth: 24)

            VStack(alignment: .leading, spacing: AppConstants.Spacing.xs) {
                Text("部分首页内容暂不可用")
                    .font(.subheadline.weight(.semibold))
                Text(pluginNames.joined(separator: "、"))
                    .font(.caption)
                    .foregroundStyle(AppConstants.Colors.secondaryText)
                    .lineLimit(2)
            }

            Spacer()

            Button(action: retry) {
                Text("重试")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .disabled(isRefreshing)
        }
        .padding(AppConstants.Spacing.lg)
        .background(
            AppConstants.Colors.secondaryBackground,
            in: RoundedRectangle(cornerRadius: AppConstants.CornerRadius.lg)
        )
        .padding(.horizontal, pageMargin)
    }
}
