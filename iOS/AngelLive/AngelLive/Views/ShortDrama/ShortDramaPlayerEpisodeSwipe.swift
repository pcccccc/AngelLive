#if canImport(KSPlayer)
import AngelLiveCore
import AngelLiveDependencies
import SwiftUI
import UIKit

extension ShortDramaPlayerView {
    func episodeInteractionLayer(availableHeight: CGFloat, landscape: Bool) -> some View {
        let progressOverlap = !landscape && canInteractWithProgress ? ShortDramaProgressSlider.hitHeight / 2 : 0

        return Color.clear
            .frame(height: max(0, availableHeight - progressOverlap))
            .background {
                ShortDramaEpisodeSwipeAnchor(region: episodeSwipeRegion, availableHeight: availableHeight)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if controlsVisible { togglePlayback() }
                showControls()
            }
            .accessibilityLabel(isPlaying ? "暂停播放" : "继续播放")
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("双击暂停或继续；使用上下集无障碍操作切换剧集")
            .accessibilityAction(.default, togglePlayback)
            .accessibilityAction(named: Text("上一集")) { changeEpisode(by: -1) }
            .accessibilityAction(named: Text("下一集")) { changeEpisode(by: 1) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    func routeSwipe(
        _ direction: PlayerPagePan.Direction, _ start: CGPoint, _ window: UIWindow, _ back: PlayerPanAction?
    ) -> PlayerPanAction? {
        if direction == .back { return back }
        if direction == .seek {
            return pictureSeekAction(width: window.bounds.width)
        }
        guard direction == .vertical, isCurrentPlaybackReady, !episodeSwipeTransitioning,
              let height = episodeSwipeRegion.height(at: start, in: window) else { return nil }
        return PlayerPanAction(
            kind: .episode, axis: .vertical,
            begin: { translation in
                beginEpisodeSwipeHold()
                updateEpisodeSwipe(translation, availableHeight: height)
            },
            update: { updateEpisodeSwipe($0, availableHeight: height) },
            canEnd: { abs($0.y) > abs($0.x) * Self.episodeSwipeAxisRatio },
            end: { finishEpisodeSwipe($0, velocity: $1, availableHeight: height) },
            cancel: cancelEpisodeDrag
        )
    }

    private func updateEpisodeSwipe(_ translation: CGFloat, availableHeight: CGFloat) {
        guard episodeSwipeHoldActive, !episodeSwipeTransitioning else { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            episodeSwipeGesture = ShortDramaEpisodeSwipeGestureState(
                isVerticalLocked: true,
                rawVerticalTranslation: translation,
                verticalOffset: episodeSwipeDragOffset(translation, availableHeight: availableHeight)
            )
        }
    }

    var playbackSurfaceOffset: CGFloat {
        guard !reduceMotion else { return 0 }
        if episodeSwipeTransitioning { return episodeSwipeSettlementOffset }
        return episodeSwipeGesture.isVerticalLocked ? episodeSwipeGesture.verticalOffset : 0
    }

    var playbackSurfaceOpacity: Double {
        if episodeSwipeTransitioning { return episodeSwipeSettlementOpacity }
        guard reduceMotion, episodeSwipeGesture.isVerticalLocked else { return 1 }
        let fade = min(abs(episodeSwipeGesture.rawVerticalTranslation) / 800, 0.15)
        return 1 - fade
    }

    private func episodeSwipeDragOffset(_ translation: CGFloat, availableHeight: CGFloat) -> CGFloat {
        guard !reduceMotion, translation != 0 else { return 0 }
        let direction = translation < 0 ? 1 : -1
        guard targetEpisode(for: direction) != nil else {
            let damped = min(32, abs(translation) * 0.22)
            return translation < 0 ? -damped : damped
        }
        let limit = max(0, availableHeight)
        return min(max(translation, -limit), limit)
    }

    private func targetEpisode(for direction: Int) -> ShortDramaEpisode? {
        guard let id = model.selectedEpisodeID,
              let index = model.episodes.firstIndex(where: { $0.id == id }) else { return nil }
        let targetIndex = index + direction
        guard model.episodes.indices.contains(targetIndex) else { return nil }
        return model.episodes[targetIndex]
    }

    private func beginEpisodeSwipeHold() {
        guard !episodeSwipeHoldActive else { return }
        episodeSwipeHoldActive = true
        let model = model
        episodeSwipeHoldTask = Task { @MainActor in
            await model.setEpisodeSwipeActive(true)
        }
    }

    private func releaseEpisodeSwipeHold() async {
        guard episodeSwipeHoldActive else { return }
        let holdTask = episodeSwipeHoldTask
        await holdTask?.value
        guard !isLeavingPage else { return }
        await model.setEpisodeSwipeActive(false)
        episodeSwipeHoldTask = nil
        episodeSwipeHoldActive = false
    }

    private func finishEpisodeSwipe(_ translation: CGFloat, velocity: CGFloat, availableHeight: CGFloat) {
        guard !isLeavingPage,
              panel == nil,
              !panelTransitioning,
              !episodeSwipeTransitioning,
              episodeSwipeGesture.isVerticalLocked else { return }
        updateEpisodeSwipe(translation, availableHeight: availableHeight)
        defer { episodeSwipeGesture = .zero }

        let direction = translation < 0 ? 1 : -1
        let magnitude = abs(translation)
        let minimumDistance = min(120, max(0, availableHeight) * 0.18)
        let sameDirectionFlick = magnitude >= 28
            && abs(velocity) >= 650
            && velocity.sign == translation.sign
        let commits = magnitude >= minimumDistance || sameDirectionFlick
        let currentOffset = episodeSwipeGesture.verticalOffset

        guard let target = targetEpisode(for: direction) else {
            if commits {
                settleEpisodeSwipeBack(
                    from: currentOffset,
                    message: direction < 0 ? "已经是第一集" : "已经是最后一集"
                )
            } else {
                settleEpisodeSwipeBack(from: currentOffset, message: nil)
            }
            return
        }

        guard commits else {
            settleEpisodeSwipeBack(from: currentOffset, message: nil)
            return
        }
        commitEpisodeSwipe(
            target: target,
            direction: direction,
            startingOffset: currentOffset,
            availableHeight: availableHeight
        )
    }

    private func cancelEpisodeDrag() {
        guard !isLeavingPage, !episodeSwipeTransitioning, episodeSwipeGesture.isVerticalLocked else { return }
        settleEpisodeSwipeBack(from: episodeSwipeGesture.verticalOffset, message: nil)
        episodeSwipeGesture = .zero
    }

    private func settleEpisodeSwipeBack(from offset: CGFloat, message: String?) {
        let startingOpacity = playbackSurfaceOpacity
        let token = UUID()
        episodeSwipeToken = token
        episodeSwipeTransitioning = true
        withTransaction(Transaction(animation: nil)) {
            episodeSwipeSettlementOffset = offset
            episodeSwipeSettlementOpacity = startingOpacity
        }
        let animation: Animation = reduceMotion
            ? .easeOut(duration: 0.12)
            : .spring(duration: 0.28, bounce: 0.08)
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            episodeSwipeSettlementOffset = 0
            episodeSwipeSettlementOpacity = 1
        } completion: {
            guard episodeSwipeToken == token, !isLeavingPage else { return }
            Task { @MainActor in
                await releaseEpisodeSwipeHold()
                guard episodeSwipeToken == token, !isLeavingPage else { return }
                episodeSwipeTransitioning = false
                if let message { showBoundary(message) }
            }
        }
    }

    private func commitEpisodeSwipe(
        target: ShortDramaEpisode,
        direction: Int,
        startingOffset: CGFloat,
        availableHeight: CGFloat
    ) {
        let token = UUID()
        episodeSwipeToken = token
        episodeSwipeTransitioning = true
        episodeSwipeSelecting = false
        let startingOpacity = playbackSurfaceOpacity
        withTransaction(Transaction(animation: nil)) {
            episodeSwipeSettlementOffset = startingOffset
            episodeSwipeSettlementOpacity = startingOpacity
        }

        let animation: Animation = reduceMotion ? .easeOut(duration: 0.15) : .easeOut(duration: 0.22)
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            if reduceMotion {
                episodeSwipeSettlementOpacity = 0
            } else {
                episodeSwipeSettlementOffset = direction > 0
                    ? -max(availableHeight, abs(startingOffset))
                    : max(availableHeight, abs(startingOffset))
            }
        } completion: {
            guard episodeSwipeToken == token, !isLeavingPage else { return }
            Task { @MainActor in
                guard episodeSwipeToken == token, !isLeavingPage else { return }
                episodeSwipeSelecting = true
                await episodeSwipeHoldTask?.value
                guard episodeSwipeToken == token, !isLeavingPage else { return }
                playerController.setDesiredPlayback(scenePhase == .active, applyImmediately: false)
                await model.selectEpisode(id: target.id)
                guard episodeSwipeToken == token, !isLeavingPage else { return }
                await releaseEpisodeSwipeHold()
                guard episodeSwipeToken == token, !isLeavingPage else { return }
                episodeSwipeSelecting = false
                episodeSwipeTransitioning = false
                withTransaction(Transaction(animation: nil)) {
                    episodeSwipeSettlementOffset = 0
                    episodeSwipeSettlementOpacity = 1
                }
            }
        }
    }

    func resetEpisodeSwipeVisualsAfterSelectionStarts() {
        withTransaction(Transaction(animation: nil)) {
            episodeSwipeSettlementOffset = 0
            episodeSwipeSettlementOpacity = 1
        }
    }

    func cancelEpisodeSwipe() {
        guard episodeSwipeTransitioning || episodeSwipeHoldActive || episodeSwipeGesture.isVerticalLocked else { return }
        invalidateEpisodeSwipe()
        guard episodeSwipeHoldActive else { return }
        episodeSwipeTransitioning = true
        let token = episodeSwipeToken
        Task { @MainActor in
            await releaseEpisodeSwipeHold()
            guard episodeSwipeToken == token, !isLeavingPage else { return }
            episodeSwipeTransitioning = false
        }
    }

    func invalidateEpisodeSwipe() {
        episodeSwipeToken = UUID()
        episodeSwipeSelecting = false
        episodeSwipeTransitioning = false
        withTransaction(Transaction(animation: nil)) {
            episodeSwipeGesture = .zero
            episodeSwipeSettlementOffset = 0
            episodeSwipeSettlementOpacity = 1
        }
    }

    private func changeEpisode(by offset: Int) {
        guard !isSeeking, !episodeSwipeHoldActive, !episodeSwipeTransitioning else { return }
        guard let id = model.selectedEpisodeID,
              let index = model.episodes.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard model.episodes.indices.contains(target) else {
            showBoundary(offset < 0 ? "已经是第一集" : "已经是最后一集")
            return
        }
        let next = model.episodes[target]
        guard next.id != id else { return }
        playerController.setDesiredPlayback(scenePhase == .active, applyImmediately: false)
        Task { await model.selectEpisode(id: next.id) }
    }
}

@MainActor
final class ShortDramaEpisodeSwipeRegion {
    weak var view: UIView?
    var availableHeight: CGFloat = 0

    func height(at point: CGPoint, in window: UIWindow) -> CGFloat? {
        guard let view, view.window === window, view.bounds.contains(view.convert(point, from: window))
        else { return nil }
        return availableHeight
    }
}

private struct ShortDramaEpisodeSwipeAnchor: UIViewRepresentable {
    let region: ShortDramaEpisodeSwipeRegion
    let availableHeight: CGFloat

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        region.view = view
        region.availableHeight = availableHeight
    }
}

struct ShortDramaEpisodeSwipeGestureState: Equatable {
    var isVerticalLocked = false
    var rawVerticalTranslation: CGFloat = 0
    var verticalOffset: CGFloat = 0

    static let zero = Self()
}
#endif
