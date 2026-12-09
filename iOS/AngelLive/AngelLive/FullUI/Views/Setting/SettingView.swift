//
//  SettingView.swift
//  AngelLive
//
//  Created by pangchong on 10/17/25.
//

import SwiftUI
import SharedAssets
import AngelLiveCore
import AngelLiveDependencies
import Kingfisher

private enum IOSSettingRowMetrics {
    static let iconSize: CGFloat = 24
    static let iconFrameWidth: CGFloat = 24
    static let iconToTitleSpacing: CGFloat = 14
    static var leadingOpticalOffset: CGFloat {
        if #available(iOS 26.0, *) { return -6 }
        return -2
    }
}

struct SettingView: View {
    @ObservedObject private var syncService = PlatformCredentialSyncService.shared
    @State private var generalSetting = GeneralSettingModel()
    @State private var cacheSizeText: String = "计算中..."
    @State private var isClearingCache = false
    @State private var showClearCacheConfirm = false
    @State private var showFullUIClearCacheDialog = false
    @State private var fullUICacheClearCompletion = false
    @State private var contentWidth: CGFloat = 0
    @State private var supportDiagnosticsService = SupportDiagnosticsService.shared
    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @Environment(\.supportDiagnosticsEnabled) private var supportDiagnosticsEnabled

    var body: some View {
        let isFullUI = pluginAvailability.hasAvailablePlugins
        NavigationStack {
            List {
                if isFullUI {
                    fullUISettingsContent
                } else {
                    shellUISettingsContent
                }
            }
            .navigationDestination(for: IOSSettingsRoute.self) { route in
                Group {
                    switch route {
                    case .appearance: IOSPlatformAppearancePage(gridWidth: contentWidth)
                    case .general: GeneralSettingView()
                    case .danmaku: DanmuSettingView()
                    case .translation: TranslationSettingView()
                    case .sync: SyncView()
                    }
                }
                .fullUITabBarHidden()
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
            .listStyle(.insetGrouped)
            .transformEnvironment(\.defaultMinListRowHeight) { if isFullUI { $0 = 44 } }
            .fullUITabBarVisibilityRoot()
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
            .task {
                await refreshCacheSize()
            }
            .sensoryFeedback(.success, trigger: fullUICacheClearCompletion) { _, _ in isFullUI }
            .alert(
                "确认清除所有缓存?",
                isPresented: $showClearCacheConfirm
            ) {
                Button("取消", role: .cancel) {}
                Button("清除", role: .destructive) {
                    Task { await clearAllCaches() }
                }
            } message: {
                Text("将清理图片缓存、插件旧版本及网络临时文件,不影响收藏与登录状态。")
            }
        }
    }

    @ViewBuilder
    private var fullUISettingsContent: some View {
        @Bindable var setting = generalSetting

        Section {
            if !pluginAvailability.loginRequiredInstalledPluginIds.isEmpty {
                NavigationLink {
                    PlatformAccountLoginView()
                        .fullUITabBarHidden()
                        .onAppear {
                            guard supportDiagnosticsEnabled else { return }
                            supportDiagnosticsService.recordAction(.openedAccountManagement)
                        }
                } label: {
                    fullUISettingRowLabel("平台账号登录", icon: .userCheck, palette: .brandCoralChecked)
                }
            }

            NavigationLink {
                PluginManagementView()
                    .fullUITabBarHidden()
                    .onAppear {
                        guard supportDiagnosticsEnabled else { return }
                        supportDiagnosticsService.recordAction(.openedPluginManagement)
                    }
            } label: {
                LabeledContent {
                    Text("\(pluginAvailability.installedPluginIds.count) 个已安装")
                        .font(.subheadline)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                } label: {
                    fullUISettingRowLabel("插件管理", icon: .puzzle, palette: .mintTeal)
                }
            }

            NavigationLink(value: IOSSettingsRoute.sync) {
                fullUISettingRowLabel("数据同步", icon: .cloudSync, palette: .skyCyan)
            }

            NavigationLink {
                HistoryListView(catalogRevision: pluginAvailability.catalogRevision)
                    .fullUITabBarHidden()
            } label: {
                fullUISettingRowLabel("历史记录", icon: .history, palette: .amberOrange)
            }
        }

        IOSSettingsSections(hasPlatforms: true, includeSyncSection: false)

        Section {
            if supportDiagnosticsEnabled {
                NavigationLink {
                    SupportDiagnosticsView()
                        .fullUITabBarHidden()
                } label: {
                    LabeledContent {
                        if supportDiagnosticsService.isRecording {
                            HStack(spacing: 6) {
                                Circle().fill(.red).frame(width: 6, height: 6)
                                Text("录制中")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } label: {
                        fullUISettingRowLabel("问题诊断与反馈", icon: .activity, palette: .tangerine)
                    }
                }
            }

            HStack(spacing: IOSSettingRowMetrics.iconToTitleSpacing) {
                fullUISettingRowIcon(.wrench, palette: .steelBlue)
                Toggle(isOn: $setting.developerModeEnabled) {
                    settingRowTitle("开发者模式", isFullUI: true)
                }
            }

            Button {
                showFullUIClearCacheDialog = true
            } label: {
                LabeledContent {
                    if isClearingCache {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("清理中…")
                                .font(.subheadline)
                        }
                        .foregroundStyle(.secondary)
                    } else {
                        Text(cacheSizeText)
                            .font(.subheadline)
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .foregroundStyle(.secondary)
                    }
                } label: {
                    fullUISettingRowLabel("清除缓存", icon: .trash, palette: .coralRed)
                }
            }
            .disabled(isClearingCache)
            .confirmationDialog("确认清除所有缓存?", isPresented: $showFullUIClearCacheDialog, titleVisibility: .visible) {
                Button("清除缓存", role: .destructive) {
                    Task {
                        await clearAllCaches()
                        fullUICacheClearCompletion.toggle()
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将清理图片缓存、插件旧版本及网络临时文件,不影响收藏与登录状态。")
            }
        } header: {
            Text("存储与调试")
        } footer: {
            Text(setting.developerModeEnabled
                 ? "已启用浮动调试按钮，可随时查看插件运行日志；清理缓存仅移除图片缓存、插件旧版本及网络临时文件，不影响收藏、登录与已激活插件。"
                 : "清理缓存仅移除图片缓存、插件旧版本及网络临时文件，不影响收藏、登录与已激活插件。")
        }

        Section("关于") {
            NavigationLink {
                OpenSourceListView()
                    .fullUITabBarHidden()
            } label: {
                fullUISettingRowLabel("开源许可", icon: .fileText, palette: .violet)
            }

            NavigationLink {
                SponsorAcknowledgementsView()
                    .fullUITabBarHidden()
            } label: {
                fullUISettingRowLabel("赞助商", icon: .heart, palette: .rosePink)
            }

            NavigationLink {
                AboutUSView()
                    .fullUITabBarHidden()
            } label: {
                fullUISettingRowLabel("关于", icon: .info, palette: .royalBlue)
            }
        }
    }

    @ViewBuilder
    private var shellUISettingsContent: some View {
        @Bindable var setting = generalSetting

        IOSSettingsSections(hasPlatforms: false)

        // 历史记录（始终可用）
        Section {
            NavigationLink {
                HistoryListView(catalogRevision: pluginAvailability.catalogRevision)
                    .fullUITabBarHidden()
            } label: {
                HStack {
                    legacySettingRowIcon("clock.fill", style: AppConstants.Colors.warning.gradient)
                    Text("历史记录")
                }
            }
        } header: {
            Text("记录")
        }

        // 开发者
        Section {
            HStack {
                legacySettingRowIcon("hammer.fill", style: Color.red.gradient)

                Toggle(isOn: $setting.developerModeEnabled) {
                    Text("开发者模式")
                }
            }
        } header: {
            Text("开发者")
        } footer: {
            Text("开启后显示浮动调试按钮，可查看插件运行日志。")
                .font(.caption)
                .foregroundStyle(AppConstants.Colors.secondaryText)
        }

        // 存储
        Section {
            Button {
                showClearCacheConfirm = true
            } label: {
                HStack {
                    legacySettingRowIcon("trash.fill", style: Color.red.gradient)

                    Text("清除缓存")
                        .foregroundStyle(AppConstants.Colors.primaryText)

                    Spacer()

                    if isClearingCache {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("清理中...")
                                .font(.subheadline)
                                .foregroundStyle(AppConstants.Colors.secondaryText)
                        }
                    } else {
                        Text(cacheSizeText)
                            .font(.subheadline)
                            .foregroundStyle(AppConstants.Colors.secondaryText)
                    }
                }
            }
            .disabled(isClearingCache)
        } header: {
            Text("存储")
        } footer: {
            Text("清理图片缓存、插件旧版本及网络临时文件。保留收藏、登录与已激活的插件版本。")
                .font(.caption)
                .foregroundStyle(AppConstants.Colors.secondaryText)
        }

        // 帮助（仅 FullUI 根入口显式启用）
        if supportDiagnosticsEnabled {
            Section {
                NavigationLink {
                    SupportDiagnosticsView()
                        .fullUITabBarHidden()
                } label: {
                    HStack {
                        legacySettingRowIcon("waveform.path.ecg", style: Color.orange.gradient)

                        Text("问题诊断与反馈")

                        Spacer()

                        if supportDiagnosticsService.isRecording {
                            Label("录制中", systemImage: "record.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.red)
                                .labelStyle(.titleAndIcon)
                        }
                    }
                }
            } header: {
                Text("帮助")
            }
        }

        // 关于
        Section {
            NavigationLink {
                OpenSourceListView()
                    .fullUITabBarHidden()
            } label: {
                HStack {
                    legacySettingRowIcon("doc.text.fill", style: Color.purple.gradient)
                    Text("开源许可")
                }
            }

            NavigationLink {
                AboutUSView()
                    .fullUITabBarHidden()
            } label: {
                HStack {
                    legacySettingRowIcon("info.circle.fill", style: Color.indigo.gradient)
                    Text("关于")
                }
            }
        } header: {
            Text("信息")
        }
    }

    private func refreshCacheSize() async {
        let total = await CacheMaintenanceService.currentTotalSize(imageCache: Self.kingfisherBridge)
        await MainActor.run {
            guard !isClearingCache else { return }
            cacheSizeText = CacheMaintenanceService.formatBytes(total)
        }
    }

    private func clearAllCaches() async {
        await MainActor.run { isClearingCache = true }
        let total = await CacheMaintenanceService.purgeAllAndAwaitSettled(
            imageCache: Self.kingfisherBridge
        )
        await MainActor.run {
            cacheSizeText = CacheMaintenanceService.formatBytes(total)
            isClearingCache = false
        }
    }

    private static let kingfisherBridge = CacheMaintenanceService.ImageCacheBridge(
        measureBytes: {
            await withCheckedContinuation { (cont: CheckedContinuation<Int64, Never>) in
                ImageCache.default.calculateDiskStorageSize { result in
                    cont.resume(returning: (try? result.get()).map(Int64.init) ?? 0)
                }
            }
        },
        clearDisk: {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                ImageCache.default.clearDiskCache { cont.resume() }
            }
        },
        clearMemory: {
            ImageCache.default.clearMemoryCache()
        }
    )
}

@ViewBuilder
private func settingRowTitle(_ title: LocalizedStringKey, isFullUI: Bool) -> some View {
    if isFullUI {
        Text(title)
            .font(.body)
            .foregroundStyle(Color.primary)
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    } else {
        Text(title)
    }
}

private func fullUISettingRowLabel(
    _ title: LocalizedStringKey, icon: KubaiIconName, palette: AngelLiveSettingIconPalette
) -> some View {
    HStack(spacing: IOSSettingRowMetrics.iconToTitleSpacing) {
        fullUISettingRowIcon(icon, palette: palette)
        settingRowTitle(title, isFullUI: true)
    }
}

private func fullUISettingRowIcon(_ icon: KubaiIconName, palette: AngelLiveSettingIconPalette) -> some View {
    FullUISettingRowKubaiIcon(icon, palette: palette, size: IOSSettingRowMetrics.iconSize,
                              frameWidth: IOSSettingRowMetrics.iconFrameWidth)
        .padding(.leading, IOSSettingRowMetrics.leadingOpticalOffset)
}

private func legacySettingRowIcon(_ symbol: String, style: some ShapeStyle, size: CGFloat? = nil) -> some View {
    Image(systemName: symbol)
        .font(.title3)
        .foregroundStyle(style)
        .frame(width: size, height: size)
        .frame(width: 32)
}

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

    @Environment(\.usesFullUIPlayerSheets) private var usesPlayerSheets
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
        guard settings.engine == .apple else {
            return !configurationNeedsSave
                && settings.hasAPIKey
                && !settings.cloudBaseURL.isEmpty
                && !settings.cloudModel.isEmpty
        }
        return true
    }

    private var nativeLanguagePairs: [NativeTranslationLanguagePair] {
        translationService.nativeLanguagePairs
    }

    private var cloudServiceExplanation: String {
        "填写服务商提供的 API 地址（通常以 /v1 结尾），需支持 Chat Completions 接口。\n只发送待翻译文字，不上传音频；服务商可能收费。API Key 仅保存在本机。"
    }

    var body: some View {
        @Bindable var settings = settings

        List {
            Section {
                Toggle(isOn: $settings.isEnabled) {
                    TranslationSettingLabel(
                        title: "自动翻译房间标题",
                        icon: .languages,
                        palette: .indigo,
                        systemImage: "character.book.closed.fill",
                        tint: .indigo
                    )
                }
                .tint(AppConstants.Colors.accent)

                Toggle(isOn: $settings.isDanmakuEnabled) {
                    TranslationSettingLabel(
                        title: "自动翻译弹幕",
                        icon: .messageSquare,
                        palette: .messageGreen,
                        systemImage: "text.bubble.fill",
                        tint: .green
                    )
                }
                .tint(AppConstants.Colors.accent)

                Picker(selection: $settings.targetLanguage) {
                    ForEach(targetLanguages) { language in
                        Text(language.name)
                            .tag(language.code)
                    }
                } label: {
                    TranslationSettingLabel(
                        title: "翻译成",
                        icon: .globe,
                        palette: .royalBlue,
                        systemImage: "globe",
                        tint: .blue
                    )
                }
                .pickerStyle(.navigationLink)
            } header: {
                Text("自动翻译")
            } footer: {
                Text("自动识别标题和弹幕的语言，翻译不成功时显示原文。")
                    .font(.caption)
                    .foregroundStyle(AppConstants.Colors.secondaryText)
            }

            LiveSubtitleSettingsSection(usesFullUI: true) {
                TranslationSettingLabel(
                    title: "实时字幕",
                    icon: .audioLines,
                    palette: .tangerine,
                    systemImage: "waveform",
                    tint: .orange
                )
            } sourceLanguageLabel: {
                TranslationSettingLabel(
                    title: "系统语音包",
                    icon: .globe,
                    palette: .royalBlue,
                    systemImage: "globe",
                    tint: .blue
                )
            } resourceLabel: {
                TranslationSettingLabel(
                    title: "字幕识别文件",
                    icon: .fileText,
                    palette: .amberOrange,
                    systemImage: "waveform",
                    tint: .orange
                )
            }

            Section {
                Picker(selection: $settings.engine) {
                    ForEach(RoomTranslationEngine.allCases, id: \.self) { engine in
                        Text(engine.displayName)
                            .tag(engine)
                    }
                } label: {
                    TranslationSettingLabel(
                        title: "翻译方式",
                        icon: .cpu,
                        palette: .violet,
                        systemImage: "cpu",
                        tint: .purple
                    )
                }
                .pickerStyle(.navigationLink)
            } footer: {
                Text(settings.engine == .apple
                     ? settings.availabilityError?.localizedDescription ?? "使用系统翻译，需先下载下方语言包。"
                     : "填写下方配置，保存后点“测试翻译”。")
                    .font(.caption)
                    .foregroundStyle(AppConstants.Colors.secondaryText)
            }

            if settings.engine == .apple {
                Section {
                    ForEach(nativeLanguagePairs) { pair in
                        HStack {
                            Label(pair.displayName, systemImage: "globe")

                            Spacer()

                            if isPreparingNativeLanguage, nativeLanguagePairID == pair.id {
                                HStack(spacing: 6) {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("请在系统弹窗中下载")
                                        .foregroundStyle(AppConstants.Colors.secondaryText)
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
                                            .foregroundStyle(AppConstants.Colors.secondaryText)
                                    }
                                    .accessibilityElement(children: .combine)
                                case .notDownloaded:
                                    SubtitleDownloadButton(usesFullUI: true) {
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
                                        .foregroundStyle(AppConstants.Colors.secondaryText)
                                case .unsupported:
                                    Text("当前系统不支持")
                                        .foregroundStyle(AppConstants.Colors.secondaryText)
                                }
                            }
                        }
                    }
                } header: {
                    Text("翻译语言包")
                } footer: {
                    Text("点“下载”后，在系统弹窗中确认。")
                        .font(.caption)
                        .foregroundStyle(AppConstants.Colors.secondaryText)
                }
            }

            if settings.engine == .llm {
                Section {
                    TextField("https://api.example.invalid/v1", text: $baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .accessibilityLabel("API 地址")

                    TextField("模型名称", text: $model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("模型名称")

                    SecureField(settings.hasAPIKey ? "已保存，留空不修改" : "API Key", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("API Key")

                    Button {
                        saveConfiguration()
                    } label: {
                        HStack {
                            Text("保存配置")
                                .foregroundStyle(usesPlayerSheets ? Color.primary : Color.accentColor)
                            Spacer()
                            if isSaving {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                    }
                    .disabled(isSaving || isTesting || isDeletingKey || isPreparingNativeLanguage)

                    if settings.hasAPIKey {
                        Button("删除 API Key", role: .destructive) {
                            deleteAPIKey()
                        }
                        .disabled(isSaving || isTesting || isDeletingKey || isPreparingNativeLanguage)
                    }
                } header: {
                    Text("大模型配置")
                } footer: {
                    Text(cloudServiceExplanation)
                        .font(.caption)
                        .foregroundStyle(AppConstants.Colors.secondaryText)
                }
            }

            Section {
                Button {
                    testTranslation()
                } label: {
                    HStack {
                        Text("测试翻译")
                            .foregroundStyle(usesPlayerSheets ? Color.primary : Color.accentColor)
                        Spacer()
                        if isTesting {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .disabled(!canTest)

                if configurationNeedsSave, settings.engine == .llm {
                    Text("请先保存配置，再测试翻译。")
                        .font(.caption)
                        .foregroundStyle(AppConstants.Colors.secondaryText)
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
                            .foregroundStyle(AppConstants.Colors.secondaryText)
                            .multilineTextAlignment(.trailing)
                    }
                }
            } header: {
                Text("连接测试")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("翻译与字幕")
        .navigationBarTitleDisplayMode(.inline)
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

private struct TranslationSettingLabel: View {
    @Environment(PluginAvailabilityService.self) private var pluginAvailability: PluginAvailabilityService?
    @Environment(\.usesFullUIPlayerSheets) private var usesPlayerSheets
    let title: String
    let icon: KubaiIconName
    let palette: AngelLiveSettingIconPalette
    let systemImage: String
    let tint: Color

    var body: some View {
        let isFullUI = pluginAvailability?.hasAvailablePlugins == true
        if isFullUI {
            fullUISettingRowLabel(LocalizedStringKey(title), icon: icon, palette: palette)
        } else {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.title3)
                    .foregroundStyle((usesPlayerSheets ? Color.secondary : tint).gradient)
                    .frame(width: 30, height: 30)
                Text(title)
            }
        }
    }
}

// MARK: - CloudKit Status View

struct CloudKitStatusView: View {
    let stateString: String

    var body: some View {
        VStack(spacing: AppConstants.Spacing.xl) {
            Image(systemName: "exclamationmark.icloud")
                .font(.system(size: 60))
                .foregroundStyle(AppConstants.Colors.warning)

            Text("iCloud 状态异常")
                .font(.title2.bold())
                .foregroundStyle(AppConstants.Colors.primaryText)

            Text(stateString)
                .font(.body)
                .foregroundStyle(AppConstants.Colors.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
        }
        .navigationTitle("同步")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    SettingView()
}


// MARK: - Settings Navigation

enum IOSSettingsRoute: Hashable {
    case appearance, general, danmaku, translation, sync
}

struct IOSSettingsSections: View {
    let hasPlatforms: Bool
    var includeSyncSection = true

    var body: some View {
        // 应用设置
        Section {
            if hasPlatforms {
                NavigationLink(value: IOSSettingsRoute.appearance) {
                    fullUISettingRowLabel("配置页外观", icon: .sparkles, palette: .brandCoral)
                }
                .accessibilityIdentifier("settings.platformAppearance")
            }

            NavigationLink(value: IOSSettingsRoute.general) {
                if hasPlatforms {
                    fullUISettingRowLabel("通用设置", icon: .sliders, palette: .systemBlue)
                } else {
                    HStack {
                        legacySettingRowIcon("gearshape.fill", style: Color.gray.gradient, size: 24)
                        Text("通用设置")
                    }
                }
            }

            NavigationLink(value: IOSSettingsRoute.danmaku) {
                if hasPlatforms {
                    fullUISettingRowLabel("弹幕设置", icon: .messageSquare, palette: .messageGreen)
                } else {
                    HStack {
                        legacySettingRowIcon("bubble.left.and.bubble.right.fill", style: AppConstants.Colors.success.gradient, size: 24)
                        Text("弹幕设置")
                    }
                }
            }

            NavigationLink(value: IOSSettingsRoute.translation) {
                if hasPlatforms {
                    fullUISettingRowLabel("翻译与字幕", icon: .languages, palette: .indigo)
                } else {
                    HStack {
                        legacySettingRowIcon("character.book.closed.fill", style: Color.indigo.gradient, size: 24)
                        Text("翻译与字幕")
                    }
                }
            }
        } header: {
            Text(hasPlatforms ? "播放与外观" : "设置")
        }

        // 数据同步（有插件时可用）
        if hasPlatforms && includeSyncSection {
            Section {
                NavigationLink(value: IOSSettingsRoute.sync) {
                    fullUISettingRowLabel("数据同步", icon: .cloudSync, palette: .skyCyan)
                }
            } header: {
                Text("同步")
            } footer: {
                Text("使用 iCloud 同步收藏和平台账号，也可将已登录的平台账号同步到 Apple TV。")
            }
        }
    }
}
