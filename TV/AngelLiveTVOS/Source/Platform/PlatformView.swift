import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
import SwiftUI

extension LiveType: @retroactive Identifiable {
    public var id: String { rawValue }
}

struct PlatformView: View {
    let platforms: PlatformViewModel
    @State private var selectedPlatform: Platformdescription?
    @FocusState private var firstSourceFocused: Bool
    @Environment(AppState.self) private var appViewModel

    var body: some View {
        ZStack {
            if appViewModel.capabilities.hasAnyPlayableSource {
                TVFullPlatformGrid(
                    platforms: platforms,
                    catalogRevision: appViewModel.pluginAvailability.catalogRevision,
                    open: { selectedPlatform = $0 },
                    addSource: addSource
                )
            } else {
                FullUIEmptyStateView(icon: .puzzle, surface: .page, title: "还没有内容来源") {
                    Text("支持直接添加 m3u8 / flv 直播流链接、M3U 播放列表或订阅源，可用手机扫码快速输入。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .tvReadableCopy(centered: true)

                    Button("添加来源或链接", systemImage: "plus", action: addSource)
                        .buttonStyle(TVFullUIPillButtonStyle(idleFill: .white.opacity(0.18)))
                        .focusEffectDisabled()
                        .focused($firstSourceFocused)
                        .accessibilityIdentifier("platform.source.first")
                }
                .padding(.horizontal, TVFullUILayout.horizontalSafeArea)
                .padding(.vertical, TVFullUILayout.verticalSafeArea)
                .ignoresSafeArea(.container)
                .background { TVFullUICanvasBackground() }
                .focusSection()
                .defaultFocus($firstSourceFocused, true)
            }
        }
        // The detail remains presented if its last local item is removed.
        .fullScreenCover(item: $selectedPlatform, content: platformDestination)
    }

    private func addSource() {
        appViewModel.isAddingSource = true
    }

    @ViewBuilder
    private func platformDestination(_ platform: Platformdescription) -> some View {
        if appViewModel.generalSettingsViewModel.generalDisableMaterialBackground {
            ListMainView(platform: platform, appViewModel: appViewModel)
                .background(Color("sl-background", bundle: nil))
                .id("\(platform.id)-\(PlatformAPITokenService.shared.contentRevision)")
        } else {
            ListMainView(platform: platform, appViewModel: appViewModel)
                .id("\(platform.id)-\(PlatformAPITokenService.shared.contentRevision)")
        }
    }
}

struct TVFullPlatformGrid: View {
    let platforms: PlatformViewModel
    let catalogRevision: UInt
    let open: (Platformdescription) -> Void
    var addSource: (() -> Void)? = nil

    @FocusState private var focus: FocusTarget?
    @State private var drawer: Drawer?
    @State private var returnFocus: FocusTarget?
    @State private var playlistArtworkRevision: UInt = 0
    @Environment(\.platformAppearanceLibrary) private var library
    private var store: PlatformAppearanceStore { library?.store ?? .shared }

    private enum FocusTarget: Hashable {
        case toolbar, addSource
        case card(String)
    }

    private enum Drawer: Hashable, Identifiable {
        case page
        case card(String)

        var id: Self { self }

        var platformID: String? {
            guard case let .card(id) = self else { return nil }
            return id
        }
    }

    private let horizontalInset = TVFullUILayout.horizontalSafeArea

    var body: some View {
        let ordered = platforms.orderedPlatforms(in: store)
        GeometryReader { geometry in
            grid(ordered, topInset: max(0, TVFullUILayout.verticalSafeArea - geometry.safeAreaInsets.top))
        }
        .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
        .background { TVFullUICanvasBackground() }
        .fullScreenCover(item: $drawer, onDismiss: restoreFocus) { presentedDrawer in
            TVPlatformAppearanceDrawer(
                platforms: platforms,
                initialPlatformID: presentedDrawer.platformID,
                onClose: { setDrawer(nil) }
            )
            .presentationBackground(.clear)
            .environment(\.platformAppearanceLibrary, library)
            .interactiveDismissDisabled()
        }
        .onReceive(NotificationCenter.default.publisher(for: .playlistInstancesDidChange)) { _ in
            playlistArtworkRevision &+= 1
        }
    }

    private func restoreFocus() {
        guard drawer == nil, let target = returnFocus else { return }
        if case let .card(id) = target, !platforms.platformInfo.contains(where: { $0.pluginId == id }) {
            focus = .toolbar
        } else {
            focus = target
        }
        returnFocus = nil
    }

    private func grid(_ ordered: [Platformdescription], topInset: CGFloat) -> some View {
        let snapshot = store.snapshot
        let order = ordered.map(\.pluginId)
        return ScrollView {
            HStack(spacing: 24) {
                Spacer(minLength: 0)
                Button("页面外观", systemImage: "slider.horizontal.3") {
                    openDrawer(.page, from: .toolbar)
                }
                .buttonStyle(TVFullUIPillButtonStyle(idleFill: .white.opacity(0.08)))
                .focusEffectDisabled()
                .disabled(!store.isReady)
                .focused($focus, equals: .toolbar)
                .accessibilityIdentifier("platform.appearance.open")

                if let addSource {
                    Button("添加来源", systemImage: "plus", action: addSource)
                        .buttonStyle(TVFullUIPillButtonStyle(idleFill: .white.opacity(0.18)))
                        .focusEffectDisabled()
                        .focused($focus, equals: .addSource)
                        .accessibilityIdentifier("platform.source.add")
                }
            }
            .focusSection()
            .padding(.horizontal, horizontalInset)
            .padding(.top, topInset)
            .padding(.bottom, 32)

            PlatformAppearanceGridLayout(
                idiom: .tv, density: snapshot.gridDensity, aspect: snapshot.cardAspect,
                metrics: snapshot.metrics(for: .tv), spacing: TVFullUILayout.gridCardSpacing,
                horizontalPadding: horizontalInset
            ) {
                ForEach(ordered) { platform in
                    let appearance = TVPlatformIconProvider.cardAppearance(for: platform, in: snapshot)
                    let target = FocusTarget.card(platform.pluginId)
                    TVPlatformGridButton(
                        platform: platform, appearance: appearance, snapshot: snapshot,
                        catalogRevision: artworkRevision(for: platform)
                    ) {
                        if drawer == nil { open(platform) }
                    }
                    .focused($focus, equals: target)
                    .contextMenu {
                        if store.isReady, drawer == nil {
                            PlatformAppearanceCardActions(pluginID: platform.pluginId, orderedIDs: order) {
                                openDrawer(.card(platform.pluginId), from: target)
                            }
                        }
                    }
                    .accessibilityLabel(Text(verbatim: platform.title))
                    .accessibilityValue(Text(verbatim: platform.descripiton))
                    .accessibilityIdentifier("platform.card.\(platform.pluginId)")
                    .platformAppearanceGridSpan(appearance.spansTwoColumns)
                }
            }
            .focusSection()
            .padding(.bottom, TVFullUILayout.verticalSafeArea)
        }
        .scrollClipDisabled()
    }

    private func artworkRevision(for platform: Platformdescription) -> UInt {
        let revision = catalogRevision
        return PlaylistPlatformIdentity.isPlaylist(platform.liveType) ? revision &+ playlistArtworkRevision : revision
    }

    private func openDrawer(_ drawer: Drawer, from target: FocusTarget) {
        guard self.drawer == nil else { return }
        returnFocus = target
        setDrawer(drawer)
    }

    // Only the cover itself is instantaneous. Its contents own both transitions.
    private func setDrawer(_ value: Drawer?) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { drawer = value }
    }
}

private struct TVPlatformGridButton: View {
    let platform: Platformdescription
    let appearance: PlatformCardAppearanceOverride
    let snapshot: PlatformAppearanceSnapshot
    let catalogRevision: UInt
    let open: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var raised = false

    var body: some View {
        Button(action: open) {
            TVPlatformGridLabel(
                platform: platform, appearance: appearance, snapshot: snapshot, catalogRevision: catalogRevision,
                raised: $raised
            )
        }
        .buttonStyle(.card)
        .focusEffectDisabled(reduceMotion)
        .buttonBorderShape(.roundedRectangle(radius: snapshot.cardCornerRadius(for: .tv)))
        .zIndex(raised ? 1 : 0)
    }
}

private struct TVPlatformGridLabel: View {
    let platform: Platformdescription
    let appearance: PlatformCardAppearanceOverride
    let snapshot: PlatformAppearanceSnapshot
    let catalogRevision: UInt
    @Binding var raised: Bool
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        PlatformAppearanceCard(
            pluginID: platform.pluginId, title: platform.title, liveType: platform.liveType,
            appearance: appearance, snapshot: snapshot, idiom: .tv,
            defaultBackground: .shared("platform-bg"),
            catalogRevision: catalogRevision, isFocused: isFocused,
            tvFocusOverlay: focusDescription
        )
        // Only this button needs the lift order. Siblings never observe the grid's current focus.
        .onChange(of: isFocused, initial: true) { _, focused in raised = focused }
    }

    private func focusDescription(_ context: PlatformAppearanceFocusOverlayContext) -> some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            // The five-column compact preset can be shorter than the 180 pt custom minimum.
            let inset: CGFloat = 24
            let verticalInset = max(0, inset - max(0, 180 - height) / 2)
            let headerHeight = min(52, max(44, height * 0.21))
            let arrowSize: CGFloat = 24
            let headerGap: CGFloat = 12
            // Light artwork from a dark card can disappear on the white focus surface.
            let wordmark = context.logoMode == .auto && !context.usesLightArtwork ? context.smallWordmark : nil
            let description = platform.descripiton.trimmingCharacters(in: .whitespacesAndNewlines)

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    if let wordmark {
                        let available = max(0, proxy.size.width - 2 * inset - headerGap - arrowSize)
                        let naturalWidth = headerHeight * CGFloat(wordmark.width) / CGFloat(wordmark.height)
                        Image(decorative: wordmark, scale: 1)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .frame(width: min(available, naturalWidth), height: headerHeight, alignment: .leading)
                    } else {
                        context.icon(pluginID: platform.pluginId, title: platform.title, side: 44)
                    }
                    Spacer(minLength: headerGap)
                    Image(systemName: "arrow.up.forward")
                        .font(.system(size: arrowSize, weight: .regular))
                        .foregroundStyle(TVFullUISurface.focusForeground)
                        .frame(width: arrowSize)
                }
                .frame(height: wordmark == nil ? 44 : headerHeight)

                Spacer(minLength: 16)

                VStack(alignment: .leading, spacing: 4) {
                    if appearance.titleVisibility != .hidden {
                        Text(verbatim: platform.title)
                            .font(.system(size: 30, weight: .bold))
                            .foregroundStyle(TVFullUISurface.focusForeground)
                            .lineLimit(1)
                    }
                    if !description.isEmpty {
                        Text(verbatim: description)
                            .font(.system(size: 23, weight: .regular))
                            .foregroundStyle(TVFullUISurface.focusForeground)
                            .lineLimit(height < 220 ? 1 : 2)
                            .tvReadableCopy()
                    }
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, inset)
            .padding(.vertical, verticalInset)
            .background(TVFullUISurface.focusFill)
        }
        .environment(\.colorScheme, .light)
    }
}

private struct TVPlatformAppearanceDrawer: View {
    let platforms: PlatformViewModel
    let initialPlatformID: String?
    let onClose: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isVisible = false

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .trailing) {
                TVFullUISurface.drawerScrim
                    .opacity(isVisible ? 1 : 0)
                    .accessibilityHidden(true)

                if isVisible {
                    TVPlatformAppearanceControls(
                        platforms: platforms,
                        initialPlatformID: initialPlatformID,
                        onClose: dismissDrawer
                    )
                    .tvPlayerPanelSurface()
                    .tvPlayerPanelFrame(in: geometry.size)
                    .transition(.tvRightDrawerTransition(reduceMotion: reduceMotion))
                    .zIndex(1)
                }
            }
        }
        .ignoresSafeArea()
        .task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            withAnimation(TVFullUIMotion.drawerPresent(reduceMotion: reduceMotion)) {
                isVisible = true
            }
        }
    }

    private func dismissDrawer() {
        guard isVisible else { return }
        withAnimation(TVFullUIMotion.drawerDismiss(reduceMotion: reduceMotion), completionCriteria: .removed) {
            isVisible = false
        } completion: {
            onClose()
        }
    }
}
