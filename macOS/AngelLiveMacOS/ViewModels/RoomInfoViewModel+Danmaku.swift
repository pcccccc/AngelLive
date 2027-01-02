import Foundation
import SwiftUI
import Observation
import AngelLiveCore
import AngelLiveDependencies

extension RoomInfoViewModel {
    /// 手动应用当前弹幕设置到正在展示的弹幕层（避免等待下一轮消息）
    @MainActor
    func applyDanmuSettings() {
        guard !playbackDiagnosticsEnded else { return }
        danmuCoordinator.applyConfiguration(
            speed: CGFloat(danmuSettings.danmuSpeed),
            font: CGFloat(danmuSettings.danmuFontSize),
            paddingTop: CGFloat(danmuSettings.danmuTopMargin),
            paddingBottom: CGFloat(danmuSettings.danmuBottomMargin)
        )
    }

    // MARK: - 弹幕相关方法

    /// 检查平台是否支持弹幕
    func platformSupportsDanmu() -> Bool {
        supportsDanmu
    }

    /// 获取弹幕连接信息并连接
    func getDanmuInfo() {
        guard !playbackDiagnosticsEnded else { return }
        let room = currentRoom
        danmakuSession.start(
            for: room, supported: platformSupportsDanmu(), delegate: self,
            isCurrent: { [weak self] in self?.playbackDiagnosticsEnded == false && self?.currentRoom == room },
            onResolving: { [weak self] in self?.updateDanmakuStatus(.connecting) },
            onCancelled: { [weak self] in self?.updateDanmakuStatus(nil) }
        ) { [weak self] error in
            guard let self else { return }
            Logger.error(error, message: "获取弹幕连接失败", category: .danmu)
            updateDanmakuStatus(.failed, issue: String(localized: "无法建立弹幕连接。"))
        }
    }

    /// 断开弹幕连接
    @MainActor
    func disconnectSocket() {
        updateDanmakuStatus(nil)
        danmakuSession.disconnect()

        // §6.2 清空去突发缓冲,避免陈旧弹幕在切房/断流后继续飞出
        danmuShootScheduler.reset()
        danmakuTranslationPipeline.reset()
    }

    private func updateDanmakuStatus(_ status: DanmakuConnectionStatus?, issue: String? = nil) {
        danmakuStatusTask?.cancel()
        danmakuStatusTask = nil
        danmakuConnectionStatus = status
        danmakuConnectionIssue = nil
        guard let duration = status?.visibleDuration else { return }
        danmakuStatusTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.danmakuConnectionIssue = issue
            self.danmakuConnectionStatus = nil
            self.danmakuStatusTask = nil
        }
    }

    @MainActor
    func suspendDanmakuTranslationForBackground() {
        interruptPlaybackDiagnostics()
        isDanmakuTranslationSuspended = true
        danmakuTranslationPipeline.reset()
    }

    @MainActor
    func resumeDanmakuTranslationAfterBackground() {
        guard !playbackDiagnosticsEnded else { return }
        playbackDiagnosticsSuspended = false
        isDanmakuTranslationSuspended = false
    }

    /// 切换弹幕显示状态
    @MainActor
    func toggleDanmuDisplay() {
        guard supportsDanmu else { return }
        setDanmuDisplay(!danmuSettings.showDanmu)
    }

    /// 只切换弹幕显示，保留现有连接。
    @MainActor
    func setDanmuDisplay(_ enabled: Bool) {
        guard enabled != danmuSettings.showDanmu else { return }
        danmuSettings.showDanmu = enabled
        if enabled {
            danmuCoordinator.play()
        } else {
            danmuCoordinator.clear()
        }
    }
}

// MARK: - WebSocketConnectionDelegate
extension RoomInfoViewModel: WebSocketConnectionDelegate {
    func webSocketDidConnect() {
        updateDanmakuStatus(.connected)
        Logger.info("弹幕服务已连接", category: .danmu)
    }

    func webSocketDidDisconnect(error: Error?) {
        if let error {
            updateDanmakuStatus(.failed, issue: String(localized: "弹幕连接已断开。"))
            Logger.error(error, message: "弹幕服务断开", category: .danmu)
        } else {
            updateDanmakuStatus(nil)
        }
    }

    func webSocketIsReconnecting(attempt: Int, maxAttempts: Int) {
        guard attempt == 1 else { return }
        updateDanmakuStatus(.reconnecting, issue: String(localized: "弹幕正在尝试重新连接。"))
    }

    func webSocketDidReceiveMessage(_ message: DanmakuDisplayMessage) {
        // 屏蔽词作用于 text:图片弹幕的 text 是降级文案,语义与纯文本弹幕一致
        let originalText = message.text
        let blockVersion = danmuSettings.blockedKeywordsVersion
        guard !danmuSettings.shouldBlockDanmu(originalText) else { return }
        if isDanmakuTranslationSuspended {
            deliverDanmakuMessage(message)
            return
        }
        danmakuTranslationPipeline.enqueue(message) { [weak self] translatedMessage in
            guard let self else { return }
            if blockVersion != self.danmuSettings.blockedKeywordsVersion {
                guard !self.danmuSettings.shouldBlockDanmu(originalText) else { return }
            }
            self.deliverDanmakuMessage(translatedMessage)
        }
    }

    @MainActor
    private func deliverDanmakuMessage(_ message: DanmakuDisplayMessage) {
        // 发射到屏幕弹幕（飞过效果）— §6.2 经去突发调度器摊开发射
        if danmuSettings.showDanmu {
            let showColorDanmu = danmuSettings.showColorDanmu
            let alpha = danmuSettings.danmuAlpha
            let font = CGFloat(danmuSettings.danmuFontSize)
            danmuShootScheduler.enqueue { [danmuCoordinator] in
                danmuCoordinator.shoot(message, showColorDanmu: showColorDanmu, alpha: alpha, font: font)
            }
        }
    }
}
