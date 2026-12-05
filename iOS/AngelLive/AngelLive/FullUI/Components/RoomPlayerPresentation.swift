import SwiftUI

/// SwiftUI may still read a destination binding or finish a gesture after another room opened.
@MainActor
struct RoomPlayerPresentation<Item: Identifiable> {
    let id: Item.ID?
    let current: () -> Item?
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
        return RoomPlayerSwipeAction(id: id, perform: dismiss)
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
