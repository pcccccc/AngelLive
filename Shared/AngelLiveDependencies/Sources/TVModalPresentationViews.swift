import SwiftUI
import AngelLiveCore

#if os(tvOS)
public extension EnvironmentValues {
    @Entry var tvSpeechResourcesPresented: Binding<Bool>?
    #if DEBUG
    @Entry var tvUIAuditSubtitleLanguages: [Locale]? = nil
    @Entry var tvUIAuditSpeechSettings: LiveSubtitleSettings? = nil
    #endif
}

private extension EnvironmentValues {
    @Entry var tvModalBackSource: UUID?
}

extension View {
    @ViewBuilder
    func tvSubtitleReadableCopy() -> some View {
        if #available(tvOS 26.0, *) {
            lineHeight(.multiple(factor: 1.45))
        } else {
            lineSpacing(10)
        }
    }
}

/// A presenter can disappear temporarily beneath its own full-screen cover.
/// Tying the registration to its SwiftUI identity also handles permanent removal.
@MainActor
private final class TVModalBackSource: ObservableObject {
    let id = UUID()

    isolated deinit { TVBackCommandInput.endModal(id) }
}

private struct TVModalPresenter<Modal: View>: ViewModifier {
    @Binding var isPresented: Bool
    let onDismiss: () -> Void
    @ViewBuilder var modal: () -> Modal
    @StateObject private var source = TVModalBackSource()

    private func registerModal() {
        let presentation = $isPresented
        TVBackCommandInput.beginModal(source.id) { presentation.wrappedValue = false }
    }

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: $isPresented, onDismiss: {
                TVBackCommandInput.endModal(source.id)
                onDismiss()
            }) {
                modal()
                    .environment(\.tvModalBackSource, source.id)
                    .presentationBackground(.clear)
                    .interactiveDismissDisabled()
                    .onAppear {
                        if isPresented { registerModal() }
                    }
            }
            .onChange(of: isPresented, initial: true) { _, presented in
                if presented {
                    registerModal()
                } else {
                    TVBackCommandInput.markModalClosing(source.id)
                }
            }
    }
}

public extension View {
    func tvModalPresentation<Modal: View>(
        isPresented: Binding<Bool>, onDismiss: @escaping () -> Void,
        @ViewBuilder modal: @escaping () -> Modal
    ) -> some View {
        modifier(TVModalPresenter(isPresented: isPresented, onDismiss: onDismiss, modal: modal))
    }
}

/// One clipped reading area beneath a fixed header for tvOS dialogs.
public struct TVModalCard<Content: View>: View {
    let title: String
    let subtitle: String
    let closeIdentifier: String
    let onClose: () -> Void
    let content: Content
    @Environment(\.tvModalBackSource) private var modalSource
    @FocusState private var closeFocused: Bool
    @State private var contentHeight: CGFloat?

    public init(title: String, subtitle: String, closeIdentifier: String, onClose: @escaping () -> Void,
                @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.closeIdentifier = closeIdentifier
        self.onClose = onClose
        self.content = content()
    }

    public var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .center, spacing: 20) {
                    Text(title)
                        .font(.system(size: 38, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    Button {
                        if let modalSource { TVBackCommandInput.markModalClosing(modalSource) }
                        onClose()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 22, weight: .bold))
                            .frame(width: 50, height: 50)
                    }
                    .buttonStyle(TVModalControlStyle(isFocused: closeFocused, circular: true))
                    .focused($closeFocused)
                    .accessibilityLabel("关闭")
                    .accessibilityIdentifier(closeIdentifier)
                }
                Text(subtitle)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .tvSubtitleReadableCopy()
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 12) { content }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 6)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .frame(maxHeight: contentHeight)
                .scrollBounceBehavior(.basedOnSize)
            }
            .font(.system(size: 26))
            .foregroundStyle(.white)
            .padding(36)
            .frame(maxWidth: 920)
            .background(.black.opacity(0.65), in: .rect(cornerRadius: 28))
            .background(.ultraThinMaterial, in: .rect(cornerRadius: 28))
            .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(.white.opacity(0.2)).allowsHitTesting(false) }
            .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
            .padding(48)
            .focusSection()
        }
        .environment(\.colorScheme, .dark)
        .defaultFocus($closeFocused, true)
        .onAppear { closeFocused = true }
        .tvBackCommand(source: modalSource, perform: onClose)
    }
}

private struct TVModalControlStyle: ButtonStyle {
    let isFocused: Bool
    var circular = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isFocused ? Color.black : .white)
            .background {
                RoundedRectangle(cornerRadius: circular ? 25 : 14)
                    .fill(isFocused ? Color.white : .white.opacity(configuration.isPressed ? 0.22 : 0.12))
            }
    }
}

public struct TVModalRow<Label: View>: View {
    let action: () -> Void
    let label: Label
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled

    public init(action: @escaping () -> Void, @ViewBuilder label: () -> Label) {
        self.action = action
        self.label = label()
    }

    public var body: some View {
        Button(action: action) {
            label
                .font(.system(size: 26, weight: .medium))
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 70, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(TVModalControlStyle(isFocused: focused))
        .opacity(enabled ? 1 : 0.77)
        .focused($focused)
    }
}
#endif
