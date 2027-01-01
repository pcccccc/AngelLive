import SwiftUI
import UIKit
import AngelLiveCore

extension TVPluginManagementView {
    var installSuccesses: Set<String> {
        Set(pluginSourceManager.installBatch.outcomes.compactMap { $0.value == .installed ? $0.key : nil })
    }

    var updateSuccesses: Set<String> {
        Set(pluginSourceManager.updateBatch.outcomes.compactMap { $0.value == .updated ? $0.key : nil })
    }
}

struct TVPluginFocusObserver: ViewModifier {
    let focus: FocusState<TVPluginFocus?>.Binding
    let changed: (TVPluginFocus?, TVPluginFocus?) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: focus.wrappedValue) { previous, next in changed(previous, next) }
    }
}

/// Removing the whole management tree can leave the root already hidden behind a cover.
/// SwiftUI dismantles this view when that tree is removed, even if a download still retains its state.
struct TVPluginConsentLifetime: UIViewRepresentable {
    let consent: PluginInstallConsentService

    func makeCoordinator() -> PluginInstallConsentService { consent }
    func makeUIView(context: Context) -> UIView { UIView() }
    func updateUIView(_ uiView: UIView, context: Context) {}

    static func dismantleUIView(_ uiView: UIView, coordinator: PluginInstallConsentService) {
        coordinator.endPresentation()
    }
}

struct TVPluginSelection: Identifiable {
    let id: String
}

enum TVPluginFocus: Hashable {
    case summary, sources, addSource, installAll, undo
    case installed(String), available(String)
    case detailAction, detailLogin, detailPin, detailRollback, detailUninstall, detailInformation
    case source(String), playlist(UUID), playlistName, playlistIcon, playlistURL, playlistGuide
    case directStream(String), streamTitle, streamURL, saveOnly
    case sourceAdd, sourceRefresh, sourceDelete, sourceDeleteAll, sourceBack, sourceEdit
    case inputMode(UnifiedSourceInputMode), inputField, inputAdd, inputCancel
}
