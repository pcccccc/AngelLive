import Foundation
import Observation

/// One player owns one session. The host drives the engine and reports its callbacks
/// with the fence captured when the corresponding media was assigned.
@MainActor @Observable
public final class RoomSourceSession {
    public enum LiveReconnectPolicy: Sendable, Equatable {
        case playerManaged
        case applicationManaged
    }

    public struct Configuration {
        public var clearsMediaImmediatelyOnSwitch: Bool
        public var liveReconnectPolicy: LiveReconnectPolicy
        public var defaultPlaybackQuality: DefaultPlaybackQuality
        /// Also called for a same-URL reopen, which cannot be inferred from URL changes.
        public var onSourceAssigned: @MainActor (LiveQualityDetail, URL, LiveReconnectPolicy) -> Void
        /// A staged switch or a silent refresh can fail while the old media keeps playing.
        public var onSourceFailure: @MainActor (LiveModel, any Error) -> Void

        public init(
            clearsMediaImmediatelyOnSwitch: Bool = false,
            liveReconnectPolicy: LiveReconnectPolicy = .playerManaged,
            defaultPlaybackQuality: DefaultPlaybackQuality = PlayerSettingModel().defaultPlaybackQuality,
            onSourceAssigned: @escaping @MainActor (LiveQualityDetail, URL, LiveReconnectPolicy) -> Void = { _, _, _ in },
            onSourceFailure: @escaping @MainActor (LiveModel, any Error) -> Void = { _, _ in }
        ) {
            self.clearsMediaImmediatelyOnSwitch = clearsMediaImmediatelyOnSwitch
            self.liveReconnectPolicy = liveReconnectPolicy
            self.defaultPlaybackQuality = defaultPlaybackQuality
            self.onSourceAssigned = onSourceAssigned
            self.onSourceFailure = onSourceFailure
        }
    }

    public private(set) var currentRoom: LiveModel
    public private(set) var playArgs: [LiveQualityModel]?
    private var selectedIndices: Indices?
    public var currentCDNIndex: Int { selectedIndices?.cdnIndex ?? 0 }
    public var currentQualityIndex: Int { selectedIndices?.qualityIndex ?? 0 }
    public private(set) var currentPlayURL: URL?
    public private(set) var currentPlayURLTitle = String(localized: "清晰度")
    /// A refreshed quality can differ from the entry in the menu.
    public private(set) var currentQuality: LiveQualityDetail?
    public private(set) var isLoading = false
    public private(set) var isLiveEnded = false
    public private(set) var playbackError: (any Error)?
    public private(set) var authenticationRecovery: AuthenticationRecoveryRequest?
    public private(set) var lockedQualityNotice: String?
    public private(set) var requestGeneration = UUID()
    public private(set) var selectionGeneration = UUID()
    public var callbackFence: PlaybackCallbackFence {
        PlaybackCallbackFence(room: currentRoom, requestGeneration: requestGeneration,
                              selectionGeneration: selectionGeneration)
    }

    public typealias ResolvePlayArgs = @MainActor (LiveModel) async throws -> [LiveQualityModel]
    public typealias PrepareQuality = @MainActor (LiveModel, LiveQualityModel, LiveQualityDetail) async throws -> LiveQualityDetail
    private typealias Indices = (cdnIndex: Int, qualityIndex: Int)
    private typealias Candidate = (args: [LiveQualityModel], selection: RoomPlaybackSelection)

    private let configuration: Configuration
    private let recoveryCoordinator: PlaybackRecoveryCoordinator?
    private let platformForLiveType: @MainActor (LiveType) -> LiveParseJSPlatform?
    private let resolve: @MainActor (LiveModel, Bool) async throws -> ([LiveQualityModel], Int)
    private let prepare: PrepareQuality
    private let markPlaybackStarted: @MainActor (String) async -> Void
    @ObservationIgnored private var activeRequest: (room: LiveModel, task: Task<Void, Never>)?
    @ObservationIgnored private var markedPlaybackStarted = false
    @ObservationIgnored private var tornDown = false

    public init(
        room: LiveModel,
        configuration: Configuration = .init(),
        recoveryCoordinator: PlaybackRecoveryCoordinator? = nil,
        platformForLiveType: @escaping @MainActor (LiveType) -> LiveParseJSPlatform? = SandboxPluginCatalog.platform(for:),
        resolvePlayArgs: ResolvePlayArgs? = nil,
        prepareQuality: PrepareQuality? = nil,
        markPlaybackStarted: @escaping @MainActor (String) async -> Void = {
            await DirectStreamPlatformService.shared.markPlaybackStarted(roomId: $0)
        }
    ) {
        currentRoom = room
        self.configuration = configuration
        self.recoveryCoordinator = recoveryCoordinator
        self.platformForLiveType = platformForLiveType
        self.markPlaybackStarted = markPlaybackStarted
        resolve = { room, usePreference in
            if let resolvePlayArgs { return (try await resolvePlayArgs(room), 0) }
            guard let platform = platformForLiveType(room.liveType) else { throw SourceError.unsupported }
            let args = try await LiveParseJSPlatformManager.getPlayArgs(
                platform: platform, roomId: room.roomId, userId: room.userId
            )
            try Task.checkCancellation()
            let preferred = usePreference
                ? await CDNPreferenceStore.shared.preferredIndex(in: args, pluginID: platform.pluginId) : nil
            return (args, preferred ?? 0)
        }
        prepare = prepareQuality ?? { room, cdn, quality in
            guard let platform = platformForLiveType(room.liveType) else { throw SourceError.unsupported }
            return try await RoomPlaybackPreparer.prepare(
                roomId: room.roomId, cdn: cdn, quality: quality, plugin: platform
            )
        }
    }

    isolated deinit {
        activeRequest?.task.cancel()
        recoveryCoordinator?.stop()
    }

    public func accepts(_ fence: PlaybackCallbackFence) -> Bool {
        fence.accepts(current: callbackFence, ended: tornDown, cancelled: Task.isCancelled)
    }

    @discardableResult
    public func beginInitialLoad() -> Task<Void, Never>? {
        guard !tornDown, activeRequest == nil, currentPlayURL == nil else { return nil }
        return load(currentRoom, preferred: nil)
    }

    @discardableResult
    public func switchRoom(_ room: LiveModel) -> Task<Void, Never>? {
        guard !tornDown else { return nil }
        guard room != currentRoom else {
            if let activeRequest, activeRequest.room != currentRoom { cancelActiveRequests() }
            return nil
        }
        return load(room, preferred: nil)
    }

    @discardableResult
    public func refreshCurrentRoom(preservingSelection: Bool = true) -> Task<Void, Never>? {
        guard !tornDown else { return nil }
        return load(currentRoom, preferred: preservingSelection ? selectedIndices : nil)
    }

    /// An explicit retry must rearm even a terminal recovery episode for this same room.
    @discardableResult
    public func beginManualRetry() -> Task<Void, Never>? {
        guard !tornDown else { return nil }
        return load(currentRoom, preferred: selectedIndices, retry: true)
    }

    @discardableResult
    public func selectQuality(cdnIndex: Int, qualityIndex: Int) -> Task<Void, Never>? {
        guard !tornDown, let playArgs,
              let selection = RoomPlaybackResolver.selection(
                in: playArgs, cdnIndex: cdnIndex, qualityIndex: qualityIndex
              ) else { return nil }
        clearQualityNotice()
        if let action = RoomPlaybackResolver.lockAction(for: selection.quality) {
            switch action {
            case .requestLogin(let message):
                authenticationRecovery = authenticationRequest()
                if authenticationRecovery == nil { lockedQualityNotice = message }
            case .showMessage(let message):
                lockedQualityNotice = message
            }
            return nil
        }
        invalidateRequest(newLoad: false)
        return apply((playArgs, selection))
    }

    @discardableResult
    public func applyResolvedPlayArgs(
        _ playArgs: [LiveQualityModel], preferredSelection: (cdn: Int, quality: Int)? = nil
    ) -> Task<Void, Never>? {
        guard !tornDown else { return nil }
        invalidateRequest(newLoad: false)
        let indices = RoomPlaybackResolver.clampedSelection(
            in: playArgs, preferredCdnIndex: preferredSelection?.cdn ?? 0,
            preferredQualityIndex: preferredSelection?.quality ?? 0
        )
        guard let selection = Self.selection(in: playArgs, preferred: indices) else {
            fail(SourceError.unavailable, room: currentRoom, silent: false)
            return nil
        }
        return apply((playArgs, selection))
    }

    public func clearQualityNotice() {
        authenticationRecovery = nil
        lockedQualityNotice = nil
    }

    /// Call only after the host has observed the playback clock advancing.
    public func markPlaybackStartedIfNeeded() async {
        guard !tornDown, !Task.isCancelled, !markedPlaybackStarted, currentPlayURL != nil,
              DirectStreamPlatformIdentity.isDirectStream(currentRoom.liveType) else { return }
        markedPlaybackStarted = true
        await markPlaybackStarted(currentRoom.roomId)
    }

    public func reportPlaybackFailure(_ error: any Error, for fence: PlaybackCallbackFence) {
        guard fence.allowsErrorPresentation(current: callbackFence, ended: tornDown,
                                            cancelled: Task.isCancelled, recovering: isRecovering) else { return }
        isLiveEnded = error.isNotLive
        playbackError = isLiveEnded ? nil : error
        lockedQualityNotice = nil
        authenticationRecovery = error.isAuthRequired ? authenticationRequest(pluginIDs: error.authRequiredPluginIDs) : nil
    }

    public func cancelActiveRequests() {
        invalidateRequest(newLoad: true)
    }

    public func teardown() {
        guard !tornDown else { return }
        tornDown = true
        cancelActiveRequests()
        recoveryCoordinator?.stop()
        clearMedia()
        clearQualityNotice()
    }

    private var isRecovering: Bool {
        if case .recovering = recoveryCoordinator?.phase { return true }
        return false
    }

    private func authenticationRequest(pluginIDs: [String] = []) -> AuthenticationRecoveryRequest? {
        let type = currentRoom.liveType
        guard !DirectStreamPlatformIdentity.isDirectStream(type), !PlaylistPlatformIdentity.isPlaylist(type) else { return nil }
        if !pluginIDs.isEmpty { return AuthenticationRecoveryRequest(pluginIDs: pluginIDs) }
        guard let platform = platformForLiveType(type), !platform.isHostProvided else { return nil }
        return AuthenticationRecoveryRequest(pluginIDs: [platform.pluginId])
    }

    private func invalidateRequest(newLoad: Bool) {
        activeRequest?.task.cancel()
        activeRequest = nil
        isLoading = false
        if newLoad { requestGeneration = UUID() }
        selectionGeneration = UUID()
    }

    private func clearMedia(preservingSelection: Bool = false) {
        playArgs = nil
        currentPlayURL = nil
        currentQuality = nil
        currentPlayURLTitle = String(localized: "清晰度")
        if !preservingSelection { selectedIndices = nil }
    }

    private func enterRoom(_ room: LiveModel) {
        currentRoom = room
        markedPlaybackStarted = false
        recoveryCoordinator?.episodeChanged(streamKey: requestGeneration.uuidString)
    }

    private func load(_ room: LiveModel, preferred: Indices?, retry: Bool = false) -> Task<Void, Never> {
        invalidateRequest(newLoad: true)
        clearQualityNotice()
        if room != currentRoom, configuration.clearsMediaImmediatelyOnSwitch {
            clearMedia()
            enterRoom(room)
        } else if retry {
            clearMedia(preservingSelection: true)
            recoveryCoordinator?.episodeChanged(streamKey: requestGeneration.uuidString)
        }
        let silent = currentPlayURL != nil && playbackError == nil && !isLiveEnded
        if room == currentRoom {
            playbackError = nil
            isLiveEnded = false
        }
        let preference = configuration.defaultPlaybackQuality
        return launch(for: room, silent: silent) { [resolve] in
            let (args, cdn) = try await resolve(room, preferred == nil)
            try Task.checkCancellation()
            let indices = preferred ?? RoomPlaybackResolver.initialSelection(
                in: args, preferredCdnIndex: cdn, preference: preference
            )
            guard let selection = Self.selection(in: args, preferred: indices) else { throw SourceError.unavailable }
            return (args, selection)
        }
    }

    private static func selection(in args: [LiveQualityModel], preferred: Indices) -> RoomPlaybackSelection? {
        let indices = RoomPlaybackResolver.automaticSelection(
            in: args, preferredCdnIndex: preferred.cdnIndex, preferredQualityIndex: preferred.qualityIndex
        )
        return RoomPlaybackResolver.selection(
            in: args, cdnIndex: indices.cdnIndex, qualityIndex: indices.qualityIndex
        ) ?? RoomPlaybackResolver.firstSelection(in: args, where: { !RoomPlaybackResolver.isLocked($0) })
          ?? RoomPlaybackResolver.firstSelection(in: args)
    }

    private func apply(_ candidate: Candidate) -> Task<Void, Never>? {
        if RoomPlaybackResolver.shouldRefreshPlaybackOnSelection(candidate.selection.quality, currentPlayURL: currentPlayURL) {
            return launch(for: currentRoom, silent: false) { candidate }
        }
        commit(candidate, quality: candidate.selection.quality, room: currentRoom, silent: false)
        return nil
    }

    /// Fetch and optional quality preparation share a single cancellation handle.
    private func launch(
        for room: LiveModel, silent: Bool, resolveCandidate: @escaping @MainActor () async throws -> Candidate
    ) -> Task<Void, Never> {
        let fence = callbackFence
        let staging = room != currentRoom
        isLoading = !silent
        let task = Task { @MainActor [weak self, prepare, currentPlayURL] in
            let candidate: Candidate
            var quality: LiveQualityDetail
            do {
                try Task.checkCancellation()
                candidate = try await resolveCandidate()
                try Task.checkCancellation()
                quality = candidate.selection.quality
                let needsPreparation = staging
                    ? RoomPlaybackResolver.requiresRefreshOnSelect(quality)
                    : RoomPlaybackResolver.shouldRefreshPlaybackOnSelection(quality, currentPlayURL: currentPlayURL)
                if needsPreparation {
                    let cdn = candidate.args[candidate.selection.cdnIndex]
                    do {
                        quality = try await prepare(room, cdn, quality)
                    } catch {
                        // A staged switch must be fully prepared before replacing the current room.
                        guard !staging, !Task.isCancelled, !(error is CancellationError),
                              !error.showsLoginAction, !error.isNotLive,
                              RoomPlaybackResolver.playableURL(for: quality) != nil else { throw error }
                    }
                }
            } catch {
                guard let self, self.finishRequest(fence), !(error is CancellationError) else { return }
                self.fail(error, room: room, silent: silent)
                return
            }
            guard let self, self.finishRequest(fence) else { return }
            self.commit(candidate, quality: quality, room: room, silent: silent)
        }
        activeRequest = (room, task)
        return task
    }

    private func finishRequest(_ fence: PlaybackCallbackFence) -> Bool {
        guard fence == callbackFence else { return false }
        activeRequest = nil
        isLoading = false
        return accepts(fence)
    }

    private func commit(_ candidate: Candidate, quality: LiveQualityDetail, room: LiveModel, silent: Bool) {
        let plan = RoomPlaybackResolver.resolvePlan(selectedQuality: quality)
        guard let url = plan.overrideURL ?? RoomPlaybackResolver.playableURL(for: quality) else {
            fail(SourceError.unavailable, room: room, silent: silent)
            return
        }
        if room != currentRoom {
            enterRoom(room)
        } else if currentPlayURL == nil {
            recoveryCoordinator?.episodeChanged(streamKey: requestGeneration.uuidString)
        }
        playArgs = candidate.args
        selectedIndices = (candidate.selection.cdnIndex, candidate.selection.qualityIndex)
        currentQuality = quality
        currentPlayURLTitle = plan.overrideTitle ?? PlaybackDisplay.qualityTitle(quality, in: candidate.args)
        currentPlayURL = url
        playbackError = nil
        isLiveEnded = false
        clearQualityNotice()
        recoveryCoordinator?.playbackConfigured(isLive: plan.isLive)
        recoveryCoordinator?.urlChanged(url)
        configuration.onSourceAssigned(quality, url, configuration.liveReconnectPolicy)
    }

    private func fail(_ error: any Error, room: LiveModel, silent: Bool) {
        if room == currentRoom, !silent {
            reportPlaybackFailure(error, for: callbackFence)
        }
        configuration.onSourceFailure(room, error)
    }

    private enum SourceError: LocalizedError {
        case unsupported
        case unavailable

        var errorDescription: String? {
            switch self {
            case .unsupported: "此直播间的来源暂不可用"
            case .unavailable: "暂无可用的播放源"
            }
        }
    }
}
