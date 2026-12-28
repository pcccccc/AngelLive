#if canImport(KSPlayer)
import SwiftUI
import AngelLiveCore
import Kingfisher

struct ShortDramaEpisodesPanelContent: View {
    let room: LiveModel
    let model: ShortDramaPlaybackModel
    let onSelect: (String) -> Void
    let availableWidth: CGFloat
    let inDrawer: Bool
    let animateCurrentEpisode: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .body) private var cellHeight: CGFloat = 48
    @State private var browseGroupID: String?
    @State private var positionedLayout: EpisodeGridLayout?

    private var episodeGroups: [ShortDramaEpisodeGroup] {
        ShortDramaEpisodeGroup.make(from: model.episodes)
    }

    private var browsedGroup: ShortDramaEpisodeGroup? {
        let groups = episodeGroups
        return groups.first { $0.id == browseGroupID }
            ?? groups.first { $0.contains(episodeID: model.selectedEpisodeID) }
            ?? groups.first
    }

    private var columns: [GridItem] {
        let count = ShortDramaPanelMetrics.episodeColumns(width: availableWidth, inDrawer: inDrawer,
                                                         accessibility: dynamicTypeSize.isAccessibilitySize)
        return Array(repeating: GridItem(.flexible(), spacing: 8), count: count)
    }

    var body: some View {
        let group = browsedGroup
        let visibleEpisodes = group?.episodes ?? []
        let scrollEpisodeID = group?.contains(episodeID: model.selectedEpisodeID) == true
            ? model.selectedEpisodeID : visibleEpisodes.first?.id
        VStack(spacing: 0) {
            if !dynamicTypeSize.isAccessibilitySize { episodeInformation }

            GeometryReader { viewport in
                ScrollViewReader { proxy in
                    ScrollView {
                        // 辅助字号下允许作品信息随列表滚动，给短边窗口保留选集空间。
                        if dynamicTypeSize.isAccessibilitySize {
                            episodeInformation.padding(.top, inDrawer ? 12 : 0)
                        }
                        LazyVGrid(columns: columns, spacing: 8) {
                            ForEach(visibleEpisodes) { episode in
                                episodeCell(episode)
                                    .id(episode.id)
                            }
                        }
                        .padding(.horizontal, ShortDramaPanelMetrics.contentInset)
                        .padding(.top, inDrawer ? 12 : 0)
                        .padding(.bottom, inDrawer ? 20 : 24)
                    }
                    .scrollIndicators(.hidden)
                    .mask {
                        VStack(spacing: 0) {
                            if inDrawer {
                                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                                    .frame(height: 12)
                            }
                            Color.black
                            if inDrawer {
                                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                    .frame(height: 20)
                            }
                        }
                    }
                    .task(id: EpisodeScrollTarget(
                        episodeID: scrollEpisodeID,
                        layout: EpisodeGridLayout(
                            groupID: group?.id,
                            episodeIDs: visibleEpisodes.map(\.id),
                            width: viewport.size.width,
                            columnCount: columns.count
                        )
                    )) {
                        guard viewport.size.height > 0, let id = scrollEpisodeID else { return }
                        let layout = EpisodeGridLayout(
                            groupID: group?.id,
                            episodeIDs: visibleEpisodes.map(\.id),
                            width: viewport.size.width,
                            columnCount: columns.count
                        )
                        // 仅在分组、内容或列布局变化时重新定位，播放采样不打断浏览。
                        guard positionedLayout != layout else { return }
                        // Let the lazy grid register stable targets after insertion/reflow.
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        withTransaction(Transaction(animation: nil)) {
                            proxy.scrollTo(id, anchor: .center)
                        }
                        positionedLayout = layout
                    }
                }
            }
        }
        .frame(maxWidth: 560, maxHeight: .infinity, alignment: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: episodeGroups.map(\.id), initial: true) { _, groupIDs in
            // Pin the initial choice for this presentation. If the directory removes it,
            // browsedGroup already resolves to the current episode's group or the first.
            if browseGroupID == nil || !groupIDs.contains(where: { $0 == browseGroupID }) {
                browseGroupID = browsedGroup?.id
            }
        }
    }

    private var episodeInformation: some View {
        VStack(spacing: 0) {
            episodeHeader
            episodeListHeader
                .padding(.horizontal, ShortDramaPanelMetrics.contentInset)
                .padding(.bottom, inDrawer ? 0 : 12)
        }
    }

    @ViewBuilder
    private var episodeListHeader: some View {
        if episodeGroups.count > 1 {
            episodeGroupMenu.frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text("剧集列表")
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var episodeGroupMenu: some View {
        Menu {
            Picker("集数区间", selection: Binding(
                get: { browsedGroup?.id ?? "" },
                set: { browseGroupID = $0 }
            )) {
                ForEach(episodeGroups) { group in
                    Text(group.title).tag(group.id)
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(browsedGroup?.title ?? "剧集列表")
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.white)
            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("集数区间")
        .accessibilityValue(browsedGroup?.title ?? "")
    }

    private var episodeHeader: some View {
        HStack(alignment: .top, spacing: 12) {
            poster
                .frame(width: 60, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                Text(room.roomTitle.isEmpty ? room.userName : room.roomTitle)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text("可播 \(model.episodes.count) 集")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.68))
                if let providerName = model.selectedEpisode?.cdn.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !providerName.isEmpty {
                    Text(providerName)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                } else if let note = model.selectionNote {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, ShortDramaPanelMetrics.contentInset)
        .padding(.bottom, 20)
    }

    @ViewBuilder
    private var poster: some View {
        if let url = URL(string: room.roomCover), !room.roomCover.isEmpty {
            KFImage.downsampled(
                url,
                size: CGSize(width: 75, height: 105),
                displayScale: displayScale,
                liveType: room.liveType
            )
                .resizable()
                .scaledToFill()
        } else {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.white.opacity(0.08))
                .overlay {
                    Image(systemName: "film")
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(.white.opacity(0.55))
                }
        }
    }

    private func episodeCell(_ episode: ShortDramaEpisode) -> some View {
        let isSelected = episode.id == model.selectedEpisodeID
        return Button {
            onSelect(episode.id)
        } label: {
            ZStack(alignment: .topTrailing) {
                Text("\(episode.number)")
                    .font(.body.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if isSelected {
                    Image(systemName: "waveform")
                        .font(.system(size: 10, weight: .semibold))
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(PlayerDetailChrome.accent)
                        .symbolEffect(.scale.up, isActive: animateCurrentEpisode)
                        .padding(5)
                        .accessibilityHidden(true)
                }
            }
            .frame(height: max(44, cellHeight))
            .background(isSelected ? PlayerDetailChrome.accent.opacity(0.16) : .white.opacity(0.045),
                        in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isSelected ? PlayerDetailChrome.accent : .white.opacity(0.08), lineWidth: isSelected ? 1.5 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isSelected ? "第 \(episode.number) 集，当前集" : "第 \(episode.number) 集")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct EpisodeScrollTarget: Equatable {
    let episodeID: String?
    let layout: EpisodeGridLayout
}

private struct EpisodeGridLayout: Equatable {
    let groupID: String?
    let episodeIDs: [String]
    let width: CGFloat
    let columnCount: Int
}

struct ShortDramaSettingsPanelContent: View {
    @Binding var playbackRate: Float
    @Binding var autoplay: Bool
    let availableWidth: CGFloat
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("播放速度")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.68))
                        ShortDramaRatePicker(
                            selection: $playbackRate,
                            availableWidth: max(0, availableWidth - 40),
                            onSelect: { _ in }
                        )
                    }

                    Toggle(isOn: $autoplay) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("自动连播")
                                .font(.body.weight(.medium))
                                .foregroundStyle(.white)
                            Text("本集结束后播放下一集")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.62))
                        }
                    }
                    .frame(minHeight: 52)
                    .tint(AppConstants.Colors.accent)
                    .accessibilityHint("控制本集结束后是否自动播放下一集")
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
            }
        }
        .frame(maxWidth: 560, maxHeight: .infinity, alignment: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

#endif
