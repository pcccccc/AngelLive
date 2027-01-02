import Foundation
import Speech

public enum LiveSubtitleResourceStatus: Equatable, Sendable {
    case unsupported
    case unavailable
    case needsDownload
    case downloading
    case ready
}

public enum LiveSubtitleUnavailableReason: Equatable, Sendable {
    case playerBackend
    case systemVersion
    case simulator
    case speechUnavailable
    case sourceLanguage

    public var shortDescription: String {
        switch self {
        case .playerBackend: "播放器不支持字幕"
        case .systemVersion: "需要系统 26 或更高版本"
        case .simulator: "模拟器不支持字幕识别"
        case .speechUnavailable: "设备不支持字幕识别"
        case .sourceLanguage: "不支持此语言"
        }
    }

    public var message: String {
        switch self {
        case .playerBackend:
            "当前播放器不支持字幕识别。"
        case .systemVersion:
            "字幕需要系统 26 或更高版本。"
        case .simulator:
            "模拟器不支持语音识别，请在真机上使用字幕。"
        case .speechUnavailable:
            "这台设备不支持语音识别，无法生成直播字幕。"
        case .sourceLanguage:
            "系统不支持识别这种语言。"
        }
    }
}

public struct LiveSubtitleAvailability: Equatable, Sendable {
    public let status: LiveSubtitleResourceStatus
    public let unavailableReason: LiveSubtitleUnavailableReason?

    init(status: LiveSubtitleResourceStatus, unavailableReason: LiveSubtitleUnavailableReason? = nil) {
        self.status = status
        self.unavailableReason = unavailableReason
    }
}

extension LiveSubtitleSession {
    public nonisolated static func resourceStatus(
        sourceLanguage: String
    ) async -> LiveSubtitleResourceStatus {
        await availability(sourceLanguage: sourceLanguage).status
    }

    public nonisolated static func availability(
        sourceLanguage: String
    ) async -> LiveSubtitleAvailability {
        #if !canImport(KSPlayer)
        return .init(status: .unsupported, unavailableReason: .playerBackend)
        #else
        guard #available(iOS 26, macOS 26, tvOS 26, *) else {
            return .init(status: .unsupported, unavailableReason: .systemVersion)
        }
        guard SpeechTranscriber.isAvailable else {
            #if targetEnvironment(simulator)
            return .init(status: .unsupported, unavailableReason: .simulator)
            #else
            return .init(status: .unsupported, unavailableReason: .speechUnavailable)
            #endif
        }
        guard let locale = await supportedLocale(for: sourceLanguage) else {
            return .init(status: .unsupported, unavailableReason: .sourceLanguage)
        }

        do {
            let status = try await LiveSubtitleReservations.shared.withLease(locale: locale) { _ in
                await reservedResourceStatus(locale: locale)
            }
            return .init(status: status, unavailableReason: status == .unsupported ? .sourceLanguage : nil)
        } catch {
            return .init(status: .unavailable)
        }
        #endif
    }

    public nonisolated static func supportedLanguages() async -> [Locale] {
        guard #available(iOS 26, macOS 26, tvOS 26, *),
              SpeechTranscriber.isAvailable else { return [] }
        return await SpeechTranscriber.supportedLocales.sorted {
            $0.identifier(.bcp47) < $1.identifier(.bcp47)
        }
    }

    @available(iOS 26, macOS 26, tvOS 26, *)
    nonisolated static func reservedResourceStatus(
        locale: Locale
    ) async -> LiveSubtitleResourceStatus {
        let transcriber = SpeechTranscriber(locale: locale, preset: .timeIndexedProgressiveTranscription)
        switch await AssetInventory.status(forModules: [transcriber]) {
        case .unsupported:
            return .unsupported
        case .downloading:
            return .downloading
        case .supported:
            return .needsDownload
        case .installed:
            let installedLocales = await SpeechTranscriber.installedLocales
            return installedLocales.contains(locale) ? .ready : .needsDownload
        @unknown default:
            return .unsupported
        }
    }

    public nonisolated static func downloadResources(
        sourceLanguage: String,
        progress: @MainActor @escaping @Sendable (Double) -> Void
    ) async throws {
        #if !canImport(KSPlayer)
        throw LiveSubtitleError.unsupported
        #else
        guard #available(iOS 26, macOS 26, tvOS 26, *) else {
            throw LiveSubtitleError.unsupported
        }
        guard SpeechTranscriber.isAvailable,
              let locale = await supportedLocale(for: sourceLanguage)
        else {
            throw LiveSubtitleError.unsupported
        }

        try await LiveSubtitleReservations.shared.withLease(locale: locale) { lease in
            let transcriber = SpeechTranscriber(locale: locale, preset: .timeIndexedProgressiveTranscription)
            let status = await reservedResourceStatus(locale: locale)
            guard status != .unsupported else {
                throw LiveSubtitleError.unsupported
            }
            if status != .ready {
                guard let request = try await AssetInventory.assetInstallationRequest(
                    supporting: [transcriber]
                ) else {
                    throw LiveSubtitleError.downloadUnavailable
                }

                try await withThrowingTaskGroup(of: DownloadEvent.self) { group in
                    group.addTask {
                        try await request.downloadAndInstall()
                        return .finished
                    }
                    group.addTask {
                        while !Task.isCancelled {
                            let fraction = min(max(request.progress.fractionCompleted, 0), 1)
                            await progress(fraction)
                            try await Task.sleep(for: .milliseconds(250))
                        }
                        return .progressObserverStopped
                    }

                    while let event = try await group.next() {
                        if event == .finished {
                            group.cancelAll()
                            break
                        }
                    }
                }
            }

            guard await reservedResourceStatus(locale: locale) == .ready else {
                throw LiveSubtitleError.downloadDidNotInstall
            }
            try Task.checkCancellation()
            LiveSubtitleReservations.shared.retain(lease)
            progress(1)
        }
        #endif
    }

    @available(iOS 26, macOS 26, tvOS 26, *)
    nonisolated static func supportedLocale(for identifier: String) async -> Locale? {
        guard SpeechTranscriber.isAvailable else { return nil }
        return await SpeechTranscriber.supportedLocale(
            equivalentTo: Locale(identifier: identifier)
        )
    }
}

private enum DownloadEvent: Sendable {
    case finished
    case progressObserverStopped
}

enum LiveSubtitleError: LocalizedError {
    case unsupported
    case downloadUnavailable
    case downloadDidNotInstall
    case invalidAudioFrame
    case audioConversionUnavailable
    case audioConversionFailed

    var errorDescription: String? {
        switch self {
        case .unsupported:
            "这台设备不支持识别这种语言。"
        case .downloadUnavailable:
            "系统语音包下载失败，请重试。"
        case .downloadDidNotInstall:
            "系统语音包还没下载完成，请稍后重试。"
        case .invalidAudioFrame:
            "无法读取直播声音，请重试。"
        case .audioConversionUnavailable:
            "无法读取直播声音，请重试。"
        case .audioConversionFailed:
            "无法读取直播声音，请重试。"
        }
    }
}
