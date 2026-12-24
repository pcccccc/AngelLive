#if canImport(KSPlayer)
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
import SwiftUI

enum TVEpisodePanelPage: Hashable { case main, seasons, ranges, sleepTimer }

enum TVEpisodePanelItem: Hashable {
    case close, seasonPicker, rangePicker, season(String), range(Int), group(String), episode(String)
    case subtitle(String?), audio(Int32), delayDown, delayReset, delayUp, font(OnDemandSubtitleFontSizeTier)
    case rate(Float), autoplay, picture(TVPlayerAspectMode), source(String), sleepTimer, minutes(Int)
}

/// Short drama and VOD keep their own catalog and playback policy. They share the
/// drawer hierarchy, focus targets and presentation of transport settings.
@MainActor
protocol TVEpisodePanelRows {
    var panelFocus: FocusState<TVEpisodePanelItem?>.Binding { get }
    var reduceMotion: Bool { get }
}

extension TVEpisodePanelRows {
    typealias Item = TVEpisodePanelItem

    func panelContent<Rows: View>(
        title: String, subtitle: String?, page: TVEpisodePanelPage, target: Item,
        onBack: @escaping () -> Void, @ViewBuilder filters: () -> some View, @ViewBuilder rows: @escaping () -> Rows
    ) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            TVPlayerPanelHeader(title: Text(title), subtitle: subtitle.map { Text(verbatim: $0) }) {
                TVPlayerPanelCloseButton(isFocused: panelFocus.wrappedValue == .close, isBack: page != .main,
                                         action: onBack)
                    .focused(panelFocus, equals: .close)
            }
            VStack(spacing: 16) {
                if page == .main { filters() }
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 4, content: rows)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .tvInnerGroupSurface(cornerRadius: 16)
                    }
                    .task(id: target) {
                        proxy.scrollTo(target, anchor: .center)
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        panelFocus.wrappedValue = target
                    }
                }
            }
            .id(page)
            .transition(.asymmetric(
                insertion: .tvSubpagePushTransition(isForward: page != .main, reduceMotion: reduceMotion),
                removal: .tvSubpagePushTransition(isForward: page == .main, reduceMotion: reduceMotion)
            ))
            Spacer(minLength: 0)
        }
        .animation(TVMotion.panelSubpage(reduceMotion: reduceMotion), value: page)
        .tvPlayerPanelSurface()
    }

    func rateChoices(_ rates: [Float], rate: Binding<Float>) -> some View {
        ForEach(rates, id: \.self) { value in
            option(tvPlayerRateLabel(value), item: .rate(value), selected: rate.wrappedValue == value) {
                rate.wrappedValue = value
            }
        }
    }

    @ViewBuilder
    func playbackChoices(
        autoplay: Binding<Bool>?, pictureMode: Binding<TVPlayerAspectMode>,
        sleepTimer: Binding<TVPlaybackSleepTimer?>, page: Binding<TVEpisodePanelPage>
    ) -> some View {
        if page.wrappedValue == .sleepTimer {
            ForEach(TVPlaybackSleepTimer.options, id: \.self) { minutes in
                option(minutes == 0 ? "关闭" : "\(minutes) 分钟", item: .minutes(minutes),
                       selected: (sleepTimer.wrappedValue?.minutes ?? 0) == minutes) {
                    sleepTimer.wrappedValue = TVPlaybackSleepTimer.scheduled(minutes: minutes)
                    page.wrappedValue = .main
                }
            }
        } else {
            if let autoplay {
                Toggle("自动连播", isOn: autoplay)
                    .toggleStyle(TVEpisodeAutoplayStyle(panelFocus: panelFocus, reduceMotion: reduceMotion))
            }
            row(.sleepTimer, action: { page.wrappedValue = .sleepTimer }) {
                HStack(spacing: 14) {
                    Text("定时关闭")
                    Spacer(minLength: 8)
                    if let timer = sleepTimer.wrappedValue {
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Text(timer.remainingTime).font(TVTypography.cardMeta).monospacedDigit()
                        }
                    }
                    Image(systemName: "chevron.forward").font(TVTypography.badge).accessibilityHidden(true)
                }
            }
            TVPlayerAudioRouteRow()
            heading("画面比例")
            ForEach(TVPlayerAspectMode.allCases, id: \.self) { mode in
                option(mode.rawValue, item: .picture(mode), selected: pictureMode.wrappedValue == mode) {
                    pictureMode.wrappedValue = mode
                }
            }
        }
    }

    func heading(_ title: String) -> some View {
        Text(title).font(TVTypography.badge)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 20).padding(.top, 16)
            .accessibilityAddTraits(.isHeader)
    }

    func option(_ title: String, item: Item, selected: Bool = false, opensPage: Bool = false,
                lockTitle: String? = nil, action: @escaping () -> Void) -> some View {
        row(item, selected: selected, action: action) {
            HStack(spacing: 14) {
                Text(verbatim: title).monospacedDigit().lineLimit(2)
                Spacer(minLength: 0)
                if let lockTitle { TVPlayerLockBadge(title: lockTitle) }
                if opensPage {
                    Image(systemName: "chevron.forward").font(TVTypography.badge).accessibilityHidden(true)
                }
            }
        }
    }

    func row<Label: View>(_ item: Item, selected: Bool = false, action: @escaping () -> Void,
                          @ViewBuilder label: () -> Label) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                label()
                if selected {
                    Image(systemName: "checkmark")
                        .font(TVTypography.badge)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(TVEpisodeRowStyle(selected: selected))
        .focused(panelFocus, equals: item)
        .focusEffectDisabled()
        .id(item)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct TVEpisodeRowStyle: ButtonStyle {
    let selected: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 28, weight: focused || selected ? .semibold : .regular))
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, minHeight: TVLayout.defaultControlHeight, alignment: .leading)
            .contentShape(Rectangle())
            .tvPanelRowHighlight(focused, isSelected: selected)
            .scaleEffect(!reduceMotion && focused ? 1.02 : 1)
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.35)
            .animation(TVMotion.focusLift(reduceMotion: reduceMotion), value: focused)
    }
}

private struct TVEpisodeAutoplayStyle: ToggleStyle, TVEpisodePanelRows {
    let panelFocus: FocusState<Item?>.Binding
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        row(.autoplay, action: { configuration.isOn.toggle() }) {
            HStack {
                configuration.label
                Spacer(minLength: 8)
                Text(configuration.isOn ? "已开启" : "已关闭").font(TVTypography.cardMeta)
            }
        }
        .accessibilityAddTraits(.isToggle)
    }
}

struct TVVodSelectionPanel: View, TVEpisodePanelRows {
    enum Kind: Equatable {
        case episodes, tracks, rate, settings

        var title: String {
            switch self {
            case .episodes: "选集"
            case .tracks: "字幕与音轨"
            case .rate: "倍速"
            case .settings: "播放设置"
            }
        }
    }

    let kind: Kind
    let model: VodPlaybackModel
    let controller: KSOnDemandPlayerController
    let settings: GeneralSettingModel
    @Binding var page: TVEpisodePanelPage
    @Binding var rate: Float
    @Binding var pictureMode: TVPlayerAspectMode
    @Binding var sleepTimer: TVPlaybackSleepTimer?
    let onSelect: (String) -> Void
    let onSource: (String) -> Void
    let onClose: () -> Void

    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @FocusState private var focus: Item?
    var panelFocus: FocusState<Item?>.Binding { $focus }
    @State private var seasonID: String?
    @State private var groups: [TVVodEpisodeRange] = []
    @State private var groupIndex = 0
    @State private var requestedFocus: Item = .close
    @State private var didSelectFilter = false

    private static let rates: [Float] = [0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3]
    private var seasons: [VodSeason] { model.detail?.seasons ?? [] }
    private var group: TVVodEpisodeRange? { groups.indices.contains(groupIndex) ? groups[groupIndex] : nil }
    private var hasSeasonPicker: Bool { model.detail?.hasExplicitSeasons == true && seasons.count > 1 }

    var body: some View {
        panelContent(title: title, subtitle: subtitle, page: page, target: requestedFocus, onBack: onClose) {
            if kind == .episodes { episodeFilters }
        } rows: {
            switch kind {
            case .episodes: episodeChoices
            case .tracks: trackChoices
            case .rate: rateChoices(Self.rates, rate: $rate)
            case .settings: settingChoices
            }
        }
        .onAppear(perform: prepare)
        .onChange(of: page) { previous, current in
            switch current {
            case .seasons: requestedFocus = seasonID.map(Item.season) ?? .close
            case .ranges: requestedFocus = .range(groupIndex)
            case .sleepTimer: requestedFocus = .minutes(sleepTimer?.minutes ?? 0)
            case .main:
                if previous == .sleepTimer {
                    requestedFocus = .sleepTimer
                } else if didSelectFilter, let first = group?.episodes.first {
                    requestedFocus = .episode(first.id)
                } else {
                    requestedFocus = previous == .seasons ? .seasonPicker : .rangePicker
                }
                didSelectFilter = false
            }
        }
    }

    private var title: String {
        switch page {
        case .main: kind.title
        case .seasons: "选择季"
        case .ranges: "选择剧集区间"
        case .sleepTimer: "定时关闭"
        }
    }

    private var subtitle: String? {
        switch kind {
        case .episodes: model.selectedEpisode?.tvVodTitle
        case .tracks, .settings: nil
        case .rate: "当前：\(tvPlayerRateLabel(rate))"
        }
    }

    @ViewBuilder
    private var episodeFilters: some View {
        if hasSeasonPicker || groups.count > 1 {
            VStack(spacing: 4) {
                if hasSeasonPicker, let season = seasons.first(where: { $0.id == seasonID }) {
                    option(season.title, item: .seasonPicker, opensPage: true) { page = .seasons }
                        .accessibilityLabel("选择季")
                        .accessibilityValue(season.title)
                }
                if groups.count > 1, let group {
                    option("区间：\(group.title)", item: .rangePicker, opensPage: true) { page = .ranges }
                }
            }
            .padding(10)
            .tvInnerGroupSurface(cornerRadius: 16)
        }
    }

    @ViewBuilder
    private var episodeChoices: some View {
        switch page {
        case .seasons:
            ForEach(seasons) { season in
                option(season.title, item: .season(season.id), selected: seasonID == season.id) {
                    selectSeason(season.id)
                    groupIndex = 0
                    didSelectFilter = true
                    page = .main
                }
            }
        case .ranges:
            ForEach(groups.indices, id: \.self) { index in
                option(groups[index].title, item: .range(index), selected: groupIndex == index) {
                    groupIndex = index
                    didSelectFilter = true
                    page = .main
                }
            }
        case .sleepTimer: EmptyView()
        case .main:
            if let group {
                ForEach(group.episodes) { episode in
                    let selected = model.selectedEpisodeID == episode.id
                    row(.episode(episode.id), selected: selected) { onSelect(episode.id) } label: {
                        TVVodEpisodeLabel(episode: episode, progress: model.progressSnapshot?.episodes[episode.id],
                                          marker: selected ? "正在播放" : nil, showsProgressTime: true,
                                          pluginId: model.detail?.pluginID)
                    }
                }
            } else {
                AppEmptyStateView(icon: .film, tone: .neutral, surface: .overlay, title: "暂无可播放剧集")
            }
        }
    }

    private var trackChoices: some View {
        Group {
            heading("字幕")
            option("关闭字幕", item: .subtitle(nil), selected: controller.selectedSubtitleID == nil) {
                controller.selectSubtitle(id: nil)
            }
            subtitleGroup("内嵌字幕", tracks: controller.subtitleTracks.filter { !$0.isExternal })
            subtitleGroup("外挂字幕", tracks: controller.subtitleTracks.filter(\.isExternal))
            if controller.subtitleTracks.contains(where: { $0.format == .ass }) {
                Text("ASS 字幕的部分定位和样式可能因播放内核而异。")
                    .font(TVTypography.cardMeta).foregroundStyle(.secondary)
                    .padding(.horizontal, 20).padding(.vertical, 8)
            }
            if !controller.subtitleTracks.isEmpty {
                heading("字幕时间偏移")
                option("−0.5 秒", item: .delayDown) { controller.adjustSubtitleDelay(by: -0.5) }
                    .disabled(controller.subtitleDelay <= -10)
                option(String(format: "重置（当前 %+.1f 秒）", controller.subtitleDelay), item: .delayReset) {
                    controller.resetSubtitleDelay()
                }
                option("+0.5 秒", item: .delayUp) { controller.adjustSubtitleDelay(by: 0.5) }
                    .disabled(controller.subtitleDelay >= 10)
                heading("字幕字号")
                ForEach(OnDemandSubtitleFontSizeTier.allCases, id: \.self) { tier in
                    option(fontTitle(tier), item: .font(tier), selected: controller.subtitleFontSizeTier == tier) {
                        controller.setSubtitleFontSizeTier(tier)
                    }
                }
            }
            if !controller.audioTracks.isEmpty {
                heading("音轨")
                ForEach(controller.audioTracks) { track in
                    option(track.name, item: .audio(track.id), selected: controller.selectedAudioTrackID == track.id) {
                        controller.selectAudioTrack(id: track.id)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func subtitleGroup(_ title: String, tracks: [OnDemandSubtitleTrack]) -> some View {
        if !tracks.isEmpty {
            heading(title)
            ForEach(tracks) { track in
                option(subtitleTitle(track), item: .subtitle(track.id), selected: controller.selectedSubtitleID == track.id) {
                    controller.selectSubtitle(id: track.id)
                }
            }
        }
    }

    private func subtitleTitle(_ track: OnDemandSubtitleTrack) -> String {
        guard let format = track.format?.rawValue.uppercased(),
              !track.name.localizedCaseInsensitiveContains(format) else { return track.name }
        return "\(track.name) · \(format)"
    }

    private var settingChoices: some View {
        @Bindable var settings = settings
        return Group {
            playbackChoices(autoplay: model.detail?.kind == .series ? $settings.vodAutoplayEnabled : nil,
                            pictureMode: $pictureMode, sleepTimer: $sleepTimer, page: $page)
            if page == .main, let playback = model.playback, playback.sources.count > 1 {
                heading("播放线路")
                ForEach(playback.sources) { source in
                    option(source.title, item: .source(source.id), selected: source.id == playback.sourceID) {
                        if source.id != playback.sourceID { onSource(source.id) }
                    }
                }
            }
        }
    }

    private func selectSeason(_ id: String?) {
        seasonID = id
        let episodes = model.detail?.episodes ?? []
        groups = TVVodEpisodeRange.make(from: id.map { season in episodes.filter { $0.seasonID == season } } ?? episodes)
    }

    private func prepare() {
        switch kind {
        case .episodes:
            selectSeason(model.selectedEpisode?.seasonID ?? seasons.first?.id)
            groupIndex = groups.firstIndex { group in
                group.episodes.contains { $0.id == model.selectedEpisodeID }
            } ?? 0
            requestedFocus = group?.episodes.first(where: { $0.id == model.selectedEpisodeID })
                .map { .episode($0.id) } ?? group?.episodes.first.map { .episode($0.id) } ?? .close
        case .tracks: requestedFocus = .subtitle(controller.selectedSubtitleID)
        case .rate: requestedFocus = .rate(rate)
        case .settings: requestedFocus = model.detail?.kind == .series ? .autoplay : .sleepTimer
        }
    }

    private func fontTitle(_ tier: OnDemandSubtitleFontSizeTier) -> String {
        switch tier {
        case .small: "小"
        case .standard: "标准"
        case .large: "大"
        }
    }
}

#endif
