import SwiftUI
import AngelLiveCore
import AngelLiveDependencies
import Combine
import SharedAssets

// MARK: - Room title translation

@MainActor
private protocol TVRoomTranslationSettings: AnyObject {
    var isEnabled: Bool { get set }
    var isDanmakuEnabled: Bool { get set }
    var allowsSubtitleTextUpload: Bool { get set }
    var engine: RoomTranslationEngine { get set }
    var targetLanguage: String { get set }
    var cloudBaseURL: String { get }
    var cloudModel: String { get }
    var hasAPIKey: Bool { get }
    func saveCloudConfigurationAsync(baseURL: String, model: String, apiKey: String) async throws
    func deleteAPIKeyAsync() async throws
}

@MainActor
private protocol TVRoomTranslationService: AnyObject {
    var lastErrorMessage: String? { get }
    func clearError()
    func testTranslation() async throws -> String
}

extension RoomTranslationSettings: TVRoomTranslationSettings {}
extension RoomTitleTranslationService: TVRoomTranslationService {}

struct TranslationSettingView: View {
    private let remoteInputService: RemoteInputService?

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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settings: any TVRoomTranslationSettings
    @State private var translationService: any TVRoomTranslationService
    @State private var inputSessionID = UUID()
    @State private var isInputActive = false
    @State private var isVisible = false
    @State private var showsSpeechResources = false
    @State private var loadedConfiguration = false
    @State private var receivedRemoteInput = false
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
    @FocusState private var focusedField: Field?

    init(remoteInputService: RemoteInputService) {
        self.remoteInputService = remoteInputService
        _settings = State(initialValue: RoomTranslationSettings.shared)
        _translationService = State(initialValue: RoomTitleTranslationService.shared)
    }

#if DEBUG
    init(auditFixture: TVUIAuditTranslationFixture) {
        remoteInputService = nil
        _settings = State(initialValue: auditFixture)
        _translationService = State(initialValue: auditFixture)
    }
#endif

    private enum Field: Hashable {
        case enabled
        case danmakuEnabled
        case bilingual, subtitleConsent
        case targetLanguage
        case baseURL
        case model
        case apiKey
        case save
        case delete
        case test
    }

    private var configurationNeedsSave: Bool {
        let normalizedBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalizedBaseURL != settings.cloudBaseURL
            || normalizedModel != settings.cloudModel
            || !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isBusy: Bool { isSaving || isTesting || isDeletingKey }

    private var canTest: Bool {
        guard !isBusy else { return false }
        return !configurationNeedsSave
            && settings.hasAPIKey
            && !settings.cloudBaseURL.isEmpty
            && !settings.cloudModel.isEmpty
    }

    private var isEditingConfiguration: Bool {
        focusedField == .baseURL || focusedField == .model || focusedField == .apiKey
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 28) {
                    TVSettingsPanelHeader(title: "翻译与字幕", subtitle: "设置自动翻译，准备实时字幕所需的文件。")
                    translationOptions
                    LiveSubtitleSettingsSection()
                        .environment(\.tvSpeechResourcesPresented, $showsSpeechResources)
                    cloudConfiguration
                }
                .font(TVTypography.body)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, TVLayout.verticalSafeArea)
            }
            .tvSettingsScrollFade()
            .defaultFocus($focusedField, .enabled)
            .onChange(of: isEditingConfiguration) { _, editing in
                guard editing else { return }
                // 进入任一输入框时，让整张二维码和输入框一起进入可读区域。
                withAnimation(TVMotion.detailCrossfade(reduceMotion: reduceMotion)) {
                    proxy.scrollTo(Field.baseURL, anchor: .center)
                }
            }
        }
        .onAppear {
            isVisible = true
            if !loadedConfiguration {
                if settings.engine != .llm { settings.engine = .llm }
                baseURL = settings.cloudBaseURL
                model = settings.cloudModel
                loadedConfiguration = true
            }
            updateInputSession()
        }
        .onChange(of: settings.targetLanguage) { _, _ in resetTranslationFeedback() }
        .onDisappear {
            isVisible = false
            endInputSession()
            testGeneration = UUID()
            activeTask?.cancel()
            activeTask = nil
            isTesting = false
        }
        .onChange(of: showsSpeechResources) { _, _ in updateInputSession() }
        .onChange(of: scenePhase) { _, phase in
            updateInputSession()
            if phase == .background && isTesting { resetTranslationFeedback() }
        }
    }

    private var translationOptions: some View {
        VStack(alignment: .leading, spacing: 14) {
            translationToggle("自动翻译房间标题", isOn: Binding(
                get: { settings.isEnabled },
                set: { settings.isEnabled = $0 }
            ))
            .focused($focusedField, equals: .enabled)

            translationToggle("自动翻译弹幕", isOn: Binding(
                get: { settings.isDanmakuEnabled },
                set: { settings.isDanmakuEnabled = $0 }
            ))
            .focused($focusedField, equals: .danmakuEnabled)

            @Bindable var display = LiveSubtitleSettings.shared
            translationToggle("双语字幕", isOn: $display.bilingualDisplayEnabled)
                .focused($focusedField, equals: .bilingual)
            translationToggle("允许向自配服务发送字幕文字", isOn: Binding(
                get: { settings.allowsSubtitleTextUpload },
                set: { settings.allowsSubtitleTextUpload = $0 }
            ))
            .disabled(!settings.hasAPIKey)
            .focused($focusedField, equals: .subtitleConsent)

            HStack {
                Text("翻译成")
                Spacer()
                Picker("翻译成", selection: Binding(
                    get: { settings.targetLanguage },
                    set: { settings.targetLanguage = $0 }
                )) {
                    ForEach(targetLanguages) { language in
                        Text(language.name).tag(language.code)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .focused($focusedField, equals: .targetLanguage)
                .accessibilityLabel("翻译成")
            }
            .frame(minHeight: TVLayout.defaultControlHeight)

            explanation("字幕默认在设备上识别并显示原文。授权后仅发送完整字幕文字，服务可能收费。音频不上传。")
        }
        .focusSection()
    }

    @ViewBuilder
    private func translationToggle(_ title: LocalizedStringKey, isOn: Binding<Bool>) -> some View {
        TVSettingToggleRow(title, isOn: isOn)
    }

    private var cloudConfiguration: some View {
        let inputURL = isInputActive ? remoteInputService?.translationInputURL(id: inputSessionID) : nil
        return VStack(alignment: .leading, spacing: 16) {
            Text("大模型翻译")
                .font(TVTypography.panelSection)
                .accessibilityAddTraits(.isHeader)
            explanation("Apple TV 不支持系统翻译。请使用支持 Chat Completions 的服务，API 地址通常以 /v1 结尾。")

            HStack(alignment: .center, spacing: 28) {
                if remoteInputService != nil {
                    remoteInputCode(inputURL)
                }
                configurationFields
            }
            .id(Field.baseURL)

            if inputURL != nil {
                explanation("手机扫码填写。内容在局域网内以明文传输，请仅在可信网络中使用，并在电视上核对后保存。")
            }
            if receivedRemoteInput {
                Label("已收到手机输入，请核对并保存配置。", systemImage: "checkmark.circle")
                    .font(TVTypography.cardMeta)
                    .foregroundStyle(.primary)
                    .tvReadableCopy()
            }

            explanation("翻译时只发送文字，不上传音频。服务商可能收费。API Key 仅保存在本机。")
            if configurationNeedsSave && !receivedRemoteInput {
                explanation("请先保存配置，再测试翻译。")
            }
            if let error = inlineMessage ?? translationService.lastErrorMessage {
                explanation(error, color: .red)
            }
            if let testResult {
                explanation("翻译结果：\(testResult)", color: .primary)
            }
            configurationActions

            Button(action: testTranslation) {
                HStack(spacing: 10) {
                    Text("测试翻译")
                    if isTesting { ProgressView() }
                }
            }
            .frame(minHeight: TVLayout.defaultControlHeight)
            .focused($focusedField, equals: .test)
            .disabled(!canTest)
        }
        .focusSection()
    }

    @ViewBuilder
    private func remoteInputCode(_ url: URL?) -> some View {
        let unavailable: LocalizedStringKey = "扫码暂不可用，请检查局域网连接或直接在电视上输入。"
        if let url {
            TVRenderedQRCode(payload: url.absoluteString, failureMessage: unavailable)
                .accessibilityLabel("手机扫码填写翻译配置")
                .accessibilityIdentifier("tv.settings.translation.qr")
        } else {
            Text(unavailable)
                .font(TVTypography.cardMeta)
                .foregroundStyle(.secondary)
                .tvReadableCopy(maxWidth: 304, centered: true)
                .frame(width: 304, height: 304)
        }
    }

    private var configurationFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            configurationField("API 地址", field: .baseURL) {
                TextField("https://api.example.invalid/v1", text: editableDraft($baseURL))
                    .keyboardType(.URL)
            }
            configurationField("模型名称", field: .model) {
                TextField("模型名称", text: editableDraft($model))
            }
            configurationField("API Key", field: .apiKey) {
                SecureField(settings.hasAPIKey ? "已保存，留空不修改" : "API Key", text: editableDraft($apiKey))
                    .privacySensitive()
            }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .disabled(isBusy)
    }

    private func editableDraft(_ draft: Binding<String>) -> Binding<String> {
        Binding(get: { draft.wrappedValue }, set: { value in
            guard !isBusy, value != draft.wrappedValue else { return }
            draft.wrappedValue = value
            receivedRemoteInput = false
            if inlineMessage != nil || testResult != nil || translationService.lastErrorMessage != nil {
                resetTranslationFeedback()
            }
        })
    }

    private func configurationField<Input: View>(
        _ title: String, field: Field, @ViewBuilder input: () -> Input
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(TVTypography.cardMeta)
                .foregroundStyle(.secondary)
            input()
                .font(TVTypography.cardTitle)
                .frame(maxWidth: .infinity, minHeight: TVLayout.defaultControlHeight)
                .focused($focusedField, equals: field)
                .accessibilityLabel(title)
        }
    }

    private var configurationActions: some View {
        HStack(spacing: 18) {
            Button(action: saveConfiguration) {
                HStack(spacing: 10) {
                    Text("保存配置")
                    if isSaving { ProgressView() }
                }
            }
            .focused($focusedField, equals: .save)

            if settings.hasAPIKey {
                Button("删除 API Key", role: .destructive, action: deleteAPIKey)
                    .focused($focusedField, equals: .delete)
            }
        }
        .font(TVTypography.cardTitle)
        .frame(minHeight: TVLayout.defaultControlHeight)
        .disabled(isBusy)
    }

    private func explanation(_ text: String, color: Color = .secondary) -> some View {
        Text(text)
            .font(TVTypography.cardMeta)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .tvReadableCopy()
    }

    private func updateInputSession() {
        guard isVisible, scenePhase == .active, !showsSpeechResources, let remoteInputService else {
            endInputSession()
            return
        }
        // 透明语音包弹层和视图生命周期都可能触发恢复，同一次展示只发一张新码。
        guard !isInputActive else { return }
        let session = UUID()
        inputSessionID = session
        isInputActive = true
        remoteInputService.beginTranslationInput(id: session) { event in
            guard isVisible, isInputActive, inputSessionID == session, !showsSpeechResources, !isBusy else { return false }
            resetTranslationFeedback()
            if let address = event.baseURL { baseURL = address }
            if let name = event.model { model = name }
            if let key = event.apiKey { apiKey = key }
            receivedRemoteInput = true
            return true
        }
    }

    private func endInputSession() {
        guard isInputActive else { return }
        isInputActive = false
        remoteInputService?.endTranslationInput(id: inputSessionID)
    }

    private func saveConfiguration() {
        guard !isBusy else { return }
        resetTranslationFeedback()
        isSaving = true
        Task { [address = baseURL, modelName = model, key = apiKey] in
            defer { isSaving = false }
            do {
                try await settings.saveCloudConfigurationAsync(baseURL: address, model: modelName, apiKey: key)
                baseURL = settings.cloudBaseURL
                model = settings.cloudModel
                apiKey = ""
                receivedRemoteInput = false
            } catch {
                inlineMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func deleteAPIKey() {
        guard !isBusy else { return }
        resetTranslationFeedback()
        isDeletingKey = true
        Task {
            defer { isDeletingKey = false }
            do {
                try await settings.deleteAPIKeyAsync()
                apiKey = ""
                receivedRemoteInput = false
            } catch {
                inlineMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func testTranslation() {
        guard canTest else { return }
        let generation = UUID()
        testGeneration = generation
        activeTask?.cancel()
        isTesting = true
        activeTask = Task { @MainActor in
            guard !Task.isCancelled, testGeneration == generation else { return }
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

    private func resetTranslationFeedback() {
        testGeneration = UUID()
        activeTask?.cancel()
        activeTask = nil
        isTesting = false
        inlineMessage = nil
        testResult = nil
        translationService.clearError()
    }
}

#if DEBUG
@MainActor @Observable
final class TVUIAuditTranslationFixture: TVRoomTranslationSettings, TVRoomTranslationService {
    var isEnabled = true
    var isDanmakuEnabled = false
    var allowsSubtitleTextUpload = false
    var engine: RoomTranslationEngine = .llm
    var targetLanguage = "zh-Hans"
    private(set) var cloudBaseURL = "https://api.example.invalid/v1"
    private(set) var cloudModel = "fixture-model"
    private(set) var hasAPIKey = true
    var lastErrorMessage: String? { nil }

    func saveCloudConfigurationAsync(baseURL: String, model: String, apiKey: String) async throws {
        let address = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: address),
              components.scheme?.lowercased() == "https",
              components.host?.isEmpty == false,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            throw RoomTranslationError.invalidBaseURL
        }
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw RoomTranslationError.invalidModel }
        let hasReplacement = !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasReplacement || (hasAPIKey && cloudBaseURL == address) else {
            throw RoomTranslationError.apiKeyRequired
        }
        cloudBaseURL = address
        cloudModel = name
        hasAPIKey = true
    }

    func deleteAPIKeyAsync() async throws { hasAPIKey = false }

    func clearError() {}

    func testTranslation() async throws -> String {
        switch targetLanguage {
        case "zh-Hant": "海岸自然觀察與潮汐記錄"
        case "en": "Coastal wildlife and tide observations"
        case "ja": "海岸の自然観察と潮汐の記録"
        case "ko": "해안 자연 관찰과 조석 기록"
        default: "海岸自然观察与潮汐记录"
        }
    }
}
#endif
