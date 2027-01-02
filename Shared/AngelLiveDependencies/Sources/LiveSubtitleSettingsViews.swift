import SwiftUI
import AngelLiveCore

/// Room controls expose a language choice only after audio detection was inconclusive.
@MainActor
public struct LiveSubtitleQuickControls: View {
    private let playback: LiveSubtitlePlaybackState
    private let onChooseLanguage: () -> Void

    public init(playback: LiveSubtitlePlaybackState, onChooseLanguage: @escaping () -> Void) {
        self.playback = playback
        self.onChooseLanguage = onChooseLanguage
    }

    public var body: some View {
        let activationID = playback.activationID
        return Group {
            if playback.isEnabled {
                Button("关闭实时字幕") { playback.stop() }
                switch playback.phase {
                case .compatiblePlayerRequired:
                    if let message = playback.statusMessage { Text(message) }
                    Button("确认中断并用兼容内核重开") {
                        playback.requestCompatiblePlayer(activationID: activationID)
                    }
                case .manualSelectionRequired:
                    Button("选择主播语言…", action: onChooseLanguage)
                case .modelDownloadRequired:
                    Button("下载字幕识别文件并继续") {
                        playback.prepareResources(activationID: activationID)
                    }
                case .speechResourcesRequired:
                    Button("下载\(playback.sourceLanguageDisplayName ?? "系统")语音包并继续") {
                        playback.prepareResources(activationID: activationID)
                    }
                case .failed:
                    if let message = playback.statusMessage {
                        Text(message)
                    }
                    Button("重试实时字幕") {
                        playback.startAutomatically(activationID: activationID)
                    }
                default:
                    if let message = playback.statusMessage {
                        Text(message)
                    }
                }
            } else {
                Button("开启实时字幕") {
                    playback.startAutomatically(activationID: activationID)
                }
            }
            @Bindable var display = LiveSubtitleSettings.shared
            Toggle("双语字幕", isOn: $display.bilingualDisplayEnabled)
        }
    }
}

/// The real Speech catalog is loaded only when a manual recovery is needed.
@MainActor
public struct LiveSubtitleLanguageOptions: View {
    private let playback: LiveSubtitlePlaybackState
    private let activationID: UUID
    private let onSelection: () -> Void
    #if os(tvOS)
    #if DEBUG
    @Environment(\.tvUIAuditSubtitleLanguages) private var auditLanguages
    #endif
    #else
    @Environment(\.usesPlayerSheets) private var usesPlayerSheets
    #if os(macOS)
    @Environment(\.usesMacSettingsPresentation) private var usesSettingsPresentation
    #else
    private let usesSettingsPresentation = false
    #endif
    #endif
    @State private var languages: [Locale] = []
    @State private var isLoading = true

    public init(playback: LiveSubtitlePlaybackState, activationID: UUID, onSelection: @escaping () -> Void = {}) {
        self.playback = playback
        self.activationID = activationID
        self.onSelection = onSelection
    }

    public var body: some View {
        Group {
            if isLoading {
                ProgressView("正在读取可用语言…")
            } else if languages.isEmpty {
                Text("这台设备暂不支持字幕识别。")
                    #if os(tvOS)
                    .foregroundStyle(.white.opacity(0.85))
                    #else
                    .foregroundStyle(.secondary)
                    #endif
            } else {
                ForEach(languages, id: \.identifier) { language in
                    let title = Locale.current.localizedString(forIdentifier: language.identifier) ?? language.identifier
                    let select = {
                        guard playback.chooseLanguage(language.identifier, activationID: activationID) else { return }
                        onSelection()
                    }
                    #if os(tvOS)
                    TVModalRow(action: select) { Text(title) }
                    #else
                    Group {
                        if usesSettingsPresentation || usesPlayerSheets {
                            Button(action: select) {
                                Text(title)
                                    .foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity, minHeight: usesSettingsPresentation ? 36 : nil, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        } else {
                            Button(title, action: select)
                        }
                    }
                    #endif
                }
            }
        }
        .task {
            #if os(tvOS) && DEBUG
            if let auditLanguages {
                languages = auditLanguages
                isLoading = false
                return
            }
            #endif
            let available = await LiveSubtitleSession.supportedLanguages()
            guard !Task.isCancelled else { return }
            languages = available
            isLoading = false
        }
    }
}

/// Each platform's presentation keeps the complete language catalog scrollable.
@MainActor
public struct LiveSubtitleLanguageSelectionSheet: View {
    private let playback: LiveSubtitlePlaybackState
    private let activationID: UUID
    @Environment(\.dismiss) private var dismiss
    #if !os(tvOS)
    @Environment(\.usesPlayerSheets) private var usesPlayerSheets
    @Environment(\.usesMacSettingsPresentation) private var usesSettingsPresentation
    #endif

    public init(playback: LiveSubtitlePlaybackState, activationID: UUID) {
        self.playback = playback
        self.activationID = activationID
    }

    public var body: some View {
        #if os(tvOS)
        TVModalCard(title: "选择主播语言", subtitle: "没能自动识别，请选择主播正在说的语言。",
                    closeIdentifier: "tv.subtitles.language.close", onClose: { dismiss() }) {
            LiveSubtitleLanguageOptions(playback: playback, activationID: activationID) { dismiss() }
        }
        #else
        let stack = NavigationStack {
            Form {
                Section {
                    LiveSubtitleLanguageOptions(playback: playback, activationID: activationID) {
                        dismiss()
                    }
                } header: {
                    Text("主播语言")
                } footer: {
                    Text("没能自动识别，请选择主播正在说的语言。")
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("选择主播语言")
            .macSettingsPage("选择主播语言", closeTitle: "取消")
            .toolbar {
                if !usesSettingsPresentation && !usesPlayerSheets {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消", role: .cancel) { dismiss() }
                            .keyboardShortcut(.cancelAction)
                    }
                }
            }
            .playerSheetNavigationWhenPresented(Text("选择主播语言"))
        }
        #if os(macOS)
        if usesSettingsPresentation {
            stack.frame(minWidth: 420, idealWidth: 460, minHeight: 420, idealHeight: 480)
        } else {
            stack.frame(minWidth: 380, minHeight: 420)
        }
        #elseif os(iOS)
        if usesPlayerSheets {
            stack
        } else {
            stack.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        #else
        stack
        #endif
        #endif
    }
}

/// Shared settings reuse each host's existing labels and row layout.
@MainActor
public struct LiveSubtitleSettingsSection<SubtitleLabel: View, SourceLanguageLabel: View, ResourceLabel: View>: View {
    #if os(tvOS)
    @Environment(\.tvSpeechResourcesPresented) private var speechResourcesPresented
    #else
    @Environment(\.usesMacSettingsPresentation) private var usesSettingsPresentation
    #endif
    private let subtitleLabel: SubtitleLabel
    private let sourceLanguageLabel: SourceLanguageLabel
    private let resourceLabel: ResourceLabel
    @State private var modelStatus: LiveSubtitleResourceStatus?
    @State private var downloadProgress = 0.0
    @State private var downloadError: String?
    @State private var downloadTask: Task<Void, Never>?
    @State private var downloadGeneration = UUID()
    @State private var isDownloading = false
    @State private var showSpeechResources = false
    #if os(tvOS)
    @FocusState private var speechButtonFocused: Bool
    #if DEBUG
    @Environment(\.tvUIAuditSpeechSettings) private var auditSpeechSettings
    @Environment(\.tvUIAuditSubtitleLanguages) private var auditLanguages
    #endif
    #endif

    public init(
        @ViewBuilder subtitleLabel: () -> SubtitleLabel,
        @ViewBuilder sourceLanguageLabel: () -> SourceLanguageLabel,
        @ViewBuilder resourceLabel: () -> ResourceLabel
    ) {
        self.subtitleLabel = subtitleLabel()
        self.sourceLanguageLabel = sourceLanguageLabel()
        self.resourceLabel = resourceLabel()
    }

    public init() where SubtitleLabel == Label<Text, SwiftUI.Image>, SourceLanguageLabel == Text, ResourceLabel == Label<Text, SwiftUI.Image> {
        self.init {
            Label("实时字幕", systemImage: "waveform")
        } sourceLanguageLabel: {
            Text("系统语音包")
        } resourceLabel: {
            Label("字幕识别文件", systemImage: "waveform")
        }
    }

    private var explanation: String {
        #if os(tvOS)
        let entry = "看直播时，打开播放器的设置按钮，在“字幕与翻译”中开启字幕。"
        #elseif os(macOS)
        let entry = "看直播时，点播放器的齿轮按钮开启字幕。"
        #else
        let entry = "看直播时，在播放器的设置或更多菜单里开启字幕。"
        #endif
        return entry + "每个房间需单独开启，主播语言会自动识别。首次下载约 79 MB 识别文件，再按提示下载系统语音包。音频不上传。"
    }

    public var body: some View {
        let section = Group {
            #if os(tvOS)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("实时字幕")
                        .font(.system(size: 26, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text("在播放器中开启")
                        .font(.system(size: 23, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                modelResourceRow
                    .frame(minHeight: 66)
                Button("系统语音包") {
                    speechResourcesPresented?.wrappedValue = true
                    showSpeechResources = true
                }
                .frame(minHeight: 66)
                .focused($speechButtonFocused)
                .accessibilityIdentifier("tv.subtitles.resources.open")
                if let downloadError {
                    Text(downloadError)
                        .font(.system(size: 23, weight: .medium))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .tvSubtitleReadableCopy()
                }
                Text(explanation)
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .tvSubtitleReadableCopy()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .focusSection()
            #else
            Section {
                HStack {
                    subtitleLabel
                    Spacer(minLength: 8)
                    Text("在播放器中开启")
                        .foregroundStyle(.secondary)
                }
                modelResourceRow
                NavigationLink {
                    Form { LiveSubtitleSpeechResourcesSection() }
                        #if os(macOS)
                        .formStyle(.grouped)
                        #endif
                        .navigationTitle("系统语音包")
                        .macSettingsPage("系统语音包", showsBackButton: true)
                } label: {
                    sourceLanguageLabel
                }
                if let downloadError {
                    Text(downloadError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("实时字幕")
            } footer: {
                Text(explanation)
                    #if !os(macOS)
                    .font(.caption)
                    #endif
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            #endif
        }
        .task {
            #if os(tvOS) && DEBUG
            if auditLanguages != nil {
                modelStatus = .ready
                return
            }
            #endif
            modelStatus = await LiveLanguageDetectionResources.shared.status()
        }
        .onDisappear {
            downloadGeneration = UUID()
            downloadTask?.cancel()
            downloadTask = nil
            isDownloading = false
        }
        #if os(tvOS)
        section.tvModalPresentation(isPresented: $showSpeechResources, onDismiss: {
            speechResourcesPresented?.wrappedValue = false
            speechButtonFocused = true
        }) {
            TVModalCard(title: "系统语音包", subtitle: "提前下载语音包，开启字幕时仍会自动识别语言。字幕需要系统 26 或更高版本。",
                        closeIdentifier: "tv.subtitles.resources.close", onClose: { showSpeechResources = false }) {
                #if DEBUG
                LiveSubtitleSpeechResourcesSection(settings: auditSpeechSettings ?? .shared)
                #else
                LiveSubtitleSpeechResourcesSection()
                #endif
            }
        }
        #else
        section.sheet(isPresented: $showSpeechResources) { speechResourcesSheet }
        #endif
    }

    #if !os(tvOS)
    private var speechResourcesSheet: some View {
        NavigationStack {
            Form { LiveSubtitleSpeechResourcesSection() }
                #if os(macOS)
                .formStyle(.grouped)
                .macSettingsPage("系统语音包")
                #endif
                .toolbar {
                    if !usesSettingsPresentation {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { showSpeechResources = false }
                        }
                    }
                }
        }
        .navigationTitle("系统语音包")
        .macSettingsSheetPresentation(inheriting: true)
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 320)
        #endif
    }
    #endif

    private var modelResourceRow: some View {
        HStack(spacing: 12) {
            resourceLabel
            Spacer(minLength: 8)
            if isDownloading {
                ProgressView(value: downloadProgress)
                    .frame(maxWidth: 180)
                    .accessibilityLabel("字幕识别文件下载进度")
                Text("\(Int(downloadProgress * 100))%")
                    .monospacedDigit()
            } else if let modelStatus {
                switch modelStatus {
                case .ready:
                    Text("已下载").foregroundStyle(.secondary)
                case .needsDownload:
                    Text("未下载").foregroundStyle(.secondary)
                    SubtitleDownloadButton(action: beginModelDownload)
                        .accessibilityLabel("下载字幕识别文件，约79 MB")
                case .downloading:
                    ProgressView().controlSize(.small)
                    Text("下载中").foregroundStyle(.secondary)
                case .unsupported:
                    Text("当前设备不支持").foregroundStyle(.secondary)
                case .unavailable:
                    Text("暂时无法使用").foregroundStyle(.secondary)
                }
            } else {
                ProgressView().controlSize(.small)
                Text("检查中").foregroundStyle(.secondary)
            }
        }
    }

    private func beginModelDownload() {
        guard !isDownloading else { return }
        let generation = UUID()
        downloadGeneration = generation
        downloadProgress = 0
        downloadError = nil
        isDownloading = true
        downloadTask = Task { @MainActor in
            defer {
                if generation == downloadGeneration {
                    isDownloading = false
                    downloadTask = nil
                }
            }
            do {
                try await LiveLanguageDetectionResources.shared.download { fraction in
                    guard generation == downloadGeneration else { return }
                    downloadProgress = fraction.isFinite ? min(max(fraction, 0), 1) : 0
                }
            } catch {
                guard !Task.isCancelled, generation == downloadGeneration else { return }
                downloadError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            guard !Task.isCancelled, generation == downloadGeneration else { return }
            modelStatus = await LiveLanguageDetectionResources.shared.status()
        }
    }
}
