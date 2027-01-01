import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
import SwiftUI

extension EnvironmentValues {
    @Entry var playlistGuideScheme: ColorScheme = .dark
    @Entry var playlistGuidePresented: Binding<Bool> = .constant(false)
}

struct PlaylistGuidePanel<Alternate: View>: View {
    let model: PlaylistTimelineModel
    let chat: Bool
    let configure: () -> Void
    @ViewBuilder let alternate: () -> Alternate
    @State private var selection = 0
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 24) {
                segment(chat ? "聊天" : "节目单", index: 0)
                segment(chat ? "节目单" : "频道信息", index: 1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, widthClass == .regular ? 20 : 16)
            .padding(.bottom, 4)
            if selection == (chat ? 1 : 0) {
                PlaylistTimeline(model: model, configure: configure)
            } else {
                alternate()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(uiColor: .systemBackground))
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
    let model: PlaylistTimelineModel
    let configure: () -> Void
    let close: () -> Void
    @Environment(\.horizontalSizeClass) private var widthClass

    var body: some View {
        GeometryReader { geometry in
            let margin = PlayerDetailChrome.drawerMargin
            let width = widthClass == .regular ? 380 : min(380, max(360, geometry.size.width * 0.44))
            ZStack(alignment: .trailing) {
                Color.black.opacity(0.46).ignoresSafeArea()
                    .contentShape(.rect).onTapGesture(perform: close)
                    .accessibilityHidden(true)
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Text("节目单").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button(action: close) {
                            Image(systemName: "xmark").font(.system(size: 14, weight: .bold))
                                .frame(width: 34, height: 34)
                                .background(.white.opacity(0.12), in: Circle())
                                .frame(width: 44, height: 44)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("关闭节目单")
                        .keyboardShortcut(.cancelAction)
                    }
                    .foregroundStyle(.white)
                    .padding(.leading, 20).padding(.trailing, 15)
                    PlaylistTimeline(model: model, drawer: true, configure: configure)
                }
                .frame(width: min(width, max(0, geometry.size.width - 2 * margin)))
                .playerDrawerSurface()
                .padding([.vertical, .trailing], margin)
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape, close)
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
        .environment(inheritedManager ?? PluginSourceManager())
        .environment(\.colorScheme, originalScheme)
    }
}
