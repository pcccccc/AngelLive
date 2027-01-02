import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
import SwiftUI

extension EnvironmentValues {
    @Entry var playlistGuideScheme: ColorScheme = .dark
    @Entry var playlistGuidePresented: Binding<Bool> = .constant(false)
}

struct PlaylistGuidePanel<Alternate: View>: View {
    @State var model: PlaylistTimelineModel
    let chat: Bool
    var sidebar = false
    @Environment(\.displayScale) private var displayScale
    let configure: () -> Void
    @ViewBuilder let alternate: () -> Alternate
    @State private var selection = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { bounds in
            let margin = sidebar ? 20 : PosterGridMetrics.pageMargin(for: bounds.size.width)
            if selection == (chat ? 1 : 0) {
                PlaylistTimeline(model: model, margin: margin, configure: configure) { segments }
            } else {
                VStack(spacing: 0) {
                    segments.padding(.horizontal, margin)
                    alternate()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .leading) {
            if sidebar {
                Color(uiColor: .separator).frame(width: 1 / displayScale)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    private var segments: some View {
        HStack(spacing: 24) {
            segment(chat ? "聊天" : "节目单", index: 0)
            segment(chat ? "节目单" : "频道信息", index: 1)
            Spacer(minLength: 0)
            ChannelBindingControl(model.picker, configure: model.phase == .unconfigured ? configure : nil)
        }
        .padding(.bottom, 4)
    }

    private func segment(_ text: String, index: Int) -> some View {
        let selected = selection == index
        return Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) { selection = index }
        } label: {
            Text(text)
                .font(.system(size: 17, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.primary : .secondary)
                .frame(minWidth: 44, minHeight: 44)
                .overlay(alignment: .bottom) {
                    if selected {
                        Capsule(style: .continuous).fill(Color.guideRGB(0xD84622)).frame(width: 20, height: 3.5)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct PlaylistGuideDrawer: View {
    @State var model: PlaylistTimelineModel
    let configure: () -> Void
    let close: () -> Void

    var body: some View {
        GeometryReader { geometry in
            let insets = geometry.safeAreaInsets
            let frame = PlaylistGuideLayout.drawerFrame(safeSize: geometry.size, top: insets.top,
                                                         bottom: insets.bottom, trailing: insets.trailing)
            ZStack {
                Color.black.opacity(0.46).ignoresSafeArea()
                    .contentShape(.rect).onTapGesture(perform: close)
                    .accessibilityHidden(true)
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Text("节目单").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                        Spacer()
                        ChannelBindingControl(model.picker, drawer: true,
                                              configure: model.phase == .unconfigured ? configure : nil)
                        Button(action: close) {
                            Image(systemName: "xmark").font(.system(size: 14, weight: .bold))
                                .frame(width: 34, height: 34)
                                .background(.white.opacity(0.12), in: Circle())
                                .frame(width: 44, height: 44)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("关闭节目单")
                        .accessibilityIdentifier("playlist.guide.close")
                        .keyboardShortcut(.cancelAction)
                    }
                    .foregroundStyle(.white)
                    .accessibilityElement(children: .contain)
                    .padding(.leading, 20).padding(.trailing, 15)
                    PlaylistTimeline(model: model, drawer: true, margin: 20, configure: configure) { EmptyView() }
                }
                .playerDrawerSurface()
                .frame(width: frame.width, height: frame.height)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape, close)
                .position(x: frame.midX, y: frame.midY)
            }
        }
    }
}

struct PlaylistGuideEditorSheet: View {
    let instance: PlaylistInstance
    @Environment(\.dismiss) private var dismiss
    @Environment(PluginSourceManager.self) private var inheritedManager: PluginSourceManager?
    @Environment(\.playlistGuideScheme) private var originalScheme

    var body: some View {
        NavigationStack {
            PlaylistEditorView(mode: .edit(instance), focusGuide: true)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                }
        }
        .playlistEditorPresentation()
        .environment(inheritedManager ?? PluginSourceManager())
        .environment(\.colorScheme, originalScheme)
    }
}
