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
        print("Passed 4 room player presentation cases")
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
}
