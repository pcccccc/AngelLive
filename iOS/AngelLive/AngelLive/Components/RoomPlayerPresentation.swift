import SwiftUI

extension View {
    /// A push shares its presentation with the source list. Keep the player's
    /// dark environment local and stop nested preferences at this boundary.
    @ViewBuilder func roomPlayerAppearance() -> some View {
        let player = environment(\.colorScheme, .dark)
            .preferredColorScheme(nil)
        #if os(iOS)
        if #available(iOS 27.0, *) {
            player.toolbarColorScheme(.dark, for: .statusBar)
        } else {
            player
        }
        #else
        player
        #endif
    }
}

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
    var prepareNonAnimatedDismiss: (() -> Void)? = nil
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
            if transaction.disablesAnimations { prepareNonAnimatedDismiss?() }
            dismiss(in: transaction)
        }
    }
}

/// The spring and its completion must agree on whether the source will be revealed.
enum RoomPlayerSwipeTarget {
    case rebound, exitFullscreen, dismiss

    init(travel: CGFloat, velocity: CGFloat, width: CGFloat, exitsFullscreen: Bool) {
        guard travel > width * 0.5 || velocity > 800 else {
            self = .rebound
            return
        }
        self = exitsFullscreen ? .exitFullscreen : .dismiss
    }

    func finish(afterPreview: Bool, dismissRoom: RoomPlayerSwipeAction?, onReturn: () -> Void) {
        guard self != .rebound else { return }
        if self == .dismiss, let dismissRoom {
            dismissRoom(afterPreview: afterPreview)
        } else {
            onReturn()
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
