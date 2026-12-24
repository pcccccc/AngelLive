#if canImport(KSPlayer)
import AngelLiveCore
import AngelLiveDependencies
import Kingfisher
import KSPlayer
import KSPlayerUI
import SharedAssets
import SwiftUI
import UIKit

extension ShortDramaPlayerView {
    func playbackSurface(in viewport: CGSize) -> some View {
        let fittedSize = fittedVideoSize(in: viewport)

        return ZStack(alignment: playbackSurfaceAlignment) {
            coverBackground

            if let playback = model.playback {
                ShortDramaPlayerSurface(
                    playback: playback,
                    playbackRate: playbackRate,
                    desiredPlayback: playerController.wantsPlayback,
                    model: model,
                    controller: playerController,
                    playbackSession: playbackSession,
                    onReady: handlePlaybackReady,
                    onPlayingChanged: handlePlayingChanged,
                    onVideoSize: { playbackID, size in
                        guard model.playback?.id == playbackID,
                              playerController.playbackID == playbackID else { return }
                        if videoNaturalSize != size {
                            videoNaturalSize = size
                        }
                    }
                )
                .id(playback.id)
                .frame(width: fittedSize.width, height: fittedSize.height)
                .opacity(readyPlaybackID == playback.id ? 1 : 0)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: model.playback?.id)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: readyPlaybackID)
        .overlay {
            ZStack {
                if isPreparingPlayback {
                    preparingOverlay
                        .transition(reduceMotion ? .identity : .asymmetric(insertion: .identity, removal: .opacity))
                } else if model.errorMessage != nil || model.playback == nil {
                    loadState
                        .transition(.identity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isPreparingPlayback)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: playbackSurfaceAlignment)
        .background(Color.black)
    }

    func fittedVideoSize(in viewport: CGSize) -> CGSize {
        guard let videoNaturalSize,
              videoNaturalSize.width.isFinite, videoNaturalSize.height.isFinite,
              videoNaturalSize.width > 1, videoNaturalSize.height > 1 else {
            return viewport
        }

        let aspectRatio = videoNaturalSize.width / videoNaturalSize.height
        guard aspectRatio.isFinite, aspectRatio > 0 else { return viewport }
        let width = min(viewport.width, viewport.height * aspectRatio)
        return CGSize(width: width, height: width / aspectRatio)
    }

    private var playbackSurfaceAlignment: Alignment {
        guard let videoNaturalSize,
              videoNaturalSize.width.isFinite, videoNaturalSize.height.isFinite,
              videoNaturalSize.width > 1, videoNaturalSize.height > 1,
              videoNaturalSize.width > videoNaturalSize.height else {
            return .bottom
        }
        return .center
    }

    private var isPreparingPlayback: Bool {
        guard model.errorMessage == nil else { return false }
        if model.isLoading { return true }
        guard let playbackID = model.playback?.id else { return false }
        return readyPlaybackID != playbackID
    }

    var isCurrentPlaybackReady: Bool {
        guard model.errorMessage == nil, let playbackID = model.playback?.id else { return false }
        return readyPlaybackID == playbackID
    }

    private var preparingEpisodeMessage: String {
        if let episode = model.selectedEpisode {
            return "正在准备第 \(episode.number) 集"
        }
        return "正在加载剧集"
    }

    private var coverBackground: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                if let url = URL(string: room.roomCover), !room.roomCover.isEmpty {
                    // The dimmed background uses one pixel budget throughout rotation and window resizing.
                    let maxEdge = 1536 / displayScale
                    KFImage.downsampled(
                        url,
                        size: CGSize(width: maxEdge, height: maxEdge),
                        displayScale: displayScale,
                        liveType: room.liveType
                    )
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                }
            }
            .overlay(Color.black.opacity(isPreparingPlayback ? 0.58 : 1))
        }
        .accessibilityHidden(true)
    }

    private var preparingOverlay: some View {
        VStack(spacing: 14) {
            ProgressView().tint(.white).arcLoadingStyle(size: 42, lineWidth: 1.8)
            Text(preparingEpisodeMessage)
                .font(.callout)
                .foregroundStyle(.white.opacity(0.9))
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .background(.black.opacity(0.48), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(preparingEpisodeMessage)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var loadState: some View {
        if model.isLoading {
            VStack(spacing: 14) {
                ProgressView().tint(.white).arcLoadingStyle(size: 42, lineWidth: 1.8)
                Text(model.selectedEpisode.map { "正在准备第 \($0.number) 集" } ?? "正在加载剧集")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.82))
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("正在加载短剧")
        } else if let error = model.errorMessage {
            stateMessage(
                icon: .triangleAlert,
                title: "暂时无法播放",
                message: error,
                buttonTitle: "重试",
                action: retry
            )
        } else {
            stateMessage(
                icon: .film,
                title: "暂无可播放剧集",
                message: "请稍后重试，或返回剧目列表。",
                buttonTitle: "重新加载",
                action: { Task { await model.load() } }
            )
        }
    }

    private func stateMessage(
        icon: KubaiLineName,
        title: String,
        message: String,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 14) {
            KubaiLineIcon(icon, progress: 0, size: 32, strokeWidth: 2.0, color: .white.opacity(0.72))
                .accessibilityHidden(true)
            Text(title).font(.headline).foregroundStyle(.white)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.68))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(buttonTitle, action: action)
                .font(.body.weight(.semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 20)
                .frame(minHeight: 44)
                .background(.white, in: Capsule())
                .buttonStyle(.plain)
                .padding(.top, 4)
        }
        .padding(28)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }
}

private struct ShortDramaPlayerSurface: View {
    let playback: ShortDramaPlayback
    let playbackRate: Float
    let desiredPlayback: Bool
    let model: ShortDramaPlaybackModel
    let controller: KSShortDramaPlayerController
    let playbackSession: KSPlayerPlaybackSession
    let onReady: (UUID) -> Void
    let onPlayingChanged: (UUID, Bool) -> Void
    let onVideoSize: (UUID, CGSize) -> Void

    @StateObject private var coordinator = KSVideoPlayer.Coordinator()
    @State private var title = ""
    @StateObject private var options: OnDemandPlayerOptions
    @State private var didReportReady = false

    init(
        playback: ShortDramaPlayback,
        playbackRate: Float,
        desiredPlayback: Bool,
        model: ShortDramaPlaybackModel,
        controller: KSShortDramaPlayerController,
        playbackSession: KSPlayerPlaybackSession,
        onReady: @escaping (UUID) -> Void,
        onPlayingChanged: @escaping (UUID, Bool) -> Void,
        onVideoSize: @escaping (UUID, CGSize) -> Void
    ) {
        self.playback = playback
        self.playbackRate = playbackRate
        self.desiredPlayback = desiredPlayback
        self.model = model
        self.controller = controller
        self.playbackSession = playbackSession
        self.onReady = onReady
        self.onPlayingChanged = onPlayingChanged
        self.onVideoSize = onVideoSize

        _options = StateObject(wrappedValue: OnDemandPlayerOptions(
            quality: playback.quality, autoPlay: desiredPlayback && playback.resumePosition == nil,
            rate: playbackRate, requiresAccurateSeek: false
        ))
    }

    var body: some View {
        KSCorePlayerView(
            config: coordinator,
            url: playback.url,
            options: options.value,
            title: $title,
            subtitleDataSource: nil,
            onPlaybackStateChanged: handlePlayerState,
            onPlaybackFinished: handlePlaybackFinished
        )
        .background(Color.black)
        .onAppear {
            guard model.playback?.id == playback.id else { return }
            coordinator.playbackRate = playbackRate
            controller.attach(
                coordinator, playbackID: playback.id, url: playback.url,
                resumePosition: playback.resumePosition, desiredPlayback: desiredPlayback
            )
            if let layer = coordinator.playerLayer { handlePlayerState(layer, layer.state) }
        }
        .onChange(of: playbackRate) { _, newValue in
            coordinator.playbackRate = newValue
        }
        .onDisappear {
            controller.release(coordinator, playbackID: playback.id)
        }
    }

    private func handlePlayerState(_ layer: KSPlayerLayer, _ state: KSPlayerState) {
        guard model.playback?.id == playback.id,
              controller.playbackID == playback.id,
              layer === coordinator.playerLayer else { return }
        layer.player.contentMode = .scaleAspectFit
        playbackSession.attach(playerLayer: layer)
        playbackSession.activate()
        layer.player.playbackRate = playbackRate
        controller.synchronize(layer: layer, state: state, playbackID: playback.id)
        controller.restoreIfPossible(model: model, onReady: onReady)
        reportVideoSizeIfReady(from: layer)
        if !didReportReady && !controller.isRestoring(for: playback.id) && (
            state == .bufferFinished
                || ((state == .paused || state == .readyToPlay) && layer.player.loadState == .playable)
        ) {
            didReportReady = true
            onReady(playback.id)
        }
        onPlayingChanged(playback.id, controller.playbackStatus(for: playback.id).isPlaying)
    }

    private func reportVideoSizeIfReady(from layer: KSPlayerLayer) {
        guard let naturalSize = PlayerVideoGeometry.readyNaturalSize(of: layer) else { return }
        onVideoSize(playback.id, naturalSize)
    }

    private func handlePlaybackFinished(_ layer: KSPlayerLayer, _ error: Error?) {
        guard model.playback?.id == playback.id,
              controller.playbackID == playback.id,
              layer === coordinator.playerLayer else { return }
        switch controller.handlePlaybackFinished(layer: layer, playbackID: playback.id, error: error) {
        case .ignored:
            return
        case .forward(let playbackError):
            if let sample = controller.timeSample(for: playback.id) {
                model.recordProgress(id: playback.id, position: sample.current, duration: sample.duration)
            }
            onPlayingChanged(playback.id, false)
            Task { @MainActor in
                await model.playbackFinished(id: playback.id, error: playbackError)
                guard model.playback?.id == playback.id, controller.playbackID == playback.id,
                      layer === coordinator.playerLayer, model.hasFinished else { return }
                controller.pause()
            }
        }
    }
}
#endif
