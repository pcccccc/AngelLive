import AppKit
internal import AVFoundation
import SwiftUI
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
#if canImport(KSPlayer)
import KSPlayer
#endif

extension MacRoomControls {
    func qualityMenu(_ lines: [LiveQualityModel]) -> some View {
        Menu {
            lineOptions(lines)
        } label: {
            MacPlayerName(qualityTitle, font: .systemFont(ofSize: 15, weight: .semibold), maximumWidth: 90)
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .accessibilityLabel(Text("清晰度，\(qualityTitle)"))
    }

    @ViewBuilder
    private func lineOptions(_ lines: [LiveQualityModel]) -> some View {
        if lines.count == 1, let line = lines.first {
            qualityOptions(line, index: 0, lines: lines)
        } else {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                let title = PlaybackDisplay.lineTitle(for: line, index: index)
                Menu(index == viewModel.currentCdnIndex ? "\(title)（当前）" : title) {
                    qualityOptions(line, index: index, lines: lines)
                }
            }
        }
    }

    private func qualityOptions(_ line: LiveQualityModel, index: Int, lines: [LiveQualityModel]) -> some View {
        ForEach(Array(line.qualitys.enumerated()), id: \.offset) { offset, quality in
            let title = PlaybackDisplay.qualityTitle(quality, in: lines)
            Button {
                viewModel.changePlayUrl(cdnIndex: index, urlIndex: offset, selectionOrigin: .user)
            } label: {
                if RoomPlaybackResolver.isLocked(quality) {
                    Label("\(title)（登录后可用）", systemImage: "lock.fill")
                } else if index == viewModel.currentCdnIndex, offset == viewModel.currentQualityIndex {
                    Label(title, systemImage: "checkmark")
                } else {
                    Text(title)
                }
            }
        }
    }

    var settingsMenu: some View {
        @Bindable var settings = playerSettings
        return Menu {
            Section("常用") {
                if !isOnDemand, viewModel.supportsDanmu {
                    Button { panel = .danmaku } label: { Label("弹幕", systemImage: "captions.bubble") }
                }
                if !isOnDemand {
                    Menu {
                        LiveSubtitleQuickControls(playback: viewModel.subtitlePlayback) {
                            subtitleActivationID = viewModel.subtitlePlayback.activationID
                            panel = .languages
                        }
                        Button("翻译与字幕设置…") { panel = .subtitles }
                    } label: {
                        Label("字幕与翻译", systemImage: "captions.bubble")
                    }
                }
                MacPlayerSleepTimerMenu(deadline: $closeDeadline)
            }
            if airPlayPlayer != nil || canOpenDLNA {
                Section("投屏") {
                    Menu {
                        if airPlayPlayer != nil {
                            Button("AirPlay 投屏…") { panel = .airPlay }
                        }
                        if canOpenDLNA {
                            Button("DLNA 投屏…") {
                                viewModel.revalidateDLNACastResource()
                                guard canOpenDLNA else { return }
                                if dlnaSession == nil { dlnaSession = DLNACastingSession() }
                                panel = .dlna
                            }
                        }
                    } label: {
                        Label("投屏", systemImage: "airplay.video")
                    }
                }
            }
            Section("更多") {
                Menu {
                    if isOnDemand, let lines = viewModel.currentRoomPlayArgs, !lines.isEmpty {
                        Menu("清晰度") { lineOptions(lines) }
                    }
                    Picker("默认画质", selection: $settings.defaultPlaybackQuality) {
                        ForEach(DefaultPlaybackQuality.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                } label: {
                    Label("播放设置", systemImage: "slider.horizontal.3")
                }
                Button { showVideoInfo = true } label: { Label("视频信息", systemImage: "info.circle") }
            }
        } label: { macPlayerIcon("gearshape") }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .accessibilityLabel("播放器设置")
            .help("播放器设置")
    }

    @ViewBuilder
    func panelContent(_ panel: Panel) -> some View {
        switch panel {
        case .danmaku:
            DanmakuSettingsPanel(viewModel: viewModel)
        case .subtitles:
            NavigationStack {
                TranslationSettingView()
            }
            .macSettingsSheetPresentation()
            .labelStyle(MacTranslationSettingLabelStyle())
            .frame(minWidth: 600, minHeight: 480, idealHeight: 580)
        case .languages:
            LiveSubtitleLanguageSelectionSheet(playback: viewModel.subtitlePlayback, activationID: subtitleActivationID)
                .macSettingsSheetPresentation()
        case .airPlay:
            MacPlayerAirPlaySheet(player: airPlayPlayer)
        case .dlna:
            if let dlnaSession {
                MacDLNADevicePickerSheet(session: dlnaSession, resource: viewModel.dlnaCastResource)
            }
        }
    }
}

struct MacRoomFavoriteButton: View {
    let viewModel: RoomInfoViewModel
    @Environment(AppFavoriteModel.self) private var favorites
    @Environment(ToastManager.self) private var toastManager: ToastManager?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isFavoriteLoading = false
    @State private var isFavoriteHovered = false

    var body: some View {
        let isFavorite = favorites.isFavorited(room: viewModel.currentRoom)
        Button { Task { await toggleFavorite() } } label: {
            macPlayerLineIcon { size, strokeWidth in
                KubaiLineIcon(.heart, isActive: isFavorite, size: size, strokeWidth: strokeWidth,
                              variant: isFavorite ? .fill : .outline,
                              color: isFavorite ? SharedAssets.Colors.appAccent : .white)
                    .scaleEffect(isFavoriteHovered && !reduceMotion ? 1.1 : 1)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isFavoriteHovered)
                    // @2x 下心形的可见中心比同组符号低约 2 px，只校正字形。
                    .offset(y: -1)
            }
            .opacity(isFavoriteLoading ? 0.4 : 1)
        }
        .onHover { isFavoriteHovered = $0 }
        .disabled(isFavoriteLoading)
        .accessibilityLabel(isFavorite ? "取消收藏" : "收藏")
        .help(isFavorite ? "取消收藏" : "收藏")
    }

    private func toggleFavorite() async {
        guard !isFavoriteLoading else { return }
        let target = viewModel.currentRoom
        let wasFavorite = favorites.isFavorited(room: target)
        isFavoriteLoading = true
        defer { isFavoriteLoading = false }
        do {
            if wasFavorite { try await favorites.removeFavoriteRoom(room: target) }
            else { try await favorites.addFavorite(room: target) }
            toastManager?.show(
                icon: wasFavorite ? "heart.slash.fill" : "heart.fill",
                message: wasFavorite ? "已取消收藏" : "收藏成功", type: wasFavorite ? .info : .success
            )
        } catch {
            toastManager?.show(
                icon: "xmark.circle.fill",
                message: "收藏操作失败：\(FavoriteService.formatErrorCode(error: error))", type: .error
            )
        }
    }
}
