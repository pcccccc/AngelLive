import SwiftUI
import AngelLiveCore

@MainActor
public struct SubtitleDownloadButton: View {
    private let action: () -> Void

    public init(action: @escaping () -> Void) {
        self.action = action
    }

    public var body: some View {
        #if os(tvOS)
        Button("下载", action: action)
        #else
        Button(action: action) {
            Text("下载")
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        // The row supplies vertical insets around the compact label.
        .padding(.vertical, -11)
        #endif
    }
}

/// Shared settings rows for on-device live speech subtitles.
@MainActor
struct LiveSubtitleSpeechResourcesSection: View {
    #if os(tvOS)
    @Bindable private var settings: LiveSubtitleSettings
    #if DEBUG
    @Environment(\.tvUIAuditSubtitleLanguages) private var auditLanguages
    #endif

    init(settings: LiveSubtitleSettings = .shared) {
        self.settings = settings
    }
    #else
    @Environment(\.usesMacSettingsPresentation) private var usesSettingsPresentation
    @Bindable private var settings = LiveSubtitleSettings.shared
    #endif
    @State private var resourceStatus: LiveSubtitleResourceStatus?
    @State private var unavailableReason: LiveSubtitleUnavailableReason?
    @State private var isDownloading = false
    @State private var downloadProgress = 0.0
    @State private var downloadError: String?
    @State private var downloadGeneration = UUID()
    @State private var downloadTask: Task<Void, Never>?

    private var needsDownload: Bool {
        if case .needsDownload? = resourceStatus { return true }
        return false
    }

    private var unavailableResourceMessage: String? {
        if let unavailableReason { return unavailableReason.message }
        if case .unavailable? = resourceStatus {
            return "系统语音包暂时无法使用，请重试。"
        }
        return nil
    }

    #if os(tvOS)
    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(LiveSubtitleLanguage.allCases) { language in
                TVModalRow(action: { settings.sourceLanguage = language }) {
                    HStack {
                        Text(language.displayName)
                        Spacer()
                        if language == settings.sourceLanguage { Image(systemName: "checkmark") }
                    }
                }
                .accessibilityAddTraits(language == settings.sourceLanguage ? .isSelected : [])
                .disabled(isDownloading)
            }
            if isDownloading {
                ProgressView(value: downloadProgress) {
                    Text("正在下载 \(Int(downloadProgress * 100))%").monospacedDigit()
                }
            } else if needsDownload {
                TVModalRow(action: beginDownload) {
                    Label("下载\(settings.sourceLanguage.displayName)语音包", systemImage: "arrow.down.circle")
                }
            } else {
                Text(resourceMessage)
                    .tvSubtitleReadableCopy()
            }
            if let downloadError {
                Text(downloadError)
                    .foregroundStyle(.red)
                    .tvSubtitleReadableCopy()
            }
        }
        .foregroundStyle(.primary)
        .task(id: settings.sourceLanguage.rawValue) { await refreshResourceStatus() }
        .onChange(of: settings.sourceLanguage) { _, _ in downloadError = nil }
        .onDisappear(perform: cancelDownload)
    }

    private var resourceMessage: String {
        switch resourceStatus {
        case .ready: "已下载\(settings.sourceLanguage.displayName)语音包"
        case .unsupported: unavailableReason?.message ?? "当前设备不支持实时字幕。"
        case .unavailable: unavailableResourceMessage ?? "系统语音包暂时无法使用。"
        case .downloading: "下载中"
        case .needsDownload: "未下载"
        case nil: "正在检查系统语音包…"
        }
    }
    #else
    private var subtitleExplanation: String {
        "可在这里提前下载语音包，开字幕时仍会自动识别语言。字幕需要系统 26 或更高版本。"
    }

    public var body: some View {
        Section {
            Picker(selection: $settings.sourceLanguage) {
                ForEach(LiveSubtitleLanguage.allCases) { language in
                    Text(language.displayName)
                        .tag(language)
                }
            } label: {
                Text("语言")
            }
            #if os(iOS)
            .pickerStyle(.navigationLink)
            #endif
            .disabled(isDownloading)

            resourceStatusContent

            if let downloadError {
                Text(downloadError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            if !usesSettingsPresentation {
                Text("系统语音包")
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(subtitleExplanation)
                if let unavailableResourceMessage {
                    Text(unavailableResourceMessage)
                }
            }
                #if !os(macOS)
                .font(.caption)
                #endif
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task(id: settings.sourceLanguage.rawValue) {
            await refreshResourceStatus()
        }
        .onChange(of: settings.sourceLanguage) { _, _ in
            downloadError = nil
        }
        .onDisappear(perform: cancelDownload)
    }

    @ViewBuilder
    private var resourceStatusContent: some View {
        HStack(spacing: 12) {
            Label("系统语音包", systemImage: "waveform")

            Spacer(minLength: 8)

            if isDownloading {
                ProgressView(value: downloadProgress)
                    .frame(maxWidth: 180)
                    .accessibilityLabel("系统语音包下载进度")
                Text("\(Int(downloadProgress * 100))%")
                    .monospacedDigit()
                    .accessibilityLabel("\(Int(downloadProgress * 100))%")
            } else if let resourceStatus {
                switch resourceStatus {
                case .unsupported:
                    Text(unavailableReason?.shortDescription ?? "当前设备不支持")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(unavailableReason?.message ?? "当前设备不支持实时字幕")
                case .unavailable:
                    Text("暂时无法使用")
                        .foregroundStyle(.secondary)
                case .needsDownload:
                    Text("未下载")
                        .foregroundStyle(.secondary)
                    SubtitleDownloadButton(action: beginDownload)
                        .accessibilityLabel("下载系统语音包")
                case .downloading:
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("下载中")
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                case .ready:
                    Text("已下载")
                        .foregroundStyle(.secondary)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("检查中")
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
    #endif

    private func refreshResourceStatus() async {
        #if os(tvOS) && DEBUG
        if auditLanguages != nil {
            resourceStatus = .ready
            return
        }
        #endif
        let sourceLanguage = settings.sourceLanguage.rawValue
        let availability = await LiveSubtitleSession.availability(sourceLanguage: sourceLanguage)
        guard !Task.isCancelled, settings.sourceLanguage.rawValue == sourceLanguage else { return }
        resourceStatus = availability.status
        unavailableReason = availability.unavailableReason
    }

    private func beginDownload() {
        guard !isDownloading, needsDownload else { return }
        let sourceLanguage = settings.sourceLanguage.rawValue
        let generation = UUID()
        downloadGeneration = generation
        isDownloading = true
        downloadProgress = 0
        downloadError = nil
        resourceStatus = .downloading

        downloadTask = Task { @MainActor in
            defer {
                if downloadGeneration == generation {
                    isDownloading = false
                    downloadTask = nil
                }
            }

            do {
                try await LiveSubtitleSession.downloadResources(sourceLanguage: sourceLanguage) { fraction in
                    guard downloadGeneration == generation else { return }
                    downloadProgress = fraction.isFinite ? min(max(fraction, 0), 1) : 0
                }
                guard !Task.isCancelled, downloadGeneration == generation else { return }
                await refreshResourceStatus()
            } catch {
                guard !Task.isCancelled, downloadGeneration == generation else { return }
                await refreshResourceStatus()
                downloadError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func cancelDownload() {
        downloadGeneration = UUID()
        downloadTask?.cancel()
        downloadTask = nil
        isDownloading = false
    }
}
