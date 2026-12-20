//
//  DanmuSettingMainView.swift
//  SimpleLiveTVOS
//
//  Created by pangchong on 2024/8/24.
//

import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

struct TVFullUIDanmakuSettingsPage: View {
    let onClose: () -> Void
    @Environment(AppState.self) private var app
    @FocusState private var focus: TVLivePlayerSettingsPanel.Item?
    @State private var showsKeywords = false

    private var settings: DanmuSettingModel { app.danmuSettingsViewModel }

    var body: some View {
        @Bindable var settings = settings
        TVSettingsColumn {
            TVSettingsPanelHeader(title: "弹幕设置", subtitle: "预览字号，调整弹幕显示和避让方式。")
            TVDanmakuSettingsPreview(settings: settings)
            TVSettingsGroup(title: "弹幕显示") {
                TVSettingToggleRow("开启弹幕", isOn: $settings.showDanmu)
                    .focused($focus, equals: .enabled)
                TVSettingToggleRow("彩色弹幕", isOn: $settings.showColorDanmu)
                    .focused($focus, equals: .color)
                fontSizeControl
                alphaControl
            }
            TVSettingsGroup(title: "速度与区域") {
                speedControl
                areaControl
            }
            TVSettingsGroup(title: "屏蔽与避让") {
                keywordButton
                avoidanceControl
            }
        }
        .defaultFocus($focus, .enabled)
        .tvFullUIModalPresentation(fullUI: true, isPresented: $showsKeywords, onDismiss: {
            focus = .keywords
        }) {
            DanmakuKeywordBlocklistSheet(settings: settings, isPresented: $showsKeywords)
        }
        .tvFullUIBackCommand(perform: onClose)
    }

    private var fontSizeControl: some View {
        TVStepperCardRow(title: "字号", value: Text("\(settings.danmuFontSize)")) {
            ForEach([-5, -1, 1, 5], id: \.self) { delta in
                TVSettingOptionButton(title: delta > 0 ? "+\(delta)" : "\(delta)") {
                    settings.danmuFontSize = min(100, max(10, settings.danmuFontSize + delta))
                }
                .focused($focus, equals: .size(delta))
                .accessibilityLabel(delta > 0 ? "字号增加 \(delta)" : "字号减小 \(-delta)")
                .accessibilityValue("\(settings.danmuFontSize)")
            }
        }
    }

    private var alphaControl: some View {
        let value = Text(settings.danmuAlpha, format: .number.precision(.fractionLength(1)))
        return TVStepperCardRow(title: "透明度", value: value) {
            ForEach([-1, 1], id: \.self) { delta in
                TVSettingOptionButton(title: delta > 0 ? "+0.1" : "-0.1") {
                    let step = Int((settings.danmuAlpha * 10).rounded()) + delta
                    settings.danmuAlpha = Double(min(10, max(1, step))) / 10
                    settings.danmuAlphaString = String(format: "%.1f", settings.danmuAlpha)
                }
                .focused($focus, equals: .alpha(delta))
                .accessibilityLabel(delta > 0 ? "透明度增加 0.1" : "透明度减小 0.1")
                .accessibilityValue(value)
            }
        }
    }

    private var speedControl: some View {
        TVSegmentedCardRow(title: "弹幕速度") {
            ForEach(DanmuSettingModel.danmuSpeedArray.indices, id: \.self) { index in
                TVSettingOptionButton(
                    title: DanmuSettingModel.danmuSpeedArray[index],
                    isSelected: settings.danmuSpeedIndex == index
                ) {
                    settings.getDanmuSpeed(index: index)
                }
                .focused($focus, equals: .speed(index))
            }
        }
    }

    private var areaControl: some View {
        TVSegmentedCardRow(title: "显示区域") {
            ForEach(DanmuSettingModel.danmuAreaArray.indices, id: \.self) { index in
                TVSettingOptionButton(
                    title: DanmuSettingModel.danmuAreaArray[index],
                    isSelected: settings.danmuAreaIndex == index
                ) {
                    settings.danmuAreaIndex = index
                }
                .focused($focus, equals: .area(index))
            }
        }
    }

    private var avoidanceControl: some View {
        TVSegmentedCardRow(title: "人像避让") {
            ForEach(DanmakuAvoidanceMode.allCases) { mode in
                TVSettingOptionButton(title: mode.title, isSelected: settings.avoidanceMode == mode) {
                    settings.avoidanceMode = mode
                }
                .focused($focus, equals: .avoidance(mode))
            }
        }
    }

    private var keywordButton: some View {
        Button { showsKeywords = true } label: {
            TVSettingValueRow("屏蔽关键词", value: Text("\(settings.blockedKeywords.count)"))
        }
        .buttonStyle(TVSettingButtonStyle())
        .focusEffectDisabled()
        .focused($focus, equals: .keywords)
    }
}

private struct TVDanmakuSettingsPreview: View {
    let settings: DanmuSettingModel

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        HStack(spacing: 16) {
            // 大字号改用短句，保留真实字号。两条弹幕分占左右，行高增加时自然并排。
            ViewThatFits(in: .horizontal) {
                samples("欢迎来到直播间")
                samples("欢迎呀")
            }
            .font(.system(size: CGFloat(settings.danmuFontSize)))
            .opacity(settings.danmuAlpha)
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 0) {
                Text("预览")
                    .font(.system(size: 23))
                    .foregroundStyle(.white.opacity(0.58))
                Spacer(minLength: 0)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .frame(height: 116)
        .background {
            shape.fill(LinearGradient(
                colors: [
                    Color(red: 12 / 255, green: 26 / 255, blue: 40 / 255),
                    Color(red: 18 / 255, green: 18 / 255, blue: 30 / 255)
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ))
        }
        .overlay { shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.5) }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func samples(_ greeting: String) -> some View {
        HStack(spacing: 24) {
            VStack(spacing: 0) {
                Text(greeting).foregroundStyle(.white).fixedSize()
                Spacer(minLength: 0)
            }
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                Text("好精彩")
                    .foregroundStyle(settings.showColorDanmu ? TVFullUISurface.brandCoral : .white)
                    .fixedSize()
            }
        }
    }
}

struct DanmuSettingMainView: View {
    
    @Environment(AppState.self) var appViewModel
    @Environment(\.usesFullUI) private var usesFullUI
    @FocusState var showDanmuView: Bool
    @FocusState private var keywordsFocused: Bool
    @State private var showsKeywordBlocklist = false
    
    var body: some View {
        
        @Bindable var danmuModel = appViewModel.danmuSettingsViewModel
        
        VStack(spacing: 50) {
            Spacer()
            Toggle(isOn: $danmuModel.showDanmu) {
                Text("开启弹幕")
                    .foregroundColor(.primary)
            }
                .frame(height: 45)
                .focused($showDanmuView)
            Toggle(isOn: $danmuModel.showColorDanmu) {
                Text("开启彩色弹幕")
                    .foregroundColor(.primary)
            }
                .frame(height: 45)
            if usesFullUI {
                keywordButton.focused($keywordsFocused)
            } else {
                keywordButton
            }
            HStack {
                Text("字体大小：")
                    .foregroundColor(.primary)
                    .multilineTextAlignment(.leading)
                Spacer()
                Button {
                    appViewModel.danmuSettingsViewModel.danmuFontSize = max(10, appViewModel.danmuSettingsViewModel.danmuFontSize - 5)
                } label: {
                    Text("-5")
                        .font(.subheadline)
                        .frame(width: 40, height:40)
                }
                .clipShape(.circle)
                .frame(width: 40, height:40)
                Button {
                    appViewModel.danmuSettingsViewModel.danmuFontSize = max(10, appViewModel.danmuSettingsViewModel.danmuFontSize - 1)
                } label: {
                    Text("-1")
                        .font(.subheadline)
                        .frame(width: 40, height:40)
                }
                .clipShape(.circle)
                .frame(width: 40, height:40)

                Text("\(appViewModel.danmuSettingsViewModel.danmuFontSize)")
                    .font(.system(size: CGFloat(appViewModel.danmuSettingsViewModel.danmuFontSize)))

                Button {
                    appViewModel.danmuSettingsViewModel.danmuFontSize = min(100, appViewModel.danmuSettingsViewModel.danmuFontSize + 1)
                } label: {
                    Text("+1")
                        .font(.subheadline)
                        .frame(width: 40, height:40)
                }
                .clipShape(.circle)
                .frame(width: 40, height:40)

                Button {
                    appViewModel.danmuSettingsViewModel.danmuFontSize = min(100, appViewModel.danmuSettingsViewModel.danmuFontSize + 5)
                } label: {
                    Text("+5")
                        .font(.subheadline)
                        .frame(width: 40, height:40)
                }
                
                .clipShape(.circle)
                .frame(width: 40, height:40)
                Spacer()
            }
            .frame(height: 45)
            HStack {
                Text("这是一条测试弹幕")
                    .foregroundColor(.primary)
                    .font(.system(size: CGFloat(appViewModel.danmuSettingsViewModel.danmuFontSize)))
            }
            .frame(height: 45)
            HStack {
                Text("    透明度：")
                    .foregroundColor(.primary)
                TextField("透明度：(0.1-1.0)", text: $danmuModel.danmuAlphaString)
                    .keyboardType(.decimalPad)
                    .submitLabel(.done)
                    .onChange(of: appViewModel.danmuSettingsViewModel.danmuAlphaString) { oldValue, newValue in
                        if Double(newValue) != nil && Double(newValue) ?? 0 > 0.09 && Double(newValue) ?? 0 < 1.01  {
                            appViewModel.danmuSettingsViewModel.danmuAlpha = Double(newValue)!
                        }
                    }
                    .onAppear {
                        appViewModel.danmuSettingsViewModel.danmuAlphaString = "\(appViewModel.danmuSettingsViewModel.danmuAlpha)"
                    }
                
            }
            .frame(height: 45)
            HStack {
                Text("弹幕速度：")
                    .foregroundColor(.primary)
                Picker(selection: Binding(get: {
                    appViewModel.danmuSettingsViewModel.danmuSpeedIndex
                }, set: { value in
                    appViewModel.danmuSettingsViewModel.danmuSpeedIndex = value
                    switch appViewModel.danmuSettingsViewModel.danmuSpeedIndex {
                        case 0:
                            appViewModel.danmuSettingsViewModel.danmuSpeed = 0.5
                        case 1:
                            appViewModel.danmuSettingsViewModel.danmuSpeed = 0.7
                        case 2:
                            appViewModel.danmuSettingsViewModel.danmuSpeed = 0.85
                        default:
                            appViewModel.danmuSettingsViewModel.danmuSpeed = 0.7
                    }
                })) {
                    ForEach(DanmuSettingModel.danmuSpeedArray.indices, id: \.self) { index in
                        // 需要有一个变量text。不然会自动帮忙加很多0
                        let text = DanmuSettingModel.danmuSpeedArray[index]
                        Text(text)
                    }
                } label: {
                    Text("弹幕速度：")
                }
            }
            .frame(height: 45)
            HStack {
                Text("显示区域：")
                    .foregroundColor(.primary)
                Menu(content: {
                    ForEach(DanmuSettingModel.danmuAreaArray.indices, id: \.self) { index in
                        Button(DanmuSettingModel.danmuAreaArray[index]) {
                            appViewModel.danmuSettingsViewModel.danmuAreaIndex = index
                        }
                    }
                }, label: {
                    Text("\(DanmuSettingModel.danmuAreaArray[appViewModel.danmuSettingsViewModel.danmuAreaIndex])")
                        .foregroundColor(.primary)
                        .frame(width: 535, height: 45, alignment: .center)
                })
                
            }
            .frame(height: 45)
            Spacer()
        }
        .tvFullUIModalPresentation(fullUI: usesFullUI, isPresented: $showsKeywordBlocklist, onDismiss: {
            if usesFullUI { keywordsFocused = true }
        }) {
            DanmakuKeywordBlocklistSheet(
                settings: appViewModel.danmuSettingsViewModel,
                isPresented: $showsKeywordBlocklist
            )
        }
    }

    private var keywordButton: some View {
        Button("屏蔽关键词（\(appViewModel.danmuSettingsViewModel.blockedKeywords.count)）") {
            showsKeywordBlocklist = true
        }
        .frame(height: 45)
    }
}

struct DanmakuKeywordBlocklistSheet: View {
    @Environment(\.usesFullUI) private var usesFullUI
    @Binding private var keywords: [String]
    @Binding private var isPresented: Bool
    @State private var draft = ""
    @FocusState private var inputFocused: Bool

    init(settings: DanmuSettingModel, isPresented: Binding<Bool>) {
        _keywords = Binding(get: { settings.blockedKeywords }, set: { settings.blockedKeywords = $0 })
        _isPresented = isPresented
    }

#if DEBUG
    init(auditSettings: TVUIAuditSettings, isPresented: Binding<Bool>) {
        _keywords = Binding(
            get: { auditSettings.blockedKeywords },
            set: { auditSettings.blockedKeywords = DanmuSettingModel.normalizedBlockedKeywords($0) }
        )
        _isPresented = isPresented
    }
#endif

    var body: some View {
        if usesFullUI {
            TVFullUIModalCard(title: "屏蔽关键词", subtitle: "包含这些关键词的弹幕不会显示在聊天或画面中。",
                              closeIdentifier: "tv.settings.danmaku.keywords.done", onClose: { isPresented = false }) {
                TextField(text: $draft) {
                    Text("输入要屏蔽的关键词")
                        .foregroundStyle(inputFocused ? TVPlayerPanelAppearance.foreground(isFocused: true) : Color.secondary)
                }
                .textFieldStyle(.plain)
                .font(.system(size: 26))
                .foregroundStyle(inputFocused ? TVPlayerPanelAppearance.foreground(isFocused: true) : Color.primary)
                .padding(.horizontal, 20)
                .frame(minHeight: 70)
                .background(inputFocused ? Color.white : .primary.opacity(0.12), in: .rect(cornerRadius: 14))
                .focused($inputFocused)
                .focusEffectDisabled()
                .onSubmit(addKeyword)
                .accessibilityLabel("输入要屏蔽的关键词")
                .accessibilityIdentifier("tv.settings.danmaku.keywords.input")
                TVFullUIModalRow(action: addKeyword) {
                    Label("添加关键词", systemImage: "plus")
                }
                .disabled(!canAddKeyword)
                .accessibilityIdentifier("tv.settings.danmaku.keywords.add")

                Text("已屏蔽 \(keywords.count) 个")
                    .font(.system(size: 24, weight: .semibold))
                    .padding(.top, 12)
                ForEach(keywords, id: \.self) { keyword in
                    TVFullUIModalRow(action: { keywords.removeAll { $0 == keyword } }) {
                        HStack {
                            Text(verbatim: keyword)
                                .lineLimit(2)
                                .truncationMode(.middle)
                            Spacer()
                            Image(systemName: "trash")
                        }
                    }
                    .accessibilityLabel("删除关键词 \(keyword)")
                }
            }
        } else {
            legacySheet
        }
    }

    private var legacySheet: some View {
        NavigationStack {
            Form {
                Section("新增关键词") {
                    TextField("输入要屏蔽的关键词", text: $draft)
                        .onSubmit(addKeyword)
                        .accessibilityIdentifier("tv.settings.danmaku.keywords.input")
                    Button("添加", action: addKeyword)
                        .disabled(!canAddKeyword)
                        .accessibilityIdentifier("tv.settings.danmaku.keywords.add")
                }

                Section("已屏蔽 \(keywords.count) 个") {
                    if keywords.isEmpty {
                        Text("命中关键词的弹幕不会显示在聊天或飞屏中")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(keywords, id: \.self) { keyword in
                            HStack {
                                Text(keyword)
                                Spacer()
                                Button("删除", role: .destructive) {
                                    keywords.removeAll { $0 == keyword }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("关键词屏蔽")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { isPresented = false }
                        .accessibilityIdentifier("tv.settings.danmaku.keywords.done")
                }
            }
        }

    }

    private var normalizedDraft: String? {
        DanmuSettingModel.normalizedBlockedKeywords([draft]).first
    }

    private var canAddKeyword: Bool {
        guard let normalizedDraft else { return false }
        return !keywords.contains {
            $0.compare(normalizedDraft, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame
        }
    }

    private func addKeyword() {
        guard let normalizedDraft, canAddKeyword else { return }
        keywords.append(normalizedDraft)
        draft = ""
    }
}

#Preview {
    DanmuSettingMainView()
}
