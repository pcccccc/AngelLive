import AVFoundation
import AngelLiveCore
import Foundation
import Observation
import Speech

#if canImport(KSPlayer)
import KSPlayer
#endif

@MainActor
@Observable
public final class LiveSubtitleSession {
    public private(set) var cue: LiveSubtitleCue?
    public var text: String { cue?.original ?? "" }
    public var segmentID: String? { cue?.segmentID }
    @ObservationIgnored private var timeline = LiveSubtitleTimeline()
    @ObservationIgnored private var runID = UUID()
    @ObservationIgnored private var needsRestart = false
    @ObservationIgnored var onClear: (@MainActor () -> Void)?
    public private(set) var statusMessage: String?

    @ObservationIgnored private var generation: UInt = 0
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var updateHandler: (@MainActor @Sendable (LiveSubtitleUpdate) -> Void)?
    @ObservationIgnored private var currentSourceLanguage: String?
    @ObservationIgnored private let languageDetectionResources: LiveLanguageDetectionResources
    #if canImport(KSPlayer)
    @ObservationIgnored private weak var attachedLayer: KSPlayerLayer?
    @ObservationIgnored private var endCapture: @MainActor () -> Void = {}
    @ObservationIgnored private var validSequence: @MainActor () -> Bool = { true }
    @ObservationIgnored private var compatibilityAction: (@MainActor () async -> Void)?
    #endif
    @ObservationIgnored private var lastResultInstant: ContinuousClock.Instant?

    public init() {
        languageDetectionResources = .shared
    }

    init(languageDetectionResources: LiveLanguageDetectionResources) {
        self.languageDetectionResources = languageDetectionResources
    }

    #if canImport(KSPlayer)
    public func run(
        layer: KSPlayerLayer,
        sourceLanguage: String? = nil,
        resourcePreparation: LiveSubtitleResourcePreparation? = nil,
        onUpdate: @escaping @MainActor @Sendable (LiveSubtitleUpdate) -> Void = { _ in }
    ) async {
        stop()
        let id = UUID()
        runID = id
        updateHandler = onUpdate
        attachedLayer = layer
        let initialPlayer = layer.player
        let initialOptions = layer.options
        (initialOptions as? PlayerOptions)?.subtitleSession = self
        var language = sourceLanguage
        var preparation = resourcePreparation
        repeat {
            needsRestart = false
            let currentGeneration = generation
            currentSourceLanguage = language
            publish(.preparing, message: "正在开启字幕…", generation: currentGeneration)
            let task = Task { [weak self, language, preparation] in
                guard let self else { return }
                while layer.player.playbackState == .seeking || !layer.player.isReadyToPlay {
                    guard layer.player === initialPlayer, layer.state != .error else { return }
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                }
                guard !Task.isCancelled, generation == currentGeneration,
                      layer.player === initialPlayer, layer.options === initialOptions else { return }
                await performRun(layer: layer, sourceLanguage: language, resourcePreparation: preparation,
                                 generation: currentGeneration)
            }
            runTask = task
            await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
            guard id == runID else { return }
            runTask = nil
            endCapture()
            language = nil
            preparation = nil
        } while needsRestart && !Task.isCancelled && layer.player === initialPlayer && layer.options === initialOptions
        if Task.isCancelled { stop() }
    }

    /// Called before a seek, engine fallback, item replacement or track change.
    func invalidatePlayback() {
        guard runTask != nil else { return }
        generation &+= 1
        needsRestart = true
        validSequence = { true }
        clearCue()
        runTask?.cancel()
        endCapture()
    }

    func confirmCompatiblePlayer() async {
        let action = compatibilityAction
        compatibilityAction = nil
        await action?()
    }
    #endif

    public func stop() {
        generation &+= 1
        runID = UUID()
        needsRestart = false
        clearCue()
        runTask?.cancel()
        runTask = nil
        #if canImport(KSPlayer)
        endCapture()
        validSequence = { true }
        if let options = attachedLayer?.options as? PlayerOptions, options.subtitleSession === self {
            options.subtitleSession = nil
        }
        attachedLayer = nil
        compatibilityAction = nil
        #endif
        statusMessage = nil
        currentSourceLanguage = nil
        updateHandler = nil
    }

    private func clearCue() {
        timeline.reset()
        cue = nil
        lastResultInstant = nil
        onClear?()
    }

    #if canImport(KSPlayer)
    private func performRun(
        layer: KSPlayerLayer,
        sourceLanguage: String?,
        resourcePreparation: LiveSubtitleResourcePreparation?,
        generation currentGeneration: UInt
    ) async {
        guard #available(iOS 26, macOS 26, tvOS 26, *) else {
            publish(.unavailable, message: LiveSubtitleUnavailableReason.systemVersion.message, generation: currentGeneration)
            return
        }
        guard SpeechTranscriber.isAvailable else {
            #if targetEnvironment(simulator)
            let reason = LiveSubtitleUnavailableReason.simulator
            #else
            let reason = LiveSubtitleUnavailableReason.speechUnavailable
            #endif
            publish(.unavailable, message: reason.message, generation: currentGeneration)
            return
        }

        let tap = PlayerAudioTap(layer: layer)
        endCapture = { [weak self] in
            tap.stop()
            self?.endCapture = {}
        }
        tap.onInvalidate = { [weak self] failure in
            guard let self else { return }
            if let failure, failure != .external {
                publish(.unavailable, message: failure.message, generation: self.generation)
                invalidatePlayback()
                needsRestart = false
            } else {
                invalidatePlayback()
            }
        }
        do {
            if layer.isPictureInPictureActive || layer.player.isExternalPlaybackActive {
                publish(.unavailable, message: SubtitleCaptureFailure.external.message, generation: currentGeneration)
                while layer.isPictureInPictureActive || layer.player.isExternalPlaybackActive {
                    try await Task.sleep(for: .milliseconds(250))
                }
            }
            let route = try await tap.prepare()
            if sourceLanguage == nil {
                guard await prepareLanguageDetection(
                    resourcePreparation: resourcePreparation,
                    generation: currentGeneration
                ) else { return }
            }
            try Task.checkCancellation()
            guard generation == currentGeneration else { return }
            try tap.start(route)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, generation == currentGeneration else { return }
            let failure = error as? SubtitleCaptureFailure ?? .unavailable
            if failure == .needsCompatibility {
                compatibilityAction = tap.compatibilityAction()
                publish(.compatiblePlayerRequired, message: failure.message, generation: currentGeneration)
            } else {
                publish(.unavailable, message: failure.message, generation: currentGeneration)
            }
            return
        }

        var language = sourceLanguage
        var preparation = resourcePreparation
        while !Task.isCancelled && tap.isCurrent {
            let sequence = tap.buffer.sequence
            let epoch = generation
            validSequence = { [buffer = tap.buffer] in buffer.sequence == sequence }
            await recognize(buffer: tap.buffer, sequence: sequence, sourceLanguage: language,
                            resourcePreparation: preparation, generation: epoch)
            guard !Task.isCancelled, epoch == generation else { return }
            validSequence = { true }
            guard sequence != tap.buffer.sequence else { return }
            generation &+= 1
            clearCue()
            language = nil
            preparation = nil
            currentSourceLanguage = nil
        }
    }

    @available(iOS 26, macOS 26, tvOS 26, *)
    private func recognize(
        buffer frames: SubtitlePCMBuffer,
        sequence: UInt64,
        sourceLanguage: String?,
        resourcePreparation: LiveSubtitleResourcePreparation?,
        generation currentGeneration: UInt
    ) async {
        let detector = LiveAudioLanguageDetector(resources: languageDetectionResources)
        let audio = LiveSubtitleAudioCoordinator(languageIsKnown: sourceLanguage != nil) { samples in
            try await detector.detect(samples: samples, sampleRate: 16_000)
        }
        guard let detectionFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        ) else {
            publish(.failed, message: "无法读取直播声音，请重试。", generation: currentGeneration)
            return
        }
        if sourceLanguage == nil {
            publish(.waitingForSpeech, message: "正在等主播说话…", generation: currentGeneration)
        }

        do {
            try await withTaskCancellationHandler {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask {
                        var converter = LiveAudioConverter(analyzerFormat: detectionFormat)
                        var previous: TimedPCM?
                        while frames.sequence == sequence {
                            guard let chunk = frames.take(in: sequence) else {
                                try await Task.sleep(for: .milliseconds(10))
                                continue
                            }
                            if let previous, chunk.breaksContinuity(after: previous) {
                                frames.restart()
                                return
                            }
                            previous = chunk
                            try Task.checkCancellation()
                            guard let buffer = try converter.convert(chunk),
                                  let channel = buffer.floatChannelData?[0] else { continue }
                            let samples = Array(UnsafeBufferPointer(
                                start: channel,
                                count: Int(buffer.frameLength)
                            ))
                            try await audio.append(samples, at: chunk.start)
                        }
                    }
                    group.addTask {
                        if let sourceLanguage {
                            await self.prepareAndTranscribe(
                                sourceLanguage: sourceLanguage,
                                resourcePreparation: resourcePreparation,
                                audio: audio,
                                generation: currentGeneration
                            )
                            return
                        }
                        for await event in audio.events {
                            try Task.checkCancellation()
                            switch event {
                            case .waitingForSpeech:
                                await self.publish(.waitingForSpeech, message: "正在等主播说话…", generation: currentGeneration)
                            case .detecting:
                                await self.publish(.detecting, message: "正在识别主播语言…", generation: currentGeneration)
                            case let .detected(language):
                                await self.prepareAndTranscribe(
                                    sourceLanguage: language,
                                    resourcePreparation: resourcePreparation,
                                    audio: audio,
                                    generation: currentGeneration
                                )
                                return
                            case .uncertain:
                                await self.publish(.manualSelectionRequired, message: "没能识别主播语言，请手动选择。", generation: currentGeneration)
                                return
                            case let .failed(message):
                                await self.publish(.failed, message: message, generation: currentGeneration)
                                return
                            }
                        }
                    }
                    group.addTask {
                        while !Task.isCancelled {
                            try await Task.sleep(for: .milliseconds(50))
                            await self.advancePresentation(generation: currentGeneration)
                        }
                    }
                    do {
                        _ = try await group.next()
                        group.cancelAll()
                        if generation == currentGeneration, !validSequence() { clearCue() }
                        await audio.finish()
                    } catch {
                        group.cancelAll()
                        await audio.finish()
                        throw error
                    }
                }
            } onCancel: {
                Task { await audio.finish() }
            }
        } catch is CancellationError {
            // Stopped or superseded sessions never publish a new room status.
        } catch {
            if !Task.isCancelled {
                publish(.failed, message: "无法读取直播声音，请重试。", generation: currentGeneration)
            }
        }
        await audio.finish()
    }

    @available(iOS 26, macOS 26, tvOS 26, *)
    private func prepareLanguageDetection(
        resourcePreparation: LiveSubtitleResourcePreparation?,
        generation currentGeneration: UInt
    ) async -> Bool {
        let resources = languageDetectionResources
        var status = await resources.status()
        guard !Task.isCancelled, generation == currentGeneration else { return false }
        do {
            status = try await waitForLanguageDownload(status, resources: resources, generation: currentGeneration)
        } catch { return false }
        if status == .needsDownload, resourcePreparation == .languageDetection {
            publish(.downloadingModel, message: "正在下载字幕识别文件…", progress: 0, generation: currentGeneration)
            do {
                try await resources.download { [weak self] fraction in
                    self?.publish(.downloadingModel, message: "正在下载字幕识别文件…", progress: fraction, generation: currentGeneration)
                }
                try Task.checkCancellation()
                status = await resources.status()
            } catch LiveLanguageDetectionResourceError.downloadInProgress {
                status = .downloading
            } catch is CancellationError {
                return false
            } catch {
                publish(.failed, message: "字幕识别文件下载失败，请检查网络后重试。", generation: currentGeneration)
                return false
            }
        }
        do {
            status = try await waitForLanguageDownload(status, resources: resources, generation: currentGeneration)
        } catch { return false }
        guard !Task.isCancelled, generation == currentGeneration else { return false }
        switch status {
        case .ready:
            return true
        case .needsDownload:
            publish(.modelDownloadRequired, message: "请先下载字幕识别文件，下载后继续开启字幕。", generation: currentGeneration)
        case .downloading:
            publish(.downloadingModel, message: "字幕识别文件正在下载。", generation: currentGeneration)
        case .unsupported:
            publish(.unavailable, message: "这台设备无法识别主播语言。", generation: currentGeneration)
        case .unavailable:
            publish(.failed, message: "字幕识别文件暂时无法使用，请重试。", generation: currentGeneration)
        }
        return false
    }

    @available(iOS 26, macOS 26, tvOS 26, *)
    private func waitForLanguageDownload(
        _ initialStatus: LiveSubtitleResourceStatus,
        resources: LiveLanguageDetectionResources,
        generation currentGeneration: UInt
    ) async throws -> LiveSubtitleResourceStatus {
        var status = initialStatus
        if status == .downloading {
            publish(.downloadingModel, message: "正在下载字幕识别文件…", generation: currentGeneration)
        }
        while status == .downloading {
            try await Task.sleep(for: .milliseconds(250))
            guard generation == currentGeneration else { throw CancellationError() }
            status = await resources.status()
            try Task.checkCancellation()
        }
        return status
    }

    @available(iOS 26, macOS 26, tvOS 26, *)
    private func prepareAndTranscribe(
        sourceLanguage: String,
        resourcePreparation: LiveSubtitleResourcePreparation?,
        audio: LiveSubtitleAudioCoordinator,
        generation currentGeneration: UInt
    ) async {
        guard !Task.isCancelled, generation == currentGeneration else { return }
        currentSourceLanguage = sourceLanguage
        publish(.preparing, message: "正在启动语音识别…", generation: currentGeneration)
        guard let locale = await Self.supportedLocale(for: sourceLanguage) else {
            publish(.unavailable, message: "系统不支持识别主播说的这种语言。", generation: currentGeneration)
            return
        }
        guard !Task.isCancelled, generation == currentGeneration else { return }
        currentSourceLanguage = locale.identifier(.bcp47)
        do {
            try await LiveSubtitleReservations.shared.withLease(locale: locale) { _ in
                var status = await Self.reservedResourceStatus(locale: locale)
                status = try await waitForSpeechDownload(status, locale: locale, generation: currentGeneration)
                try Task.checkCancellation()
                guard generation == currentGeneration else { return }
                // Authorization is limited to this exact language request. A
                // previous model download never authorizes a Speech download.
                if status == .needsDownload,
                   case let .speech(authorizedLanguage) = resourcePreparation,
                   authorizedLanguage == sourceLanguage {
                    publish(.downloadingSpeechResources, message: "正在下载系统语音包…", progress: 0, generation: currentGeneration)
                    try await Self.downloadResources(sourceLanguage: sourceLanguage) { [weak self] fraction in
                        self?.publish(.downloadingSpeechResources, message: "正在下载系统语音包…", progress: fraction, generation: currentGeneration)
                    }
                    try Task.checkCancellation()
                    status = await Self.reservedResourceStatus(locale: locale)
                    status = try await waitForSpeechDownload(status, locale: locale, generation: currentGeneration)
                }
                guard !Task.isCancelled, generation == currentGeneration else { return }
                switch status {
                case .ready:
                    await transcribe(locale: locale, audio: audio, generation: currentGeneration)
                case .needsDownload:
                    publish(.speechResourcesRequired, message: "请先下载对应语言的系统语音包。", generation: currentGeneration)
                case .downloading:
                    publish(.downloadingSpeechResources, message: "系统语音包正在下载。", generation: currentGeneration)
                case .unsupported:
                    publish(.unavailable, message: "这台设备不支持识别这种语言。", generation: currentGeneration)
                case .unavailable:
                    publish(.failed, message: "系统语音包暂时无法使用，请重试。", generation: currentGeneration)
                }
            }
        } catch is CancellationError {
            return
        } catch {
            publish(.failed, message: "系统语音包暂时无法使用，请重试。", generation: currentGeneration)
        }
    }

    @available(iOS 26, macOS 26, tvOS 26, *)
    private func waitForSpeechDownload(
        _ initialStatus: LiveSubtitleResourceStatus,
        locale: Locale,
        generation currentGeneration: UInt
    ) async throws -> LiveSubtitleResourceStatus {
        var status = initialStatus
        if status == .downloading {
            publish(.downloadingSpeechResources, message: "正在下载系统语音包…", generation: currentGeneration)
        }
        while status == .downloading {
            try await Task.sleep(for: .milliseconds(250))
            guard generation == currentGeneration else { throw CancellationError() }
            status = await Self.reservedResourceStatus(locale: locale)
            try Task.checkCancellation()
        }
        return status
    }

    @available(iOS 26, macOS 26, tvOS 26, *)
    private func transcribe(
        locale: Locale,
        audio: LiveSubtitleAudioCoordinator,
        generation currentGeneration: UInt
    ) async {
        let transcriber = SpeechTranscriber(locale: locale, preset: .timeIndexedProgressiveTranscription)
        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [transcriber]
        ) else {
            publish(.failed, message: "无法读取直播声音，请重试。", generation: currentGeneration)
            return
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        // Analyzer demand drains the same eight-second rolling window used for
        // pre-roll. No unbounded packet queue grows while Speech is suspended.
        let input = AsyncThrowingStream<AnalyzerInput, Error>(unfolding: {
            try await audio.nextSpeechInput()
        })
        do {
            try await withTaskCancellationHandler {
                try await analyzer.prepareToAnalyze(in: analyzerFormat)
                try Task.checkCancellation()
                guard generation == currentGeneration else { throw CancellationError() }
                try await audio.installSpeechInput(format: analyzerFormat)
                publish(.transcribing, generation: currentGeneration)
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask {
                        _ = try await analyzer.analyzeSequence(input)
                    }
                    group.addTask {
                        for try await result in transcriber.results {
                            try Task.checkCancellation()
                            guard let origin = await audio.mediaOrigin else { continue }
                            await self.setText(
                                String(result.text.characters),
                                range: CMTimeRange(start: origin + result.range.start, duration: result.range.duration),
                                isFinal: result.isFinal,
                                generation: currentGeneration
                            )
                        }
                    }
                    do {
                        _ = try await group.next()
                        await audio.finish()
                        group.cancelAll()
                        await analyzer.cancelAndFinishNow()
                    } catch {
                        await audio.finish()
                        group.cancelAll()
                        await analyzer.cancelAndFinishNow()
                        throw error
                    }
                }
            } onCancel: {
                Task {
                    await audio.finish()
                    await analyzer.cancelAndFinishNow()
                }
            }
        } catch is CancellationError {
            // Cancellation is handled by the room's newer activation.
        } catch {
            if !Task.isCancelled {
                publish(.failed, message: "字幕识别已停止，请重新开启。", generation: currentGeneration)
            }
        }
        await audio.finish()
        await analyzer.cancelAndFinishNow()
    }

    private func publish(
        _ phase: LiveSubtitlePhase,
        message: String? = nil,
        progress: Double? = nil,
        generation expectedGeneration: UInt
    ) {
        guard generation == expectedGeneration, !Task.isCancelled, validSequence() else { return }
        switch phase {
        case .unavailable, .compatiblePlayerRequired, .failed, .manualSelectionRequired, .modelDownloadRequired, .speechResourcesRequired:
            statusMessage = message
        default:
            statusMessage = nil
        }
        updateHandler?(LiveSubtitleUpdate(
            phase: phase,
            sourceLanguage: currentSourceLanguage,
            message: message,
            downloadProgress: progress
        ))
    }

    private func setText(_ newText: String, range: CMTimeRange, isFinal: Bool, generation expectedGeneration: UInt) {
        guard generation == expectedGeneration, !Task.isCancelled, validSequence(), let player = attachedLayer?.player,
              player.isPlaying, !player.isExternalPlaybackActive else { return }
        timeline.submit(newText, start: range.start.seconds, end: range.end.seconds, isFinal: isFinal,
                        epoch: timeline.epoch, playhead: player.currentPlaybackTime)
        lastResultInstant = .now
        cue = timeline.cue
    }

    private func advancePresentation(generation expectedGeneration: UInt) {
        guard generation == expectedGeneration, let player = attachedLayer?.player else { return }
        if !validSequence() || !player.isPlaying || lastResultInstant.map({ $0.duration(to: .now) >= .seconds(4.5) }) == true {
            if lastResultInstant != nil { clearCue() }
            return
        }
        timeline.advance(to: player.currentPlaybackTime)
        if cue != timeline.cue { cue = timeline.cue }
    }
    #endif
}
