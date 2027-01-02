import SwiftUI
import AngelLiveCore

#if canImport(KSPlayer)
import KSPlayer
import KSPlayerUI

@MainActor
private struct LiveSubtitleOverlayModifier: ViewModifier {
    private static let preparingStatusMessage = "正在开启字幕…"

    @ObservedObject var coordinator: KSVideoPlayer.Coordinator
    let playback: LiveSubtitlePlaybackState
    let playbackIdentity: String
    let bottomPadding: CGFloat

    @Bindable private var translationSettings = RoomTranslationSettings.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var session: LiveSubtitleSession?
    @State private var sessionIdentity: String?
    @State private var translation = LiveSubtitleTranslationPipeline()
    @State private var transientStatusMessage: String?
    @State private var lastPresentedStatusMessage: String?
    @State private var hasPresentedTranslationFailureHint = false
    @State private var translationFailureStatusMessage: String?
    @State private var statusGeneration = UUID()
    @State private var statusTask: Task<Void, Never>?

    private var taskIdentity: String {
        let playerIdentity = coordinator.playerLayer.map {
            "\(ObjectIdentifier($0))|\(ObjectIdentifier($0.player))|\(ObjectIdentifier($0.options))"
        } ?? "no-player"
        return "\(playback.activationID)|\(playbackIdentity)|\(playerIdentity)|\(isPlayerReady)|\(scenePhase)"
    }

    private var isPlayerReady: Bool {
        coordinator.playerLayer?.player.isReadyToPlay ?? false
    }

    private var isDownloadingResources: Bool {
        playback.isEnabled && (playback.phase == .downloadingModel || playback.phase == .downloadingSpeechResources)
    }

    private var visibleStatusMessage: String? {
        if isDownloadingResources {
            let message = playback.statusMessage ?? "正在下载字幕所需文件…"
            if let progress = playback.downloadProgress, progress.isFinite {
                return "\(message) \(Int(min(max(progress, 0), 1) * 100))%"
            }
            return message
        }
        return transientStatusMessage
    }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                VStack(spacing: 6) {
                    if let visibleStatusMessage {
                        Text(visibleStatusMessage)
                            .font(.caption)
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .padding(.horizontal, 16)
                    }

                    subtitleBubble
                }
                .padding(.bottom, bottomPadding)
                .frame(maxWidth: .infinity, alignment: .center)
                .allowsHitTesting(false)
            }
            .task(id: taskIdentity) {
                translation.reset()
                session?.stop()
                session = nil
                sessionIdentity = nil
                clearTransientStatus()
                lastPresentedStatusMessage = nil
                hasPresentedTranslationFailureHint = false
                translationFailureStatusMessage = nil
                guard playback.isEnabled, scenePhase == .active else { return }
                let activationID = playback.activationID
                let sourceLanguage = playback.phase == .preparing ? playback.sourceLanguage : nil
                let resourcePreparation = playback.phase == .preparing ? playback.resourcePreparation : nil

                showKnownTranslationFailureIfNeeded()
                guard
                    let layer = coordinator.playerLayer,
                    layer.player.isReadyToPlay
                else { return }

                if !hasPresentedTranslationFailureHint {
                    showTransientStatus(Self.preparingStatusMessage)
                }
                let activeSession = LiveSubtitleSession()
                activeSession.onClear = { [translation] in translation.reset() }
                let activeIdentity = taskIdentity
                sessionIdentity = activeIdentity
                session = activeSession
                await activeSession.run(
                    layer: layer,
                    sourceLanguage: sourceLanguage,
                    resourcePreparation: resourcePreparation
                ) { update in
                    guard !Task.isCancelled,
                          session === activeSession,
                          sessionIdentity == activeIdentity,
                          taskIdentity == activeIdentity,
                          playback.apply(update, activationID: activationID)
                    else { return }
                    showTransientStatus(update.message)
                }
                guard !Task.isCancelled,
                      session === activeSession,
                      sessionIdentity == activeIdentity,
                      taskIdentity == activeIdentity
                else { return }
                if let message = activeSession.statusMessage {
                    showTransientStatus(message)
                }
            }
            .task(id: playback.compatibilityRequest) {
                guard sessionIdentity == taskIdentity, scenePhase == .active, playback.isEnabled,
                      playback.phase == .compatiblePlayerRequired,
                      playback.compatibilityRequest == playback.activationID else { return }
                let request = playback.compatibilityRequest
                await session?.confirmCompatiblePlayer()
                if playback.compatibilityRequest == request { _ = playback.consumeCompatibilityRequest() }
            }
            .onChange(of: session?.statusMessage) { _, message in
                guard sessionIdentity == taskIdentity else { return }
                showTransientStatus(message)
            }
            .onChange(of: session?.cue) { _, cue in
                synchronizeTranslationWithCurrentSpeech()
                if sessionIdentity == taskIdentity, cue != nil { clearPreparationHint() }
            }
            .onChange(of: taskIdentity) { _, next in
                guard sessionIdentity != next else { return }
                session?.stop()
                translation.reset()
            }
            .onChange(of: playback.sourceLanguage) { _, _ in
                guard sessionIdentity == taskIdentity else { return }
                translation.reset()
                clearTranslationFailureHint()
                showKnownTranslationFailureIfNeeded()
                synchronizeTranslationWithCurrentSpeech()
            }
            .onChange(of: translationSettings.revision) { _, _ in
                clearTranslationFailureHint()
                translation.reset()
                showKnownTranslationFailureIfNeeded()
                synchronizeTranslationWithCurrentSpeech()
            }
            .onChange(of: translation.text) { _, text in
                guard
                    sessionIdentity == taskIdentity,
                    !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    translation.errorMessage == nil
                else { return }
                clearTranslationFailureHint()
            }
            .onChange(of: translation.lastError) { _, error in
                guard sessionIdentity == taskIdentity, let error else { return }
                showTranslationFailureHint(error)
            }
            .onDisappear {
                clearTransientStatus()
                lastPresentedStatusMessage = nil
                hasPresentedTranslationFailureHint = false
                translationFailureStatusMessage = nil
                session?.stop()
                session = nil
                sessionIdentity = nil
                translation.reset()
            }
    }

    @ViewBuilder
    private var subtitleBubble: some View {
        if playback.isEnabled, scenePhase == .active, sessionIdentity == taskIdentity,
           let cue = session?.cue {
            let lines = translation.lines(for: cue, bilingual: LiveSubtitleSettings.shared.bilingualDisplayEnabled)
            VStack(spacing: 2) {
                if lines.count == 2 {
                    Text(verbatim: cue.original)
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                }
                Text(verbatim: lines.last ?? cue.original)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.white)
                    .lineLimit(lines.count == 2 ? 1 : 2)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 16)
        }
    }

    private func synchronizeTranslationWithCurrentSpeech() {
        guard playback.isEnabled, scenePhase == .active, sessionIdentity == taskIdentity,
              let sourceLanguage = playback.sourceLanguage, let cue = session?.cue else {
            translation.reset()
            return
        }

        translation.enqueue(
            cue.original, sourceLanguage: sourceLanguage, segmentID: cue.segmentID,
            isFinal: cue.isFinal, cueRevision: cue.revision
        )
    }

    private func showTransientStatus(_ message: String?) {
        let trimmedMessage = message?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmedMessage, !trimmedMessage.isEmpty else { return }
        guard lastPresentedStatusMessage != trimmedMessage else { return }
        statusTask?.cancel()

        let generation = UUID()
        statusGeneration = generation
        lastPresentedStatusMessage = trimmedMessage
        transientStatusMessage = trimmedMessage
        statusTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: 4_000_000_000)
            } catch {
                return
            }
            guard statusGeneration == generation else { return }
            transientStatusMessage = nil
            statusTask = nil
        }
    }

    private func showKnownTranslationFailureIfNeeded() {
        guard let sourceLanguage = playback.sourceLanguage, scenePhase == .active,
              let error = translation.availabilityError(sourceLanguage: sourceLanguage)
        else { return }
        showTranslationFailureHint(error)
    }

    private func showTranslationFailureHint(_ error: RoomTranslationError) {
        guard playback.isEnabled else { return }
        guard !hasPresentedTranslationFailureHint else { return }
        hasPresentedTranslationFailureHint = true
        let engine = translationSettings.engine == .llm ? "大模型翻译" : "系统翻译"
        let reason: String
        switch error {
        case .cloudConfigurationRequired, .invalidBaseURL, .invalidModel:
            reason = "请检查大模型配置"
        case .apiKeyRequired:
            reason = "请先保存 API Key"
        case .authentication:
            reason = "API Key 无效"
        case .secureStorage:
            reason = "无法读取 API Key"
        case .rateLimited:
            reason = "请求过于频繁"
        case .languageResourcesRequired:
            reason = "请先下载翻译语言包"
        case .appleTranslationUnsupported:
            reason = "当前系统不支持"
        case .simulatorUnsupported:
            reason = "模拟器不支持"
        case .unsupportedSourceLanguage:
            reason = "暂不支持这种语言"
        case .invalidResponse:
            reason = "服务返回结果无效"
        case .busy:
            reason = "服务繁忙，请稍后重试"
        case .unavailable, .serviceUnavailable:
            reason = "服务暂不可用"
        }
        let recovery = error.recommendsLLMFallback(for: translationSettings.engine)
            ? "请在“翻译与字幕”配置大模型翻译。"
            : "暂时显示原文字幕。"
        let message = "\(engine)：\(reason)。\n\(recovery)"
        translationFailureStatusMessage = message
        showTransientStatus(message)
    }

    private func clearTranslationFailureHint() {
        hasPresentedTranslationFailureHint = false
        guard let message = translationFailureStatusMessage else { return }
        if transientStatusMessage == message {
            clearTransientStatus()
        }
        if lastPresentedStatusMessage == message {
            lastPresentedStatusMessage = nil
        }
        translationFailureStatusMessage = nil
    }

    private func clearPreparationHint() {
        guard transientStatusMessage == Self.preparingStatusMessage else { return }
        clearTransientStatus()
        if lastPresentedStatusMessage == Self.preparingStatusMessage {
            lastPresentedStatusMessage = nil
        }
    }

    private func clearTransientStatus() {
        statusGeneration = UUID()
        statusTask?.cancel()
        statusTask = nil
        transientStatusMessage = nil
    }
}

public extension View {
    /// Shows on-device speech text on the video surface without intercepting player controls.
    @MainActor
    func liveSubtitleOverlay(
        coordinator: KSVideoPlayer.Coordinator,
        playback: LiveSubtitlePlaybackState,
        playbackIdentity: String,
        bottomPadding: CGFloat = 16
    ) -> some View {
        modifier(
            LiveSubtitleOverlayModifier(
                coordinator: coordinator,
                playback: playback,
                playbackIdentity: playbackIdentity,
                bottomPadding: bottomPadding
            )
        )
    }
}
#endif
