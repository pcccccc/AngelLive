import AngelLiveCore
import AngelLiveDependencies
import AppKit
import AVKit
import SharedAssets
internal import AVFoundation
import SwiftUI
#if canImport(KSPlayer)
import KSPlayer
#endif

enum MacPlayerChrome {
    static let inset: CGFloat = 16
    static let controlSize: CGFloat = 44
    static let symbolFont: Font = .system(size: 18, weight: .semibold)
    static let topControlSpacing: CGFloat = 12
    static let titleWidthFraction: CGFloat = 0.40
    static let titleHorizontalPadding: CGFloat = 16
    static let hoverSpace = "MacPlayerChrome.hoverSpace"

    static func isPointerOverControls(_ point: CGPoint, inset: CGFloat, bottomFrame: CGRect) -> Bool {
        (0..<(inset + controlSize)).contains(point.y) || bottomFrame.contains(point)
    }

    static func visibilityAnimation(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .easeInOut(duration: 0.30)
    }
}

extension EnvironmentValues {
    @Entry var macPlayerAcceptsCommands = true
}

/// The sleeper checks the latest deadline on waking. Moving the pointer only updates the deadline.
@MainActor
final class PlayerIdleWait {
    private var deadline = ContinuousClock.now
    private var task: Task<Void, Never>?

    func extend(onIdle: @escaping @MainActor () -> Void) {
        deadline = .now + .seconds(3)
        guard task == nil else { return }
        task = Task {
            while deadline > .now {
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            }
            guard !Task.isCancelled else { return }
            task = nil
            onIdle()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

struct MacPlayerCursor: NSViewRepresentable {
    let keepsVisible: Bool

    func makeNSView(context: Context) -> CursorView { CursorView() }
    func updateNSView(_ view: CursorView, context: Context) { view.keepsVisible = keepsVisible }

    final class CursorView: NSView {
        var keepsVisible = false {
            didSet { if oldValue != keepsVisible { activity() } }
        }
        private let idleWait = PlayerIdleWait()
        private var monitor: Any?
        private var pointerTrackingArea: NSTrackingArea?
        private var didHide = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if window !== newWindow {
                restoreCursor()
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
                NotificationCenter.default.removeObserver(self)
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, monitor == nil else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey(_:)),
                                                   name: NSWindow.didResignKeyNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)),
                                                   name: NSWindow.didBecomeKeyNotification, object: window)
            window.acceptsMouseMovedEvents = true
            monitor = NSEvent.addLocalMonitorForEvents(matching: [
                .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown,
                .leftMouseDragged, .rightMouseDragged, .otherMouseDragged
            ]) { [weak self] event in
                if let self, event.window === self.window { self.activity() }
                return event
            }
            activity()
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let pointerTrackingArea { removeTrackingArea(pointerTrackingArea) }
            let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect,
                .mouseEnteredAndExited, .enabledDuringMouseDrag], owner: self, userInfo: nil)
            addTrackingArea(area)
            pointerTrackingArea = area
        }

        override func mouseEntered(with event: NSEvent) { activity() }
        override func mouseExited(with event: NSEvent) { restoreCursor() }

        private func activity() {
            showCursor()
            guard !keepsVisible, window?.isKeyWindow == true else {
                idleWait.cancel()
                return
            }
            idleWait.extend { [weak self] in
                guard let self, !keepsVisible, let window, window.isKeyWindow, window.isVisible,
                      bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)),
                      NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber
                else { return }
                NSCursor.hide()
                didHide = true
            }
        }

        @objc private func windowResignedKey(_ notification: Notification) { restoreCursor() }
        @objc private func windowBecameKey(_ notification: Notification) { activity() }

        private func restoreCursor() {
            idleWait.cancel()
            showCursor()
        }

        private func showCursor() {
            if didHide {
                NSCursor.unhide()
                didHide = false
            }
        }

        isolated deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
            restoreCursor()
        }
    }
}

/// The native track keeps the fractional sample for smooth progress and exact endpoint seeks.
/// Labels and the drag preview share the transaction's display clock.
@MainActor
@Observable
final class MacPlayerTimeline {
    let scrub = PlaybackScrubTransaction()
    var clock: PlaybackDisplayClock { scrub.clock }
    private(set) var position = 0.0
    private(set) var maximum = 0.0

    var sample: (current: Double, duration: Double) { (position, maximum) }

    func update(_ sample: (current: Double, duration: Double)) {
        let elapsed = sample.current.isFinite ? max(0, sample.current) : 0
        let duration = sample.duration.isFinite ? max(0, sample.duration) : 0
        let value = duration > 0 ? min(elapsed, duration) : elapsed
        if position != value { position = value }
        if maximum != duration { maximum = duration }
        clock.update(elapsed: value, duration: duration)
    }

    func commitScrub() -> Double {
        let target = scrub.commitScrub()
        position = target
        return target
    }

    func reset() {
        scrub.cancelScrub()
        clock.reset()
        position = 0
        maximum = 0
    }
}

struct MacSampledPlayerProgressRow: View {
    let timeline: MacPlayerTimeline
    let canSeek: Bool
    let updatePosition: @MainActor @Sendable (Double) -> Void
    let onEditingChanged: (Bool) -> Void
    let onCancel: () -> Void
    let seekBy: (Double) -> Void
    var cues: (Double) -> [Double] = { _ in [] }

    var body: some View {
        if timeline.clock.hasDuration {
            let position = timeline.scrub.previewTime ?? timeline.position
            MacPlayerProgressRow(
                currentTime: timeline.clock.elapsed, duration: timeline.maximum,
                position: Binding(get: { position }, set: updatePosition),
                isScrubbing: timeline.scrub.isScrubbing, canSeek: canSeek, onEditingChanged: onEditingChanged,
                onCancel: onCancel, seekBy: seekBy, cues: cues(timeline.maximum)
            )
        }
    }
}

#if canImport(KSPlayer)
struct MacPlayerTimelinePreview: View {
    let scrub: PlaybackScrubTransaction
    let seekPreview: SeekPreviewModel

    var body: some View {
        MacPlayerScrubPreview(position: scrub.displayTime, duration: scrub.clock.duration, state: seekPreview.state)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
#endif

extension View {
    func macPlayerGlass(in shape: some Shape, interactive: Bool = true) -> some View {
        modifier(MacPlayerGlassModifier(glassShape: shape, interactive: interactive))
    }

    func macPlayerTitleCapsule(
        hasSubtitle: Bool = false,
        interactive: Bool = false
    ) -> some View {
        let shape = hasSubtitle
            ? AnyShape(RoundedRectangle(cornerRadius: MacPlayerChrome.controlSize / 2))
            : AnyShape(Capsule())
        return padding(.horizontal, MacPlayerChrome.titleHorizontalPadding)
            .padding(.vertical, 6)
            .frame(minHeight: MacPlayerChrome.controlSize, alignment: .leading)
            .contentShape(shape)
            .macPlayerGlass(in: shape, interactive: interactive)
    }

    func macPlayerMediaText() -> some View {
        shadow(color: .black.opacity(0.85), radius: 3, y: 1)
    }
}

private struct MacPlayerGlassModifier<GlassShape: Shape>: ViewModifier {
    let glassShape: GlassShape
    let interactive: Bool

    func body(content: Content) -> some View {
        Group {
            if #available(macOS 26.0, *) {
                let glass = Glass.regular.tint(.black.opacity(0.45)).interactive(interactive)
                content.glassEffect(glass, in: glassShape)
            } else {
                content.background(.ultraThinMaterial, in: glassShape)
            }
        }
        .environment(\.colorScheme, .dark)
    }
}

struct MacPlayerGlassGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 0, content: content)
            .macPlayerGlass(in: Capsule())
            .environment(\.colorScheme, .dark)
    }
}

/// Keeps the bottom-left playback group anchored while wrapping the trailing group
/// onto a second row when a narrow (e.g. portrait) player window cannot fit both side by side.
struct MacPlayerControlGroupsLayout: Layout {
    let additionalLeadingWidth: CGFloat
    private let horizontalSpacing: CGFloat = 12
    private let verticalSpacing: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let leading = subviews[0].sizeThatFits(.unspecified)
        let trailing = subviews[1].sizeThatFits(.unspecified)
        let rowWidth = leading.width + additionalLeadingWidth + horizontalSpacing + trailing.width
        let width = proposal.width ?? rowWidth
        let wraps = PlayerChromeLayoutGeometry.wrapsControlGroupsToTwoRows(
            availableWidth: width,
            leadingWidth: leading.width,
            additionalLeadingWidth: additionalLeadingWidth,
            trailingWidth: trailing.width,
            horizontalSpacing: horizontalSpacing
        )
        let height = wraps
            ? leading.height + verticalSpacing + trailing.height
            : max(leading.height, trailing.height)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let leading = subviews[0].sizeThatFits(.unspecified)
        let trailing = subviews[1].sizeThatFits(.unspecified)
        let wraps = PlayerChromeLayoutGeometry.wrapsControlGroupsToTwoRows(
            availableWidth: bounds.width,
            leadingWidth: leading.width,
            additionalLeadingWidth: additionalLeadingWidth,
            trailingWidth: trailing.width,
            horizontalSpacing: horizontalSpacing
        )
        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.maxY - leading.height),
            proposal: ProposedViewSize(leading)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.maxX - trailing.width,
                        y: wraps ? bounds.minY : bounds.maxY - trailing.height),
            proposal: ProposedViewSize(trailing)
        )
    }
}

struct MacPlayerDanmakuStatus: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let status: DanmakuConnectionStatus?
    let controlsVisible: Bool
    var controlBottomInset: CGFloat = 0

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            if let status {
                Text(status.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .macPlayerGlass(in: Capsule(), interactive: false)
                    .padding(.bottom, controlsVisible ? 52 + controlBottomInset : 24)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.30), value: status)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

struct MacPlayerCommandActions {
    let isPlaying: Bool
    let isMuted: Bool
    let isFullscreen: Bool
    let togglePlayback: () -> Void
    let toggleMute: () -> Void
    let toggleFullscreen: () -> Void
    let changeVolume: (Float) -> Void
    let seek: ((Double) -> Void)?
    let escape: () -> Void
    let canControlPlayback: Bool
}

extension FocusedValues {
    @Entry var macPlayerCommands: MacPlayerCommandActions?
}

struct MacPlayerCommands: Commands {
    @FocusedValue(\.macPlayerCommands) private var player

    var body: some Commands {
        if let player {
            CommandMenu("播放") {
                if player.canControlPlayback {
                    Button(player.isPlaying ? "暂停" : "播放", action: player.togglePlayback)
                        .keyboardShortcut(.space, modifiers: [])
                    if let seek = player.seek {
                        Button("快退 5 秒") { seek(-5) }.keyboardShortcut(.leftArrow, modifiers: [])
                        Button("快进 5 秒") { seek(5) }.keyboardShortcut(.rightArrow, modifiers: [])
                        Button("快退 15 秒") { seek(-15) }.keyboardShortcut(.leftArrow, modifiers: .shift)
                        Button("快进 15 秒") { seek(15) }.keyboardShortcut(.rightArrow, modifiers: .shift)
                    }
                    Divider()
                    Button("调高音量") { player.changeVolume(0.05) }.keyboardShortcut(.upArrow, modifiers: [])
                    Button("调低音量") { player.changeVolume(-0.05) }.keyboardShortcut(.downArrow, modifiers: [])
                    Button(player.isMuted ? "取消静音" : "静音", action: player.toggleMute)
                        .keyboardShortcut("m", modifiers: [])
                    Divider()
                    Button(player.isFullscreen ? "退出全屏" : "进入全屏", action: player.toggleFullscreen)
                        .keyboardShortcut("f", modifiers: [])
                }
                Button("返回或关闭", action: player.escape)
                    .keyboardShortcut(.escape, modifiers: [])
            }
        }
    }
}

extension View {
    func macPlayerEscapeKey(isEnabled: Bool, action: @escaping @MainActor () -> Void) -> some View {
        background {
            if isEnabled {
                MacPlayerEscapeKeyView(action: action)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    func macPlayerWindowState(_ window: NSWindow?, update: @escaping () -> Void) -> some View {
        onChange(of: window, initial: true) { update() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) {
                if $0.object as? NSWindow === window { update() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) {
                if $0.object as? NSWindow === window { update() }
            }
    }
}

private struct MacPlayerEscapeKeyView: NSViewRepresentable {
    let action: @MainActor () -> Void

    func makeNSView(context: Context) -> EscapeKeyView {
        EscapeKeyView(action: action)
    }

    func updateNSView(_ view: EscapeKeyView, context: Context) {
        view.action = action
    }

    static func dismantleNSView(_ view: EscapeKeyView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class EscapeKeyView: NSView {
        var action: @MainActor () -> Void
        private var monitor: Any?

        init(action: @escaping @MainActor () -> Void) {
            self.action = action
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            // A local monitor receives key-down even when the video surface has no SwiftUI focus.
            // AppKit menu-tracking events bypass the application's local monitors.
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, window.isKeyWindow, event.window === window,
                      window.attachedSheet == nil, NSApp.modalWindow == nil,
                      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                      event.charactersIgnoringModifiers == String(KeyEquivalent.escape.character)
                else { return event }

                if !event.isARepeat { self.action() }
                return nil
            }
        }

        func stopMonitoring() {
            guard let monitor else { return }
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }

        isolated deinit { stopMonitoring() }
    }
}

func macPlayerIcon(_ symbol: String, color: Color = .white) -> some View {
    Image(systemName: symbol)
        .font(MacPlayerChrome.symbolFont)
        .foregroundStyle(color)
        .frame(width: MacPlayerChrome.controlSize, height: MacPlayerChrome.controlSize)
        .contentShape(Rectangle())
}

func macPlayerLineIcon<Icon: View>(
    _ icon: (_ size: CGFloat, _ strokeWidth: Double) -> Icon
) -> some View {
    // Kubai 的 24 单位画布包含留白。23.5 pt 使字形接近 18 pt 半粗体符号，反算描边以保持 2 pt。
    let size: CGFloat = 23.5
    let strokeWidth = 2 * 24 / Double(size)
    return icon(size, strokeWidth)
        .frame(width: MacPlayerChrome.controlSize, height: MacPlayerChrome.controlSize)
        .contentShape(Rectangle())
}

func macPlayerText(_ title: String) -> some View {
    Text(title)
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(.white)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(minWidth: MacPlayerChrome.controlSize)
        .frame(height: MacPlayerChrome.controlSize)
        .contentShape(Rectangle())
}

struct MacPlayerCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            macPlayerIcon("xmark")
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .macPlayerGlass(in: Circle())
        .accessibilityLabel("关闭播放器")
        .help("关闭播放器")
    }
}

struct MacPlayerTitle: View {
    let title: String
    var subtitle: LocalizedStringResource? = nil
    let maximumWidth: CGFloat

    var body: some View {
        ViewThatFits(in: .horizontal) {
            labels.fixedSize(horizontal: true, vertical: false)
            labels
        }
        .macPlayerTitleCapsule(hasSubtitle: subtitle != nil)
        .accessibilityElement(children: .combine)
        .frame(maxWidth: maximumWidth, alignment: .leading)
        .allowsHitTesting(false)
    }

    private var labels: some View {
        VStack(alignment: .leading, spacing: 2) {
            // Compact line boxes keep both lines and their padding within the 44-point chrome.
            Text(verbatim: title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .frame(height: 17)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(height: 13)
            }
        }
        .lineLimit(1)
        .truncationMode(.tail)
    }
}

struct MacPlayerCenterPlayButton: View {
    let title: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "play.fill")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 56, height: 56)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .macPlayerGlass(in: Circle())
        .accessibilityLabel(title)
    }
}

struct MacPlayerVolumeControl: View {
    @Binding var volume: Float
    let isMuted: Bool
    let sliderWidth: CGFloat
    let showsPercentage: Bool
    let toggleMute: () -> Void
    let onExpansionChanged: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var isHovered = false
    @State private var isEditing = false

    private var isExpanded: Bool { isHovered || isEditing || voiceOverEnabled }

    private var symbol: String {
        if isMuted { return "speaker.slash.fill" }
        if volume > 0.5 { return "speaker.wave.2.fill" }
        return volume > 0 ? "speaker.wave.1.fill" : "speaker.fill"
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: toggleMute) { macPlayerIcon(symbol) }
                .buttonStyle(.plain)
                .accessibilityLabel(isMuted ? "取消静音" : "静音")
                .help(isMuted ? "取消静音" : "静音")
            if isExpanded {
                HStack(spacing: 16) {
                    Slider(value: $volume, in: 0...1) { editing in
                        isEditing = editing
                    }
                    .controlSize(.small)
                    .tint(.white)
                    .frame(width: sliderWidth)
                    .accessibilityLabel("音量")
                    if showsPercentage {
                        Text(volume.formatted(.percent.precision(.fractionLength(0))))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.white)
                            .frame(width: 36, alignment: .trailing)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.trailing, 12)
                .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onChange(of: isExpanded, initial: true) { onExpansionChanged(isExpanded) }
        .onDisappear { onExpansionChanged(false) }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: isExpanded)
    }
}

struct MacPlayerRateMenu: View {
    @Binding var rate: Float

    var body: some View {
        Menu {
            Picker("播放速度", selection: $rate) {
                ForEach([Float(0.75), 1, 1.25, 1.5, 2, 3], id: \.self) {
                    Text(rateLabel($0)).tag($0)
                }
            }
        } label: {
            macPlayerText(rateLabel(rate))
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .accessibilityLabel(Text("播放速度，\(rateLabel(rate))"))
    }

    private func rateLabel(_ value: Float) -> String {
        "\(value.formatted(.number.precision(.fractionLength(0...2))))×"
    }
}

struct MacPlayerSleepTimerMenu: View {
    @Binding var deadline: ContinuousClock.Instant?

    var body: some View {
        Menu {
            ForEach([10, 30, 60, 120], id: \.self) { minutes in
                Button("\(minutes) 分钟") { deadline = .now + .seconds(minutes * 60) }
            }
            if deadline != nil {
                Divider()
                Button("取消定时关闭") { deadline = nil }
            }
        } label: {
            Label("定时关闭", systemImage: "timer")
        }
    }
}

struct MacPlayerAirPlaySheet: View {
    let player: AVPlayer?

    var body: some View {
        Group {
            if let player {
                VStack(spacing: 12) {
                    Text("选择 AirPlay 设备以开始投屏。")
                        .foregroundStyle(.secondary)
                    MacPlayerAirPlayPicker(player: player)
                        .frame(width: 44, height: 44)
                        .accessibilityLabel("选择 AirPlay 设备")
                }
            } else {
                AppEmptyStateView(icon: .cast, tone: .neutral, surface: .overlay,
                                     title: "当前播放源暂不支持 AirPlay", message: "请尝试切换其他线路或清晰度。")
            }
        }
        .macSettingsPage("AirPlay 投屏")
        .macSettingsSheetPresentation()
        .frame(minWidth: 380, idealWidth: 420, minHeight: 240, idealHeight: 260)
    }
}

private struct MacPlayerAirPlayPicker: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVRoutePickerView { AVRoutePickerView() }
    func updateNSView(_ picker: AVRoutePickerView, context: Context) { picker.player = player }
}

#if canImport(KSPlayer)
struct MacPlayerSubtitlesMenu: View {
    let layer: KSPlayerLayer
    @ObservedObject private var subtitles: SubtitleModel

    init(layer: KSPlayerLayer) {
        self.layer = layer
        _subtitles = ObservedObject(wrappedValue: layer.subtitleModel)
    }

    var body: some View {
        if !subtitles.subtitleInfos.isEmpty {
            Menu {
                Picker("字幕", selection: Binding(
                    get: { subtitles.selectedSubtitleInfo?.subtitleID },
                    set: { id in layer.select(subtitleInfo: subtitles.subtitleInfos.first { $0.subtitleID == id }) }
                )) {
                    Text("关闭字幕").tag(nil as String?)
                    ForEach(subtitles.subtitleInfos, id: \.subtitleID) { subtitle in
                        Text(subtitle.name).tag(subtitle.subtitleID as String?)
                    }
                }
            } label: { macPlayerIcon("captions.bubble") }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .accessibilityLabel("字幕")
        }
    }
}
#endif
