import SwiftUI
import AppKit
import AngelLiveDependencies

import KSPlayer
import KSPlayerUI

/// FullUI keeps window geometry under the host and user's control across player lifetimes.
/// This follows KSVideoPlayer's make/update/reset path without its teardown aspect-ratio write.
@MainActor
struct MacFullUIVideoPlayer: NSViewRepresentable, @MainActor Equatable {
    typealias Coordinator = KSVideoPlayer.Coordinator

    @ObservedObject var coordinator: Coordinator
    let url: URL
    let options: KSOptions
    var onLayerAttached: ((KSPlayerLayer) -> Void)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.url == rhs.url && lhs.coordinator === rhs.coordinator && lhs.options === rhs.options
    }

    func makeCoordinator() -> Coordinator { coordinator }

    func makeNSView(context: Context) -> NSView {
        makePlayerView(using: context.coordinator)
    }

    func updateNSView(_ view: NSView, context: Context) {
        coordinator.playerLayer?.updateUIView(view)
        if context.coordinator.playerLayer?.url != url {
            _ = makePlayerView(using: context.coordinator)
        }
    }

    private func makePlayerView(using coordinator: Coordinator) -> NSView {
        let view = coordinator.makeView(url: url, options: options)
        if let layer = coordinator.playerLayer { onLayerAttached?(layer) }
        return view
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.resetPlayer()
    }

    func onStateChanged(_ handler: @escaping (KSPlayerLayer, KSPlayerState) -> Void) -> Self {
        coordinator.onStateChanged = handler
        return self
    }

    func onFinish(_ handler: @escaping (KSPlayerLayer, Error?) -> Void) -> Self {
        coordinator.onFinish = handler
        return self
    }
}
