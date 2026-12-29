import SwiftUI

@main
@MainActor
enum RoomPlayerPresentationTests {
    private struct Room: Identifiable, Equatable {
        let id = UUID()
    }

    private final class Source {
        var room: Room? = Room()
        var disabledAnimations: [Bool] = []

        func presentation(id: Room.ID?) -> RoomPlayerPresentation<Room> {
            RoomPlayerPresentation(id: id, current: { self.room }) { transaction in
                self.disabledAnimations.append(transaction.disablesAnimations)
                self.room = nil
            }
        }
    }

    static func main() {
        swipeAndSystemWritebackReleaseTheRoomOnce(afterPreview: true)
        swipeAndSystemWritebackReleaseTheRoomOnce(afterPreview: false)
        staleDestinationsCannotDismissTheNextRoom()
        inactivePresentationCannotClaimTheRoom()
        detachingTheHostReleasesTheCover()
        oldCallbacksCannotReleaseAnotherCover()
        roomChangesInvalidateTheOriginalZoomSource()
        completedPreviewPreparesAndClearsOnce()
        completedPreviewPreservesTheParentRoute()
        onlyTheCurrentCompletedSwipePreparesDismissal()
        playerAppearanceStaysLocal(source: .light)
        playerAppearanceStaysLocal(source: .dark)
        cancelledSwipeKeepsPlayerUntilButtonReturn()
        completedSwipeReleasesOnlyThePlayer()
        fullscreenSwipeKeepsTheRoom()
        print("Passed 15 room player presentation cases")
    }

    private struct SchemeProbe: View {
        @Environment(\.colorScheme) private var scheme
        let record: (ColorScheme) -> Void

        var body: some View {
            let _ = record(scheme)
            Color.clear.frame(width: 1, height: 1)
        }
    }

    private static func playerAppearanceStaysLocal(source: ColorScheme) {
        var player: ColorScheme?
        var parent: ColorScheme?
        var preference: ColorScheme? = .dark
        // A nested playback surface must not be able to recolor the presenting window.
        let content = SchemeProbe { player = $0 }
            .preferredColorScheme(.dark)
            .roomPlayerAppearance()
            .overlayPreferenceValue(PreferredColorSchemeKey.self) { value in
                SchemeProbe {
                    parent = $0
                    preference = value
                }
            }
            .environment(\.colorScheme, source)
        precondition(ImageRenderer(content: content).cgImage != nil)
        precondition(player == .dark && parent == source && preference == nil)
    }

    private static func cancelledSwipeKeepsPlayerUntilButtonReturn() {
        let source = Source()
        let room = source.room
        var presentation = source.presentation(id: room?.id)
        presentation.prepareNonAnimatedDismiss = { preconditionFailure("Unexpected pop") }
        let target = RoomPlayerSwipeTarget(travel: 200, velocity: 0, width: 400, exitsFullscreen: false)
        precondition(target == .rebound)
        target.finish(afterPreview: false, dismissRoom: presentation.swipeAction) { preconditionFailure() }
        precondition(presentation.item.wrappedValue == room && source.disabledAnimations.isEmpty)
        presentation.item.wrappedValue = nil
        precondition(source.room == nil && source.disabledAnimations == [false])
    }

    private static func completedSwipeReleasesOnlyThePlayer() {
        let source = Source()
        let presentation = source.presentation(id: source.room?.id)
        let target = RoomPlayerSwipeTarget(travel: 201, velocity: 0, width: 400, exitsFullscreen: false)
        precondition(target == .dismiss)
        target.finish(afterPreview: true, dismissRoom: presentation.swipeAction) { preconditionFailure() }
        presentation.item.wrappedValue = nil
        precondition(source.room == nil && source.disabledAnimations == [true])
    }

    private static func fullscreenSwipeKeepsTheRoom() {
        let source = Source()
        let room = source.room
        let presentation = source.presentation(id: room?.id)
        var leftFullscreen = false
        let target = RoomPlayerSwipeTarget(travel: 40, velocity: 801, width: 400, exitsFullscreen: true)
        precondition(target == .exitFullscreen)
        target.finish(afterPreview: false, dismissRoom: presentation.swipeAction) { leftFullscreen = true }
        precondition(leftFullscreen && presentation.item.wrappedValue == room && source.disabledAnimations.isEmpty)
    }

    private static func swipeAndSystemWritebackReleaseTheRoomOnce(afterPreview: Bool) {
        let source = Source()
        let presentation = source.presentation(id: source.room?.id)
        let item = presentation.item
        precondition(item.wrappedValue?.id == source.room?.id)
        presentation.swipeAction?(afterPreview: afterPreview)
        precondition(source.room == nil && item.wrappedValue == nil)
        item.wrappedValue = nil
        precondition(source.disabledAnimations == [afterPreview])
    }

    private static func staleDestinationsCannotDismissTheNextRoom() {
        let source = Source()
        let previous = source.presentation(id: source.room?.id)
        let previousItem = previous.item
        let next = Room()
        source.room = next
        previous.swipeAction?(afterPreview: true)
        previousItem.wrappedValue = nil
        precondition(previousItem.wrappedValue == nil)
        precondition(source.room?.id == next.id && source.disabledAnimations.isEmpty)

        let current = source.presentation(id: next.id)
        current.item.wrappedValue = nil
        precondition(source.room == nil && source.disabledAnimations == [false])
    }

    private static func inactivePresentationCannotClaimTheRoom() {
        let source = Source()
        let inactive = source.presentation(id: nil)
        precondition(inactive.item.wrappedValue == nil && inactive.swipeAction == nil)
        inactive.item.wrappedValue = nil
        precondition(source.room != nil && source.disabledAnimations.isEmpty)
    }

    private static func completedPreviewPreparesAndClearsOnce() {
        let source = Source()
        var presentation = source.presentation(id: source.room?.id)
        let item = presentation.item
        var preparations = 0
        presentation.prepareNonAnimatedDismiss = {
            precondition(item.wrappedValue != nil && source.disabledAnimations.isEmpty)
            preparations += 1
        }
        let swipe = presentation.swipeAction
        swipe?(afterPreview: true)
        precondition(preparations == 1 && source.disabledAnimations == [true])
        precondition(source.room == nil && item.wrappedValue == nil)

        item.wrappedValue = nil
        swipe?(afterPreview: true)
        precondition(preparations == 1 && source.disabledAnimations == [true])
    }

    private static func completedPreviewPreservesTheParentRoute() {
        let parentRoute = Room()
        let playerRoute = Room()
        var path = [parentRoute, playerRoute]
        let presentation = RoomPlayerPresentation(id: playerRoute.id, current: { path.last }) { transaction in
            precondition(transaction.disablesAnimations)
            path.removeLast()
        }
        let item = presentation.item
        precondition(item.wrappedValue == playerRoute)
        presentation.swipeAction?(afterPreview: true)
        precondition(path == [parentRoute] && item.wrappedValue == nil)
        item.wrappedValue = nil
        precondition(path == [parentRoute])
    }

    private static func onlyTheCurrentCompletedSwipePreparesDismissal() {
        let source = Source()
        var room = source.presentation(id: source.room?.id)
        var preparations = 0
        room.prepareNonAnimatedDismiss = { preparations += 1 }

        var systemTransaction = Transaction()
        systemTransaction.disablesAnimations = true
        room.item.transaction(systemTransaction).wrappedValue = nil
        precondition(source.disabledAnimations == [true] && preparations == 0)

        source.room = Room()
        room.swipeAction?(afterPreview: true)
        precondition(source.room != nil && preparations == 0 && source.disabledAnimations == [true])
        var next = source.presentation(id: source.room?.id)
        next.prepareNonAnimatedDismiss = { preparations += 1 }
        next.swipeAction?(afterPreview: false)
        precondition(source.room == nil && preparations == 0 && source.disabledAnimations == [true, false])
    }

    private static func detachingTheHostReleasesTheCover() {
        var lifecycle = RoomPlayerCoverLifecycle()
        let host = UUID()
        let room = UUID()
        precondition(!lifecycle.isDismissing)
        precondition(lifecycle.beginDismissal(room) == nil)
        lifecycle.attach(host)
        let dismissal = lifecycle.beginDismissal(room)
        precondition(dismissal != nil)
        precondition(lifecycle.isDismissing)
        lifecycle.attach(host)
        precondition(lifecycle.dismissing == dismissal)
        precondition(lifecycle.beginDismissal(UUID()) == nil)
        precondition(lifecycle.detach(host))
        precondition(lifecycle.hostID == nil && lifecycle.dismissing == nil)
        precondition(!lifecycle.isDismissing)
    }

    private static func oldCallbacksCannotReleaseAnotherCover() {
        var lifecycle = RoomPlayerCoverLifecycle()
        let oldHost = UUID()
        let newHost = UUID()

        lifecycle.attach(oldHost)
        guard let previous = lifecycle.beginDismissal(UUID()) else { preconditionFailure() }
        precondition(lifecycle.detach(oldHost))

        lifecycle.attach(newHost)
        guard let current = lifecycle.beginDismissal(UUID()) else { preconditionFailure() }
        lifecycle.finish(previous)
        precondition(!lifecycle.detach(oldHost))
        precondition(lifecycle.dismissing == current)

        lifecycle.finish(current)
        precondition(!lifecycle.isDismissing)
        guard let next = lifecycle.beginDismissal(UUID()) else { preconditionFailure() }
        lifecycle.finish(current)
        precondition(lifecycle.dismissing == next)
    }

    private static func roomChangesInvalidateTheOriginalZoomSource() {
        let zoomTarget = RoomPlayerZoomTarget()
        let originalRoom = "source-a"
        var room: String? = originalRoom
        zoomTarget.liveRoomID = { room }
        precondition(zoomTarget.matchesOpenedRoom(originalRoom))

        room = "source-b"
        precondition(!zoomTarget.matchesOpenedRoom(originalRoom))
        room = originalRoom
        zoomTarget.onDemandRoomID = "source-b"
        precondition(!zoomTarget.matchesOpenedRoom(originalRoom))

        zoomTarget.onDemandRoomID = nil
        room = nil
        precondition(!zoomTarget.matchesOpenedRoom(originalRoom))
    }
}
