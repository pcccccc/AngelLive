import AppKit
internal import AVFoundation
import SwiftUI
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
#if canImport(KSPlayer)
import KSPlayer
#endif

extension MacRoomControls {
    #if canImport(KSPlayer)
    private func timelineLayer(for source: TimelineSource) -> KSPlayerLayer? {
        guard viewModel.accepts(source.fence) else { return nil }
        return viewModel.watchedPlayerLayer
    }
    #endif

    func sampleTimeline(for source: TimelineSource) async {
        #if canImport(KSPlayer)
        while !Task.isCancelled {
            if !seekCommitInFlight, let layer = timelineLayer(for: source), layer.player.playbackState != .seeking {
                timeline.update((layer.player.currentPlaybackTime, layer.player.duration))
            }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        }
        #endif
    }

    func timelineSourceChanged(_ old: TimelineSource?, _ new: TimelineSource?) {
        guard let old, let new, old.options == new.options else {
            resetTimeline()
            return
        }
        // A failed switch can rebind the same player. Retire the old seek without clearing its timeline.
        guard let activeSeek else { return }
        self.activeSeek = nil
        timeline.scrub.cancelScrub()
        #if canImport(KSPlayer)
        seekPreview.endScrubbing()
        if activeSeek.resume { timelineLayer(for: new)?.play() }
        #endif
    }

    func resetTimeline() {
        playbackID = UUID()
        activeSeek = nil
        timeline.reset()
        #if canImport(KSPlayer)
        seekPreview.cancel()
        #endif
    }

    func updateScrub(_ value: Double) {
        guard isScrubbing, let activeSeek, viewModel.accepts(activeSeek.source.fence) else { return }
        timeline.scrub.updateScrub(to: value)
        #if canImport(KSPlayer)
        if let target = timeline.scrub.previewTime, let url = viewModel.currentPlayURL,
           let selection = RoomPlaybackResolver.selection(
               in: viewModel.currentRoomPlayArgs,
               cdnIndex: viewModel.currentCdnIndex,
               qualityIndex: viewModel.currentQualityIndex
           ) {
            seekPreview.update(id: playbackID, url: url, quality: selection.quality, targetTime: target)
        }
        #endif
    }

    func seekEditingChanged(_ editing: Bool) {
        #if canImport(KSPlayer)
        if editing {
            guard canSeek, activeSeek == nil, let source = timelineSource,
                  let layer = timelineLayer(for: source) else { return }
            let resume = layer.player.isPlaying
            activeSeek = TimelineSeek(source: source, resume: resume)
            timeline.scrub.beginScrub(at: timeline.position)
            if resume { layer.pause() }
        } else {
            guard isScrubbing, let activeSeek, let layer = timelineLayer(for: activeSeek.source) else { return }
            seekPreview.endScrubbing()
            commitSeek(activeSeek, layer: layer)
        }
        #endif
    }

    func seekBy(_ offset: Double) {
        #if canImport(KSPlayer)
        guard canSeek, activeSeek == nil, let source = timelineSource,
              let layer = timelineLayer(for: source) else { return }
        let sampledTime = layer.player.currentPlaybackTime
        if !controlsVisible, sampledTime.isFinite { timeline.update((sampledTime, layer.player.duration)) }
        let target = min(timeline.maximum, max(0, timeline.position + offset))
        guard target != timeline.position else { return }
        let seek = TimelineSeek(source: source, resume: layer.player.isPlaying)
        activeSeek = seek
        timeline.scrub.beginScrub(at: target)
        commitSeek(seek, layer: layer)
        #endif
    }

    func cancelScrubbing() {
        guard isScrubbing, let activeSeek, viewModel.accepts(activeSeek.source.fence) else { return }
        self.activeSeek = nil
        timeline.scrub.cancelScrub()
        #if canImport(KSPlayer)
        seekPreview.endScrubbing()
        if activeSeek.resume { timelineLayer(for: activeSeek.source)?.play() }
        #endif
        revealControls()
    }

    #if canImport(KSPlayer)
    private func commitSeek(_ seek: TimelineSeek, layer: KSPlayerLayer) {
        let sample = timeline.sample
        let target = timeline.commitScrub()
        revealControls()
        layer.player.seek(time: target) { [weak layer] didSeek in
            guard activeSeek?.id == seek.id, viewModel.accepts(seek.source.fence) else { return }
            activeSeek = nil
            guard let layer, timelineLayer(for: seek.source) === layer else { return }
            if !didSeek {
                timeline.update(sample)
                toastManager?.show(icon: "exclamationmark.triangle", message: "未能调整播放进度，请重试", type: .info)
            }
            if seek.resume { layer.play() }
            revealControls()
        }
    }
    #endif
}
