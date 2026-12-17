import AngelLiveCore
import SwiftUI

nonisolated struct TVPlaybackSleepTimer: Equatable, Sendable {
    static let options = [0, 15, 30, 60, 90, 120]
    static let extensionMinutes = 15

    let minutes: Int
    private(set) var deadline: ContinuousClock.Instant

    init(minutes: Int, deadline: ContinuousClock.Instant) {
        self.minutes = minutes
        self.deadline = deadline
    }

    static func scheduled(minutes: Int) -> Self? {
        guard minutes > 0, options.contains(minutes) else { return nil }
        return Self(minutes: minutes, deadline: .now + .seconds(minutes * 60))
    }

    // The selected preset stays checked when the viewer adds time.
    mutating func extend(by minutes: Int) {
        deadline += .seconds(minutes * 60)
    }

    func isExtension(of previous: Self) -> Bool {
        minutes == previous.minutes && deadline == previous.deadline + .seconds(Self.extensionMinutes * 60)
    }

    var remainingTime: String {
        let remaining = ContinuousClock.now.duration(to: deadline).components
        let seconds = max(0, remaining.seconds + (remaining.attoseconds > 0 ? 1 : 0))
        return String(format: "%02lld:%02lld", seconds / 60, seconds % 60)
    }
}

extension View {
    func tvSleepTimer(
        _ timer: Binding<TVPlaybackSleepTimer?>,
        allowsReminder: Bool,
        onExpire: @escaping @MainActor () -> Void
    ) -> some View {
        modifier(TVSleepTimerModifier(timer: timer, allowsReminder: allowsReminder, onExpire: onExpire))
    }
}

private struct TVSleepTimerModifier: ViewModifier {
    @Binding var timer: TVPlaybackSleepTimer?
    let allowsReminder: Bool
    let onExpire: @MainActor () -> Void

    @Environment(\.usesFullUI) private var usesFullUI
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var reminderDeadline: ContinuousClock.Instant?
    @State private var ignoredDeadline: ContinuousClock.Instant?

    private var reminder: TVPlaybackSleepTimer? {
        guard allowsReminder, let timer, timer.deadline == reminderDeadline,
              timer.deadline != ignoredDeadline, timer.deadline > .now else { return nil }
        return timer
    }

    func body(content: Content) -> some View {
        if usesFullUI {
            content
                .overlay {
                    ZStack {
                        if let reminder {
                            TVSleepTimerReminder(timer: reminder) {
                                guard timer == reminder else { return }
                                timer?.extend(by: TVPlaybackSleepTimer.extensionMinutes)
                            } cancel: {
                                guard timer == reminder else { return }
                                timer = nil
                            } ignore: {
                                ignoredDeadline = reminder.deadline
                            }
                            .transition(.opacity)
                        }
                    }
                    .padding(.top, TVFullUILayout.verticalSafeArea)
                    .padding(.trailing, TVFullUILayout.horizontalSafeArea)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .ignoresSafeArea()
                    .allowsHitTesting(reminder != nil)
                    .accessibilityHidden(reminder == nil)
                    .animation(TVFullUIMotion.playerChrome(reduceMotion: reduceMotion), value: reminder?.deadline)
                }
                .task(id: timer) { [scheduled = timer] in
                    guard let scheduled else { return }
                    await monitor(scheduled)
                }
        } else {
            content
        }
    }

    // The monitor belongs to the player. Hiding the reminder never pauses the deadline.
    private func monitor(_ scheduled: TVPlaybackSleepTimer) async {
        let clock = ContinuousClock()
        do {
            try await clock.sleep(until: scheduled.deadline - .seconds(60))
            guard !Task.isCancelled, timer == scheduled else { return }
            reminderDeadline = scheduled.deadline
            try await clock.sleep(until: scheduled.deadline)
        } catch {
            return
        }
        guard !Task.isCancelled, timer == scheduled else { return }
        timer = nil
        onExpire()
    }
}

private struct TVSleepTimerReminder: View {
    let timer: TVPlaybackSleepTimer
    let extend: () -> Void
    let cancel: () -> Void
    let ignore: () -> Void
    private enum Action { case extend, cancel }
    @FocusState private var focus: Action?

    var body: some View {
        HStack(spacing: TVFullUIPlayerControlMetrics.spacing) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Label("定时关闭 \(timer.remainingTime)", systemImage: "timer")
                    .font(TVFullUIType.panelSection.monospacedDigit())
                    .foregroundStyle(.white)
            }
            Button("延后 \(TVPlaybackSleepTimer.extensionMinutes) 分钟", action: extend)
                .modifier(TVFullUIPlayerControlButtonModifier(enabled: true, isFocused: focus == .extend, shape: .capsule))
                .focused($focus, equals: .extend)
            Button("取消定时", action: cancel)
                .modifier(TVFullUIPlayerControlButtonModifier(enabled: true, isFocused: focus == .cancel, shape: .capsule))
                .focused($focus, equals: .cancel)
        }
        .font(TVFullUIType.badge)
        .padding(.leading, 12)
        .padding(TVFullUIPlayerControlMetrics.inset)
        .tvStaticPanelSurface(cornerRadius: 28)
        .focusSection()
        .onAppear { focus = .extend }
        .tvFullUIBackCommand(enabled: focus != nil, perform: ignore)
    }
}
