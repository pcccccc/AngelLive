import Foundation
import Observation
import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

extension RoomInfoViewModel {
    func startLiveStatusPollingIfNeeded() {
        guard liveFlagTimer == nil, appViewModel.playerSettingsViewModel.openExitPlayerViewWhenLiveEnd,
              PlatformHostBehavior.supportsLiveEndPolling(for: currentRoom.liveType) else { return }
        let interval = TimeInterval(appViewModel.playerSettingsViewModel.openExitPlayerViewWhenLiveEndSecond)
        liveFlagTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated { self.liveStatusPollingSession?.poll() }
        }
    }

    /// Keep the room's timer cadence, but cancel any in-flight poll when playback changes.
    @MainActor
    func renewLiveStatusPolling() {
        guard liveFlagTimer != nil else { return }
        liveStatusPollingSession?.stop()
        let fence = sourceSession.callbackFence
        let room = fence.room
        liveStatusPollingSession = LiveStatusPollingSession(check: {
            try await ApiManager.getCurrentRoomLiveState(
                roomId: room.roomId, userId: room.userId, liveType: room.liveType
            )
        }, onEnded: { [weak self] in
            guard let self, self.sourceSession.accepts(fence) else { return }
            self.stopLiveStatusPolling()
            NotificationCenter.default.post(name: SimpleLiveNotificationNames.playerEndPlay, object: nil)
        }, onFailure: { _ in
            Logger.warning("检查直播状态失败", category: .network)
        })
    }

    @MainActor
    func stopLiveStatusPolling() {
        liveFlagTimer?.invalidate()
        liveFlagTimer = nil
        liveStatusPollingSession?.stop()
        liveStatusPollingSession = nil
    }

    func stopRoomTimers() {
        tipsTimer?.invalidate()
        tipsTimer = nil
        stopLiveStatusPolling()
    }

    func startTipsTimer() {
        guard !playbackDiagnosticsEnded, !onceTips else { return }
        tipsTimer?.invalidate() // 停止之前的计时器
        tipOptionSecond = 3 // 重置计时器

        tipsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            // 线程前提:scheduledTimer 挂在当前(主)RunLoop,回调必在主线程,判断错误会 trap。
            MainActor.assumeIsolated {
                if self.tipOptionSecond > 0 {
                    self.tipOptionSecond -= 1
                } else {
                    self.showTips = false
                    self.tipsTimer?.invalidate() // 计时器停止
                }
            }
        }
    }
}
