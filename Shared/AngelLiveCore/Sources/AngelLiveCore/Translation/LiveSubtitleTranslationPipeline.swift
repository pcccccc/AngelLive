import Foundation
import Observation

@MainActor @Observable
public final class LiveSubtitleTranslationPipeline {
    public private(set) var text = ""
    public private(set) var lastError: RoomTranslationError?
    public var errorMessage: String? { lastError?.recoveryMessage(for: settings.engine) }

    @ObservationIgnored private let settings: RoomTranslationSettings
    @ObservationIgnored private let appleProvider: any RoomTranslationProvider
    @ObservationIgnored private let llmProvider: any RoomTranslationProvider
    @ObservationIgnored private let minimumRequestInterval: Duration

    @ObservationIgnored private var observedRevision: Int
    @ObservationIgnored private var generation: UInt = 0
    @ObservationIgnored private var currentSegmentID: String?
    @ObservationIgnored private var activeInput: Input?
    @ObservationIgnored private var pendingInput: Input?
    private var latest: Input?
    @ObservationIgnored private var revision: UInt = 0
    @ObservationIgnored private var activeExecutionID: UUID?
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var lastRequestInstant: ContinuousClock.Instant?

    public convenience init() {
        self.init(
            settings: .shared,
            appleProvider: liveAppleRoomTranslationProvider(),
            llmProvider: OpenAICompatibleTranslationProvider.live()
        )
    }

    init(
        settings: RoomTranslationSettings,
        appleProvider: any RoomTranslationProvider,
        llmProvider: any RoomTranslationProvider,
        minimumRequestInterval: Duration = .milliseconds(600)
    ) {
        self.settings = settings
        self.appleProvider = appleProvider
        self.llmProvider = llmProvider
        self.minimumRequestInterval = max(minimumRequestInterval, .zero)
        observedRevision = settings.revision
        observeConfigurationRevision()
    }

    public func enqueue(
        _ original: String,
        sourceLanguage: String,
        segmentID: String,
        isFinal: Bool = true,
        cueRevision: UInt? = nil
    ) {
        reconcileConfigurationRevision()

        let normalizedOriginal = original.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedOriginal.isEmpty, !segmentID.isEmpty else { return }

        if currentSegmentID != segmentID {
            invalidateWork(keepingSegmentID: segmentID)
        }

        if let revision = latest?.cueRevision, let cueRevision, cueRevision < revision { return }
        if let latest, latest.original == normalizedOriginal, latest.sourceLanguage == sourceLanguage,
           latest.cueRevision == cueRevision, latest.isFinal == isFinal { return }
        revision &+= 1
        let input = Input(
            revision: revision,
            cueRevision: cueRevision,
            isFinal: isFinal,
            original: normalizedOriginal,
            sourceLanguage: sourceLanguage,
            segmentID: segmentID,
            configurationRevision: observedRevision
        )
        latest = input
        text = ""
        lastError = nil
        pendingInput = input
        startNextIfNeeded()
    }

    /// A view can re-render before its onChange has enqueued the next cue.
    /// Check identity again at display time, even for identical adjacent lines.
    public func lines(for cue: LiveSubtitleCue, bilingual: Bool) -> [String] {
        guard let latest, latest.segmentID == cue.segmentID, latest.cueRevision == cue.revision,
              latest.configurationRevision == settings.revision, latest.original == cue.original,
              !text.isEmpty, text != cue.original else { return [cue.original] }
        return bilingual ? [cue.original, text] : [text]
    }

    public func reset() {
        invalidateWork(keepingSegmentID: nil)
    }

    /// Checks local prerequisites without sending recognized text or testing
    /// the service. Same-language captions never need a translation engine.
    public func availabilityError(sourceLanguage: String) -> RoomTranslationError? {
        #if os(tvOS)
        guard settings.engine == .llm, settings.allowsSubtitleTextUpload else { return nil }
        #endif
        if roomTranslationLanguagesMatch(sourceLanguage, settings.targetLanguage) {
            return nil
        }
        guard normalizedSourceLanguage(sourceLanguage) != nil else {
            return .unsupportedSourceLanguage
        }
        return settings.availabilityError
    }

    private func startNextIfNeeded() {
        guard activeExecutionID == nil, let input = pendingInput else { return }
        pendingInput = nil

        guard input.configurationRevision == settings.revision,
              input.segmentID == currentSegmentID else {
            startNextIfNeeded()
            return
        }

        switch preparation(for: input) {
        case .originalOnly:
            return
        case let .passthrough(original):
            text = original
            lastError = nil
            startNextIfNeeded()
        case .unsupported:
            text = ""
            lastError = .unsupportedSourceLanguage
            startNextIfNeeded()
        case let .failure(error):
            text = ""
            lastError = error
            startNextIfNeeded()
        case let .request(sourceLanguage):
            let executionID = UUID()
            let executionGeneration = generation
            let targetLanguage = settings.targetLanguage
            let usesCloud = settings.engine == .llm
            let provider = usesCloud ? llmProvider : appleProvider
            activeInput = input
            activeExecutionID = executionID
            activeTask = Task { [weak self] in
                guard let self else { return }
                await self.perform(
                    sourceLanguage: sourceLanguage,
                    targetLanguage: targetLanguage,
                    usesCloud: usesCloud,
                    provider: provider,
                    input: input,
                    executionID: executionID,
                    generation: executionGeneration
                )
            }
        }
    }

    private func preparation(for input: Input) -> Preparation {
        let targetLanguage = settings.targetLanguage
        if roomTranslationLanguagesMatch(input.sourceLanguage, targetLanguage) {
            return .passthrough(input.original)
        }
        guard let sourceLanguage = normalizedSourceLanguage(input.sourceLanguage) else {
            return .unsupported
        }

        #if os(tvOS)
        guard settings.engine == .llm, settings.allowsSubtitleTextUpload else { return .originalOnly }
        #endif
        if settings.engine == .llm, let error = settings.availabilityError {
            return .failure(error)
        }
        if settings.engine == .llm, !settings.allowsSubtitleTextUpload || !input.isFinal {
            return .originalOnly
        }
        return .request(sourceLanguage)
    }

    private func perform(
        sourceLanguage: String,
        targetLanguage: String,
        usesCloud: Bool,
        provider: any RoomTranslationProvider,
        input: Input,
        executionID: UUID,
        generation executionGeneration: UInt
    ) async {
        do {
            try Task.checkCancellation()
            let cloud = usesCloud ? try await settings.cloudConfigurationAsync() : nil
            try await waitForRequestInterval()
            try Task.checkCancellation()
            guard isCurrent(
                input: input,
                executionID: executionID,
                generation: executionGeneration
            ) else {
                return
            }
            guard latest?.revision == input.revision, !usesCloud || settings.allowsSubtitleTextUpload else {
                completeCancellation(input: input, executionID: executionID, generation: executionGeneration)
                return
            }
            lastRequestInstant = .now

            let translated = try await Self.translate(
                input.original, sourceLanguage: sourceLanguage, targetLanguage: targetLanguage,
                cloud: cloud, provider: provider
            )
            try Task.checkCancellation()
            complete(
                .success(translated),
                input: input,
                executionID: executionID,
                generation: executionGeneration
            )
        } catch is CancellationError {
            completeCancellation(
                input: input,
                executionID: executionID,
                generation: executionGeneration
            )
        } catch let error as RoomTranslationError {
            complete(
                .failure(error),
                input: input,
                executionID: executionID,
                generation: executionGeneration
            )
        } catch {
            complete(
                .failure(.serviceUnavailable),
                input: input,
                executionID: executionID,
                generation: executionGeneration
            )
        }
    }

    @concurrent private static func translate(
        _ original: String,
        sourceLanguage: String,
        targetLanguage: String,
        cloud: RoomTranslationCloudConfiguration?,
        provider: any RoomTranslationProvider
    ) async throws -> String {
        try Task.checkCancellation()
        let request = RoomTranslationRequest(
            text: original,
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            baseURL: cloud?.baseURL,
            model: cloud?.model,
            apiKey: cloud?.apiKey,
            contentKind: .subtitle
        )
        let translated = try await provider.translate(request).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !translated.isEmpty else { throw RoomTranslationError.invalidResponse }
        return translated
    }

    private func waitForRequestInterval() async throws {
        guard let lastRequestInstant else { return }
        let elapsed = lastRequestInstant.duration(to: .now)
        guard elapsed < minimumRequestInterval else { return }
        try await Task.sleep(for: minimumRequestInterval - elapsed)
    }

    private func complete(
        _ result: Result<String, RoomTranslationError>,
        input: Input,
        executionID: UUID,
        generation executionGeneration: UInt
    ) {
        guard isCurrent(
            input: input,
            executionID: executionID,
            generation: executionGeneration
        ) else {
            return
        }

        activeTask = nil
        activeExecutionID = nil
        activeInput = nil
        guard latest?.revision == input.revision else {
            startNextIfNeeded()
            return
        }
        switch result {
        case let .success(translated):
            text = translated
            lastError = nil
        case let .failure(error):
            text = ""
            lastError = error
        }
        startNextIfNeeded()
    }

    private func completeCancellation(
        input: Input,
        executionID: UUID,
        generation executionGeneration: UInt
    ) {
        guard isCurrent(
            input: input,
            executionID: executionID,
            generation: executionGeneration
        ) else {
            return
        }
        activeTask = nil
        activeExecutionID = nil
        activeInput = nil
        startNextIfNeeded()
    }

    private func isCurrent(
        input: Input,
        executionID: UUID,
        generation executionGeneration: UInt
    ) -> Bool {
        generation == executionGeneration
            && activeExecutionID == executionID
            && activeInput == input
            && currentSegmentID == input.segmentID
            && settings.revision == input.configurationRevision
    }

    private func invalidateWork(keepingSegmentID segmentID: String?) {
        generation &+= 1
        activeTask?.cancel()
        activeTask = nil
        activeExecutionID = nil
        activeInput = nil
        pendingInput = nil
        latest = nil
        currentSegmentID = segmentID
        text = ""
        lastError = nil
    }

    private func reconcileConfigurationRevision() {
        guard observedRevision != settings.revision else { return }
        observedRevision = settings.revision
        invalidateWork(keepingSegmentID: currentSegmentID)
    }

    private func observeConfigurationRevision() {
        withObservationTracking {
            _ = settings.revision
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.reconcileConfigurationRevision()
                self.observeConfigurationRevision()
            }
        }
    }

    private func normalizedSourceLanguage(_ identifier: String) -> String? {
        let baseLanguage = identifier
            .replacingOccurrences(of: "_", with: "-")
            .split(separator: "-", maxSplits: 1)
            .first?
            .lowercased()
        // The audio detector and Speech supply language identifiers. Let the
        // selected translation service check its actual language coverage.
        guard let baseLanguage,
              (2...3).contains(baseLanguage.utf8.count),
              baseLanguage.utf8.allSatisfy({ (97...122).contains($0) }),
              !["und", "mul"].contains(baseLanguage) else {
            return nil
        }
        if baseLanguage == "zh" {
            let language = Locale.Language(identifier: identifier)
            if let script = language.script?.identifier, ["Hans", "Hant"].contains(script) {
                return "zh-\(script)"
            }
        }
        return baseLanguage
    }
}

private extension LiveSubtitleTranslationPipeline {
    struct Input: Equatable, Sendable {
        let revision: UInt
        let cueRevision: UInt?
        let isFinal: Bool
        let original: String
        let sourceLanguage: String
        let segmentID: String
        let configurationRevision: Int
    }

    enum Preparation {
        case originalOnly
        case passthrough(String)
        case unsupported
        case failure(RoomTranslationError)
        case request(String)
    }
}
