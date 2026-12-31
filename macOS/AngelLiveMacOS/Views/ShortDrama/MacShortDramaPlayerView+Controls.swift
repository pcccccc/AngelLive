#if canImport(KSPlayer)
import SwiftUI
import Observation
import AngelLiveCore
import AngelLiveDependencies
import KSPlayer
import KSPlayerUI
import AppKit
import SharedAssets
internal import AVFoundation

extension MacShortDramaPlayerView {
    var title: String { room.roomTitle.isEmpty ? room.userName.orDash : room.roomTitle }
    private var episodeText: String { model.selectedEpisode?.title.orDash ?? "分集播放" }
    private var episodeSubtitle: LocalizedStringResource? {
        guard let episode = model.selectedEpisode else { return nil }
        let number = episode.number
        let separator = " · "
        var titleComponents = episode.quality.title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: separator)[...]
        if titleComponents.first == "选集" {
            titleComponents = titleComponents.dropFirst()
        }
        if titleComponents.first == "第\(number)集" || titleComponents.first == "第 \(number) 集" {
            titleComponents = titleComponents.dropFirst()
        }
        let name = titleComponents.joined(separator: separator).trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "第 \(number) 集" }
        return "第 \(number) 集 · \(name)"
    }

    var airPlayPlayer: AVPlayer? {
        guard let quality = model.playback?.quality, RoomPlaybackResolver.isHLSQuality(quality),
              let source = playerLayer?.player as? KSAVPlayer, source.player.allowsExternalPlayback else {
            return nil
        }
        return source.player
    }

    var commandActions: MacPlayerCommandActions {
        let canControlPlayback = !showsEpisodes && !showVideoInfo && !showAirPlay && !isSeeking
        let canSeek = timelineStatus == .seekable
        let seek: ((Double) -> Void)? = canSeek ? { offset in seekBy(offset) } : nil
        return MacPlayerCommandActions(
            isPlaying: isPlaying, isMuted: volume == 0, isFullscreen: isFullscreen,
            togglePlayback: togglePlayback, toggleMute: toggleMute, toggleFullscreen: toggleFullscreen,
            changeVolume: { volume = min(1, max(0, volume + $0)); revealControls() },
            seek: seek, escape: handleEscape, canControlPlayback: canControlPlayback
        )
    }

    func topControls(width: CGFloat) -> some View {
        HStack(alignment: .center, spacing: MacPlayerChrome.topControlSpacing) {
            MacPlayerCloseButton(action: closePlayer)
            MacPlayerTitle(
                title: title,
                subtitle: episodeSubtitle,
                maximumWidth: width * MacPlayerChrome.titleWidthFraction
            )
            Spacer(minLength: 0)
            MacPlayerGlassGroup {
                if let playerLayer { MacPlayerSubtitlesMenu(layer: playerLayer) }
                if width >= 480 {
                    OnDemandFavoriteButton(room: room, favorites: favorites) { title, symbol in
                        macPlayerIcon(symbol).help(title)
                    }
                }
                settingsMenu(includesFavorite: width < 480)
                Button {
                    guard let playerWindow else { return }
                    isPinned.toggle()
                    playerWindow.level = isPinned ? .floating : .normal
                } label: { macPlayerIcon(isPinned ? "pin.fill" : "pin") }
                    .accessibilityLabel(isPinned ? "取消置顶" : "置顶")
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
        .foregroundStyle(.white)
        .frame(height: MacPlayerChrome.controlSize)
    }

    private func settingsMenu(includesFavorite: Bool) -> some View {
        Menu {
            Section("常用") {
                if includesFavorite {
                    OnDemandFavoriteButton(room: room, favorites: favorites) { title, symbol in
                        Label(title, systemImage: symbol)
                    }
                }
                MacPlayerSleepTimerMenu(deadline: $closeDeadline)
            }
            if airPlayPlayer != nil {
                Section("投屏") {
                    Button { showAirPlay = true } label: { Label("投屏", systemImage: "airplay.video") }
                }
            }
            Section("更多") {
                Menu {
                    Toggle("自动连播", isOn: Binding(get: { model.autoplay }, set: { model.autoplay = $0 }))
                } label: {
                    Label("播放设置", systemImage: "slider.horizontal.3")
                }
                Button("视频信息") { showVideoInfo = true }.disabled(playerLayer == nil)
            }
        } label: { macPlayerIcon("gearshape") }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .accessibilityLabel("播放设置")
        .help("播放设置")
    }

    @ViewBuilder var statusContent: some View {
        if let error = model.errorMessage {
            let failure = AppEmptyStateView(icon: .triangleAlert, tone: .warning, surface: .darkMedia,
                                               title: String(localized: "播放失败"), message: error) {
                Button("重试", action: retry).buttonStyle(.borderedProminent)
            }
            ViewThatFits(in: .vertical) {
                failure.fixedSize(horizontal: false, vertical: true)
                failure
            }
            .frame(maxWidth: 480)
            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 16))
            .padding(.vertical, MacPlayerChrome.inset + MacPlayerChrome.controlSize)
        } else if model.isLoading || (model.playback != nil && !isReady && !model.hasFinished) {
            VStack(spacing: 12) {
                ProgressView().arcLoadingStyle(size: 34, lineWidth: 1.5).tint(.white)
                Text("正在加载\(episodeText)…").font(.body)
            }
            .foregroundStyle(.white)
        } else if model.episodes.isEmpty {
            AppEmptyStateView(icon: .film, tone: .neutral, surface: .overlay,
                                 title: "暂无可播放剧集", message: "可返回选择其他剧目。")
                .environment(\.colorScheme, .dark)
                .allowsHitTesting(false)
        } else if !isPlaying {
            MacPlayerCenterPlayButton(title: model.hasFinished ? "重播本集" : "继续播放", action: togglePlayback)
        }
    }

    func toggleFullscreen() {
        playerWindow?.toggleFullScreen(nil)
        revealControls()
    }

    func handleEscape() {
        if showAirPlay { showAirPlay = false }
        else if showVideoInfo { showVideoInfo = false }
        else if showsEpisodes { closeEpisodes() }
        else if isScrubbing { finishSeek(commit: false) }
        else if onExitFullscreen?() == true { return }
        else if isFullscreen { toggleFullscreen() }
        else { closePlayer() }
    }

    func toggleMute() {
        if volume > 0 {
            preMuteVolume = volume
            volume = 0
        } else {
            volume = preMuteVolume
        }
        revealControls()
    }

    func closePlayer() {
        // Release only after the owning destination or window actually leaves the screen.
        if let onClose { onClose() } else { dismiss() }
    }
}

struct MacShortDramaInteractionArea: NSViewRepresentable {
    let onActivity: () -> Void
    let onClick: () -> Void

    func makeNSView(context: Context) -> MacShortDramaInteractionNSView {
        MacShortDramaInteractionNSView()
    }

    func updateNSView(_ view: MacShortDramaInteractionNSView, context: Context) {
        view.onActivity = onActivity
        view.onClick = onClick
    }
}

final class MacShortDramaInteractionNSView: NSView {
    var onActivity: (() -> Void)?
    var onClick: (() -> Void)?
    private var mouseDownLocation: NSPoint?
    private var pointerDragged = false
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        mouseDownLocation = event.locationInWindow
        pointerDragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin = mouseDownLocation, !pointerDragged else { return }
        let point = event.locationInWindow
        guard hypot(point.x - origin.x, point.y - origin.y) >= 3 else { return }
        pointerDragged = true
        onActivity?()
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownLocation = nil; pointerDragged = false }
        guard mouseDownLocation != nil, !pointerDragged else { return }
        onClick?()
    }
}
#endif
