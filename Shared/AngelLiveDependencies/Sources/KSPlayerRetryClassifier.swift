import AngelLiveCore
import AVFoundation
import Foundation
import KSPlayer

public extension KSPlayerLiveReconnectPolicy {
    init(_ policy: RoomSourceSession.LiveReconnectPolicy) {
        switch policy {
        case .playerManaged: self = .playerManaged
        case .applicationManaged: self = .applicationManaged
        }
    }
}

/// Interprets a finish callback. The host decides whether EOF is normal for the current plan.
public enum KSPlayerRetryClassifier {
    public enum Classification: Equatable, Sendable {
        case cancelled
        case authenticationRequired
        case streamEnded
        case transientNetworkIO
        case fatalDecode
        case unknown
    }

    public static func classify(_ error: (any Error)?) -> Classification {
        guard var cause = error else { return .streamEnded }
        var wrappers: [NSError] = []
        var fallback = Classification.unknown
        while true {
            if let context = cause as? FormatContextError {
                cause = context.underlyingError
                continue
            }
            let nsError = cause as NSError
            guard !wrappers.contains(where: { $0 === nsError }) else { break }
            if let result = classifyCode(cause, nsError) { return result }
            // A generic open/read message can wrap a more specific underlying failure.
            if fallback == .unknown { fallback = classifyMessage(nsError.localizedDescription) }
            guard let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? any Error else { break }
            wrappers.append(nsError)
            cause = underlying
        }
        return fallback
    }

    /// Run the host's per-player setup on a new instance before applying the resolved stream.
    /// No format context, input handle or media state is copied from the failed attempt.
    @MainActor
    public static func makeRetryOptions(
        quality: LiveQualityDetail,
        fallbackUserAgent: String,
        liveReconnectPolicy: KSPlayerLiveReconnectPolicy,
        configure: (PlayerOptions) -> Void = { _ in }
    ) -> PlayerOptions {
        let options = PlayerOptions()
        configure(options)
        _ = KSPlayerSessionConfigurator.apply(
            quality: quality,
            to: options,
            fallbackUserAgent: fallbackUserAgent,
            liveReconnectPolicy: liveReconnectPolicy
        )
        return options
    }

    private static func classifyCode(_ error: any Error, _ nsError: NSError) -> Classification? {
        if error is CancellationError { return .cancelled }
        if error is PluginAuthenticationRequiredError { return .authenticationRequired }
        if case LiveParsePluginError.standardized(let detail) = error {
            switch detail.code {
            case .authRequired: return .authenticationRequired
            case .notLive: return .streamEnded
            case .timeout, .network: return .transientNetworkIO
            default: return .unknown
            }
        }
        if let error = error as? URLError {
            switch error.code {
            case .cancelled, .userCancelledAuthentication: return .cancelled
            case .userAuthenticationRequired: return .authenticationRequired
            case .timedOut, .networkConnectionLost, .notConnectedToInternet,
                 .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .cannotLoadFromNetwork:
                return .transientNetworkIO
            default: break
            }
        }
        if let error = error as? AVError {
            switch error.code {
            case .operationCancelled: return .cancelled
            case .contentIsNotAuthorized: return .authenticationRequired
            case .decodeFailed, .decoderNotFound, .fileFormatNotRecognized: return .fatalDecode
            default: break
            }
        }
        guard let code = Int32(exactly: nsError.code) else { return nil }
        if nsError.domain == NSPOSIXErrorDomain { return classifyIO(code) }
        guard nsError.domain == KSPlayerError.errorDomain else { return nil }
        switch code {
        case KSPlayerError.exit.code: return .cancelled
        case KSPlayerError.eof.code: return .streamEnded
        case KSPlayerError.httpUnauthorized.code, KSPlayerError.httpForbidden.code:
            return .authenticationRequired
        case KSPlayerError.httpServerError.code, KSPlayerError.tryAgain.code:
            return .transientNetworkIO
        case KSPlayerError.decoderNotFound.code, KSPlayerError.invalidData.code,
             KSPlayerError.demuxerNotFound.code, KSPlayerError.streamNotFound.code:
            return .fatalDecode
        default:
            // FFmpeg also reports negative POSIX errno values.
            return code < 0 && code != .min ? classifyIO(-code) : nil
        }
    }

    private static func classifyIO(_ code: Int32) -> Classification? {
        switch code {
        case ECANCELED: .cancelled
        case EIO, EAGAIN, ETIMEDOUT, ECONNRESET, ECONNABORTED, ECONNREFUSED,
             ENETDOWN, ENETUNREACH, EHOSTUNREACH, EPIPE: .transientNetworkIO
        default: nil
        }
    }

    /// Some layer callbacks retain only the engine description.
    private static func classifyMessage(_ message: String) -> Classification {
        if message.contains("Immediate exit requested") { return .cancelled }
        if message.contains("End of file") { return .streamEnded }
        if message.contains("timed out") || message.contains("I/O error")
            || message.contains(KSPlayerErrorCode.formatOpenInput.rawValue)
            || message.contains(KSPlayerErrorCode.avioOpen.rawValue) || message.contains("readFrame") {
            return .transientNetworkIO
        }
        let operation = message.prefix { $0 != "|" }
        switch KSPlayerErrorCode(rawValue: String(operation)) {
        case .codecContextCreate, .codecContextSetParam, .codesContextOpen,
             .codecVideoReceiveFrame, .codecAudioReceiveFrame, .videoTracksUnplayable, .noStream:
            return .fatalDecode
        default: return .unknown
        }
    }
}
