import AngelLiveCore
import SwiftUI
import SharedAssets
import UIKit

struct LandscapePlayerLayout {
    static let edgeInset: CGFloat = 16
    static let progressGap: CGFloat = 8

    let insets: EdgeInsets
    let lockInset: CGFloat
    let defersSystemGestures: Bool
    let safeAreaBottom: CGFloat
    private let cornerRadius: CGFloat?
    private let safeInsets: EdgeInsets
    private let windowSafeTop: CGFloat
    private let windowSafeLeading: CGFloat
    private let windowSafeBottom: CGFloat
    private let windowSafeTrailing: CGFloat
    private let direction: LayoutDirection

    init(geometry: GeometryProxy, window: UIWindow?, direction: LayoutDirection) {
        let safe = geometry.safeAreaInsets
        let windowSafe = window?.safeAreaInsets ?? .zero
        let left = direction == .leftToRight ? safe.leading : safe.trailing
        let right = direction == .leftToRight ? safe.trailing : safe.leading
        let fullBounds = CGRect(x: -left, y: -safe.top,
                                width: geometry.size.width + left + right,
                                height: geometry.size.height + safe.top + safe.bottom)
        let isDisplayFullscreen = Self.coversDisplay(window)
        defersSystemGestures = isDisplayFullscreen
        safeAreaBottom = safe.bottom
        safeInsets = safe
        self.direction = direction

        let windowLeading = direction == .leftToRight ? windowSafe.left : windowSafe.right
        let windowTrailing = direction == .leftToRight ? windowSafe.right : windowSafe.left
        windowSafeTop = windowSafe.top
        windowSafeLeading = windowLeading
        windowSafeBottom = windowSafe.bottom
        windowSafeTrailing = windowTrailing
        var concentricEdge: CGFloat?
        var resolvedCornerRadius: CGFloat?

        // SDK 27 resolves the system container shape at the full viewport bounds.
        // At zero corner offset the resolved radius is the container radius itself.
        if #available(iOS 27.0, *), isDisplayFullscreen,
           window?.traitCollection.userInterfaceIdiom == .phone,
           let corners = geometry.concentricCornerRadii(in: fullBounds) {
            let radius = min(corners.topLeading, corners.topTrailing,
                             corners.bottomLeading, corners.bottomTrailing)
            let largest = max(corners.topLeading, corners.topTrailing,
                              corners.bottomLeading, corners.bottomTrailing)
            if radius >= PlayerChrome.controlSize / 2, largest - radius < 0.5 {
                resolvedCornerRadius = radius
                concentricEdge = radius - PlayerChrome.controlSize / 2
            }
        }
        cornerRadius = resolvedCornerRadius

        let resolved = PlayerChromeLayoutGeometry.landscapeInsets(
            concentricEdge: concentricEdge,
            safeTop: safe.top,
            safeLeading: safe.leading,
            safeBottom: safe.bottom,
            safeTrailing: safe.trailing,
            windowTop: windowSafe.top,
            windowLeading: windowLeading,
            windowBottom: windowSafe.bottom,
            windowTrailing: windowTrailing,
            edgeInset: Self.edgeInset,
            statusBottomEdge: LandscapePlayerStatus.bottomEdge
        )
        insets = EdgeInsets(
            top: resolved.top,
            leading: resolved.leading,
            bottom: resolved.bottom,
            trailing: resolved.trailing
        )
        lockInset = direction == .leftToRight ? resolved.leading : resolved.trailing
    }

    func shortDramaChromeInsets(
        viewportSize: CGSize,
        videoNaturalSize: CGSize?
    ) -> (insets: EdgeInsets, lockInset: CGFloat) {
        let resolved = PlayerChromeLayoutGeometry.shortDramaLandscapeChromeInsets(
            viewportSize: viewportSize,
            videoNaturalSize: videoNaturalSize,
            cornerRadius: cornerRadius,
            safeTop: safeInsets.top,
            safeLeading: safeInsets.leading,
            safeBottom: safeInsets.bottom,
            safeTrailing: safeInsets.trailing,
            windowTop: windowSafeTop,
            windowLeading: windowSafeLeading,
            windowBottom: windowSafeBottom,
            windowTrailing: windowSafeTrailing,
            controlSize: PlayerChrome.controlSize,
            edgeInset: Self.edgeInset,
            statusBottomEdge: LandscapePlayerStatus.bottomEdge
        )
        let edgeInsets = EdgeInsets(
            top: resolved.top,
            leading: resolved.leading,
            bottom: resolved.bottom,
            trailing: resolved.trailing
        )
        let resolvedLockInset = direction == .leftToRight ? resolved.leading : resolved.trailing
        return (edgeInsets, resolvedLockInset)
    }

    var bottomControlBand: CGFloat { insets.bottom + PlayerChrome.controlSize }

    static func coversDisplay(_ window: UIWindow?) -> Bool {
        guard let window, let screen = window.windowScene?.screen else { return false }
        let display = screen.coordinateSpace.bounds
        let frame = window.convert(window.bounds, to: screen.coordinateSpace)
        return abs(frame.minX - display.minX) < 1 && abs(frame.minY - display.minY) < 1
            && abs(frame.maxX - display.maxX) < 1 && abs(frame.maxY - display.maxY) < 1
    }
}

extension EnvironmentValues {
    @Entry var landscapePlayerLayout: LandscapePlayerLayout? = nil
    @Entry var playerShowsRoomBanner = false
}

struct PlayerStatusBar: ViewModifier {
    let isLandscapeFullscreen: Bool
    var hidesOutsideLandscape = false

    func body(content: Content) -> some View {
        let hidden = isLandscapeFullscreen || hidesOutsideLandscape
        if #available(iOS 27.0, *) {
            content.toolbarVisibility(hidden ? .hidden : .automatic, for: .statusBar)
        } else {
            content.statusBarHidden(hidden)
        }
    }
}

struct LandscapePlayerLock: View {
    let isLocked: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            KubaiLineIcon(isLocked ? .lock : .lockOpen, trigger: isLocked, size: 22, strokeWidth: 2.2,
                          variant: isLocked ? .fill : .outline, color: .white)
                .frame(width: PlayerChrome.controlSize, height: PlayerChrome.controlSize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .playerGlass(in: Circle())
        .accessibilityLabel(isLocked ? "解锁" : "锁定")
    }
}
