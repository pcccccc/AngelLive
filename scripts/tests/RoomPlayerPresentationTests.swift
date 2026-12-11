import SwiftUI

@main
@MainActor
enum RoomPlayerPresentationTests {
    private struct Room: Identifiable {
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
        completedPreviewCommitsBeforeSystemWriteback()
        onlyTheCurrentCompletedSwipeCanCommitAPreview()
        print("Passed 9 room player presentation cases")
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

    private static func completedPreviewCommitsBeforeSystemWriteback() {
        let source = Source()
        let system = source.presentation(id: source.room?.id)
        var completedPreviews = 0
        var swipe = system
        swipe.finishPreview = {
            completedPreviews += 1
            system.item.wrappedValue = nil
        }
        swipe.swipeAction?(afterPreview: true)
        swipe.swipeAction?(afterPreview: true)
        precondition(completedPreviews == 1 && source.disabledAnimations == [false])
        precondition(source.room == nil)
    }

    private static func onlyTheCurrentCompletedSwipeCanCommitAPreview() {
        let source = Source()
        var room = source.presentation(id: source.room?.id)
        var completedPreviews = 0
        room.finishPreview = { completedPreviews += 1 }

        var systemTransaction = Transaction()
        systemTransaction.disablesAnimations = true
        room.item.transaction(systemTransaction).wrappedValue = nil
        precondition(source.disabledAnimations == [true] && completedPreviews == 0)

        source.room = Room()
        room.swipeAction?(afterPreview: true)
        precondition(source.room != nil && completedPreviews == 0)
        var next = source.presentation(id: source.room?.id)
        next.finishPreview = { completedPreviews += 1 }
        next.swipeAction?(afterPreview: false)
        precondition(source.room == nil && completedPreviews == 0)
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
