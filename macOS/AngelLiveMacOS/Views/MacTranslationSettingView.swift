import SwiftUI
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets

// MARK: - Room title translation

struct TranslationSettingView: View {
    private struct TargetLanguage: Identifiable {
        let code: String
        let name: String

        var id: String { code }
    }

    private let targetLanguages = [
        TargetLanguage(code: "zh-Hans", name: "中文简体"),
        TargetLanguage(code: "zh-Hant", name: "中文繁体"),
        TargetLanguage(code: "en", name: "英语"),
        TargetLanguage(code: "ja", name: "日语"),
        TargetLanguage(code: "ko", name: "韩语")
    ]

    @Environment(\.scenePhase) private var scenePhase
    @State private var settings = RoomTranslationSettings.shared
    @State private var translationService = RoomTitleTranslationService.shared
    @State private var baseURL = ""
    @State private var model = ""
    @State private var apiKey = ""
    @State private var isSaving = false
    @State private var isTesting = false
    @State private var isDeletingKey = false
    @State private var inlineMessage: String?
    @State private var testResult: String?
    @State private var activeTask: Task<Void, Never>?
    @State private var testGeneration = UUID()
    @State private var isPreparingNativeLanguage = false
    @State private var nativeLanguagePairID: String?
    @State private var nativeLanguageGeneration = UUID()
    @State private var nativeLanguageDownloadRequest: NativeTranslationLanguageDownloadRequest?

    private var configurationNeedsSave: Bool {
        let normalizedBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalizedBaseURL != settings.cloudBaseURL
            || normalizedModel != settings.cloudModel
            || !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canTest: Bool {
        guard !isSaving, !isTesting, !isDeletingKey, !isPreparingNativeLanguage else { return false }
        guard settings.engine == .llm else { return true }
        return !configurationNeedsSave
            && settings.hasAPIKey
            && !settings.cloudBaseURL.isEmpty
            && !settings.cloudModel.isEmpty
    }

    private var nativeLanguagePairs: [NativeTranslationLanguagePair] {
        translationService.nativeLanguagePairs
    }

    private var cloudServiceExplanation: String {
        "填写服务商提供的 API 地址（通常以 /v1 结尾），需支持 Chat Completions 接口。\n只发送待翻译文字，不上传音频；服务商可能收费。API Key 仅保存在本机。"
    }

    var body: some View {
        @Bindable var settings = settings

        Form {
            Section {
                Toggle(isOn: $settings.isEnabled) {
                    MacTranslationSettingLabel(
                        title: "自动翻译房间标题", icon: .languages, palette: .indigo
                    )
                }

                Toggle(isOn: $settings.isDanmakuEnabled) {
                    MacTranslationSettingLabel(
                        title: "自动翻译弹幕", icon: .messageCircle, palette: .messageGreen
                    )
                }

                @Bindable var display = LiveSubtitleSettings.shared
                Toggle(isOn: $display.bilingualDisplayEnabled) {
                    MacTranslationSettingLabel(title: "双语字幕", icon: .languages, palette: .indigo)
                }

                if settings.engine == .llm {
                    Toggle(isOn: $settings.allowsSubtitleTextUpload) {
                        MacTranslationSettingLabel(title: "允许向自配服务发送字幕文字", icon: .globe, palette: .systemBlue)
                    }
                    .disabled(!settings.hasAPIKey)
                }

                Picker("翻译成", selection: $settings.targetLanguage) {
                    ForEach(targetLanguages) { language in
                        Text(language.name)
                            .tag(language.code)
                    }
                }

            } header: {
                Text("自动翻译")
            } footer: {
                Text("自动识别标题和弹幕的语言，翻译不成功时显示原文。")
            }

            LiveSubtitleSettingsSection {
                MacTranslationSettingLabel(title: "实时字幕", icon: .audioLines, palette: .royalBlue)
            } sourceLanguageLabel: {
                MacTranslationSettingLabel(title: "系统语音包", icon: .globe, palette: .systemBlue)
            } resourceLabel: {
                MacTranslationSettingLabel(title: "字幕识别文件", icon: .audioLines, palette: .royalBlue)
            }

            Section {
                Picker("翻译方式", selection: $settings.engine) {
                    ForEach(RoomTranslationEngine.allCases, id: \.self) { engine in
                        Text(engine.displayName)
                            .tag(engine)
                    }
                }

            } footer: {
                Text(settings.engine == .apple
                     ? settings.availabilityError?.localizedDescription ?? "使用系统翻译，需先下载下方语言包。"
                     : "填写下方配置，保存后点“测试翻译”。")
            }

            if settings.engine == .apple {
                Section {
                    if nativeLanguagePairs.isEmpty {
                        Text(settings.availabilityError?.localizedDescription ?? "当前目标语言没有可用语言包")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(nativeLanguagePairs) { pair in
                        HStack {
                            MacTranslationSettingLabel(title: pair.displayName, icon: .globe, palette: .systemBlue)

                            Spacer()

                            if isPreparingNativeLanguage, nativeLanguagePairID == pair.id {
                                HStack(spacing: 6) {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("请在系统弹窗中下载")
                                        .foregroundStyle(.secondary)
                                }
                                .accessibilityElement(children: .combine)
                                .accessibilityLabel("请在系统弹窗中下载 \(pair.displayName)")
                            } else {
                                switch translationService.nativeLanguageStatus(for: pair) {
                                case .checking:
                                    HStack(spacing: 6) {
                                        ProgressView()
                                            .controlSize(.small)
                                        Text("检查中")
                                            .foregroundStyle(.secondary)
                                    }
                                    .accessibilityElement(children: .combine)
                                case .notDownloaded:
                                    SubtitleDownloadButton {
                                        prepareNativeLanguages(pair)
                                    }
                                    .accessibilityLabel("下载 \(pair.displayName)")
                                    .disabled(
                                        isSaving
                                            || isTesting
                                            || isDeletingKey
                                            || isPreparingNativeLanguage
                                    )
                                case .installed:
                                    Text("已下载")
                                        .foregroundStyle(.secondary)
                                case .unsupported:
                                    Text("当前系统不支持")
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                } header: {
                    Text("翻译语言包")
                } footer: {
                    Text("点“下载”后，在系统弹窗中确认。")
                }
            }

            if settings.engine == .llm {
                Section {
                    LabeledContent("API 地址") {
                        TextField("", text: $baseURL, prompt: Text(verbatim: "https://api.example.invalid/v1"))
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                            .accessibilityLabel("API 地址")
                    }

                    LabeledContent("模型名称") {
                        TextField("", text: $model, prompt: Text("模型名称"))
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                            .accessibilityLabel("模型名称")
                    }

                    LabeledContent("API Key") {
                        SecureField(
                            "",
                            text: $apiKey,
                            prompt: Text(settings.hasAPIKey ? "已保存，留空不修改" : "API Key")
                        )
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                            .accessibilityLabel("API Key")
                    }

                    HStack {
                        Button("保存配置") {
                            saveConfiguration()
                        }
                        .disabled(isSaving || isTesting || isDeletingKey || isPreparingNativeLanguage)

                        if isSaving {
                            ProgressView()
                                .controlSize(.small)
                        }

                        Spacer()

                        if settings.hasAPIKey {
                            Button("删除 API Key", role: .destructive) {
                                deleteAPIKey()
                            }
                            .disabled(isSaving || isTesting || isDeletingKey || isPreparingNativeLanguage)
                        }
                    }

                } header: {
                    Text("大模型配置")
                } footer: {
                    Text(cloudServiceExplanation)
                }
            }

            Section("连接测试") {
                HStack {
                    Button("测试翻译") {
                        testTranslation()
                    }
                    .disabled(!canTest)

                    if isTesting {
                        ProgressView()
                            .controlSize(.small)
                    }
                }

                if configurationNeedsSave, settings.engine == .llm {
                    Text("请先保存配置，再测试翻译。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let inlineMessage {
                    Text(inlineMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                } else if let serviceError = translationService.lastErrorMessage {
                    Text(serviceError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if let testResult {
                    LabeledContent("结果") {
                        Text(testResult)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .modifier(MacFormControls())
        .navigationTitle("翻译与字幕")
        .macSettingsPage("翻译与字幕")
        .onAppear {
            baseURL = settings.cloudBaseURL
            model = settings.cloudModel
        }
        .onChange(of: settings.engine) { _, _ in
            resetTranslationFeedback()
        }
        .onChange(of: settings.targetLanguage) { _, _ in
            resetTranslationFeedback()
        }
        .task(id: "\(settings.engine.rawValue)-\(settings.targetLanguage)") {
            guard settings.engine == .apple else { return }
            await translationService.refreshNativeLanguageStatuses()
        }
        .nativeTranslationLanguageDownloadTask(nativeLanguageDownloadRequest) { request, result in
            await completeNativeLanguageDownload(request, result: result)
        }
        .onDisappear {
            testGeneration = UUID()
            nativeLanguageGeneration = UUID()
            activeTask?.cancel()
            activeTask = nil
            isTesting = false
            isPreparingNativeLanguage = false
            nativeLanguagePairID = nil
            nativeLanguageDownloadRequest = nil
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .background else { return }
            guard isTesting || isPreparingNativeLanguage else { return }
            testGeneration = UUID()
            nativeLanguageGeneration = UUID()
            activeTask?.cancel()
            activeTask = nil
            isTesting = false
            isPreparingNativeLanguage = false
            nativeLanguagePairID = nil
            nativeLanguageDownloadRequest = nil
            inlineMessage = nil
            testResult = nil
            translationService.clearError()
        }
    }

    private func saveConfiguration() {
        testGeneration = UUID()
        nativeLanguageGeneration = UUID()
        activeTask?.cancel()
        nativeLanguageDownloadRequest = nil
        activeTask = Task { @MainActor in
            isSaving = true
            inlineMessage = nil
            testResult = nil
            defer { isSaving = false }

            do {
                try settings.saveCloudConfiguration(baseURL: baseURL, model: model, apiKey: apiKey)
                baseURL = settings.cloudBaseURL
                model = settings.cloudModel
                apiKey = ""
            } catch {
                guard !Task.isCancelled else { return }
                inlineMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func deleteAPIKey() {
        testGeneration = UUID()
        nativeLanguageGeneration = UUID()
        activeTask?.cancel()
        nativeLanguageDownloadRequest = nil
        activeTask = Task { @MainActor in
            isDeletingKey = true
            inlineMessage = nil
            testResult = nil
            defer { isDeletingKey = false }

            do {
                try settings.deleteAPIKey()
            } catch {
                guard !Task.isCancelled else { return }
                inlineMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func testTranslation() {
        let generation = UUID()
        testGeneration = generation
        nativeLanguageGeneration = UUID()
        activeTask?.cancel()
        nativeLanguageDownloadRequest = nil
        activeTask = Task { @MainActor in
            guard !Task.isCancelled, testGeneration == generation else { return }
            isTesting = true
            inlineMessage = nil
            testResult = nil
            translationService.clearError()
            defer {
                if testGeneration == generation {
                    isTesting = false
                    activeTask = nil
                }
            }

            do {
                let result = try await translationService.testTranslation()
                guard !Task.isCancelled, testGeneration == generation else { return }
                testResult = result
            } catch {
                guard !Task.isCancelled, testGeneration == generation else { return }
                inlineMessage = translationService.lastErrorMessage
                    ?? (error as? RoomTranslationError)?.recoveryMessage(for: settings.engine)
                    ?? (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
        }
    }

    private func prepareNativeLanguages(_ pair: NativeTranslationLanguagePair) {
        let generation = UUID()
        nativeLanguageGeneration = generation
        testGeneration = UUID()
        activeTask?.cancel()
        activeTask = nil
        isPreparingNativeLanguage = true
        nativeLanguagePairID = pair.id
        inlineMessage = nil
        testResult = nil
        translationService.clearError()
        nativeLanguageDownloadRequest = NativeTranslationLanguageDownloadRequest(
            id: generation,
            pair: pair
        )
    }

    @MainActor
    private func completeNativeLanguageDownload(
        _ request: NativeTranslationLanguageDownloadRequest,
        result: Result<Void, RoomTranslationError>
    ) async {
        guard
            nativeLanguageGeneration == request.id,
            nativeLanguagePairID == request.pair.id,
            settings.engine == .apple,
            settings.targetLanguage == request.pair.targetLanguage,
            !Task.isCancelled
        else { return }

        defer {
            if nativeLanguageGeneration == request.id {
                isPreparingNativeLanguage = false
                nativeLanguagePairID = nil
                nativeLanguageDownloadRequest = nil
            }
        }

        await translationService.refreshNativeLanguageStatuses()
        guard
            nativeLanguageGeneration == request.id,
            nativeLanguagePairID == request.pair.id,
            settings.engine == .apple,
            settings.targetLanguage == request.pair.targetLanguage,
            !Task.isCancelled
        else { return }

        switch result {
        case .success:
            testResult = "翻译语言包已下载"
        case .failure(let error):
            inlineMessage = error.recoveryMessage(for: settings.engine)
        }
    }

    private func resetTranslationFeedback() {
        testGeneration = UUID()
        nativeLanguageGeneration = UUID()
        activeTask?.cancel()
        isTesting = false
        isPreparingNativeLanguage = false
        nativeLanguagePairID = nil
        nativeLanguageDownloadRequest = nil
        inlineMessage = nil
        testResult = nil
        translationService.clearError()
    }
}

private struct MacTranslationSettingLabel: View {
    let title: String
    let icon: KubaiIconName
    let palette: AngelLiveSettingIconPalette

    var body: some View {
        Label {
            Text(title)
        } icon: {
            MacSettingsRowIcon(icon: icon, palette: palette)
        }
        .labelStyle(MacTranslationSettingLabelStyle())
    }
}

struct MacTranslationSettingLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            MacSettingsIconSlot {
                configuration.icon
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .accessibilityHidden(true)
            configuration.title
                .font(.body.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minHeight: 34)
    }
}
