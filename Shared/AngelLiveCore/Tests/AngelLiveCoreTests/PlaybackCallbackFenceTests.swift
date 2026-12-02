import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Playback callback identity and presentation")
struct PlaybackCallbackFenceTests {
    private func room(plugin: String = "source-a", id: String = "room", title: String = "original") -> LiveModel {
        LiveModel(userName: "user", roomTitle: title, roomCover: "", userHeadImg: "",
                  liveType: LiveType(rawValue: plugin)!, liveState: nil, userId: "user",
                  roomId: id, liveWatchedCount: nil)
    }

    @Test("A retry, selection change, or different room rejects an old callback")
    func staleIdentityIsRejected() {
        let request = UUID()
        let selection = UUID()
        let captured = PlaybackCallbackFence(room: room(), requestGeneration: request, selectionGeneration: selection)
        let replacements = [
            PlaybackCallbackFence(room: room(), requestGeneration: UUID(), selectionGeneration: selection),
            PlaybackCallbackFence(room: room(), requestGeneration: request, selectionGeneration: UUID()),
            PlaybackCallbackFence(room: room(plugin: "source-b"), requestGeneration: request, selectionGeneration: selection),
            PlaybackCallbackFence(room: room(id: "other"), requestGeneration: request, selectionGeneration: selection)
        ]
        for current in replacements {
            #expect(!captured.accepts(current: current, ended: false, cancelled: false))
            #expect(!captured.allowsErrorPresentation(current: current, ended: false, cancelled: false, recovering: false))
        }
    }

    @Test("Metadata updates preserve the room identity")
    func metadataUpdateIsAccepted() {
        let request = UUID()
        let selection = UUID()
        let captured = PlaybackCallbackFence(room: room(), requestGeneration: request, selectionGeneration: selection)
        let current = PlaybackCallbackFence(room: room(title: "updated"), requestGeneration: request, selectionGeneration: selection)
        #expect(captured.accepts(current: current, ended: false, cancelled: false))
        #expect(captured.allowsErrorPresentation(current: current, ended: false, cancelled: false, recovering: false))
    }

    @Test("Leaving or cancelling rejects callbacks and error presentation",
          arguments: [(true, false), (false, true), (true, true)])
    func endedOrCancelled(ended: Bool, cancelled: Bool) {
        let fence = PlaybackCallbackFence(room: room(), requestGeneration: UUID(), selectionGeneration: UUID())
        #expect(!fence.accepts(current: fence, ended: ended, cancelled: cancelled))
        #expect(!fence.allowsErrorPresentation(current: fence, ended: ended, cancelled: cancelled, recovering: false))
    }

    @Test("Recovery suppresses the error page while accepting the current callback")
    func recoveringSuppressesError() {
        let fence = PlaybackCallbackFence(room: room(), requestGeneration: UUID(), selectionGeneration: UUID())
        #expect(fence.accepts(current: fence, ended: false, cancelled: false))
        #expect(!fence.allowsErrorPresentation(current: fence, ended: false, cancelled: false, recovering: true))
    }
}
