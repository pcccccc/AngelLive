#if canImport(KSPlayer)
import AngelLiveCore
import AVFoundation
import Foundation
import KSPlayer
import Testing
@testable import AngelLiveDependencies

@Suite("Playback retry classification")
@MainActor
struct KSPlayerRetryClassifierTests {
    @Test("Cancellation, authentication, end, network and decode errors remain distinct")
    func classifications() {
        let classify = KSPlayerRetryClassifier.classify
        #expect(classify(nil) == .streamEnded)
        #expect(classify(CancellationError()) == .cancelled)
        #expect(classify(URLError(.cancelled)) == .cancelled)
        #expect(classify(KSPlayerError.exit) == .cancelled)
        #expect(classify(KSPlayerError.eof) == .streamEnded)
        #expect(classify(PluginAuthenticationRequiredError(pluginIDs: ["fixture.plugin"])) == .authenticationRequired)
        #expect(classify(LiveParsePluginError.standardized(.init(code: .authRequired, message: "fixture"))) == .authenticationRequired)
        #expect(classify(URLError(.userAuthenticationRequired)) == .authenticationRequired)
        #expect(classify(KSPlayerError.httpUnauthorized) == .authenticationRequired)
        #expect(classify(KSPlayerError.httpForbidden) == .authenticationRequired)
        #expect(classify(KSPlayerError.tryAgain) == .transientNetworkIO)
        #expect(classify(POSIXError(.EIO)) == .transientNetworkIO)
        #expect(classify(URLError(.timedOut)) == .transientNetworkIO)
        #expect(classify(NSError(domain: "fixture", code: 3, userInfo: [NSLocalizedDescriptionKey: "I/O error"])) == .transientNetworkIO)
        #expect(classify(NSError(domain: "fixture", code: 4)) == .unknown)
        #expect(classify(KSPlayerError.decoderNotFound) == .fatalDecode)
        #expect(classify(KSPlayerError.invalidData) == .fatalDecode)
        #expect(classify(AVError(.decodeFailed)) == .fatalDecode)
        #expect(classify(AVError(.operationCancelled)) == .cancelled)
        #expect(classify(KSPlayerError(errorCode: .readFrame)) == .transientNetworkIO)
        #expect(classify(KSPlayerError(errorCode: .codecVideoReceiveFrame)) == .fatalDecode)
    }

    @Test("Underlying player errors preserve their classification")
    func wrappedErrors() {
        let network = KSPlayerError(errorCode: .readFrame, avErrorCode: KSPlayerError.tryAgain.code)
        let fatal = KSPlayerError(errorCode: .codecVideoReceiveFrame, avErrorCode: KSPlayerError.invalidData.code)
        let wrappedNetwork = NSError(domain: "fixture", code: 1, userInfo: [NSUnderlyingErrorKey: network])
        let wrappedFatal = NSError(domain: "fixture", code: 2, userInfo: [NSUnderlyingErrorKey: fatal])
        #expect(KSPlayerRetryClassifier.classify(wrappedNetwork) == .transientNetworkIO)
        #expect(KSPlayerRetryClassifier.classify(wrappedFatal) == .fatalDecode)
        let twiceWrapped = NSError(domain: "outer-fixture", code: 5, userInfo: [NSUnderlyingErrorKey: wrappedNetwork])
        #expect(KSPlayerRetryClassifier.classify(twiceWrapped) == .transientNetworkIO)
        let exit = KSPlayerError(errorCode: .formatOpenInput, avErrorCode: KSPlayerError.exit.code)
        #expect(KSPlayerRetryClassifier.classify(exit) == .cancelled)
    }

    @Test("Each retry receives independent options and the resolved live policy")
    func freshOptions() throws {
        let data = Data(#"{"roomId":"room-a","title":"quality-a","qn":0,"url":"file:///fixture","liveCodeType":"flv","liveType":"fixture.plugin"}"#.utf8)
        let quality = try JSONDecoder().decode(LiveQualityDetail.self, from: data)
        let first = KSPlayerRetryClassifier.makeRetryOptions(
            quality: quality, fallbackUserAgent: "fixture", liveReconnectPolicy: .applicationManaged
        ) { $0.syncSystemRate = true }
        first.startPlayTime = 42
        let second = KSPlayerRetryClassifier.makeRetryOptions(
            quality: quality, fallbackUserAgent: "fixture", liveReconnectPolicy: .applicationManaged
        )
        #expect(first !== second)
        #expect(first.syncSystemRate)
        #expect(!second.syncSystemRate)
        #expect(second.startPlayTime != 42)
        #expect(first.isLive == false && second.isLive == false)
        let managed = KSPlayerRetryClassifier.makeRetryOptions(
            quality: quality, fallbackUserAgent: "fixture-agent", liveReconnectPolicy: .playerManaged
        )
        #expect(managed.isLive == true)
        #expect(managed.userAgent == "fixture-agent")
    }
}
#endif
