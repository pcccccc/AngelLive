import SwiftUI
import SharedAssets
import AngelLiveCore
import AngelLiveDependencies

extension LiveDetailPlayerView {
    func roomSwitchConfirmation(for room: LiveModel) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "checkmark")
                .foregroundStyle(PlayerDetailChrome.accent)
                .frame(width: 18)
                .accessibilityHidden(true)
            Text("已切换到 \(room.userName.orDash)")
                .lineLimit(1)
                .foregroundStyle(.white)
        }
        .font(.footnote.weight(.semibold))
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .frame(minHeight: 38)
        .background(.regularMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 1) }
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, PlayerDetailChrome.inset + PlayerChrome.controlSize)
        .allowsHitTesting(false)
    }

    func loadNextPortraitRoom(after room: LiveModel) async -> LiveModel? {
        let rooms = await category.loadMore()
        guard !Task.isCancelled, selectedRoomSource == .category else { return nil }
        return RoomSwitchCandidates.adjacentRoom(
            .next, for: .category, currentRoom: room,
            favorites: [], history: [], category: rooms
        )
    }

    func switchPortraitRoom(
        _ room: LiveModel, showsConfirmation: Bool, completion: @escaping (Bool) -> Void
    ) {
        switchRoom(room, showsConfirmation: showsConfirmation, portraitCompletion: completion)
    }

    var portraitRoomSwitcherSheet: some View {
        RoomSwitcherPanel(
            content: roomSwitcherContent,
            selectedSource: roomSourceSelection,
            isSheet: true,
            onSelect: selectPortraitRoom,
            onDismiss: { sheetPresented = false }
        )
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { sheetPresented = false }
        // Route taps on the exposed portion of the player to the dismiss backdrop.
        .presentationBackgroundInteraction(.enabled(upThrough: Self.roomSwitcherDetent))
    }

    private func roomSwitcherBackdrop(onTap: @escaping () -> Void) -> some View {
        Color.black.opacity(0.46)
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture(perform: onTap)
            .accessibilityHidden(true)
            .transition(.opacity)
    }

    func roomSwitcherOverlay(
        showsPortraitBackdrop: Bool, showsDrawer: Bool, geometry: GeometryProxy
    ) -> some View {
        // 保留覆盖层容器，让遮罩和抽屉分别执行插入、移除过渡。
        ZStack(alignment: .trailing) {
            if showsPortraitBackdrop {
                roomSwitcherBackdrop { sheetPresented = false }
            } else if showsDrawer {
                roomSwitcherBackdrop(onTap: dismissRoomSwitcher)
            }

            if showsDrawer {
                let margin = PlayerDetailChrome.drawerMargin
                let availableSize = geometry.size
                let width = min(roomSwitcherPanelWidth(for: availableSize), max(0, availableSize.width - 2 * margin))
                let offscreenX = (layoutDirection == .leftToRight ? 1 : -1) * (width + margin)
                roomSwitcherDrawer(width: width, geometry: geometry)
                    .padding([.vertical, .trailing], margin)
                    .transition(accessibilityReduceMotion ? .opacity : .offset(x: offscreenX).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.container)
    }

    private func roomSwitcherDrawer(width: CGFloat, geometry: GeometryProxy) -> some View {
        RoomSwitcherPanel(
            content: roomSwitcherContent,
            selectedSource: roomSourceSelection,
            trailingContentInset: roomSwitcherSensorInset(in: geometry),
            onSelect: selectDrawerRoom,
            onDismiss: dismissRoomSwitcher
        )
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, dismissRoomSwitcher)
        .frame(width: width)
        .playerDrawerSurface(concentricMinimumRadius: roomSwitcherCornerRadius(in: geometry))
        .environment(\.colorScheme, .dark)
        .modifier(RoomSwitcherDrawerSwipe(
            width: width, trailingClearance: PlayerDetailChrome.drawerMargin, onDismiss: dismissRoomSwitcher
        ))
    }

    private func roomSwitcherSensorInset(in geometry: GeometryProxy) -> CGFloat {
        guard let window = windowContext?.window, window.traitCollection.userInterfaceIdiom == .phone else { return 0 }
        let isLTR = layoutDirection == .leftToRight
        let sensorOnTrailing: UIInterfaceOrientation = isLTR ? .landscapeLeft : .landscapeRight
        // Track rotations while open and sample the window directly on the first drawer frame.
        let observedOrientation = switcherOrientation
        let currentOrientation = window.windowScene?.effectiveGeometry.interfaceOrientation ?? observedOrientation
        guard currentOrientation == sensorOnTrailing else { return 0 }
        let windowInset = isLTR ? window.safeAreaInsets.right : window.safeAreaInsets.left
        let existingTrailingInset = PlayerDetailChrome.drawerMargin + PlayerDetailChrome.inset
            + RoomSwitcherPanel.drawerRowPadding
        let allowedSafeAreaOverlap: CGFloat = 6
        let contentSafeInset = max(windowInset, geometry.safeAreaInsets.trailing) - allowedSafeAreaOverlap
        return max(0, contentSafeInset - existingTrailingInset)
    }

    private func roomSwitcherCornerRadius(in geometry: GeometryProxy) -> CGFloat {
        let margin = PlayerDetailChrome.drawerMargin
        if #available(iOS 27.0, *) {
            let safe = geometry.safeAreaInsets
            let left = layoutDirection == .leftToRight ? safe.leading : safe.trailing
            let viewport = CGRect(x: -left, y: -safe.top,
                                  width: geometry.size.width + safe.leading + safe.trailing,
                                  height: geometry.size.height + safe.top + safe.bottom)
            if let corners = geometry.concentricCornerRadii(in: viewport) {
                let radius = max(corners.topTrailing, corners.bottomTrailing)
                if radius > 0 { return max(0, radius - margin) }
            }
        }
        if #available(iOS 26.0, *), let window = windowContext?.window {
            let corner: UIRectCorner = layoutDirection == .leftToRight ? .topRight : .topLeft
            let radius = window.effectiveRadius(corner: corner)
            if radius > 0 { return max(0, radius - margin) }
        }
        return 26
    }

    var roomSwitcherDrawerAnimation: Animation {
        accessibilityReduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.32)
    }

    private func roomSwitcherPanelWidth(for size: CGSize) -> CGFloat {
        if horizontalSizeClass == .regular {
            return min(480, max(400, size.width * 0.46))
        }
        if size.width > size.height {
            return min(420, max(320, size.width * 0.48))
        }
        return max(300, size.width - 16)
    }

    func drawerSwipeAction(start: CGPoint, in window: UIWindow, geometry: GeometryProxy) -> PlayerPanAction? {
        let isLTR = layoutDirection == .leftToRight
        let fromLeading = isLTR ? start.x - window.bounds.minX : window.bounds.maxX - start.x
        guard GeneralSettingModel().enablePlayerGesture,
              fromLeading >= geometry.safeAreaInsets.leading + geometry.size.width * 0.55 else { return nil }
        return PlayerPanAction(
            kind: .openDrawer, axis: .horizontal, sign: isLTR ? -1 : 1,
            begin: { _ in }, update: { _ in },
            canEnd: { abs($0.x) > abs($0.y) * 1.5 },
            end: { travel, _ in
                guard travel >= 70 else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(roomSwitcherDrawerAnimation) { drawerPresented = true }
            },
            cancel: {}
        )
    }

    private func dismissRoomSwitcher() {
        withAnimation(roomSwitcherDrawerAnimation) {
            drawerPresented = false
        }
    }

    private func selectDrawerRoom(_ room: LiveModel) {
        guard drawerPresented else { return }
        dismissRoomSwitcher()
        switchRoom(room, showsConfirmation: false)
    }
}
