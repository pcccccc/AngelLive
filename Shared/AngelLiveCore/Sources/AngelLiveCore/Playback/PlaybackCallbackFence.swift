import Foundation

/// Identifies the playback attempt that issued a callback. LiveModel equality uses
/// the plugin and room ID, so a title or live-state update preserves the attempt.
public struct PlaybackCallbackFence: Equatable, Sendable {
    public let room: LiveModel
    private let requestGeneration: UUID
    private let selectionGeneration: UUID

    public init(room: LiveModel, requestGeneration: UUID, selectionGeneration: UUID) {
        self.room = room
        self.requestGeneration = requestGeneration
        self.selectionGeneration = selectionGeneration
    }

    public func accepts(current: Self, ended: Bool, cancelled: Bool) -> Bool {
        !ended && !cancelled && self == current
    }

    public func allowsErrorPresentation(current: Self, ended: Bool, cancelled: Bool, recovering: Bool) -> Bool {
        !recovering && accepts(current: current, ended: ended, cancelled: cancelled)
    }
}
