import Foundation
import AngelLiveCore
import AngelLiveDependencies

extension RoomInfoViewModel {
    var supportsDanmu: Bool {
        PlatformCapability.supports(.danmaku, for: currentRoom.liveType)
    }
    var showsInlineRoomSwitcher: Bool {
        currentRoom.isDirectStreamRoom && !supportsDanmu
    }

    /// 检查平台是否支持弹幕
    func platformSupportsDanmu() -> Bool {
        supportsDanmu
    }

    /// 添加系统消息到聊天列表
    @MainActor
    func addSystemMessage(_ message: String) {
        let systemMsg = ChatMessage(
            userName: "系统",
            message: message,
            isSystemMessage: true
        )
        appendDanmuMessage(systemMsg)
    }

    /// 获取弹幕连接信息并连接
    @MainActor
    func getDanmuInfo() {
        guard !playbackDiagnosticsEnded else { return }
        let supported = platformSupportsDanmu()
        guard supported || !currentRoom.isDirectStreamRoom else { return }
        if supported, !danmuConnectionIntent.request() { return }

        let room = currentRoom
        let result = danmakuSession.start(
            for: room, supported: supported, delegate: self,
            isCurrent: { [weak self] in self?.playbackDiagnosticsEnded == false && self?.currentRoom == room },
            onCancelled: { [weak self] in self?.updateDanmakuConnectionStatus(nil) }
        ) { [weak self] error in
            Logger.error(error, message: "获取弹幕连接失败", category: .danmu)
            self?.updateDanmakuConnectionStatus(
                .failed,
                reason: String(localized: "无法获取弹幕连接信息。请检查网络，或重新进入直播间。")
            )
        }
        switch result {
        case .started: updateDanmakuConnectionStatus(.connecting)
        case .unsupported: addSystemMessage("当前平台不支持查看弹幕/评论")
        case .alreadyActive: break
        }
    }

    /// 断开弹幕连接
    @MainActor
    func disconnectSocket(preservingIntent: Bool = false) {
        if !preservingIntent { danmuConnectionIntent.stop() }
        danmakuSession.disconnect()

        // §6.2 清空去突发缓冲,避免陈旧弹幕在切房/断流后继续飞出
        danmuShootScheduler.reset()
        danmakuTranslationPipeline.reset()
        cancelChatBatch(keepPending: preservingIntent)

        updateDanmakuConnectionStatus(nil)
    }

    /// 切换弹幕显示状态
    @MainActor
    func toggleDanmuDisplay() {
        guard supportsDanmu else { return }
        setDanmuDisplay(!danmuSettings.showDanmu)
    }

    /// 设置弹幕显示状态（仅控制浮动弹幕，不影响聊天区域）
    @MainActor
    func setDanmuDisplay(_ enabled: Bool) {
        guard enabled != danmuSettings.showDanmu else { return }
        danmuSettings.showDanmu = enabled
        if enabled {
            danmuCoordinator.play()
        } else {
            danmuCoordinator.clear()
        }
        // 注意：不断开 WebSocket，让底部聊天区域继续接收消息
    }

    /// 添加弹幕消息到聊天列表
    @MainActor
    func addDanmuMessage(
        text: String,
        userName: String = "观众",
        segments: [DanmakuDisplaySegment]? = nil
    ) {
        let message = ChatMessage(
            userName: userName,
            message: text,
            segments: segments
        )
        appendDanmuMessage(message)
    }
}

// MARK: - WebSocketConnectionDelegate
extension RoomInfoViewModel: WebSocketConnectionDelegate {
    func webSocketDidConnect() {
        updateDanmakuConnectionStatus(.connected)
        Logger.info("弹幕服务已连接", category: .danmu)
    }

    func webSocketDidDisconnect(error: Error?) {
        let reason: String
        switch (error as? URLError)?.code {
        case .notConnectedToInternet, .networkConnectionLost:
            reason = String(localized: "网络连接已断开。请检查网络。")
        case .timedOut:
            reason = String(localized: "弹幕连接超时。请检查网络，或重新进入直播间。")
        default:
            reason = String(localized: "弹幕服务已断开。可以重新进入直播间重试。")
        }
        updateDanmakuConnectionStatus(.failed, reason: reason)
        if let error {
            Logger.error(error, message: "弹幕服务断开", category: .danmu)
        }
    }

    func webSocketIsReconnecting(attempt: Int, maxAttempts: Int) {
        // The same reconnect cycle keeps its status or issue until a new event arrives.
        guard attempt == 1 else { return }
        updateDanmakuConnectionStatus(
            .reconnecting,
            reason: danmakuFailureReason ?? String(localized: "正在尝试恢复弹幕连接。")
        )
    }

    func webSocketDidReceiveMessage(_ message: DanmakuDisplayMessage) {
        danmakuTranslationPipeline.ingest(
            message,
            danmuSettings: danmuSettings,
            isTranslationSuspended: isDanmakuTranslationSuspended,
            onNativeTranslationFailure: { [weak self] _ in
                self?.addSystemMessage("原生翻译不可用，可在翻译与字幕设置中配置大模型。")
            }
        ) { [weak self] translatedMessage in
            self?.deliverDanmakuMessage(translatedMessage)
        }
    }

    @MainActor
    private func deliverDanmakuMessage(_ message: DanmakuDisplayMessage) {
        // 将弹幕消息添加到聊天列表（底部气泡）
        addDanmuMessage(
            text: message.text,
            userName: message.nickname,
            segments: message.segments
        )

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
