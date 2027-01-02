import Foundation
import AngelLiveCore
import AngelLiveDependencies

extension LiveModel {
    /// A bookmark title is private input. Keep only the platform in playback diagnostics.
    var playbackDiagnosticRoom: LiveModel {
        guard isDirectStreamRoom else { return self }
        return LiveModel(userName: "", roomTitle: "", roomCover: "", userHeadImg: "",
                         liveType: liveType, liveState: nil, userId: "", roomId: "", liveWatchedCount: nil)
    }
}

/// 播放器显示状态
enum PlayerDisplayState {
    case loading
    case playing
    case error
    case streamerOffline  // 主播已下播
}

extension RoomInfoViewModel {
    var currentRoom: LiveModel { sourceSession.currentRoom }
    var currentPlayURL: URL? { sourceSession.currentPlayURL }
    var currentRoomPlayArgs: [LiveQualityModel]? { sourceSession.playArgs }
    var currentPlayQualityString: String { sourceSession.currentPlayURLTitle }
    var currentCdnIndex: Int { sourceSession.currentCDNIndex }
    var currentQualityIndex: Int { sourceSession.currentQualityIndex }
    var currentVideoFraming: LivePlaybackVideoFraming? { sourceSession.currentQuality?.playbackHints?.videoFraming }
    var isLoading: Bool { sourceSession.isLoading }
    var playError: Error? { sourceSession.playbackError }
    var playErrorMessage: String? { playError?.liveParseMessage }
    var displayState: PlayerDisplayState {
        if sourceSession.isLiveEnded { return .streamerOffline }
        if playError != nil { return .error }
        return currentPlayURL == nil ? .loading : .playing
    }

    // A locked quality opens the sheet directly. A terminal error offers the login button.
    var pendingLoginRequest: AuthenticationRecoveryRequest? {
        playError == nil ? sourceSession.authenticationRecovery : nil
    }
    var lockedQualityNotice: String? { sourceSession.lockedQualityNotice }
    func clearQualityNotice() { sourceSession.clearQualityNotice() }

    var loginPluginID: String? {
        guard !currentRoom.isDirectStreamRoom, !PlaylistPlatformIdentity.isPlaylist(currentRoom.liveType) else { return nil }
        return SandboxPluginCatalog.platform(for: currentRoom.liveType)?.pluginId
    }

    func loginRequestForPlaybackError() -> AuthenticationRecoveryRequest? {
        if let request = sourceSession.authenticationRecovery {
            clearQualityNotice()
            return request
        }
        guard playError?.showsLoginAction == true, let loginPluginID else { return nil }
        return AuthenticationRecoveryRequest(pluginIDs: [loginPluginID])
    }

    var canUseAirPlay: Bool { isHLSStream && !hasCompanionAudio }
    var showsQualitySelection: Bool {
        guard currentRoom.isDirectStreamRoom else { return true }
        guard let lines = currentRoomPlayArgs else { return false }
        return lines.count > 1 || lines.contains { $0.qualitys.count > 1 }
    }

    /// DLNA 接受电视可直接访问的媒体 URL，不复用 AirPlay 的 HLS 布尔值。
    var dlnaCastResource: DLNAMediaResource? {
        guard !hasCompanionAudio, let url = currentPlayURL else {
            return nil
        }

        let quality = sourceSession.currentQuality
        let format = quality.map { RoomPlaybackResolver.streamFormat(for: $0) } ?? .unknown
        let isLive = quality?.playbackHints?.isLive ?? (format != .hlsVod)
        let result = CastCompatibilityEvaluator.resource(
            url: url,
            title: currentRoom.roomTitle,
            streamFormat: format,
            isLive: isLive,
            headers: quality?.headers,
            userAgent: quality?.userAgent,
            // Header-dependent sources are served through the phone-side DLNA proxy.
            allowsHeaderDependentSource: true
        )
        return try? result.get()
    }

    var selectedPlayerKernel: PlayerKernel { PlayerSettingModel().playerKernel }

    var startupStage: PlaybackStartupStage { playbackDiagnostics.startupStage }
    var recoveryNotice: PlaybackRecoveryNotice? { playbackDiagnostics.recoveryNotice }
    var hasObservedPlaybackProgress: Bool { playbackDiagnostics.hasCurrentSourceProgress }

    func hasPlaybackProgress(for layerURL: URL?) -> Bool {
        guard let currentPlayURL, layerURL == currentPlayURL else { return false }
        return hasObservedPlaybackProgress
    }

    // The source session stages both resolution and preparation. Only a committed assignment
    // may disconnect chat or replace the room shown to the navigation transition.
    func switchRoom(to room: LiveModel) async throws {
        guard !playbackDiagnosticsEnded, !Task.isCancelled else { throw CancellationError() }
        guard room != currentRoom else {
            sourceSession.switchRoom(room)
            rebindRetainedMedia()
            return
        }
        statusCheckTask?.cancel()
        previewSession.suspend()
        switchFailure = nil
        let operationID = SupportDiagnosticsService.shared.recordAction(
            .openedRoom, context: SupportDiagnosticActionContext.room(
                room.playbackDiagnosticRoom, additional: ["switchRoom": "true"]
            )
        )
        let task = SupportDiagnosticContext.$operationID.withValue(operationID) {
            sourceSession.switchRoom(room)
        }
        guard let task else { throw CancellationError() }
        monitorRetainedMedia(during: task)
        let request = sourceSession.requestGeneration
        let selection = sourceSession.selectionGeneration
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard request == sourceSession.requestGeneration, selection == sourceSession.selectionGeneration,
              !playbackDiagnosticsEnded else { throw CancellationError() }
        guard currentRoom == room else {
            if let switchFailure, !task.isCancelled, !Task.isCancelled { throw switchFailure }
            throw CancellationError()
        }
        try Task.checkCancellation()
    }

    enum PlaybackSelectionOrigin: String {
        case automatic
        case user
    }

    // Recovery uses the session's automatic selection policy, without presenting a login sheet.
    func changePlayUrl(cdnIndex: Int, urlIndex: Int) {
        guard let callbackFence, accepts(callbackFence) else { return }
        changePlayUrl(cdnIndex: cdnIndex, urlIndex: urlIndex, selectionOrigin: .automatic)
    }

    func changePlayUrl(cdnIndex: Int, urlIndex: Int, selectionOrigin: PlaybackSelectionOrigin) {
        guard !playbackDiagnosticsEnded, let args = currentRoomPlayArgs else { return }
        let previousSelection = sourceSession.selectionGeneration
        let operationID: UUID?
        if currentCdnIndex != cdnIndex || currentQualityIndex != urlIndex,
           let selection = RoomPlaybackResolver.selection(in: args, cdnIndex: cdnIndex, qualityIndex: urlIndex),
           !RoomPlaybackResolver.isLocked(selection.quality) {
            operationID = recordSelection(currentCdnIndex != cdnIndex ? .selectedLine : .selectedQuality,
                                          line: args[cdnIndex], selection: selection, origin: selectionOrigin)
        } else {
            operationID = nil
        }
        let task = SupportDiagnosticContext.$operationID.withValue(operationID) {
            switch selectionOrigin {
            case .user:
                sourceSession.selectQuality(cdnIndex: cdnIndex, qualityIndex: urlIndex)
            case .automatic:
                sourceSession.applyResolvedPlayArgs(args, preferredSelection: (cdnIndex, urlIndex))
            }
        }
        // Invalid or locked taps do not interrupt the mounted player or an outstanding request.
        guard previousSelection != sourceSession.selectionGeneration else { return }
        statusCheckTask?.cancel()
        if isLoading { playbackDiagnostics.interruptStartup() }
        monitorRetainedMedia(during: task)
    }

    @discardableResult
    func recordSelection(
        _ action: SupportDiagnosticAction,
        line: LiveQualityModel,
        selection: RoomPlaybackSelection,
        origin: PlaybackSelectionOrigin
    ) -> UUID? {
        SupportDiagnosticsService.shared.recordAction(
            action,
            context: SupportDiagnosticActionContext.selection(
                room: currentRoom.playbackDiagnosticRoom,
                lineIndex: selection.cdnIndex,
                lineName: line.displayName ?? line.cdn,
                qualityIndex: selection.qualityIndex,
                qualityName: selection.quality.title,
                playerKernel: playerOption?.playerTypes.first.map(playerTypeName(for:)),
                additional: ["selection": origin.rawValue]
            )
        )
    }

    func playerTypeName(for playerType: MediaPlayerProtocol.Type) -> String {
        String(describing: playerType)
            .replacingOccurrences(of: "AngelLiveDependencies.", with: "")
            .replacingOccurrences(of: "KSPlayer.", with: "")
    }
}
