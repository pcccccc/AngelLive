import AngelLiveCore
import Kingfisher
import SharedAssets
import SwiftUI
import UIKit

struct TVVodWorkDetailView: View {
    let room: LiveModel
    @Environment(AppState.self) private var app
    let model: VodPlaybackModel
    let frozenProgress: DetailProgress?
    let onExit: () -> Void
    let onPlay: (VodEpisode, String?) -> Void

    @FocusState private var focus: Item?
    @State private var sourceOptions: VodEpisodeSourceOptions?
    @State private var groups: [TVVodEpisodeRange] = []
    @State private var selectedGroup = 0
    @State private var reload = 0
    @State private var loadedRevision: Int?
    @State private var returnFocus: Item?
    @State private var returnSeasonID: String?
    @State private var requestedEpisodeID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum SectionID: Hashable { case episodes }
    private enum Item: Hashable { case play, favorite, retry, exit, episode(String) }

    /// Keep the browser mounted behind playback without subscribing to every progress sample.
    struct DetailProgress {
        let preferredEpisode: VodEpisode?
        let snapshot: VodProgressSnapshot?

        @MainActor init(model: VodPlaybackModel) {
            preferredEpisode = model.preferredEpisode
            snapshot = model.progressSnapshot
        }
    }

    private var isActive: Bool { frozenProgress == nil }
    private var isPrepared: Bool { loadedRevision == reload && !model.isLoadingDetail }

    private var sourceQuery: VodEpisodeSourceOptions.Query? {
        guard isActive, isPrepared, let episodeID = model.preferredEpisode?.id else { return nil }
        return .init(episodeID: episodeID, reload: reload)
    }

    private var currentSourceOptions: VodEpisodeSourceOptions? {
        guard let sourceOptions, sourceOptions.query == sourceQuery else { return nil }
        return sourceOptions
    }

    private var supported: Bool { VodHostRouting.isVod(room) }

    var body: some View {
        let revision = reload
        let sourceQuery = sourceQuery
        GeometryReader { geometry in
            let inset = TVLayout.horizontalSafeArea
            Group {
                if !supported {
                    status("点播协议不兼容", message: "当前插件版本未提供受支持的点播能力。", canRetry: false)
                } else if !isPrepared {
                    VStack(spacing: 22) {
                        ProgressView().arcLoadingStyle(size: 64, lineWidth: 2.5).tint(.white)
                        Text("正在加载作品").font(.title3)
                    }
                } else if let error = model.errorMessage, model.detail == nil {
                    status("无法加载作品", message: error, canRetry: true)
                } else if let detail = model.detail, !detail.episodes.isEmpty {
                    let progress = frozenProgress ?? DetailProgress(model: model)
                    ScrollViewReader { page in
                        ScrollView(showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 20) {
                                overview(detail, progress: progress, size: geometry.size, inset: inset)
                                    .focusSection()
                                if let warning = model.progressWarning {
                                    Text(verbatim: warning).font(TVTypography.cardMeta).padding(.horizontal, inset)
                                }
                                if detail.kind == .series {
                                    episodeBrowser(detail, progress: progress.snapshot, page: page)
                                        .padding(.horizontal, inset)
                                        .id(SectionID.episodes)
                                        .focusSection()
                                }
                            }
                            .padding(.bottom, detail.kind == .series ? inset : 0)
                        }
                        .defaultFocus($focus, returnFocus ?? .play)
                    }
                } else {
                    status("暂无可播放内容", message: "当前作品没有可用的播放信息。", canRetry: true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.black)
        .ignoresSafeArea(.container)
        .environment(\.colorScheme, .dark)
        .task(id: isActive ? revision : nil) {
            guard !Task.isCancelled, isActive, revision == reload, supported else { return }
            // The player cancels its model on exit. Reopen the cached detail and progress
            // without replacing the mounted browser, even when the episode failed to load.
            let returning = loadedRevision == revision
            await model.showDetail()
            guard !Task.isCancelled, isActive, revision == reload else { return }
            if returning {
                if let returnSeasonID { model.selectSeason(id: returnSeasonID) }
                if case .episode(let id) = returnFocus {
                    requestedEpisodeID = id
                } else {
                    focus = .play
                }
            } else if model.detail?.kind == .series {
                groups = TVVodEpisodeRange.make(from: model.seasonEpisodes)
                selectedGroup = 0
            }
            loadedRevision = revision
        }
        .task(id: sourceQuery) { await discoverSources(for: sourceQuery) }
    }

    private func status(_ title: String, message: String, canRetry: Bool) -> some View {
        AppEmptyStateView(icon: .film, tone: .neutral, surface: .page, title: title, message: message) {
            HStack(spacing: 24) {
                if canRetry {
                    Button("重试") { reload += 1 }.focused($focus, equals: .retry)
                }
                Button("返回", action: onExit).focused($focus, equals: .exit)
            }
            .buttonStyle(TVVodPillStyle())
        }
        .defaultFocus($focus, canRetry ? .retry : .exit)
    }

    private func overview(_ detail: VodWorkDetail, progress: DetailProgress, size: CGSize, inset: CGFloat) -> some View {
        let artwork = detail.heroArtwork(portrait: false, preferredEpisode: progress.preferredEpisode)
        let sourceOptions = currentSourceOptions
        return MediaHeroStage(title: detail.title, metadata: detail.displayMetadata(formatTime: tvPlayerTimeLabel),
                              tags: detail.displayTags(sourceCount: sourceOptions?.sources.count ?? 0), synopsis: nil,
                              titleFont: .system(size: 50, weight: .bold),
                              height: detail.kind == .series ? min(530, size.height * 0.49) : size.height,
                              inset: inset, topClearance: TVLayout.verticalSafeArea, landscape: true, fitsPoster: artwork.fitsPoster) {
            TVVodArtwork(
                path: artwork.url,
                contentMode: artwork.fitsPoster ? .fit : .fill,
                pluginId: detail.pluginID
            )
        } actions: {
            if let synopsis = detail.synopsis, !synopsis.isEmpty {
                Text(verbatim: synopsis)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.86))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .tvReadableCopy()
            }
            HStack(spacing: 12) {
                if let episode = progress.preferredEpisode {
                    Button { open(episode, from: .play) } label: {
                        Label(detail.playTitle(for: episode, snapshot: progress.snapshot, formatTime: tvPlayerTimeLabel),
                              systemImage: "play.fill")
                    }
                    .buttonStyle(TVVodPillStyle(selected: true))
                    .focusEffectDisabled()
                    .focused($focus, equals: .play)
                    #if !canImport(KSPlayer)
                    .disabled(true)
                    #endif
                }
                OnDemandFavoriteButton(room: room, favorites: app.favoriteViewModel) { title, symbol in
                    Label(title, systemImage: symbol)
                }
                .buttonStyle(TVVodPillStyle(selected: false))
                .focusEffectDisabled()
                .focused($focus, equals: .favorite)
                if let sourceOptions, sourceOptions.sources.count > 1 { sourcePicker(sourceOptions) }
            }
        }
    }

    private func sourcePicker(_ options: VodEpisodeSourceOptions) -> some View {
        Menu {
            ForEach(options.sources) { source in
                Button {
                    guard currentSourceOptions?.query == options.query else { return }
                    sourceOptions?.select(source.id)
                } label: {
                    if source.id == options.selectedID { Label(source.title, systemImage: "checkmark") }
                    else { Text(verbatim: source.title) }
                }
            }
        } label: {
            Label(options.selectedTitle ?? "选择线路", systemImage: "point.3.connected.trianglepath.dotted")
        }
        .buttonBorderShape(.capsule)
        .accessibilityLabel("播放线路")
        .accessibilityValue(options.selectedTitle ?? "默认")
    }

    private func episodeBrowser(_ detail: VodWorkDetail, progress: VodProgressSnapshot?, page: ScrollViewProxy) -> some View {
        let episodes = groups.indices.contains(selectedGroup) ? groups[selectedGroup].episodes : []
        return VStack(alignment: .leading, spacing: 16) {
            Text("分集").font(.system(size: 38, weight: .bold)).accessibilityAddTraits(.isHeader)
            let hasSeasons = detail.hasExplicitSeasons && detail.seasons.count > 1
            let hasRanges = groups.count > 1
            if hasSeasons || hasRanges {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        if hasSeasons {
                            ForEach(detail.seasons) { season in
                                picker(season.title, selected: model.selectedSeasonID == season.id) {
                                    model.selectSeason(id: season.id)
                                    groups = TVVodEpisodeRange.make(from: model.seasonEpisodes)
                                    selectGroup(0)
                                }
                            }
                        }
                        if hasSeasons && hasRanges {
                            Rectangle().fill(.white.opacity(0.18)).frame(width: 1, height: 18)
                        }
                        if hasRanges {
                            ForEach(groups.indices, id: \.self) { index in
                                picker(groups[index].title, selected: selectedGroup == index) {
                                    selectGroup(index)
                                }
                            }
                        }
                    }
                }
                .scrollClipDisabled()
            }
            if episodes.isEmpty {
                AppEmptyStateView(icon: .film, tone: .neutral, surface: .overlay, title: "暂无可播放剧集")
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 32) {
                        ForEach(episodes) { episode in
                            let item = Item.episode(episode.id)
                            Button { open(episode, from: item) } label: {
                                EpisodeCard(episode: episode, progress: progress?.episodes[episode.id],
                                            lastWatched: progress?.lastEpisodeID == episode.id,
                                            pluginId: detail.pluginID)
                            }
                            .buttonStyle(TVEpisodeStillButtonStyle())
                            .focusEffectDisabled()
                            .focused($focus, equals: item)
                            .id(episode.id)
                            .task(id: requestedEpisodeID) {
                                // A distant card in the lazy shelf can take another layout pass
                                // to mount after scrolling. Only the actual destination may claim focus.
                                guard isActive, requestedEpisodeID == episode.id else { return }
                                await Task.yield()
                                guard !Task.isCancelled, requestedEpisodeID == episode.id else { return }
                                focus = item
                                requestedEpisodeID = nil
                            }
                            #if !canImport(KSPlayer)
                            .disabled(true)
                            #endif
                        }
                    }
                    .padding(.vertical, 10)
                }
                .scrollClipDisabled()
                .onChange(of: requestedEpisodeID) { _, id in
                    guard isActive, let id, episodes.contains(where: { $0.id == id }) else { return }
                    withAnimation(TVMotion.detailCrossfade(reduceMotion: reduceMotion)) {
                        page.scrollTo(SectionID.episodes)
                        proxy.scrollTo(id)
                    }
                }
            }
        }
    }

    private struct EpisodeCard: View {
        let episode: VodEpisode
        let progress: VodEpisodeProgress?
        let lastWatched: Bool
        var pluginId: String? = nil
        @Environment(\.isFocused) private var focused

        var body: some View {
            MediaCardLabel(title: episode.title, episodeNumber: episode.number, synopsis: episode.synopsis,
                           duration: (progress?.duration ?? episode.durationHint).map(tvPlayerTimeLabel),
                           completed: progress?.completed == true, lastWatched: lastWatched,
                           progress: progress?.fractionWatched, focused: focused) {
                TVVodArtwork(path: episode.stillURL, pluginId: pluginId)
            }
            .frame(width: 360)
        }
    }

    private func picker(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title).font(.system(size: 23, weight: .medium))
        }
        .buttonStyle(TVVodPillStyle(selected: selected))
        .focusEffectDisabled()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func selectGroup(_ index: Int) {
        selectedGroup = index
        returnFocus = nil
        requestedEpisodeID = groups.indices.contains(index) ? groups[index].episodes.first?.id : nil
    }

    private func open(_ episode: VodEpisode, from item: Item) {
        guard isActive, isPrepared else { return }
        returnFocus = item
        returnSeasonID = model.selectedSeasonID
        requestedEpisodeID = nil
        onPlay(episode, currentSourceOptions?.sourceID(for: episode.id))
    }

    private func discoverSources(for query: VodEpisodeSourceOptions.Query?) async {
        guard !Task.isCancelled, let query, query == sourceQuery, currentSourceOptions == nil,
              let episode = model.preferredEpisode else { return }
        let offered = (try? await model.sources(for: episode)) ?? []
        guard !Task.isCancelled, query == sourceQuery else { return }
        sourceOptions = VodEpisodeSourceOptions(query: query, sources: offered, previous: sourceOptions)
    }
}

struct TVVodEpisodeRange {
    let title: String
    let episodes: ArraySlice<VodEpisode>

    static func make(from episodes: [VodEpisode]) -> [Self] {
        stride(from: 0, to: episodes.count, by: 20).map { start in
            let end = min(start + 20, episodes.count)
            return Self(title: "\(start + 1)–\(end)", episodes: episodes[start..<end])
        }
    }
}

struct TVVodArtwork: View {
    let path: String?
    var contentMode: SwiftUI.ContentMode = .fill
    var pluginId: String? = nil
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geometry in
            Group {
                if let path, let url = URL(string: path), !path.isEmpty,
                   geometry.size.width > 0, geometry.size.height > 0 {
                    let size = CGSize(width: ceil(geometry.size.width * 1.25),
                                      height: ceil(geometry.size.height * 1.25))
                    if url.isFileURL {
                        let pixels = (max(size.width, size.height) * displayScale).rounded(.up)
                        LocalThumbnail(url: url, maxPixelSize: Int(exactly: pixels) ?? 0, contentMode: contentMode)
                    } else {
                        KFImage.tvListThumbnail(url: url, size: size, displayScale: displayScale, pluginId: pluginId)
                            .placeholder { placeholder }.resizable().aspectRatio(contentMode: contentMode)
                    }
                } else {
                    placeholder
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        MediaArtworkPlaceholder()
    }

    private struct LocalThumbnail: View {
        let url: URL
        let maxPixelSize: Int
        let contentMode: SwiftUI.ContentMode
        @State private var loaded: (url: URL, image: CGImage)?

        var body: some View {
            Group {
                if let loaded, loaded.url == url {
                    Image(decorative: loaded.image, scale: 1).resizable().aspectRatio(contentMode: contentMode)
                } else {
                    MediaArtworkPlaceholder()
                }
            }
            .task(id: Request(url: url, pixels: maxPixelSize)) {
                let image = await LocalArtworkImageLoader.shared.thumbnail(for: url, maxPixelSize: maxPixelSize)
                guard !Task.isCancelled else { return }
                loaded = image.map { (url, $0) }
            }
        }

        private struct Request: Equatable {
            let url: URL
            let pixels: Int
        }
    }
}

struct TVVodEpisodeLabel: View {
    let episode: VodEpisode
    let progress: VodEpisodeProgress?
    let marker: String?
    let showsProgressTime: Bool
    var pluginId: String? = nil

    private var metadata: String {
        var parts: [String] = []
        if let duration = progress?.duration ?? episode.durationHint, duration > 0 { parts.append(tvPlayerTimeLabel(duration)) }
        if progress?.completed == true { parts.append("已看完") }
        else if showsProgressTime, let progress, progress.position > 0, progress.duration > 0 {
            parts.append("已观看 \(tvPlayerTimeLabel(progress.position))")
        }
        if let marker { parts.append(marker) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 16) {
            TVVodArtwork(path: episode.stillURL, pluginId: pluginId)
                .frame(width: 144, height: 81)
                .overlay(alignment: .bottomLeading) {
                    if let progress, !progress.completed, progress.duration > 0, progress.position > 0 {
                        Rectangle().fill(.white)
                            .frame(width: 144 * min(progress.position / progress.duration, 1), height: 4)
                    }
                }
                .clipShape(.rect(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 5) {
                Text(episode.tvVodTitle).font(.system(size: 28, weight: .semibold)).lineLimit(1)
                if let synopsis = episode.synopsis, !synopsis.isEmpty {
                    Text(verbatim: synopsis).font(.system(size: 23)).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(verbatim: metadata).monospacedDigit()
                    .font(TVTypography.cardMeta)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

struct TVVodPillStyle: ButtonStyle {
    var selected = false
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    func makeBody(configuration: Configuration) -> some View {
        let fill = selected ? Color.accentColor.opacity(0.22) : Color.white.opacity(0.08)
        let border = selected ? Color.accentColor : Color.white.opacity(0.24)
        configuration.label
            .foregroundStyle(TVPlayerPanelAppearance.foreground(isFocused: focused))
            .padding(.horizontal, 20).padding(.vertical, 9)
            .frame(minHeight: TVLayout.minControlSize)
            .background(focused ? .white : fill, in: Capsule())
            .overlay { Capsule().strokeBorder(focused ? .clear : border, lineWidth: 1 / displayScale) }
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(focused && !reduceMotion ? 1.06 : 1)
            .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 8, y: 3)
            .animation(TVMotion.focusLift(reduceMotion: reduceMotion), value: focused)
    }
}

private struct TVEpisodeStillButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1) : 0.35)
    }
}

extension VodEpisode {
    var tvVodTitle: String { displayTitle }
}
