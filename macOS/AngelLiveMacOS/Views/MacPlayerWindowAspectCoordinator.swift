import AppKit
import AngelLiveCore
import SwiftUI

/// Manages fixed-aspect-ratio resizing exclusively for standalone FullUI player windows.
///
/// Main browsing windows (single-page playback) and non-player surfaces (such as the VOD
/// work detail page) stay freely resizable. Fullscreen transitions never trigger `setFrame`.
@MainActor
final class MacPlayerWindowAspectController {
    private weak var window: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private var isPlaybackActive = false
    private var isFullscreenTransition = false
    private var isProgrammaticResize = false
    private var currentAspectRatio: CGSize = PlayerWindowAspectGeometry.defaultAspectRatio
    private var orientationMemory = PlayerWindowAspectGeometry.OrientationMemory()
    private var pendingNaturalSize: CGSize?
    private var pendingMediaKey: String?
    private var lastAppliedMediaKey: String?
    private var lastAppliedNaturalSize: CGSize?

    private static let unlockedMinContentSize = NSSize(width: 480, height: 320)

    private var isWindowFullscreen: Bool {
        guard let window else { return false }
        return isFullscreenTransition || window.styleMask.contains(.fullScreen)
    }

    private var currentWindowContentSize: CGSize {
        guard let window else { return .zero }
        return window.contentRect(forFrameRect: window.frame).size
    }

    func bind(to newWindow: NSWindow?) {
        guard window !== newWindow else {
            if isPlaybackActive {
                reassertAspectConstraintIfNeeded()
            }
            return
        }
        removeObservers()
        window = newWindow
        isFullscreenTransition = false
        guard let newWindow else { return }

        installObservers(for: newWindow)
        if isPlaybackActive {
            if !isWindowFullscreen, let pending = pendingNaturalSize {
                applyVideoAspectRatio(pending, mediaKey: pendingMediaKey ?? lastAppliedMediaKey ?? "window-bind")
            } else {
                applyCurrentAspectConstraint(resizeWindow: false)
            }
            scheduleReassert()
        }
    }

    func setPlaybackActive(_ active: Bool) {
        guard isPlaybackActive != active else {
            if active {
                reassertAspectConstraintIfNeeded()
            }
            return
        }
        isPlaybackActive = active
        if active {
            if window != nil, !isWindowFullscreen, let pending = pendingNaturalSize {
                applyVideoAspectRatio(pending, mediaKey: pendingMediaKey ?? lastAppliedMediaKey ?? "playback-active")
            } else {
                applyCurrentAspectConstraint(resizeWindow: false)
            }
            scheduleReassert()
        } else {
            resetForMediaChange()
            unlockWindowAspect()
        }
    }

    /// Resets per-item dedupe state when switching rooms/episodes inside the same player window,
    /// preserving the user's remembered landscape/portrait dimensions.
    func resetForMediaChange() {
        lastAppliedMediaKey = nil
        lastAppliedNaturalSize = nil
        pendingNaturalSize = nil
        pendingMediaKey = nil
        if isPlaybackActive {
            reassertAspectConstraintIfNeeded()
        }
    }

    func updateVideoNaturalSize(_ naturalSize: CGSize, mediaKey: String) {
        guard let sanitized = PlayerWindowAspectGeometry.sanitizedAspectRatio(from: naturalSize) else {
            return
        }
        if lastAppliedMediaKey == mediaKey,
           let previous = lastAppliedNaturalSize,
           PlayerWindowAspectGeometry.aspectRatiosMatch(previous, sanitized) {
            if isPlaybackActive {
                reassertAspectConstraintIfNeeded()
            }
            return
        }

        if !isPlaybackActive || isWindowFullscreen || window == nil {
            currentAspectRatio = sanitized
            pendingNaturalSize = sanitized
            pendingMediaKey = mediaKey
            return
        }

        applyVideoAspectRatio(sanitized, mediaKey: mediaKey)
    }

    func invalidate() {
        removeObservers()
        window = nil
        pendingNaturalSize = nil
        pendingMediaKey = nil
    }

    // MARK: - Window Constraint Application

    private func applyVideoAspectRatio(_ aspectRatio: CGSize, mediaKey: String) {
        guard let window else { return }

        // Save the window's current size under its outgoing orientation before reshaping.
        let currentContentSize = currentWindowContentSize
        let outgoingOrientation = PlayerWindowAspectGeometry.orientation(for: currentAspectRatio)
        let incomingOrientation = PlayerWindowAspectGeometry.orientation(for: aspectRatio)
        if currentContentSize.width > 0, currentContentSize.height > 0 {
            orientationMemory = PlayerWindowAspectGeometry.updatedMemory(
                orientationMemory,
                recording: currentContentSize,
                for: currentAspectRatio
            )
        }

        currentAspectRatio = aspectRatio
        lastAppliedMediaKey = mediaKey
        lastAppliedNaturalSize = aspectRatio
        pendingNaturalSize = nil
        pendingMediaKey = nil

        let visibleFrame = (window.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let chromeDelta = Self.chromeDelta(for: window)
        let maxContentBounds = CGSize(
            width: max(1, visibleFrame.width - chromeDelta.width),
            height: max(1, visibleFrame.height - chromeDelta.height)
        )

        let minContentSize = PlayerWindowAspectGeometry.minimumContentSize(
            for: aspectRatio,
            maxContentBounds: maxContentBounds
        )
        let targetContentSize = PlayerWindowAspectGeometry.fittedContentSize(
            for: aspectRatio,
            currentContentSize: currentContentSize,
            maxContentBounds: maxContentBounds,
            memory: orientationMemory
        )
        let targetFrame = PlayerWindowAspectGeometry.fittedWindowFrame(
            targetContentSize: targetContentSize,
            currentWindowFrame: window.frame,
            chromeDelta: chromeDelta,
            visibleScreenFrame: visibleFrame
        )

        let needsFrameUpdate = abs(targetFrame.width - window.frame.width) > 1.5
            || abs(targetFrame.height - window.frame.height) > 1.5
            || outgoingOrientation != incomingOrientation

        isProgrammaticResize = true
        defer { isProgrammaticResize = false }

        window.contentMinSize = minContentSize
        window.contentAspectRatio = aspectRatio
        if needsFrameUpdate {
            window.setFrame(targetFrame, display: true)
            window.contentAspectRatio = aspectRatio
        }
        orientationMemory = PlayerWindowAspectGeometry.updatedMemory(
            orientationMemory,
            recording: targetContentSize,
            for: aspectRatio
        )
    }

    private func applyCurrentAspectConstraint(resizeWindow: Bool) {
        guard let window, isPlaybackActive, !isWindowFullscreen else { return }
        let visibleFrame = (window.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let chromeDelta = Self.chromeDelta(for: window)
        let maxContentBounds = CGSize(
            width: max(1, visibleFrame.width - chromeDelta.width),
            height: max(1, visibleFrame.height - chromeDelta.height)
        )
        let minContentSize = PlayerWindowAspectGeometry.minimumContentSize(
            for: currentAspectRatio,
            maxContentBounds: maxContentBounds
        )
        window.contentMinSize = minContentSize
        window.contentAspectRatio = currentAspectRatio

        guard resizeWindow else { return }
        let currentContentSize = currentWindowContentSize
        let targetContentSize = PlayerWindowAspectGeometry.fittedContentSize(
            for: currentAspectRatio,
            currentContentSize: currentContentSize,
            maxContentBounds: maxContentBounds,
            memory: orientationMemory
        )
        let targetFrame = PlayerWindowAspectGeometry.fittedWindowFrame(
            targetContentSize: targetContentSize,
            currentWindowFrame: window.frame,
            chromeDelta: chromeDelta,
            visibleScreenFrame: visibleFrame
        )
        if abs(targetFrame.width - window.frame.width) > 1.5
            || abs(targetFrame.height - window.frame.height) > 1.5 {
            isProgrammaticResize = true
            defer { isProgrammaticResize = false }
            window.setFrame(targetFrame, display: true)
            window.contentAspectRatio = currentAspectRatio
        }
    }

    private func reassertAspectConstraintIfNeeded() {
        guard let window, isPlaybackActive, !isWindowFullscreen else { return }
        if !PlayerWindowAspectGeometry.aspectRatiosMatch(window.contentAspectRatio, currentAspectRatio, relativeTolerance: 0.001) {
            applyCurrentAspectConstraint(resizeWindow: false)
        }
    }

    private func unlockWindowAspect() {
        guard let window, !isWindowFullscreen else { return }
        // Setting contentResizeIncrements clears AppKit's mutually exclusive contentAspectRatio lock.
        window.contentMinSize = Self.unlockedMinContentSize
        window.contentResizeIncrements = NSSize(width: 1, height: 1)
    }

    private func scheduleReassert() {
        Task { @MainActor [weak self] in
            // SwiftUI WindowGroup finalizes initial scene sizing on the next main run-loop turn.
            self?.reassertAspectConstraintIfNeeded()
        }
    }

    // MARK: - Window Observers

    private func installObservers(for window: NSWindow) {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.willStartLiveResizeNotification,
            NSWindow.didEndLiveResizeNotification,
            NSWindow.didResizeNotification,
            NSWindow.willEnterFullScreenNotification,
            NSWindow.didEnterFullScreenNotification,
            NSWindow.willExitFullScreenNotification,
            NSWindow.didExitFullScreenNotification,
            NSWindow.willCloseNotification
        ]
        observers = names.map { name in
            center.addObserver(forName: name, object: window, queue: .main) { [weak self] notification in
                let eventName = notification.name
                MainActor.assumeIsolated {
                    self?.handleWindowNotification(eventName)
                }
            }
        }
    }

    private func removeObservers() {
        let center = NotificationCenter.default
        for observer in observers {
            center.removeObserver(observer)
        }
        observers.removeAll()
    }

    private func handleWindowNotification(_ name: Notification.Name) {
        switch name {
        case NSWindow.willStartLiveResizeNotification:
            if isPlaybackActive, !isWindowFullscreen {
                reassertAspectConstraintIfNeeded()
            }
        case NSWindow.didEndLiveResizeNotification:
            recordManualResizeIfApplicable()
        case NSWindow.didResizeNotification:
            if let window, !window.inLiveResize {
                recordManualResizeIfApplicable()
            }
        case NSWindow.willEnterFullScreenNotification:
            isFullscreenTransition = true
        case NSWindow.didEnterFullScreenNotification:
            isFullscreenTransition = false
        case NSWindow.willExitFullScreenNotification:
            isFullscreenTransition = true
        case NSWindow.didExitFullScreenNotification:
            isFullscreenTransition = false
            if isPlaybackActive {
                if let pending = pendingNaturalSize {
                    applyVideoAspectRatio(pending, mediaKey: pendingMediaKey ?? lastAppliedMediaKey ?? "fullscreen-exit")
                } else {
                    applyCurrentAspectConstraint(resizeWindow: false)
                }
            }
        case NSWindow.willCloseNotification:
            invalidate()
        default:
            break
        }
    }

    private func recordManualResizeIfApplicable() {
        guard window != nil,
              isPlaybackActive,
              !isProgrammaticResize,
              !isWindowFullscreen else { return }
        let contentSize = currentWindowContentSize
        guard contentSize.width > 0, contentSize.height > 0 else { return }
        orientationMemory = PlayerWindowAspectGeometry.updatedMemory(
            orientationMemory,
            recording: contentSize,
            for: currentAspectRatio
        )
    }

    private static func chromeDelta(for window: NSWindow) -> CGSize {
        let contentSize = window.contentRect(forFrameRect: window.frame).size
        let frameSize = window.frame.size
        guard contentSize.width > 0, contentSize.height > 0 else { return .zero }
        return CGSize(
            width: max(0, frameSize.width - contentSize.width),
            height: max(0, frameSize.height - contentSize.height)
        )
    }
}

private struct MacPlayerWindowAspectControllerKey: EnvironmentKey {
    static let defaultValue: MacPlayerWindowAspectController? = nil
}

extension EnvironmentValues {
    var macPlayerWindowAspectController: MacPlayerWindowAspectController? {
        get { self[MacPlayerWindowAspectControllerKey.self] }
        set { self[MacPlayerWindowAspectControllerKey.self] = newValue }
    }
}
