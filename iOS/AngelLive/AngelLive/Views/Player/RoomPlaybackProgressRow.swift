import SwiftUI
import SharedAssets
import AngelLiveCore
import AngelLiveDependencies
import UIKit
#if canImport(KSPlayer)
import KSPlayer
#endif

#if canImport(KSPlayer)
struct RoomPlaybackSeekReadout: View {
    let timeline: KSRoomSeekTimeline
    let layer: () -> KSPlayerLayer?

    var body: some View {
        if let target = timeline.target {
            let size = layer()?.player.naturalSize ?? .zero
            PlayerSeekReadout(time: target, duration: timeline.duration, preview: timeline.preview.state,
                                    isHorizontalVideo: size.width >= size.height)
        }
    }
}

struct RoomPlaybackProgressRow: View {
    let timeline: KSRoomSeekTimeline
    @Binding var isScrubbing: Bool
    let onScrub: @MainActor (Double) -> Void
    let onCommit: (Double) -> Void

    var body: some View {
        if timeline.duration > 0 { progressBar }
    }

    private var progressBar: some View {
        HStack(spacing: 8) {
            PlayerTimeLabel(time: timeline.elapsed)
                .opacity(isScrubbing ? 0 : 1)
                .accessibilityHidden(true)
            ShortDramaProgressSlider(
                value: Binding(get: { timeline.target ?? timeline.elapsed }, set: onScrub),
                range: 0...timeline.duration,
                isEnabled: timeline.canSeek && !timeline.isCommitting,
                accessibilityLabel: "播放进度",
                accessibilityValue: "\(playerTime(timeline.target ?? timeline.elapsed)) / \(playerTime(timeline.duration))",
                onEditingChanged: { editing in
                    guard editing else { return }
                    timeline.beginScrubbing()
                    isScrubbing = timeline.target != nil
                },
                onCommit: { value in
                    onCommit(value)
                    isScrubbing = false
                },
                showsCompactTrack: false,
                onCancel: {
                    timeline.cancelScrubbing()
                    isScrubbing = false
                }
            )
            PlayerTimeLabel(time: timeline.duration)
                .opacity(isScrubbing ? 0 : 1)
                .accessibilityHidden(true)
        }
        .frame(height: ShortDramaProgressSlider.hitHeight)
    }
}
#endif
