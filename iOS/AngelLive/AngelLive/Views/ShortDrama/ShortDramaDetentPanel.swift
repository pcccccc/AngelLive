import AngelLiveCore
import SwiftUI

typealias ShortDramaPanelMetrics = PlayerChromeLayoutGeometry.ShortDramaPanelMetrics

/// 旋转仅切换容器。选集状态、播放意图和关闭后的恢复由播放器统一持有。
struct ShortDramaDetentPanel<Content: View>: View {
    let metrics: ShortDramaPanelMetrics
    let isPresented: Bool
    let onDismiss: () -> Void
    let onSheetDismissed: () -> Void
    @ViewBuilder let content: (_ availableWidth: CGFloat) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var detent = PresentationDetent.medium
    @State private var showsSheet = false

    var body: some View {
        ZStack(alignment: .trailing) {
            if metrics.isLandscape && isPresented {
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture(perform: onDismiss)
                    .accessibilityHidden(true)

                content(metrics.drawerWidth)
                    .playerDrawerSurface()
                    .frame(width: metrics.drawerWidth)
                    .modifier(RoomSwitcherDrawerSwipe(
                        width: metrics.drawerWidth, trailingClearance: metrics.trailingClearance, onDismiss: onDismiss
                    ))
                    .padding(.vertical, ShortDramaPanelMetrics.drawerVerticalInset)
                    .padding(.trailing, metrics.trailingClearance)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: isPresented && !metrics.isLandscape, initial: true) { _, show in
            if show { detent = typeSize.isAccessibilitySize ? .large : .medium }
            showsSheet = show
        }
        .sheet(isPresented: $showsSheet, onDismiss: onSheetDismissed) {
            GeometryReader { sheet in
                let width = min(sheet.size.width, 560)
                content(width)
                    .frame(width: width)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 20)
            }
            .playerSheetSurface()
            .presentationDetents([.medium, .large], selection: $detent)
            .presentationCompactAdaptation(.none)
            .preferredColorScheme(.dark)
        }
    }
}
