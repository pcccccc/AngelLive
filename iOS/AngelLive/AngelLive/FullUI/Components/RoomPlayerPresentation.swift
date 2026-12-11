import SwiftUI

/// Resolve the player's effective room when UIKit asks for a transition source.
final class RoomPlayerZoomTarget {
    var liveRoomID: (() -> String?)?
    var onDemandRoomID: String?

    func matchesOpenedRoom(_ openedRoomID: String) -> Bool {
        (onDemandRoomID ?? liveRoomID?()) == openedRoomID
    }
}

/// Only the host and route that started a presentation can finish it.
struct RoomPlayerCoverLifecycle {
    struct Presentation: Equatable {
        let hostID: UUID
        let routeID: UUID
    }

    private(set) var hostID: UUID?
    private(set) var dismissing: Presentation?

    var isDismissing: Bool { dismissing != nil }

    mutating func attach(_ hostID: UUID) {
        guard self.hostID != hostID else { return }
        self.hostID = hostID
        dismissing = nil
    }

    mutating func beginDismissal(_ routeID: UUID) -> Presentation? {
        guard let hostID, dismissing == nil else { return nil }
        let presentation = Presentation(hostID: hostID, routeID: routeID)
        dismissing = presentation
        return presentation
    }

    mutating func finish(_ presentation: Presentation) {
        guard dismissing == presentation else { return }
        dismissing = nil
    }

    mutating func detach(_ hostID: UUID) -> Bool {
        guard self.hostID == hostID else { return false }
        self.hostID = nil
        dismissing = nil
        return true
    }
}

/// SwiftUI may still read a destination binding or finish a gesture after another room opened.
@MainActor
struct RoomPlayerPresentation<Item: Identifiable> {
    let id: Item.ID?
    let current: () -> Item?
    var finishPreview: (() -> Void)? = nil
    let clear: (Transaction) -> Void

    var item: Binding<Item?> {
        Binding {
            guard let item = current(), item.id == id else { return nil }
            return item
        } set: { value, transaction in
            if value == nil { dismiss(in: transaction) }
        }
    }

    private func dismiss(in transaction: Transaction) {
        guard let id, current()?.id == id else { return }
        clear(transaction)
    }

    var swipeAction: RoomPlayerSwipeAction? {
        guard let id else { return nil }
        return RoomPlayerSwipeAction(id: id) { transaction in
            guard current()?.id == id else { return }
            if transaction.disablesAnimations { finishPreview?() }
            // UIKit can synchronously write the binding back while removing its entry.
            dismiss(in: transaction)
        }
    }
}

nonisolated struct RoomPlayerSwipeAction: Equatable {
    let id: AnyHashable
    let perform: @MainActor (Transaction) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }

    @MainActor func callAsFunction(afterPreview: Bool) {
        var transaction = Transaction()
        transaction.disablesAnimations = afterPreview
        perform(transaction)
    }
}
