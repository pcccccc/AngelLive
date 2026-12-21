import AngelLiveCore
import AngelLiveDependencies
import SwiftUI

struct TVVodContainerView: View {
    let room: LiveModel
    let settings: GeneralSettingModel
    let resumeFromHistory: Bool
    let onExit: () -> Void

    @State private var model: VodPlaybackModel
    @State private var launch: Launch?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Launch {
        let episode: VodEpisode
        let sourceID: String?
        let detailProgress: TVVodWorkDetailView.DetailProgress
    }

    init(room: LiveModel, settings: GeneralSettingModel, resumeFromHistory: Bool = false, onExit: @escaping () -> Void) {
        self.room = room
        self.settings = settings
        self.resumeFromHistory = resumeFromHistory
        self.onExit = onExit
        _model = State(initialValue: VodHostRouting.model(for: room))
    }

    var body: some View {
        Group {
            #if canImport(KSPlayer)
            if resumeFromHistory || VodHostRouting.usesDirectPlayer(room) {
                TVVodPlayerView(room: room, model: model, sourceID: nil, settings: settings, onExit: onExit)
            } else {
                ZStack {
                    detailPage
                    if let launch {
                        TVVodPlayerView(room: room, model: model, episode: launch.episode, sourceID: launch.sourceID,
                                        settings: settings) {
                            withAnimation(TVFullUIMotion.detailCrossfade(reduceMotion: reduceMotion)) {
                                self.launch = nil
                            }
                        }
                        .transition(.opacity)
                        .zIndex(1)
                    }
                }
            }
            #else
            detailPage
            #endif
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .interactiveDismissDisabled()
        .onDisappear { model.cancel() }
    }

    private var detailPage: some View {
        TVVodWorkDetailView(room: room, model: model, frozenProgress: launch?.detailProgress, onExit: onExit) { episode, sourceID in
            withAnimation(TVFullUIMotion.detailCrossfade(reduceMotion: reduceMotion)) {
                launch = Launch(episode: episode, sourceID: sourceID, detailProgress: .init(model: model))
            }
        }
        .disabled(launch != nil)
        .allowsHitTesting(launch == nil)
        .accessibilityHidden(launch != nil)
        .tvFullUIBackCommand(enabled: launch == nil, perform: onExit)
    }
}
