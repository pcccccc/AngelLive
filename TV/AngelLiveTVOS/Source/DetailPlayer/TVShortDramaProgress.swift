import SwiftUI
#if canImport(KSPlayer)
import AngelLiveCore
import AngelLiveDependencies
#endif

extension View {
    /// Keep the KSPlayer surface in place while resizing its viewport.
    func tvPlayerFrame(in size: CGSize, pictureMode: TVPlayerAspectMode) -> some View {
        let constrain = pictureMode == .sixteenNine
        let width = constrain ? min(size.width, size.height * 16 / 9) : size.width
        let height = constrain ? width * 9 / 16 : size.height
        return frame(width: width, height: height).clipped()
    }
}

#if canImport(KSPlayer)
/// The surface's playback UUID owns these options. StateObject defers construction
/// until SwiftUI mounts the surface, even when a parent rebuilds its view value.
@MainActor
final class TVEpisodePlayerConfiguration: ObservableObject {
    let options = PlayerOptions()

    init(quality: LiveQualityDetail, rate: Float, autoplay: Bool, accurateSeek: Bool) {
        options.syncSystemRate = SettingStore().syncSystemRate
        options.isAutoPlay = autoplay
        options.isLoopPlay = false
        options.registerRemoteControll = false
        if accurateSeek { options.isAccurateSeek = true }
        options.startPlayRate = rate
        _ = KSPlayerSessionConfigurator.apply(quality: quality, to: options, fallbackUserAgent: "libmpv",
                                              liveReconnectPolicy: .applicationManaged)
    }
}

/// The engine and the EOF hold outlive a preview while its seek settles.
struct TVEpisodeSeek {
    let playbackID: UUID
    let resumes: Bool
}

@MainActor @Observable
final class TVEpisodeTimeline {
    let scrub = PlaybackScrubTransaction()
    var clock: PlaybackDisplayClock { scrub.clock }

    // Keep fractional seconds for transport, Now Playing, and track geometry.
    // A known duration under one second has a zero display value.
    private(set) var sample = (current: 0.0, duration: 0.0)

    func update(_ sample: (current: Double, duration: Double)) {
        let current = sample.current.isFinite ? max(0, sample.current) : 0
        let duration = sample.duration.isFinite ? max(0, sample.duration) : 0
        if self.sample != (current, duration) { self.sample = (current, duration) }
        clock.update(elapsed: current, duration: duration)
    }

    func endScrub(commit: Bool) -> Double? {
        guard commit else {
            scrub.cancelScrub()
            return nil
        }
        let target = scrub.commitScrub()
        sample.current = target
        return target
    }

    func reset() {
        scrub.cancelScrub()
        clock.reset()
        sample = (0, 0)
    }
}

/// Only the metadata and timeline observe elapsed time, including with controls hidden.
struct TVPlaybackMetadata: ViewModifier {
    let timeline: TVEpisodeTimeline
    let item: @MainActor (Double, Double) -> TVNowPlayingManager.Item?

    func body(content: Content) -> some View {
        content.tvNowPlaying(item(timeline.sample.duration, timeline.sample.current))
    }
}

struct TVEpisodeSeekReadout: View {
    let scrub: PlaybackScrubTransaction
    let preview: SeekPreviewModel

    var body: some View {
        if scrub.isScrubbing {
            TVPlayerSeekReadout(time: scrub.displayTime, duration: scrub.clock.duration, preview: preview)
                .transition(.opacity)
        }
    }
}

struct TVPlaybackTimelineButton<Control: Hashable>: View {
    let timeline: TVEpisodeTimeline
    var cues: @MainActor (Double) -> [Double] = { _ in [] }
    let focus: FocusState<Control?>.Binding
    let item: Control
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        let scrub = timeline.scrub
        Button(action: action) {
            TVPlayerTimeline(elapsed: scrub.clock.elapsed, duration: scrub.clock.duration, target: scrub.previewTime,
                             isFocused: focus.wrappedValue == item, timeline: timeline, cues: cues)
        }
        .buttonStyle(TVFullUIHiddenControlButtonStyle())
        .focused(focus, equals: item)
        .focusSection()
        .disabled(disabled)
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(tvPlayerTimeLabel(scrub.displayTime))，总时长 \(tvPlayerTimeLabel(scrub.clock.duration))")
    }
}

struct TVPlayerTimeline: View {
    static let height = TVFullUILayout.minControlSize
    static let buttonGap: CGFloat = 13
    static let bottomInset = TVFullUIPlayerControlMetrics.bottomControlBand

    static func trackHeight(isScrubbing: Bool) -> CGFloat { isScrubbing ? 6 : 4 }

    let elapsed: Double
    let duration: Double
    let target: Double?
    let isFocused: Bool
    var timeline: TVEpisodeTimeline?
    var cues: @MainActor (Double) -> [Double] = { _ in [] }

    private var isScrubbing: Bool { target != nil }

    var body: some View {
        HStack(spacing: 8) {
            time(elapsed)
            GeometryReader { geometry in
                let sample = timeline?.sample
                let length = sample?.duration ?? duration
                let position = target ?? sample?.current ?? elapsed
                let fraction = length > 0 ? min(max(position / length, 0), 1) : 0
                let playedWidth = geometry.size.width * CGFloat(fraction)
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.38))
                    Capsule().fill(.white).frame(width: playedWidth)
                    ForEach(Array(cues(length).enumerated()), id: \.offset) { _, cue in
                        if cue.isFinite, length > 0, (0...length).contains(cue) {
                            let size: CGFloat = isScrubbing ? 6 : 4
                            Circle().fill(.white).frame(width: size, height: size)
                                .position(x: geometry.size.width * CGFloat(cue / length),
                                          y: geometry.size.height / 2)
                                .accessibilityHidden(true)
                        }
                    }
                    if isFocused {
                        Capsule().strokeBorder(.white.opacity(0.75), lineWidth: 2).padding(-6)
                    }
                    if isScrubbing {
                        Circle().fill(.white).frame(width: 16, height: 16)
                            .position(x: playedWidth, y: geometry.size.height / 2)
                    }
                }
            }
            .frame(height: Self.trackHeight(isScrubbing: isScrubbing))
            time(duration)
        }
        .frame(height: Self.height)
        .contentShape(Rectangle())
    }

    private func time(_ value: Double) -> some View {
        Text(tvPlayerTimeLabel(value))
            .font(TVFullUIType.badge.monospacedDigit())
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize()
            .shadow(color: .black.opacity(0.85), radius: 3, y: 1)
            .opacity(isScrubbing ? 0 : 1)
            .accessibilityHidden(true)
    }
}

struct TVPlayerSeekReadout: View {
    private static let timeFontSize: CGFloat = 45
    private static let previewLongEdge: CGFloat = 204
    private static let previewSpacing: CGFloat = 8

    let time: Double
    let duration: Double
    let preview: SeekPreviewModel

    var body: some View {
        HStack(spacing: 0) {
            Text(tvPlayerTimeLabel(time))
            Text(" / \(tvPlayerTimeLabel(duration))")
                .foregroundStyle(.white.opacity(0.68))
        }
        .font(.system(size: Self.timeFontSize, weight: .semibold).monospacedDigit())
        .foregroundStyle(.white)
        .tvPlayerMediaText()
        .overlay(alignment: .top) {
            if case .frame(let image, _) = preview.state {
                let scale = Self.previewLongEdge / CGFloat(max(image.width, image.height))
                let previewWidth = CGFloat(image.width) * scale
                let previewHeight = CGFloat(image.height) * scale
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: previewWidth, height: previewHeight)
                    .clipShape(.rect(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.16))
                    }
                    // The overlay starts at the time row's top edge. Keep the row centered as frames arrive.
                    .offset(y: -(previewHeight + Self.previewSpacing))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

func tvPlayerRateLabel(_ rate: Float) -> String {
    "\(rate.formatted(.number.precision(.fractionLength(0...2))))×"
}
#endif

func tvPlayerTimeLabel(_ seconds: Double) -> String {
    let value = Int(exactly: max(0, seconds).rounded(.towardZero)) ?? 0
    if value >= 3_600 {
        return String(format: "%d:%02d:%02d", value / 3_600, value / 60 % 60, value % 60)
    }
    return String(format: "%02d:%02d", value / 60, value % 60)
}
