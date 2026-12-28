import AngelLiveCore
import SwiftUI

private struct TVHomeSeeAllButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(Surface(isPressed: configuration.isPressed))
    }

    private struct Surface: ViewModifier {
        let isPressed: Bool
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        func body(content: Content) -> some View {
            content
                .font(dynamicTypeSize.isAccessibilitySize
                      ? .body.weight(.semibold) : .system(size: 23, weight: .semibold))
                .padding(.horizontal, 20)
                .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 8 : 0)
                .frame(minHeight: 48)
                .foregroundStyle(isFocused ? TVSurface.focusForeground : Color.white.opacity(0.88))
                .background {
                    Capsule()
                        .fill(isFocused ? TVSurface.focusFill : Color.white.opacity(0.10))
                        .shadow(color: isFocused ? TVSurface.focusShadow : .clear, radius: 12, y: 6)
                }
                .contentShape(Capsule())
                .scaleEffect(isFocused && !reduceMotion ? 1.04 : 1)
                .animation(TVMotion.focusLift(reduceMotion: reduceMotion), value: isFocused)
                .opacity(isEnabled ? (isPressed ? 0.8 : 1) : 0.45)
        }
    }
}

struct TVHomeRoomRail: View {
    let rail: TVHomeRailData
    let cardWidth: CGFloat
    let appViewModel: AppState
    let onSeeAll: (PluginHomeCategoryRoute) -> Void
    let playback: TVHomePlaybackCoordinator

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var liveViewModel: LiveViewModel

    init(
        rail: TVHomeRailData,
        cardWidth: CGFloat,
        appViewModel: AppState,
        onSeeAll: @escaping (PluginHomeCategoryRoute) -> Void,
        playback: TVHomePlaybackCoordinator
    ) {
        self.rail = rail
        self.cardWidth = cardWidth
        self.appViewModel = appViewModel
        self.onSeeAll = onSeeAll
        self.playback = playback

        let roomListType: LiveRoomListType = rail.playbackMode == .favorite ? .favorite : .live
        let viewModel = LiveViewModel(
            roomListType: roomListType,
            liveType: rail.items.first?.room.liveType ?? .placeholder,
            appViewModel: appViewModel,
            shouldLoadData: false
        )
        viewModel.roomList = rail.rooms
        _liveViewModel = State(initialValue: viewModel)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(alignment: .firstTextBaseline, spacing: 22) {
                Text(rail.title)
                    .font(dynamicTypeSize.isAccessibilitySize ? .title3.bold() : TVTypography.sectionTitle)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)

                if let subtitle = rail.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(dynamicTypeSize.isAccessibilitySize ? .body.weight(.medium) : TVTypography.cardMeta)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                if let route = rail.route {
                    Button {
                        onSeeAll(route)
                    } label: {
                        HStack(spacing: 6) {
                            Text("查看全部")
                            Image(systemName: "chevron.right")
                                .accessibilityHidden(true)
                        }
                    }
                    .buttonStyle(TVHomeSeeAllButtonStyle())
                    .focusEffectDisabled()
                    .fixedSize()
                    .accessibilityLabel("查看全部，\(route.title)")
                }
            }
            .padding(.horizontal, TVLayout.horizontalSafeArea)

            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: rail.usesPosters ? TVPosterLayout.posterCardSpacing : TVLayout.gridCardSpacing) {
                    ForEach(rail.items) { item in
                        let card = TVHomePlaybackCoordinator.Card.rail(rail.id, item.id)
                        LiveCardView(
                            index: item.index,
                            currentLiveModel: item.room,
                            onToast: playback.show,
                            cardWidth: cardWidth,
                            coverHeight: rail.usesPosters ? cardWidth / OnDemandListProfile.posterAspectRatio : TVLayout.roomCoverHeight(for: cardWidth),
                            usesPoster: rail.usesPosters,
                            homeSelection: {
                                playback.open(room: item.room, rooms: rail.rooms, mode: rail.playbackMode, card: card)
                            },
                            onCoverPresentationChange: playback.cardCoverChanged,
                            showsPlatformBadge: rail.subtitle?.isEmpty ?? true,
                            isCheckingHomeRoom: playback.validatingCard == card,
                            cancelHomeCheck: { playback.cancelValidation(for: card) }
                        )
                        .environment(liveViewModel)
                        .environment(appViewModel)
                        .frame(width: cardWidth)
                        .frame(minHeight: rail.usesPosters ? nil : TVLayout.roomCardHeight(for: cardWidth), alignment: .top)
                    }
                }
                .padding(.horizontal, TVLayout.horizontalSafeArea)
            }
            .scrollClipDisabled()
        }
        .focusSection()
        .onChange(of: rail.rooms) { _, rooms in
            liveViewModel.roomList = rooms
        }
    }
}

struct TVHomeFailureCard: View {
    let pluginNames: [String]
    let isRefreshing: Bool
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 22) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title2)
            VStack(alignment: .leading, spacing: 4) {
                Text("部分内容加载失败")
                    .font(.headline)
                Text(pluginNames.joined(separator: "、"))
                    .font(TVTypography.cardMeta)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Button("重试", action: retry)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .fixedSize()
                .disabled(isRefreshing)
        }
        .padding(28)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

struct TVHomeRailData: Identifiable {
    struct Item: Identifiable {
        let id: String
        let index: Int
        let room: LiveModel
    }

    let id: String
    let title: String
    let subtitle: String?
    let items: [Item]
    var rooms: [LiveModel] { items.map(\.room) }
    let route: PluginHomeCategoryRoute?
    let playbackMode: TVHomePlaybackMode
    var usesPosters = false
}

extension Array where Element == LiveModel {
    // Keep the original collection and look up each room on demand, including on tvOS 17.
    var tvIndexedRooms: some RandomAccessCollection<(offset: Int, element: LiveModel)> {
        indices.lazy.map { (offset: $0, element: self[$0]) }
    }
}

/// Each view retains only the projection of its current immutable array.
@MainActor
final class TVArrayProjection<Input, Output> {
    private let build: @MainActor ([Input]) -> [Output]
    private var snapshot: (source: [Input], result: [Output])?

    init(_ build: @escaping @MainActor ([Input]) -> [Output]) {
        self.build = build
    }

    func values(for source: [Input]) -> [Output] {
        if let snapshot, source.isTriviallyIdentical(to: snapshot.source) { return snapshot.result }
        let result = build(source)
        snapshot = (source, result)
        return result
    }
}
